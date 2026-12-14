# Rendered by scripts/render-homebrew.sh from packaging/homebrew/ in prsloan/AthenaPatchProject.
# Edit the template there, not the copy in the tap.
cask "athena-patch-client" do
  version "@VERSION@"
  sha256 "@APP_SHA256@"

  url "https://github.com/prsloan/AthenaPatchProject/releases/download/v#{version}/AthenaPatchClient-v#{version}.zip"
  name "Athena Patch Client"
  desc "Patching client for Windows games run through CrossOver and NotProton"
  homepage "https://github.com/prsloan/AthenaPatchProject"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Athena Patch Client.app"
  binary "#{appdir}/Athena Patch Client.app/Contents/MacOS/athena-patch"

  uninstall quit: "com.prsloan.athena-patch-client"

  zap trash: [
    "~/Library/Application Support/AthenaPatch",
    "~/Library/LaunchAgents/com.prsloan.athena-patch.telemetry-bridge.plist",
    "~/Library/LaunchAgents/com.prsloan.athena-patch.update-checker.plist",
    "~/Library/Preferences/com.prsloan.athena-patch-client.plist",
  ]

  caveats <<~EOS
    Athena Patch needs CrossOver and NotProton 1.3.0 or newer.
    Open the app: it installs the Athena hook into NotProton by itself, and
    System Readiness in the sidebar lists anything still missing.
    Then quit Steam, pick a game and choose Apply Latest Patch.
  EOS
end
