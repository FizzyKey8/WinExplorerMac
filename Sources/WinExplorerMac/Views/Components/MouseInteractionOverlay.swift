import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// AppKit bridge that captures left click (with modifier flags), double click, right click (with window coordinates),
/// marquee drag selection (on empty space), native macOS file drag-out (NSDraggingSource), and file drop-in (NSDraggingDestination).
public struct Win11MouseHandlerView: NSViewRepresentable {
    public var toolTip: String? = nil
    public var onHoverChanged: ((Bool) -> Void)? = nil
    public var onSingleClick: ((NSEvent.ModifierFlags) -> Void)?
    public var onDoubleClick: (() -> Void)?
    public var onRightClick: ((CGPoint) -> Void)?
    public var onDragChanged: ((CGPoint, CGPoint) -> Void)?
    public var onDragEnded: (() -> Void)?

    // Native macOS Drag Source (for dragging files/folders out to folders, Finder, browsers, etc.)
    public var draggedURLsProvider: (() -> [URL])? = nil
    public var onPrepareDrag: (() -> Void)? = nil
    public var onFileDragEnded: ((NSDragOperation) -> Void)? = nil

    // Native macOS Drop Target (for dropping files onto folders or empty folder canvas)
    public var acceptsFileDrop: Bool = false
    public var dropTargetURL: URL? = nil
    public var onDropTargetedChanged: ((Bool) -> Void)? = nil
    public var onFileDrop: (([URL], Bool) -> Bool)? = nil

    public init(
        toolTip: String? = nil,
        onHoverChanged: ((Bool) -> Void)? = nil,
        onSingleClick: ((NSEvent.ModifierFlags) -> Void)? = nil,
        onDoubleClick: (() -> Void)? = nil,
        onRightClick: ((CGPoint) -> Void)? = nil,
        onDragChanged: ((CGPoint, CGPoint) -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil,
        draggedURLsProvider: (() -> [URL])? = nil,
        onPrepareDrag: (() -> Void)? = nil,
        onFileDragEnded: ((NSDragOperation) -> Void)? = nil,
        acceptsFileDrop: Bool = false,
        dropTargetURL: URL? = nil,
        onDropTargetedChanged: ((Bool) -> Void)? = nil,
        onFileDrop: (([URL], Bool) -> Bool)? = nil
    ) {
        self.toolTip = toolTip
        self.onHoverChanged = onHoverChanged
        self.onSingleClick = onSingleClick
        self.onDoubleClick = onDoubleClick
        self.onRightClick = onRightClick
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.draggedURLsProvider = draggedURLsProvider
        self.onPrepareDrag = onPrepareDrag
        self.onFileDragEnded = onFileDragEnded
        self.acceptsFileDrop = acceptsFileDrop
        self.dropTargetURL = dropTargetURL
        self.onDropTargetedChanged = onDropTargetedChanged
        self.onFileDrop = onFileDrop
    }

    public func makeNSView(context: Context) -> InteractiveNSView {
        let view = InteractiveNSView()
        applyProperties(to: view)
        return view
    }

    public func updateNSView(_ nsView: InteractiveNSView, context: Context) {
        applyProperties(to: nsView)
    }

    private func applyProperties(to view: InteractiveNSView) {
        view.pendingToolTip = toolTip
        view.onHoverChanged = onHoverChanged
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        view.onRightClick = onRightClick
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.draggedURLsProvider = draggedURLsProvider
        view.onPrepareDrag = onPrepareDrag
        view.onFileDragEnded = onFileDragEnded
        view.dropTargetURL = dropTargetURL
        view.onDropTargetedChanged = onDropTargetedChanged
        view.onFileDrop = onFileDrop
        view.setAcceptsFileDrop(acceptsFileDrop)
    }

    public final class InteractiveNSView: NSView, NSDraggingSource {
        var onSingleClick: ((NSEvent.ModifierFlags) -> Void)?
        var onDoubleClick: (() -> Void)?
        var onRightClick: ((CGPoint) -> Void)?
        var onDragChanged: ((CGPoint, CGPoint) -> Void)?
        var onDragEnded: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?
        var pendingToolTip: String? = nil

        var draggedURLsProvider: (() -> [URL])? = nil
        var onPrepareDrag: (() -> Void)? = nil
        var onFileDragEnded: ((NSDragOperation) -> Void)? = nil

        var dropTargetURL: URL? = nil
        var onDropTargetedChanged: ((Bool) -> Void)? = nil
        var onFileDrop: (([URL], Bool) -> Bool)? = nil

        private var isAcceptingFileDrop: Bool = false
        private var trackingArea: NSTrackingArea?
        private var hoverTimer: Timer?
        private var dragStartWindowPoint: CGPoint? = nil
        private var dragStartEvent: NSEvent? = nil
        private var isDragging: Bool = false
        private var didStartFileDrag: Bool = false

        public override var acceptsFirstResponder: Bool { true }

        func setAcceptsFileDrop(_ accepts: Bool) {
            guard accepts != isAcceptingFileDrop else { return }
            isAcceptingFileDrop = accepts
            if accepts {
                registerForDraggedTypes([.fileURL])
            } else {
                unregisterDraggedTypes()
            }
        }

        public override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea {
                removeTrackingArea(trackingArea)
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            self.trackingArea = area
        }

        public override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
            hoverTimer?.invalidate()
            self.toolTip = nil
            if let text = pendingToolTip, !text.isEmpty {
                hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                    guard let self = self else { return }
                    self.toolTip = text
                }
            }
        }

        public override func mouseExited(with event: NSEvent) {
            onHoverChanged?(false)
            hoverTimer?.invalidate()
            hoverTimer = nil
            self.toolTip = nil
        }

        private func toSwiftUIPoint(_ windowPoint: CGPoint) -> CGPoint {
            guard let window = self.window, let contentView = window.contentView else { return windowPoint }
            // Convert from AppKit bottom-left origin to SwiftUI top-left origin
            return CGPoint(
                x: windowPoint.x,
                y: contentView.bounds.height - windowPoint.y
            )
        }

        public override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                triggerRightClick(with: event)
                return
            }
            dragStartWindowPoint = event.locationInWindow
            dragStartEvent = event
            isDragging = false
            didStartFileDrag = false
        }

        public override func mouseDragged(with event: NSEvent) {
            guard let startWindowPoint = dragStartWindowPoint else { return }
            let currentWindowPoint = event.locationInWindow
            let dx = currentWindowPoint.x - startWindowPoint.x
            let dy = currentWindowPoint.y - startWindowPoint.y

            if !isDragging && (dx * dx + dy * dy) > 16 { // moved more than 4 pixels
                isDragging = true
            }

            guard isDragging else { return }

            // If this view represents a draggable file/folder item, initiate a native macOS dragging session
            if let provider = draggedURLsProvider {
                guard !didStartFileDrag else { return }
                didStartFileDrag = true
                hoverTimer?.invalidate()
                self.toolTip = nil

                onPrepareDrag?()
                let urls = provider()
                guard !urls.isEmpty else { return }

                let localPoint = convert(startWindowPoint, from: nil)
                let iconSize: CGFloat = 44
                let draggingItems: [NSDraggingItem] = urls.enumerated().map { idx, url in
                    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                    let icon = NSWorkspace.shared.icon(forFile: url.path)
                    icon.size = NSSize(width: iconSize, height: iconSize)
                    let offset = CGFloat(min(idx, 3)) * 3.0
                    let frame = NSRect(
                        x: localPoint.x - iconSize / 2 + offset,
                        y: localPoint.y - iconSize / 2 - offset,
                        width: iconSize,
                        height: iconSize
                    )
                    item.setDraggingFrame(frame, contents: icon)
                    return item
                }

                let session = beginDraggingSession(with: draggingItems, event: dragStartEvent ?? event, source: self)
                session.animatesToStartingPositionsOnCancelOrFail = true
                session.draggingFormation = .pile
                return
            }

            // Otherwise, run background marquee selection
            let start = toSwiftUIPoint(startWindowPoint)
            let current = toSwiftUIPoint(currentWindowPoint)
            onDragChanged?(start, current)
        }

        public override func mouseUp(with event: NSEvent) {
            if isDragging {
                let wasFileDrag = didStartFileDrag
                isDragging = false
                didStartFileDrag = false
                dragStartWindowPoint = nil
                dragStartEvent = nil
                if !wasFileDrag {
                    onDragEnded?()
                }
                return
            }
            dragStartWindowPoint = nil
            dragStartEvent = nil

            if event.clickCount == 2 {
                onDoubleClick?()
            } else if event.clickCount == 1 {
                onSingleClick?(event.modifierFlags)
            }
        }

        public override func rightMouseDown(with event: NSEvent) {
            triggerRightClick(with: event)
        }

        private func triggerRightClick(with event: NSEvent) {
            guard let window = self.window, let contentView = window.contentView else { return }
            let locInWindow = event.locationInWindow
            let topLeftPoint = CGPoint(
                x: locInWindow.x,
                y: contentView.bounds.height - locInWindow.y
            )
            onRightClick?(topLeftPoint)
        }

        // MARK: - NSDraggingSource
        public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            switch context {
            case .withinApplication:
                return [.move, .copy]
            case .outsideApplication:
                return [.copy, .move]
            @unknown default:
                return [.copy, .move]
            }
        }

        public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            didStartFileDrag = false
            isDragging = false
            dragStartWindowPoint = nil
            dragStartEvent = nil
            onFileDragEnded?(operation)
        }

        // MARK: - NSDraggingDestination
        private func extractFileURLs(from sender: NSDraggingInfo) -> [URL] {
            let options: [NSPasteboard.ReadingOptionKey: Any] = [
                .urlReadingFileURLsOnly: true
            ]
            guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
                return []
            }
            return urls
        }

        private func effectiveDropOperation(for sender: NSDraggingInfo, urls: [URL]) -> NSDragOperation {
            guard isAcceptingFileDrop, !urls.isEmpty else { return [] }

            let isCopy = Win11DropHelper.shouldCopyOnDrop(sourceURLs: urls, destinationDirectory: dropTargetURL)

            if let dst = dropTargetURL?.cleanFileURL {
                let isTrash = dst == FileSystemService.trashDirectoryURL.cleanFileURL
                let hasValid = urls.map(\.cleanFileURL).contains { src in
                    if src == dst { return false }
                    if dst.path.hasPrefix(src.path + "/") { return false }
                    if !isTrash && !isCopy && src.deletingLastPathComponent().cleanFileURL == dst {
                        return false
                    }
                    return true
                }
                guard hasValid else { return [] }
                if isTrash { return .move }
            }

            return isCopy ? .copy : .move
        }

        public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let urls = extractFileURLs(from: sender)
            let op = effectiveDropOperation(for: sender, urls: urls)
            onDropTargetedChanged?(op != [])
            return op
        }

        public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let urls = extractFileURLs(from: sender)
            let op = effectiveDropOperation(for: sender, urls: urls)
            onDropTargetedChanged?(op != [])
            return op
        }

        public override func draggingExited(_ sender: NSDraggingInfo?) {
            onDropTargetedChanged?(false)
        }

        public override func draggingEnded(_ sender: NSDraggingInfo) {
            onDropTargetedChanged?(false)
        }

        public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onDropTargetedChanged?(false)
            let urls = extractFileURLs(from: sender)
            let op = effectiveDropOperation(for: sender, urls: urls)
            guard op != [] else { return false }
            return onFileDrop?(urls, op == .copy) ?? false
        }
    }
}

// MARK: - Shared Drop Logic & SwiftUI Drop Target Modifier (for Sidebar & Breadcrumbs)
public enum Win11DropHelper {
    /// Standard macOS behavior:
    /// - Same volume: Move by default; Option (⌥) forces Copy.
    /// - Cross-volume or Cloud ↔ Local: Copy by default; Command (⌘) forces Move.
    public static func shouldCopyOnDrop(sourceURLs: [URL], destinationDirectory: URL?) -> Bool {
        let flags = NSEvent.modifierFlags
        if flags.contains(.option) { return true }
        if flags.contains(.command) { return false }

        guard let dst = destinationDirectory?.cleanFileURL, let firstSrc = sourceURLs.first?.cleanFileURL else {
            return false
        }
        if dst == FileSystemService.trashDirectoryURL.cleanFileURL {
            return false
        }

        let srcIsCloud = FileSystemService.isCloudPath(firstSrc.path)
        let dstIsCloud = FileSystemService.isCloudPath(dst.path)
        if srcIsCloud != dstIsCloud {
            return true
        }
        if srcIsCloud && dstIsCloud {
            return false
        }

        let srcVol = (try? firstSrc.resourceValues(forKeys: [.volumeURLKey]).volume) ?? nil
        let dstVol = (try? dst.resourceValues(forKeys: [.volumeURLKey]).volume) ?? nil
        if let srcVol, let dstVol, srcVol != dstVol {
            return true
        }
        return false
    }

    public static func loadFileURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data,
                   let str = String(data: data, encoding: .utf8),
                   let url = URL(string: str), url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                } else if let url = item as? URL, url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                } else if let nsurl = item as? NSURL, let url = nsurl as URL?, url.isFileURL {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            completion(urls)
        }
    }
}

public struct Win11FileDropTargetModifier: ViewModifier {
    let destinationURL: URL?
    let onDropURLs: ([URL], URL, Bool) -> Void
    @State private var isTargeted: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    public func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted && destinationURL != nil {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Win11Theme.accentBlue(colorScheme).opacity(0.16))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Win11Theme.accentBlue(colorScheme), lineWidth: 1.5)
                        )
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                guard let dst = destinationURL else { return false }
                let optionHeld = NSEvent.modifierFlags.contains(.option)
                let commandHeld = NSEvent.modifierFlags.contains(.command)
                Win11DropHelper.loadFileURLs(from: providers) { urls in
                    guard !urls.isEmpty else { return }
                    let isCopy: Bool
                    if optionHeld {
                        isCopy = true
                    } else if commandHeld {
                        isCopy = false
                    } else {
                        isCopy = Win11DropHelper.shouldCopyOnDrop(sourceURLs: urls, destinationDirectory: dst)
                    }
                    onDropURLs(urls, dst, isCopy)
                }
                return true
            }
    }
}

public extension View {
    func win11FileDropTarget(
        destinationURL: URL?,
        onDropURLs: @escaping ([URL], URL, Bool) -> Void
    ) -> some View {
        modifier(Win11FileDropTargetModifier(destinationURL: destinationURL, onDropURLs: onDropURLs))
    }
}
