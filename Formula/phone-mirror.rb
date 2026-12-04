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
    assert_match "--trackpad=wheel", help
    assert_match "scrcpy 5.0.1", shell_output("#{libexec}/phone-scrcpy-touch --version")
    assert_path_exists libexec/"scrcpy-server"
    assert_predicate libexec/"phone-hotkeys", :executable?
    assert_path_exists libexec/"phone-picker.js"
    assert_path_exists libexec/"phone-transfer.zsh"
  end
end
