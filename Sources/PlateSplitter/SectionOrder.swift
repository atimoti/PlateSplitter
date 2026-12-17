//
//  SectionOrder.swift — Plate Splitter
//
//  Order of the settings sections in the left panel, and the small window that
//  edits it.
//
//  The order lives in AppPreferences.sectionOrder as raw-value strings, so a
//  section added in a later version still appears — at the end — instead of
//  vanishing. View ▸ Reorder Sections… opens a list of just the section names;
//  dragging one changes the order, OK applies it, Cancel leaves the panel as it
//  was.
//
//  The titles here must match the titles passed to `section(_:)` in UI.swift
//  exactly: SectionView derives its collapse-state key from the title, so a
//  mismatch would forget that section's folded state.
//

import AppKit
import Foundation

// MARK: - Identities

enum SettingsSectionID: String, CaseIterable {
    case files
    case separation
    case processSplits
    case inks
    case naming
    case page
    case borders
    case borderText
    case marks
    case wedge
    case export

    /// Title exactly as the section header shows it. Declaration order is the
    /// default panel order.
    var title: String {
        switch self {
        case .files: return "Files"
        case .separation: return "Separation"
        case .processSplits: return "Process splits"
        case .inks: return "Plates and Inks"
        case .naming: return "Plate naming"
        case .page: return "Page"
        case .borders: return "Borders"
        case .borderText: return "Border text"
        case .marks: return "Registration marks"
        case .wedge: return "Calibration wedge"
        case .export: return "Export"
        }
    }
}

// MARK: - Stored order

enum SettingsSectionOrder {

    static let defaultOrder: [SettingsSectionID] = SettingsSectionID.allCases

    /// Stored order, cleaned: unknown names dropped, duplicates dropped, and
    /// anything missing appended in default order — so a section added in a
    /// later version appears at the end rather than disappearing from the panel.
    static func normalized(_ stored: [String]?) -> [SettingsSectionID] {
        guard let stored else { return defaultOrder }

        var result: [SettingsSectionID] = []
        for raw in stored {
            if let id = SettingsSectionID(rawValue: raw), !result.contains(id) {
                result.append(id)
            }
        }
        for id in defaultOrder where !result.contains(id) {
            result.append(id)
        }
        return result
    }
}

// MARK: - Editor window

/// The reorder window: a list of section names that can be dragged into a new
/// order, with OK and Cancel.
final class SectionOrderEditor: NSObject, NSTableViewDataSource, NSTableViewDelegate {

    private var order: [SettingsSectionID]
    private weak var table: NSTableView?

    private init(order: [SettingsSectionID]) {
        self.order = order
        super.init()
    }

    /// Runs the window modally and returns the new order, or nil on Cancel.
    static func run(current: [SettingsSectionID]) -> [SettingsSectionID]? {
        SectionOrderEditor(order: current).present()
    }

    // MARK: window

    private func present() -> [SettingsSectionID]? {
        let width: CGFloat = 280
        let height: CGFloat = 440

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                            styleMask: [.titled],
                            backing: .buffered,
                            defer: false)
        panel.title = "Reorder Sections"
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        panel.contentView = content

        let hint = NSTextField(labelWithString: "Drag a section to move it. OK applies the new order to the left panel.")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        hint.frame = NSRect(x: 14, y: height - 48, width: width - 28, height: 34)
        content.addSubview(hint)

        let scroll = NSScrollView(frame: NSRect(x: 14, y: 52, width: width - 28, height: height - 104))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true

        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))
        column.width = scroll.contentSize.width - 4
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.string])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        scroll.documentView = table
        content.addSubview(scroll)

        self.table = table
        table.reloadData()
        table.sizeToFit()
        table.frame.size.width = scroll.contentSize.width

        let ok = NSButton(title: "OK", target: self, action: #selector(confirm))
        ok.bezelStyle = .rounded
        ok.keyEquivalent = "\r"
        ok.frame = NSRect(x: width - 14 - 80, y: 14, width: 80, height: 28)
        content.addSubview(ok)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEdit))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: width - 14 - 80 - 10 - 80, y: 14, width: 80, height: 28)
        content.addSubview(cancel)

        panel.center()
        let response = NSApp.runModal(for: panel)
        panel.orderOut(nil)

        return response == .OK ? order : nil
    }

    @objc private func confirm() {
        NSApp.stopModal(withCode: .OK)
    }

    @objc private func cancelEdit() {
        NSApp.stopModal(withCode: .cancel)
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int {
        order.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("SectionOrderCell")

        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let fresh = NSTableCellView()
            fresh.identifier = identifier

            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            fresh.addSubview(field)
            fresh.textField = field

            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: fresh.leadingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: fresh.trailingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: fresh.centerYAnchor)
            ])

            cell = fresh
        }

        cell.textField?.stringValue = order[row].title
        return cell
    }

    // MARK: drag

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: .string)
        return item
    }

    func tableView(_ tableView: NSTableView,
                   validateDrop info: NSDraggingInfo,
                   proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        dropOperation == .above ? .move : []
    }

    func tableView(_ tableView: NSTableView,
                   acceptDrop info: NSDraggingInfo,
                   row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {

        guard let raw = info.draggingPasteboard.pasteboardItems?.first?.string(forType: .string),
              let source = Int(raw),
              source >= 0, source < order.count else { return false }

        var destination = row
        if source < destination { destination -= 1 }

        let moved = order.remove(at: source)
        destination = min(max(destination, 0), order.count)
        order.insert(moved, at: destination)

        tableView.reloadData()
        return true
    }
}
