//
//  JobModel.swift — Plate Splitter
//
//  Job state: profiles, profile-derived ink specification, separation,
//  composite proof, multi-DPI export.
//
//  Separation routes through the output profile's own N-channel transform
//  (DeviceNTransform.swift) whenever the profile declares more than four
//  channels. Ink plates then come from the profile itself — one per channel —
//  instead of being arithmetically derived from CMYK. The arithmetic engine is
//  kept only as a fallback, and the UI states which one ran.
//

import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class JobModel {

    var imageURL: URL?
    var image: CGImage?
    var imageName: String = ""
    var embeddedProfileName: String?

    var sourceURL: URL?
    var sourceInfo: ICCProfileInfo?
    var sourceSpace: CGColorSpace?

    var outputURL: URL?
    var outputInfo: ICCProfileInfo?
    var outputSpace: CGColorSpace?
    var outputProfileData: Data?

    var settings = JobSettings()
    var plates: [Plate] = []
    var thumbnails: [String: NSImage] = [:]
    var inkLabs: [Int: LabColor] = [:]        // keyed by absolute device channel

    /// Plates as they were before process light/dark splitting. The composite
    /// proof is built from these: a split divides one process colour into two
    /// plates rather than removing it, so compositing from the split set would
    /// drop that colour entirely.
    private var proofPlates: [Plate] = []

    var previewMode: PreviewMode = .composite
    /// Pixel size the page geometry is built from: the first plate once
    /// separated, otherwise the loaded image.
    var pageGeometryPixels: (width: Int, height: Int)? {
        if let plate = plates.first { return (plate.width, plate.height) }
        if let image { return (image.width, image.height) }
        return nil
    }

    var preview: NSImage?
    /// Screen magnification of the proof. The page is re-rendered at the
    /// resolution this needs, so zooming in shows plate detail instead of an
    /// upscaled thumbnail.
    var previewZoom: Double = 0.6

    /// Route through ColorSync and the profile's N-channel transform.
    var useProfileTransform: Bool = true

    var status: String = "Open an image, then a source and an output profile."
    var warnings: [String] = []
    var engineNote: String = "Engine: not run yet."
    var onUpdate: (() -> Void)?

    private var lastSeparationSignature = ""
    private var pending: DispatchWorkItem?

    private var cachedComposite: CGImage?
    private var cachedCompositeSignature = ""

    /// Device-space planes from the last N-channel separation, reused for the
    /// composite proof so the overprint comes from the profile too.
    private var deviceNPlanes: [[InkSample]]?
    private var deviceNChannelCount = 0

    // MARK: - Profile specification

    var spec: ProfileInkSpec { ProfileInkSpec.from(info: outputInfo) }

        var usesDeviceN: Bool {
        // RGB mode is an RGB job whatever profile is loaded; the device
        // transform would otherwise replace the R/G/B channels with the
        // profile's N device channels and the Mode popup would look inert.
        useProfileTransform
            && DeviceNEngine.isSupported
            && spec.isMultiChannel
            && settings.mode != .rgb
    }

    var maxInkCount: Int { spec.maxInks }

    /// Validation messages for the current ink set against the profile.
    var specIssues: [String] {
        var issues = InkSpecValidator.issues(spec: spec, inks: settings.inks)

        // Weights drive the arithmetic fallback only; the profile decides ink
        // amounts when its N-channel transform is used, so an unweighted ink is
        // not a fault there.
        if usesDeviceN {
            issues = issues.filter { !$0.hasSuffix("so its plate will be empty.") }
        }

        if !settings.limitInksToProfileChannels {
            // Keeping the list across profiles is not an error: say what will
            // not be exported rather than what "exceeds" the profile.
            issues = issues.filter { !$0.hasPrefix("Profile supports") }

            let surplus = inksOutsideProfile
            if !surplus.isEmpty {
                let channels = surplus.map { $0.channelIndex + 5 }.sorted()
                let list = channels.prefix(8).map(String.init).joined(separator: ", ")
                let more = channels.count > 8 ? " …" : ""
                issues.append("\(surplus.count) ink(s) fall outside the profile's \(spec.maxInks) extra channel(s) and will not be exported (channels \(list)\(more)).")
            }
        }

        return issues
    }

    /// Inks kept in the list but not addressable on the current profile:
    /// out of range, or sharing a channel already claimed by an earlier ink.
    var inksOutsideProfile: [InkDefinition] {
        guard spec.isKnown else { return [] }
        let limit = spec.maxInks
        var seen: Set<Int> = []
        var result: [InkDefinition] = []

        for ink in settings.inks {
            if ink.channelIndex < 0 || ink.channelIndex >= limit {
                result.append(ink)
            } else if seen.contains(ink.channelIndex) {
                result.append(ink)
            } else {
                seen.insert(ink.channelIndex)
            }
        }
        return result
    }

    // MARK: - Intake

    func loadImage(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            NSAlert.message("That image could not be read. Try a TIFF, PNG or JPEG.")
            return
        }

        image = cgImage
        imageURL = url
        imageName = url.deletingPathExtension().lastPathComponent

        embeddedProfileName = nil
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let name = properties[kCGImagePropertyProfileName] as? String,
           !name.isEmpty {
            embeddedProfileName = name
        }

        var note = "Image \(cgImage.width) × \(cgImage.height) px loaded."
        if let embedded = embeddedProfileName { note += " Embedded profile: \(embedded)." }
        status = note
        separate()
    }

    func loadSourceProfile(_ url: URL) {
        do {
            let info = try ICCParser.parse(url: url)
            let data = try Data(contentsOf: url)
            sourceInfo = info
            sourceSpace = CGColorSpace(iccData: data as CFData)
            sourceURL = url
            status = "Source profile \(info.profileName) loaded (\(info.dataColorSpaceSignature.trimmingCharacters(in: .whitespaces)), \(info.channelCount) ch)."
            separate()
        } catch {
            NSAlert.message(error.localizedDescription)
        }
    }

    func loadOutputProfile(_ url: URL) {
        do {
            let info = try ICCParser.parse(url: url)
            let data = try Data(contentsOf: url)
            outputInfo = info
            outputSpace = CGColorSpace(iccData: data as CFData)
            outputProfileData = data
            outputURL = url

            let spec = ProfileInkSpec.from(info: info)

            if spec.isMultiChannel {
                settings.mode = spec.declaredChannels == 7 ? .cmykOGV : .cmykN

                // The profile only reports its capacity. No ink is created and
                // no LAB is read: the ink count below decides what exists.
                resizeInks(to: settings.extraInkCount)

                status = "Output profile \(info.profileName) loaded — \(spec.declaredChannels) channels, \(spec.maxInks) extra channel(s) available. Set the ink count to place plates."
            } else if info.dataColorSpaceSignature == "CMYK" {
                settings.mode = settings.inks.isEmpty ? .cmyk : .cmykN
                status = "Output profile \(info.profileName) loaded (\(info.dataColorSpaceSignature.trimmingCharacters(in: .whitespaces)), 4 ch)."
            } else {
                status = "Output profile \(info.profileName) loaded (\(info.dataColorSpaceSignature.trimmingCharacters(in: .whitespaces)))."
            }

            separate()
        } catch {
            NSAlert.message(error.localizedDescription)
        }
    }

    func clearSourceProfile() {
        sourceInfo = nil
        sourceSpace = nil
        sourceURL = nil
        status = "Source profile cleared — the image is treated as sRGB."
        separate()
    }

    // MARK: - Ink editing

    private func nextFreeChannel() -> Int {
        let used = Set(settings.inks.map { $0.channelIndex })
        for channel in 0..<max(1, maxInkCount) where !used.contains(channel) {
            return channel
        }
        return max(0, maxInkCount - 1)
    }

    /// Resizes the ink list to exactly `requested`, keeping the inks already
    /// present in channel order and creating new ones on free channels.
    @discardableResult
    func resizeInks(to requested: Int) -> (inks: [InkDefinition], notes: [String]) {
        var notes: [String] = []
        let capacity = spec.maxInks
        var target = max(0, requested)

        if capacity > 0 && settings.limitInksToProfileChannels && target > capacity {
            notes.append("The profile carries \(capacity) extra channel(s); the ink count was held at \(capacity).")
            target = capacity
        }
        if capacity <= 0 && target > 0 {
            notes.append("No multi-channel output profile is loaded, so no extra ink can be placed.")
            target = 0
        }

        var kept = settings.inks.sorted { $0.channelIndex < $1.channelIndex }
        if kept.count > target { kept = Array(kept.prefix(target)) }

        var used = Set(kept.map { $0.channelIndex })
        var channel = 0
        while kept.count < target {
            while used.contains(channel) { channel += 1 }
            var ink = InkDefinition()
            ink.channelIndex = channel
            ink.name = spec.extraNames.indices.contains(channel)
                ? spec.extraNames[channel]
                : "Channel \(channel + 5)"
            ink.abbr = "N\(channel + 1)"
            kept.append(ink)
            used.insert(channel)
        }

        settings.inks = kept
        settings.extraInkCount = target
        if target > 0 && settings.mode == .cmyk { settings.mode = .cmykN }

        return (kept, notes)
    }

    /// Sets the ink count and re-separates.
    func applyInkCount(_ count: Int, reason: String? = nil) {
        let result = resizeInks(to: count)

        if let reason {
            status = reason
        } else {
            status = "Ink count set to \(settings.extraInkCount)."
        }
        if !result.notes.isEmpty {
            status += " " + result.notes.joined(separator: " ")
        }
        separate()
    }

    func addInk() {
        guard spec.maxInks > 0 else {
            NSAlert.message("Load a multi-channel output profile first; its channels bound the ink count.")
            return
        }
        guard settings.extraInkCount < spec.maxInks else {
            NSAlert.message("This profile declares \(spec.declaredChannels) channels, so it carries \(spec.maxInks) extra ink(s). No further ink can be added.")
            return
        }
        let next = settings.extraInkCount + 1
        applyInkCount(next, reason: "Ink count raised to \(next).")
    }

    /// Drops the last `count` inks, by channel order.
    func removeLastInks(_ count: Int) {
        guard count > 0, !settings.inks.isEmpty else { return }
        let removed = min(count, settings.extraInkCount)
        let target = max(0, settings.extraInkCount - removed)
        applyInkCount(target, reason: "Removed \(removed) ink(s); \(target) remain.")
    }

    /// Clears the whole ink list in one step.
    func removeAllInks() {
        guard !settings.inks.isEmpty else { return }
        let removed = settings.inks.count
        settings.inks = []
        settings.extraInkCount = 0
        if settings.mode != .rgb { settings.mode = .cmyk }
        status = "Removed all \(removed) extra ink(s); this job is CMYK only."
        separate()
    }

    func addInkFromProfile() {
        let spec = self.spec
        guard spec.isMultiChannel else {
            NSAlert.message("This output profile is CMYK-only, so it carries no extra ink names.")
            return
        }

        var derived = InkDefinition.fromColorants(spec.extraNames)
        derived = Array(derived.prefix(spec.maxInks))

        if derived.isEmpty {
            derived = (0..<spec.maxInks).map { channel in
                var ink = InkDefinition()
                ink.channelIndex = channel
                ink.name = spec.extraNames.indices.contains(channel)
                    ? spec.extraNames[channel]
                    : "Channel \(channel + 5)"
                ink.abbr = "N\(channel + 1)"
                return ink
            }
        }

        settings.inks = derived
        settings.extraInkCount = derived.count
        settings.mode = .cmykN

        if settings.autoMapFromLab { readChannelLabs(silent: true) }
        status = "Rebuilt \(derived.count) ink(s) for the profile's \(spec.declaredChannels) channels."
        separate()
    }

    func applyOGVPreset() {
        let spec = self.spec
        var preset = InkDefinition.ogvPreset()
        if spec.isKnown { preset = Array(preset.prefix(spec.maxInks)) }
        settings.mode = .cmykOGV
        settings.inks = preset
        settings.extraInkCount = preset.count

        if settings.autoMapFromLab { readChannelLabs(silent: true) }
        status = "CMYKOGV preset applied: Orange, Green, Violet."
        separate()
    }

    func removeInk(id: UUID) {
        settings.inks.removeAll { $0.id == id }
        settings.extraInkCount = settings.inks.count
        status = "Ink removed; \(settings.inks.count) remain."
        separate()
    }

    // MARK: - LAB

    /// Reads each channel's solid patch through the profile. This is the
    /// authoritative LAB source for an N-channel profile: one patch per
    /// channel, no interpolation and no invented mixture.
    func readChannelLabs(silent: Bool = false) {
        guard let data = outputProfileData, spec.isMultiChannel else {
            if !silent {
                NSAlert.message("Load a multi-channel output profile first; its channels carry the ink colours.")
            }
            return
        }

        let labs = DeviceNEngine.channelLabs(
            channelCount: spec.declaredChannels,
            profileData: data,
            intent: settings.intent
        )

        guard !labs.isEmpty else {
            if !silent { NSAlert.message("The profile's channel transform could not be sampled into LAB.") }
            return
        }

        for (channel, lab) in labs.enumerated() {
            guard let lab else { continue }
            if channel >= 4 {
                let inkChannel = channel - 4
                if let index = settings.inks.firstIndex(where: { $0.channelIndex == inkChannel }) {
                    settings.inks[index].lab = lab
                }
            }
        }

        if settings.deriveNamesFromLab { applyLabNames(silent: true) }

        if !silent {
            status = "Read LAB for \(labs.count) channel(s) from the profile."
            separate()
        }
    }

    /// Fallback path only: derives process weights from LAB hue using a CMYK
    /// grid sampled through the profile.
    func mapInksFromLab(silent: Bool = false) {
        if usesDeviceN {
            readChannelLabs(silent: silent)
            if !silent { separate() }
            return
        }

        guard let space = outputSpace, outputInfo?.dataColorSpaceSignature == "CMYK" else {
            if !silent {
                NSAlert.message("A four-channel CMYK output profile is needed to sample LAB values.")
            }
            return
        }
        guard !settings.inks.isEmpty else { return }

        let samples = InkLabIndex.build(space: space)
        guard !samples.isEmpty else {
            if !silent { NSAlert.message("The profile could not be sampled into LAB.") }
            return
        }

        var used: [LabColor] = []
        let count = settings.inks.count

        for index in settings.inks.indices {
            let ink = settings.inks[index]
            let hue = InkAutoAssigner.hueHint(name: ink.name, ordinal: index, count: count)

            guard let sample = InkLabIndex.nearest(toHue: hue, samples: samples, used: used) else { continue }

            settings.inks[index].weights = sample.weights
            settings.inks[index].combine = .substitutive

            let lab = InkAutoAssigner.appearance(for: sample.weights, space: space) ?? sample.lab
            settings.inks[index].lab = lab
            used.append(lab)
        }

        if settings.deriveNamesFromLab { applyLabNames(silent: true) }

        if !silent {
            status = "Mapped \(count) ink(s) onto process weights from LAB hue."
            separate()
        }
    }

    /// Samples one ink's current state into LAB.
    func sampleLab(for id: UUID) {
        guard let index = settings.inks.firstIndex(where: { $0.id == id }) else { return }
        let ink = settings.inks[index]

        if usesDeviceN, let data = outputProfileData {
            let labs = DeviceNEngine.channelLabs(
                channelCount: spec.declaredChannels,
                profileData: data,
                intent: settings.intent
            )
            let channel = ink.channelIndex + 4
            guard labs.indices.contains(channel), let lab = labs[channel] else {
                NSAlert.message("Channel \(channel + 1) could not be sampled.")
                return
            }
            settings.inks[index].lab = lab
            status = "\(ink.name): \(lab.summary)"
            separate()
            return
        }

        guard let space = outputSpace, outputInfo?.dataColorSpaceSignature == "CMYK" else {
            NSAlert.message("Load a four-channel CMYK output profile first.")
            return
        }
        guard let lab = InkAutoAssigner.appearance(for: ink.effectiveWeights, space: space) else {
            NSAlert.message("That combination could not be sampled.")
            return
        }

        settings.inks[index].lab = lab
        status = "\(ink.name): \(lab.summary)"
        separate()
    }

    /// Renames every ink from its LAB appearance, uniquely.
    func applyLabNames(silent: Bool = false) {
        guard !settings.inks.isEmpty else { return }

        let labs: [LabColor] = settings.inks.map { ink in
            ink.lab ?? LabColor(l: 55, a: 0, b: 0)
        }

        let suggestions = LabNamer.uniqueNames(for: labs)
        for index in settings.inks.indices {
            settings.inks[index].lab = labs[index]
            settings.inks[index].name = suggestions[index].name
            settings.inks[index].abbr = suggestions[index].abbr
        }

        if !silent {
            status = "Named \(settings.inks.count) ink(s) from LAB."
            separate()
        }
    }

    func inkForChannel(_ channel: Int) -> InkDefinition? {
        guard channel >= 4 else { return nil }
        return settings.inks.first { $0.channelIndex == channel - 4 }
    }

    func labForPlate(_ plate: Plate) -> LabColor? {
        inkLabs[plate.channel] ?? inkForChannel(plate.channel)?.lab
    }

    // MARK: - Separation

    func separationSignature() -> String {
        let inks = settings.inks.map { ink in
            [
                ink.id.uuidString,
                "\(ink.enabled)",
                "\(ink.channelIndex)",
                "\(ink.weights.c)", "\(ink.weights.m)", "\(ink.weights.y)", "\(ink.weights.k)",
                "\(ink.combine.rawValue)",
                ink.lab.map { "\($0.l),\($0.a),\($0.b)" } ?? "nolab",
                "\(ink.gain)", "\(ink.gamma)", "\(ink.threshold)",
                "\(ink.splitLight)", "\(ink.handoff)", "\(ink.lightGain)",
                "\(ink.lightGamma)", "\(ink.darkGain)", "\(ink.darkGamma)",
                ink.curves.signature
            ].joined(separator: ",")
        }.joined(separator: "|")

        return [
            "\(settings.mode.rawValue)",
            "\(settings.intent.rawValue)",
            "\(settings.applyInkLimit)",
            "\(settings.totalInkLimit)",
            "\(settings.rgbInvert)",
            "\(settings.limitInksToProfileChannels)",
            "\(useProfileTransform)",
            "\(settings.processSplits.signature)",
            sourceURL?.lastPathComponent ?? "no-source",
            outputURL?.lastPathComponent ?? "no-output",
            "\(spec.declaredChannels)",
            inks
        ].joined(separator: "#")
    }

    func settingsChanged(affectsSeparation: Bool) {
        if affectsSeparation, separationSignature() != lastSeparationSignature {
            scheduleSeparate()
            return
        }
        schedulePreviewRefresh()
    }

    private func scheduleSeparate() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.separate() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    func separate() {
        guard let image else {
            plates = []
            proofPlates = []
            thumbnails = [:]
            inkLabs = [:]
            preview = nil
            warnings = specIssues
            engineNote = "Engine: waiting for an image."
            clearDeviceN()
            invalidateComposite()
            onUpdate?()
            return
        }

        // The defined ink count is authoritative: settle the list before any
        // work, so plates exist for exactly the inks this job asks for.
        var notes: [String] = []
        let settled = resizeInks(to: settings.extraInkCount)
        notes.append(contentsOf: settled.notes)

        if !PageLayout.pageFitsBorder(settings) {
            notes.append("The page is smaller than twice the border band, so the printable area is squeezed.")
        }

        var collected = specIssues + notes
        collected.append(contentsOf: sourceInfo?.notes ?? [])

        if usesDeviceN {
            if runDeviceNSeparation(image: image, collected: &collected) {
                finishSeparation(collected: collected)
                return
            }
            collected.append("The profile's N-channel transform could not be built, so the arithmetic engine was used instead. Ink amounts are then derived from CMYK rather than taken from the profile.")
        }

        runArithmeticSeparation(image: image, collected: &collected)
        finishSeparation(collected: collected)
    }

    /// True when the profile's own transform produced the plates.
    private func runDeviceNSeparation(image: CGImage, collected: inout [String]) -> Bool {
        guard let data = outputProfileData else { return false }

        let channelCount = spec.declaredChannels
        guard channelCount > 4, channelCount <= ProfileInkSpec.hardCap else { return false }

        // Honour the source profile first, then hand 16-bit sRGB samples on.
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let workingSpace: CGColorSpace
        if let source = sourceSpace, source.numberOfComponents == 3 { workingSpace = source }
        else if let source = sourceSpace, source.numberOfComponents == 4, outputInfo?.dataColorSpaceSignature != nil { workingSpace = source }
        else { workingSpace = sRGB }

        let intermediate = ImageOps.image(in: workingSpace, from: image,
                                          width: image.width, height: image.height) ?? image

        guard let rgb = try? ImageOps.rgbPixels16(intermediate, width: image.width,
                                                  height: image.height, space: sRGB) else {
            return false
        }

        guard let output = DeviceNEngine.separate(
            rgb: rgb,
            width: image.width,
            height: image.height,
            profileData: data,
            channelCount: channelCount,
            intent: settings.intent
        ) else { return false }

        let labs = DeviceNEngine.channelLabs(
            channelCount: channelCount,
            profileData: data,
            intent: settings.intent
        )

        var inkNames = outputInfo?.colorantNames ?? []
        if inkNames.count < channelCount {
            inkNames.append(contentsOf: (inkNames.count..<channelCount).map { "Channel \($0 + 1)" })
        }

        let built = DeviceNEngine.plates(output: output,
                                         labs: labs,
                                         inkNames: inkNames,
                                         settings: settings)

        if settings.applyInkLimit {
            collected.append("The total ink limit is applied by the profile's own transform here; this build does not add a second limit step.")
        }

        // Process light/dark splits are applied after separation, so the profile
        // transform and the arithmetic fallback split identically.
        proofPlates = settings.processSplits.anySplit ? built : []
        plates = ProcessPlateSplitter.apply(built, settings: settings)

        inkLabs = [:]
        for (channel, lab) in labs.enumerated() {
            if let lab { inkLabs[channel] = lab }
        }

        // Channels that belong to no defined ink contribute nothing, so the
        // proof matches the plates rather than the profile's full gamut.
        var masked = output.planes
        let definedChannels = Set(settings.inks.map { $0.channelIndex + 4 })
        let blank = [InkSample](repeating: 0, count: image.width * image.height)
        for channel in 4..<channelCount where !definedChannels.contains(channel) {
            masked[channel] = blank
        }

        deviceNPlanes = masked
        deviceNChannelCount = channelCount

        engineNote = "Engine: profile N-channel transform · \(channelCount) channels"

        if let selected = previewMode.isComposite ? nil : previewMode,
           case .plate(let key) = selected,
           !plates.contains(where: { $0.key == key }) {
            previewMode = .composite
        }

        lastSeparationSignature = separationSignature()
        invalidateComposite()
        buildThumbnails()
        status = "Separated \(plates.count) plate(s) through the profile's \(channelCount)-channel transform at \(Int(settings.outputDPI)) dpi."
        return true
    }

    private func runArithmeticSeparation(image: CGImage, collected: inout [String]) {
        clearDeviceN()

        let inkNames = outputInfo?.colorantNames ?? []
        let outputIsCMYK = outputInfo?.dataColorSpaceSignature == "CMYK"
        let sourceIsCMYK = sourceInfo?.dataColorSpaceSignature == "CMYK"

        do {
            let result = try SeparationEngine.separate(
                image: image,
                sourceSpace: sourceSpace,
                sourceIsCMYK: sourceIsCMYK,
                targetSpace: outputSpace,
                targetIsCMYK: outputIsCMYK,
                inkNames: inkNames,
                settings: settings
            )

            // Extras arrive with the ink's 0-based extra channel; lift it to the
            // absolute device channel so plate identity, LAB lookup and the
            // manifest agree with the profile's numbering.
            plates = result.plates.map { plate in
                guard plate.isExtraInk else { return plate }
                return Plate(key: plate.key, name: plate.name, abbr: plate.abbr,
                             channel: plate.channel + 4,
                             width: plate.width, height: plate.height,
                             ink: plate.ink, coverage: plate.coverage,
                             isExtraInk: true)
            }

            proofPlates = settings.processSplits.anySplit ? plates : []
            plates = ProcessPlateSplitter.apply(plates, settings: settings)

            collected.append(contentsOf: result.warnings)

            inkLabs = [:]
            for (inkChannel, lab) in result.inkLabs {
                inkLabs[inkChannel + 4] = lab
            }

            engineNote = "Engine: arithmetic derivation (fallback)"

            if !previewMode.isComposite,
               case .plate(let key) = previewMode,
               !plates.contains(where: { $0.key == key }) {
                previewMode = .composite
            }

            lastSeparationSignature = separationSignature()
            invalidateComposite()
            buildThumbnails()
            status = "Separated \(plates.count) plate(s) at \(Int(settings.outputDPI)) dpi."
        } catch {
            collected.append(error.localizedDescription)
            engineNote = "Engine: failed."
        }
    }

    private func finishSeparation(collected: [String]) {
        warnings = collected
        refreshPreview()
        onUpdate?()
    }

    private func clearDeviceN() {
        deviceNPlanes = nil
        deviceNChannelCount = 0
    }

    private func invalidateComposite() {
        cachedComposite = nil
        cachedCompositeSignature = ""
    }

    private func buildThumbnails() {
        var map: [String: NSImage] = [:]
        for plate in plates {
            if let cgImage = PlateImage.thumbnail(ink: plate.ink,
                                                 width: plate.width,
                                                 height: plate.height,
                                                 maxDimension: 360) {
                map[plate.key] = NSImage(cgImage: cgImage,
                                         size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        thumbnails = map
    }

    // MARK: - Composite

    private func downsamplePlanes(_ planes: [[UInt16]], width: Int, height: Int, stride: Int) -> [[UInt16]] {
        guard stride > 1 else { return planes }
        let newWidth = max(1, width / stride)
        let newHeight = max(1, height / stride)

        // Box average over the stride block. Taking every stride-th sample
        // (nearest neighbour) dropped thin lines and aliased, which read as a
        // loss of resolution against the plate preview, which is rendered from
        // the full-resolution plate.
        let samples = Double(stride * stride)

        return planes.map { plane in
            var result = [UInt16](repeating: 0, count: newWidth * newHeight)
            for y in 0..<newHeight {
                let baseY = y * stride
                for x in 0..<newWidth {
                    let baseX = x * stride
                    var total = 0.0
                    for dy in 0..<stride {
                        let row = min(height - 1, baseY + dy) * width
                        for dx in 0..<stride {
                            total += Double(plane[row + min(width - 1, baseX + dx)])
                        }
                    }
                    result[y * newWidth + x] = UInt16((total / samples).rounded())
                }
            }
            return result
        }
    }


    /// Composite proof. For the preview it is downsampled by `stride`, chosen
    /// by refreshPreview so the bitmap is at least as sharp as the page it is
    /// drawn into; for export `stride` is 1 and it is full resolution.
    private func compositeImage(forPreview: Bool, stride: Int = 1) -> CGImage? {
        guard !plates.isEmpty else { return nil }

        let signature = separationSignature() + "#\(forPreview ? stride : 0)"
        if forPreview, let cached = cachedComposite, cachedCompositeSignature == signature {
            return cached
        }

        let effectiveStride = forPreview ? max(1, stride) : 1
        let built: CGImage?

        if let planes = deviceNPlanes, deviceNChannelCount > 4, let data = outputProfileData {
            let width = plates.first?.width ?? 0
            let height = plates.first?.height ?? 0

            if forPreview, effectiveStride > 1 {
                let scaled = downsamplePlanes(planes, width: width, height: height, stride: effectiveStride)
                built = DeviceNEngine.composite(
                    planes: scaled,
                    channelCount: deviceNChannelCount,
                    width: max(1, width / effectiveStride),
                    height: max(1, height / effectiveStride),
                    profileData: data,
                    intent: settings.intent
                )
            } else {
                built = DeviceNEngine.composite(
                    planes: planes,
                    channelCount: deviceNChannelCount,
                    width: width,
                    height: height,
                    profileData: data,
                    intent: settings.intent
                )
            }
        } else {
            // Composite the unsplit plates: a split divides one process colour
            // into two plates, it does not remove it from the image.
            let compositePlates = proofPlates.isEmpty ? plates : proofPlates

            var source = compositePlates
            if forPreview, effectiveStride > 1 {
                // Interpolated downsample, the same path an export resample takes: a
                // sampled pixel per stride dropped thin lines and aliased.
                source = compositePlates.map { PlateResampler.resample($0, factor: 1.0 / Double(effectiveStride)) }
            }

            built = CompositeProof16.composite(
                plates: source,
                settings: settings,
                targetSpace: outputSpace,
                targetIsCMYK: outputInfo?.dataColorSpaceSignature == "CMYK",
                inkLabs: inkLabs
            )
        }

        if forPreview {
            cachedComposite = built
            cachedCompositeSignature = signature
        }
        return built
    }

    // MARK: - Naming

    /// Stores a curve edit for an extra ink and re-separates.
    func setInkCurves(_ curves: SplitCurves, forInk id: UUID) {
        guard let index = settings.inks.firstIndex(where: { $0.id == id }) else { return }
        settings.inks[index].curves = curves
        settingsChanged(affectsSeparation: true)
    }

    func index(of plate: Plate) -> Int {
        plates.firstIndex(where: { $0.key == plate.key }) ?? 0
    }

    func resolvedName(for plate: Plate) -> String {
        let override = settings.naming.overrides[plate.key] ?? ""
        if !override.trimmingCharacters(in: .whitespaces).isEmpty { return override }

        var name = TokenExpander.expand(
            settings.naming.plateTemplate,
            plate: plate,
            plateName: plate.name,
            index: index(of: plate),
            count: plates.count,
            profileName: outputInfo?.profileName ?? "",
            imageName: imageName,
            dpi: settings.outputDPI,
            mode: settings.mode,
            lab: labForPlate(plate)
        )

        name = settings.naming.prefix + name + settings.naming.suffix
        if settings.naming.uppercase { name = name.uppercased() }
        return name.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Shared band

    /// Margin band shared by the composite proof and every plate: the largest
    /// band any page in the set needs. Without this, a plate whose caption or
    /// wedge is switched off per plate got a shallower margin than the composite
    /// and stopped lining up with it.
    func sharedBandMM() -> Double {
        var band = BorderLayout.requiredMarginMM(settings)
        for plate in plates {
            let resolved = settings.resolvedSettings(forPlate: plate.key)
            band = max(band, BorderLayout.requiredMarginMM(resolved))
        }
        return band
    }


    // MARK: - Preview

    private var previewWork: DispatchWorkItem?

    /// Coalesces a burst of edits into one page render. Typing in the border
    /// text, dragging a slider or dragging on the proof would otherwise render
    /// the page once per tick — at high zoom that is a multi-megapixel 16-bit
    /// page every time.
    func schedulePreviewRefresh(delay: TimeInterval = 0.05) {
        previewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshPreview() }
        previewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Cancels any coalesced render and draws now — a zoom release, where the
    /// new magnification must be shown at once.
    func refreshPreviewNow() {
        previewWork?.cancel()
        refreshPreview()
    }

    func refreshPreview() {
        defer { onUpdate?() }

        guard !plates.isEmpty else {
            preview = nil
            return
        }

        let profileName = outputInfo?.profileName ?? "No output profile"
        let dpi = settings.outputDPI
        let bandMM = sharedBandMM()
        let zoom = min(max(previewZoom, 0.1), 8.0)

        // What the proof is displayed at: the page fitted into 1500 points,
        // times the zoom. It is rendered at that scale rather than at a fixed
        // thumbnail size, so zooming in shows plate detail instead of an
        // upscaled bitmap — the resolution that used to be lost on screen.
        let referenceWidth = Double(plates.first?.width ?? 1)
        let referenceHeight = Double(plates.first?.height ?? 1)
        let platePagePixels = PageLayout.pageMaxMM(imageWidthPixels: referenceWidth,
                                                   imageHeightPixels: referenceHeight,
                                                   settings: settings.proofSettings(band: bandMM),
                                                   dpi: dpi) * (dpi / 25.4)
        let displayPixels = min(max(platePagePixels, 1.0), 1500.0) * zoom
        let displayScale = displayPixels / max(platePagePixels, 1.0)

        switch previewMode {

        case .composite:
            let stride = previewStride(forDisplayScale: displayScale)
            let effectiveDPI = dpi / Double(stride)
            let proofPageSettings = settings.proofSettings(band: bandMM)

            guard let composite = compositeImage(forPreview: true, stride: stride) else {
                preview = nil
                return
            }

            let pagePixels = PageLayout.pageMaxMM(imageWidthPixels: Double(composite.width),
                                                  imageHeightPixels: Double(composite.height),
                                                  settings: proofPageSettings,
                                                  dpi: effectiveDPI) * (effectiveDPI / 25.4)
            let renderScale = previewRenderScale(displayPixels: displayPixels,
                                                 pagePixels: pagePixels)

            if let page = PageRenderer.compositePage(
                composite: composite, settings: proofPageSettings,
                title: "Composite", profileName: profileName,
                imageName: imageName, scale: renderScale, dpi: effectiveDPI,
                reportDPI: dpi
            ) {
                preview = NSImage(cgImage: page,
                                  size: previewDisplaySize(page: page, maxDimension: displayPixels))
            } else {
                preview = nil
            }

        case .plate(let key):
            guard let plate = plates.first(where: { $0.key == key }) else {
                preview = nil
                return
            }

            let plateSettings = settings.pageSettings(forPlate: plate.key, band: bandMM)
            let pagePixels = PageLayout.pageMaxMM(imageWidthPixels: Double(plate.width),
                                                  imageHeightPixels: Double(plate.height),
                                                  settings: plateSettings,
                                                  dpi: dpi) * (dpi / 25.4)
            let renderScale = previewRenderScale(displayPixels: displayPixels,
                                                 pagePixels: pagePixels)

            if let page = PageRenderer.platePage(
                plate: plate, settings: plateSettings,
                plateName: resolvedName(for: plate),
                profileName: profileName, imageName: imageName,
                index: index(of: plate), count: plates.count,
                scale: renderScale, dpi: dpi,
                lab: labForPlate(plate)
            ) {
                preview = NSImage(cgImage: page,
                                  size: previewDisplaySize(page: page, maxDimension: displayPixels))
            } else {
                preview = nil
            }
        }
    }

    // MARK: - Preview resolution

    /// Page pixels and the reference display size of the page currently
    /// previewed, for an actual-size zoom: one page pixel per screen point is
    /// reached at zoom = pagePixels / min(pagePixels, 1500).
    func previewPageReference() -> (pagePixels: Double, referencePixels: Double)? {
        let plate: Plate?
        if case .plate(let key) = previewMode {
            plate = plates.first { $0.key == key }
        } else {
            plate = plates.first
        }
        guard let plate else { return nil }

        let bandMM = sharedBandMM()
        let pageSettings: JobSettings
        if case .plate = previewMode {
            pageSettings = settings.pageSettings(forPlate: plate.key, band: bandMM)
        } else {
            pageSettings = settings.proofSettings(band: bandMM)
        }

        let dpi = settings.outputDPI
        let pageMM = PageLayout.pageMaxMM(imageWidthPixels: Double(plate.width),
                                          imageHeightPixels: Double(plate.height),
                                          settings: pageSettings,
                                          dpi: dpi)
        let pagePixels = pageMM * (dpi / 25.4)
        guard pagePixels > 0 else { return nil }
        return (pagePixels, min(max(pagePixels, 1.0), 1500.0))
    }

    /// Sets the proof magnification. The preview is re-rendered when the scale
    /// the magnification needs differs from the one on screen.
    func setPreviewZoom(_ value: Double) {
        let clamped = min(max(value, 0.1), 8.0)
        guard abs(clamped - previewZoom) > 0.0001 else { return }
        previewZoom = clamped
        refreshPreviewNow()
    }

    /// Render scale for a preview page: what the on-screen display needs, up
    /// to the page's own pixels, quantised to eighths so a zoom drag does not
    /// re-render for every tick.
    private func previewRenderScale(displayPixels: Double, pagePixels: Double) -> Double {
        let wanted = min(1.0, displayPixels / max(pagePixels, 1.0))
        let step = 1.0 / 8.0
        let clamped = min(max(wanted, step), 1.0)
        return min(1.0, (clamped / step).rounded(.up) * step)
    }

    /// Display size for a rendered page: its longest side is `maxDimension`
    /// points, so the proof stays the size the zoom asks for whatever the
    /// bitmap resolution is.
    private func previewDisplaySize(page: CGImage, maxDimension: Double) -> NSSize {
        let longest = Double(max(page.width, page.height))
        let factor = longest > 0 ? maxDimension / longest : 1
        return NSSize(width: Double(page.width) * factor,
                      height: Double(page.height) * factor)
    }

    /// Stride for the downsampled composite preview.
    ///
    /// Each composite preview pixel stands for `stride` plate pixels, so the
    /// stride must stay at or below 1/displayScale to be as sharp as the page
    /// render. It is raised when the result would exceed a roughly 24 MP
    /// budget, which keeps a 100 MP job responsive while zoomed in.
    private func previewStride(forDisplayScale displayScale: Double) -> Int {
        var stride = 1
        if displayScale > 0.0001 {
            stride = max(1, min(8, Int((1.0 / displayScale).rounded(.down))))
        }
        if let largest = plates.map({ max($0.width, $0.height) }).max(), largest > 0 {
            let budgetStride = max(1, Int((Double(largest) / 4900.0).rounded(.up)))
            stride = max(stride, budgetStride)
        }
        return stride
    }

    // MARK: - Export

    func exportPlates() {
        guard !plates.isEmpty else {
            NSAlert.message("Separate the image first, then export.")
            return
        }

        let issues = specIssues
        if !issues.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Ink set does not match the profile"
            alert.informativeText = issues.joined(separator: "\n") + "\n\nExport anyway?"
            alert.addButton(withTitle: "Export")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { return }
        }

        let levels = settings.exportDPILevels.isEmpty ? [settings.outputDPI] : settings.exportDPILevels
        let multipleLevels = levels.count > 1
        let profileName = outputInfo?.profileName ?? "No output profile"

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for \(plates.count) plate(s) at \(levels.count) resolution(s)"
        guard panel.runModal() == .OK, let directory = panel.url else { return }

        var written: [(url: URL, plate: Plate, dpi: Double)] = []
        var failures: [String] = []
        var compositeFiles: [String] = []

        // One composite render for every resolution: only the page dpi differs,
        // the overprint itself does not. With 30 channels re-rendering per level
        // is pure waste.
        // The full-resolution proof is rendered once, then resampled per level,
        // so a 600 dpi export does not repeat the expensive DeviceN composite.
        var composites: [Double: CGImage] = [:]
        if settings.writeCompositeProof, let composite = compositeImage(forPreview: false) {
            for dpi in levels {
                let factor = settings.resampleOnExport
                    ? dpi / max(36.0, settings.outputDPI)
                    : 1.0
                composites[dpi] = PlateResampler.resample(image: composite, factor: factor) ?? composite
            }
        }

        // Plates are defined physically at settings.outputDPI, so each export
        // level resamples the raster by D / outputDPI. Margins, marks, wedge and
        // type are then drawn at D, and physical size is identical everywhere.
        let referenceDPI = max(36.0, settings.outputDPI)
        // One band for every page written, so the composite and the
        // plates in a file set share borders and margins.
        let bandMM = sharedBandMM()

        for dpi in levels {
            // Optional resampling: keeps physical size constant across levels.
            let factor = settings.resampleOnExport ? dpi / referenceDPI : 1.0

            for (index, plate) in plates.enumerated() {
                let dpiSuffix = multipleLevels ? "_\(Int(dpi))dpi" : ""
                let plate = PlateResampler.resample(plate, factor: factor)

                guard let page = PageRenderer.platePage(
                    plate: plate, settings: settings.pageSettings(forPlate: plate.key, band: bandMM),
                    plateName: resolvedName(for: plate),
                    profileName: profileName, imageName: imageName,
                    index: index, count: plates.count,
                    scale: 1.0, dpi: dpi,
                    lab: labForPlate(plate)
                ) else {
                    failures.append("\(resolvedName(for: plate)) at \(Int(dpi)) dpi: page could not be rendered.")
                    continue
                }

                let expanded = TokenExpander.expand(
                    settings.naming.fileTemplate,
                    plate: plate,
                    plateName: resolvedName(for: plate),
                    index: index, count: plates.count,
                    profileName: profileName, imageName: imageName,
                    dpi: dpi, mode: settings.mode,
                    lab: labForPlate(plate)
                )

                let base = TokenExpander.sanitize(expanded) + dpiSuffix
                let url = uniqueURL(in: directory, base: base, format: settings.exportFormat)

                if write(page, to: url, dpi: dpi) {
                    written.append((url, plate, dpi))
                } else {
                    failures.append("\(url.lastPathComponent): could not be written.")
                }
            }

            if let composite = composites[dpi] {
                let substituted = settings.naming.fileTemplate
                    .replacingOccurrences(of: "{name}", with: "Composite")
                    .replacingOccurrences(of: "{abbr}", with: "COMP")
                    .replacingOccurrences(of: "{key}", with: "composite")
                    .replacingOccurrences(of: "{channel}", with: "0")
                    .replacingOccurrences(of: "{index}", with: "0")
                    .replacingOccurrences(of: "{count}", with: "1")
                    .replacingOccurrences(of: "{coverage}", with: "")
                    .replacingOccurrences(of: "{profile}", with: profileName)
                    .replacingOccurrences(of: "{file}", with: imageName)
                    .replacingOccurrences(of: "{dpi}", with: String(Int(dpi.rounded())))
                    .replacingOccurrences(of: "{mode}", with: settings.mode.shortTag)
                    .replacingOccurrences(of: "{lab}", with: "")
                    .replacingOccurrences(of: "{date}", with: "")

                var base = TokenExpander.sanitize(substituted)
                if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { base = "composite-proof" }
                base += (multipleLevels ? "_\(Int(dpi))dpi" : "")

                if let page = PageRenderer.compositePage(
                    composite: composite, settings: settings.proofSettings(band: bandMM),
                    title: "Composite", profileName: profileName,
                    imageName: imageName, scale: 1.0, dpi: dpi
                ) {
                    let url = uniqueURL(in: directory, base: base, format: settings.exportFormat)
                    if write(page, to: url, dpi: dpi) {
                        compositeFiles.append(url.lastPathComponent)
                    } else {
                        failures.append("\(url.lastPathComponent): composite could not be written.")
                    }
                } else {
                    failures.append("Composite proof at \(Int(dpi)) dpi could not be rendered.")
                }
            }
        }

        writeManifest(written: written, compositeFiles: compositeFiles,
                      levels: levels, into: directory)

        status = "Exported \(written.count) plate file(s) at \(levels.count) resolution(s) to \(directory.lastPathComponent)."
        if !failures.isEmpty { NSAlert.message(failures.joined(separator: "\n")) }
        onUpdate?()
    }

    private func uniqueURL(in directory: URL, base: String, format: ExportFormat) -> URL {
        var url = directory.appendingPathComponent("\(base).\(format.fileExtension)")
        var counter = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base)-\(counter).\(format.fileExtension)")
            counter += 1
        }
        return url
    }

    private func write(_ page: CGImage, to url: URL, dpi: Double) -> Bool {
        // 16-bit plates are written as 16-bit; an 8-bit export is rounded down here.
        let bits = PlateExport.resolveBitDepth(settings.plateBitDepth,
                                               sourceBitsPerComponent: self.image?.bitsPerComponent ?? 8)
        let output: CGImage
        if bits >= 16 || page.bitsPerComponent <= 8 {
            output = page
        } else {
            output = PlateExport.downTo8(page) ?? page
        }

        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            settings.exportFormat.uti.identifier as CFString,
            1,
            nil
        ) else { return false }

        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]

        CGImageDestinationAddImage(destination, output, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private func writeManifest(
        written: [(url: URL, plate: Plate, dpi: Double)],
        compositeFiles: [String],
        levels: [Double],
        into directory: URL
    ) {
        let formatter = ISO8601DateFormatter()
        let manifest = ExportManifest(
            app: "Plate Splitter",
            created: formatter.string(from: Date()),
            image: imageName,
            sourceProfile: sourceInfo?.profileName ?? "sRGB (no source profile)",
            outputProfile: outputInfo?.profileName ?? "Device CMYK (no output profile)",
            profileChannels: spec.declaredChannels,
            mode: settings.mode.label,
            grayEncoding: settings.embedGray22
                ? (GrayEncoding.isGamma22Available ? "Gray Gamma 2.2" : "Device Gray (gamma space unavailable)")
                : "Device Gray (linear)",
            dpiLevels: levels,
            inkLimitApplied: settings.applyInkLimit,
            totalInkLimit: settings.totalInkLimit,
            compositeFiles: compositeFiles,
            plates: written.map { entry in
                let lab = labForPlate(entry.plate)
                let weights = inkForChannel(entry.plate.channel)?.effectiveWeights
                return ExportManifest.Entry(
                    plate: resolvedName(for: entry.plate),
                    ink: entry.plate.abbr,
                    channel: entry.plate.channel,
                    lab: lab.map { String(format: "L%.1f a%.1f b%.1f", $0.l, $0.a, $0.b) },
                    weights: weights?.summary ?? "",
                    isExtraInk: entry.plate.isExtraInk,
                    coveragePercent: entry.plate.coverage,
                    dpi: entry.dpi,
                    file: entry.url.lastPathComponent
                )
            },
            settings: settings
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(manifest) {
            try? data.write(to: directory.appendingPathComponent("plate-manifest.json"))
        }
    }
}

// MARK: - Shared helpers

extension NSAlert {
    static func message(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "Plate Splitter"
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

final class ActionProxy: NSObject {
    private let handler: (Any?) -> Void
    init(_ handler: @escaping (Any?) -> Void) { self.handler = handler }
    @objc func fire(_ sender: Any?) { handler(sender) }
}

final class DropRootView: NSView {
    var onFiles: (([URL]) -> Void)?
    var isTargeted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isTargeted = true
        needsDisplay = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        needsDisplay = true

        var urls: [URL] = []
        if let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            urls = objects
        }
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }
}
