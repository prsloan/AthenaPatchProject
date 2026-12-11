## Install

Athena Patch needs an Apple Silicon Mac on macOS 14 or newer. Install [CrossOver](https://www.codeweavers.com/crossover) and [NotProton](https://github.com/NotProtonNot/NotProton/releases) 1.3.0 or newer first.

### By hand

1. Download **AthenaPatchClient-@TAG@.dmg** from the assets below and open it.
2. Drag **Athena Patch Client** onto the Applications folder in the window that appears, then open it from Applications. The app is signed and notarized by Apple, so macOS only asks the usual "downloaded from the internet" question.
3. In the app, choose **System Readiness** in the sidebar. Use **Sync Payloads**, then **Install Athena Hook**. Anything still missing is listed there with a download link.
4. Pick a game in the sidebar and choose **Apply Latest Patch**.

### With Homebrew

```bash
brew install --cask prsloan/athena/athena-patch-client
```

### Command-line tool only

```bash
brew install prsloan/athena/athena-patch
```

Then run `athena-patch doctor` to see what is installed and what is missing.

### Which file do I need?

Only **AthenaPatchClient-@TAG@.dmg**. `AthenaPatchClient-@TAG@.zip` holds the same app for Homebrew and scripted installs. The other files below (`.dll`, `.dylib`, `msfs2024-fex-stack.tar.gz`) are the game fixes themselves; the app downloads and verifies the ones it needs. `athena-patch-@TAG@-macos.tar.gz` is the command-line tool, for people who are not using Homebrew.

