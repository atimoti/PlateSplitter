//
//  Preferences.swift — Plate Splitter
//
//  Preferences persisted between launches.
//
//  Stored as JSON in ~/Library/Application Support/Plate Splitter/preferences.json
//  rather than UserDefaults, because JobSettings contains dictionaries keyed by
//  plate UUIDs and nested OptionSets — JSON handles that without flattening.
//
//  What is saved
//    • JobSettings in full: profiles are re-opened from their file paths,
//      inks, margins, polarity, fill, wedge, marks, naming, dpi levels
//    • which sections are collapsed
//    • window frame and preview zoom
//
//  What is not saved: the image itself and the separated plates. Re-separating
//  is seconds of work and a stale plate cache would be worse than none.
//
//  A failed decode is non-fatal: the app starts with defaults and the bad file
//  is moved aside, so a schema change never leaves the app unable to launch.
//

import AppKit
import Foundation
import CoreGraphics

struct AppPreferences: Codable {
    var settings = JobSettings()

    var collapsedSections: [String: Bool] = [:]
    var zoom: Double = 0.6

    /// Display unit for lengths, as DimensionUnit rawValue.
    ///
    /// Optional on purpose: a preferences file written before the field existed
    /// must still decode, or the store would quarantine it and everything would
    /// open on defaults.
    var dimensionUnit: Int?

    var sourceProfilePath: String?

    /// Left-panel section order, as SettingsSectionID raw values.
    var sectionOrder: [String] = []

    /// Whether the proof rulers are shown. Optional so an older
    /// preferences.json still decodes.
    var rulersVisible: Bool?
    var outputProfilePath: String?
    var imagePath: String?

    var lastSaved: Date = Date()

    static let currentVersion = 1
    var version: Int = AppPreferences.currentVersion
}

enum PreferencesStore {

    static let appFolderName = "Plate Splitter"
    static let fileName = "preferences.json"

    // MARK: locations

    static var directoryURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                                  in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent(appFolderName, isDirectory: true)
    }

    static var fileURL: URL? {
        directoryURL?.appendingPathComponent(fileName)
    }

    // MARK: load

    static func load() -> AppPreferences {
        guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else {
            return AppPreferences()
        }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AppPreferences.self, from: data)
        } catch {
            // A schema change or a corrupt file must not stop the app launching.
            quarantine(url)
            return AppPreferences()
        }
    }

    // MARK: save

    @discardableResult
    static func save(_ preferences: AppPreferences) -> Bool {
        guard let directory = directoryURL else { return false }

        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            guard let url = fileURL else { return false }

            var payload = preferences
            payload.version = AppPreferences.currentVersion
            payload.lastSaved = Date()

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let data = try encoder.encode(payload)

            // Atomic write: a crash mid-save leaves the previous file intact.
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Reveals the file in Finder, for inspection or manual editing.
    static func revealInFinder() {
        guard let url = fileURL else {
            NSAlert.message("The preferences folder could not be located.")
            return
        }
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if let directory = directoryURL {
            NSWorkspace.shared.open(directory)
        }
    }

    /// Resetting removes the file, so the next launch starts from defaults.
    static func reset() {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: helpers

    private static func quarantine(_ url: URL) {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("preferences-broken-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: backup)
    }
}
