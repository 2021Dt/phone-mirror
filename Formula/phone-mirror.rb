class PhoneMirror < Formula
  desc "Mirror Android devices and transfer files from macOS"
  homepage "https://github.com/2021Dt/phone-mirror"
  url "https://github.com/2021Dt/phone-mirror/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "bb82daabaf3500e2fb1f574993d1d31b7e0e257719f5c0686b70e2a05523e239"

  depends_on "meson" => :build
  depends_on "ninja" => :build
  depends_on "pkgconf" => :build
  depends_on "ffmpeg"
  depends_on "libusb"
  depends_on :macos
  depends_on "scrcpy"
  depends_on "sdl3"

  # The stable 0.3.0 archive predates the image clipboard helpers.
  head do
    url "https://github.com/2021Dt/phone-mirror.git", branch: "main"
    depends_on "openjdk@21" => :build

    resource "android-api" do
      url "https://repo.maven.apache.org/maven2/com/google/android/android/4.1.1.4/android-4.1.1.4.jar", using: :nounzip
      sha256 "84072541cbb711eff89f7277100ff854929a446dba7ceb1b195c340e0b4fd3cb"
    end

    resource "r8" do
      url "https://dl.google.com/dl/android/maven2/com/android/tools/r8/8.9.35/r8-8.9.35.jar", using: :nounzip
      sha256 "204b2fc2b0f4e888dc0ef748b58090def1bf4185068d36abbb94841dbc7107a8"
    end
  end

  # scrcpy's client and server use a version-specific control protocol.
  resource "scrcpy-source" do
    url "https://github.com/Genymobile/scrcpy/archive/refs/tags/v5.0.1.tar.gz"
    sha256 "a24b996ac23d0f674d3237c00b39a97829d8acbe9e1657a6c216fd51ea488ee5"
  end

  resource "scrcpy-server" do
    url "https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/scrcpy-server-v5.0.1", using: :nounzip
    sha256 "764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536"
  end

  def install
    trackpad = buildpath/"trackpad"
    resource("scrcpy-source").stage do
      system "/usr/bin/patch", "-p1", "-i", trackpad/"scrcpy-5.0.1.patch"
      cp [trackpad/"phone_trackpad.m", trackpad/"phone_trackpad.h"], "app/src"
      if build.head?
        clipboard = buildpath/"clipboard"
        system "/usr/bin/patch", "-p1", "-i", clipboard/"scrcpy-5.0.1.patch"
        cp [trackpad/"phone_input.m", trackpad/"phone_input.h"], "app/src"
        cp [clipboard/"phone_image.m", clipboard/"phone_image.h", clipboard/"image_io.h"], "app/src"
        java = Pathname("server/src/main/java/com/genymobile/scrcpy")
        cp [java/"control/DeviceMessageWriter.java", java/"control/DeviceMessage.java",
            java/"control/ControlProtocolException.java", java/"util/StringUtils.java"], buildpath
      end
      system "meson", "setup", "build", "-Dcompile_server=false", "-Dportable=true", *std_meson_args
      system "meson", "compile", "-C", "build", "scrcpy"
      libexec.install "build/app/scrcpy" => "phone-scrcpy-touch"
      libexec.install "app/data/scrcpy.png", "app/data/disconnected.png"
      (pkgshare/"licenses").install "LICENSE" => "scrcpy-LICENSE"
    end
    resource("scrcpy-server").stage do
      libexec.install "scrcpy-server-v5.0.1" => "scrcpy-server"
    end

    system ENV.cc, "-Os", "-fobjc-arc", "phone-hotkeys.m",
           "-framework", "AppKit", "-framework", "Carbon", "-o", "phone-hotkeys"
    if build.head?
      system ENV.cc, "-Os", "phone-adb-log.c", "-o", "phone-adb-log"
      system ENV.cc, "-Os", "-fobjc-arc", "phone-pasteboard.m",
             "-framework", "AppKit", "-framework", "ImageIO", "-framework", "UniformTypeIdentifiers",
             "-o", "phone-pasteboard"
      resource("android-api").stage { cp Dir["*.jar"].fetch(0), buildpath/"android.jar" }
      resource("r8").stage { cp Dir["*.jar"].fetch(0), buildpath/"r8.jar" }
      jdk = Formula["openjdk@21"].opt_bin
      system jdk/"javac", "--release", "8", "-d", ".", "-cp", "android.jar",
             "PhoneClipboard.java", "clipboard/ClipboardManager.java", "clipboard/ClipboardSync.java",
             "DeviceMessageWriter.java", "DeviceMessage.java", "ControlProtocolException.java", "StringUtils.java"
      system jdk/"java", "-cp", "r8.jar", "clipboard/BuildServer.java",
             libexec/"scrcpy-server", "phone-scrcpy-server.jar"
      system jdk/"java", "-cp", "r8.jar", "com.android.tools.r8.D8", "--min-api", "23",
             "--lib", "android.jar", "--output", "phone-clipboard.jar", "PhoneClipboard.class"
      libexec.install "phone-adb-log", "phone-pasteboard", "phone-clipboard.jar", "phone-scrcpy-server.jar"
    end
    libexec.install "phone.zsh", "phone-transfer.zsh", "phone-picker.js", "phone-hotkeys"
    (libexec/"phone.zsh").chmod 0755
    bin.install_symlink libexec/"phone.zsh" => "phone"
  end

  def caveats
    <<~EOS
      If adb is missing, install it with:
        brew install --cask android-platform-tools
    EOS
  end

  test do
    help = shell_output("#{bin}/phone -h")
    assert_match "phone get", help
    if build.head?
      assert_match "phone clip screen", help
      assert_match "phone clip text", help
      assert_match "--no-clipboard-autosync", help
      assert_match "--no-image-autosync", help
      assert_match "phone search", help
      assert_match "--keyboard=mac", help
      assert_predicate libexec/"phone-adb-log", :executable?
      assert_predicate libexec/"phone-pasteboard", :executable?
      assert_path_exists libexec/"phone-clipboard.jar"
      assert_path_exists libexec/"phone-scrcpy-server.jar"
    end
    assert_match "--trackpad=wheel", help
    assert_match "scrcpy 5.0.1", shell_output("#{libexec}/phone-scrcpy-touch --version")
    assert_path_exists libexec/"scrcpy-server"
    assert_predicate libexec/"phone-hotkeys", :executable?
    assert_path_exists libexec/"phone-picker.js"
    assert_path_exists libexec/"phone-transfer.zsh"
  end
end
