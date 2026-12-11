# Releasing

`scripts/build-release.sh` builds everything into `dist/`. Without any signing variables it produces an ad-hoc signed build that only runs comfortably on the Mac that built it. With a Developer ID it signs with the Hardened Runtime, notarizes the app and staples the ticket.

## One-time setup on your Mac

1. In Xcode, open Settings, then Accounts, select your team and choose Manage Certificates. Add a "Developer ID Application" certificate. It lands in your login keychain.
2. Confirm it is there and copy the full name, including the team ID in brackets.

```bash
security find-identity -v -p codesigning
```

3. Store notarization credentials in the keychain once. Use an app-specific password from appleid.apple.com, not your Apple ID password. The command prompts for it.

```bash
xcrun notarytool store-credentials athena-notary --apple-id "you@example.com" --team-id "TEAMID1234"
```

## Building a signed and notarized release locally

```bash
APPLE_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID1234)" APPLE_NOTARY_PROFILE=athena-notary bash scripts/build-release.sh
```

The script does the following.

1. Signs the `athena-patch` CLI and the app from the inside out, with `--options runtime --timestamp`. It does not use `--deep`. `athena-engine.dylib` ships outside the app and is signed with the Developer ID and a timestamp only.
2. Applies `packaging/macos/AthenaPatchClient.entitlements` to the app.
3. Submits the app to the notary service and waits. Anything other than "Accepted" stops the build.
4. Staples the ticket and rebuilds the zip, so the download works offline on first launch.
5. Puts the stapled app on a disk image beside a link to `/Applications`, signs the image, notarizes it and staples it too. The image is the download the install instructions point people at; the zip is what the Homebrew cask installs.
6. Renders `packaging/release-notes/install.md` into `dist/release-notes/install.md` with the tag filled in.

Check the result before uploading.

```bash
spctl --assess --type execute --verbose=4 "dist/Athena Patch Client.app"
```

```bash
xcrun stapler validate "dist/Athena Patch Client.app"
```

The build removes the loose app once it is packaged, so run those two against the app after unzipping `dist/AthenaPatchClient-<tag>.zip`. The disk image can be checked directly.

```bash
spctl --assess --type open --context context:primary-signature --verbose=4 dist/AthenaPatchClient-*.dmg
```

```bash
xcrun stapler validate dist/AthenaPatchClient-*.dmg
```

If notarization is rejected, the script prints the notary response, which includes the submission ID. Read the reasons with it.

```bash
xcrun notarytool log <submission-id> --keychain-profile athena-notary
```

## Releasing from GitHub Actions

`.github/workflows/release.yml` signs and notarizes when these repository secrets exist. Without them it still builds, ad-hoc signed.

1. `APPLE_DEVELOPER_ID_P12_BASE64` is the certificate and private key exported from Keychain Access as a `.p12`, then base64 encoded.
2. `APPLE_DEVELOPER_ID_P12_PASSWORD` is the password you set on that export.
3. `APPLE_SIGNING_IDENTITY` is the full identity name from step 2 of the setup above.
4. `APPLE_NOTARY_KEY_P8_BASE64` is an App Store Connect API key (`.p8`), base64 encoded. Create it under Users and Access, then Integrations, with the Developer role.
5. `APPLE_NOTARY_KEY_ID` is that key's ID.
6. `APPLE_NOTARY_ISSUER_ID` is the issuer ID shown on the same page.

To encode a file for a secret:

```bash
base64 -i DeveloperID.p12 | pbcopy
```

The workflow imports the certificate into a temporary keychain and deletes it afterwards.

## The release page

The workflow publishes `dist/release-notes/install.md` above GitHub's generated list of changes, so every release page starts with how to install it and which file to download. Edit `packaging/release-notes/install.md` to change that text; `@TAG@` and `@VERSION@` are filled in by the build.

## The Homebrew tap

The tap is the separate repository `prsloan/homebrew-athena`. `scripts/render-homebrew.sh` fills the templates in `packaging/homebrew/` with a release's tag and the checksums from its `SHA256SUMS.txt`, and writes `Formula/athena-patch.rb` and `Casks/athena-patch-client.rb` into a checkout of the tap. It refuses pre-release tags, so `brew upgrade` never offers one.

### Automatically

The release workflow updates the tap after it publishes a stable release, when the repository secret `HOMEBREW_TAP_TOKEN` exists. Create a fine-grained personal access token that can only reach `prsloan/homebrew-athena`, with Contents set to read and write, and store it under that name. Without the secret the step is skipped and the release is unaffected.

### By hand

1. Clone the tap and download the release's checksums.

```bash
git clone https://github.com/prsloan/homebrew-athena.git /tmp/homebrew-athena
```

```bash
gh release download v0.2.1 --repo prsloan/AthenaPatchProject --pattern SHA256SUMS.txt --dir /tmp/athena-sums
```

2. Render the formula and cask into the clone.

```bash
bash scripts/render-homebrew.sh v0.2.1 /tmp/athena-sums/SHA256SUMS.txt /tmp/homebrew-athena
```

3. Check the result, then commit and push it from the clone.

```bash
brew style /tmp/homebrew-athena/Formula/athena-patch.rb /tmp/homebrew-athena/Casks/athena-patch-client.rb
```

## The MSFS 2024 runner stack

`msfs2024-fex-stack.tar.gz` holds 20 prebuilt files that cannot be compiled on a GitHub runner. So the release build treats the archive as a pinned input.

1. `runtime/msfs2024/stack-archive.pin` records the archive's download URL and SHA-256. The archive lives in its own pre-release, named `msfs2024-stack-<n>`. Those tags do not trigger the release workflow, and a pre-release never becomes the "latest" release that the app reads.
2. `scripts/fetch-msfs2024-stack.sh` downloads it, checks the archive's SHA-256, and then checks every file inside against `runtime/msfs2024/stack-checksums.sha256`.
3. The release workflow sets `ATHENA_MSFS2024_STACK=pinned`. The build fails if the archive cannot be downloaded and verified, so a release is never published without it.
4. The verified archive is copied into the release unchanged, and `payloads-manifest.json` lists it like any other payload.

A local build uses `auto`. It packs `runtime/build/msfs2024` when you have staged it, and downloads the pinned archive when you have not.

### Updating the MSFS 2024 runner stack

Do this only when the stack binaries change.

1. Update `runtime/msfs2024/stack-checksums.sha256` with the new file hashes.
2. Stage and pack the new files. This needs your `msfs2024-lab` checkout.

```bash
bash scripts/stage-msfs2024-stack.sh --archive dist/msfs2024-fex-stack.tar.gz
```

3. Upload the archive to a new pre-release. Use the next number.

```bash
gh release create msfs2024-stack-2 dist/msfs2024-fex-stack.tar.gz --prerelease --latest=false --title "MSFS 2024 runner stack 2 (build input)" --notes "Build input for Athena Patch releases."
```

4. Put the new URL and the SHA-256 that step 2 printed into `runtime/msfs2024/stack-archive.pin`.
5. Check that the pin and the upload agree.

```bash
bash scripts/fetch-msfs2024-stack.sh /tmp/msfs2024-fex-stack-check.tar.gz
```

6. Open a pull request with the two changed files. Leave the old pre-release in place, because older tags still point at it.

## What is not covered yet

1. The stack archive is not signed or notarized. It is loaded by the game's Wine runner, not by the app, and its integrity comes from the pinned hashes.
2. The app is not sandboxed. It has to edit files inside Steam's library and other apps' support folders, which the App Sandbox does not allow. That rules out the Mac App Store but not Developer ID distribution.
3. The disk image is a plain window with the app and an Applications link. It has no background picture or arranged icons, because laying those out needs Finder scripting, which does not work on a hosted runner.
4. The background update check is a LaunchAgent written to `~/Library/LaunchAgents`. `SMAppService` is the route Apple recommends for a bundled app and is a sensible follow-up once signed builds exist to test with.
5. `com.apple.security.device.audio-input` is the only entitlement. If a future feature loads unsigned code into the app process, it will need a Hardened Runtime exception and a fresh look at whether that is worth it.
