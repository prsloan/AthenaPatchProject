// AthenaPatchInterface -- One resolvable piece of UI copy: its catalog key, the English text
// compiled into the binary, and the `{placeholder}` arguments bound to it.
// SPDX-License-Identifier: GPL-3.0-or-later

/// Root namespace for the typed copy keys that `scripts/generate-copy.py` writes into
/// `Localization/Generated/`.
///
/// The Swift path is the JSON key: `Copy.msfs2024.flightTools.title` is the entry for
/// `"msfs2024.flightTools.title"` in `locales/en/msfs2024.json`. A key whose text has
/// placeholders is a function, so its arguments are checked by the compiler:
/// `Copy.msfs2024.flightTools.simConnect.ready(port: "500")`.
public enum Copy {}

/// A copy key together with everything needed to render it.
///
/// `english` is the text from `locales/en` at build time. It is what a frontend shows when the
/// catalog on disk is missing, unreadable, or does not have the key, so a broken JSON file never
/// puts a raw key on screen.
public struct CopyText: Equatable, Hashable, Sendable {
    public let key: String
    public let english: String
    public let args: [String: String]

    public init(key: String, english: String, args: [String: String] = [:]) {
        self.key = key
        self.english = english
        self.args = args
    }

    /// The compiled-in English text with its arguments filled in, for code that has no catalog.
    public var englishText: String {
        CopyCatalog.interpolate(english, args: args)
    }
}
