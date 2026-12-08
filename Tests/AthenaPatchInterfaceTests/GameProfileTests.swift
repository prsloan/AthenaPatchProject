// AthenaPatchInterfaceTests -- Unit tests for GameProfile .env serialization/parsing and HardwarePresetResolver.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import AthenaPatchInterface

final class GameProfileTests: XCTestCase {
    func testEnvRoundTripHandlesSpecialValuesAndEmptyStrings() {
        let original = GameProfile(appId: 2483190, values: [
            "WINEMSYNC": "1",
            "D3DM_DEVICE_DESCRIPTION": "NVIDIA GeForce RTX 4070",
            "STEAM_DYLD_INSERT_LIBRARIES": "",
            "WITH_HASH": "foo # not a comment",
            "WITH_QUOTES": "say \"hello\" \\ world",
            "HB_TSSHIM_NARROW_SPARSE": "4",
        ])

        let text = original.serializeEnv(headerComment: "Managed by Athena Patch\nDo not paste into Steam")
        XCTAssertTrue(text.hasPrefix("# Managed by Athena Patch\n# Do not paste into Steam\n"))
        XCTAssertTrue(text.contains("STEAM_DYLD_INSERT_LIBRARIES=\"\"\n"))
        XCTAssertTrue(text.contains("D3DM_DEVICE_DESCRIPTION=\"NVIDIA GeForce RTX 4070\"\n"))

        let parsed = GameProfile.parseEnv(text, appId: 2483190)
        XCTAssertEqual(parsed, original)
    }

    func testParseEnvStripsInlineCommentsAndRejectsInvalidKeys() {
        let raw = """
        # Top comment
          WINEMSYNC = 1   # enable msync
        D3DM_SUPPORT_DXR=0#no space before hash
        1BAD_KEY=nope
        BAD-KEY=nope
        NO_EQUALS_LINE
        EMPTY_QUOTED=""
        QUOTED_HASH="keep # hash"
        """
        let profile = GameProfile.parseEnv(raw, appId: 123)
        XCTAssertEqual(profile.values, [
            "WINEMSYNC": "1",
            "D3DM_SUPPORT_DXR": "0",
            "EMPTY_QUOTED": "",
            "QUOTED_HASH": "keep # hash",
        ])
    }

    func testSerializeSkipsInvalidKeysDeterministically() {
        let profile = GameProfile(appId: 1, values: [
            "Z_KEY": "2",
            "A_KEY": "1",
            "INVALID-KEY": "bad",
            "": "empty",
        ])
        let out = profile.serializeEnv()
        XCTAssertEqual(out, "A_KEY=1\nZ_KEY=2\n")
    }

    func testHardwarePresetResolverMatchesM5ProMacOS27HighCore() throws {
        let manifest = try loadRepoManifest("forza-horizon-6.json")
        let m5Pro = HardwareProfile(
            chipBrand: "Apple M5 Pro",
            chipFamily: .m5,
            macOSMajor: 27,
            macOSMinor: 3,
            logicalCores: 18,
            memoryGB: 48
        )
        let res = HardwarePresetResolver().resolve(for: manifest, hardware: m5Pro)
        XCTAssertEqual(res.appliedRuleIds, ["macos27-narrow-sparse-bc"])
        XCTAssertEqual(res.profile.appId, 2483190)
        XCTAssertEqual(res.profile.values["D3DM_VENDOR_ID"], "4318")
        XCTAssertEqual(res.profile.values["D3DM_DEVICE_ID"], "10118")
        XCTAssertEqual(res.profile.values["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(res.profile.values["HB_DESC_STRIDE"], "1")
        XCTAssertEqual(res.profile.values["HB_TSSHIM_NARROW_SPARSE"], "4")
        XCTAssertEqual(res.profile.values["STEAM_DYLD_INSERT_LIBRARIES"], "")
        XCTAssertNil(res.profile.values["WINENCPU"], "18-core Mac should not cap WINENCPU to 8")
    }

    func testHardwarePresetResolverMatchesM4MaxMacOS26LowCore() throws {
        let manifest = try loadRepoManifest("forza-horizon-6.json")
        let m4Mac = HardwareProfile(
            chipBrand: "Apple M4",
            chipFamily: .m4,
            macOSMajor: 26,
            macOSMinor: 4,
            logicalCores: 10,
            memoryGB: 24
        )
        let res = HardwarePresetResolver().resolve(for: manifest, hardware: m4Mac)
        XCTAssertEqual(res.appliedRuleIds, ["low-core-thermal-cap"])
        XCTAssertEqual(res.profile.values["D3DM_VENDOR_ID"], "4318", "All Apple Silicon Macs receive NVIDIA RTX 4070 identity (PR #306)")
        XCTAssertEqual(res.profile.values["D3DM_DEVICE_ID"], "10118")
        XCTAssertEqual(res.profile.values["D3DM_DEVICE_DESCRIPTION"], "NVIDIA GeForce RTX 4070")
        XCTAssertEqual(res.profile.values["HB_DESC_STRIDE"], "1")
        XCTAssertNil(res.profile.values["HB_TSSHIM_NARROW_SPARSE"], "macOS 26 should not trigger macOS 27 sparse rule")
        XCTAssertEqual(res.profile.values["WINENCPU"], "8")
    }

    func testChipFamilyParsing() {
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Apple M5 Pro"), .m5)
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Apple M4 Max"), .m4)
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Apple M3 Ultra"), .m3)
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Apple M2"), .m2)
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Apple M1 Pro"), .m1)
        XCTAssertEqual(HardwareProfile.parseChipFamily(from: "Intel Core i9"), .unknown)
    }

    func testManifestValidationEnforcesGameContractInvariants() {
        let invalid = GameManifest(
            id: "Bad_ID",
            title: " ",
            steamAppId: 123,
            executable: "",
            supportTier: .testing,
            graphicsBackend: "D3DMetal",
            summary: "broken",
            strategy: .declarative,
            payloads: [],
            defaultEnv: ["1BAD": "x"]
        )
        XCTAssertThrowsError(try invalid.validate()) { error in
            guard let err = error as? ManifestValidationError else {
                XCTFail("Expected ManifestValidationError, got \(error)")
                return
            }
            XCTAssertEqual(err.issues.count, 5)
        }
    }

    private func loadRepoManifest(_ filename: String) throws -> GameManifest {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AthenaPatchInterfaceTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let file = repoRoot.appendingPathComponent("games").appendingPathComponent(filename)
        let data = try Data(contentsOf: file)
        return try JSONDecoder().decode(GameManifest.self, from: data)
    }
}
