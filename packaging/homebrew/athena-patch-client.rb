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

  # Releases built with APPLE_SIGNING_IDENTITY and notary credentials (see scripts/build-release.sh)
  # are Developer ID signed, notarized, and stapled, and need no quarantine workaround. Keep this
  # caveat only while publishing ad-hoc signed pre-releases; delete it for the first notarized tag.
  caveats <<~EOS
    If macOS reports that this pre-release build cannot be verified, it was not notarized.
    Clear the quarantine flag once after installing:
      xattr -dr com.apple.quarantine "/Applications/Athena Patch Client.app"
  EOS

  zap trash: [
    "~/Library/Application Support/AthenaPatch",
    "~/Library/LaunchAgents/com.prsloan.athena-patch.update-checker.plist",
    "~/Library/Preferences/com.prsloan.athena-patch-client.plist",
  ]
end
