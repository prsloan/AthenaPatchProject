// AthenaPatchInterface -- Atomic persistence for per-game `.env` runtime profiles.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ProfileStore: ProfileStoring {
    private let profilesDirectory: URL
    private let fs: FileSystemProtocol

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
