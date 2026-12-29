// AthenaPatchClient -- The one place views ask Finder to show something.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

enum Finder {
    /// Opens a Finder window with `url` selected.
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens Finder selecting one or more files/folders (opens separate windows if in different directories).
    static func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Opens a directory directly in Finder rather than highlighting it inside its parent folder.
    static func openDirectory(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Opens a Finder window with the file or folder at `path` selected.
    static func reveal(path: String) {
        reveal(URL(fileURLWithPath: path))
    }
}
