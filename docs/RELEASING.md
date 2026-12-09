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

1. Signs `athena-engine.dylib`, the `athena-patch` CLI and the app from the inside out, with `--options runtime --timestamp`. It does not use `--deep`.
2. Applies `packaging/macos/AthenaPatchClient.entitlements` to the app.
3. Submits the app to the notary service and waits. Anything other than "Accepted" stops the build.
4. Staples the ticket and rebuilds the zip, so the download works offline on first launch.

Check the result before uploading.

```bash
spctl --assess --type execute --verbose=4 "dist/Athena Patch Client.app"
```

```bash
xcrun stapler validate "dist/Athena Patch Client.app"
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

## What is not covered yet

1. The MSFS 2024 runner stack archive is only included when `runtime/build/msfs2024` has been staged locally. CI cannot build it, so upload `msfs2024-fex-stack.tar.gz` from a local build.
2. The app is not sandboxed. It has to edit files inside Steam's library and other apps' support folders, which the App Sandbox does not allow. That rules out the Mac App Store but not Developer ID distribution.
3. The background update check is a LaunchAgent written to `~/Library/LaunchAgents`. `SMAppService` is the route Apple recommends for a bundled app and is a sensible follow-up once signed builds exist to test with.
4. `com.apple.security.device.audio-input` is the only entitlement. If a future feature loads unsigned code into the app process, it will need a Hardened Runtime exception and a fresh look at whether that is worth it.
