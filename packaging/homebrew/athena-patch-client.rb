# Homebrew Cask template for the native macOS Athena Patch Client GUI app.
# Publish into a tap repo (e.g., prsloan/homebrew-athena) once a signed/packaged .dmg/.zip release is published.
cask "athena-patch-client" do
  version "0.1.0"
  sha256 "REPLACE_WITH_RELEASE_ARCHIVE_SHA256"

  url "https://github.com/prsloan/AthenaPatchProject/releases/download/v#{version}/AthenaPatchClient-#{version}.zip"
  name "Athena Patch Client"
  desc "Native macOS client for the Athena Patch Interface"
  homepage "https://github.com/prsloan/AthenaPatchProject"

  depends_on macos: ">= :sonoma"

  app "Athena Patch Client.app"

  zap trash: [
    "~/Library/Application Support/AthenaPatch",
    "~/Library/Preferences/com.prsloan.athena-patch-client.plist",
  ]
end
