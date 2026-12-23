// macOS ADB keeps stdout and stderr open with O_APPEND. Keep that inode and
// compact the newest complete records in place, without restarting the server.
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MIB (1024 * 1024)
#define LIMIT (10 * MIB)
#define KEEP (8 * MIB)
#define AGE (30 * 86400)

// ADB on macOS prefixes records with MM-DD HH:MM:SS.mmm. A startup
// banner belongs to the next record; other untimed lines continue the last.
static bool timestamp(const char *s, size_t len) {
    const char format[] = "dd-dd dd:dd:dd.";
    if (len < sizeof(format) - 1) return false;
    for (size_t i = 0; i < sizeof(format) - 1; ++i) {
        if (format[i] == 'd' ? (s[i] < '0' || s[i] > '9') : s[i] != format[i]) return false;
    }
    return true;
}

static size_t recent_start(const char *data, size_t size, time_t now) {
    char from[16], to[16];
    time_t cutoff = now - AGE;
    strftime(from, sizeof(from), "%m-%d %H:%M:%S", localtime(&cutoff));
    strftime(to, sizeof(to), "%m-%d %H:%M:%S", localtime(&now));
    bool new_year = strcmp(from, to) > 0;
    bool expired = false;
    size_t banner = size;
    for (size_t i = 0; i < size;) {
        const char *nl = memchr(data + i, '\n', size - i);
        size_t len = nl ? (size_t)(nl - (data + i)) : size - i;
        if (len >= 16 && !memcmp(data + i, "--- adb starting", 16)) {
            banner = i;
        } else if (timestamp(data + i, len)) {
            bool after = memcmp(data + i, from, 14) >= 0;
            bool before = memcmp(data + i, to, 14) <= 0;
            bool recent = new_year ? (after || before) : (after && before);
            // Remove only an expired prefix. A clock change later in the log
            // must not discard a record we already know to be recent.
            if (recent) return expired ? (banner == size ? i : banner) : 0;
            expired = true;
            banner = size;
        } else if (!nl && expired && banner == size) {
            return i; // An append may still be in progress.
        }
        i += len + 1;
    }
    return expired ? banner : 0;
}

static bool safe_file(int fd, struct stat *st) {
    return fstat(fd, st) == 0 && S_ISREG(st->st_mode) &&
           st->st_uid == getuid() && st->st_nlink == 1;
}

static bool compact(int fd, bool check_age) {
    struct stat st;
    if (!safe_file(fd, &st)) return false;
    // ADB does not participate in our advisory lock. Prefer a quiet boundary
    // between bursts for copy/truncate, but don't wait forever on a busy log.
    if (st.st_size > LIMIT) {
        for (int i = 0; i < 20; ++i) {
            off_t previous = st.st_size;
            usleep(50000);
            if (!safe_file(fd, &st)) return false;
            if (st.st_size == previous) break;
        }
    }
    off_t end = st.st_size;
    if (!end || (!check_age && end <= LIMIT)) return true;
    time_t now = time(NULL);
    // Leave headroom after a size trim. Read one extra byte to distinguish
    // a line boundary from a partial first record in the retained suffix.
    off_t offset = end > LIMIT ? end - KEEP - 1 : 0;
    if (st.st_mtime < now - AGE) offset = end;
    size_t size = (size_t)(end - offset);
    char *data = malloc(size + 1);
    if (!data) return false;
    bool ok = false;
    if (pread(fd, data, size, offset) != (ssize_t)size) goto done;
    size_t start = 0;
    if (offset && size) {
        char *nl = memchr(data, '\n', size);
        start = nl ? (size_t)(nl - data) + 1 : 1;
    }
    start += recent_start(data + start, size - start, now);
    size_t retained = size - start;
    if ((off_t)retained == end) { ok = true; goto done; }
    // Copy retained bytes before shrinking, carrying forward any appends
    // observed while the snapshot was being read or rewritten.
    if (!safe_file(fd, &st) || st.st_size < end) goto done;
    if (retained && pwrite(fd, data + start, retained, 0) != (ssize_t)retained) goto done;
    for (;;) {
        if (!safe_file(fd, &st) || st.st_size < end) goto done;
        if (st.st_size == end) break;
        char extra[16384];
        ssize_t n = pread(fd, extra, sizeof(extra), end);
        if (n <= 0 || pwrite(fd, extra, (size_t)n, retained) != n) goto done;
        end += n;
        retained += (size_t)n;
    }
    ok = ftruncate(fd, (off_t)retained) == 0;
done:
    free(data);
    return ok;
}

static pid_t log_writer(const char *path) {
    pid_t pids[32];
    int bytes = proc_listpidspath(PROC_UID_ONLY, getuid(), path, 0, pids, sizeof(pids));
    for (int i = 0; i < bytes / (int)sizeof(pid_t); ++i) {
        char name[64];
        if (proc_name(pids[i], name, sizeof(name)) > 0 && !strcmp(name, "adb")) return pids[i];
    }
    return 0;
}

static void watch(int fd, pid_t pid) {
    int queue = kqueue();
    if (queue == -1) return;
    struct kevent events[3];
    EV_SET(&events[0], fd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
           NOTE_EXTEND | NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE, 0, NULL);
    EV_SET(&events[1], pid, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
    EV_SET(&events[2], 1, EVFILT_TIMER, EV_ADD, NOTE_SECONDS, 3600, NULL);
    if (kevent(queue, events, 3, NULL, 0, NULL) == -1) return;
    if (!compact(fd, false)) return;
    for (;;) {
        struct kevent event;
        if (kevent(queue, NULL, 0, &event, 1, NULL) == -1) {
            if (errno == EINTR) continue;
            return;
        }
        if (event.flags & EV_ERROR) return;
        if (event.filter == EVFILT_PROC) {
            compact(fd, true);
            return;
        }
        if (event.filter == EVFILT_VNODE &&
            (event.fflags & (NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE))) return;
        if (!compact(fd, event.filter == EVFILT_TIMER)) return;
    }
}

int main(void) {
    signal(SIGHUP, SIG_IGN);
    // Only ADB's default, per-user log. An explicit destination belongs to
    // the user, and must never be treated as a file that we can truncate.
    if (getenv("ANDROID_ADB_LOG_PATH")) return 0;
    const char *tmp = getenv("TMPDIR");
    if (!tmp) tmp = "/tmp";
    char path[PATH_MAX];
    if (*tmp != '/' || snprintf(path, sizeof(path), "%s/adb.%u.log", tmp, getuid()) >= PATH_MAX) return 0;
    int fd = open(path, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || !safe_file(fd, &st)) return 0;
    // One guard per log, regardless of how many phone commands are active.
    if (flock(fd, LOCK_EX | LOCK_NB) < 0) return 0;
    if (!compact(fd, true)) return 1;
    pid_t writer = log_writer(path);
    if (writer > 0) {
        // The server can outlive the invoking terminal and its process group.
        setsid();
        chdir("/");
        watch(fd, writer);
    }
    return 0;
}
