//
//  main.swift — Plate Splitter
//
//  Entry point and menus. Must be named main.swift: the launch calls at the
//  bottom are top-level code, which is only legal in this file.
//
//  Sources/PlateSplitter/
//    Models.swift      settings, ink definitions, ICC parsing, Plate
//    Separation.swift  CMYKOGV/N engine, Gray 2.2 encoding, composite, renderer
//    JobModel.swift    job state, separation, composite, multi-DPI export
//    UI.swift          AppKit interface
//    main.swift        this file
//

import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var controller: MainController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = MainController()
        controller.build()

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1340, height: 880),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Plate Splitter"
        window.minSize = NSSize(width: 1200, height: 780)
        window.contentView = controller.view
        window.center()
        window.makeKeyAndOrderFront(nil)

        buildMenu()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Saves the session before exit, so a pending debounced write is not lost.
    func applicationWillTerminate(_ notification: Notification) {
        controller?.persistPreferences()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Plate Splitter", action: nil, keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Plate Splitter",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Plate Splitter",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        mainMenu.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")

        // Explicit targets: MainController is not in the responder chain,
        // so a nil target would leave these items permanently disabled.
        let openImageItem = fileMenu.addItem(withTitle: "Open Image…",
                                            action: #selector(MainController.openImage),
                                            keyEquivalent: "o")
        openImageItem.target = controller

        let openSourceItem = fileMenu.addItem(withTitle: "Open Source ICC Profile…",
                                              action: #selector(MainController.openSourceProfile),
                                              keyEquivalent: "i")
        openSourceItem.target = controller

        let openOutputItem = fileMenu.addItem(withTitle: "Open Output ICC Profile…",
                                              action: #selector(MainController.openOutputProfile),
                                              keyEquivalent: "O")
        openOutputItem.target = controller

        fileMenu.addItem(.separator())

        let separateItem = fileMenu.addItem(withTitle: "Separate",
                                            action: #selector(MainController.runSeparate),
                                            keyEquivalent: "r")
        separateItem.target = controller

        let exportItem = fileMenu.addItem(withTitle: "Export Plates…",
                                          action: #selector(MainController.exportPlates),
                                          keyEquivalent: "e")
        exportItem.target = controller

        fileItem.submenu = fileMenu

        let preferencesItem = NSMenuItem()
        mainMenu.addItem(preferencesItem)
        let preferencesMenu = NSMenu(title: "Preferences")

        let savePrefs = preferencesMenu.addItem(withTitle: "Save Preferences Now",
                                               action: #selector(MainController.savePreferencesNow),
                                               keyEquivalent: "s")
        savePrefs.target = controller

        let revealPrefs = preferencesMenu.addItem(withTitle: "Reveal Preferences File",
                                                  action: #selector(MainController.revealPreferences),
                                                  keyEquivalent: "")
        revealPrefs.target = controller

        preferencesMenu.addItem(.separator())

        let resetPrefs = preferencesMenu.addItem(withTitle: "Reset Preferences…",
                                                 action: #selector(MainController.resetPreferences),
                                                 keyEquivalent: "")
        resetPrefs.target = controller

        preferencesItem.submenu = preferencesMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")

        let expandItem = viewMenu.addItem(withTitle: "Expand All Sections",
                                          action: #selector(MainController.expandAllSections),
                                          keyEquivalent: "e")
        expandItem.keyEquivalentModifierMask = [.command, .option]
        expandItem.target = controller

        let diagnosticsItem = viewMenu.addItem(withTitle: "Print Layout Diagnostics",
                                               action: #selector(MainController.printLayoutDiagnostics),
                                               keyEquivalent: "")
        diagnosticsItem.target = controller

        let collapseItem = viewMenu.addItem(withTitle: "Collapse All Sections",
                                            action: #selector(MainController.collapseAllSections),
                                            keyEquivalent: "e")
        collapseItem.keyEquivalentModifierMask = [.command, .shift]
        collapseItem.target = controller

        let reorderItem = viewMenu.addItem(withTitle: "Reorder Sections…",
                                               action: #selector(MainController.reorderSections),
                                               keyEquivalent: "")
        reorderItem.target = controller

        let rulersItem = viewMenu.addItem(withTitle: "Hide Rulers",
                                          action: #selector(MainController.toggleRulers),
                                          keyEquivalent: "r")
        rulersItem.keyEquivalentModifierMask = [.command, .option]
        rulersItem.target = controller
        rulersItem.state = .on
        controller.rulersMenuItem = rulersItem

        viewItem.submenu = viewMenu

        NSApp.mainMenu = mainMenu
    }
}

// MARK: - Launch

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
