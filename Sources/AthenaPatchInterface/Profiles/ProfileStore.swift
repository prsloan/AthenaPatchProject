// AthenaPatchInterface -- Atomic persistence for per-game `.env` runtime profiles.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Stores each game's runtime profile as `<steamAppId>.env` in one directory
/// (`~/Library/Application Support/AthenaPatch/profiles` by default).
///
/// The runtime hook reads these files when a game starts, so a saved change applies on the next
/// launch without restarting Steam. Writes are atomic: a game starting mid-save sees either the old
/// profile or the new one, never half of each.
public struct ProfileStore: ProfileStoring {
    private let profilesDirectory: URL
    private let fs: FileSystemProtocol

    /// - Parameter profilesDirectory: Override to keep profiles somewhere else, for example a scratch directory in tests.
    public init(
        profilesDirectory: URL = AthenaIdentity.profilesDirectory(),
        fs: FileSystemProtocol = LocalFileSystem()
    ) {
        self.profilesDirectory = profilesDirectory
        self.fs = fs
    }

    public func profileURL(for appId: UInt32) -> URL {
        profilesDirectory.appendingPathComponent("\(appId).env")
    }

    public func loadProfile(for appId: UInt32) throws -> GameProfile? {
        let url = profileURL(for: appId)
        guard fs.fileExists(at: url) else { return nil }
        let data = try fs.readData(at: url)
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return GameProfile.parseEnv(text, appId: appId)
    }

    public func saveProfile(_ profile: GameProfile, headerComment: String? = nil) throws {
        let header = headerComment ?? "Managed by \(AthenaIdentity.productName) for Steam AppID \(profile.appId)"
        let serialized = profile.serializeEnv(headerComment: header)
        guard let data = serialized.data(using: .utf8) else { return }
        try fs.writeDataAtomically(data, to: profileURL(for: profile.appId))
    }

    public func deleteProfile(for appId: UInt32) throws {
        try fs.removeItem(at: profileURL(for: appId))
    }
}
