// AthenaPatchInterface -- Finds the file a payload is installed from.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Looks a payload's source file up in the local runtime build first, then in the downloaded,
/// verified payload cache. Every fix strategy and the readiness check share this one order.
public struct PayloadSourceResolver: Sendable {
    public let runtimeDirectory: URL
    public let fallbackRuntimeDirectory: URL?
    private let fs: FileSystemReading

    public init(
        runtimeDirectory: URL,
        fallbackRuntimeDirectory: URL? = nil,
        fs: FileSystemReading = LocalFileSystem()
    ) {
        self.runtimeDirectory = runtimeDirectory
        self.fallbackRuntimeDirectory = fallbackRuntimeDirectory
        self.fs = fs
    }

    /// The first copy of `relativePath` that exists, or `nil` when it is in neither directory.
    public func existingURL(forSource relativePath: String) -> URL? {
        let primary = runtimeDirectory.appendingPathComponent(relativePath)
        if fs.fileExists(at: primary) { return primary }
        if let fallback = fallbackRuntimeDirectory?.appendingPathComponent(relativePath),
           fs.fileExists(at: fallback) {
            return fallback
        }
        return nil
    }

    /// The first copy of `relativePath` that exists. When there is none this is where the runtime
    /// build would put it, so a caller can still name the file that is missing.
    public func url(forSource relativePath: String) -> URL {
        existingURL(forSource: relativePath) ?? runtimeDirectory.appendingPathComponent(relativePath)
    }

    public func existingSourceURL(for payload: FilePayload) -> URL? {
        existingURL(forSource: payload.source)
    }

    public func sourceURL(for payload: FilePayload) -> URL {
        url(forSource: payload.source)
    }
}
