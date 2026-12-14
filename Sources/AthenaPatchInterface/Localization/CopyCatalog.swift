// AthenaPatchInterface -- Centralized declarative JSON copy catalog with named `{placeholder}`
// interpolation and locale fallback chain (`locales/<lang>/*.json`).
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum CopyCatalogError: Error, Equatable, Sendable, LocalizedError {
    case localeDirectoryNotFound(String)
    case noCatalogFilesFound(String)
    case invalidJSON(file: String, reason: String)
    case invalidKey(key: String, file: String)
    case emptyValue(key: String, file: String)
    case duplicateKey(key: String, file: String)

    public var errorDescription: String? {
        switch self {
        case .localeDirectoryNotFound(let path):
            return "Copy catalog locale directory not found at \(path)."
        case .noCatalogFilesFound(let path):
            return "No *.json copy catalog files found in \(path)."
        case .invalidJSON(let file, let reason):
            return "Invalid JSON in copy catalog '\(file)': \(reason)"
        case .invalidKey(let key, let file):
            return "Invalid copy key '\(key)' in '\(file)' (expected dot-namespaced identifier like 'msfs2024.flightTools.title')."
        case .emptyValue(let key, let file):
            return "Copy key '\(key)' in '\(file)' must not be empty."
        case .duplicateKey(let key, let file):
            return "Duplicate copy key '\(key)' in '\(file)'."
        }
    }
}

/// Centralized, locale-aware string catalog loaded from `locales/<locale>/*.json`.
///
/// Keys use dot-namespaced identifiers (for example `msfs2024.flightTools.title`) and named
/// placeholders (`{port}`, `{version}`), evaluated in a single pass so substituted values are
/// never re-interpolated.
public struct CopyCatalog: Equatable, Sendable {
    public static let defaultLocale = "en"

    public let locale: String
    public let strings: [String: String]
    /// Why `loadBestEffort` could not read the catalog on disk, or `nil` when it loaded (or when
    /// there was no `locales/` directory to read). A frontend should report this: the UI still
    /// renders, from the English text compiled into each `CopyText`, but edits to the JSON are
    /// not being picked up.
    public let loadFailure: String?

    public init(
        locale: String = CopyCatalog.defaultLocale,
        strings: [String: String] = [:],
        loadFailure: String? = nil
    ) {
        self.locale = locale
        self.strings = strings
        self.loadFailure = loadFailure
    }

    /// Loads `fallbackLocale` strictly, then overlays the first matching directory from
    /// `preferredLocales` (checking exact tags like `de-de` and base language codes like `de`).
    public static func load(
        from localesDirectory: URL,
        preferredLocales: [String] = [CopyCatalog.defaultLocale],
        fallbackLocale: String = CopyCatalog.defaultLocale,
        fs: FileSystemReading = LocalFileSystem()
    ) throws -> CopyCatalog {
        let fallbackDir = localesDirectory.appendingPathComponent(fallbackLocale, isDirectory: true)
        var merged = try loadLocaleDirectory(at: fallbackDir, fs: fs)
        var activeLocale = fallbackLocale

        for candidate in normalizedLocaleCandidates(from: preferredLocales) {
            if candidate == fallbackLocale {
                break
            }
            let dir = localesDirectory.appendingPathComponent(candidate, isDirectory: true)
            if fs.directoryExists(at: dir) {
                let overlay = try loadLocaleDirectory(at: dir, fs: fs)
                for (key, value) in overlay {
                    merged[key] = value
                }
                activeLocale = candidate
                break
            }
        }

        return CopyCatalog(locale: activeLocale, strings: merged)
    }

    /// Loads the catalog when `localesDirectory` is present. Returns an empty catalog when it is
    /// absent (a scratch root in tests that did not stage `locales/`) or cannot be loaded; in the
    /// second case `loadFailure` says why. An empty catalog still renders every `CopyText` from
    /// its compiled-in English.
    public static func loadBestEffort(
        from localesDirectory: URL,
        preferredLocales: [String] = [CopyCatalog.defaultLocale],
        fallbackLocale: String = CopyCatalog.defaultLocale,
        fs: FileSystemReading = LocalFileSystem()
    ) -> CopyCatalog {
        let fallbackDir = localesDirectory.appendingPathComponent(fallbackLocale, isDirectory: true)
        guard fs.directoryExists(at: fallbackDir) else {
            return CopyCatalog(locale: fallbackLocale, strings: [:])
        }
        do {
            return try load(
                from: localesDirectory,
                preferredLocales: preferredLocales,
                fallbackLocale: fallbackLocale,
                fs: fs
            )
        } catch {
            return CopyCatalog(locale: fallbackLocale, strings: [:], loadFailure: error.localizedDescription)
        }
    }

    /// Returns the text for a typed key: the catalog's entry when it has one, otherwise the
    /// English compiled into `copy`. Arguments bound to `copy` are filled in either way.
    public func text(_ copy: CopyText) -> String {
        text(copy.key, args: copy.args, default: copy.english)
    }

    /// Returns the localized text for `key` with single-pass `{name}` placeholder replacement.
    /// Falls back to `defaultValue` (when provided) or `key` if the key is missing on disk.
    public func text(
        _ key: String,
        args: [String: String] = [:],
        default defaultValue: String? = nil
    ) -> String {
        let template = strings[key] ?? defaultValue ?? key
        guard !args.isEmpty else { return template }
        return Self.interpolate(template, args: args)
    }

    /// Single-pass `{identifier}` replacement so a substituted value containing `{...}` is never
    /// interpolated a second time.
    public static func interpolate(_ template: String, args: [String: String]) -> String {
        guard template.contains("{") else { return template }
        var result = ""
        result.reserveCapacity(template.count)
        var idx = template.startIndex
        while idx < template.endIndex {
            if template[idx] == "{" {
                let afterOpen = template.index(after: idx)
                if let closeIdx = template[afterOpen...].firstIndex(of: "}") {
                    let name = String(template[afterOpen..<closeIdx])
                    if isValidPlaceholderName(name), let replacement = args[name] {
                        result.append(replacement)
                        idx = template.index(after: closeIdx)
                        continue
                    }
                }
            }
            result.append(template[idx])
            idx = template.index(after: idx)
        }
        return result
    }

    /// Extracts all `{identifier}` placeholder names found in `template`.
    public static func placeholders(in template: String) -> Set<String> {
        var found: Set<String> = []
        var idx = template.startIndex
        while idx < template.endIndex {
            if template[idx] == "{" {
                let afterOpen = template.index(after: idx)
                if let closeIdx = template[afterOpen...].firstIndex(of: "}") {
                    let name = String(template[afterOpen..<closeIdx])
                    if isValidPlaceholderName(name) {
                        found.insert(name)
                        idx = template.index(after: closeIdx)
                        continue
                    }
                }
            }
            idx = template.index(after: idx)
        }
        return found
    }

    /// Valid dot-namespaced key: at least two dot-separated identifiers, first segment starting with
    /// a lowercase ASCII letter and remaining segments starting with an ASCII letter
    /// (`msfs2024.flightTools.externalATC.title`), matching `scripts/generate-copy.py`.
    public static func isValidKey(_ key: String) -> Bool {
        let segments = key.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return false }
        for (i, segment) in segments.enumerated() {
            guard let first = segment.unicodeScalars.first else { return false }
            let firstLower = first >= "a" && first <= "z"
            let firstUpper = first >= "A" && first <= "Z"
            if i == 0 {
                guard firstLower else { return false }
            } else {
                guard firstLower || firstUpper else { return false }
            }
            for scalar in segment.unicodeScalars {
                let isLower = scalar >= "a" && scalar <= "z"
                let isUpper = scalar >= "A" && scalar <= "Z"
                let isDigit = scalar >= "0" && scalar <= "9"
                if i == 0 {
                    guard isLower || isDigit else { return false }
                } else {
                    guard isLower || isUpper || isDigit else { return false }
                }
            }
        }
        return true
    }

    public static func isValidPlaceholderName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first else { return false }
        let firstOK = (first >= "a" && first <= "z") || (first >= "A" && first <= "Z")
        guard firstOK else { return false }
        return name.unicodeScalars.allSatisfy { s in
            (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9") || s == "_"
        }
    }

    // MARK: - Internal helpers

    private static func loadLocaleDirectory(
        at directory: URL,
        fs: FileSystemReading
    ) throws -> [String: String] {
        guard fs.directoryExists(at: directory) else {
            throw CopyCatalogError.localeDirectoryNotFound(directory.path)
        }
        let files = try fs.contentsOfDirectory(at: directory)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            throw CopyCatalogError.noCatalogFilesFound(directory.path)
        }

        let decoder = JSONDecoder()
        var merged: [String: String] = [:]
        for file in files {
            let data = try fs.readData(at: file)
            let entries: [String: String]
            do {
                entries = try decoder.decode([String: String].self, from: data)
            } catch {
                throw CopyCatalogError.invalidJSON(file: file.lastPathComponent, reason: error.localizedDescription)
            }
            for key in entries.keys.sorted() {
                guard isValidKey(key) else {
                    throw CopyCatalogError.invalidKey(key: key, file: file.lastPathComponent)
                }
                let value = entries[key] ?? ""
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CopyCatalogError.emptyValue(key: key, file: file.lastPathComponent)
                }
                if merged[key] != nil {
                    throw CopyCatalogError.duplicateKey(key: key, file: file.lastPathComponent)
                }
                merged[key] = value
            }
        }
        return merged
    }

    private static func normalizedLocaleCandidates(from preferredLocales: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        for raw in preferredLocales {
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "_", with: "-")
                .lowercased()
            guard !normalized.isEmpty else { continue }
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
            if let base = normalized.split(separator: "-").first.map(String.init),
               !base.isEmpty,
               seen.insert(base).inserted {
                result.append(base)
            }
        }
        return result
    }
}
