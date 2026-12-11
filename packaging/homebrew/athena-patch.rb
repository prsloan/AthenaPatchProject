# Rendered by scripts/render-homebrew.sh from packaging/homebrew/ in prsloan/AthenaPatchProject.
# Edit the template there, not the copy in the tap.
class AthenaPatch < Formula
  desc "Headless patching interface and CLI for Windows games on Apple Silicon"
  homepage "https://github.com/prsloan/AthenaPatchProject"
  url "https://github.com/prsloan/AthenaPatchProject/releases/download/@TAG@/athena-patch-@TAG@-macos.tar.gz"
  sha256 "@CLI_SHA256@"
  license "GPL-3.0-or-later"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  def install
    # The release tarball holds a Developer ID signed, notarized binary; nothing is compiled here.
    bin.install "bin/athena-patch"
    pkgshare.install "share/athena-patch/games"
  end

  def caveats
    <<~EOS
      Athena Patch needs CrossOver and NotProton 1.3.0 or newer.

      Quick start:
        athena-patch doctor              # Check what is installed and what is missing
        athena-patch fetch-payloads      # Download SHA-256 verified release payloads
        athena-patch install-hook        # Register Athena Patch's NotProton plugin
        athena-patch status --all        # Inspect detected Steam games
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/athena-patch --version")
  end
end
