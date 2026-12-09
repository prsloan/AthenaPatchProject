// AthenaPatchClient -- The one place views ask Finder to show something.
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit

enum Finder {
    /// Opens a Finder window with `url` selected.
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Opens a Finder window with the file or folder at `path` selected.
    static func reveal(path: String) {
        reveal(URL(fileURLWithPath: path))
    }
}
