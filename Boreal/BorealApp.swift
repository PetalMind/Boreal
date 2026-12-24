//
//  BorealApp.swift
//  Boreal
//
//  Created by Dominik on 24/08/2026.
//

import AppKit
import SwiftUI

@main
struct BorealApp: App {
    @State private var store: BorealStore
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system.rawValue
    @AppStorage(LibraryCoverSize.storageKey) private var coverSize = LibraryCoverSize.standard

    init() {
        do {
            if UserDefaults.standard.string(forKey: ApplicationDataLocation.pendingPathKey) != nil,
               let bundleID = Bundle.main.bundleIdentifier,
               NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains(where: {
                   $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
               }) {
                throw ApplicationDataLocation.LocationError(message: "Close other Boreal windows before moving application data.")
            }
            try Self.prepareDataLocation()
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Boreal data location is unavailable")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .critical
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Choose a New Data Location…"))
            if UserDefaults.standard.string(forKey: ApplicationDataLocation.pendingPathKey) != nil {
                alert.addButton(withTitle: String(localized: "Cancel Location Change"))
            }

            switch alert.runModal() {
            case .alertSecondButtonReturn:
                let panel = NSOpenPanel()
                panel.title = String(localized: "Choose a New Data Location…")
                panel.message = String(localized: "Choose a folder where Boreal can store its data.")
                panel.prompt = String(localized: "Use This Folder")
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                guard panel.runModal() == .OK, let parent = panel.url else { exit(EXIT_FAILURE) }
                do {
                    try ApplicationDataLocation.schedule(parent: parent)
                    try Self.prepareDataLocation()
                } catch {
                    alert.informativeText = error.localizedDescription
                    _ = alert.runModal()
                    exit(EXIT_FAILURE)
                }
            case .alertThirdButtonReturn where UserDefaults.standard.string(forKey: ApplicationDataLocation.pendingPathKey) != nil:
                ApplicationDataLocation.cancel()
                do { try Self.prepareDataLocation() }
                catch {
                    alert.informativeText = error.localizedDescription
                    _ = alert.runModal()
                    exit(EXIT_FAILURE)
                }
            default:
                exit(EXIT_FAILURE)
            }
        }
        _store = State(initialValue: BorealStore())
    }

    /// Moving the data can take minutes. The copy runs in the background while
    /// a small window shows that the app is working.
    private static func prepareDataLocation() throws {
        guard UserDefaults.standard.string(forKey: ApplicationDataLocation.pendingPathKey) != nil else {
            return try ApplicationDataLocation.prepare()
        }
        let label = NSTextField(labelWithString: String(localized: "Moving Boreal data. Don’t disconnect the disk…"))
        let indicator = NSProgressIndicator()
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        let stack = NSStackView(views: [label, indicator])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Boreal"
        window.contentView = stack
        window.center()

        let operation = DataLocationOperation()
        Thread.detachNewThread { operation.run() }
        let session = NSApplication.shared.beginModalSession(for: window)
        while operation.result == nil {
            _ = NSApplication.shared.runModalSession(session)
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        NSApplication.shared.endModalSession(session)
        window.close()
        try operation.result?.get()
    }

    private var selectedLocale: Locale {
        let language = AppLanguage(rawValue: appLanguage) ?? .system
        return language.locale ?? .current
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(store)
                .environment(\.locale, selectedLocale)
                .task {
                    DiscordPresence.shared.start()
                    ControllerManager.shared.start()
                    await store.runAutomaticCompatibilityUpdateCheck()
                    await store.runAutomaticGameDiscovery()
                    await store.runAutomaticLibraryRefreshLoop()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    DiscordPresence.shared.shutdown()
                    ControllerManager.shared.shutdown()
                    store.prepareForTermination()
                }
        }
        .defaultSize(width: 1040, height: 680)
        .commands {
            CommandGroup(after: .newItem) {
                Button(.Library.installWindowsApp) {
                    NotificationCenter.default.post(name: .installWindowsApp, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Button(.Library.refreshLibrary) {
                    NotificationCenter.default.post(name: .refreshLibrary, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button(.Library.findInLibrary) {
                    NotificationCenter.default.post(name: .findInLibrary, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            SidebarCommands()
            // Extends the system View menu instead of adding a second one.
            CommandGroup(before: .toolbar) {
                Button(.Library.showAsGrid) { NotificationCenter.default.post(name: .showLibraryGrid, object: nil) }
                    .keyboardShortcut("1", modifiers: .command)
                Button(.Library.showAsList) { NotificationCenter.default.post(name: .showLibraryList, object: nil) }
                    .keyboardShortcut("2", modifiers: .command)
                Divider()
                Button("Larger Covers") { coverSize = LibraryCoverSize.clamped(coverSize + LibraryCoverSize.step) }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(coverSize >= LibraryCoverSize.range.upperBound)
                Button("Smaller Covers") { coverSize = LibraryCoverSize.clamped(coverSize - LibraryCoverSize.step) }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(coverSize <= LibraryCoverSize.range.lowerBound)
                Divider()
                Button("Toggle Game Overlay") { GameOverlayController.shared.toggleVisibility() }
                    .keyboardShortcut("o", modifiers: [.command, .option])
                Button("Cycle Overlay Information Level") { GameOverlayController.shared.cycleDetailLevel() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Menu("Overlay Information Level") {
                    Button("Minimal") { GameOverlayController.shared.setDetailLevel(.minimal) }
                        .keyboardShortcut("1", modifiers: [.command, .option])
                    Button("Standard") { GameOverlayController.shared.setDetailLevel(.standard) }
                        .keyboardShortcut("2", modifiers: [.command, .option])
                    Button("Diagnostic") { GameOverlayController.shared.setDetailLevel(.diagnostic) }
                        .keyboardShortcut("3", modifiers: [.command, .option])
                }
                Divider()
            }
        }

        Settings {
            BorealSettingsView()
                .environment(store)
                .environment(\.locale, selectedLocale)
        }
    }
}

extension Notification.Name {
    static let installWindowsApp = Notification.Name("Boreal.installWindowsApp")
    static let showLibraryGrid = Notification.Name("Boreal.showLibraryGrid")
    static let showLibraryList = Notification.Name("Boreal.showLibraryList")
    static let refreshLibrary = Notification.Name("Boreal.refreshLibrary")
    static let findInLibrary = Notification.Name("Boreal.findInLibrary")
    static let borealControllerConnected = Notification.Name("Boreal.controllerConnected")
    static let borealControllerInputPressed = Notification.Name("Boreal.controllerInputPressed")
    static let borealControllerQuickMenu = Notification.Name("Boreal.controllerQuickMenu")
    static let borealRuntimeImportCompleted = Notification.Name("Boreal.runtimeImportCompleted")
}

private nonisolated final class DataLocationOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var storedResult: Result<Void, Error>?

    var result: Result<Void, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return storedResult
    }

    func run() {
        let value = Result { try ApplicationDataLocation.prepare() }
        lock.lock()
        defer { lock.unlock() }
        storedResult = value
    }
}
