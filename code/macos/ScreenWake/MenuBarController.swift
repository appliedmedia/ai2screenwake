// MenuBarController.swift Copyright (c) 2026:AndrewC. All Rights Reserved. Do Not Distribute.
import AppKit
import CoreGraphics

enum MenuViewFailure: Error {
    case statusButtonUnavailable
    case assetsUnavailable
}

@MainActor
private final class EscapeCloseWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 {
            performClose(nil)
        } else {
            super.sendEvent(event)
        }
    }
}

@MainActor
final class MenuContentView: NSView {
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
    }
}

@MainActor
final class ApplicationIconDragView: NSView, NSDraggingSource {
    let applicationURL: URL
    let icon = NSImageView(frame: NSRect(x: 0, y: 0, width: 288, height: 288))
    var image: NSImage? { icon.image }
    private let beginDrag: ((ApplicationIconDragView, NSEvent, NSDraggingItem) -> Void)?

    init(applicationURL: URL, beginDrag: ((ApplicationIconDragView, NSEvent, NSDraggingItem) -> Void)? = nil) {
        self.applicationURL = applicationURL
        self.beginDrag = beginDrag
        super.init(frame: NSRect(x: 20, y: 80, width: 420, height: 312))
        icon.image = NSWorkspace.shared.icon(forFile: applicationURL.path)
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        setAccessibilityElement(true)
        setAccessibilityLabel(applicationURL.deletingPathExtension().lastPathComponent)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        icon.frame.origin = NSPoint(x: (bounds.width - 288) / 2, y: (bounds.height - 288) / 2)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    func draggingItem() -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: applicationURL as NSURL)
        item.setDraggingFrame(icon.frame, contents: image)
        return item
    }

    override func mouseDown(with event: NSEvent) {
        let item = draggingItem()
        if let beginDrag {
            beginDrag(self, event, item)
        } else {
            beginDraggingSession(with: [item], event: event, source: self)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

struct SettingsWindowAnchor {
    // Measured on macOS 27.0.1: bounds are public; the untrusted app cannot read Settings AX.
    static let sidebarWidth: CGFloat = 232
    let bounds: NSRect
    let primaryHeight: CGFloat
    let visibleFrames: [NSRect]

    var contentWidth: CGFloat { bounds.width - Self.sidebarWidth }

    func frame(height: CGFloat) -> NSRect? {
        let settings = NSRect(x: bounds.minX, y: primaryHeight - bounds.maxY,
                              width: bounds.width, height: bounds.height)
        guard contentWidth > 0, height > 0,
              let screen = visibleFrames.filter({ $0.intersects(settings) }).max(by: {
                  let left = $0.intersection(settings)
                  let right = $1.intersection(settings)
                  return left.width * left.height < right.width * right.height
              }) else { return nil }
        let x = max(screen.minX, min(settings.minX + Self.sidebarWidth, screen.maxX - contentWidth))
        let y = max(screen.minY, min(settings.minY - height, screen.maxY - height))
        return NSRect(x: x, y: y, width: contentWidth, height: height)
    }

    @MainActor
    static func current() -> SettingsWindowAnchor? {
        let owners = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map(\.processIdentifier)
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard let owner = window[kCGWindowOwnerPID as String] as? NSNumber,
                  owners.contains(owner.int32Value),
                  let layer = window[kCGWindowLayer as String] as? NSNumber, layer.intValue == 0,
                  let values = window[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: values as CFDictionary),
                  bounds.width > sidebarWidth else { continue }
            return SettingsWindowAnchor(bounds: bounds, primaryHeight: primary.frame.height,
                                        visibleFrames: NSScreen.screens.map(\.visibleFrame))
        }
        return nil
    }
}

private struct StatusPress {
    let window: Int
    let origin: NSPoint
    let timestamp: TimeInterval
}

@MainActor
private final class StatusPointerCell: NSButtonCell {
    var down: ((NSEvent) -> Void)?
    var finish: ((NSPoint, Bool) -> Void)?
    private(set) var performingClick = false

    override func performClick(_ sender: Any?) {
        performingClick = true
        defer { performingClick = false }
        super.performClick(sender)
    }

    override func trackMouse(with event: NSEvent, in cellFrame: NSRect, of controlView: NSView,
                             untilMouseUp flag: Bool) -> Bool {
        down?(event)
        return super.trackMouse(with: event, in: cellFrame, of: controlView, untilMouseUp: flag)
    }

    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool { true }

    override func continueTracking(last lastPoint: NSPoint, current currentPoint: NSPoint,
                                   in controlView: NSView) -> Bool {
        return true
    }

    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint,
                               in controlView: NSView, mouseIsUp flag: Bool) {
        finish?(stopPoint, flag)
    }
}

@MainActor
private final class StatusHoverLink: NSButton {
    let intent: NativeIntent
    private var pressed = false

    init(_ intent: NativeIntent) {
        self.intent = intent
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryPushIn)
        setAccessibilityRole(.link)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Keep polling through a press without entering a nested tracking loop in the non-key panel.
        pressed = isEnabled && contains(event)
        highlight(pressed)
    }

    override func mouseDragged(with event: NSEvent) {
        highlight(pressed && isEnabled && contains(event))
    }

    override func mouseUp(with event: NSEvent) {
        let follow = pressed && isEnabled && contains(event)
        cancelMousePress()
        if follow { _ = sendAction(action, to: target) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor, window?.isVisible == true else { return false }
        return sendAction(action, to: target)
    }

    func cancelMousePress() {
        pressed = false
        highlight(false)
    }

    private func contains(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }
}

private struct StatusHoverRow: Equatable {
    let label: String
    let value: String
    var intent: NativeIntent? = nil
    var path: String? = nil
}

@MainActor
private final class StatusHoverPanel: NSPanel {
    private static let inset = NSSize(width: 8, height: 5)
    private let captions: [NSTextField]
    private let links = [StatusHoverLink(.openSetup), StatusHoverLink(.showLog), StatusHoverLink(.openInfo)]
    private let activate: (NativeIntent) -> Void
    private var rows: [StatusHoverRow] = []
    private var layoutWidth: CGFloat = 0
    private var layoutSize: NSSize = .zero

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(rowCount: Int, activate: @escaping (NativeIntent) -> Void) {
        self.activate = activate
        captions = (0..<rowCount).map { _ in NSTextField(wrappingLabelWithString: "") }
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let background = NSVisualEffectView()
        background.material = .toolTip
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        for caption in captions {
            caption.font = .toolTipsFont(ofSize: 0)
            caption.isEditable = false
            caption.isSelectable = false
            background.addSubview(caption)
        }
        for link in links {
            link.target = self
            link.action = #selector(follow(_:))
            background.addSubview(link)
        }
        contentView = background
    }

    @objc private func follow(_ link: StatusHoverLink) {
        if isVisible && !link.isHidden && link.isEnabled { activate(link.intent) }
    }

    func dismiss() {
        for link in links { link.cancelMousePress() }
        orderOut(nil)
    }

    func contains(_ point: NSPoint, below buttonFrame: NSRect) -> Bool {
        let left = min(buttonFrame.minX, frame.minX)
        let right = max(buttonFrame.maxX, frame.maxX)
        let gap = NSRect(x: left, y: frame.maxY, width: right - left,
                         height: max(0, buttonFrame.minY - frame.maxY))
        return buttonFrame.contains(point) || gap.contains(point) || frame.contains(point)
    }

    func place(rows: [StatusHoverRow], below buttonFrame: NSRect, in visibleFrame: NSRect) -> Bool {
        let inset = Self.inset
        let maxWidth = min(320, visibleFrame.width - 2 * inset.width)
        guard maxWidth > 4 else { return false }
        if self.rows != rows || layoutWidth != maxWidth {
            self.rows = rows
            layoutWidth = maxWidth
            layoutSize = layOutRows(maxWidth: maxWidth)
        }
        let width = layoutSize.width
        let height = layoutSize.height
        let top = min(buttonFrame.minY - 4, visibleFrame.maxY)
        guard top - height >= visibleFrame.minY else { return false }
        let x = min(max(buttonFrame.midX - width / 2, visibleFrame.minX), visibleFrame.maxX - width)
        let placement = NSRect(x: x, y: top - height, width: width, height: height)
        if frame != placement { setFrame(placement, display: false) }
        return true
    }

    private func layOutRows(maxWidth: CGFloat) -> NSSize {
        let inset = Self.inset
        let font = NSFont.toolTipsFont(ofSize: 0)
        for link in links {
            let present = rows.contains { $0.intent == link.intent }
            if !present { link.cancelMousePress() }
            link.isHidden = !present
            link.isEnabled = present
        }
        let measured = zip(rows, captions).map { row, caption in
            let link = links.first { $0.intent == row.intent }
            caption.stringValue = link == nil ? "• \(row.label) \(row.value)" : "• \(row.label)"
            if let link {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = link.intent == .showLog ? .right : .left
                paragraph.lineBreakMode = link.intent == .showLog ? .byTruncatingHead : .byTruncatingTail
                link.alignment = paragraph.alignment
                link.cell?.lineBreakMode = paragraph.lineBreakMode
                link.attributedTitle = NSAttributedString(string: row.value, attributes: [
                    .font: font, .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue, .paragraphStyle: paragraph
                ])
                link.setAccessibilityLabel("\(row.label) \(row.value)")
                link.setAccessibilityHelp(row.path)
                link.toolTip = row.path
            }
            return (caption: caption, captionWidth: ceil(caption.attributedStringValue.size().width) + 4,
                    link: link, linkWidth: link.map { ceil($0.attributedTitle.size().width) + 4 } ?? 0)
        }
        let width = min(maxWidth, measured.map { $0.captionWidth + $0.linkWidth }.max() ?? 0)
        var y = inset.height
        for row in measured.reversed() {
            let captionWidth = row.link == nil ? width : min(width, row.captionWidth)
            let size = row.caption.attributedStringValue.boundingRect(
                with: NSSize(width: max(1, captionWidth - 4), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).integral.size
            let height = size.height + 3
            row.caption.preferredMaxLayoutWidth = captionWidth
            row.caption.frame = NSRect(x: inset.width, y: y, width: captionWidth, height: height)
            if let link = row.link {
                let linkWidth = min(row.linkWidth, width - captionWidth)
                let x = link.intent == .showLog ? width - linkWidth : captionWidth
                link.frame = NSRect(x: inset.width + x, y: y, width: linkWidth, height: height)
            }
            y += height
        }
        return NSSize(width: width + 2 * inset.width, height: y + inset.height)
    }
}

struct LogFileSnapshot: Sendable {
    let path: String
    let bytes: UInt64
    let device: UInt64
    let inode: UInt64
}

enum LogFileReadError: Error {
    case unsafeFile, incompleteFile
}

struct LogFileIndex: Sendable {
    static let rowsPerPage = 128
    private let file: FileHandle
    private let bytes: UInt64
    private let offsets: [UInt64]
    let rowCount: Int
    let longestRow: Int

    init(_ snapshot: LogFileSnapshot) throws {
        let descriptor = Darwin.open(snapshot.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard descriptor >= 0 else { throw LogFileReadError.unsafeFile }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o600, info.st_uid == geteuid(), info.st_nlink == 1,
              UInt64(truncatingIfNeeded: info.st_dev) == snapshot.device, info.st_ino == snapshot.inode,
              info.st_size >= 0, UInt64(info.st_size) >= snapshot.bytes else {
            throw LogFileReadError.unsafeFile
        }
        var offsets: [UInt64] = [0]
        var position: UInt64 = 0
        var lineEnd: UInt64 = 0
        var count = 0
        var longest = 0
        while position < snapshot.bytes {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: Int(min(snapshot.bytes - position, 16_384))),
                  !chunk.isEmpty else { throw LogFileReadError.incompleteFile }
            for (index, byte) in chunk.enumerated() where byte == 10 {
                let end = position + UInt64(index + 1)
                longest = max(longest, Int(end - lineEnd) - 1)
                lineEnd = end
                count += 1
                if count.isMultiple(of: Self.rowsPerPage) && end < snapshot.bytes {
                    offsets.append(end)
                }
            }
            position += UInt64(chunk.count)
        }
        guard count > 0, lineEnd == snapshot.bytes else { throw LogFileReadError.incompleteFile }
        self.file = file
        self.bytes = snapshot.bytes
        self.offsets = offsets
        rowCount = count
        longestRow = longest
    }

    func readPage(_ page: Int) throws -> [Substring] {
        let start = offsets[page]
        let end = page + 1 < offsets.count ? offsets[page + 1] : bytes
        try file.seek(toOffset: start)
        let count = Int(end - start)
        var data = Data()
        while data.count < count {
            guard let chunk = try file.read(upToCount: count - data.count), !chunk.isEmpty else {
                throw LogFileReadError.incompleteFile
            }
            data.append(chunk)
        }
        guard data.last == 10, let text = String(data: data, encoding: .utf8) else {
            throw LogFileReadError.incompleteFile
        }
        return Array(text.split(separator: "\n", omittingEmptySubsequences: false).dropLast())
    }
}

@MainActor
final class LogTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Log"))
    private let logFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let reportFailure: () -> Void
    private var index: LogFileIndex?
    private var message: String?
    private var page = -1
    private var rows: [Substring] = []
    private var failed = false

    init(reportFailure: @escaping () -> Void) {
        self.reportFailure = reportFailure
        super.init(frame: .zero)
        headerView = nil
        style = .plain
        columnAutoresizingStyle = .noColumnAutoresizing
        column.isEditable = false
        column.maxWidth = .greatestFiniteMagnitude
        column.width = 600
        rowHeight = ceil(logFont.ascender - logFont.descender + 4)
        addTableColumn(column)
        setAccessibilityLabel("Action log")
        dataSource = self
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func display(index: LogFileIndex?, message: String?) {
        self.index = index
        self.message = message
        page = -1
        rows.removeAll()
        failed = false
        column.width = max(600, CGFloat(index?.longestRow ?? 0) * logFont.maximumAdvancement.width + 12)
        deselectAll(nil)
        reloadData()
        if numberOfRows > 0 { scrollRowToVisible(numberOfRows - 1) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        index?.rowCount ?? (message == nil ? 0 : 1)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("LogLine")
        let field = makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        field.identifier = identifier
        field.font = logFont
        field.isSelectable = true
        field.lineBreakMode = .byClipping
        if let index, !failed {
            let requested = row / LogFileIndex.rowsPerPage
            do {
                if page != requested {
                    rows = try index.readPage(requested)
                    page = requested
                }
                let offset = row % LogFileIndex.rowsPerPage
                guard rows.indices.contains(offset) else { throw LogFileReadError.incompleteFile }
                field.stringValue = String(rows[offset])
            } catch {
                failed = true
                field.stringValue = "The log could not be read."
                reportFailure()
            }
        } else {
            field.stringValue = failed ? "The log could not be read." : (message ?? "")
        }
        return field
    }
}

@MainActor
final class MenuBarController: NSObject, NSWindowDelegate, NSPopoverDelegate {
    private enum HoverQuit { case requested, admitted }

    private static let statusWidth = NSStatusItem.squareLength
    private static let pressPollInterval: TimeInterval = 0.015
    private static let holdDelay: TimeInterval = 0.45
    private static let idleHoverPollInterval: TimeInterval = 0.25
    private static let hoverPollInterval: TimeInterval = 0.06
    private static let hoverDelay: TimeInterval = 0.65
    // Mirrored status items require global press-origin travel, not one window's bounds.
    private static let pressTravelTolerance: CGFloat = 16

    let popover: NSPopover
    let preview = NSButton(frame: NSRect(x: 40, y: 70, width: 96, height: 96))
    let statusLine = NSTextField(labelWithString: "")
    let versionLine = NSTextField(labelWithString: "")
    let infoItem = NSButton(frame: NSRect(x: 144, y: 146, width: 20, height: 20))
    let cornerItem = NSButton(frame: NSRect(x: 12, y: 146, width: 20, height: 20))
    let showLogItem = NSButton(frame: NSRect(x: 12, y: 18, width: 94, height: 24))
    let quitItem = NSButton(frame: NSRect(x: 112, y: 18, width: 48, height: 24))
    let button: NSButton
    private let item: NSStatusItem?
    private let emit: (NativeIntent) -> Void
    private let terminate: () -> Void
    private let openURL: (URL) -> Bool
    private let displaySurfaces: Bool
    private let currentApplication: () -> URL
    private let pressedMouseButtons: () -> Int
    private let mouseLocation: () -> NSPoint
    private let uptime: () -> TimeInterval
    private let orderStatusHover: @MainActor (NSPanel) -> Void
    private let scheduleHoverTimer: @MainActor (Timer) -> Void
    private let settingsWindow: @MainActor () -> SettingsWindowAnchor?
    private let beginSetupDrag: ((ApplicationIconDragView, NSEvent, NSDraggingItem) -> Void)?
    private let images: [String: NSImage]
    private var hasProjection = false
    private var toggleEnabled = false
    private var activePress: StatusPress?
    private var lastPressTimestamp: TimeInterval?
    private var lastPressWindow: Int?
    private var transientCloseDown: NSEvent?
    private var pressTimer: Timer?
    private var hoverTimer: Timer?
    private var hoverStarted: TimeInterval?
    private var hoverPanel: StatusHoverPanel?
    private var hoverRows: [StatusHoverRow] = []
    private var canInspectCorners = false
    private var hoverQuit: HoverQuit?
    private var eventMonitor: Any?
    private(set) var menuAnchor: NSRect?
    private(set) var logWindow: NSWindow?
    private(set) var logTable: LogTable?
    private var logLoad: Task<Void, Never>?
    private(set) var setupWindow: NSWindow?
    private(set) var setupIcon: ApplicationIconDragView?
    private(set) var setupInstruction: NSTextField?
    private(set) var setupMessage: NSTextField?
    private var setupSession: UInt64?

    init(
        assets: URL?, displaySurfaces: Bool = true, popover suppliedPopover: NSPopover? = nil,
        makeStatusButton: ((CGFloat) -> (NSStatusItem?, NSButton?))? = nil,
        openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        currentApplication: @escaping () -> URL = { Bundle.main.bundleURL },
        pressedMouseButtons: @escaping () -> Int = { NSEvent.pressedMouseButtons },
        mouseLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation },
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        orderStatusHover: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() },
        scheduleHoverTimer: @escaping @MainActor (Timer) -> Void = { RunLoop.main.add($0, forMode: .common) },
        settingsWindow: @escaping @MainActor () -> SettingsWindowAnchor? = { SettingsWindowAnchor.current() },
        beginSetupDrag: ((ApplicationIconDragView, NSEvent, NSDraggingItem) -> Void)? = nil,
        emit: @escaping (NativeIntent) -> Void, terminate: @escaping () -> Void
    ) throws {
        self.emit = emit
        self.terminate = terminate
        self.openURL = openURL
        self.displaySurfaces = displaySurfaces
        self.currentApplication = currentApplication
        self.pressedMouseButtons = pressedMouseButtons
        self.mouseLocation = mouseLocation
        self.uptime = uptime
        self.orderStatusHover = orderStatusHover
        self.scheduleHoverTimer = scheduleHoverTimer
        self.settingsWindow = settingsWindow
        self.beginSetupDrag = beginSetupDrag
        self.popover = suppliedPopover ?? NSPopover()
        let factory = makeStatusButton ?? { width in
            if displaySurfaces {
                let item = NSStatusBar.system.statusItem(withLength: width)
                return (item, item.button)
            }
            let thickness = NSStatusBar.system.thickness
            let length = width == NSStatusItem.squareLength ? thickness : width
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: length, height: thickness))
            button.isBordered = false
            return (nil, button)
        }
        let (item, button) = factory(Self.statusWidth)
        guard let button else {
            if let item { NSStatusBar.system.removeStatusItem(item) }
            emit(.rendererFailed)
            throw MenuViewFailure.statusButtonUnavailable
        }
        self.item = item
        self.button = button
        var images: [String: NSImage] = [:]
        for (name, logical) in [
            ("menu-off", 24), ("menu-on", 24), ("menu-error", 24),
            ("preview-off", 96), ("preview-on", 96), ("preview-error", 96),
        ] {
            let size = NSSize(width: CGFloat(logical), height: CGFloat(logical))
            let image = NSImage(size: size)
            for suffix in ["", "@2x"] {
                guard let url = assets?.appendingPathComponent(name + suffix + ".png") else {
                    emit(.rendererFailed)
                    throw MenuViewFailure.assetsUnavailable
                }
                let data: Data
                do {
                    data = try Data(contentsOf: url)
                } catch {
                    emit(.rendererFailed)
                    throw error
                }
                let pixels = suffix.isEmpty ? logical : logical * 2
                guard let representation = NSBitmapImageRep(data: data),
                      representation.pixelsWide == pixels, representation.pixelsHigh == pixels
                else {
                    emit(.rendererFailed)
                    throw MenuViewFailure.assetsUnavailable
                }
                representation.size = size
                image.addRepresentation(representation)
            }
            image.isTemplate = true
            if image.representations.count == 2 { images[name] = image }
        }
        self.images = images
        super.init()
        let content = MenuContentView(frame: NSRect(x: 0, y: 0, width: 176, height: 168))
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.contentSize = content.frame.size
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        preview.setButtonType(.momentaryChange)
        preview.isBordered = false
        preview.setAccessibilityRole(.button)
        preview.imagePosition = .imageOnly
        preview.imageScaling = .scaleProportionallyDown
        preview.target = self
        preview.action = #selector(cyclePreview)
        statusLine.frame = NSRect(x: 12, y: 46, width: 152, height: 20)
        statusLine.alignment = .center
        statusLine.font = .systemFont(ofSize: 13, weight: .semibold)
        versionLine.frame = NSRect(x: 12, y: 3, width: 152, height: 11)
        versionLine.font = .monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        versionLine.textColor = .secondaryLabelColor
        for (control, symbol) in [(infoItem, "info.circle"), (cornerItem, "arrow.down.to.line")] {
            control.isBordered = false
            control.imagePosition = .imageOnly
            control.imageScaling = .scaleProportionallyDown
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .bold)) else {
                emit(.rendererFailed)
                throw MenuViewFailure.assetsUnavailable
            }
            control.image = image
        }
        infoItem.contentTintColor = .systemBlue
        infoItem.target = self
        infoItem.action = #selector(showInfo)
        cornerItem.target = self
        cornerItem.action = #selector(activateCorners)
        for child in [preview, statusLine, showLogItem, quitItem, versionLine, infoItem, cornerItem] {
            content.addSubview(child)
        }
        showLogItem.bezelStyle = .rounded
        quitItem.bezelStyle = .rounded
        showLogItem.keyEquivalent = "l"
        quitItem.keyEquivalent = "q"
        showLogItem.nextKeyView = quitItem
        quitItem.nextKeyView = preview
        preview.nextKeyView = infoItem
        infoItem.nextKeyView = cornerItem
        cornerItem.nextKeyView = showLogItem
        content.nextKeyView = preview
        showLogItem.target = self
        showLogItem.action = #selector(showLog)
        quitItem.target = self
        quitItem.action = #selector(quit)
        let pointer = StatusPointerCell(textCell: "")
        pointer.setButtonType(.momentaryChange)
        pointer.isBordered = false
        pointer.down = { [weak self] event in
            _ = self?.routePointer(event, fromButton: true)
        }
        pointer.finish = { [weak self] _, released in
            guard let self else { return }
            if released {
                self.button.highlight(self.activePress != nil)
            } else {
                self.cancelPress()
            }
        }
        button.cell = pointer
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.target = self
        button.action = #selector(statusPressed)
        button.sendAction(on: [])
        button.toolTip = nil
        button.isEnabled = false
        // Forwarded status-window events need not be NSApplication.currentEvent.
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .otherMouseDown]
        ) { [weak self] event in
            let forward = MainActor.assumeIsolated {
                guard let self else { return true }
                return self.routePointer(event) != nil
            }
            return forward ? event : nil
        }
        if images.count != 6 {
            emit(.rendererFailed)
        }
    }

    deinit {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        pressTimer?.invalidate()
        hoverTimer?.invalidate()
    }

    private func setHoverCadence(_ interval: TimeInterval) {
        guard displaySurfaces, hoverQuit == nil, hoverTimer?.timeInterval != interval else { return }
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollStatusHover() }
        }
        timer.tolerance = interval / 10
        hoverTimer = timer
        scheduleHoverTimer(timer)
    }

    func suspendStatusHoverForQuit() {
        if hoverQuit == nil { hoverQuit = .requested }
        stopStatusHover()
    }

    func stopStatusHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hideStatusHover()
    }

    private func hideStatusHover() {
        hoverStarted = nil
        if let hoverPanel, hoverPanel.isVisible { hoverPanel.dismiss() }
        if hoverTimer != nil { setHoverCadence(Self.idleHoverPollInterval) }
    }

    private func pollStatusHover() {
        guard activePress == nil, !popover.isShown, let window = button.window,
              window.isVisible, !button.isHiddenOrHasHiddenAncestor else {
            hideStatusHover()
            return
        }
        let point = mouseLocation()
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        if let panel = hoverPanel, panel.isVisible {
            let otherPressOnTV = frame.contains(point) && (pressedMouseButtons() & ~0b11) != 0
            guard panel.contains(point, below: frame), !otherPressOnTV else {
                hideStatusHover()
                return
            }
        } else {
            guard frame.contains(point), pressedMouseButtons() == 0 else {
                hideStatusHover()
                return
            }
            let now = uptime()
            let started = hoverStarted ?? now
            hoverStarted = started
            setHoverCadence(Self.hoverPollInterval)
            guard now - started >= Self.hoverDelay else { return }
        }
        let anchor = NSPoint(x: frame.midX, y: frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) else {
            hideStatusHover()
            return
        }
        let panel = hoverPanel ?? StatusHoverPanel(rowCount: hoverRows.count) { [weak self] intent in
            guard let self else { return }
            self.hideStatusHover()
            self.emit(intent)
        }
        hoverPanel = panel
        if panel.place(rows: hoverRows, below: frame, in: screen.visibleFrame) {
            if !panel.isVisible {
                orderStatusHover(panel)
                if panel.isVisible && canInspectCorners { emit(.inspectCorners) }
            }
        } else {
            hideStatusHover()
        }
    }

    private func openMenu() {
        guard hasProjection else { return }
        hideStatusHover()
        emit(.queryCorners)
        menuAnchor = button.bounds
        transientCloseDown = nil
        if displaySurfaces {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        // AppKit can close a transient popover during dequeue, before the monitor or cell sees Down.
        let event = NSApplication.shared.currentEvent
        transientCloseDown = event?.type == .leftMouseDown ? event : nil
        return true
    }

    private func cancelPress() {
        pressTimer?.invalidate()
        pressTimer = nil
        activePress = nil
        button.highlight(false)
    }

    private func pollPress() {
        guard let press = activePress else { return }
        guard button.window?.windowNumber == press.window else {
            cancelPress()
            return
        }
        if pressedMouseButtons() & 1 == 0 {
            finishPress()
            return
        }
        let point = mouseLocation()
        if pressedMouseButtons() & 1 == 0 {
            finishPress()
            return
        }
        // Charge only travel observed while held, never movement after release.
        guard hypot(point.x - press.origin.x, point.y - press.origin.y) <= Self.pressTravelTolerance else {
            cancelPress()
            return
        }
        if uptime() - press.timestamp >= Self.holdDelay {
            cancelPress()
            openMenu()
        }
    }

    private func finishPress() {
        guard let press = activePress else { return }
        cancelPress()
        if button.window?.windowNumber == press.window, toggleEnabled {
            emit(.toggle)
        }
    }

    private func routePointer(_ event: NSEvent, fromButton: Bool = false) -> NSEvent? {
        let sameWindow = event.window != nil && event.window === button.window
        let location: NSPoint
        if fromButton, !sameWindow, let window = button.window {
            let screen = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            location = window.convertPoint(fromScreen: screen)
        } else {
            location = event.locationInWindow
        }
        let point = button.convert(location, from: nil)
        let inside = (sameWindow || fromButton) && button.bounds.contains(point)
        if event.type == .leftMouseUp, let timestamp = lastPressTimestamp,
           event.timestamp >= timestamp, event.windowNumber == lastPressWindow {
            return nil
        }
        guard activePress != nil || inside else { return event }
        switch event.type {
        case .leftMouseDown:
            guard inside, hasProjection else { return nil }
            let window = button.window?.windowNumber ?? event.windowNumber
            if lastPressTimestamp == event.timestamp, lastPressWindow == window { return nil }
            hideStatusHover()
            let controlClick = event.modifierFlags.contains(.control)
            let closedForDown = transientCloseDown?.timestamp == event.timestamp &&
                transientCloseDown?.windowNumber == event.windowNumber
            transientCloseDown = nil
            let dismissOnly = !controlClick && (popover.isShown || closedForDown)
            if !dismissOnly, let press = activePress, event.timestamp > press.timestamp {
                finishPress()
            }
            cancelPress()
            lastPressTimestamp = event.timestamp
            lastPressWindow = window
            if dismissOnly {
                if popover.isShown { popover.close() }
                return nil
            }
            activePress = StatusPress(
                window: window, origin: mouseLocation(), timestamp: event.timestamp
            )
            button.highlight(true)
            if controlClick {
                cancelPress()
                openMenu()
            } else {
                let timer = Timer(timeInterval: Self.pressPollInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.pollPress()
                    }
                }
                pressTimer = timer
                RunLoop.main.add(timer, forMode: .common)
                RunLoop.main.add(timer, forMode: .eventTracking)
            }
            return nil
        case .leftMouseDragged:
            return nil
        case .leftMouseUp:
            return nil
        case .rightMouseDown:
            hideStatusHover()
            cancelPress()
            return nil
        case .rightMouseUp:
            if inside { openMenu() }
            return nil
        case .otherMouseDown:
            if inside { hideStatusHover() }
            return event
        default:
            return event
        }
    }

    @objc private func cyclePreview() {
        if hasProjection && toggleEnabled { emit(.cyclePreview) }
    }

    @objc private func showInfo() { emit(.openInfo) }
    @objc private func activateCorners() { emit(.activateCorners) }

    @objc func showLog() {
        popover.performClose(nil)
        emit(.showLog)
    }
    @objc func quit() {
        suspendStatusHoverForQuit()
        popover.performClose(nil)
        emit(.quit)
    }
    @objc private func statusPressed() {
        guard activePress == nil else { return }
        guard (button.cell as? StatusPointerCell)?.performingClick == true else { return }
        hideStatusHover()
        if hasProjection && toggleEnabled { emit(.toggle) }
    }

    func render(text: [String: String], flags: [String: Bool], setup: SetupDelivery? = nil) {
        if flags["terminate"] == true {
            suspendStatusHoverForQuit()
            cancelPress()
            hasProjection = false
            stopSetup()
            hideLog()
            terminate()
            return
        }
        guard let status = text["status"], let asset = text["icon_asset"], let previewAsset = text["preview_asset"],
              let badge = text["badge"], let accessible = text["accessibility"],
              let showLog = text["show_log"], let quit = text["quit"], let openMenu = text["open_menu"],
              let cycle = text["cycle_preview"],
              let version = text["version"], let infoLabel = text["info_label"],
              let infoHelp = text["info_help"],
              text["error"] != nil, let tooltip = text["tooltip"],
              let logVisible = flags["log_visible"], let quitEnabled = flags["quit_enabled"],
              let toggleEnabled = flags["toggle_enabled"], let activateLog = flags["activate_log"]
        else {
            emit(.rendererFailed)
            return
        }
        guard let image = images[asset], let largeImage = images[previewAsset] else {
            emit(.rendererFailed)
            return
        }
        statusLine.stringValue = status
        statusLine.toolTip = tooltip
        statusLine.setAccessibilityHelp(tooltip)
        versionLine.stringValue = version
        infoItem.setAccessibilityLabel(infoLabel)
        infoItem.setAccessibilityHelp(infoHelp)
        infoItem.toolTip = infoHelp
        guard let cornerHelp = text["corner_help"],
              let protectionLabel = text["hover_protection_label"], let protection = text["hover_protection_value"],
              let cornerLabel = text["hover_corner_label"], let corners = text["hover_corner_value"],
              let versionLabel = text["hover_version_label"], let logLabel = text["hover_log_label"],
              let siteLabel = text["hover_site_label"],
              let installed = flags["corner_installed"], let enabled = flags["corner_on"] else {
            emit(.rendererFailed)
            return
        }
        guard let site = text["info_url"] else {
            emit(flags["open_info"] == true ? .infoFailed : .rendererFailed)
            return
        }
        canInspectCorners = flags["setup_enabled"] == true
        hoverRows = [
            StatusHoverRow(label: protectionLabel, value: protection),
            StatusHoverRow(label: cornerLabel, value: corners,
                           intent: !installed && canInspectCorners ? .openSetup : nil),
            StatusHoverRow(label: versionLabel, value: version),
            StatusHoverRow(label: logLabel, value: text["hover_log_value"] ?? showLog,
                           intent: .showLog, path: text["hover_log_path"]),
            StatusHoverRow(label: siteLabel, value: site, intent: .openInfo)
        ]
        cornerItem.setAccessibilityLabel(cornerHelp)
        cornerItem.setAccessibilityHelp(cornerHelp)
        cornerItem.toolTip = cornerHelp
        cornerItem.contentTintColor = installed ? (enabled ? .systemGreen : .secondaryLabelColor) : .systemBlue
        cornerItem.isEnabled = canInspectCorners
        showLogItem.title = showLog
        showLogItem.isEnabled = true
        quitItem.title = quit
        quitItem.isEnabled = quitEnabled
        let quitWidth = max(44, ceil(quitItem.fittingSize.width))
        let contentWidth = max(176, ceil((30 + showLogItem.fittingSize.width + quitWidth) / 2) * 2)
        let showWidth = contentWidth - 30 - quitWidth
        guard let content = popover.contentViewController?.view else {
            emit(.rendererFailed)
            return
        }
        content.frame.size = NSSize(width: contentWidth, height: 168)
        popover.contentSize = content.frame.size
        preview.frame.origin.x = (contentWidth - 96) / 2
        statusLine.frame.size.width = contentWidth - 24
        showLogItem.frame.size.width = showWidth
        quitItem.frame = NSRect(x: 12 + showWidth + 6, y: 18, width: quitWidth, height: 24)
        infoItem.frame.origin.x = contentWidth - 32
        versionLine.frame.size.width = contentWidth - 24
        if self.toggleEnabled && !toggleEnabled {
            cancelPress()
        }
        self.toggleEnabled = toggleEnabled
        preview.isEnabled = toggleEnabled
        hasProjection = true
        button.isEnabled = true
        if button.image !== image { button.image = image }
        if preview.image !== largeImage { preview.image = largeImage }
        preview.setAccessibilityLabel(cycle)
        preview.setAccessibilityHelp(tooltip)
        preview.setAccessibilityValue(status)
        button.title = badge
        button.setAccessibilityHelp(tooltip)
        button.setAccessibilityLabel(accessible)
        button.setAccessibilityValue(status)
        if !quitEnabled {
            hoverQuit = .admitted
            stopStatusHover()
        } else {
            // Rust can repeat the previous failure until it admits the next Quit.
            if hoverQuit == .admitted && flags["termination_failed"] == true { hoverQuit = nil }
            if hoverTimer == nil { setHoverCadence(Self.idleHoverPollInterval) }
        }
        button.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: openMenu, handler: { [weak self] in
                guard let self else { return false }
                self.openMenu()
                return true
            })
        ])
        if flags["open_info"] == true {
            guard site == "https://ai2sw.info", let url = URL(string: site) else {
                emit(.infoFailed)
                return
            }
            emit(openURL(url) ? .infoOpened : .infoFailed)
        }
        if logVisible && activateLog {
            openLog(text)
        } else if !logVisible {
            hideLog()
        }
        if flags["setup_visible"] == true {
            presentSetup(text: text, open: flags["open_setup"] == true, delivery: setup)
        } else {
            stopSetup()
        }
    }

    private func stopSetup() {
        setupSession = nil
        setupWindow?.orderOut(nil)
    }

    private func presentSetup(text: [String: String], open: Bool, delivery: SetupDelivery?) {
        guard let value = text["setup_session"], let session = UInt64(value),
              let instruction = text["setup_instruction"], let dragLabel = text["setup_drag_label"],
              let message = text["setup_message"], let title = text["setup_title"] else {
            emit(.rendererFailed)
            return
        }
        if open {
            if let delivery, !delivery.begin() {
                stopSetup()
                return
            }
            stopSetup()
            popover.performClose(nil)
            let app = currentApplication().standardizedFileURL
            guard app.isFileURL, app.pathExtension == "app",
                  let target = text["setup_url"],
                  target == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
                  let url = URL(string: target) else {
                emit(.setupOpened(session: session, opened: false))
                return
            }
            let window = EscapeCloseWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 440),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.delegate = self
            let heading = NSTextField(wrappingLabelWithString: instruction)
            heading.font = .systemFont(ofSize: 16, weight: .semibold)
            heading.alignment = .center
            let status = NSTextField(wrappingLabelWithString: message)
            status.font = .systemFont(ofSize: 13)
            status.isEditable = false
            status.isSelectable = false
            status.setAccessibilityElement(true)
            let icon = ApplicationIconDragView(applicationURL: app, beginDrag: beginSetupDrag)
            icon.setAccessibilityLabel(dragLabel)
            icon.setAccessibilityHelp(instruction)
            for child in [heading, icon] { window.contentView?.addSubview(child) }
            setupWindow = window
            setupInstruction = heading
            setupMessage = status
            setupIcon = icon
            setupSession = session
            window.title = title
            let opened = openURL(url)
            layoutSetup(anchor: opened ? settingsWindow() : nil)
            if delivery?.isCancelled == true {
                stopSetup()
            } else if displaySurfaces {
                window.orderFrontRegardless()
                if NSApplication.shared.isActive {
                    window.makeKey()
                }
            }
            emit(.setupOpened(session: session, opened: opened))
        }
        if setupSession == session {
            setupWindow?.title = title
            setupInstruction?.stringValue = instruction
            setupMessage?.stringValue = message
            if !open { layoutSetup(anchor: settingsWindow()) }
        }
    }

    private func layoutSetup(anchor: SettingsWindowAnchor?) {
        guard let window = setupWindow, let heading = setupInstruction,
              let status = setupMessage, let drag = setupIcon,
              let headingFont = heading.font, let statusFont = status.font else {
            emit(.rendererFailed)
            return
        }
        let width = anchor?.contentWidth ?? 460
        let inner = width - 40
        func height(_ label: NSTextField, font: NSFont) -> CGFloat {
            let text = NSAttributedString(string: label.stringValue, attributes: [.font: font])
            return ceil(text.boundingRect(with: NSSize(width: inner, height: .greatestFiniteMagnitude),
                                          options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 4
        }
        let hasFailure = !status.stringValue.isEmpty
        status.isHidden = !hasFailure
        if hasFailure {
            if status.superview == nil { window.contentView?.addSubview(status) }
            status.frame = NSRect(x: 20, y: 20, width: inner, height: height(status, font: statusFont))
        } else {
            status.removeFromSuperview()
            status.frame = .zero
        }
        drag.frame = NSRect(x: 20, y: hasFailure ? status.frame.maxY + 12 : 20, width: inner, height: 312)
        drag.needsLayout = true
        drag.layoutSubtreeIfNeeded()
        heading.frame = NSRect(x: 20, y: drag.frame.maxY + 12, width: inner, height: height(heading, font: headingFont))
        window.setContentSize(NSSize(width: width, height: heading.frame.maxY + 20))
        if let frame = anchor?.frame(height: window.frame.height) {
            window.setFrame(frame, display: false)
        } else if displaySurfaces {
            window.center()
        }
    }

    private func openLog(_ text: [String: String]) {
        logLoad?.cancel()
        logLoad = nil
        let notice = text["log_error"]
        guard let path = text["log_path"] else {
            presentLog(title: "ai2sw.log", index: nil, notice: notice ?? "No readable log is available.")
            return
        }
        let title = (path as NSString).lastPathComponent
        guard let bytes = text["log_bytes"].flatMap(UInt64.init),
              let device = text["log_device"].flatMap(UInt64.init),
              let inode = text["log_inode"].flatMap(UInt64.init) else {
            emit(.logReadFailed)
            presentLog(title: title, index: nil, notice: "The log could not be read.")
            return
        }
        let snapshot = LogFileSnapshot(path: path, bytes: bytes, device: device, inode: inode)
        let work = Task.detached(priority: .userInitiated) { try LogFileIndex(snapshot) }
        logLoad = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await work.result
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.logLoad = nil
            switch result {
            case .success(let index):
                self.presentLog(title: title, index: index, notice: notice)
            case .failure:
                self.emit(.logReadFailed)
                self.presentLog(title: title, index: nil, notice: "The log could not be read.")
            }
        }
    }

    private func hideLog() {
        logLoad?.cancel()
        logLoad = nil
        logWindow?.orderOut(nil)
        if logTable?.numberOfRows ?? 0 > 0 {
            logTable?.display(index: nil, message: nil)
        }
    }

    private func presentLog(title: String, index: LogFileIndex?, notice: String?) {
        if logWindow == nil {
            let window = EscapeCloseWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
            )
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 320, height: 180)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
            scroll.autoresizingMask = [.width, .height]
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            let table = LogTable { [weak self] in self?.emit(.logReadFailed) }
            scroll.documentView = table
            window.contentView = scroll
            logWindow = window
            logTable = table
        }
        logWindow?.title = title
        logWindow?.subtitle = index == nil ? "" : (notice ?? "")
        logTable?.display(index: index, message: index == nil ? notice : nil)
        if displaySurfaces {
            if #available(macOS 14.0, *) {
                NSApplication.shared.activate()
            } else {
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            logWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === setupWindow {
            if let session = setupSession {
                // Retire the session now. The Rust render hides the window.
                setupSession = nil
                emit(.closeSetup(session: session))
            }
        } else if sender === logWindow {
            logLoad?.cancel()
            logLoad = nil
            emit(.closeLog)
        }
        return false
    }
}
// end MenuBarController.swift
