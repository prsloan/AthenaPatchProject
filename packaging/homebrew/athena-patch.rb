# Homebrew Formula template for the headless Athena Patch Interface CLI (`athena-patch`).
# Publish into a tap repo (e.g., prsloan/homebrew-athena) once v0.1.0 is tagged on main.
class AthenaPatch < Formula
  desc "Headless patching interface and CLI for Windows games on Apple Silicon"
  homepage "https://github.com/prsloan/AthenaPatchProject"
  url "https://github.com/prsloan/AthenaPatchProject/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "REPLACE_WITH_SOURCE_TARBALL_SHA256"
  license "GPL-3.0-or-later"

  depends_on macos: :sonoma
  depends_on xcode: ["15.3", :build]

  def install
    system "swift", "build", "--disable-sandbox", "-c", "release", "--product", "athena-patch"
    bin.install ".build/release/athena-patch"
    pkgshare.install "games"
  end

  def caveats
    <<~EOS
      Game manifests are installed automatically to #{pkgshare}/games.

      Quick start:
        athena-patch fetch-payloads      # Download SHA-256 verified release payloads
        athena-patch install-hook        # Register Athena Patch's NotProton plugin
        athena-patch status --all        # Inspect detected Steam games
    EOS
  end

  test do
    assert_match "athena-patch", shell_output("#{bin}/athena-patch --version")
  end
end
