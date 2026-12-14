// AthenaPatchClient -- SwiftUI bridge to `CopyCatalog` (`locales/<lang>/*.json`).
// SPDX-License-Identifier: GPL-3.0-or-later

import AthenaPatchInterface
import SwiftUI

/// Lightweight reader injected into SwiftUI `@Environment(\.copy)` from `AthenaServices.copyCatalog`.
///
/// Keys are the generated `Copy.*` values, whose Swift path is the JSON key. Usage inside a view:
/// ```swift
/// @Environment(\.copy) private var copy
/// Text(copy(Copy.msfs2024.flightTools.title))
/// Text(copy(Copy.msfs2024.flightTools.simConnect.ready(port: String(port))))
/// ```
///
/// Outside a view, read the same catalog from `AthenaServices.copyCatalog`.
struct CopyReader: Equatable, Sendable {
    let catalog: CopyCatalog

    func callAsFunction(_ text: CopyText) -> String {
        catalog.text(text)
    }
}

private struct CopyReaderEnvironmentKey: EnvironmentKey {
    /// An empty catalog, so a view outside the injected environment still renders English.
    static let defaultValue = CopyReader(catalog: CopyCatalog())
}

extension EnvironmentValues {
    var copy: CopyReader {
        get { self[CopyReaderEnvironmentKey.self] }
        set { self[CopyReaderEnvironmentKey.self] = newValue }
    }
}
