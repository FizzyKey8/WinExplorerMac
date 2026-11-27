import SwiftUI
import AppKit

@main
public struct WinExplorerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var themeManager = ThemeManager.shared
    @ObservedObject private var defaultFileManager = DefaultFileManagerService.shared

    public init() {
        // Guarantee macOS treats this as a regular desktop GUI application with a Dock icon
        NSApplication.shared.setActivationPolicy(.regular)
        // Prevent macOS from showing the "se forzó su salida mientras volvía a abrir las ventanas" prompt
        UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    }

    public var body: some Scene {
        WindowGroup("Explorador de archivos", id: "main-explorer") {
            MainExplorerWindowView()
                .background(WindowAccessor { window in
                    configureWindowIfNeeded(window)
                })
                .onReceive(NotificationCenter.default.publisher(for: .win11ReopenMainWindow)) { _ in
                    openWindow(id: "main-explorer")
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 740)
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Buscar actualizaciones...") {
                    Task { @MainActor in
                        UpdateService.shared.openUpdateModalAndCheck()
                    }
                }
                .keyboardShortcut("u", modifiers: [.command])
            }
            CommandGroup(replacing: .newItem) {
                Button("Nueva ventana del Explorador") {
                    AppDelegate.showOrCreateMainWindow(using: openWindow)
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandMenu("Tema") {
                ForEach(ExplorerTheme.allCases) { theme in
                    Toggle(theme.displayName, isOn: Binding(
                        get: { themeManager.currentTheme == theme },
                        set: { _ in
                            withAnimation(.easeInOut(duration: 0.18)) {
                                themeManager.currentTheme = theme
                            }
                        }
                    ))
                }
            }
            CommandMenu("Predeterminado") {
                Button(defaultFileManager.isDefaultFileManager ? "✓ WinExplorerMac es el explorador predeterminado" : "Establecer como explorador predeterminado") {
                    defaultFileManager.setAsDefaultFileManager()
                }
                .disabled(defaultFileManager.isDefaultFileManager)

                if defaultFileManager.isDefaultFileManager {
                    Button("Restaurar Finder como predeterminado") {
                        defaultFileManager.restoreFinderAsDefault()
                    }
                }
            }
        }
    }

    private func configureWindowIfNeeded(_ window: NSWindow) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = false
        switch ThemeManager.shared.currentTheme {
        case .liquidGlass:
            window.isOpaque = false
            window.backgroundColor = .clear
        case .win, .minimalist:
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
        }
        // Keep the window instance alive when closed with the red 'X' button
        // so the app stays in the Dock and reopens the window on Dock click.
        window.isReleasedWhenClosed = false
        AppDelegate.mainExplorerWindow = window
        QuickLookService.shared.attach(to: window)

        if !AppDelegate.configuredWindows.contains(ObjectIdentifier(window)) {
            AppDelegate.configuredWindows.insert(ObjectIdentifier(window))
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApplication.shared.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

public final class AppDelegate: NSObject, NSApplicationDelegate {
    public static var configuredWindows = Set<ObjectIdentifier>()
    public static var mainExplorerWindow: NSWindow?
    public static weak var activeWindowViewModel: ExplorerWindowViewModel?
    public static var pendingIncomingURL: (directory: URL, select: URL?)?
    private var keyMonitor: Any?

    public static func consumePendingIncomingURL() -> (directory: URL, select: URL?)? {
        defer { pendingIncomingURL = nil }
        return pendingIncomingURL
    }

    public static var hasOpenExplorerWindow: Bool {
        if let window = mainExplorerWindow, window.isVisible || window.isMiniaturized {
            return true
        }
        for window in NSApplication.shared.windows {
            if window.className != "NSStatusBarWindow" && window.canBecomeKey && (window.isVisible || window.isMiniaturized) {
                return true
            }
        }
        return false
    }

    public static var currentOpenWindow: NSWindow? {
        if let window = mainExplorerWindow, window.isVisible || window.isMiniaturized {
            return window
        }
        return NSApplication.shared.windows.first {
            $0.className != "NSStatusBarWindow" && $0.canBecomeKey && ($0.isVisible || $0.isMiniaturized)
        }
    }

    public override init() {
        super.init()
        NSApplication.shared.setActivationPolicy(.regular)
    }

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false

        // Handler for reveal/select AppleEvents ('misc' / 'slct') from external apps / browsers
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleRevealAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(0x6d697363), // 'misc'
            andEventID: AEEventID(0x736c6374)       // 'slct'
        )

        DispatchQueue.main.async {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            var visibleCount = 0
            for window in NSApplication.shared.windows {
                if window.className != "NSStatusBarWindow" {
                    window.titleVisibility = .hidden
                    window.titlebarAppearsTransparent = true
                    window.styleMask.insert(.fullSizeContentView)
                    window.isMovableByWindowBackground = false
                    window.isReleasedWhenClosed = false
                    if Self.mainExplorerWindow == nil {
                        Self.mainExplorerWindow = window
                    }
                    QuickLookService.shared.attach(to: window)
                    window.makeKeyAndOrderFront(nil)
                    visibleCount += 1
                }
            }
            if visibleCount == 0 {
                NotificationCenter.default.post(name: .win11ReopenMainWindow, object: nil)
            }
        }

        // Listen for keyboard navigation & shortcuts: F2 (rename), Enter (open), Arrow keys (navigate)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // F2 key on macOS for inline rename
            if event.keyCode == 120 {
                NotificationCenter.default.post(name: .win11TriggerRenameShortcut, object: nil)
                return nil
            }

            // Check if the user is typing in a text field (Search, Address Bar, Rename, etc.)
            let isEditingText: Bool = {
                guard let responder = NSApp.keyWindow?.firstResponder else { return false }
                return responder is NSTextView || responder is NSTextField || responder is NSText
            }()

            if isEditingText {
                return event
            }

            // Don't intercept if a modal sheet is presented
            if NSApp.keyWindow?.attachedSheet != nil {
                return event
            }

            // Spacebar (49) -> Toggle native macOS Quick Look preview
            if event.keyCode == 49 &&
                !event.modifierFlags.contains(.command) &&
                !event.modifierFlags.contains(.option) &&
                !event.modifierFlags.contains(.control) {
                NotificationCenter.default.post(name: .win11TriggerQuickLookShortcut, object: nil)
                return nil
            }

            // Return (36) or Keypad Enter (76) -> Open selected file / folder
            if event.keyCode == 36 || event.keyCode == 76 {
                NotificationCenter.default.post(name: .win11TriggerOpenShortcut, object: nil)
                return nil
            }

            // Backspace / Delete (51) -> Go back to previous folder like in Windows Explorer
            if event.keyCode == 51 {
                NotificationCenter.default.post(name: .win11TriggerGoBackShortcut, object: nil)
                return nil
            }

            // Arrow keys navigation
            let extendSelection = event.modifierFlags.contains(.shift)
            switch event.keyCode {
            case 123: // Left
                NotificationCenter.default.post(
                    name: .win11TriggerArrowNavigation,
                    object: ArrowNavigationPayload(direction: .left, extendSelection: extendSelection)
                )
                return nil
            case 124: // Right
                NotificationCenter.default.post(
                    name: .win11TriggerArrowNavigation,
                    object: ArrowNavigationPayload(direction: .right, extendSelection: extendSelection)
                )
                return nil
            case 125: // Down
                NotificationCenter.default.post(
                    name: .win11TriggerArrowNavigation,
                    object: ArrowNavigationPayload(direction: .down, extendSelection: extendSelection)
                )
                return nil
            case 126: // Up
                NotificationCenter.default.post(
                    name: .win11TriggerArrowNavigation,
                    object: ArrowNavigationPayload(direction: .up, extendSelection: extendSelection)
                )
                return nil
            default:
                break
            }

            return event
        }
    }

    // MARK: - Open Files / Folders (Native AppKit Delegate)
    public func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        handleIncomingURL(first)
    }

    public func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard let first = filenames.first else { return }
        let url = URL(fileURLWithPath: first)
        handleIncomingURL(url)
        sender.reply(toOpenOrPrint: .success)
    }

    @objc private func handleRevealAppleEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let directParam = event.paramDescriptor(forKeyword: keyDirectObject) else { return }

        var targetURL: URL?
        if directParam.descriptorType == typeFileURL {
            if let str = directParam.stringValue {
                targetURL = URL(string: str)
            }
        } else if let str = directParam.stringValue {
            if str.starts(with: "file://") {
                targetURL = URL(string: str)
            } else {
                targetURL = URL(fileURLWithPath: str)
            }
        } else if directParam.numberOfItems > 0 {
            if let itemDesc = directParam.atIndex(1), let str = itemDesc.stringValue {
                targetURL = str.starts(with: "file://") ? URL(string: str) : URL(fileURLWithPath: str)
            }
        }

        if let targetURL {
            handleIncomingURL(targetURL)
        }
    }

    private func handleIncomingURL(_ rawURL: URL) {
        let clean = rawURL.cleanFileURL
        var isDir: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: clean.path, isDirectory: &isDir)

        let targetDir: URL
        let fileToSelect: URL?

        if isDir.boolValue || (FileSystemService.isCloudPath(clean.path) && clean.hasDirectoryPath) {
            targetDir = clean
            fileToSelect = nil
        } else {
            targetDir = clean.deletingLastPathComponent().cleanFileURL
            fileToSelect = clean
        }

        let isWindowAlreadyOpen = Self.hasOpenExplorerWindow

        if isWindowAlreadyOpen {
            // A window of the explorer is already open: DO NOT open a new window.
            // Bring the existing window to the front and open a new tab in it.
            DispatchQueue.main.async {
                if let window = Self.currentOpenWindow ?? Self.mainExplorerWindow {
                    if window.isMiniaturized {
                        window.deminiaturize(nil)
                    }
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }

                if let activeVM = Self.activeWindowViewModel {
                    activeVM.openInNewTab(directoryURL: targetDir, selecting: fileToSelect)
                } else {
                    NotificationCenter.default.post(
                        name: .win11NavigateToURL,
                        object: nil,
                        userInfo: [
                            "directory": targetDir,
                            "select": fileToSelect as Any,
                            "openInNewTab": true
                        ]
                    )
                }
            }
        } else {
            // No window is currently open: store the pending URL so the opening window starts directly here.
            Self.pendingIncomingURL = (directory: targetDir, select: fileToSelect)

            DispatchQueue.main.async {
                if let window = Self.mainExplorerWindow {
                    if window.isMiniaturized {
                        window.deminiaturize(nil)
                    }
                    window.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    NotificationCenter.default.post(
                        name: .win11NavigateToURL,
                        object: nil,
                        userInfo: [
                            "directory": targetDir,
                            "select": fileToSelect as Any,
                            "openInNewTab": false
                        ]
                    )
                } else {
                    NotificationCenter.default.post(name: .win11ReopenMainWindow, object: nil)
                }
            }
        }
    }

    // Keep the app running in the Dock when the window is closed with the red 'X' button
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // Reopen the window immediately when clicking the Dock icon
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = Self.mainExplorerWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }

        for window in sender.windows where Self.configuredWindows.contains(ObjectIdentifier(window)) {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }

        NotificationCenter.default.post(name: .win11ReopenMainWindow, object: nil)
        return true
    }

    @MainActor
    public static func showOrCreateMainWindow(using openWindow: OpenWindowAction) {
        if let window = mainExplorerWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            openWindow(id: "main-explorer")
        }
    }
}

public struct WindowAccessor: NSViewRepresentable {
    public let callback: (NSWindow) -> Void

    public init(callback: @escaping (NSWindow) -> Void) {
        self.callback = callback
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                callback(window)
            }
        }
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                callback(window)
            }
        }
    }
}

public extension Notification.Name {
    static let win11TriggerRenameShortcut = Notification.Name("win11TriggerRenameShortcut")
    static let win11ReopenMainWindow = Notification.Name("win11ReopenMainWindow")
    static let win11NavigateToURL = Notification.Name("win11NavigateToURL")
    static let win11TriggerOpenShortcut = Notification.Name("win11TriggerOpenShortcut")
    static let win11TriggerArrowNavigation = Notification.Name("win11TriggerArrowNavigation")
    static let win11TriggerGoBackShortcut = Notification.Name("win11TriggerGoBackShortcut")
    static let win11TriggerQuickLookShortcut = Notification.Name("win11TriggerQuickLookShortcut")
}
