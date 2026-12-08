# Homebrew Cask template for the native macOS Athena Patch Client GUI app.
# Publish into a tap repo (e.g., prsloan/homebrew-athena) once v0.1.0 is tagged on main.
cask "athena-patch-client" do
  version "0.1.0"
  sha256 "REPLACE_WITH_RELEASE_ZIP_SHA256"

  url "https://github.com/prsloan/AthenaPatchProject/releases/download/v#{version}/AthenaPatchClient-v#{version}.zip"
  name "Athena Patch Client"
  desc "Native macOS client for the Athena Patch Interface"
  homepage "https://github.com/prsloan/AthenaPatchProject"

  depends_on macos: ">= :sonoma"

  app "Athena Patch Client.app"

  caveats <<~EOS
    Until Apple Developer ID notarization is enabled, clear macOS quarantine on first launch:
      xattr -dr com.apple.quarantine "/Applications/Athena Patch Client.app"
  EOS

  zap trash: [
    "~/Library/Application Support/AthenaPatch",
    "~/Library/LaunchAgents/com.prsloan.athena-patch.update-checker.plist",
    "~/Library/Preferences/com.prsloan.athena-patch-client.plist",
  ]
end
