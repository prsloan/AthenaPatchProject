#!/usr/bin/env bash
# Build all Athena Patch Project release artifacts into dist/ (gitignored).
#
# Outputs:
#   dist/athena-engine.dylib                 (universal arm64 + x86_64)
#   dist/d3d12-fh6.dll                       (Windows x86_64 PE via llvm-mingw)
#   dist/steam_api64-buckshot.dll            (Windows x86_64 PE via llvm-mingw)
#   dist/athena-patch-v<VER>-macos.tar.gz    (headless CLI + games/ manifests)
#   dist/AthenaPatchClient-v<VER>.zip        (packaged Athena Patch Client.app)
#   dist/payloads-manifest.json              (SHA-256 index read by PayloadRepository)
#   dist/SHA256SUMS.txt
#
# Optional environment variables:
#   RELEASE_TAG              (default: v<contents of VERSION>)
#   APPLE_SIGNING_IDENTITY   (default: "-" ad-hoc signing; set Developer ID cert when ready)
#   GITHUB_REPOSITORY        (default: prsloan/AthenaPatchProject)
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
TAG="${RELEASE_TAG:-v$VERSION}"
REPO="${GITHUB_REPOSITORY:-prsloan/AthenaPatchProject}"
SIGN_ID="${APPLE_SIGNING_IDENTITY:--}"
OUT="$ROOT/dist"

rm -rf "$OUT"
mkdir -p "$OUT"

echo "=== [1/5] Building native macOS & Windows runtime payloads ==="
bash "$ROOT/scripts/build-engine.sh" "$OUT/athena-engine.dylib"
bash "$ROOT/scripts/build-fh6-d3d12.sh" "$OUT/d3d12-fh6.dll"
bash "$ROOT/scripts/build-fh5-d3d12.sh" "$OUT/d3d12-fh5.dll"
bash "$ROOT/scripts/build-buckshot-proxy.sh" "$OUT/steam_api64-buckshot.dll"
bash "$ROOT/scripts/build-resampledmo-proxy.sh" "$OUT/resampledmo-x86.dll"
if [[ -d "$ROOT/runtime/build/msfs2024" ]]; then
    echo "Packaging staged MSFS 2024 runner stack -> $OUT/msfs2024-fex-stack.tar.gz"
    (cd "$ROOT/runtime/build/msfs2024" && shasum -a 256 -c --quiet "$ROOT/runtime/msfs2024/stack-checksums.sha256")
    tar -czf "$OUT/msfs2024-fex-stack.tar.gz" -C "$ROOT/runtime/build" msfs2024
fi

echo "=== [2/5] Building release Swift products (athena-patch + AthenaPatchClient) ==="
cd "$ROOT"
swift build -c release -Xswiftc -warnings-as-errors

BIN_DIR="$(swift build -c release --show-bin-path)"

echo "=== [3/5] Packaging headless CLI tarball ==="
CLI_STAGE="$OUT/stage-cli"
mkdir -p "$CLI_STAGE/bin" "$CLI_STAGE/share/athena-patch"
cp "$BIN_DIR/athena-patch" "$CLI_STAGE/bin/athena-patch"
cp -R "$ROOT/games" "$CLI_STAGE/share/athena-patch/games"
cp "$ROOT/LICENSE" "$ROOT/CREDITS.md" "$CLI_STAGE/"
codesign --force --sign "$SIGN_ID" "$CLI_STAGE/bin/athena-patch" 2>/dev/null || true
tar -czf "$OUT/athena-patch-${TAG}-macos.tar.gz" -C "$CLI_STAGE" .
rm -rf "$CLI_STAGE"

echo "=== [4/5] Packaging Athena Patch Client.app bundle ==="
APP_BUNDLE="$OUT/Athena Patch Client.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/AthenaPatchClient" "$APP_BUNDLE/Contents/MacOS/AthenaPatchClient"
cp -R "$ROOT/games" "$APP_BUNDLE/Contents/Resources/games"
cp "$ROOT/LICENSE" "$ROOT/CREDITS.md" "$APP_BUNDLE/Contents/Resources/"
if [[ -f "$ROOT/assets/AppIcon.svg" ]]; then
    bash "$ROOT/scripts/build-icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Athena Patch Client</string>
    <key>CFBundleDisplayName</key>
    <string>Athena Patch Client</string>
    <key>CFBundleIdentifier</key>
    <string>com.prsloan.athena-patch-client</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleExecutable</key>
    <string>AthenaPatchClient</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Athena Patch launches ATC voice clients such as vPilot (Audio for VATSIM) that require microphone access for radio transmission.</string>
</dict>
</plist>
EOF

codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE" 2>/dev/null || true
(cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent "Athena Patch Client.app" "AthenaPatchClient-${TAG}.zip")
rm -rf "$APP_BUNDLE"

echo "=== [5/5] Generating payloads-manifest.json and SHA256SUMS.txt ==="
python3 - "$OUT" "$VERSION" "$TAG" "$REPO" <<'PY'
import datetime, hashlib, json, pathlib, sys

out = pathlib.Path(sys.argv[1])
version, tag, repo = sys.argv[2], sys.argv[3], sys.argv[4]
payload_names = ["athena-engine.dylib", "d3d12-fh6.dll", "d3d12-fh5.dll", "steam_api64-buckshot.dll", "resampledmo-x86.dll"]
if (out / "msfs2024-fex-stack.tar.gz").is_file():
    payload_names.append("msfs2024-fex-stack.tar.gz")

artifacts = {}
for name in payload_names:
    p = out / name
    data = p.read_bytes()
    artifacts[name] = {
        "fileName": name,
        "url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
        "sha256": hashlib.sha256(data).hexdigest(),
        "sizeBytes": len(data),
    }

manifest = {
    "version": version,
    "releaseTag": tag,
    "generatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "artifacts": artifacts,
}
(out / "payloads-manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")

checksum_lines = []
for f in sorted(out.iterdir()):
    if f.is_file() and f.name != "SHA256SUMS.txt":
        h = hashlib.sha256(f.read_bytes()).hexdigest()
        checksum_lines.append(f"{h}  {f.name}")
(out / "SHA256SUMS.txt").write_text("\n".join(checksum_lines) + "\n", encoding="utf-8")
print("Generated payloads-manifest.json and SHA256SUMS.txt")
PY

echo "=== Release artifacts ready in $OUT ==="
ls -lh "$OUT"
