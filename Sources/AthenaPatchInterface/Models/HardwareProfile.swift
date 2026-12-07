// AthenaPatchInterface -- Apple Silicon & macOS hardware detection for smart recommended profiles.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Represents the host Mac's silicon generation, CPU core count, memory, and macOS release.
/// Injectable directly in unit tests to verify hardware-specific profile rules deterministically.
public struct HardwareProfile: Equatable, Sendable, Codable {
    public enum ChipFamily: String, Equatable, Sendable, Codable, CaseIterable {
        case m1, m2, m3, m4, m5, unknown
    }

    public let chipBrand: String
    public let chipFamily: ChipFamily
    public let macOSMajor: Int
    public let macOSMinor: Int
    public let logicalCores: Int
    public let memoryGB: Int

    public init(
        chipBrand: String,
        chipFamily: ChipFamily,
        macOSMajor: Int,
        macOSMinor: Int,
        logicalCores: Int,
        memoryGB: Int
    ) {
        self.chipBrand = chipBrand
        self.chipFamily = chipFamily
        self.macOSMajor = macOSMajor
        self.macOSMinor = macOSMinor
        self.logicalCores = logicalCores
        self.memoryGB = memoryGB
    }

    public static func parseChipFamily(from brand: String) -> ChipFamily {
        let lower = brand.lowercased()
        if lower.contains("apple m5") { return .m5 }
        if lower.contains("apple m4") { return .m4 }
        if lower.contains("apple m3") { return .m3 }
        if lower.contains("apple m2") { return .m2 }
        if lower.contains("apple m1") { return .m1 }
        return .unknown
    }

    public static func current() -> HardwareProfile {
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let cores = ProcessInfo.processInfo.processorCount
        let memGB = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))
        return HardwareProfile(
            chipBrand: brand,
            chipFamily: parseChipFamily(from: brand),
            macOSMajor: version.majorVersion,
            macOSMinor: version.minorVersion,
            logicalCores: cores,
            memoryGB: memGB
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        #if canImport(Darwin)
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
        #else
        return nil
        #endif
    }
}
