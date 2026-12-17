//
//  Presets.swift — Plate Splitter
//
//  Named settings presets, and the file they live in.
//
//  A preset is a snapshot of JobSettings under a name the user chose. Presets
//  are kept in a separate file — presets.json, beside preferences.json — so
//  that adding a preset field can never break the preferences decode, and
//  Preferences ▸ Reset Preferences… leaves saved presets alone.
//
//  What is NOT here: saving the working settings on quit. That is unchanged —
//  AppPreferences.settings is still written from the live model when the app
//  terminates, so the app reopens exactly as it was left, whether or not a
//  preset was applied.
//

import Foundation

// MARK: - One preset

struct SettingsPreset: Codable, Hashable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var settings: JobSettings
    var savedAt: Date = Date()
}

// MARK: - Store

enum PresetStore {

    static let fileName = "presets.json"

    static var fileURL: URL? {
        PreferencesStore.directoryURL?.appendingPathComponent(fileName)
    }

    /// Presets on disk. A file that no longer matches the settings schema is
    /// left in place and an empty list returned, so nothing is deleted
    /// silently — the user still has the file.
    static func load() -> [SettingsPreset] {
        guard let url = fileURL, FileManager.default.fileExists(atPath: url.path) else { return [] }

        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([SettingsPreset].self, from: data)
        } catch {
            return []
        }
    }

    @discardableResult
    static func save(_ presets: [SettingsPreset]) -> Bool {
        guard let directory = PreferencesStore.directoryURL, let url = fileURL else { return false }

        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601

            let data = try encoder.encode(presets)
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    /// Lowest unclaimed "Preset N", counting from 1.
    ///
    /// Matching is case-insensitive and ignores surrounding whitespace, so
    /// "preset 2" or " Preset 2 " blocks "Preset 2" — a saved name is never
    /// silently replaced by the suggestion.
    static func nextAvailableName(existing: [SettingsPreset]) -> String {
        let used = Set(existing.map {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })

        var number = 1
        while used.contains("preset \(number)") { number += 1 }
        return "Preset \(number)"
    }
}
