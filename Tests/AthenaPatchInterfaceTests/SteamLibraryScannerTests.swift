// AthenaPatchInterfaceTests -- Unit tests for Steam VDF/ACF discovery, GameCatalog, and Show Unowned mode.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class SteamLibraryScannerTests: XCTestCase {
    private var tmpDir: URL!

    override func setUpWithError() throws {
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("athena-scanner-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpDir {
            try? FileManager.default.removeItem(at: tmpDir)
        }
    }

    func testScanInstalledGamesAcrossMultipleLibraries() throws {
        let primaryRoot = tmpDir.appendingPathComponent("SteamPrimary", isDirectory: true)
        let externalLib = tmpDir.appendingPathComponent("ExternalSSD/SteamLibrary", isDirectory: true)

        try FileManager.default.createDirectory(
            at: primaryRoot.appendingPathComponent("steamapps/compatdata/2483190/pfx", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: externalLib.appendingPathComponent("steamapps", isDirectory: true),
            withIntermediateDirectories: true
        )

        let vdf = """
        "libraryfolders"
        {
            "0"
            {
                "path"      "\(primaryRoot.path)"
            }
            "1"
            {
                "path"      "\(externalLib.path)"
            }
        }
        """
        try vdf.write(
            to: primaryRoot.appendingPathComponent("steamapps/libraryfolders.vdf"),
            atomically: true,
            encoding: .utf8
        )

        let fh6Acf = """
        "AppState"
        {
            "appid"         "2483190"
            "name"          "Forza Horizon 6"
            "installdir"    "ForzaHorizon6"
        }
        """
        try fh6Acf.write(
            to: primaryRoot.appendingPathComponent("steamapps/appmanifest_2483190.acf"),
            atomically: true,
            encoding: .utf8
        )

        let fh5Acf = """
        "AppState"
        {
            "appid"         "1551360"
            "name"          "Forza Horizon 5"
            "installdir"    "ForzaHorizon5"
        }
        """
        try fh5Acf.write(
            to: externalLib.appendingPathComponent("steamapps/appmanifest_1551360.acf"),
            atomically: true,
            encoding: .utf8
        )

        let scanner = SteamLibraryScanner(steamRoots: [primaryRoot])
        let games = try scanner.scanInstalledGames()

        XCTAssertEqual(games.count, 2)
        XCTAssertEqual(games[0].steamAppId, 1551360)
        XCTAssertEqual(games[0].installDirectory.lastPathComponent, "ForzaHorizon5")
        XCTAssertNil(games[0].compatDataPrefix)

        XCTAssertEqual(games[1].steamAppId, 2483190)
        XCTAssertEqual(games[1].installDirectory.lastPathComponent, "ForzaHorizon6")
        XCTAssertEqual(games[1].compatDataPrefix?.lastPathComponent, "pfx")
    }

    func testGameCatalogLoadsRepoManifestsAndGeneratesSteamStoreURLs() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let catalog = try GameCatalog.load(from: repoRoot.appendingPathComponent("games"))

        XCTAssertGreaterThanOrEqual(catalog.manifests.count, 2)
        let fh6 = try XCTUnwrap(catalog.manifest(forAppId: 2483190))
        XCTAssertEqual(fh6.id, "forza-horizon-6")
        XCTAssertEqual(fh6.supportTier, .verified)
        XCTAssertEqual(fh6.steamClientStoreURL?.absoluteString, "steam://store/2483190")
        XCTAssertEqual(fh6.steamWebStoreURL?.absoluteString, "https://store.steampowered.com/app/2483190/")

        let fh5 = try XCTUnwrap(catalog.manifest(forAppId: 1551360))
        XCTAssertEqual(fh5.id, "forza-horizon-5")
        XCTAssertEqual(fh5.steamWebStoreURL?.absoluteString, "https://store.steampowered.com/app/1551360/")

        let aot3Full = try XCTUnwrap(catalog.manifest(forAppId: 2916700))
        let aot3Demo = try XCTUnwrap(catalog.manifest(forAppId: 4517540))
        XCTAssertEqual(aot3Full.id, "attack-on-titan-3")
        XCTAssertEqual(aot3Demo.id, "attack-on-titan-3-demo")
        XCTAssertEqual(aot3Full.steamWebStoreURL?.absoluteString, "https://store.steampowered.com/app/2916700/")
        XCTAssertEqual(aot3Demo.steamWebStoreURL?.absoluteString, "https://store.steampowered.com/app/4517540/")
        XCTAssertEqual(aot3Full.payloads, aot3Demo.payloads)
        XCTAssertEqual(aot3Full.defaultEnv, aot3Demo.defaultEnv)
    }
}
