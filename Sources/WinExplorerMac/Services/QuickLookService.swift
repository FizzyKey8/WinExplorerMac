import AppKit
import QuickLookUI

/// Native macOS Quick Look (Spacebar preview) controller integrated into the window's responder chain.
/// Supports local files and cached Claro drive files, plus live arrow-key navigation while open.
public final class QuickLookService: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public static let shared = QuickLookService()

    private var previewURLs: [URL] = []
    private var attachedWindowIds = Set<ObjectIdentifier>()

    private override init() {
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Inserts QuickLookService into the window's responder chain so QLPreviewPanel always discovers it.
    public func attach(to window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard !attachedWindowIds.contains(id) else { return }
        attachedWindowIds.insert(id)

        // Preserve any existing nextResponder chain without creating a cycle
        if window.nextResponder !== self {
            let previous = window.nextResponder
            if previous !== self && self.nextResponder == nil {
                self.nextResponder = previous
            }
            window.nextResponder = self
        }
    }

    public var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    /// Toggles the native Quick Look panel for the given items.
    public func togglePreview(for items: [FileItem]) {
        if isPanelVisible {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }

        let resolved = resolvePreviewURLs(for: items)
        guard !resolved.isEmpty else { return }

        if let window = AppDelegate.currentOpenWindow ?? NSApp.keyWindow {
            attach(to: window)
        }

        self.previewURLs = resolved
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Updates the Quick Look panel live when the user changes selection (e.g. via arrow keys).
    public func updatePreviewIfVisible(for items: [FileItem]) {
        guard isPanelVisible else { return }
        let resolved = resolvePreviewURLs(for: items)
        guard !resolved.isEmpty else {
            QLPreviewPanel.shared().orderOut(nil)
            return
        }
        self.previewURLs = resolved
        if let panel = QLPreviewPanel.shared() {
            panel.currentPreviewItemIndex = 0
            panel.reloadData()
        }
    }

    public func closeIfVisible() {
        if isPanelVisible {
            QLPreviewPanel.shared().orderOut(nil)
        }
    }

    private func resolvePreviewURLs(for items: [FileItem]) -> [URL] {
        var urls: [URL] = []
        for item in items {
            if let cached = CloudDownloadManager.shared.localCachedURL(for: item) {
                urls.append(cached)
            } else {
                urls.append(item.url)
            }
        }
        return urls
    }

    // MARK: - QLPreviewPanelController (NSResponder)
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    // MARK: - QLPreviewPanelDataSource
    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        guard index >= 0 && index < previewURLs.count else { return nil }
        return previewURLs[index] as NSURL
    }

    // MARK: - QLPreviewPanelDelegate
    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }

        // Spacebar closes Quick Look cleanly
        if event.keyCode == 49 {
            panel.orderOut(nil)
            return true
        }

        // Forward arrow keys to the active Explorer window so users can browse files live
        let extendSelection = event.modifierFlags.contains(.shift)
        let direction: ArrowKeyDirection?
        switch event.keyCode {
        case 123: direction = .left
        case 124: direction = .right
        case 125: direction = .down
        case 126: direction = .up
        default: direction = nil
        }

        if let direction {
            // If multiple items are selected inside Quick Look, let Left/Right cycle them natively
            if previewURLs.count > 1 && (direction == .left || direction == .right) {
                return false
            }
            DispatchQueue.main.async {
                if let vm = AppDelegate.activeWindowViewModel {
                    vm.navigateArrows(direction: direction, extendSelection: extendSelection)
                    vm.syncQuickLookIfVisible()
                }
            }
            return true
        }

        return false
    }
}
