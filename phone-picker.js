// Run with osascript -l JavaScript; the Zsh caller handles all transfers.
ObjC.import("Foundation");

function readEntries(listingPath, directory, searching) {
    const listing = ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(
        listingPath, $.NSUTF8StringEncoding, null
    ));
    if (typeof listing !== "string") throw new Error("无法读取手机文件列表。");
    const records = listing.split("\0");
    if (records.pop() !== "") throw new Error("手机文件列表不完整。");
    const entries = records.map(function (record) {
        // A directory listing has tagged basenames. Search returns absolute file paths.
        const parent = searching ? record.slice(0, record.lastIndexOf("/") + 1) : directory;
        const kind = searching ? "F" : record.charAt(0);
        const name = record.slice(searching ? parent.length : 1);
        if (!parent.startsWith(directory) || /\/\.\.?\//.test(parent) ||
            (kind !== "D" && kind !== "F") || !name || name === "." || name === ".." || name.includes("/"))
            throw new Error("手机文件列表格式有误。");
        // Escape line breaks, tabs and backslashes so each item occupies one row.
        const visibleName = JSON.stringify(name).slice(1, -1);
        return { kind: kind, name: name, path: parent + name,
            folder: searching ? JSON.stringify(parent).slice(1, -1) : "",
            label: (kind === "D" ? "📁 " : "📄 ") + visibleName };
    });
    entries.sort(function (a, b) {
        if (a.kind !== b.kind) return a.kind === "D" ? -1 : 1;
        return a.name.localeCompare(b.name) || a.path.localeCompare(b.path);
    });
    return entries;
}

function writeSelection(selectionPath, paths) {
    const records = paths.length ? paths.join("\0") + "\0" : "";
    if (!$(records).writeToFileAtomicallyEncodingError(selectionPath, true, $.NSUTF8StringEncoding, $()))
        throw new Error("无法保存所选文件列表。");
}

function chooseMacFiles() {
    ObjC.import("AppKit");
    const application = $.NSApplication.sharedApplication;
    application.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
    const panel = $.NSOpenPanel.openPanel;
    panel.canChooseFiles = true;
    panel.canChooseDirectories = false;
    panel.allowsMultipleSelection = true;
    panel.message = "选择发送到手机「下载」的文件，可按 ⌘ 或 Shift 多选。";
    panel.prompt = "发送";
    application.activateIgnoringOtherApps(true);
    if (Number(panel.runModal) !== Number($.NSModalResponseOK)) return [];
    const urls = panel.URLs;
    const paths = [];
    for (let i = 0; i < urls.count; i++) paths.push(ObjC.unwrap(urls.objectAtIndex(i).path));
    return paths;
}

function choosePhoneFiles(adbPath, serial, workerPath, listingPath) {
    ObjC.import("AppKit");
    const application = $.NSApplication.sharedApplication;
    application.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
    const root = "/sdcard/";
    let directory = root + "Download/", entries = [], selectedFiles = [];
    let pending = null, timer = null, view = {};

    const rect = $.NSMakeRect;
    const window = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(
        rect(0, 0, 680, 452), $.NSWindowStyleMaskTitled | $.NSWindowStyleMaskClosable,
        $.NSBackingStoreBuffered, false
    );
    window.title = "从手机取文件";
    window.releasedWhenClosed = false;
    function button(title, x, y, width, action) {
        const control = $.NSButton.alloc.initWithFrame(rect(x, y, width, 32));
        control.bezelStyle = $.NSBezelStyleRounded;
        control.title = title;
        control.action = action;
        window.contentView.addSubview(control);
        return control;
    }
    function label(x, y, width) {
        const field = $.NSTextField.labelWithString("");
        field.frame = rect(x, y, width, 20);
        field.lineBreakMode = $.NSLineBreakByTruncatingMiddle;
        window.contentView.addSubview(field);
        return field;
    }
    const up = button("上一级", 14, 406, 84, "goUp:");
    const location = label(107, 412, 552);
    // osascript has no Edit menu for the modal picker's text field.
    ObjC.registerSubclass({
        name: "PhoneSearchField", superclass: "NSSearchField",
        methods: {
            "performKeyEquivalent:": { types: ["bool", ["id"]], implementation: function (event) {
                const modifiers = $.NSEventModifierFlagCommand | $.NSEventModifierFlagOption |
                    $.NSEventModifierFlagControl | $.NSEventModifierFlagShift;
                if (!search.enabled || (event.modifierFlags & modifiers) !== Number($.NSEventModifierFlagCommand))
                    return false;
                const key = ObjC.unwrap(event.charactersIgnoringModifiers);
                if (key === "f") { search.selectText($()); return true; }
                const action = { a: "selectAll:", c: "copy:", x: "cut:", v: "paste:" }[key];
                return Boolean(action && application.sendActionToFrom(action, $(), search));
            } }
        }
    });
    const search = $.PhoneSearchField.alloc.initWithFrame(rect(14, 367, 398, 26));
    search.placeholderString = "⌘F 输入文件名或扩展名，按回车搜索";
    search.sendsWholeSearchString = true;
    search.action = "searchFiles:";
    window.contentView.addSubview(search);
    const scope = $.NSPopUpButton.alloc.initWithFramePullsDown(rect(420, 364, 154, 32), false);
    scope.addItemsWithTitles(["全部共享存储", "当前目录及子目录"]);
    scope.action = "searchFiles:";
    window.contentView.addSubview(scope);
    const submit = button("搜索", 582, 364, 84, "searchFiles:");
    const status = label(16, 16, 455);
    const cancel = button("取消", 474, 9, 76, "cancelPicker:");
    cancel.keyEquivalent = "\u001b";
    const primary = button("选择", 558, 9, 108, "openSelection:");
    primary.keyEquivalent = "\r";
    const frame = rect(14, 51, 652, 306);
    const table = $.NSTableView.alloc.initWithFrame(rect(0, 0, 652, 306));
    table.allowsColumnReordering = false;
    table.allowsExpansionToolTips = true;
    table.usesAlternatingRowBackgroundColors = true;
    table.allowsMultipleSelection = true;
    table.rowHeight = 25;
    const column = $.NSTableColumn.alloc.initWithIdentifier("name");
    column.title = "名称";
    column.dataCell.lineBreakMode = $.NSLineBreakByTruncatingMiddle;
    column.editable = false;
    table.addTableColumn(column);
    const folderColumn = $.NSTableColumn.alloc.initWithIdentifier("folder");
    folderColumn.title = "所在目录";
    folderColumn.dataCell.lineBreakMode = $.NSLineBreakByTruncatingMiddle;
    folderColumn.editable = false;
    table.addTableColumn(folderColumn);
    const scroll = $.NSScrollView.alloc.initWithFrame(frame);
    scroll.hasVerticalScroller = true;
    scroll.borderType = $.NSBezelBorder;
    scroll.documentView = table;
    window.contentView.addSubview(scroll);

    function selection() {
        const indexes = table.selectedRowIndexes;
        const files = [];
        let folder = null;
        for (let row = indexes.firstIndex; row < entries.length; row = indexes.indexGreaterThanIndex(row)) {
            const entry = entries[row];
            if (entry.kind === "F") files.push(entry.path);
            else folder = entry;
        }
        return { files: files, folder: folder, count: Number(indexes.count) };
    }
    function updateControls() {
        const selected = selection();
        const singleFolder = selected.count === 1 && selected.folder;
        up.title = view.keyword ? (pending ? "停止" : "返回") : "上一级";
        up.enabled = view.keyword ? !view.cancelled : !pending && directory !== root;
        search.enabled = submit.enabled = scope.enabled = !pending;
        table.enabled = !pending;
        primary.enabled = !pending && Boolean(selected.files.length || singleFolder || view.failed);
        primary.title = selected.files.length > 1 ? "下载 " + selected.files.length + " 项" :
            selected.files.length ? "下载" : singleFolder ? "打开文件夹" : (view.failed ? "重试" : "选择");
        if (!pending && !view.failed) {
            if (view.keyword) {
                const count = entries.length ? "找到 " + entries.length + " 个文件" : "未找到匹配的文件";
                status.stringValue = count + (view.partial ? "，已跳过无权访问的目录。" : "。");
            } else if (selected.folder && selected.files.length)
                status.stringValue = "将下载选中的文件，跳过文件夹。";
            else if (selected.folder && selected.count > 1)
                status.stringValue = "双击文件夹进入，再选择要下载的文件。";
            else status.stringValue = entries.length ? "双击打开，按 ⌘ 或 Shift 可多选文件。" : "这个文件夹是空的。";
        }
    }
    function loadEntries(path, keyword) {
        if (pending) return;
        view = { path: path, keyword: keyword };
        if (!keyword) {
            directory = path;
            search.stringValue = "";
        }
        table.deselectAll($());
        entries = [];
        folderColumn.hidden = !keyword;
        column.width = keyword ? 310 : 632;
        folderColumn.width = 316;
        table.reloadData;
        location.stringValue = keyword ? "在 " + path + " 中搜索「" + keyword + "」" : path;
        location.toolTip = location.stringValue;
        status.stringValue = keyword ? "正在搜索文件名…" : "正在读取…";
        const task = $.NSTask.alloc.init;
        task.launchPath = "/bin/zsh";
        task.arguments = keyword ? ["-f", workerPath, "search0", adbPath, serial, keyword, path] :
            ["-f", workerPath, "list", adbPath, serial, path];
        task.standardInput = $.NSFileHandle.fileHandleWithNullDevice;
        task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
        const output = $.NSFileHandle.fileHandleForWritingAtPath(listingPath);
        try {
            output.truncateFileAtOffset(0);
            task.standardOutput = output;
            if (!task.launchAndReturnError($())) throw new Error("启动失败");
            pending = task;
        } catch (error) {
            view.failed = true;
            status.stringValue = "无法启动读取任务，可重试或取消。";
        } finally {
            output.closeFile;
        }
        updateControls();
        if (pending) {
            timer = $.NSTimer.timerWithTimeIntervalTargetSelectorUserInfoRepeats(
                0.1, rows, "checkListing:", $(), true
            );
            $.NSRunLoop.mainRunLoop.addTimerForMode(timer, $.NSModalPanelRunLoopMode);
        }
    }
    function listingFinished() {
        if (!pending || pending.running) return;
        timer.invalidate;
        timer = null;
        const code = pending.terminationStatus;
        pending = null;
        if (view.cancelled) return loadEntries(directory);
        try {
            view.partial = Boolean(view.keyword) && code === 3;
            if (code !== 0 && !view.partial) throw new Error("目录不可读");
            entries = readEntries(listingPath, view.path, Boolean(view.keyword));
            table.reloadData;
            if (entries.length) table.scrollRowToVisible(0);
        } catch (error) {
            view.failed = true;
            status.stringValue = (view.keyword ? "搜索失败" : "无法打开该目录") + "，请检查连接或权限。";
        }
        updateControls();
        window.makeFirstResponder(view.keyword && !entries.length ? search : table);
    }
    function searchFiles() {
        if (pending) return;
        const keyword = ObjC.unwrap(search.stringValue).trim();
        if (keyword) loadEntries(Number(scope.indexOfSelectedItem) === 0 ? root : directory, keyword);
        else if (view.keyword) loadEntries(directory);
        else window.makeFirstResponder(search);
    }
    function finish(files) {
        selectedFiles = files;
        application.stopModalWithCode(1);
    }
    ObjC.registerSubclass({
        name: "PhoneFileRows", superclass: "NSObject",
        protocols: ["NSTableViewDataSource", "NSTableViewDelegate", "NSWindowDelegate"],
        methods: {
            "numberOfRowsInTableView:": { implementation: function () { return entries.length; } },
            "tableView:objectValueForTableColumn:row:": {
                implementation: function (tableView, col, row) {
                    return $(ObjC.unwrap(col.identifier) === "folder" ? entries[row].folder : entries[row].label);
                }
            },
            "tableViewSelectionDidChange:": { implementation: updateControls },
            "openSelection:": { types: ["void", ["id"]], implementation: function () {
                if (pending) return;
                const selected = selection();
                if (selected.files.length) finish(selected.files);
                else if (selected.count === 1 && selected.folder) loadEntries(selected.folder.path + "/");
                else if (view.failed) loadEntries(view.path, view.keyword);
            } },
            "openRow:": { types: ["void", ["id"]], implementation: function (view) {
                const entry = entries[view.clickedRow];
                if (pending || !entry) return;
                if (entry.kind === "D") loadEntries(entry.path + "/");
                else finish([entry.path]);
            } },
            "searchFiles:": { types: ["void", ["id"]], implementation: searchFiles },
            "goUp:": { types: ["void", ["id"]], implementation: function () {
                if (view.keyword && pending) {
                    view.cancelled = true;
                    if (pending.running) pending.terminate;
                    updateControls();
                } else if (view.keyword) loadEntries(directory);
                else if (directory !== root) loadEntries(directory.replace(/[^/]+\/$/, ""));
            } },
            "cancelPicker:": { types: ["void", ["id"]], implementation: function () {
                application.stopModalWithCode(0);
            } },
            "windowShouldClose:": { implementation: function () {
                application.stopModalWithCode(0);
                return false;
            } },
            "checkListing:": { types: ["void", ["id"]], implementation: listingFinished }
        }
    });
    const rows = $.PhoneFileRows.alloc.init;
    table.dataSource = rows;
    table.delegate = rows;
    table.target = rows;
    table.doubleAction = "openRow:";
    up.target = primary.target = cancel.target = rows;
    search.target = scope.target = submit.target = rows;
    window.delegate = rows;
    window.initialFirstResponder = table;
    if (!$.NSFileManager.defaultManager.createFileAtPathContentsAttributes(listingPath, $(), $()))
        throw new Error("无法创建目录列表暂存文件。");
    loadEntries(directory);
    window.center;
    application.activateIgnoringOtherApps(true);
    window.makeKeyAndOrderFront($());
    try {
        const response = application.runModalForWindow(window);
        return Number(response) === 1 ? selectedFiles : [];
    } finally {
        if (timer) timer.invalidate;
        if (pending && pending.running) pending.terminate;
        window.orderOut($());
    }
}

function run(args) {
    const app = Application.currentApplication();
    app.includeStandardAdditions = true;
    try {
        if (args[0] === "notify" && args.length === 2) {
            app.displayNotification(args[1], { withTitle: "phone 文件传输" });
            return "";
        }
        if (ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey("PHONE_WINDOW_FEEDBACK")) === "1") {
            ObjC.import("AppKit");
            $.NSApplication.sharedApplication.activateIgnoringOtherApps(true);
        }
        if (args[0] === "error" && args.length === 2) {
            app.displayAlert("文件操作未完成", { message: args[1], as: "warning" });
            return "";
        }
        if (args[0] === "folder" && args.length === 1) {
            return app.chooseFolder({ withPrompt: "以后从手机下载的文件存到哪个 Mac 文件夹？" }).toString();
        }
        if (args[0] === "send" && args.length === 2) {
            writeSelection(args[1], chooseMacFiles());
            return "";
        }
        if (args[0] === "get" && args.length === 6) {
            writeSelection(args[5], choosePhoneFiles(args[1], args[2], args[3], args[4]));
            return "";
        }
        throw new Error("文件选择器参数有误。");
    } catch (error) {
        if (error.errorNumber === -128 || error.number === -128) return "";
        throw error;
    }
}
