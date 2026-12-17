//
//  UI.swift — Plate Splitter
//
//  AppKit interface for profile-driven N-channel separation.
//
//  When the output profile declares more than four channels, ink editors hide
//  the process-weight controls: the profile's transform decides ink amounts,
//  so weights only matter for the arithmetic fallback. Gain, curve, threshold
//  and light/dark splits still shape each plate.
//

import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Live text field

final class LiveTextField: NSTextField, NSTextFieldDelegate {
    var onTextChange: ((String) -> Void)?

    init(text: String, monospaced: Bool = false) {
        super.init(frame: .zero)
        stringValue = text
        font = monospaced
            ? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            : NSFont.systemFont(ofSize: 11)
        controlSize = .small
        bezelStyle = .roundedBezel
        delegate = self
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func controlTextDidChange(_ obj: Notification) {
        onTextChange?(stringValue)
    }
}

// MARK: - Section container

final class SectionView: NSView {

    /// Stable key for remembering collapse state. Never `identifier`: that
    /// clashes with NSView.identifier and will not compile.
    let sectionKey: String
    let stack = NSStackView()

    /// Fired after a collapse or expand, so the controller can persist it.
    var onToggle: ((Bool) -> Void)?

    var isCollapsed: Bool = false {
        didSet {
            guard oldValue != isCollapsed else { return }
            applyCollapsedState()
            onToggle?(isCollapsed)
        }
    }

    override var wantsUpdateLayer: Bool { true }

    private let header = NSButton()
    private let headerRow = NSStackView()
    private let column = NSStackView()

    init(title: String) {
        self.sectionKey = SectionView.slug(title)
        super.init(frame: .zero)

        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        // The card follows its content: if it may stretch into a taller scroll
        // area, collapsing leaves a gap instead of pulling the rest upward.

        header.title = title
        header.bezelStyle = .inline
        header.isBordered = false
        header.alignment = .left
        header.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        header.contentTintColor = .secondaryLabelColor
        header.imagePosition = .imageLeading
        header.target = self
        header.action = #selector(toggle)
        header.translatesAutoresizingMaskIntoConstraints = false

        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.addArrangedSubview(header)
        headerRow.addArrangedSubview(NSView())
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        // A vertical stack owns the layout. NSStackView detaches a hidden
        // arranged subview, so the card's height drops by exactly the content
        // height — no deactivated constraint, no ambiguous height.
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(headerRow)
        column.addArrangedSubview(stack)
        addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])

        applyCollapsedState()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func slug(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
    }

    @objc private func toggle() {
        isCollapsed.toggle()
    }

    private func applyCollapsedState() {
        stack.isHidden = isCollapsed
        header.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: isCollapsed ? "Expand" : "Collapse"
        )
        needsLayout = true
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
    }
}



// MARK: - Reference box

final class NSReferenceBox {
    var popup: NSPopUpButton?
}

/// A top-anchored document view for the settings scroll area.
///
/// An unflipped NSView scrolls from its bottom edge, so shrinking content stayed
/// anchored low and the gap appeared above the first section. Flipping puts the
/// origin at the top, so everything collapses upward.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Controller

final class MainController: NSObject {

    let model = JobModel()
    let view = DropRootView(frame: NSRect(x: 0, y: 0, width: 1360, height: 900))

    private var proxies: [ActionProxy] = []

    /// Display unit for lengths. Storage stays millimetres everywhere.
    private var dimensionUnit: DimensionUnit = .millimeters
    private let unitPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    /// Saved settings presets, loaded from presets.json.
    private var presets: [SettingsPreset] = []
    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var zoom: Double = 0.6
    private weak var zoomSlider: NSSlider?

    /// Every settings section, keyed by slug, for collapse persistence.
    private var sections: [String: SectionView] = [:]

    /// The left panel's content stack, so a reorder can rebuild it.
    private weak var leftContentStack: NSStackView?

    /// Left-panel section order, applied when the panel is built.
    private var sectionOrder: [SettingsSectionID] = SettingsSectionOrder.defaultOrder

    /// Curve editors on screen, so parametric slider drags can redraw them.
    private var curveEditors: [SplitCurveEditorView] = []

    // Page controls, kept so presets, mode changes and slider drags stay in sync.
    private var pageModePopup: NSPopUpButton?
    private var pagePresetPopup: NSPopUpButton?
    private var pageWidthSlider: NSSlider?
    private var pageHeightSlider: NSSlider?
    private var pageWidthField: LiveTextField?
    private var pageHeightField: LiveTextField?
    private var pageOrientationPopup: NSPopUpButton?
    private var pageFitPopup: NSPopUpButton?
    private var pageSummaryLabel: NSTextField?

    private var preferences = AppPreferences()
    private var saveWork: DispatchWorkItem?

    private let headerStatus = NSTextField(labelWithString: "")
    private let barStatus = NSTextField(labelWithString: "")

    private let fileLine = NSTextField(labelWithString: "No image")
    private let sourceLine = NSTextField(labelWithString: "No source profile")
    private let sourceDetail = NSTextField(labelWithString: "")
    private let outputLine = NSTextField(labelWithString: "No output profile")
    private let outputDetail = NSTextField(labelWithString: "")
    private let inkBudgetLine = NSTextField(labelWithString: "")
    private let engineLine = NSTextField(labelWithString: "")

    private let inkListStack = NSStackView()
    private let plateListStack = NSStackView()
    private let plateStrip = NSStackView()
    private let stripScroll = NSScrollView()
    private let warningsStack = NSStackView()

    private let previewContainer = NSView()
    private let previewImageView = NSImageView()
    private let previewScroll = PreviewScrollView()
    private var isLayingOutPreview = false
    /// A pointer drag is in flight; the overlay moves the handle itself
    /// and the proof is rendered once, on release.
    private var isVisualDragging = false
    private let visualEditOverlay = VisualEditOverlay()
    /// Plain container beside the scroll view for the rulers.
    private let previewArea = NSView()
    private var rulerObserver: NSObjectProtocol?

    private let horizontalRuler = ProofRulerView(axis: .horizontal)
    private let verticalRuler = ProofRulerView(axis: .vertical)

    /// Rulers are shown unless hidden from the View menu.
    private var showRulers: Bool = true
    var rulersMenuItem: NSMenuItem?
    private let previewPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let modeBox = NSReferenceBox()
    private let zoomLabel = NSTextField(labelWithString: "60%")

    private var previewEntries: [PreviewMode] = []
    private var lastPlateSignature = ""
    private var lastInkSignature = ""
    private var lastWarningsSignature = ""
    private var isRebuildingInkList = false
    private var addInkButton: NSButton?
    private var removeAllButton: NSButton?
    private var inkCountStepper: NSStepper?
    private var inkCountField: LiveTextField?
    private var inkCapacityLine: NSTextField?

    // MARK: - Helpers

    /// A small help badge beside an option label, or a zero-width spacer when
    /// the option has no explanation. Kept to one glyph at the label's own font
    /// size, so a row does not grow.
    private func helpBadge(for label: String, fontSize: CGFloat = 10.5) -> NSView {
        guard let message = OptionHelp.tooltip(for: label) else {
            let empty = NSView()
            empty.translatesAutoresizingMaskIntoConstraints = false
            empty.widthAnchor.constraint(equalToConstant: 0).isActive = true
            empty.heightAnchor.constraint(equalToConstant: 0).isActive = true
            return empty
        }
        return InfoBadge(message: message, fontSize: fontSize)
    }

    private func proxy(_ handler: @escaping (Any?) -> Void) -> ActionProxy {
        let proxy = ActionProxy(handler)
        proxies.append(proxy)
        return proxy
    }

    private func caption(_ text: String, size: CGFloat = 10.5, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: size)
        label.textColor = color
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 4
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    private func section(_ title: String) -> (view: SectionView, stack: NSStackView) {
        let view = SectionView(title: title)

        // Registered so collapse state can be saved and restored.
        sections[view.sectionKey] = view
        view.onToggle = { [weak self] collapsed in
            guard let self else { return }
            self.preferences.collapsedSections[view.sectionKey] = collapsed
            self.schedulePreferencesSave()
        }

        return (view, view.stack)
    }

    private func fullWidth(_ child: NSView, in stack: NSStackView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(child)
        child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func updateInk(_ id: UUID, _ change: (inout InkDefinition) -> Void) {
        guard let index = model.settings.inks.firstIndex(where: { $0.id == id }) else { return }
        change(&model.settings.inks[index])
    }

    private func inkValue(_ id: UUID) -> InkDefinition? {
        model.settings.inks.first(where: { $0.id == id })
    }

    private func scheduleInkListRebuild() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isRebuildingInkList else { return }
            self.rebuildInkList(force: true)
        }
    }

    // MARK: - Controls

    @discardableResult
    private func addSlider(
        _ stack: NSStackView,
        title: String,
        range: ClosedRange<Double>,
        step: Double,
        unit: String = "",
        decimals: Int = 2,
        value: @escaping () -> Double,
        set: @escaping (Double) -> Void,
        affectsSeparation: Bool = false,
        dimension: Bool = false
    ) -> NSSlider {

        let current = value()

        let slider = NSSlider(value: current,
                              minValue: range.lowerBound,
                              maxValue: range.upperBound,
                              target: nil, action: nil)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = caption(title)

        // Lengths are stored in millimetres and shown in the chosen unit. Inches
        // get an extra decimal place so a 0.25 mm step is still visible.
        let fieldPlaces = dimension
            ? (self.dimensionUnit == .inches ? max(decimals, 3) : decimals)
            : decimals
        let fieldText: (Double) -> String = { millimetres in
            if dimension {
                return DimensionFormat.value(millimetres,
                                            unit: self.dimensionUnit,
                                            decimals: fieldPlaces)
            }
            return String(format: "%.\(decimals)f", millimetres)
        }

        let valueField = LiveTextField(text: fieldText(current))
        if dimension {
            valueField.placeholderString = self.dimensionUnit.symbol
        }
        valueField.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        valueField.alignment = .right
        valueField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let titleHelp = helpBadge(for: title)
        let titleRow = NSStackView(views: [titleLabel, titleHelp, NSView(), valueField])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6
        titleRow.distribution = .fill
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        let sliderTarget = proxy { sender in
            guard let slider = sender as? NSSlider else { return }
            var newValue = slider.doubleValue
            if step > 0 { newValue = (newValue / step).rounded() * step }
            set(newValue)
            valueField.stringValue = fieldText(newValue)
            self.model.settingsChanged(affectsSeparation: affectsSeparation)
        }
        slider.target = sliderTarget
        slider.action = #selector(ActionProxy.fire(_:))

        valueField.onTextChange = { text in
            var stripped = text
            if dimension {
                // Accept a unit typed into the field: "12 mm" or "0.5 in".
                for token in ["mm", "MM", "Mm", "in", "IN", "In"] {
                    stripped = stripped.replacingOccurrences(of: token, with: "")
                }
            }
            let cleaned = stripped.replacingOccurrences(of: unit.trimmingCharacters(in: .whitespaces), with: "")
            guard let parsed = Double(cleaned.trimmingCharacters(in: .whitespaces)) else { return }

            // Lengths are stored in millimetres. An explicit "mm" stays as
            // typed, "in" converts, and a bare number is read in the unit on
            // screen.
            let lower = text.lowercased()
            let millimetres: Double
            if !dimension {
                millimetres = parsed
            } else if lower.contains("mm") {
                millimetres = parsed
            } else if lower.contains("in") {
                millimetres = parsed * 25.4
            } else {
                millimetres = self.dimensionUnit.millimetres(from: parsed)
            }

            let clamped = min(max(millimetres, range.lowerBound), range.upperBound)
            slider.doubleValue = clamped
            set(clamped)
            self.model.settingsChanged(affectsSeparation: affectsSeparation)
        }

        let container = NSStackView(views: [titleRow, slider])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 2
        container.translatesAutoresizingMaskIntoConstraints = false

        fullWidth(container, in: stack)
        titleRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        slider.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        return slider
    }

    @discardableResult
    private func addCheckbox(
        _ stack: NSStackView,
        title: String,
        value: @escaping () -> Bool,
        set: @escaping (Bool) -> Void,
        affectsSeparation: Bool = false,
        afterChange: (() -> Void)? = nil
    ) -> NSButton {

        let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        button.state = value() ? .on : .off
        button.font = NSFont.systemFont(ofSize: 11)

        let target = proxy { sender in
            guard let button = sender as? NSButton else { return }
            set(button.state == .on)
            self.model.settingsChanged(affectsSeparation: affectsSeparation)
            afterChange?()
        }
        button.target = target
        button.action = #selector(ActionProxy.fire(_:))

        // Badge beside the checkbox, not in place of its label.
        let badge = helpBadge(for: title)
        let row = NSStackView(views: [button, badge])
        row.orientation = .horizontal
        row.spacing = 4
        row.alignment = .centerY
        stack.addArrangedSubview(row)
        return button
    }

    @discardableResult
    private func addPopup(
        _ stack: NSStackView,
        title: String,
        items: [String],
        selected: Int,
        set: @escaping (Int) -> Void,
        affectsSeparation: Bool = false,
        afterChange: (() -> Void)? = nil
    ) -> NSPopUpButton {

        let label = caption(title)

        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: items)
        popup.selectItem(at: min(max(selected, 0), max(items.count - 1, 0)))
        popup.controlSize = .small
        popup.font = NSFont.systemFont(ofSize: 11)

        let target = proxy { sender in
            guard let popup = sender as? NSPopUpButton else { return }
            set(popup.indexOfSelectedItem)
            self.model.settingsChanged(affectsSeparation: affectsSeparation)
            afterChange?()
        }
        popup.target = target
        popup.action = #selector(ActionProxy.fire(_:))

        let labelHelp = helpBadge(for: title)
        let row = NSStackView(views: [label, labelHelp, NSView(), popup])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false

        fullWidth(row, in: stack)
        return popup
    }

    private func addTextField(
        _ stack: NSStackView,
        title: String,
        value: String,
        monospaced: Bool = false,
        live: Bool = true,
        onChange: @escaping (String) -> Void
    ) {
        let label = caption(title)
        let field = LiveTextField(text: value, monospaced: monospaced)

        if live {
            field.onTextChange = onChange
        } else {
            field.onTextChange = nil
            let target = proxy { sender in
                guard let field = sender as? NSTextField else { return }
                onChange(field.stringValue)
            }
            field.target = target
            field.action = #selector(ActionProxy.fire(_:))
        }

        // The badge sits beside the label, not above the field.
        let labelRow = NSStackView(views: [label, helpBadge(for: title, fontSize: 10.5)])
        labelRow.orientation = .horizontal
        labelRow.spacing = 4
        labelRow.alignment = .centerY
        let container = NSStackView(views: [labelRow, field])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 2
        container.translatesAutoresizingMaskIntoConstraints = false

        fullWidth(container, in: stack)
        field.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    }

    private func miniButton(_ title: String, _ handler: @escaping () -> Void) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 10.5)

        let target = proxy { _ in handler() }
        button.target = target
        button.action = #selector(ActionProxy.fire(_:))
        return button
    }

    // MARK: - Build

    func build() {
        model.onUpdate = { [weak self] in self?.refreshAll() }
        // Preferences first: every control captures its value once, when it
        // is built. Loading after the panels were built left the window
        // showing defaults while the model held the restored settings — a
        // split plate with its checkbox unticked.
        preferences = PreferencesStore.load()
        model.settings = preferences.settings
        // Order must be known before the panel is built.
        sectionOrder = SettingsSectionOrder.normalized(preferences.sectionOrder)
        // Unit is display-only but must be known before the panels are built.
        dimensionUnit = DimensionUnit(rawValue: preferences.dimensionUnit ?? 0) ?? .millimeters
        showRulers = preferences.rulersVisible ?? true


        let header = buildHeader()
        let left = buildLeftPanel()
        let right = buildRightPanel()

        // A window resize changes the clip view's size. Without this
        // the document kept the size it was built at, and the proof
        // drifted toward a corner until something else relaid it out.
        previewScroll.onResize = { [weak self] in self?.layoutPreview() }

        let split = NSStackView(views: [left, right])
        split.orientation = .horizontal
        split.spacing = 0
        split.distribution = .fill
        split.translatesAutoresizingMaskIntoConstraints = false

        let root = NSStackView(views: [header, split])
        root.orientation = .vertical
        root.spacing = 0
        root.distribution = .fill
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            header.heightAnchor.constraint(equalToConstant: 48),
            left.widthAnchor.constraint(equalToConstant: 450)
        ])

        right.setContentHuggingPriority(.defaultLow, for: .horizontal)
        right.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        applyPreferences()
        wireVisualEditing()

        view.onFiles = { [weak self] urls in
            guard let self else { return }
            for url in urls {
                let ext = url.pathExtension.lowercased()
                if ext == "icc" || ext == "icm" {
                    if self.model.outputURL == nil {
                        self.model.loadOutputProfile(url)
                    } else {
                        self.model.loadSourceProfile(url)
                    }
                } else {
                    self.model.loadImage(url)
                }
            }
        }

        presets = PresetStore.load()
        rebuildPresetPopup()

        refreshAll()
    }

    // MARK: - Header

    private func buildHeader() -> NSView {
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 10
        header.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        header.translatesAutoresizingMaskIntoConstraints = false

        let imageButton = makeButton("Image…", #selector(openImage), systemImage: "photo.on.rectangle")
        let sourceButton = makeButton("Source ICC…", #selector(openSourceProfile), systemImage: "arrow.down.right.circle")
        let outputButton = makeButton("Output ICC…", #selector(openOutputProfile), systemImage: "arrow.up.right.circle")
        let separateButton = makeButton("Separate", #selector(runSeparate), systemImage: "square.stack.3d.up")
        let exportButton = makeButton("Export…", #selector(exportPlates), systemImage: "square.and.arrow.up")

        presetPopup.controlSize = .small
        presetPopup.font = NSFont.systemFont(ofSize: 11)
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        presetPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        presetPopup.toolTip = "Saved settings presets, or Save as Preset…"
        let presetTarget = proxy { [weak self] sender in
            guard let self, let popup = sender as? NSPopUpButton else { return }
            self.presetPopupSelected(popup.indexOfSelectedItem)
        }
        presetPopup.target = presetTarget
        presetPopup.action = #selector(ActionProxy.fire(_:))

        unitPopup.addItems(withTitles: DimensionUnit.allCases.map { $0.label })
        unitPopup.controlSize = .small
        unitPopup.font = NSFont.systemFont(ofSize: 11)
        unitPopup.selectItem(at: dimensionUnit.rawValue)
        unitPopup.translatesAutoresizingMaskIntoConstraints = false
        unitPopup.toolTip = "Units used for every length in the window"
        let unitTarget = proxy { [weak self] sender in
            guard let self, let popup = sender as? NSPopUpButton else { return }
            self.setDimensionUnit(DimensionUnit(rawValue: popup.indexOfSelectedItem) ?? .millimeters)
        }
        unitPopup.target = unitTarget
        unitPopup.action = #selector(ActionProxy.fire(_:))

        headerStatus.font = NSFont.systemFont(ofSize: 11)
        headerStatus.textColor = .secondaryLabelColor
        headerStatus.lineBreakMode = .byTruncatingTail
        headerStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)

        header.setViews(
            [imageButton, sourceButton, outputButton, separateButton, exportButton, presetPopup, unitPopup, headerStatus],
            in: .leading
        )
        header.setVisibilityPriority(.mustHold, for: headerStatus)
        header.addArrangedSubview(NSView())
        return header
    }

    private func makeButton(_ title: String, _ selector: Selector, systemImage: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: selector)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        if let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
            button.image = image
            button.imagePosition = .imageLeading
        }
        return button
    }

    // MARK: - Left panel

    private func buildLeftPanel() -> NSView {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        content.translatesAutoresizingMaskIntoConstraints = false

        leftContentStack = content

        // Sections appear in the stored order; a section this build has no
        // builder for is skipped rather than crashing.
        for id in sectionOrder {
            fullWidth(viewForSection(id), in: content)
        }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor.windowBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // Flipped document, origin at the top, so collapsing pulls everything
        // upward instead of leaving the gap above the first section.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(content)
        scroll.documentView = document

        // Determinate height: the document is exactly as tall as the content,
        // and the content's height comes from its arranged sections. Width comes
        // from the clip view, so the sections stretch to the panel.
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            document.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }


    // MARK: files and profiles

    private func buildFileSection() -> NSView {
        let (view, stack) = section("Files")

        let imageButton = NSButton(title: "Image…", target: self, action: #selector(openImage))
        imageButton.bezelStyle = .rounded
        imageButton.controlSize = .small

        fileLine.font = NSFont.systemFont(ofSize: 10.5)
        fileLine.textColor = .secondaryLabelColor
        fileLine.lineBreakMode = .byTruncatingMiddle

        let imageRow = NSStackView(views: [imageButton, fileLine])
        imageRow.orientation = .horizontal
        imageRow.spacing = 8
        fullWidth(imageRow, in: stack)

        stack.addArrangedSubview(caption("Source profile — what the image is already in"))

        sourceLine.font = NSFont.systemFont(ofSize: 10.5)
        sourceLine.textColor = .secondaryLabelColor
        sourceLine.lineBreakMode = .byTruncatingMiddle

        let sourceRow = NSStackView(views: [
            miniButton("Choose…") { [weak self] in self?.openSourceProfile() },
            miniButton("Clear") { [weak self] in self?.clearSourceProfile() },
            sourceLine
        ])
        sourceRow.orientation = .horizontal
        sourceRow.spacing = 6
        fullWidth(sourceRow, in: stack)

        sourceDetail.font = NSFont.systemFont(ofSize: 10)
        sourceDetail.textColor = .tertiaryLabelColor
        sourceDetail.lineBreakMode = .byWordWrapping
        sourceDetail.maximumNumberOfLines = 3
        stack.addArrangedSubview(sourceDetail)

        stack.addArrangedSubview(caption("Output profile — its N channels are the plates"))

        outputLine.font = NSFont.systemFont(ofSize: 10.5)
        outputLine.textColor = .secondaryLabelColor
        outputLine.lineBreakMode = .byTruncatingMiddle

        let outputRow = NSStackView(views: [
            miniButton("Choose…") { [weak self] in self?.openOutputProfile() },
            outputLine
        ])
        outputRow.orientation = .horizontal
        outputRow.spacing = 6
        fullWidth(outputRow, in: stack)

        outputDetail.font = NSFont.systemFont(ofSize: 10)
        outputDetail.textColor = .tertiaryLabelColor
        outputDetail.lineBreakMode = .byWordWrapping
        outputDetail.maximumNumberOfLines = 2
        stack.addArrangedSubview(outputDetail)

        inkBudgetLine.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        inkBudgetLine.textColor = .secondaryLabelColor
        inkBudgetLine.lineBreakMode = .byWordWrapping
        inkBudgetLine.maximumNumberOfLines = 3
        stack.addArrangedSubview(inkBudgetLine)

        engineLine.font = NSFont.systemFont(ofSize: 10)
        engineLine.textColor = .tertiaryLabelColor
        engineLine.lineBreakMode = .byTruncatingTail
        stack.addArrangedSubview(engineLine)

        stack.addArrangedSubview(caption("Tip: drag an image or a .icc/.icm file onto the window."))
        return view
    }

    // MARK: separation

    private func buildSeparationSection() -> NSView {
        let (view, stack) = section("Separation")

        let modePopup = addPopup(
            stack,
            title: "Mode",
            items: SeparationMode.allCases.map { $0.label },
            selected: model.settings.mode.rawValue,
            set: { index in
                if let mode = SeparationMode(rawValue: index) {
                    self.model.settings.mode = mode
                }
            },
            affectsSeparation: true,
            afterChange: { [weak self] in
                guard let self else { return }
                self.scheduleInkListRebuild()
                self.syncModePopup()
            }
        )
        modeBox.popup = modePopup

        addCheckbox(stack,
                    title: "Use the profile's N-channel transform",
                    value: { self.model.useProfileTransform },
                    set: { self.model.useProfileTransform = $0 },
                    affectsSeparation: true,
                    afterChange: { [weak self] in
                        guard let self else { return }
                        self.scheduleInkListRebuild()
                        self.refreshAll()
                    })

        if !DeviceNEngine.isSupported {
            stack.addArrangedSubview(caption("The ColorSync module is unavailable in this build, so plates are derived arithmetically."))
        }

        addSlider(stack,
                  title: "Plate resolution (native dpi)",
                  range: 72...720, step: 1, unit: " dpi", decimals: 0,
                  value: { self.model.settings.outputDPI },
                  set: { self.model.settings.outputDPI = $0 },
                  affectsSeparation: true)

        addPopup(stack,
                 title: "Intent",
                 items: RenderingIntentOption.allCases.map { $0.label },
                 selected: model.settings.intent.rawValue,
                 set: { index in
                     if let intent = RenderingIntentOption(rawValue: index) {
                         self.model.settings.intent = intent
                     }
                 },
                 affectsSeparation: true)

        addCheckbox(stack,
                    title: "Apply total ink limit",
                    value: { self.model.settings.applyInkLimit },
                    set: { self.model.settings.applyInkLimit = $0 },
                    affectsSeparation: true)

        addSlider(stack,
                  title: "Ink limit",
                  range: 120...400, step: 5, unit: "%", decimals: 0,
                  value: { self.model.settings.totalInkLimit },
                  set: { self.model.settings.totalInkLimit = $0 },
                  affectsSeparation: true)

        addCheckbox(stack,
                    title: "Process plates named Cyan / Magenta / Yellow / Black",
                    value: { self.model.settings.canonicalProcessNames },
                    set: { self.model.settings.canonicalProcessNames = $0 },
                    affectsSeparation: true)

        addCheckbox(stack,
                    title: "Embed Gray Gamma 2.2 on plates",
                    value: { self.model.settings.embedGray22 },
                    set: { self.model.settings.embedGray22 = $0 },
                    affectsSeparation: true)

        if !GrayEncoding.isGamma22Available {
            stack.addArrangedSubview(caption("Gray Gamma 2.2 is unavailable here, so plates stay in linear Device Gray."))
        }

        addCheckbox(stack,
                    title: "Inverted RGB plate polarity",
                    value: { self.model.settings.rgbInvert },
                    set: { self.model.settings.rgbInvert = $0 },
                    affectsSeparation: true)

        stack.addArrangedSubview(caption("This dpi defines the plates' physical size. Export levels resample from it, so every level prints the same dimensions with different detail."))

        stack.addArrangedSubview(caption("With the profile transform on, plate count and ink amounts come from the profile's own N-channel conversion — one plate per declared channel, nothing derived."))

        return view
    }

    private func syncModePopup() {
        modeBox.popup?.selectItem(at: model.settings.mode.rawValue)
    }

    // MARK: process splits

    private func mutateProcessSplit(_ channel: Int,
                                    _ change: (inout ProcessSplitSetting) -> Void) {
        switch channel {
        case 0: change(&model.settings.processSplits.cyan)
        case 1: change(&model.settings.processSplits.magenta)
        case 2: change(&model.settings.processSplits.yellow)
        case 3: change(&model.settings.processSplits.black)
        default: break
        }
    }

    private func processSplit(_ channel: Int) -> ProcessSplitSetting {
        switch channel {
        case 0: return model.settings.processSplits.cyan
        case 1: return model.settings.processSplits.magenta
        case 2: return model.settings.processSplits.yellow
        default: return model.settings.processSplits.black
        }
    }

    /// Builds a curve editor and its reset button, registering the editor so
    /// parametric slider drags can redraw it.
    private func makeSplitCurveEditor(title: String,
                                      curves: @escaping () -> SplitCurves?,
                                      parametric: @escaping () -> SplitCurves,
                                      onEdit: @escaping (SplitCurves) -> Void,
                                      onReset: @escaping () -> Void) -> NSView {

        let editor = SplitCurveEditorView(title: title,
                                          curves: curves,
                                          parametric: parametric,
                                          onEdit: onEdit)
        editor.heightAnchor.constraint(equalToConstant: 120).isActive = true
        curveEditors.append(editor)

        let reset = NSButton(title: "Reset curve to parametric", target: nil, action: nil)
        reset.bezelStyle = .rounded
        reset.controlSize = .small
        reset.font = NSFont.systemFont(ofSize: 10.5)

        let target = proxy { [weak editor] _ in
            onReset()
            editor?.reload()
        }
        reset.target = target
        reset.action = #selector(ActionProxy.fire(_:))

        let resetRow = NSStackView(views: [reset, helpBadge(for: title, fontSize: 10)])
        resetRow.orientation = .horizontal
        resetRow.spacing = 4
        resetRow.alignment = .centerY
        let column = NSStackView(views: [editor, resetRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        editor.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true

        return column
    }

    /// Redraws live charts after a parametric change, and forgets editors whose
    /// rows have been rebuilt away.
    private func syncCurveEditors() {
        curveEditors.removeAll { !$0.isDescendant(of: self.view) }
        for editor in curveEditors { editor.syncFromModel() }
    }

        private func buildProcessSplitSection() -> NSView {
        let (view, stack) = section("Process splits")

        for channel in 0..<4 {
            let name = ProcessSplitSettings.channelLabels[channel]

            let block = NSStackView()
            block.orientation = .vertical
            block.alignment = .leading
            block.spacing = 4
            block.translatesAutoresizingMaskIntoConstraints = false
            fullWidth(block, in: stack)

            // The chart and the adjustment sliders live in one nested stack that
            // is hidden until this channel is split. NSStackView detaches a
            // hidden arranged subview, so the block shrinks to its checkbox and
            // the slider values cannot be edited when they would have no effect.
            let adjustments = NSStackView()
            adjustments.orientation = .vertical
            adjustments.alignment = .leading
            adjustments.spacing = 4
            adjustments.translatesAutoresizingMaskIntoConstraints = false

            let chart = makeSplitCurveEditor(
                title: "Light / dark handoff",
                curves: { [weak self] in self?.processSplit(channel).curves },
                parametric: { [weak self] in
                    guard let self else {
                        return SplitCurves.fromParametric(handoff: 0.45,
                                                          lightGain: 1, lightGamma: 1,
                                                          darkGain: 1, darkGamma: 1)
                    }
                    let setting = self.processSplit(channel)
                    return SplitCurves.fromParametric(
                        handoff: setting.handoff,
                        lightGain: setting.lightGain, lightGamma: setting.lightGamma,
                        darkGain: setting.darkGain, darkGamma: setting.darkGamma)
                },
                onEdit: { [weak self] curves in
                    guard let self else { return }
                    self.mutateProcessSplit(channel) { $0.curves = curves }
                    self.model.settingsChanged(affectsSeparation: true)
                    self.schedulePreferencesSave()
                },
                onReset: { [weak self] in
                    guard let self else { return }
                    self.mutateProcessSplit(channel) { $0.curves = .empty }
                    self.model.settingsChanged(affectsSeparation: true)
                    self.schedulePreferencesSave()
                })
            fullWidth(chart, in: adjustments)

            addCheckbox(block,
                        title: "Split \(name) into light + dark",
                        value: { self.processSplit(channel).split },
                        set: { value in
                            self.mutateProcessSplit(channel) { $0.split = value }
                        },
                        affectsSeparation: true,
                        afterChange: { [weak adjustments, weak self] in
                            guard let self else { return }
                            adjustments?.isHidden = !self.processSplit(channel).split
                            self.schedulePreferencesSave()
                        })

            addSlider(adjustments,
                      title: "Handoff (dark plate start)",
                      range: 0.05...0.95, step: 0.01,
                      value: { self.processSplit(channel).handoff },
                      set: { value in
                          self.mutateProcessSplit(channel) { $0.handoff = value }
                      },
                      affectsSeparation: true)

            addSlider(adjustments,
                      title: "Light plate gain",
                      range: 0...2, step: 0.05,
                      value: { self.processSplit(channel).lightGain },
                      set: { value in
                          self.mutateProcessSplit(channel) { $0.lightGain = value }
                      },
                      affectsSeparation: true)

            addSlider(adjustments,
                      title: "Light plate curve",
                      range: 0.2...3, step: 0.05,
                      value: { self.processSplit(channel).lightGamma },
                      set: { value in
                          self.mutateProcessSplit(channel) { $0.lightGamma = value }
                      },
                      affectsSeparation: true)

            addSlider(adjustments,
                      title: "Dark plate gain",
                      range: 0...2, step: 0.05,
                      value: { self.processSplit(channel).darkGain },
                      set: { value in
                          self.mutateProcessSplit(channel) { $0.darkGain = value }
                      },
                      affectsSeparation: true)

            addSlider(adjustments,
                      title: "Dark plate curve",
                      range: 0.2...3, step: 0.05,
                      value: { self.processSplit(channel).darkGamma },
                      set: { value in
                          self.mutateProcessSplit(channel) { $0.darkGamma = value }
                      },
                      affectsSeparation: true)

            adjustments.isHidden = !processSplit(channel).split
            fullWidth(adjustments, in: block)
        }

        stack.addArrangedSubview(caption("A split replaces one process plate with a light and a dark plate. Tick Split to reveal its chart and sliders. The chart shows both halves: drag a point to shape it, double-click empty space to add one, option-click a point to remove it. Once edited, the chart governs that split; Reset returns control to the handoff, gain and curve sliders. Extra inks keep their own split controls in the Inks section."))

        return view
    }



        private func buildInkSection() -> NSView {
        let (view, stack) = section("Plates and Inks")

        // Plates first: they are the result, everything below configures them.
        plateListStack.orientation = .vertical
        plateListStack.alignment = .leading
        plateListStack.spacing = 8
        fullWidth(plateListStack, in: stack)

        // ---- controls: add / remove / names / preset ----
        let addButton = miniButton("Add ink") { [weak self] in self?.addInk() }
        addInkButton = addButton

        let removeLast = miniButton("Remove last") { [weak self] in
            guard let self else { return }
            self.model.removeLastInks(1)
            self.updateInkControls()
            self.scheduleInkListRebuild()
        }

        let removeAll = miniButton("Remove all") { [weak self] in
            guard let self else { return }
            self.model.removeAllInks()
            self.updateInkControls()
            self.scheduleInkListRebuild()
        }
        removeAllButton = removeAll

        let buttons = NSStackView(views: [
            addButton, removeLast, removeAll,
            miniButton("Names from profile") { [weak self] in self?.inksFromProfile() },
            miniButton("CMYKOGV preset") { [weak self] in self?.applyOGV() }
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        fullWidth(buttons, in: stack)

        // ---- Total CMYK+N inks: number with up/down arrows, no slider ----
        let capacity = max(1, model.maxInkCount)

        let countField = LiveTextField(text: "\(model.settings.extraInkCount)")
        countField.alignment = .right
        countField.widthAnchor.constraint(equalToConstant: 56).isActive = true
        countField.onTextChange = nil

        let countFieldTarget = proxy { sender in
            guard let field = sender as? NSTextField,
                  let value = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
            self.model.applyInkCount(value)
            self.updateInkControls()
            self.scheduleInkListRebuild()
        }
        countField.target = countFieldTarget
        countField.action = #selector(ActionProxy.fire(_:))
        inkCountField = countField

        let stepper = NSStepper()
        stepper.minValue = 0
        stepper.maxValue = Double(capacity)
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.autorepeat = true
        stepper.integerValue = model.settings.extraInkCount
        stepper.controlSize = .small
        stepper.translatesAutoresizingMaskIntoConstraints = false

        let stepperTarget = proxy { sender in
            guard let stepper = sender as? NSStepper else { return }
            let count = stepper.integerValue
            self.model.applyInkCount(count, reason: "Ink count set to \(count).")
            self.updateInkControls()
            self.scheduleInkListRebuild()
        }
        stepper.target = stepperTarget
        stepper.action = #selector(ActionProxy.fire(_:))
        inkCountStepper = stepper

        let countRow = NSStackView(views: [
            caption("Total CMYK+N inks", size: 10.5),
            helpBadge(for: "Total CMYK+N inks"),
            NSView(),
            countField,
            stepper
        ])
        countRow.orientation = .horizontal
        countRow.spacing = 6
        countRow.alignment = .centerY
        countRow.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(countRow, in: stack)

        let capacityLine = caption("Profile capacity: \(model.maxInkCount) extra channel(s)", size: 10)
        capacityLine.textColor = .tertiaryLabelColor
        inkCapacityLine = capacityLine
        stack.addArrangedSubview(capacityLine)

        stack.addArrangedSubview(caption("Nothing is created or mapped until you set this number. Plates are rendered for these inks only."))

        addCheckbox(stack,
                    title: "Hold inks to the profile's channels",
                    value: { self.model.settings.limitInksToProfileChannels },
                    set: { self.model.settings.limitInksToProfileChannels = $0 },
                    affectsSeparation: true,
                    afterChange: { [weak self] in
                        guard let self else { return }
                        self.scheduleInkListRebuild()
                    })

        // ---- extra ink settings, below the total ----
        inkListStack.orientation = .vertical
        inkListStack.alignment = .leading
        inkListStack.spacing = 8
        fullWidth(inkListStack, in: stack)

        rebuildInkList(force: true)

        return view
    }

    private func inkSignature() -> String {
        model.settings.inks.map { ink in
            let lab = ink.lab.map { "\(Int($0.l.rounded())):\(Int($0.a.rounded())):\(Int($0.b.rounded()))" } ?? "-"
            return "\(ink.id):\(ink.channelIndex):\(ink.splitLight):\(ink.enabled):\(lab)"
        }.joined(separator: "|")
            + "#\(model.maxInkCount)#\(model.settings.mode.rawValue)#\(model.usesDeviceN)#\(model.settings.limitInksToProfileChannels)"
    }

    private func rebuildInkList(force: Bool = false) {
        if isRebuildingInkList { return }
        let signature = inkSignature()
        if !force, signature == lastInkSignature { return }

        isRebuildingInkList = true
        defer {
            isRebuildingInkList = false
            lastInkSignature = signature
        }

        for subview in inkListStack.arrangedSubviews {
            inkListStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        guard model.settings.mode.usesInks else {
            inkListStack.addArrangedSubview(caption("Extra inks apply to CMYKOGV and CMYK+N modes."))
            return
        }

        if model.maxInkCount == 0 {
            inkListStack.addArrangedSubview(caption("Load a multi-channel output profile — its channel count sets how many inks are available."))
            return
        }

        if model.settings.inks.isEmpty {
            inkListStack.addArrangedSubview(caption("No ink yet. Add one, take the profile's names, or use the CMYKOGV preset."))
            return
        }

        for ink in model.settings.inks {
            inkListStack.addArrangedSubview(buildInkEditor(ink))
        }

        if model.settings.inks.count > 12 {
            inkListStack.addArrangedSubview(caption("\(model.settings.inks.count) inks — scroll the panel to reach the rest."))
        }
    }

    private func buildInkEditor(_ ink: InkDefinition) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let inkID = ink.id
        let profileDriven = model.usesDeviceN

        let nameField = LiveTextField(text: ink.name)
        nameField.onTextChange = { text in
            self.updateInk(inkID) { $0.name = text }
            self.model.schedulePreviewRefresh()
        }

        let abbrField = LiveTextField(text: ink.abbr)
        abbrField.widthAnchor.constraint(equalToConstant: 58).isActive = true
        abbrField.onTextChange = { text in
            self.updateInk(inkID) { $0.abbr = text }
            self.model.schedulePreviewRefresh()
        }

        let removeButton = miniButton("Remove") { [weak self] in
            guard let self else { return }
            self.model.removeInk(id: inkID)
            self.scheduleInkListRebuild()
        }

        let topRow = NSStackView(views: [nameField, abbrField, removeButton])
        topRow.orientation = .horizontal
        topRow.spacing = 6
        topRow.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(topRow, in: stack)

        let channelCount = max(1, model.maxInkCount)
        let channelLabels = (0..<channelCount).map { "Channel \($0 + 5)" }
        addPopup(stack,
                 title: "Profile channel",
                 items: channelLabels,
                 selected: ink.channelIndex,
                 set: { index in
                     self.updateInk(inkID) { $0.channelIndex = index }
                 },
                 affectsSeparation: true,
                 afterChange: { [weak self] in self?.scheduleInkListRebuild() })

        let labLabel = caption(ink.lab.map { $0.summary } ?? "LAB unknown", size: 10)
        labLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

        let labRow = NSStackView(views: [
            labLabel,
            NSView(),
            miniButton("Read LAB") { [weak self] in
                guard let self else { return }
                self.model.sampleLab(for: inkID)
                self.scheduleInkListRebuild()
            }
        ])
        labRow.orientation = .horizontal
        labRow.spacing = 6
        fullWidth(labRow, in: stack)

        if profileDriven {
            stack.addArrangedSubview(caption("Ink amount comes from the profile's N-channel transform; gain, curve and threshold shape the plate afterwards."))
        } else {
            stack.addArrangedSubview(caption("Fallback engine: this ink's plate is derived from its weighted mix of the process plates."))

            addSlider(stack, title: "Cyan weight", range: 0...1, step: 0.05, decimals: 2,
                      value: { self.inkValue(inkID)?.weights.c ?? 0 },
                      set: { value in self.updateInk(inkID) { $0.weights.c = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Magenta weight", range: 0...1, step: 0.05, decimals: 2,
                      value: { self.inkValue(inkID)?.weights.m ?? 0 },
                      set: { value in self.updateInk(inkID) { $0.weights.m = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Yellow weight", range: 0...1, step: 0.05, decimals: 2,
                      value: { self.inkValue(inkID)?.weights.y ?? 0 },
                      set: { value in self.updateInk(inkID) { $0.weights.y = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Black weight", range: 0...1, step: 0.05, decimals: 2,
                      value: { self.inkValue(inkID)?.weights.k ?? 0 },
                      set: { value in self.updateInk(inkID) { $0.weights.k = value } },
                      affectsSeparation: true)

            let weightSummary = caption(inkValue(inkID)?.effectiveWeights.summary ?? "unmapped", size: 10)
            weightSummary.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(weightSummary)

            addPopup(stack,
                     title: "Combine",
                     items: InkCombine.allCases.map { $0.label },
                     selected: ink.combine.rawValue,
                     set: { index in
                         if let combine = InkCombine(rawValue: index) {
                             self.updateInk(inkID) { $0.combine = combine }
                         }
                     },
                     affectsSeparation: true)

            addCheckbox(stack,
                        title: "Withdraw from process plates",
                        value: { self.inkValue(inkID)?.subtract ?? true },
                        set: { value in self.updateInk(inkID) { $0.subtract = value } },
                        affectsSeparation: true)
        }

        addSlider(stack, title: "Gain", range: 0...2, step: 0.05,
                  value: { self.inkValue(inkID)?.gain ?? 1 },
                  set: { value in self.updateInk(inkID) { $0.gain = value } },
                  affectsSeparation: true)

        addSlider(stack, title: "Curve (gamma)", range: 0.2...3, step: 0.05,
                  value: { self.inkValue(inkID)?.gamma ?? 1 },
                  set: { value in self.updateInk(inkID) { $0.gamma = value } },
                  affectsSeparation: true)

        addSlider(stack, title: "Threshold", range: 0...0.9, step: 0.01,
                  value: { self.inkValue(inkID)?.threshold ?? 0 },
                  set: { value in self.updateInk(inkID) { $0.threshold = value } },
                  affectsSeparation: true)

        addCheckbox(stack,
                    title: "Split into light + dark plates",
                    value: { self.inkValue(inkID)?.splitLight ?? false },
                    set: { value in self.updateInk(inkID) { $0.splitLight = value } },
                    affectsSeparation: true,
                    afterChange: { [weak self] in self?.scheduleInkListRebuild() })

        if inkValue(inkID)?.splitLight ?? false {
            fullWidth(makeSplitCurveEditor(
                title: "Light / dark handoff",
                curves: { [weak self] in self?.inkValue(inkID)?.curves },
                parametric: { [weak self] in
                    guard let self, let ink = self.inkValue(inkID) else {
                        return SplitCurves.fromParametric(handoff: 0.45,
                                                          lightGain: 1, lightGamma: 1,
                                                          darkGain: 1, darkGamma: 1)
                    }
                    return SplitCurves.fromParametric(
                        handoff: ink.handoff,
                        lightGain: ink.lightGain, lightGamma: ink.lightGamma,
                        darkGain: ink.darkGain, darkGamma: ink.darkGamma)
                },
                onEdit: { [weak self] curves in
                    guard let self else { return }
                    self.model.setInkCurves(curves, forInk: inkID)
                    self.schedulePreferencesSave()
                },
                onReset: { [weak self] in
                    guard let self else { return }
                    self.updateInk(inkID) { $0.curves = .empty }
                    self.model.settingsChanged(affectsSeparation: true)
                    self.schedulePreferencesSave()
                }), in: stack)

            addSlider(stack, title: "Handoff (dark plate start)", range: 0.05...0.95, step: 0.01,
                      value: { self.inkValue(inkID)?.handoff ?? 0.45 },
                      set: { value in self.updateInk(inkID) { $0.handoff = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Light plate gain", range: 0...2, step: 0.05,
                      value: { self.inkValue(inkID)?.lightGain ?? 1 },
                      set: { value in self.updateInk(inkID) { $0.lightGain = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Light plate curve", range: 0.2...3, step: 0.05,
                      value: { self.inkValue(inkID)?.lightGamma ?? 1 },
                      set: { value in self.updateInk(inkID) { $0.lightGamma = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Dark plate gain", range: 0...2, step: 0.05,
                      value: { self.inkValue(inkID)?.darkGain ?? 1 },
                      set: { value in self.updateInk(inkID) { $0.darkGain = value } },
                      affectsSeparation: true)

            addSlider(stack, title: "Dark plate curve", range: 0.2...3, step: 0.05,
                      value: { self.inkValue(inkID)?.darkGamma ?? 1 },
                      set: { value in self.updateInk(inkID) { $0.darkGamma = value } },
                      affectsSeparation: true)
        }

        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.5).cgColor
        container.layer?.borderColor = NSColor.separatorColor.cgColor
        container.layer?.borderWidth = 1
        container.layer?.cornerRadius = 7
        container.translatesAutoresizingMaskIntoConstraints = false
        // Collapsible card. The container becomes a vertical stack of header
        // plus content, so hiding the content detaches it and the card shrinks.
        // No wrapper view: the container is added to inkListStack exactly once.
        let header = NSButton()
        header.title = "\(ink.name) · \(ink.abbr)"
        header.bezelStyle = .inline
        header.isBordered = false
        header.alignment = .left
        header.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        header.contentTintColor = .secondaryLabelColor
        header.imagePosition = .imageLeading
        header.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSStackView(views: [header, NSView()])
        headerRow.orientation = .horizontal
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(headerRow)
        column.addArrangedSubview(stack)

        container.addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            column.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            headerRow.widthAnchor.constraint(equalTo: column.widthAnchor),
            stack.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])

        let cardKey = "ink-card-\(ink.channelIndex)"
        let collapsed = preferences.collapsedSections[cardKey] ?? true
        stack.isHidden = collapsed
        header.image = NSImage(
            systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: collapsed ? "Expand" : "Collapse"
        )

        let headerTarget = proxy { [weak self] sender in
            guard let self, let button = sender as? NSButton else { return }
            let collapse = !stack.isHidden
            stack.isHidden = collapse
            button.image = NSImage(
                systemSymbolName: collapse ? "chevron.right" : "chevron.down",
                accessibilityDescription: collapse ? "Expand" : "Collapse"
            )
            self.preferences.collapsedSections[cardKey] = collapse
            self.schedulePreferencesSave()
        }
        header.target = headerTarget
        header.action = #selector(ActionProxy.fire(_:))

        fullWidth(container, in: inkListStack)
        return container
    }

    // MARK: LAB

    private func buildLabSection() -> NSView {
        let (view, stack) = section("LAB")

        addCheckbox(stack,
                    title: "Name inks from LAB values",
                    value: { self.model.settings.deriveNamesFromLab },
                    set: { self.model.settings.deriveNamesFromLab = $0 },
                    afterChange: { [weak self] in
                        guard let self else { return }
                        if self.model.settings.deriveNamesFromLab {
                            self.model.applyLabNames()
                        }
                        self.scheduleInkListRebuild()
                        self.rebuildPlateList()
                    })

        addCheckbox(stack,
                    title: "Read channel LAB when a profile loads",
                    value: { self.model.settings.autoMapFromLab },
                    set: { self.model.settings.autoMapFromLab = $0 })

        let buttons = NSStackView(views: [
            miniButton("Read channel LAB") { [weak self] in
                guard let self else { return }
                self.model.readChannelLabs()
                self.scheduleInkListRebuild()
                self.rebuildPlateList()
            },
            miniButton("Rename from LAB") { [weak self] in
                guard let self else { return }
                self.model.applyLabNames()
                self.scheduleInkListRebuild()
                self.rebuildPlateList()
            }
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 6
        fullWidth(buttons, in: stack)

        stack.addArrangedSubview(caption("Each channel's solid patch is printed through the output profile and read as CIELAB (D65): one LAB value per channel, no interpolated mixture."))

        return view
    }

    // MARK: naming

    private func buildNamingSection() -> NSView {
        let (view, stack) = section("Plate naming")

        addTextField(stack, title: "Plate name template",
                     value: model.settings.naming.plateTemplate,
                     monospaced: true, live: false) {
            self.model.settings.naming.plateTemplate = $0
            self.model.schedulePreviewRefresh()
        }

        addTextField(stack, title: "File name template",
                     value: model.settings.naming.fileTemplate,
                     monospaced: true, live: false) {
            self.model.settings.naming.fileTemplate = $0
            self.model.schedulePreviewRefresh()
        }

        addTextField(stack, title: "Prefix",
                     value: model.settings.naming.prefix, live: false) {
            self.model.settings.naming.prefix = $0
            self.model.schedulePreviewRefresh()
        }

        addTextField(stack, title: "Suffix",
                     value: model.settings.naming.suffix, live: false) {
            self.model.settings.naming.suffix = $0
            self.model.schedulePreviewRefresh()
        }

        addCheckbox(stack,
                    title: "Uppercase plate names",
                    value: { self.model.settings.naming.uppercase },
                    set: { self.model.settings.naming.uppercase = $0 })

        stack.addArrangedSubview(caption("Tokens: \(PlateNamingSettings.tokens)"))
        stack.addArrangedSubview(caption("A plate's own name field, when filled, overrides the template."))
        return view
    }

    // MARK: page

    // MARK: page

    /// Slider row with a numeric field, so a preset can move both at once.
    private func addPageSlider(_ stack: NSStackView,
                               title: String,
                               range: ClosedRange<Double>,
                               unit: String,
                               value: @escaping () -> Double,
                               set: @escaping (Double) -> Void) -> (NSSlider, LiveTextField) {

        let current = value()

        let slider = NSSlider(value: current,
                              minValue: range.lowerBound,
                              maxValue: range.upperBound,
                              target: nil, action: nil)
        slider.controlSize = .small
        slider.isContinuous = true
        slider.translatesAutoresizingMaskIntoConstraints = false

        // Page width and height are lengths too: shown in the chosen unit,
        // stored in millimetres.
        let fieldPlaces = 2
        let fieldText: (Double) -> String = { millimetres in
            DimensionFormat.value(millimetres, unit: self.dimensionUnit, decimals: fieldPlaces)
        }
        let field = LiveTextField(text: fieldText(current))
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let row = NSStackView(views: [caption(title), NSView(), field])
        row.orientation = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let container = NSStackView(views: [row, slider])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 2
        container.translatesAutoresizingMaskIntoConstraints = false

        fullWidth(container, in: stack)
        row.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        slider.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

        let target = proxy { [weak self] sender in
            guard let self, let slider = sender as? NSSlider else { return }
            let clamped = min(max(slider.doubleValue, range.lowerBound), range.upperBound)
            set(clamped)
            field.stringValue = fieldText(clamped)
            self.applyPageChange()
        }
        slider.target = target
        slider.action = #selector(ActionProxy.fire(_:))

        field.onTextChange = { [weak self] text in
            guard let self else { return }
            var stripped = text
            for token in ["mm", "MM", "Mm", "in", "IN", "In"] {
                stripped = stripped.replacingOccurrences(of: token, with: "")
            }
            let cleaned = stripped.replacingOccurrences(
                of: unit.trimmingCharacters(in: .whitespaces),
                with: ""
            )
            guard let parsed = Double(cleaned.trimmingCharacters(in: .whitespaces)) else { return }

            // Stored in millimetres; "mm" stays, "in" converts, bare numbers use
            // the unit on screen.
            let lower = text.lowercased()
            let millimetres: Double
            if lower.contains("mm") {
                millimetres = parsed
            } else if lower.contains("in") {
                millimetres = parsed * 25.4
            } else {
                millimetres = self.dimensionUnit.millimetres(from: parsed)
            }

            let clamped = min(max(millimetres, range.lowerBound), range.upperBound)
            slider.doubleValue = clamped
            set(clamped)
            self.applyPageChange()
        }

        return (slider, field)
    }

    /// Applies a page edit: redraw the proof, then resync every page control so
    /// the popups, sliders, fields and summary cannot disagree.
    private func applyPageChange() {
        model.settingsChanged(affectsSeparation: false)
        updatePageControls()
    }

        private func updatePageControls() {
        let page = model.settings.page
        let fixed = page.mode == .fixed

        pageModePopup?.selectItem(at: page.mode.rawValue)

        pageWidthSlider?.isEnabled = fixed
        pageHeightSlider?.isEnabled = fixed
        pageWidthField?.isEnabled = fixed
        pageHeightField?.isEnabled = fixed
        pageOrientationPopup?.isEnabled = fixed
        pageFitPopup?.isEnabled = fixed
        pagePresetPopup?.isEnabled = fixed

        // Lengths are stored in millimetres and shown in the display unit:
        // three decimals in inches so a 0.25 mm step stays visible, one in mm.
        let decimals = 2

        var summary: String

        if fixed {
            pageOrientationPopup?.selectItem(at: page.orientation.rawValue)
            pageFitPopup?.selectItem(at: page.fit.rawValue)

            let match = PagePresets.all.first {
                abs($0.widthMM - page.widthMM) < 0.05 && abs($0.heightMM - page.heightMM) < 0.05
            }
            selectPresetNamed(match?.name)

            if let slider = pageWidthSlider, abs(slider.doubleValue - page.widthMM) > 0.05 {
                slider.doubleValue = page.widthMM
            }
            if let slider = pageHeightSlider, abs(slider.doubleValue - page.heightMM) > 0.05 {
                slider.doubleValue = page.heightMM
            }
            if let field = pageWidthField, field.currentEditor() == nil {
                field.stringValue = DimensionFormat.value(page.widthMM,
                                                         unit: dimensionUnit,
                                                         decimals: decimals)
            }
            if let field = pageHeightField, field.currentEditor() == nil {
                field.stringValue = DimensionFormat.value(page.heightMM,
                                                         unit: dimensionUnit,
                                                         decimals: decimals)
            }

            let widthText = DimensionFormat.string(page.effectiveWidthMM, unit: dimensionUnit)
            let heightText = DimensionFormat.string(page.effectiveHeightMM, unit: dimensionUnit)
            summary = "Page \(widthText) × \(heightText) · \(page.fit.label.lowercased()) · the same size at every export resolution"
        } else {
            selectPresetNamed(nil)

            if let pixels = model.pageGeometryPixels {
                let size = PageLayout.autoSizeMM(imageWidthPixels: Double(pixels.width),
                                                 imageHeightPixels: Double(pixels.height),
                                                 settings: model.settings,
                                                 dpi: model.settings.outputDPI)

                pageWidthSlider?.doubleValue = min(max(size.width, 40), 1200)
                pageHeightSlider?.doubleValue = min(max(size.height, 40), 1600)

                let widthText = DimensionFormat.string(size.width, unit: dimensionUnit)
                let heightText = DimensionFormat.string(size.height, unit: dimensionUnit)

                if let field = pageWidthField, field.currentEditor() == nil {
                    field.stringValue = widthText
                }
                if let field = pageHeightField, field.currentEditor() == nil {
                    field.stringValue = heightText
                }

                summary = "Page fits the image plus its border band · \(widthText) × \(heightText) at \(Int(model.settings.outputDPI)) dpi"
            } else {
                if let field = pageWidthField, field.currentEditor() == nil {
                    field.stringValue = "—"
                }
                if let field = pageHeightField, field.currentEditor() == nil {
                    field.stringValue = "—"
                }
                summary = "Page fits the image plus its border band"
            }
        }

        if !PageLayout.pageFitsBorder(model.settings) {
            summary += " · page smaller than the border band, printable area is squeezed"
        }

        pageSummaryLabel?.stringValue = summary
    }

    /// Selects a preset by title across the series submenus. Names are unique
    /// across the four series, so the first match is the right one.
        /// Shows a preset in the popup.
    ///
    /// Presets live in series submenus, and NSPopUpButton draws the title of
    /// its selected item — a submenu item is not one of the button's own items,
    /// so select(submenuItem) left the button blank. The first top-level item
    /// carries the chosen preset's title instead and is what gets selected.
    private func selectPresetNamed(_ name: String?) {
        guard let popup = pagePresetPopup else { return }
        popup.item(at: 0)?.title = name ?? "custom"
        popup.selectItem(at: 0)
    }


        private func buildPageSection() -> NSView {
        let (view, stack) = section("Page")

        addPopup(stack,
                 title: "Page size",
                 items: PageSizingMode.allCases.map { $0.label },
                 selected: self.model.settings.page.mode.rawValue,
                 set: { index in
                     if let mode = PageSizingMode(rawValue: index) {
                         self.model.settings.page.mode = mode
                     }
                 },
                 afterChange: { [weak self] in self?.applyPageChange() })

        // Preset menu: standard sizes grouped into series submenus. "custom"
        // clears the highlight without touching the dimensions.
        let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        presetPopup.controlSize = .small
        presetPopup.font = NSFont.systemFont(ofSize: 11)
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        presetPopup.addItem(withTitle: "custom")

        // Each preset item carries its own target and action: submenu items do
        // not reliably inherit NSPopUpButton's action wiring.
        let presetTarget = proxy { [weak self] sender in
            guard let self else { return }
            let item = (sender as? NSPopUpButton)?.selectedItem ?? (sender as? NSMenuItem)
            guard let name = item?.representedObject as? String,
                  let preset = PagePresets.named(name) else { return }
            self.model.settings.page.apply(preset)
            self.applyPageChange()
        }

        for group in PagePresets.groups {
            let parent = presetPopup.menu?.addItem(withTitle: group.series, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: group.series)
            for preset in group.presets {
                let item = NSMenuItem(title: preset.displayTitle, action: nil, keyEquivalent: "")
                item.representedObject = preset.name
                item.target = presetTarget
                item.action = #selector(ActionProxy.fire(_:))
                submenu.addItem(item)
            }
            parent?.submenu = submenu
        }
        pagePresetPopup = presetPopup

        presetPopup.target = presetTarget
        presetPopup.action = #selector(ActionProxy.fire(_:))
        presetPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true

        let presetRow = NSStackView(views: [
            caption("Preset", size: 10.5),
            helpBadge(for: "Preset"),
            NSView(),
            presetPopup
        ])
        presetRow.orientation = .horizontal
        presetRow.spacing = 6
        presetRow.alignment = .centerY
        presetRow.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(presetRow, in: stack)

        let width = addPageSlider(stack,
                                  title: "Page width",
                                  range: 40...1200,
                                  unit: " mm",
                                  value: { self.model.settings.page.widthMM },
                                  set: { self.model.settings.page.widthMM = $0 })
        pageWidthSlider = width.0
        pageWidthField = width.1

        let height = addPageSlider(stack,
                                   title: "Page height",
                                   range: 40...1600,
                                   unit: " mm",
                                   value: { self.model.settings.page.heightMM },
                                   set: { self.model.settings.page.heightMM = $0 })
        pageHeightSlider = height.0
        pageHeightField = height.1

        addPopup(stack,
                 title: "Orientation",
                 items: PageOrientation.allCases.map { $0.label },
                 selected: self.model.settings.page.orientation.rawValue,
                 set: { index in
                     if let value = PageOrientation(rawValue: index) {
                         self.model.settings.page.orientation = value
                     }
                 })

        addPopup(stack,
                 title: "Image fit",
                 items: PageFit.allCases.map { $0.label },
                 selected: self.model.settings.page.fit.rawValue,
                 set: { index in
                     if let fit = PageFit(rawValue: index) {
                         self.model.settings.page.fit = fit
                     }
                 })

        let summary = caption(PageLayout.pageSummary(self.model.settings), size: 10)
        summary.textColor = .tertiaryLabelColor
        summary.lineBreakMode = .byWordWrapping
        summary.maximumNumberOfLines = 3
        pageSummaryLabel = summary
        fullWidth(summary, in: stack)

        stack.addArrangedSubview(caption("A fixed page prints the same physical size at every export resolution; the image is fitted inside the border band."))

        updatePageControls()
        return view
    }


    // MARK: borders

    private func buildBorderSection() -> NSView {
        let (view, stack) = section("Borders")

        addCheckbox(stack,
                    title: "Invert frame (independent of the plate)",
                    value: { self.model.settings.border.invert },
                    set: { self.model.settings.border.invert = $0 })

        addCheckbox(stack,
                    title: "Fill the margin band (per plate below)",
                    value: { self.model.settings.marginFill.enabled },
                    set: { self.model.settings.marginFill.enabled = $0 })

        addMarginControls(stack,
                          title: "Fill margins",
                          inheritMode: false,
                          fallback: { self.model.settings.marginFill.margins },
                          current: { self.model.settings.marginFill.margins },
                          change: { value in
                              if let value { self.model.settings.marginFill.margins = value }
                          })

        addSlider(stack,
                  title: "Fill ink",
                  range: 0...100, step: 1, unit: "%", decimals: 0,
                  value: { self.model.settings.marginFill.percent },
                  set: { self.model.settings.marginFill.percent = $0 })

        addSlider(stack, title: "Border width (frame stroke)", range: 0.05...5, step: 0.05, unit: " mm",
                  value: { self.model.settings.border.frameWeightMM },
                  set: { self.model.settings.border.frameWeightMM = $0 }, dimension: true)

        addSlider(stack, title: "Page margin", range: 2...60, step: 0.5, unit: " mm", decimals: 1,
                  value: { self.model.settings.border.marginMM },
                  set: { self.model.settings.border.marginMM = $0 }, dimension: true)

        addSlider(stack, title: "Frame offset from image (bleed)", range: -25...25, step: 0.25, unit: " mm", decimals: 2,
                  value: { self.model.settings.border.bleedMM },
                  set: { self.model.settings.border.bleedMM = $0 }, dimension: true)

        addPopup(stack, title: "Frame style",
                 items: FrameStyle.allCases.map { $0.label },
                 selected: model.settings.border.frameStyle.rawValue,
                 set: { index in
                     if let style = FrameStyle(rawValue: index) {
                         self.model.settings.border.frameStyle = style
                     }
                 })

        addSlider(stack, title: "Rule gap (double frame)", range: 0.2...12, step: 0.1, unit: " mm", decimals: 1,
                  value: { self.model.settings.border.frameGapMM },
                  set: { self.model.settings.border.frameGapMM = $0 }, dimension: true)

        addSlider(stack, title: "Corner radius", range: 0...25, step: 0.5, unit: " mm", decimals: 1,
                  value: { self.model.settings.border.frameCornerRadiusMM },
                  set: { self.model.settings.border.frameCornerRadiusMM = $0 }, dimension: true)

        addSlider(stack, title: "Frame density", range: 0...1, step: 0.05,
                  value: { self.model.settings.border.frameDensity },
                  set: { self.model.settings.border.frameDensity = $0 })

        return view
    }

    // MARK: border text

    private func buildCaptionSection() -> NSView {
        let (view, stack) = section("Border text")

        addCheckbox(stack,
                    title: "Draw border text",
                    value: { self.model.settings.caption.enabled },
                    set: { self.model.settings.caption.enabled = $0 })

        addTextField(stack, title: "Text — edits live as you type",
                     value: model.settings.caption.template, live: true) { text in
            self.model.settings.caption.template = text
            self.model.schedulePreviewRefresh()
        }

        stack.addArrangedSubview(caption("Tokens: \(PlateNamingSettings.tokens)"))

        addMarginControls(stack,
                          title: "Text margins",
                          inheritMode: false,
                          fallback: { self.model.settings.caption.margins },
                          current: { self.model.settings.caption.margins },
                          change: { value in
                              if let value { self.model.settings.caption.margins = value }
                          })

        addPopup(stack, title: "Alignment",
                 items: CaptionAlignment.allCases.map { $0.label },
                 selected: model.settings.caption.alignment.rawValue,
                 set: { index in
                     if let alignment = CaptionAlignment(rawValue: index) {
                         self.model.settings.caption.alignment = alignment
                     }
                 })

        addTextField(stack, title: "Font name",
                     value: model.settings.caption.fontName, live: false) {
            self.model.settings.caption.fontName = $0
            self.model.schedulePreviewRefresh()
        }

        addSlider(stack, title: "Size", range: 4...72, step: 0.5, unit: " pt", decimals: 1,
                  value: { self.model.settings.caption.fontPointSize },
                  set: { self.model.settings.caption.fontPointSize = $0 })

        addSlider(stack, title: "Tracking", range: -0.5...6, step: 0.05,
                  value: { self.model.settings.caption.tracking },
                  set: { self.model.settings.caption.tracking = $0 })

        addSlider(stack, title: "Distance from image", range: -10...40, step: 0.25, unit: " mm", decimals: 2,
                  value: { self.model.settings.caption.offsetMM },
                  set: { self.model.settings.caption.offsetMM = $0 }, dimension: true)

        addSlider(stack, title: "Side inset", range: 0...40, step: 0.25, unit: " mm", decimals: 2,
                  value: { self.model.settings.caption.insetMM },
                  set: { self.model.settings.caption.insetMM = $0 }, dimension: true)

        addSlider(stack, title: "Text density", range: 0...1, step: 0.05,
                  value: { self.model.settings.caption.density },
                  set: { self.model.settings.caption.density = $0 })

        addCheckbox(stack,
                    title: "Invert border text (independent of the plate)",
                    value: { self.model.settings.caption.invert },
                    set: { self.model.settings.caption.invert = $0 })

        addCheckbox(stack,
                    title: "Uppercase border text",
                    value: { self.model.settings.caption.uppercase },
                    set: { self.model.settings.caption.uppercase = $0 })

        return view
    }

    // MARK: marks

    private func buildMarkSection() -> NSView {
        let (view, stack) = section("Registration marks")

        addCheckbox(stack,
                    title: "Invert registration marks (independent of the plate)",
                    value: { self.model.settings.marks.invert },
                    set: { self.model.settings.marks.invert = $0 })

        addPopup(stack, title: "Type",
                 items: MarkType.allCases.map { $0.label },
                 selected: model.settings.marks.type.rawValue,
                 set: { index in
                     if let type = MarkType(rawValue: index) {
                         self.model.settings.marks.type = type
                     }
                 })

        addPopup(stack, title: "Corners",
                 items: MarkCorners.allCases.map { $0.label },
                 selected: model.settings.marks.corners.rawValue,
                 set: { index in
                     if let corners = MarkCorners(rawValue: index) {
                         self.model.settings.marks.corners = corners
                     }
                 })

        addSlider(stack, title: "Mark scale", range: 0.25...5, step: 0.05, unit: "×",
                  value: { self.model.settings.marks.scale },
                  set: { self.model.settings.marks.scale = $0 })

        addSlider(stack, title: "Offset", range: 0...25, step: 0.25, unit: " mm", decimals: 2,
                  value: { self.model.settings.marks.offsetMM },
                  set: { self.model.settings.marks.offsetMM = $0 }, dimension: true)

        addSlider(stack, title: "Line weight", range: 0.05...2, step: 0.05, unit: " mm",
                  value: { self.model.settings.marks.weightMM },
                  set: { self.model.settings.marks.weightMM = $0 }, dimension: true)

        return view
    }

    // MARK: export

    private func buildExportSection() -> NSView {
        let (view, stack) = section("Export")

        addPopup(stack,
                 title: "Bit depth",
                 items: PlateBitDepth.allCases.map { $0.label },
                 selected: PlateBitDepth.allCases.firstIndex(of: model.settings.plateBitDepth) ?? 0,
                 set: { index in
                     guard index < PlateBitDepth.allCases.count else { return }
                     self.model.settings.plateBitDepth = PlateBitDepth.allCases[index]
                 },
                 afterChange: { [weak self] in self?.model.schedulePreviewRefresh() })

        addPopup(stack, title: "Format",
                 items: ExportFormat.allCases.map { $0.label },
                 selected: model.settings.exportFormat.rawValue,
                 set: { index in
                     if let format = ExportFormat(rawValue: index) {
                         self.model.settings.exportFormat = format
                     }
                 })

        let dpiCaptionRow = NSStackView(views: [
            caption("Resolution levels — every ticked level writes a complete plate set"),
            helpBadge(for: "Resolution levels", fontSize: 10)
        ])
        dpiCaptionRow.orientation = .horizontal
        dpiCaptionRow.spacing = 4
        dpiCaptionRow.alignment = .centerY
        fullWidth(dpiCaptionRow, in: stack)

        let dpiStack = NSStackView()
        dpiStack.orientation = .vertical
        dpiStack.alignment = .leading
        dpiStack.spacing = 2
        dpiStack.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(dpiStack, in: stack)

        for dpi in JobSettings.dpiChoices {
            let button = NSButton(checkboxWithTitle: "\(Int(dpi)) dpi", target: nil, action: nil)
            button.state = model.settings.exportDPILevels.contains(dpi) ? .on : .off
            button.font = NSFont.systemFont(ofSize: 11)

            let target = proxy { sender in
                guard let button = sender as? NSButton else { return }
                let on = button.state == .on
                var levels = self.model.settings.exportDPILevels
                if on {
                    if !levels.contains(dpi) { levels.append(dpi) }
                } else {
                    levels.removeAll { $0 == dpi }
                }
                if levels.isEmpty { levels = [self.model.settings.outputDPI] }
                self.model.settings.exportDPILevels = levels.sorted()
            }
            button.target = target
            button.action = #selector(ActionProxy.fire(_:))
            dpiStack.addArrangedSubview(button)
        }

        addCheckbox(stack,
                    title: "Resample plates to each export dpi",
                    value: { self.model.settings.resampleOnExport },
                    set: { self.model.settings.resampleOnExport = $0 })

        stack.addArrangedSubview(caption("On: every level prints the same physical size with different detail, resampled from the plate resolution. Off: plates export at native pixels and each level prints at a different size."))

        addCheckbox(stack,
                    title: "Also write a composite proof",
                    value: { self.model.settings.writeCompositeProof },
                    set: { self.model.settings.writeCompositeProof = $0 })

        let exportButton = NSButton(title: "Export plates…", target: self, action: #selector(exportPlates))
        exportButton.bezelStyle = .rounded
        exportButton.controlSize = .regular
        fullWidth(exportButton, in: stack)

        warningsStack.orientation = .vertical
        warningsStack.alignment = .leading
        warningsStack.spacing = 4
        fullWidth(warningsStack, in: stack)

        return view
    }

    // MARK: wedge

    private func buildWedgeSection() -> NSView {
        let (view, stack) = section("Calibration wedge")

        addCheckbox(stack,
                    title: "Add a tint step wedge to the border",
                    value: { self.model.settings.wedge.enabled },
                    set: { self.model.settings.wedge.enabled = $0 },
                    afterChange: { [weak self] in
                        guard let self else { return }
                        self.scheduleInkListRebuild()
                    })

        addCheckbox(stack,
                    title: "Invert wedge (independent of the plate)",
                    value: { self.model.settings.wedge.invert },
                    set: { self.model.settings.wedge.invert = $0 })

        addSlider(stack,
                  title: "Steps",
                  range: 2...51, step: 1, decimals: 0,
                  value: { Double(self.model.settings.wedge.steps) },
                  set: { self.model.settings.wedge.steps = Int($0.rounded()) })

        addSlider(stack,
                  title: "Low tint",
                  range: 0...100, step: 1, unit: "%", decimals: 0,
                  value: { self.model.settings.wedge.lowPercent },
                  set: { self.model.settings.wedge.lowPercent = $0 })

        addSlider(stack,
                  title: "High tint",
                  range: 0...100, step: 1, unit: "%", decimals: 0,
                  value: { self.model.settings.wedge.highPercent },
                  set: { self.model.settings.wedge.highPercent = $0 })

        addSlider(stack,
                  title: "Patch width",
                  range: 1...20, step: 0.5, unit: " mm", decimals: 1,
                  value: { self.model.settings.wedge.swatchMM },
                  set: { self.model.settings.wedge.swatchMM = $0 }, dimension: true)

        addSlider(stack,
                  title: "Patch depth",
                  range: 1...20, step: 0.5, unit: " mm", decimals: 1,
                  value: { self.model.settings.wedge.thicknessMM },
                  set: { self.model.settings.wedge.thicknessMM = $0 }, dimension: true)

        addSlider(stack,
                  title: "Patch gap",
                  range: 0...5, step: 0.1, unit: " mm", decimals: 1,
                  value: { self.model.settings.wedge.gapMM },
                  set: { self.model.settings.wedge.gapMM = $0 }, dimension: true)

        addMarginControls(stack,
                          title: "Wedge margins",
                          inheritMode: false,
                          fallback: { self.model.settings.wedge.margins },
                          current: { self.model.settings.wedge.margins },
                          change: { value in
                              if let value { self.model.settings.wedge.margins = value }
                          })

        addCheckbox(stack,
                    title: "Label each patch",
                    value: { self.model.settings.wedge.showLabels },
                    set: { self.model.settings.wedge.showLabels = $0 })

        addSlider(stack,
                  title: "Label every N patches",
                  range: 1...10, step: 1, decimals: 0,
                  value: { Double(self.model.settings.wedge.labelEvery) },
                  set: { self.model.settings.wedge.labelEvery = Int($0.rounded()) })

        addSlider(stack,
                  title: "Label size",
                  range: 3...12, step: 0.5, unit: " pt", decimals: 1,
                  value: { self.model.settings.wedge.labelSizePt },
                  set: { self.model.settings.wedge.labelSizePt = $0 })

        addCheckbox(stack,
                    title: "Reverse order (solid patch first)",
                    value: { self.model.settings.wedge.reverse },
                    set: { self.model.settings.wedge.reverse = $0 })

        addCheckbox(stack,
                    title: "Outline each patch",
                    value: { self.model.settings.wedge.outline },
                    set: { self.model.settings.wedge.outline = $0 })

        stack.addArrangedSubview(caption("21 steps at 5% intervals is the usual plate target: 0, 5, 10 … 100. The margin grows automatically to hold the wedge above the border text."))

        return view
    }

    // MARK: - Right panel

    private func buildRightPanel() -> NSView {
        previewPopup.controlSize = .small
        previewPopup.font = NSFont.systemFont(ofSize: 11)
        previewPopup.translatesAutoresizingMaskIntoConstraints = false
        previewPopup.addItem(withTitle: "Composite proof")

        let previewTarget = proxy { sender in
            guard let popup = sender as? NSPopUpButton else { return }
            let index = popup.indexOfSelectedItem
            guard index >= 0, index < self.previewEntries.count else { return }
            self.model.previewMode = self.previewEntries[index]
            self.model.schedulePreviewRefresh()
            self.rebuildStrip()
        }
        previewPopup.target = previewTarget
        previewPopup.action = #selector(ActionProxy.fire(_:))

        let previewRow = NSStackView(views: [caption("Proof", size: 10), previewPopup, NSView()])

        // Direct editing of the border elements on the composite proof.
        addCheckbox(previewRow,
                    title: "Edit on proof",
                    value: { [weak self] in self?.model.settings.visualEditEnabled ?? false },
                    set: { [weak self] value in self?.model.settings.visualEditEnabled = value },
                    afterChange: { [weak self] in self?.visualEditingToggled() })
        previewRow.orientation = .horizontal
        previewRow.spacing = 6
        previewRow.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 2, right: 12)
        previewRow.translatesAutoresizingMaskIntoConstraints = false

        plateStrip.orientation = .horizontal
        plateStrip.alignment = .centerY
        plateStrip.spacing = 8
        plateStrip.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        plateStrip.translatesAutoresizingMaskIntoConstraints = true

        stripScroll.hasHorizontalScroller = true
        stripScroll.drawsBackground = true
        stripScroll.backgroundColor = .windowBackgroundColor
        stripScroll.documentView = plateStrip
        stripScroll.translatesAutoresizingMaskIntoConstraints = false

        previewImageView.imageScaling = .scaleProportionallyUpOrDown
        previewImageView.translatesAutoresizingMaskIntoConstraints = true
        previewImageView.wantsLayer = true
        previewImageView.layer?.backgroundColor = NSColor.white.cgColor
        previewImageView.layer?.shadowColor = NSColor.black.cgColor
        previewImageView.layer?.shadowOpacity = 0.22
        previewImageView.layer?.shadowRadius = 8
        previewImageView.layer?.shadowOffset = CGSize(width: 0, height: -3)

        previewContainer.translatesAutoresizingMaskIntoConstraints = true
        previewContainer.addSubview(previewImageView)
        previewContainer.addSubview(visualEditOverlay)

        // Rulers live in the scroll view's coordinate space, above the document,
        // so they do not scroll with the page and never cover it.
        // Rulers live in a plain container beside the scroll view. Added to the
        // scroll view itself they were hidden behind its clip view, and
        // NSScrollView repositions its own subviews during tile().
        previewArea.translatesAutoresizingMaskIntoConstraints = false
        previewArea.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewArea.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previewArea.addSubview(previewScroll)
        previewArea.addSubview(horizontalRuler)
        previewArea.addSubview(verticalRuler)

        NSLayoutConstraint.activate([
            previewScroll.topAnchor.constraint(equalTo: previewArea.topAnchor),
            previewScroll.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: previewArea.bottomAnchor),

            horizontalRuler.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor),
            horizontalRuler.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor),
            horizontalRuler.topAnchor.constraint(equalTo: previewArea.topAnchor),
            horizontalRuler.heightAnchor.constraint(equalToConstant: ProofRulerView.thickness),

            verticalRuler.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor),
            verticalRuler.topAnchor.constraint(equalTo: previewArea.topAnchor),
            verticalRuler.bottomAnchor.constraint(equalTo: previewArea.bottomAnchor),
            verticalRuler.widthAnchor.constraint(equalToConstant: ProofRulerView.thickness)
        ])

        horizontalRuler.unit = dimensionUnit
        verticalRuler.unit = dimensionUnit

        previewScroll.hasHorizontalScroller = true
        previewScroll.hasVerticalScroller = true
        previewScroll.drawsBackground = true
        previewScroll.backgroundColor = NSColor.underPageBackgroundColor
        previewScroll.documentView = previewContainer
        previewScroll.translatesAutoresizingMaskIntoConstraints = false

        let zoomSlider = NSSlider(value: zoom, minValue: 0.1, maxValue: 8.0, target: nil, action: nil)
        zoomSlider.controlSize = .small
        zoomSlider.isContinuous = false
        zoomSlider.translatesAutoresizingMaskIntoConstraints = false
        self.zoomSlider = zoomSlider

        let zoomTarget = proxy { sender in
            guard let slider = sender as? NSSlider else { return }
            self.zoom = slider.doubleValue
            self.model.setPreviewZoom(self.zoom)
            self.zoomLabel.stringValue = "\(Int(self.zoom * 100))%"
            self.layoutPreview()
        }
        zoomSlider.target = zoomTarget
        zoomSlider.action = #selector(ActionProxy.fire(_:))

        barStatus.font = NSFont.systemFont(ofSize: 10.5)
        barStatus.textColor = .secondaryLabelColor
        barStatus.lineBreakMode = .byTruncatingTail
        barStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        barStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)

        zoomLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor
        zoomLabel.alignment = .right
        zoomLabel.widthAnchor.constraint(equalToConstant: 40).isActive = true

        // Zoom presets beside the slider.
        let fitButton = miniButton("Fit") { [weak self] in self?.zoomToFitPage() }
        fitButton.toolTip = "Fit the whole page inside the window"
        let fillButton = miniButton("Fill") { [weak self] in self?.zoomToFillWindow() }
        fillButton.toolTip = "Fill the window with the page, cropping the edges"
        let actualButton = miniButton("100%") { [weak self] in self?.zoomToActualSize() }
        actualButton.toolTip = "Actual size: one page pixel per screen point"

        let statusBar = NSStackView(views: [barStatus, NSView(), fitButton, fillButton, actualButton, caption("Zoom", size: 10), zoomSlider, zoomLabel])
        statusBar.orientation = .horizontal
        statusBar.spacing = 8
        statusBar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        let right = NSStackView(views: [previewRow, stripScroll, previewArea, statusBar])
        right.orientation = .vertical
        right.spacing = 0
        right.distribution = .fill
        right.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            stripScroll.heightAnchor.constraint(equalToConstant: 112),
            zoomSlider.widthAnchor.constraint(equalToConstant: 130),
            previewPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 240)
        ])

        previewScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        previewScroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)


        // Scrolling moves the page under the rulers: follow the clip view's
        // bounds so the ticks stay with the artwork.
        previewScroll.contentView.postsBoundsChangedNotifications = true
        rulerObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: previewScroll.contentView,
            queue: .main
        ) { [weak self] _ in
            self?.layoutRulers()
        }

        return right
    }

    // MARK: - Refresh

    private func refreshAll() {
        headerStatus.stringValue = model.status
        barStatus.stringValue = model.status
        fileLine.stringValue = model.imageName.isEmpty ? "No image" : model.imageName

        if let info = model.sourceInfo {
            sourceLine.stringValue = info.fileName
            sourceDetail.stringValue = info.summary
        } else {
            sourceLine.stringValue = "None — image treated as sRGB"
            sourceDetail.stringValue = ""
        }

        if let info = model.outputInfo {
            outputLine.stringValue = info.fileName
            outputDetail.stringValue = info.summary
            let spec = model.spec
            var budget = "\(spec.summary) · \(model.settings.inks.count)/\(spec.maxInks) ink(s) mapped"
            let surplus = model.inksOutsideProfile.count
            if surplus > 0 {
                budget += " · \(surplus) not exported"
            }
            inkBudgetLine.stringValue = budget
        } else {
            outputLine.stringValue = "None — Device CMYK assumed"
            outputDetail.stringValue = ""
            inkBudgetLine.stringValue = "No profile — ink count unconstrained"
        }

        engineLine.stringValue = model.engineNote
        syncModePopup()
        updateInkControls()
        updatePageControls()
        syncCurveEditors()

        rebuildInkList()

        let signature = plateSignature()
        if signature != lastPlateSignature {
            lastPlateSignature = signature
            rebuildPlateList()
            rebuildPreviewPopup()
            rebuildStrip()
        }

        refreshWarnings()
        layoutPreview()
    }

        private func updateInkControls() {
        let capacity = model.maxInkCount
        let count = model.settings.extraInkCount

        addInkButton?.isEnabled = capacity > 0 && count < capacity
        removeAllButton?.isEnabled = !model.settings.inks.isEmpty

        if let stepper = inkCountStepper {
            stepper.maxValue = Double(max(1, capacity))
            if stepper.integerValue != count {
                stepper.integerValue = count
            }
        }

        if let field = inkCountField, field.currentEditor() == nil {
            let text = "\(count)"
            if field.stringValue != text { field.stringValue = text }
        }

        inkCapacityLine?.stringValue = "Profile capacity: \(capacity) extra channel(s)"
    }

    private func plateSignature() -> String {
        model.plates.map {
            "\($0.key):\($0.channel):\(Int($0.coverage.rounded())):\($0.isExtraInk)"
        }.joined(separator: "|")
            + "#\(model.settings.mode.rawValue)#\(model.settings.inks.count)#\(model.engineNote)"
    }

    private func refreshWarnings() {
        let combined = model.specIssues + model.warnings
        let signature = combined.prefix(8).joined(separator: "|")
        guard signature != lastWarningsSignature else { return }
        lastWarningsSignature = signature

        for subview in warningsStack.arrangedSubviews {
            warningsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        for warning in combined.prefix(6) {
            warningsStack.addArrangedSubview(caption("• \(warning)", size: 10))
        }
    }

    private func rebuildPlateList() {
        for subview in plateListStack.arrangedSubviews {
            plateListStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        if model.plates.isEmpty {
            plateListStack.addArrangedSubview(caption("No plates yet."))
            return
        }

        for plate in model.plates {
            let imageView = NSImageView()
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.image = model.thumbnails[plate.key]
            imageView.wantsLayer = true
            imageView.layer?.borderWidth = 1
            imageView.layer?.borderColor = NSColor.separatorColor.cgColor

            let nameField = LiveTextField(text: model.resolvedName(for: plate))
            let plateKey = plate.key
            nameField.onTextChange = { text in
                self.model.settings.naming.overrides[plateKey] = text
                self.model.schedulePreviewRefresh()
            }

            let lab = model.labForPlate(plate)
            let labText = lab.map { String(format: " · L%.0f C%.0f", $0.l, $0.chroma) } ?? ""
            let detail = caption("\(plate.abbr) · ch \(plate.channel + 1) · \(String(format: "%.1f%%", plate.coverage)) ink\(plate.isExtraInk ? " · extra" : "")\(labText)")

            let textStack = NSStackView(views: [nameField, detail])
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 2

            let row = NSStackView(views: [imageView, textStack])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 10
            fullWidth(row, in: plateListStack)

            imageView.widthAnchor.constraint(equalToConstant: 38).isActive = true
            imageView.heightAnchor.constraint(equalToConstant: 38).isActive = true
            nameField.widthAnchor.constraint(equalTo: textStack.widthAnchor).isActive = true

            fullWidth(buildPlateOverrides(plate), in: plateListStack)
        }
    }

    /// Mutates one plate's overrides, creating them when absent.
    private func setOverride(_ key: String, _ change: (inout PlateOverrides) -> Void) {
        var value = model.settings.plateOverrides[key] ?? PlateOverrides()
        change(&value)
        model.settings.plateOverrides[key] = value
    }

    /// Border text and wedge controls for a single plate. Everything here
    /// refreshes the proof only: the rows are rebuilt by the plate signature,
    /// never by an override edit, so a slider keeps its grip while dragged.
        /// Collapsible wrapper around the per-plate border controls.
    ///
    /// The card is a vertical stack: header row plus content. Hiding the content
    /// detaches it, so the card shrinks instead of leaving a gap, and the plate
    /// rows below it rise. State is keyed by plate, so each plate remembers its
    /// own open or folded state.
    private func buildPlateOverrides(_ plate: Plate) -> NSView {
        let content = buildPlateOverridesContent(plate)

        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.4).cgColor
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        card.layer?.borderWidth = 1
        card.layer?.cornerRadius = 6
        card.layer?.masksToBounds = true
        card.translatesAutoresizingMaskIntoConstraints = false

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 6),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            column.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6)
        ])

        let header = NSButton()
        header.title = "Border for this plate"
        header.bezelStyle = .inline
        header.isBordered = false
        header.alignment = .left
        header.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        header.contentTintColor = .secondaryLabelColor
        header.imagePosition = .imageLeading
        header.translatesAutoresizingMaskIntoConstraints = false

        let headerRow = NSStackView(views: [header, NSView()])
        headerRow.orientation = .horizontal
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        column.addArrangedSubview(headerRow)
        column.addArrangedSubview(content)

        headerRow.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        content.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true

        let cardKey = "plate-card-\(plate.key)"
        let collapsed = preferences.collapsedSections[cardKey] ?? true
        content.isHidden = collapsed
        header.image = NSImage(
            systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: collapsed ? "Expand" : "Collapse"
        )

        let target = proxy { [weak self, weak content] sender in
            guard let self, let content,
                  let button = sender as? NSButton else { return }
            let collapse = !content.isHidden
            content.isHidden = collapse
            button.image = NSImage(
                systemSymbolName: collapse ? "chevron.right" : "chevron.down",
                accessibilityDescription: collapse ? "Expand" : "Collapse"
            )
            self.preferences.collapsedSections[cardKey] = collapse
            self.schedulePreferencesSave()
        }
        header.target = target
        header.action = #selector(ActionProxy.fire(_:))

        return card
    }

private func buildPlateOverridesContent(_ plate: Plate) -> NSView {
        let key = plate.key
        let value = model.settings.overrides(for: key)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false


        // Polarity per plate, independent of the globals and of the plate.
        addPopup(stack,
                 title: "Text polarity",
                 items: TriState.allCases.map { $0.label },
                 selected: value.captionInvert.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.captionInvert = state }
                     }
                 })

        addPopup(stack,
                 title: "Wedge polarity",
                 items: TriState.allCases.map { $0.label },
                 selected: value.wedgeInvert.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.wedgeInvert = state }
                     }
                 })

        addPopup(stack,
                 title: "Mark polarity",
                 items: TriState.allCases.map { $0.label },
                 selected: value.markInvert.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.markInvert = state }
                     }
                 })

        // ---- margin fill, independent per plate ----
        addPopup(stack,
                 title: "Margin fill",
                 items: TriState.allCases.map { $0.label },
                 selected: value.fillEnabled.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.fillEnabled = state }
                     }
                 })

        addMarginControls(stack,
                          title: "Fill margins",
                          inheritMode: true,
                          fallback: { self.model.settings.marginFill.margins },
                          current: { self.model.settings.overrides(for: key).fillMargins },
                          change: { margins in
                              self.setOverride(key) { $0.fillMargins = margins }
                          })

        addSlider(stack,
                  title: "Fill ink (0 = global)",
                  range: 0...100, step: 1, unit: "%", decimals: 0,
                  value: { self.model.settings.overrides(for: key).fillPercent ?? 0 },
                  set: { percent in
                      self.setOverride(key) {
                          $0.fillPercent = percent <= 0 ? nil : min(max(percent, 0), 100)
                      }
                  })

        // ---- border text ----
        addPopup(stack,
                 title: "Text",
                 items: TriState.allCases.map { $0.label },
                 selected: value.captionEnabled.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.captionEnabled = state }
                     }
                 })

        let templateField = LiveTextField(text: value.captionTemplate ?? "")
        templateField.placeholderString = model.settings.caption.template
        templateField.onTextChange = { text in
            self.setOverride(key) { $0.captionTemplate = text.isEmpty ? nil : text }
            self.model.schedulePreviewRefresh()
        }

        let templateLabelRow = NSStackView(views: [
            caption("Text template (blank = global)", size: 10),
            helpBadge(for: "Text template", fontSize: 10)
        ])
        templateLabelRow.orientation = .horizontal
        templateLabelRow.spacing = 4
        templateLabelRow.alignment = .centerY

        let templateBox = NSStackView(views: [templateLabelRow, templateField])
        templateBox.orientation = .vertical
        templateBox.alignment = .leading
        templateBox.spacing = 2
        templateBox.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(templateBox, in: stack)
        templateField.widthAnchor.constraint(equalTo: templateBox.widthAnchor).isActive = true

        addMarginControls(stack,
                          title: "Text margins",
                          inheritMode: true,
                          fallback: { self.model.settings.caption.margins },
                          current: { self.model.settings.overrides(for: key).captionMargins },
                          change: { margins in
                              self.setOverride(key) { $0.captionMargins = margins }
                          })

        addPopup(stack,
                 title: "Text alignment",
                 items: ["inherit"] + CaptionAlignment.allCases.map { $0.label },
                 selected: value.captionAlignment.map { $0.rawValue + 1 } ?? 0,
                 set: { index in
                     self.setOverride(key) {
                         $0.captionAlignment = index <= 0
                             ? nil
                             : CaptionAlignment(rawValue: index - 1)
                     }
                 })

        // ---- wedge ----
        addPopup(stack,
                 title: "Wedge",
                 items: TriState.allCases.map { $0.label },
                 selected: value.wedgeEnabled.rawValue,
                 set: { index in
                     if let state = TriState(rawValue: index) {
                         self.setOverride(key) { $0.wedgeEnabled = state }
                     }
                 })

        addMarginControls(stack,
                          title: "Wedge margins",
                          inheritMode: true,
                          fallback: { self.model.settings.wedge.margins },
                          current: { self.model.settings.overrides(for: key).wedgeMargins },
                          change: { margins in
                              self.setOverride(key) { $0.wedgeMargins = margins }
                          })

        addSlider(stack,
                  title: "Wedge steps (0 = global)",
                  range: 0...51, step: 1, decimals: 0,
                  value: { Double(self.model.settings.overrides(for: key).wedgeSteps ?? 0) },
                  set: { count in
                      self.setOverride(key) {
                          $0.wedgeSteps = count <= 0 ? nil : Int(count.rounded())
                      }
                  })

        let container = NSView()
        container.wantsLayer = true
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -6),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6)
        ])

        return container
    }

    /// Checkboxes for the four margins. `current` returns nil when a plate
    /// inherits the globals; `change` writes the resolved set back.
    private func addMarginControls(_ stack: NSStackView,
                                   title: String,
                                   inheritMode: Bool,
                                   fallback: @escaping () -> MarginSet,
                                   current: @escaping () -> MarginSet?,
                                   change: @escaping (MarginSet?) -> Void) {

        let label = caption(title, size: 10)
        let labelRow = NSStackView(views: [label, helpBadge(for: title, fontSize: 10)])
        labelRow.orientation = .horizontal
        labelRow.spacing = 4
        labelRow.alignment = .centerY
        stack.addArrangedSubview(labelRow)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        fullWidth(row, in: stack)

        var inheritButton: NSButton?
        var marginButtons: [(BorderMargin, NSButton)] = []

        // Syncs enable state and ticks from the current value, in place. The
        // rows are not rebuilt on an override edit, so this is the only thing
        // that can make the margins clickable after "inherit" is unticked.
        func sync() {
            let active = current()
            let inherited = inheritMode && active == nil

            inheritButton?.state = inherited ? .on : .off

            for (margin, button) in marginButtons {
                button.isEnabled = !inherited
                let on = !inherited && (active?.contains(margin) ?? false)
                button.state = on ? .on : .off
            }
        }

        if inheritMode {
            let button = NSButton(checkboxWithTitle: "inherit", target: nil, action: nil)
            button.font = NSFont.systemFont(ofSize: 10.5)

            let target = proxy { [weak self] sender in
                guard let self, let button = sender as? NSButton else { return }
                if button.state == .on {
                    change(nil)
                } else if current() == nil {
                    // Turning inherit off seeds the plate from the globals.
                    change(fallback())
                }
                sync()
                self.model.schedulePreviewRefresh()
            }
            button.target = target
            button.action = #selector(ActionProxy.fire(_:))

            inheritButton = button
            row.addArrangedSubview(button)
        }

        for margin in BorderMargin.allCases {
            let button = NSButton(checkboxWithTitle: margin.label, target: nil, action: nil)
            button.font = NSFont.systemFont(ofSize: 10.5)

            let target = proxy { [weak self] sender in
                guard let self, let button = sender as? NSButton else { return }
                var value = current() ?? fallback()
                let bit = MarginSet(margin)
                if button.state == .on { value.formUnion(bit) } else { value.subtract(bit) }
                change(value)
                sync()
                self.model.schedulePreviewRefresh()
            }
            button.target = target
            button.action = #selector(ActionProxy.fire(_:))

            marginButtons.append((margin, button))
            row.addArrangedSubview(button)
        }

        sync()
    }

    private func rebuildPreviewPopup() {
        previewEntries = [PreviewMode.composite] + model.plates.map { PreviewMode.plate($0.key) }

        previewPopup.removeAllItems()
        previewPopup.addItem(withTitle: "Composite proof")
        for plate in model.plates {
            previewPopup.addItem(withTitle: "Plate — \(model.resolvedName(for: plate))")
        }

        selectPreviewPopup()
    }

    private func rebuildStrip() {
        for subview in plateStrip.arrangedSubviews {
            plateStrip.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let compositeButton = NSButton(title: "Composite", target: nil, action: nil)
        compositeButton.bezelStyle = .regularSquare
        compositeButton.font = NSFont.systemFont(ofSize: 9)
        compositeButton.contentTintColor = model.previewMode.isComposite ? .controlAccentColor : .secondaryLabelColor
        compositeButton.translatesAutoresizingMaskIntoConstraints = false
        if let image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Composite") {
            compositeButton.image = image
            compositeButton.imagePosition = .imageAbove
        }

        let compositeTarget = proxy { _ in
            self.model.previewMode = .composite
            self.model.schedulePreviewRefresh()
            self.rebuildStrip()
        }
        compositeButton.target = compositeTarget
        compositeButton.action = #selector(ActionProxy.fire(_:))

        plateStrip.addArrangedSubview(compositeButton)
        compositeButton.widthAnchor.constraint(equalToConstant: 96).isActive = true
        compositeButton.heightAnchor.constraint(equalToConstant: 88).isActive = true

        for plate in model.plates {
            let button = NSButton(title: model.resolvedName(for: plate), target: nil, action: nil)
            button.bezelStyle = .regularSquare
            button.imagePosition = .imageAbove
            button.imageScaling = .scaleProportionallyUpOrDown
            button.image = model.thumbnails[plate.key]
            button.font = NSFont.systemFont(ofSize: 9)
            button.contentTintColor = model.previewMode == .plate(plate.key)
                ? .controlAccentColor
                : .secondaryLabelColor
            button.translatesAutoresizingMaskIntoConstraints = false

            let plateKey = plate.key
            let target = proxy { _ in
                self.model.previewMode = .plate(plateKey)
                self.model.schedulePreviewRefresh()
                self.rebuildStrip()
            }
            button.target = target
            button.action = #selector(ActionProxy.fire(_:))

            plateStrip.addArrangedSubview(button)
            button.widthAnchor.constraint(equalToConstant: 96).isActive = true
            button.heightAnchor.constraint(equalToConstant: 88).isActive = true
        }

        layoutStrip()
        selectPreviewPopup()
    }

    private func layoutStrip() {
        let fitting = plateStrip.fittingSize
        let width = max(fitting.width, stripScroll.contentSize.width)
        plateStrip.frame = NSRect(x: 0, y: 0, width: width, height: max(96, fitting.height))
    }

    private func selectPreviewPopup() {
        let index = previewEntries.firstIndex(of: model.previewMode) ?? 0
        if index >= 0, index < previewPopup.numberOfItems {
            previewPopup.selectItem(at: index)
        }
    }

    private func layoutPreview() {
        // Setting the document frame and reflecting the scrollers can retrigger
        // tile(), so a second pass while this one is running is dropped.
        guard !isLayingOutPreview else { return }
        isLayingOutPreview = true
        defer { isLayingOutPreview = false }

        let padding: CGFloat = 28
        let clipSize = previewScroll.contentSize

        // The point on the picture that sits under the centre of the visible
        // area, recorded as a fraction of the IMAGE rather than of the document.
        // The document grows by its padding as the window grows, so a document
        // fraction would map to a slightly different pixel on a resize — that
        // was the inconsistency. A point on the picture stays the same point.
        let oldOrigin = previewScroll.contentView.bounds.origin
        let oldImageFrame = previewImageView.frame
        var focusX = 0.5
        var focusY = 0.5
        if model.preview != nil, oldImageFrame.width > 1, oldImageFrame.height > 1 {
            let rawX = (oldOrigin.x + clipSize.width / 2 - oldImageFrame.minX) / oldImageFrame.width
            let rawY = (oldOrigin.y + clipSize.height / 2 - oldImageFrame.minY) / oldImageFrame.height
            focusX = min(max(rawX, 0), 1)
            focusY = min(max(rawY, 0), 1)
        }

        guard let preview = model.preview else {
            previewImageView.image = nil
            previewImageView.layer?.shadowOpacity = 0
            previewImageView.frame = .zero
            updateVisualOverlay()
            previewContainer.frame = NSRect(origin: .zero, size: clipSize)
            previewScroll.contentView.scroll(to: .zero)
            previewScroll.reflectScrolledClipView(previewScroll.contentView)
            return
        }

        let width = preview.size.width
        let height = preview.size.height

        previewImageView.image = preview
        previewImageView.layer?.shadowOpacity = 0.22

        let docWidth = max(clipSize.width, width + padding * 2)
        let docHeight = max(clipSize.height, height + padding * 2)

        previewContainer.frame = NSRect(x: 0, y: 0, width: docWidth, height: docHeight)

        let newImageFrame = NSRect(x: (docWidth - width) / 2,
                                   y: (docHeight - height) / 2,
                                   width: width,
                                   height: height)
        previewImageView.frame = newImageFrame
        updateVisualOverlay()

        // Put that same point on the picture back under the centre of the clip,
        // clamped to what can be scrolled.
        let maxX = max(0, docWidth - clipSize.width)
        let maxY = max(0, docHeight - clipSize.height)
        let originX = min(max(0, newImageFrame.minX + focusX * newImageFrame.width - clipSize.width / 2), maxX)
        let originY = min(max(0, newImageFrame.minY + focusY * newImageFrame.height - clipSize.height / 2), maxY)

        previewScroll.contentView.scroll(to: NSPoint(x: originX, y: originY))
        previewScroll.reflectScrolledClipView(previewScroll.contentView)
        layoutRulers()
    }

    // MARK: - Preferences

    /// Restores settings, collapsed sections, zoom and profile paths, then
    /// re-separates so the window opens on a usable proof.
    private func applyPreferences() {
        // Settings were loaded in build() before the panels were created.
        // Settings sections start collapsed. A saved state wins, so a section you
        // expanded stays open next launch.
        for (identifier, view) in sections {
            view.isCollapsed = preferences.collapsedSections[identifier] ?? true
        }

        zoom = min(max(preferences.zoom, 0.1), 8.0)
        model.setPreviewZoom(zoom)
        zoomLabel.stringValue = "\(Int(zoom * 100))%"

        // Profiles are reopened from their paths: settings alone would not
        // rebuild the cached ICC transform.
        if let path = preferences.outputProfilePath,
           FileManager.default.fileExists(atPath: path) {
            model.loadOutputProfile(URL(fileURLWithPath: path))
        }

        if let path = preferences.sourceProfilePath,
           FileManager.default.fileExists(atPath: path) {
            model.loadSourceProfile(URL(fileURLWithPath: path))
        }

        if let path = preferences.imagePath,
           FileManager.default.fileExists(atPath: path) {
            model.loadImage(URL(fileURLWithPath: path))
        }

        layoutPreview()
    }

    /// Snapshots live state into `preferences`; does not write to disk.
    private func capturePreferences() {
        preferences.settings = model.settings
        preferences.zoom = zoom
        preferences.dimensionUnit = dimensionUnit.rawValue
        preferences.rulersVisible = showRulers
        preferences.sourceProfilePath = model.sourceURL?.path
        preferences.outputProfilePath = model.outputURL?.path
        preferences.imagePath = model.imageURL?.path

        for (identifier, view) in sections {
            preferences.collapsedSections[identifier] = view.isCollapsed
        }
    }

    /// Debounced write: settings change on every slider tick, so saving is
    /// coalesced rather than hitting the disk per tick.
    private func schedulePreferencesSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.capturePreferences()
            PreferencesStore.save(self.preferences)
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Called on quit so the last edits are not lost.
    @objc func collapseAllSections() {
        for view in sections.values { view.isCollapsed = true }
        lastPlateSignature = ""
        refreshAll()
    }

    @objc func expandAllSections() {
        for view in sections.values { view.isCollapsed = false }
        lastPlateSignature = ""
        refreshAll()
    }

    /// Prints what the settings panel actually laid out, for diagnosing a blank
    /// panel. Run the app from Terminal to read the output.
    @objc func printLayoutDiagnostics() {
        print("---- Plate Splitter layout ----")
        print("window content: \(view.frame)")

        let registered = sections.count
        print("registered sections: \(registered)")
        if registered == 0 {
            print("  !! no sections registered: buildLeftPanel may not have run")
        }

        var totalHeight: CGFloat = 0
        for (key, section) in sections.sorted(by: { $0.key < $1.key }) {
            let fitting = section.fittingSize
            totalHeight += fitting.height
            print("  \(key): frame \(section.frame) fitting \(fitting) "
                  + "collapsed \(section.isCollapsed) hidden \(section.isHidden)")
        }
        print("sum of section heights: \(totalHeight)")

        for subview in view.subviews {
            print("top-level subview: \(type(of: subview)) frame \(subview.frame)")
            for child in subview.subviews {
                print("  child: \(type(of: child)) frame \(child.frame) "
                      + "scroll \(child is NSScrollView)")
            }
        }
        print("-------------------------------")
    }

    @objc func persistPreferences() {
        saveWork?.cancel()
        capturePreferences()
        PreferencesStore.save(preferences)
    }

    @objc func savePreferencesNow() {
        persistPreferences()

        // Saving preferences also offers to keep the current settings as a named
        // preset. The prompt can be cancelled without losing the save above.
        savePresetPrompt()
    }

    @objc func revealPreferences() {
        PreferencesStore.revealInFinder()
    }

    @objc func resetPreferences() {
        let alert = NSAlert()
        alert.messageText = "Reset preferences"
        alert.informativeText = "Delete the saved settings and start from defaults on the next launch? The current session keeps its settings until you quit."
        alert.addButton(withTitle: "Reset")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        PreferencesStore.reset()
        preferences = AppPreferences()
        model.status = "Preferences reset; defaults apply on the next launch."
        refreshAll()
    }

    // MARK: - Section order

    /// Builds one section. Used by the ordered panel and by a reorder rebuild.
    private func viewForSection(_ id: SettingsSectionID) -> NSView {
        switch id {
        case .files: return buildFileSection()
        case .separation: return buildSeparationSection()
        case .processSplits: return buildProcessSplitSection()
        case .inks: return buildInkSection()
        case .naming: return buildNamingSection()
        case .page: return buildPageSection()
        case .borders: return buildBorderSection()
        case .borderText: return buildCaptionSection()
        case .marks: return buildMarkSection()
        case .wedge: return buildWedgeSection()
        case .export: return buildExportSection()
        }
    }

    @objc func reorderSections() {
        guard let chosen = SectionOrderEditor.run(current: sectionOrder) else { return }

        // Remember how the current views look before they are discarded.
        for (identifier, view) in sections {
            preferences.collapsedSections[identifier] = view.isCollapsed
        }
        preferences.sectionOrder = chosen.map { $0.rawValue }
        schedulePreferencesSave()

        sectionOrder = chosen
        rebuildLeftPanel()
    }

    /// Replaces the left panel's content with the sections in `sectionOrder`.
    private func rebuildLeftPanel() {
        guard let content = leftContentStack else { return }

        sections.removeAll()
        curveEditors.removeAll()

        for subview in content.arrangedSubviews {
            content.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        for id in sectionOrder {
            fullWidth(viewForSection(id), in: content)
        }

        for (identifier, view) in sections {
            if let collapsed = preferences.collapsedSections[identifier] {
                view.isCollapsed = collapsed
            }
        }

        model.refreshPreview()
    }

    // MARK: - Visual editing

        private func wireVisualEditing() {
        visualEditOverlay.onEdit = { [weak self] handle, dx, dy, alternate in
            self?.applyVisualEdit(handle, dx: dx, dy: dy, alternate: alternate)
        }

        // No page render while the pointer moves. The overlay offsets the handle
        // live over frozen geometry; the proof is rendered once, on release.
        visualEditOverlay.onDragBegan = { [weak self] in
            self?.isVisualDragging = true
        }
        visualEditOverlay.onDragEnded = { [weak self] in
            guard let self else { return }
            self.isVisualDragging = false
            self.model.refreshPreviewNow()
        }
    }

    /// Places the overlay on the proof page and keeps its millimetre geometry in
    /// step with the layout. Composite mode only.
    private func updateVisualOverlay() {
        let editable = model.settings.visualEditEnabled
            && model.previewMode.isComposite
            && model.preview != nil
        visualEditOverlay.isHidden = !editable

        guard editable, let plate = model.plates.first else {
            visualEditOverlay.geometry = nil
            return
        }

        visualEditOverlay.frame = previewImageView.frame

        let proof = model.settings.proofSettings(band: model.sharedBandMM())
        visualEditOverlay.geometry = VisualGeometry.page(
            settings: proof,
            imageWidthPixels: Double(plate.width),
            imageHeightPixels: Double(plate.height),
            dpi: model.settings.outputDPI)
        visualEditOverlay.needsDisplay = true
    }

    /// Writes a drag or nudge into the global settings, so every plate that
    /// inherits the setting follows. Values are clamped to the slider ranges.
    private func applyVisualEdit(_ handle: VisualHandle,
                                 dx: Double, dy: Double, alternate: Bool) {
        var s = model.settings

        switch handle {
        case .frame(let edge):
            if alternate {
                var m = s.border.marginMM
                switch edge {
                case .top: m -= dy
                case .bottom: m += dy
                case .left: m -= dx
                case .right: m += dx
                }
                s.border.marginMM = min(max(m, 2), 60)
            } else {
                var b = s.border.bleedMM
                switch edge {
                case .top: b -= dy
                case .bottom: b += dy
                case .left: b -= dx
                case .right: b += dx
                }
                s.border.bleedMM = min(max(b, -25), 25)
            }

        case .caption(let margin):
            var off = s.caption.offsetMM
            var inset = s.caption.insetMM
            switch margin {
            case .bottom: off -= dy
            case .top: off += dy
            case .left: off += dx
            case .right: off -= dx
            }
            if margin == .top || margin == .bottom {
                inset += dx
            } else {
                inset += dy
            }
            s.caption.offsetMM = min(max(off, -10), 40)
            s.caption.insetMM = min(max(inset, 0), 40)

        case .wedge(let margin):
            var t = s.wedge.thicknessMM
            var sw = s.wedge.swatchMM
            switch margin {
            case .bottom: t -= dy; sw += dx
            case .top: t += dy; sw += dx
            case .left: t += dx; sw += dy
            case .right: t -= dx; sw += dy
            }
            s.wedge.thicknessMM = min(max(t, 1), 20)
            s.wedge.swatchMM = min(max(sw, 1), 20)

        case .mark(let index):
            // Corner direction: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right
            let dirs: [(Double, Double)] = [(-1, -1), (1, -1), (-1, 1), (1, 1)]
            let d = dirs[min(max(index, 0), 3)]
            let delta = (dx * d.0 + dy * d.1) / 2
            s.marks.offsetMM = min(max(s.marks.offsetMM + delta, 0), 25)
        }

        model.settings = s
        // Mid-drag the overlay moves the handle itself; the page is rendered
        // once, when the drag ends.
        if !isVisualDragging {
            model.settingsChanged(affectsSeparation: false)
        }
        schedulePreferencesSave()
    }

    // MARK: - Zoom presets

    /// Turning on "Edit on proof" while a plate is showing switches the proof to
    /// the composite: the overlay exists only there, so the checkbox would
    /// otherwise look enabled and do nothing.
    private func visualEditingToggled() {
        if model.settings.visualEditEnabled, !model.previewMode.isComposite {
            model.previewMode = .composite
            rebuildStrip()
        }
        model.schedulePreviewRefresh()
    }

    private func applyZoom(_ value: Double) {
        let clamped = min(max(value, 0.1), 8.0)
        zoom = clamped
        zoomSlider?.doubleValue = clamped
        zoomLabel.stringValue = "\(Int((clamped * 100).rounded()))%"
        model.setPreviewZoom(clamped)
        layoutPreview()
    }

    /// Scroll-area size the proof is fitted into, less layoutPreview's padding.
    private var zoomAreaSize: CGSize {
        let clip = previewScroll.contentSize
        return CGSize(width: max(1, clip.width - 56), height: max(1, clip.height - 56))
    }

    /// Proof size at zoom 1 — the page fitted into 1500 points. The preview is
    /// linear in zoom, so dividing its current size by the current zoom gives
    /// the reference size without asking the model to re-render.
    private var referencePreviewSize: CGSize? {
        guard let preview = model.preview, model.previewZoom > 0.0001 else { return nil }
        return CGSize(width: preview.size.width / CGFloat(model.previewZoom),
                      height: preview.size.height / CGFloat(model.previewZoom))
    }

    /// Fits the whole page inside the window.
    func zoomToFitPage() {
        guard let reference = referencePreviewSize else { return }
        let area = zoomAreaSize
        let factor = min(area.width / reference.width, area.height / reference.height)
        applyZoom(Double(factor))
    }

    /// Fills the window with the page, cropping the edges that overflow.
    func zoomToFillWindow() {
        guard let reference = referencePreviewSize else { return }
        let area = zoomAreaSize
        let factor = max(area.width / reference.width, area.height / reference.height)
        applyZoom(Double(factor))
    }

    /// 100%: one page pixel per screen point.
    func zoomToActualSize() {
        guard let reference = model.previewPageReference() else { return }
        applyZoom(reference.pagePixels / reference.referencePixels)
    }

    // MARK: - Units and rulers

    private func setDimensionUnit(_ unit: DimensionUnit) {
        dimensionUnit = unit
        unitPopup.selectItem(at: unit.rawValue)
        horizontalRuler.unit = unit
        verticalRuler.unit = unit

        // The number fields read the unit when they are created, so the panel
        // is rebuilt to show the new one.
        rebuildLeftPanel()
        schedulePreferencesSave()
    }

    /// Places the rulers along the proof and tells them where the page's leading
    /// edge is, so the ticks line up with the artwork. Called from layoutPreview
    /// once the image frame is set.
    private func applyRulerVisibility() {
        horizontalRuler.isHidden = !showRulers
        verticalRuler.isHidden = !showRulers
        horizontalRuler.needsDisplay = true
        verticalRuler.needsDisplay = true
    }

    @objc func toggleRulers() {
        showRulers.toggle()
        preferences.rulersVisible = showRulers
        rulersMenuItem?.title = showRulers ? "Hide Rulers" : "Show Rulers"
        rulersMenuItem?.state = showRulers ? .on : .off
        applyRulerVisibility()
        schedulePreferencesSave()
    }

        private func layoutRulers() {
        guard let first = model.plates.first else {
            horizontalRuler.metrics = nil
            verticalRuler.metrics = nil
            return
        }

        let imageFrame = previewImageView.frame
        let proof = model.settings.proofSettings(band: model.sharedBandMM())

        // Width and height separately. Using the longer side for both — which is
        // what pageMaxMM returns — gave the vertical ruler the horizontal
        // ruler's length and the wrong points-per-millimetre on any non-square
        // page.
        let pagePixelsPerMM = max(1.0, model.settings.outputDPI / 25.4)
        let pageW: Double
        let pageH: Double
        switch proof.page.mode {
        case .fixed:
            pageW = proof.page.effectiveWidthMM
            pageH = proof.page.effectiveHeightMM
        case .auto:
            let band = BorderLayout.requiredMarginMM(proof)
            pageW = Double(first.width) / pagePixelsPerMM + 2 * band
            pageH = Double(first.height) / pagePixelsPerMM + 2 * band
        }

        // The proof image is the page, so its width over the page width in
        // millimetres is the scale on both axes.
        let pointsPerMM = pageW > 0 ? imageFrame.width / CGFloat(pageW) : 0

        // The rulers sit over the scroll view, not inside it, so the page's
        // edge on screen is its place in the document less what has been
        // scrolled. The scroll view is unflipped — y runs upward — while
        // ProofRulerView is flipped, hence the vertical measurement from the
        // top of the clip.
        let clip = previewScroll.contentView.bounds
        let pageLeft = imageFrame.minX - clip.minX
        let pageTop = clip.maxY - imageFrame.maxY

        horizontalRuler.metrics = RulerMetrics(pageStart: pageLeft,
                                               pointsPerMM: pointsPerMM,
                                               pageLengthMM: CGFloat(pageW))
        verticalRuler.metrics = RulerMetrics(pageStart: pageTop,
                                             pointsPerMM: pointsPerMM,
                                             pageLengthMM: CGFloat(pageH))

        applyRulerVisibility()
    }

    // MARK: - Presets

    private func rebuildPresetPopup() {
        presetPopup.removeAllItems()
        for preset in presets {
            presetPopup.addItem(withTitle: preset.name)
        }
        presetPopup.addItem(withTitle: "Save as Preset…")
        presetPopup.selectItem(at: 0)
    }

    private func presetPopupSelected(_ index: Int) {
        guard index >= 0 else { return }
        if index >= presets.count {
            savePresetPrompt()
            return
        }
        applyPreset(at: index)
    }

    private func applyPreset(at index: Int) {
        guard index >= 0, index < presets.count else { return }
        let preset = presets[index]

        model.settings = preset.settings

        // The panel was built from the old settings, and its controls hold the
        // values they were created with. Rebuild it so every control reads the
        // applied values.
        syncModePopup()
        rebuildLeftPanel()

        model.status = "Applied preset “\(preset.name)”."
        model.separate()
        rebuildPresetPopup()
        presetPopup.selectItem(at: index)
        refreshAll()
    }

    private func savePresetPrompt() {
        let suggestion = PresetStore.nextAvailableName(existing: presets)
        guard let name = promptPresetName(defaultName: suggestion) else {
            refreshAll()
            return
        }

        let snapshot = model.settings
        if let existing = presets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            presets[existing].settings = snapshot
            presets[existing].savedAt = Date()
            model.status = "Preset “\(presets[existing].name)” updated."
        } else {
            presets.append(SettingsPreset(name: name, settings: snapshot))
            model.status = "Preset “\(name)” saved."
        }

        PresetStore.save(presets)
        rebuildPresetPopup()
        if let saved = presets.firstIndex(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            presetPopup.selectItem(at: saved)
        }
        refreshAll()
    }

    /// Small modal asking for a preset name. Returns nil when cancelled, and
    /// falls back to the suggestion when the field is left empty.
    private func promptPresetName(defaultName: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Save Preset"
        alert.informativeText = "Name this preset. The current settings are stored under it; an existing name of the same spelling is updated."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? defaultName : trimmed
    }

    // MARK: - Actions (internal: the menu in main.swift targets these)

    @objc func openImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .tiff, .png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the image to separate"
        if panel.runModal() == .OK, let url = panel.url { model.loadImage(url) }
    }

    @objc func openSourceProfile() {
        let panel = NSOpenPanel()
        let types = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        panel.allowsMultipleSelection = false
        panel.message = "Choose the ICC profile the image is already in"
        if panel.runModal() == .OK, let url = panel.url { model.loadSourceProfile(url) }
    }

    @objc func openOutputProfile() {
        let panel = NSOpenPanel()
        let types = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        panel.allowsMultipleSelection = false
        panel.message = "Choose the multi-channel output profile"
        if panel.runModal() == .OK, let url = panel.url { model.loadOutputProfile(url) }
    }

    @objc func clearSourceProfile() {
        model.clearSourceProfile()
    }

    @objc func runSeparate() {
        model.separate()
    }

    @objc func exportPlates() {
        model.exportPlates()
    }

    @objc func addInk() {
        model.addInk()
        scheduleInkListRebuild()
        syncModePopup()
    }

    @objc func applyOGV() {
        model.applyOGVPreset()
        scheduleInkListRebuild()
        syncModePopup()
    }

    @objc func inksFromProfile() {
        model.addInkFromProfile()
        scheduleInkListRebuild()
        syncModePopup()
    }
}
