//
//  ProcessInkNames.swift — Plate Splitter
//
//  Process plate naming, resolved from the profile but never from a placeholder.
//
//  Why this exists
//    Process plate names used to come straight from the profile's colorant table.
//    Two cases produced wrong names:
//
//      1. A profile with no `clrt` tag. JobModel padded the list with
//         "Channel 1" … "Channel 4", and those fillers became the plate names,
//         so Cyan/Magenta/Yellow/Black were lost.
//
//      2. A profile whose colorant order is nonstandard. Channel 3 could be
//         named after an extra ink, so the black plate read "Orange".
//
//    Applying the CMYKOGV preset made this visible: the extra inks took the
//    preset's names while the process plates kept whatever the profile — or a
//    filler — had supplied.
//
//  Resolution
//    • A placeholder is rejected: empty, "Channel 3", "Ink 2".
//    • With `followProfile` off (the default), the four process plates are always
//      Cyan, Magenta, Yellow, Black, whatever the profile says.
//    • With it on, an authored profile name wins, so a profile that calls
//      channel 1 "Process Cyan" keeps that name.
//
//  Naming note: the static list is `canonicalNames`, never `canonical`, so it
//  cannot be shadowed by a parameter of that name.
//

import Foundation

enum ProcessInkNames {

    static let canonicalNames = ["Cyan", "Magenta", "Yellow", "Black"]
    static let abbreviations = ["C", "M", "Y", "K"]

    /// True for names the app generated rather than the profile author wrote.
    static func isPlaceholder(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let lower = trimmed.lowercased()

        if lower.hasPrefix("channel ") {
            let suffix = lower.dropFirst("channel ".count)
            return Int(suffix) != nil
        }
        if lower.hasPrefix("ink ") {
            let suffix = lower.dropFirst("ink ".count)
            return Int(suffix) != nil
        }
        return false
    }

    /// Name for a device channel.
    ///
    /// Channels 0…3 are the process plates; beyond that, a numbered fallback is
    /// all that can be said without an ink definition.
    static func name(index: Int,
                     profileNames: [String],
                     followProfile: Bool) -> String {

        guard index >= 0 else { return Self.canonicalNames[0] }

        if index < Self.canonicalNames.count {
            if !followProfile { return Self.canonicalNames[index] }

            if profileNames.indices.contains(index) {
                let candidate = profileNames[index]
                if !isPlaceholder(candidate) { return candidate }
            }
            return Self.canonicalNames[index]
        }

        if profileNames.indices.contains(index) {
            let candidate = profileNames[index]
            if !isPlaceholder(candidate) { return candidate }
        }
        return "Channel \(index + 1)"
    }

    /// Abbreviation is positional: C, M, Y, K, then numbered.
    static func abbreviation(index: Int) -> String {
        if index >= 0 && index < Self.abbreviations.count {
            return Self.abbreviations[index]
        }
        return "N\(index - 3)"
    }
}
