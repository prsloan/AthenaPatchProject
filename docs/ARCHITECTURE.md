# Architecture

This document explains how the code is organized, where new logic should go, and how to build your own tool on top of the library.

## The three targets

1. `AthenaPatchInterface` is a headless Swift library. It imports Foundation, CryptoKit, Compression and Darwin only. Everything the project knows how to do lives here.
2. `AthenaPatchCLI` builds `athena-patch`. It parses arguments, calls the library and prints the result.
3. `AthenaPatchClient` is the SwiftUI app. It calls the same library and decides how to present the result.

The CLI and the app never depend on each other. Neither one contains behaviour the other lacks, apart from presentation.

## The rule for where logic goes

Ask one question: would a different frontend need to do this too?

1. If yes, it belongs in `AthenaPatchInterface`. Examples are the order in which files change, which Steam tokens a game needs, and what "VATSIM Mode is active" means.
2. If no, it belongs in the frontend. Examples are which card is expanded, the wording of a status banner, and whether Dev Mode switches are visible.

A good test is the CLI. If a feature works in the app but `athena-patch` cannot do it, logic has leaked into the app.

The library also avoids UI wording. It says "Install the Athena hook", not "Click Install Athena Hook", because the caller may have no button.

## One composition root

`AthenaServices` wires every service once. Both frontends start from it, and so can you.

```swift
let athena = try AthenaServices.live()
```

It holds the following.

1. `engine` (`AthenaEngine`) for the game library, profiles, and applying or restoring a fix.
2. `steamConfig` for Steam's compatibility tool and launch options.
3. `hookManager` for the runtime hook that loads `.env` profiles.
4. `payloadRepository` for downloading and verifying release payloads.
5. `updateAgent` for the optional background update check.
6. `readinessChecker` for the system checks shown by `athena-patch doctor`.
7. `msfs2024` for the Microsoft Flight Simulator 2024 helpers.
8. `copyCatalog` for loading `locales/<lang>/*.json` UI copy with English fallback.

Operations that need more than one service are methods on `AthenaServices` itself, for example `migrateLaunchOptions(for:)` and `syncAllPayloads()`. That way no frontend has to know the sequence.

### Where files are found

`AthenaLocations` resolves the directory that contains `games/` (and `locales/`). It checks these in order and uses the first that has a `games` folder.

1. The `ATHENA_PATCH_ROOT` environment variable. This one always wins.
2. The app bundle's resources.
3. The current working directory.
4. Homebrew's `share/athena-patch`.
5. In debug builds only, the source checkout the library was compiled from.

Set `ATHENA_PATCH_HOME` to run against a scratch home directory. Profiles, payload caches, the Steam library and LaunchAgents are all read from under it. This is how the app and CLI are tested without touching a real Steam install.

The MoltenVK shader cache is the one path that needs care. It normally lives in the per-user Darwin cache folder, which is outside the home directory. `AthenaIdentity.darwinUserCacheDirectory(home:)` returns that real folder for the real home, and `Library/Caches/DarwinUserCache` under the home for any other. So a scratch run never reads or writes the real shader cache.

## Testing seams

Services reach the outside world through four protocols in `Protocols/SystemProtocols.swift`.

1. `FileSystemReading` and `FileSystemWriting` for the disk.
2. `ProcessRunning` for starting other programs.
3. `HTTPFetching` for downloads.
4. `GameDiscovering` and `ProfileStoring` for the game library and saved profiles.

Tests pass temporary directories and fakes through the initializers. Nothing in the library should call `Process()`, `FileManager` writes or `URLSession` directly outside the default implementations of those protocols.

## Using the library from your own tool

Add the package and depend on the library product.

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/prsloan/AthenaPatchProject.git", branch: "main"),
],
targets: [
    .executableTarget(
        name: "MyFlightTool",
        dependencies: [.product(name: "AthenaPatchInterface", package: "AthenaPatchProject")]
    ),
]
```

Your tool needs the game manifests. Point `ATHENA_PATCH_ROOT` at a checkout or a Homebrew install, or pass your own `AthenaLocations`.

```swift
import AthenaPatchInterface

let athena = try AthenaServices.live()
let library = try await athena.engine.loadLibrary(includeUnowned: false)

guard let msfs = library.first(where: { $0.id == MSFS2024.gameId }) else {
    fatalError("Microsoft Flight Simulator 2024 is not installed")
}

// Install or repair the fix and write the recommended profile for this Mac.
// Any payload that is not on this Mac yet is downloaded and verified first, the Athena hook is
// installed when the game needs it, and Steam Launch Options are added when Steam is closed.
let result = try await athena.applyRecommended(for: msfs)
print(result.message)
// What is left for the user, such as quitting Steam. `finishSetup(for:)` retries those steps.
result.warnings.forEach { print("warning:", $0) }

// Get ready for an online flight, then put everything back afterwards.
try athena.msfs2024.setVATSIMMode(enabled: true, for: msfs)
let status = athena.msfs2024.atcStatus(for: msfs)
print("SimConnect listening:", status.isSimConnectListening)
try athena.msfs2024.setVATSIMMode(enabled: false, for: msfs)
```

A few things to know.

1. Calls that only touch the disk are synchronous. In a GUI, run them off the main thread.
2. Operations that change game files return a `FixOperationResult`. An expected failure, such as the game still running, comes back as `succeeded == false` with a message. It is not thrown.
3. The library is GPL-3.0-or-later, so a tool that links it has to be distributed under compatible terms.
4. The API is not stable yet. Pin a commit until there is a 1.0 tag.

## Adding things

### A game

Add a JSON manifest under `games/`. The schema is in `games/schema/`. A manifest declares payloads, default environment values, hardware rules and tips, so most games need no Swift at all. `swift test` validates every shipped manifest.

### A fix strategy

Implement `FixStrategy` (status, install, restore) and register it in `AthenaServices.init(locations:catalog:home:)`. Installing twice must equal installing once, and restore must return the game to stock.

### Game-specific behaviour

Put it in a service under `Extensions/<Game>/` and expose it from `AthenaServices`, the way `MSFS2024Service` is. Then add a CLI subcommand and, if it needs one, a client card. Do it in that order so the CLI proves the logic is in the library.

### A client card

1. Write a view model that takes the library service and a `GameExtensionHost`.
2. Conform a type to `GameDetailExtension` and register it in `GameDetailExtensionRegistry.default`.
3. Set `uiExtensionId` in the game's manifest to the extension's id.
4. Put all user-facing UI strings in `locales/en/<namespace>.json` (reusing `locales/en/common.json` where applicable), run `python3 scripts/generate-copy.py`, and read them via `@Environment(\.copy)` in SwiftUI views or `host?.copyText(...)` in the extension view model.

`GameExtensionHost` gives an extension the shared banners, the busy state, `copyText`, and a `perform` helper. It does not hand out services. An extension gets the one service it presents through its initializer.

## Extension model and mods (open question)

There are three places to extend the project today.

1. Manifests are data. Anyone can add or adjust a game without compiling.
2. The library is the API for other tools, as shown above.
3. Client cards are compiled into the app.

How flight sim mods fit in is not decided yet. The current recommendation is to keep these three and not add loadable code plugins. A plugin system that loads third-party code into the app means signing and notarization problems under Hardened Runtime, a stable binary interface to maintain, and running code you have not reviewed inside a tool that edits game files. Most mod compatibility problems are data: an environment variable, a DLL override, a path that has to exist. If mods start needing something, the first step should be a new optional section in the manifest schema that the existing strategies read. Separate apps that need real logic can import the library.

## Client structure

1. `AthenaClientViewModel` holds presentation state on top of `AthenaServices`. Each action is one library call plus the wording to show afterwards.
2. All actions go through one `run` helper that counts busy operations and sets the banners.
3. View bodies do no I/O. Anything that reads the disk or checks for a running process is loaded off the main thread into view model state from `.task(id:)`. `GameDetailSnapshot` holds the per-game values.
4. `runOffMain` wraps the library's synchronous calls.
5. Each card on the game screen is its own view in `Views/GameDetail/` and owns only its own `@State`.
6. The view models are `@Observable`, so a view is redrawn only when a property its body reads changes. Views hold the model as a plain `let` and use `@Bindable` only where they need a `$viewModel.x` binding. Stored properties that views should not track, like `services` and an extension's `host`, are marked `@ObservationIgnored`.

## Files the project writes

Everything is under `~/Library/Application Support/AthenaPatch/` unless noted.

1. `profiles/<steamAppId>.env` holds the runtime profile for a game.
2. `payloads/` is the cache of verified release payloads.
3. `state/` holds small undo records, for example what VATSIM Mode changed.
4. `logs/last-update-check.json` is the latest update check.
5. `prefixes/vpilot/` is the separate Wine prefix for vPilot.
6. `~/Library/LaunchAgents/com.prsloan.athena-patch.update-checker.plist` exists only while the background update check is enabled.

Files inside a game's folder or Wine prefix are always backed up before the first change, and restore puts them back.
