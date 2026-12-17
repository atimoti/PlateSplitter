//
//  OptionHelp.swift — Plate Splitter
//
//  Explains each modifiable option in plain English, and draws the small help
//  badge that shows the explanation.
//
//  Hover behaviour: rest the pointer on a badge for 1.5 seconds and a panel
//  opens under it with a one- or two-sentence note on what the option does and
//  what changing it will do. Move off and it disappears. The badge is one glyph
//  at the size of its neighbouring text, so a label row does not grow.
//
//  Explanations are looked up by the option's visible label, so the badge
//  follows the control wherever it is placed: global sections, per-plate
//  overrides and ink cards all use the same labels.
//
//  Every direction claim checked against the code: gain, gamma, plate polarity,
//  page orientation, caption offset and the ink limit on each separation path.
//  Figures quoted — 300–340% ink coverage on coated stock, 45% handoff, 21
//  steps of 5% — are general practice, not a specification for a particular
//  press; where the press manual gives a number, that number wins.
//

import AppKit
import Foundation

// MARK: - Explanations

enum OptionHelp {

    static let entries: [String: String] = [

        // ---- Separation ----
        "Units": "Shows every length in millimetres or inches. Only the display changes — settings, presets, export and the plate geometry are all stored in millimetres.",
        "Mode": "Chooses how the image is broken into plates: one per RGB channel, four through the CMYK output profile, or those four plus one plate for each extra ink.",
        "Use the profile's N-channel transform": "Lets the output profile convert the image to its extra ink channels itself, instead of computing the extra inks from the four process plates. Leave it on unless the profile cannot do it.",
        "Plate resolution (native dpi)": "The resolution the plate raster is treated as having, which fixes its printed size. When resampling is on, every export level is scaled from this value.",
        "Intent": "How colours beyond what the profile can print are handled. Perceptual squeezes everything to fit, relative colorimetric maps paper white to the page, saturation favours vividness, absolute also imitates the paper. Relative colorimetric is usual for CMYK output; perceptual suits photographs.",
        "Apply total ink limit": "Caps the total ink in one spot — the sum of the four process ink percentages — by reducing all four proportionally. Presses usually specify a maximum, for example 300–340% on coated paper and 240–280% on uncoated; with the profile's own N-channel transform on, the profile's limit governs instead.",
        "Ink limit": "The cap in percent. Where a pixel exceeds it, all four process inks are reduced in proportion, which keeps the hue while preventing slow drying and sheets sticking together.",
        "Process plates named Cyan / Magenta / Yellow / Black": "Names the four main plates Cyan, Magenta, Yellow and Black whatever the profile's ink list says, which on a many-ink profile can be wrong or a placeholder. Off follows the profile's own names.",
        "Embed Gray Gamma 2.2 on plates": "Marks each plate file as Gray Gamma 2.2, so a 50% tint is stored at the lightness the plate really has (186 rather than 128). Off writes a straight dot-percentage file.",
        "Inverted RGB plate polarity": "Reverses the RGB channel values. Off, a lighter pixel lays more ink; on, a darker pixel does — the usual plate convention, ink following darkness. For negative plates or reversed separations.",

        // ---- Inks ----
        "Total CMYK+N inks": "How many inks beyond CMYK this job uses, up to the extra channels the profile declares. Plates are made only for these inks; nothing is added or mapped for you.",
        "Hold inks to the profile's channels": "Keeps the ink list within the extra channels the output profile declares. Off keeps your inks when you switch profiles; inks the new profile cannot address are marked as not exported.",
        "Profile channel": "Which channel of the output profile carries this ink, counted from 5 after CMYK. It decides the ink's position in the separated data and should match the order the profile lists its inks in.",
        "Cyan weight": "How much of the Cyan plate goes into this ink's plate. The ink is built from a weighted mix of the four process plates.",
        "Magenta weight": "How much of the Magenta plate goes into this ink's plate.",
        "Yellow weight": "How much of the Yellow plate goes into this ink's plate.",
        "Black weight": "How much of the Black plate goes into this ink's plate.",
        "Combine": "How the weighted amounts of Cyan, Magenta, Yellow and Black become this ink's density: substitutive takes the weakest contributing plate, overprint multiplies them, linear adds them, dominant primary takes the strongest. Substitutive is the usual choice for an ink that replaces part of the process colours.",
        "Withdraw from process plates": "Removes this ink's amount from the process plates it replaces, so the same colour is not printed twice. Usual when an added orange, green or violet stands in for a mix of process inks.",
        "Gain": "Multiplies this plate's ink amount. Above 1 lays down more ink than the separation asked for, below 1 less; lowering it is a simple way to offset ink spreading on press.",
        "Curve (gamma)": "Tone curve for this plate: the ink amount is raised to this power, so below 1 adds ink and darkens the midtones, above 1 lightens them.",
        "Threshold": "Amounts below this value are dropped to zero, so the faintest tints stay off the plate instead of filling in and printing as a visible dot.",
        "Split into light + dark plates": "Splits this ink into a light plate and a dark plate to widen the tone range or reduce grain. Common for pale inks and heavy solids in flexo and offset.",
        "Handoff (dark plate start)": "The ink amount at which the dark plate takes over from the light plate. Around 45% is typical.",
        "Light plate gain": "Multiplies the amount on the light plate, which carries the highlights and faint tints.",
        "Light plate curve": "Tone curve for the light plate only.",
        "Dark plate gain": "Multiplies the amount on the dark plate, which carries the shadows.",
        "Dark plate curve": "Tone curve for the dark plate only.",

        // ---- Per-plate overrides ----
        "Text polarity": "Overrides how this plate prints its border text: inherit, off (ink on paper) or on (paper colour knocked out of an inked band).",
        "Wedge polarity": "Overrides how this plate prints the calibration wedge: inherit, off or on (knocked out).",
        "Mark polarity": "Overrides how this plate prints the registration marks: inherit, off or on (knocked out).",
        "Margin fill": "Overrides whether this plate fills its margin band with ink: inherit, off or on.",
        "Fill margins": "Which margins get the band fill. On a plate it can inherit the global choice.",
        "Fill ink (0 = global)": "Ink percentage for this plate's band fill, or 0 to use the global value.",
        "Text": "Overrides whether this plate draws border text: inherit, off or on.",
        "Text alignment": "Overrides where this plate's border text sits along the margin band.",
        "Text margins": "Which margins the border text sits on. On a plate it can inherit the global choice.",
        "Wedge": "Overrides whether this plate draws the calibration wedge: inherit, off or on.",
        "Wedge margins": "Which margins the calibration wedge sits on. On a plate it can inherit the global choice.",
        "Wedge steps (0 = global)": "Number of patches in this plate's wedge, or 0 to use the global value.",

        // ---- Page ----
        "Page size": "Fits the page to the image plus its border band, or fixes an exact size in millimetres. A fixed page prints the same size at every export resolution.",
        "Preset": "Fills the page width and height with a standard paper size.",
        "Page width": "Width of a fixed page in millimetres. The two values swap for landscape, so this becomes the page height there.",
        "Page height": "Height of a fixed page in millimetres.",
        "Orientation": "Swaps page width and height. Portrait keeps the width as the short edge.",
        "Image fit": "How the image sits in the printable area: fit shows the whole image, fill crops it to the page, native keeps one image pixel per output pixel and crops.",

        // ---- Borders ----
        "Border width (frame stroke)": "Thickness of the frame line around the image, in millimetres at the export resolution.",
        "Invert frame (independent of the plate)": "Draws the frame in paper colour so it knocks out of an inked margin band. Separate from the plate's own polarity.",
        "Fill the margin band (per plate below)": "Fills the margin band with ink so an inverted frame, text, marks or wedge shows as a knockout. Each plate can choose which margins are filled.",
        "Fill ink": "Ink percentage of the band fill. 100% is solid.",
        "Page margin": "Blank band around the image in millimetres. It holds the registration marks, border text and calibration wedge.",
        "Frame offset from image (bleed)": "Distance from the image edge to the frame line. Positive places the frame outside the image, leaving the bleed that gets trimmed off; negative draws it inside.",
        "Frame style": "One frame line or two.",
        "Rule gap (double frame)": "Space between the two lines of a double frame.",
        "Corner radius": "Rounding of the frame corners.",
        "Frame density": "How dark the frame line is. 100% is solid ink.",

        // ---- Border text ----
        "Draw border text": "Draws the caption in the margin band. Tokens such as {name}, {dpi} and {profile} are filled in for each plate.",
        "Text — edits live as you type": "The caption line. Tokens such as {name}, {dpi}, {profile} and {lab} are filled in for each plate.",
        "Text template": "Caption template for this plate. Leave it blank to use the global caption.",
        "Alignment": "Where the caption sits along the margin band.",
        "Font name": "Name of the typeface used for the caption.",
        "Size": "Caption size in points at the export resolution.",
        "Tracking": "Letter spacing as a fraction of the point size: 0.3 adds 0.3 × the point size between letters.",
        "Distance from image": "Distance inward from the page edge to the caption. The margin band is measured from the page edge, not from the image.",
        "Side inset": "Inset from the two ends of the margin band.",
        "Text density": "How dark the border text is. 100% is solid ink.",
        "Invert border text (independent of the plate)": "Draws the caption in paper colour so it knocks out of an inked margin band. Separate from the plate's polarity.",
        "Uppercase border text": "Prints the caption in capitals.",

        // ---- Registration marks ----
        "Invert registration marks (independent of the plate)": "Draws the marks in paper colour so they knock out of an inked margin band. Separate from the plate's polarity.",
        "Type": "Style of registration mark: a target with crosshairs, a plain crosshair, or crop marks for trimming.",
        "Corners": "Which corners of the page carry the marks.",
        "Mark scale": "Size of each mark relative to standard.",
        "Offset": "Distance from the trim or frame to the centre of the mark.",
        "Line weight": "Thickness of the mark lines.",

        // ---- Calibration wedge ----
        "Add a tint step wedge to the border": "Draws a row of patches at known ink percentages from 0 to 100% in the margin, so the printed plate can be measured against it.",
        "Invert wedge (independent of the plate)": "Draws the wedge in paper colour so the patches knock out of an inked margin band. Separate from the plate's polarity.",
        "Steps": "Number of patches. 21 gives 5% steps from 0 to 100%.",
        "Low tint": "Ink percentage of the first patch.",
        "High tint": "Ink percentage of the last patch.",
        "Patch width": "Width of each patch along the row.",
        "Patch depth": "How far each patch reaches into the margin.",
        "Patch gap": "Space between patches.",
        "Placement": "Which margin holds the wedge. Captions work the same way: each margin is chosen separately.",
        "Label each patch": "Prints the percentage under each patch.",
        "Label every N patches": "Prints a label every N patches. 1 labels all of them.",
        "Label size": "Size of the wedge labels in points.",
        "Reverse order (solid patch first)": "Runs the wedge from the highest percentage down to the lowest.",
        "Outline each patch": "Outlines each patch so the 0% patch stays visible on white paper.",
        "Light / dark handoff": "The two handoff curves of a split: teal for the light plate, orange for the dark plate. Drag a point to shape one; reset returns that split to the handoff amount, gain and curve sliders.",

        // ---- LAB ----
        "Name inks from LAB values": "Renames each ink from the colour it actually prints, measured as LAB, instead of the profile's ink names. Useful when those names are unhelpful.",
        "Read channel LAB when a profile loads": "Reads the full-strength colour of each channel through the output profile and converts it to LAB, so naming and the colour proof use the measured colour.",

        // ---- Naming ----
        "Plate name template": "Name shown in the plate list. Tokens such as {name}, {abbr} and {dpi} are filled in.",
        "File name template": "Name of the exported file. Tokens such as {file}, {abbr} and {dpi} are filled in.",
        "Prefix": "Text put before every plate name.",
        "Suffix": "Text put after every plate name.",
        "Uppercase plate names": "Prints plate names in capitals.",

        // ---- Export ----
        "Format": "File format for the plate images: TIFF or PNG, greyscale at the chosen bit depth.",
        "Bit depth": "Bits per plate sample. Match source keeps 16-bit for a 16-bit image and 8-bit otherwise; 16-bit keeps smooth tints free of banding and doubles file size.",
        "Resolution levels": "Each ticked level writes a complete set of plates at that resolution, scaled from the plate resolution when resampling is on.",
        "Resample plates to each export dpi": "Scales each plate to the export resolution so every level prints the same physical size. Off exports at the plate's own pixels, and only the page furniture follows the resolution.",
        "Edit on proof": "Shows handles on the composite proof. Drag a frame edge, border text, calibration wedge or registration mark to move it, or drag a wedge edge to resize it; arrow keys nudge the selected element 0.25 mm, Shift 1 mm. Option-drag on the frame changes the page margin instead of the frame offset. Edits write to the global settings, so plates that inherit them follow.",
        "Also write a composite proof": "Writes a colour proof with all plates combined, alongside the plates."
    ]

    /// Explanation for a visible option label, tolerating parenthetical suffixes
    /// the UI appends, such as "(0 = global)", and the per-channel split label.
    static func tooltip(for label: String) -> String? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = entries[trimmed] { return direct }

        if trimmed.hasPrefix("Split ") && trimmed.hasSuffix(" into light + dark") {
            return "Splits this process plate into a light plate and a dark plate at the handoff amount. Used for pale inks and heavy solids."
        }

        if let range = trimmed.range(of: " (", options: .backwards), trimmed.hasSuffix(")") {
            let base = String(trimmed[..<range.lowerBound])
            if let found = entries[base] { return found }
        }

        return nil
    }
}

// MARK: - The badge

/// A one-glyph help badge. Resting the pointer on it for 1.5 seconds opens the
/// explanation; moving off closes it. Sized to the text beside it.
final class InfoBadge: NSView {

    static let hoverDelay: TimeInterval = 1.5

    private let message: String
    private let icon = NSImageView()
    private let side: CGFloat

    private var trackingArea: NSTrackingArea?
    private var pending: DispatchWorkItem?
    private var panel: TooltipPanel?

    init(message: String, fontSize: CGFloat) {
        self.message = message
        self.side = max(8, fontSize)
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))

        translatesAutoresizingMaskIntoConstraints = false
        isHidden = message.isEmpty

        if let symbol = NSImage(systemSymbolName: "info.circle",
                                accessibilityDescription: "Help") {
            let configuration = NSImage.SymbolConfiguration(pointSize: max(7, fontSize - 2),
                                                             weight: .regular)
            icon.image = symbol.withSymbolConfiguration(configuration)
            icon.contentTintColor = .tertiaryLabelColor
        }
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(lessThanOrEqualToConstant: side),
            icon.heightAnchor.constraint(lessThanOrEqualToConstant: side)
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        pending?.cancel()
        panel?.orderOut(nil)
    }

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !message.isEmpty else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.show() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + InfoBadge.hoverDelay, execute: work)
    }

    override func mouseExited(with event: NSEvent) {
        pending?.cancel()
        pending = nil
        hide()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            pending?.cancel()
            hide()
        }
    }

    // MARK: showing

    private func show() {
        guard let window else { return }

        let badgeInWindow = convert(bounds, to: nil)
        let badgeOnScreen = window.convertToScreen(badgeInWindow)

        let tip = panel ?? TooltipPanel(text: message)
        panel = tip

        let size = tip.frame.size
        var origin = NSPoint(x: badgeOnScreen.midX - size.width / 2,
                             y: badgeOnScreen.minY - size.height - 6)

        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            if origin.y < visible.minY + 4 {
                origin.y = badgeOnScreen.maxY + 6
            }
        }

        tip.setFrameOrigin(origin)
        tip.orderFront(nil)
    }

    private func hide() {
        panel?.orderOut(nil)
    }
}

// MARK: - Tooltip panel

/// Borderless, non-activating panel that carries one explanation.
final class TooltipPanel: NSPanel {

    init(text: String) {
        let wrapWidth: CGFloat = 260
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11)
        ]

        let attributed = NSAttributedString(string: text, attributes: attributes)
        let bounds = attributed.boundingRect(with: NSSize(width: wrapWidth, height: 600),
                                             options: [.usesLineFragmentOrigin])
        let padding: CGFloat = 8
        let size = NSSize(width: ceil(bounds.width) + padding * 2,
                          height: ceil(bounds.height) + padding * 2)

        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = .popUpMenu
        ignoresMouseEvents = true
        hidesOnDeactivate = true
        collectionBehavior = [.transient, .ignoresCycle]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        container.layer?.cornerRadius = 6
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.cgColor

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .labelColor
        label.frame = NSRect(x: padding, y: padding,
                             width: size.width - padding * 2,
                             height: size.height - padding * 2)
        label.autoresizingMask = [.width, .height]
        container.addSubview(label)

        contentView = container
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
