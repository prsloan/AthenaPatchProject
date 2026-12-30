#!/usr/bin/env bash
# Build all Athena Patch Project release artifacts into dist/ (gitignored).
#
# Outputs:
#   dist/athena-engine.dylib                 (universal arm64 + x86_64)
#   dist/athena-winemac.dylib                (universal arm64 + x86_64)
#   dist/athena-pipeline-cache.dylib         (universal arm64 + x86_64; upstream MacGameFix, needs the macOS 26 SDK)
#   dist/athena-fh6-plugin.dll               (Windows x86_64 PE via llvm-mingw; FH6 fixes as a NotProton plugin)
#   dist/d3d12-fh6.dll, dist/d3d12-fh5.dll   (Windows x86_64 PE via llvm-mingw)
#   dist/steam_api64-buckshot.dll            (Windows x86_64 PE via llvm-mingw)
#   dist/steam_api64-aot3.dll                (Windows x86_64 PE via llvm-mingw)
#   dist/amd_ags_x64-katana.dll              (Windows x86_64 PE via llvm-mingw; upstream MacGameFix)
#   dist/mgvf-asf-reader.dll                 (Windows x86_64 PE + static FFmpeg; upstream MacGameFix)
#   dist/mgvf-asf-reader-LICENCES.md         (LGPL/FFmpeg notice; placed by build-mgvf-asf-reader.sh)
#   dist/mgvf-own-decoder-first.txt          (bridge marker file; placed by build-katana-video-bridge.sh)
#   dist/resampledmo-x86.dll                 (Windows x86 PE via llvm-mingw)
#   dist/msfs2024-fex-stack.tar.gz           (MSFS 2024 graphics/FEX + 41303 stack; see ATHENA_MSFS2024_STACK)
#   dist/msfs2024-fex-41428-stack.tar.gz     (MSFS 2024 CrossOver 41428 Wine overlay; see ATHENA_MSFS2024_STACK)
#   dist/athena-patch-v<VER>-macos.tar.gz    (headless CLI + games/ manifests)
#   dist/AthenaPatchClient-v<VER>.zip        (packaged Athena Patch Client.app, CLI embedded)
#   dist/AthenaPatchClient-v<VER>.dmg        (the same app on a disk image, for drag-and-drop installs)
#   dist/release-notes/install.md            (install instructions the release workflow puts above
#                                             GitHub's generated notes; not a release asset)
#   dist/payloads-manifest.json              (SHA-256 index read by PayloadRepository)
#   dist/SHA256SUMS.txt
#
# Optional environment variables:
#   RELEASE_TAG              (default: v<contents of VERSION>)
#   GITHUB_REPOSITORY        (default: prsloan/AthenaPatchProject)
#   ATHENA_DIST_DIR          (default: <repo>/dist; the directory is emptied first)
#   ATHENA_BUILD_NUMBER      (default: numeric prefix of VERSION, e.g. 0.2.0 for 0.2.0-rc.1; becomes CFBundleVersion)
#   ATHENA_MSFS2024_STACK    Where msfs2024-fex-stack.tar.gz comes from. The stack is prebuilt and
#                            cannot be compiled here.
#                              auto    (default) pack runtime/build/msfs2024 when it is staged,
#                                      otherwise download the archive pinned in
#                                      runtime/msfs2024/stack-archive.pin. If that download fails
#                                      the build continues without the archive.
#                              pinned  always ship the pinned archive, byte for byte, and fail the
#                                      build if it cannot be downloaded and verified. Releases use
#                                      this so a release is never published without the stack.
#                              skip    leave the archive out.
#
# Code signing:
#   APPLE_SIGNING_IDENTITY   Unset or "-" produces an ad-hoc signature for local use. Set it to a
#                            "Developer ID Application: Name (TEAMID)" identity to sign with the
#                            Hardened Runtime, a secure timestamp, and the client entitlements.
#
# Notarization (requires a Developer ID identity; pick ONE credential style):
#   APPLE_NOTARY_PROFILE     Name of a keychain profile created once with
#                            `xcrun notarytool store-credentials`.
#   APPLE_NOTARY_KEY_PATH    Path to an App Store Connect API key (.p8), together with
#   APPLE_NOTARY_KEY_ID      its key ID and
#   APPLE_NOTARY_ISSUER_ID   its issuer ID. Intended for CI.
#   When neither is set the build is signed but not notarized.
#
# A signing or notarization failure aborts the build: a release artifact is never produced with
# a weaker signature than the one that was asked for.
#
# Part of Athena Patch -- https://github.com/prsloan/AthenaPatchProject
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
TAG="${RELEASE_TAG:-v$VERSION}"
[[ "$VERSION" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "error: invalid VERSION '$VERSION'" >&2; exit 2; }
[[ "$TAG" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "error: invalid RELEASE_TAG '$TAG'" >&2; exit 2; }
REPO="${GITHUB_REPOSITORY:-prsloan/AthenaPatchProject}"
SIGN_ID="${APPLE_SIGNING_IDENTITY:--}"
BUILD_NUMBER="${ATHENA_BUILD_NUMBER:-${VERSION%%-*}}"
OUT="${ATHENA_DIST_DIR:-$ROOT/dist}"
MSFS_STACK_MODE="${ATHENA_MSFS2024_STACK:-auto}"
case "$MSFS_STACK_MODE" in
    auto|pinned|skip) ;;
    *) echo "error: ATHENA_MSFS2024_STACK must be auto, pinned or skip (got '$MSFS_STACK_MODE')." >&2; exit 2 ;;
esac
ENTITLEMENTS="$ROOT/packaging/macos/AthenaPatchClient.entitlements"
CLIENT_BUNDLE_ID="com.prsloan.athena-patch-client"
CLI_BUNDLE_ID="com.prsloan.athena-patch"

# --- Signing & notarization helpers -------------------------------------------------------------

NOTARIZE=0
NOTARY_ARGS=()
if [[ -n "${APPLE_NOTARY_PROFILE:-}" ]]; then
    NOTARIZE=1
    NOTARY_ARGS=(--keychain-profile "$APPLE_NOTARY_PROFILE")
elif [[ -n "${APPLE_NOTARY_KEY_PATH:-}" ]]; then
    : "${APPLE_NOTARY_KEY_ID:?APPLE_NOTARY_KEY_ID is required with APPLE_NOTARY_KEY_PATH}"
    : "${APPLE_NOTARY_ISSUER_ID:?APPLE_NOTARY_ISSUER_ID is required with APPLE_NOTARY_KEY_PATH}"
    NOTARIZE=1
    NOTARY_ARGS=(--key "$APPLE_NOTARY_KEY_PATH" --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID")
fi

if [[ "$NOTARIZE" == 1 && "$SIGN_ID" == "-" ]]; then
    echo "error: notarization credentials were provided but APPLE_SIGNING_IDENTITY is not set." >&2
    echo "       Apple only notarizes code signed with a Developer ID Application identity." >&2
    exit 1
fi

# sign <path> [extra codesign arguments...]
# Ad-hoc when no identity is configured; otherwise Developer ID + Hardened Runtime + timestamp.
sign() {
    local target="$1"
    shift
    if [[ "$SIGN_ID" == "-" ]]; then
        codesign --force --sign - "$@" "$target"
    else
        codesign --force --sign "$SIGN_ID" --options runtime --timestamp "$@" "$target"
    fi
}

# notarize <zip> -- submits to Apple's notary service and fails unless the verdict is "Accepted".
notarize() {
    local archive="$1" result status
    echo "Submitting $(basename "$archive") to the Apple notary service (this can take several minutes)..."
    # Do not let `set -e` end the script here: a rejected or failed submission must reach the
    # message below, which is the only place the notary response (and its submission id) is shown.
    result="$(xcrun notarytool submit "$archive" "${NOTARY_ARGS[@]}" --wait --output-format json 2>&1)" || true
    status="$(printf '%s' "$result" | /usr/bin/plutil -extract status raw -o - - 2>/dev/null)" || status="unknown"
    if [[ "$status" != "Accepted" ]]; then
        echo "error: notarization of $(basename "$archive") returned '$status':" >&2
        echo "$result" >&2
        echo "       Inspect the log with: xcrun notarytool log <submission-id> <credentials>" >&2
        exit 1
    fi
    echo "Notarization accepted for $(basename "$archive")."
}

# create_disk_image <source folder> <volume name> <output.dmg>
# hdiutil fails now and then with "Resource busy" on a machine that is indexing the new volume
# (hosted CI runners in particular), so try a few times before giving up.
# Newer macOS prints a deprecation warning that points at `diskutil image create`; hdiutil is kept
# because the release runner's macOS does not have that command yet.
create_disk_image() {
    local source="$1" volume="$2" output="$3" attempt
    for attempt in 1 2 3; do
        if hdiutil create -volname "$volume" -srcfolder "$source" -fs HFS+ -format UDZO -ov "$output" >/dev/null; then
            return 0
        fi
        echo "note: hdiutil create failed (attempt $attempt of 3); retrying..." >&2
        sleep 3
    done
    echo "error: could not create $(basename "$output")." >&2
    exit 1
}

# The output directory is emptied below, so refuse anything that is not a dedicated build folder.
case "$OUT" in
    /|"$HOME"|"$ROOT"|"")
        echo "error: refusing to use '$OUT' as the dist directory (it would be deleted)." >&2
        exit 1
        ;;
esac
rm -rf "$OUT"
mkdir -p "$OUT"

echo "=== [1/5] Building native macOS & Windows runtime payloads ==="
bash "$ROOT/scripts/build-engine.sh" "$OUT/athena-engine.dylib"
bash "$ROOT/scripts/build-winemac-hooks.sh" "$OUT/athena-winemac.dylib"
bash "$ROOT/scripts/build-pipeline-cache.sh" "$OUT/athena-pipeline-cache.dylib"
if [[ "$SIGN_ID" != "-" ]]; then
    # build-engine.sh, build-winemac-hooks.sh, and build-pipeline-cache.sh leave ad-hoc signatures;
    # re-sign so the published SHA-256 covers the Developer ID signatures that ship.
    for dylib in athena-engine.dylib athena-winemac.dylib athena-pipeline-cache.dylib; do
        codesign --force --sign "$SIGN_ID" --timestamp "$OUT/$dylib"
    done
fi
bash "$ROOT/scripts/build-fh6-d3d12.sh" "$OUT/d3d12-fh6.dll"
bash "$ROOT/scripts/build-fh6-plugin.sh" "$OUT/athena-fh6-plugin.dll"
bash "$ROOT/scripts/build-fh5-d3d12.sh" "$OUT/d3d12-fh5.dll"
bash "$ROOT/scripts/build-buckshot-proxy.sh" "$OUT/steam_api64-buckshot.dll"
bash "$ROOT/scripts/build-aot3-proxy.sh" "$OUT/steam_api64-aot3.dll"
bash "$ROOT/scripts/build-katana-video-bridge.sh" "$OUT/amd_ags_x64-katana.dll"
bash "$ROOT/scripts/build-mgvf-asf-reader.sh" "$OUT/mgvf-asf-reader.dll"
bash "$ROOT/scripts/build-resampledmo-proxy.sh" "$OUT/resampledmo-x86.dll"
MSFS_STACK_ARCHIVE="$OUT/msfs2024-fex-stack.tar.gz"
MSFS_STACK_41428_ARCHIVE="$OUT/msfs2024-fex-41428-stack.tar.gz"
if [[ "$MSFS_STACK_MODE" == "skip" ]]; then
    echo "note: ATHENA_MSFS2024_STACK=skip; this build will NOT contain MSFS 2024 stack archives." >&2
elif [[ "$MSFS_STACK_MODE" == "pinned" ]]; then
    # A failure here ends the build (set -e): a release must not go out without the stacks.
    bash "$ROOT/scripts/fetch-msfs2024-stack.sh" "$MSFS_STACK_ARCHIVE"
    bash "$ROOT/scripts/fetch-msfs2024-stack.sh" --variant 41428 "$MSFS_STACK_41428_ARCHIVE"
else
    if [[ -d "$ROOT/runtime/build/msfs2024" ]]; then
        echo "Packaging staged MSFS 2024 runner stack -> $MSFS_STACK_ARCHIVE"
        (cd "$ROOT/runtime/build/msfs2024" && shasum -a 256 -c --quiet "$ROOT/runtime/msfs2024/stack-checksums.sha256")
        # Neutral owner and no macOS metadata, so the archive does not carry the builder's account name.
        COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname root --gname wheel \
            -czf "$MSFS_STACK_ARCHIVE" -C "$ROOT/runtime/build" msfs2024
    elif ! bash "$ROOT/scripts/fetch-msfs2024-stack.sh" "$MSFS_STACK_ARCHIVE"; then
        rm -f "$MSFS_STACK_ARCHIVE"
        echo "note: the pinned MSFS 2024 runner stack could not be downloaded and runtime/build/msfs2024 is" >&2
        echo "      not staged; this build will NOT contain msfs2024-fex-stack.tar.gz." >&2
        echo "      Set ATHENA_MSFS2024_STACK=pinned to make this an error." >&2
    fi

    if [[ -d "$ROOT/runtime/build/msfs2024-41428" ]]; then
        echo "Packaging staged MSFS 2024 41428 overlay -> $MSFS_STACK_41428_ARCHIVE"
        (cd "$ROOT/runtime/build/msfs2024-41428" && shasum -a 256 -c --quiet "$ROOT/runtime/msfs2024/stack-41428-checksums.sha256")
        COPYFILE_DISABLE=1 tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --uname root --gname wheel \
            -czf "$MSFS_STACK_41428_ARCHIVE" -C "$ROOT/runtime/build" msfs2024-41428
    elif ! bash "$ROOT/scripts/fetch-msfs2024-stack.sh" --variant 41428 "$MSFS_STACK_41428_ARCHIVE"; then
        rm -f "$MSFS_STACK_41428_ARCHIVE"
        echo "note: the pinned MSFS 2024 41428 overlay could not be downloaded and runtime/build/msfs2024-41428 is" >&2
        echo "      not staged; this build will NOT contain msfs2024-fex-41428-stack.tar.gz." >&2
        echo "      Set ATHENA_MSFS2024_STACK=pinned to make this an error." >&2
    fi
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
cp -R "$ROOT/locales" "$CLI_STAGE/share/athena-patch/locales"
cp "$ROOT/LICENSE" "$ROOT/CREDITS.md" "$CLI_STAGE/"
sign "$CLI_STAGE/bin/athena-patch" --identifier "$CLI_BUNDLE_ID"
codesign --verify --strict "$CLI_STAGE/bin/athena-patch"
if [[ "$NOTARIZE" == 1 ]]; then
    # A bare executable cannot carry a stapled ticket; notarizing still registers it with
    # Gatekeeper's online check.
    CLI_NOTARY_ZIP="$OUT/.athena-patch-notarize.zip"
    ditto -c -k "$CLI_STAGE/bin/athena-patch" "$CLI_NOTARY_ZIP"
    notarize "$CLI_NOTARY_ZIP"
    rm -f "$CLI_NOTARY_ZIP"
fi
tar -czf "$OUT/athena-patch-${TAG}-macos.tar.gz" -C "$CLI_STAGE" .

echo "=== [4/5] Packaging Athena Patch Client.app bundle ==="
APP_NAME="Athena Patch Client.app"
APP_BUNDLE="$OUT/$APP_NAME"
APP_ZIP="$OUT/AthenaPatchClient-${TAG}.zip"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/AthenaPatchClient" "$APP_BUNDLE/Contents/MacOS/AthenaPatchClient"
# Embed the CLI so the opt-in background update checker never depends on a separate Homebrew install.
cp "$CLI_STAGE/bin/athena-patch" "$APP_BUNDLE/Contents/MacOS/athena-patch"
rm -rf "$CLI_STAGE"
cp -R "$ROOT/games" "$APP_BUNDLE/Contents/Resources/games"
cp -R "$ROOT/locales" "$APP_BUNDLE/Contents/Resources/locales"
cp "$ROOT/LICENSE" "$ROOT/CREDITS.md" "$APP_BUNDLE/Contents/Resources/"
if [[ -f "$ROOT/assets/AppIcon.svg" ]]; then
    bash "$ROOT/scripts/build-icon.sh" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleName</key>
    <string>Athena Patch Client</string>
    <key>CFBundleDisplayName</key>
    <string>Athena Patch Client</string>
    <key>CFBundleIdentifier</key>
    <string>${CLIENT_BUNDLE_ID}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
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
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © $(date +%Y) Athena Patch Project contributors. Licensed under GPL-3.0-or-later.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Athena Patch launches ATC voice clients such as vPilot (Audio for VATSIM) that require microphone access for radio transmission.</string>
</dict>
</plist>
EOF
plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null

# Sign inside-out (nested helper first, then the bundle). `codesign --deep` is deliberately not
# used: Apple discourages it for signing because it applies one set of options to all nested code.
sign "$APP_BUNDLE/Contents/MacOS/athena-patch" --identifier "$CLI_BUNDLE_ID"
sign "$APP_BUNDLE" --entitlements "$ENTITLEMENTS"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

(cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent "$APP_NAME" "$APP_ZIP")
if [[ "$NOTARIZE" == 1 ]]; then
    notarize "$APP_ZIP"
    # Staple the ticket so the app passes Gatekeeper offline, then re-zip the stapled bundle.
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    rm -f "$APP_ZIP"
    (cd "$OUT" && ditto -c -k --sequesterRsrc --keepParent "$APP_NAME" "$APP_ZIP")
fi

# The disk image holds the finished (and, when notarized, stapled) app beside a link to
# /Applications, which is the install most Mac users expect: open it and drag the app across.
APP_DMG="$OUT/AthenaPatchClient-${TAG}.dmg"
DMG_STAGE="$OUT/stage-dmg"
mkdir -p "$DMG_STAGE"
ditto "$APP_BUNDLE" "$DMG_STAGE/$APP_NAME"
ln -s /Applications "$DMG_STAGE/Applications"
create_disk_image "$DMG_STAGE" "Athena Patch Client" "$APP_DMG"
rm -rf "$DMG_STAGE" "$APP_BUNDLE"
if [[ "$SIGN_ID" != "-" ]]; then
    # A disk image takes a plain Developer ID signature: the Hardened Runtime applies to code only.
    codesign --force --sign "$SIGN_ID" --timestamp "$APP_DMG"
    codesign --verify --strict "$APP_DMG"
fi
if [[ "$NOTARIZE" == 1 ]]; then
    notarize "$APP_DMG"
    # Stapled as well, so Gatekeeper accepts the image itself offline, not only the app inside it.
    xcrun stapler staple "$APP_DMG"
    xcrun stapler validate "$APP_DMG"
fi
hdiutil verify -quiet "$APP_DMG"

echo "=== [5/5] Generating payloads-manifest.json and SHA256SUMS.txt ==="
python3 - "$OUT" "$VERSION" "$TAG" "$REPO" "$ROOT" <<'PY'
import datetime, hashlib, json, pathlib, sys

out = pathlib.Path(sys.argv[1])
version, tag, repo, root = sys.argv[2], sys.argv[3], sys.argv[4], pathlib.Path(sys.argv[5])
payload_names = [
    "athena-engine.dylib",
    "athena-winemac.dylib",
    "athena-pipeline-cache.dylib",
    "athena-fh6-plugin.dll",
    "d3d12-fh6.dll",
    "d3d12-fh5.dll",
    "steam_api64-buckshot.dll",
    "steam_api64-aot3.dll",
    "amd_ags_x64-katana.dll",
    "mgvf-asf-reader.dll",
    "mgvf-asf-reader-LICENCES.md",
    "mgvf-own-decoder-first.txt",
    "resampledmo-x86.dll",
]
if (out / "msfs2024-fex-stack.tar.gz").is_file():
    payload_names.append("msfs2024-fex-stack.tar.gz")
if (out / "msfs2024-fex-41428-stack.tar.gz").is_file():
    payload_names.append("msfs2024-fex-41428-stack.tar.gz")

source_inputs = {
    "athena-engine.dylib": [
        "runtime/engine-hooks",
        "runtime/common/profile_loader.h",
        "runtime/common/notproton_plugin.h",
        "legacy/fixes/d3dmetal-hookable",
        "scripts/build-engine.sh",
        "scripts/lib/universal-clang.sh",
    ],
    "athena-winemac.dylib": [
        "runtime/winemac-hooks",
        "runtime/common/notproton_plugin.h",
        "scripts/build-winemac-hooks.sh",
        "scripts/lib/universal-clang.sh",
    ],
    "athena-pipeline-cache.dylib": [
        "runtime/pipeline-cache",
        "scripts/build-pipeline-cache.sh",
    ],
    "athena-fh6-plugin.dll": [
        "runtime/d3d12-proxy/fh6",
        "runtime/engine-hooks/rosetta-interp",
        "scripts/build-fh6-plugin.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "d3d12-fh6.dll": [
        "runtime/d3d12-proxy/fh6",
        "runtime/engine-hooks/rosetta-interp",
        "scripts/build-fh6-d3d12.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "d3d12-fh5.dll": [
        "runtime/d3d12-proxy/fh6",
        "scripts/build-fh5-d3d12.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "steam_api64-buckshot.dll": [
        "runtime/proxies/buckshot",
        "scripts/build-buckshot-proxy.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "steam_api64-aot3.dll": [
        "runtime/proxies/aot3",
        "scripts/build-aot3-proxy.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "amd_ags_x64-katana.dll": [
        "legacy/fixes/dwo-video-bridge.c",
        "runtime/proxies/katana-video-bridge",
        "scripts/build-katana-video-bridge.sh",
        "scripts/lib/mingw-cc.sh",
    ],
    "mgvf-asf-reader.dll": [
        "legacy/fixes/asf-reader.c",
        "legacy/fixes/wmv-dmo.c",
        "legacy/fixes/wm-reader.c",
        "legacy/fixes/dshow-graph.c",
        "scripts/build-mgvf-asf-reader.sh",
    ],
    "resampledmo-x86.dll": [
        "runtime/proxies/resampledmo",
        "scripts/build-resampledmo-proxy.sh",
        "scripts/lib/mingw-cc.sh",
    ],
}

def compute_source_sha256(name: str) -> str | None:
    rel_paths = source_inputs.get(name)
    if not rel_paths:
        return None
    files: list[pathlib.Path] = []
    for rel in rel_paths:
        p = root / rel
        if p.is_file():
            files.append(p)
        elif p.is_dir():
            files.extend(f for f in p.rglob("*") if f.is_file())
    if not files:
        return None
    h = hashlib.sha256()
    for f in sorted(set(files), key=lambda x: x.relative_to(root).as_posix()):
        rel_str = f.relative_to(root).as_posix().encode("utf-8")
        data = f.read_bytes()
        h.update(rel_str + b"\0" + str(len(data)).encode("ascii") + b"\0" + data)
    return h.hexdigest()

artifacts = {}
for name in payload_names:
    p = out / name
    data = p.read_bytes()
    entry = {
        "fileName": name,
        "url": f"https://github.com/{repo}/releases/download/{tag}/{name}",
        "sha256": hashlib.sha256(data).hexdigest(),
        "sizeBytes": len(data),
    }
    src_hash = compute_source_sha256(name)
    if src_hash:
        entry["sourceSha256"] = src_hash
    artifacts[name] = entry

manifest = {
    "version": version,
    "releaseTag": tag,
    "generatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "artifacts": artifacts,
}
app_zip_name = f"AthenaPatchClient-{tag}.zip"
app_zip_path = out / app_zip_name
if app_zip_path.is_file():
    app_zip_data = app_zip_path.read_bytes()
    manifest["clientApp"] = {
        "fileName": app_zip_name,
        "url": f"https://github.com/{repo}/releases/download/{tag}/{app_zip_name}",
        "sha256": hashlib.sha256(app_zip_data).hexdigest(),
        "sizeBytes": len(app_zip_data),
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

# Install instructions for the release page. Kept in a subfolder so they are neither listed in
# SHA256SUMS.txt nor matched by the workflow's dist/*.md asset glob.
mkdir -p "$OUT/release-notes"
sed -e "s/@TAG@/$TAG/g" -e "s/@VERSION@/$VERSION/g" \
    "$ROOT/packaging/release-notes/install.md" > "$OUT/release-notes/install.md"

if [[ "$SIGN_ID" == "-" ]]; then
    echo "note: artifacts are ad-hoc signed (no APPLE_SIGNING_IDENTITY); Gatekeeper will quarantine them on other Macs."
elif [[ "$NOTARIZE" != 1 ]]; then
    echo "note: artifacts are Developer ID signed but NOT notarized (no notary credentials were provided)."
else
    echo "Artifacts are Developer ID signed, notarized, and the app bundle and disk image are stapled."
fi
echo "=== Release artifacts ready in $OUT ==="
ls -lh "$OUT"
