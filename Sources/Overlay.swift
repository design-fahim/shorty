import AppKit
import Foundation

enum ShotAction {
    case upload(pngData: Data, image: NSImage)
    case copy(image: NSImage)
    case save(pngData: Data)
    case print(image: NSImage)
    case cancelled
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class OverlayController {
    private var window: NSWindow?
    private let frozen: FrozenScreen
    private let onFinish: (ShotAction) -> Void

    init(frozen: FrozenScreen, onFinish: @escaping (ShotAction) -> Void) {
        self.frozen = frozen
        self.onFinish = onFinish
    }

    func show() {
        let screen = frozen.screen
        let window = OverlayWindow(contentRect: screen.frame, styleMask: .borderless,
                                   backing: .buffered, defer: false)
        window.setFrame(screen.frame, display: false)
        window.level = .screenSaver
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = CaptureView(frozen: frozen) { [weak self] action in
            self?.close()
            self?.onFinish(action)
        }
        window.contentView = view
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    private func close() {
        NSColorPanel.shared.close()
        NSColorPanel.shared.level = .normal
        window?.orderOut(nil)
        window = nil
    }
}

// MARK: - Capture + annotation view

final class CaptureView: NSView, NSTextFieldDelegate {
    private let frozen: FrozenScreen
    private let onFinish: (ShotAction) -> Void

    private var selection: CGRect?
    private var selectionFinalized = false
    private var annotations: [Annotation] = []
    private var preview: Annotation?
    private var tool: Tool = .none
    private var color: NSColor = .systemRed
    private let lineWidth: CGFloat = 3

    private enum DragMode {
        case none, selecting, drawing, moving
        case resizing(handle: Int)
    }
    private var dragMode: DragMode = .none
    private var dragStart: CGPoint = .zero
    private var selectionAtDragStart: CGRect = .zero
    private var currentPoints: [CGPoint] = []
    private var textField: NSTextField?
    private var textOrigin: CGPoint = .zero

    private let toolsBar = NSView()
    private let actionsBar = NSView()
    private var toolButtons: [Tool: NSButton] = [:]
    private var colorButton: NSButton?

    init(frozen: FrozenScreen, onFinish: @escaping (ShotAction) -> Void) {
        self.frozen = frozen
        self.onFinish = onFinish
        super.init(frame: CGRect(origin: .zero, size: frozen.screen.frame.size))
        wantsLayer = true
        styleBar(toolsBar)
        styleBar(actionsBar)
        addSubview(toolsBar)
        addSubview(actionsBar)
        buildToolbars()
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    // MARK: Toolbars (Lightshot-style: tools right, actions bottom)

    private func styleBar(_ bar: NSView) {
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        bar.layer?.cornerRadius = 10
        bar.layer?.shadowColor = NSColor.black.cgColor
        bar.layer?.shadowOpacity = 0.25
        bar.layer?.shadowRadius = 6
        bar.layer?.shadowOffset = CGSize(width: 0, height: -2)
        bar.isHidden = true
    }

    private func makeButton(symbol: String, tooltip: String,
                            action: Selector) -> NSButton {
        let button = NSButton(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = NSColor.white.withAlphaComponent(0.82)
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        return button
    }

    private func buildToolbars() {
        let toolDefs: [(Tool, String, String)] = [
            (.pen, "pencil.tip", "Pen — আঁকো"),
            (.line, "line.diagonal", "Line"),
            (.arrow, "arrow.up.right", "Arrow"),
            (.rectangle, "rectangle", "Rectangle"),
            (.marker, "highlighter", "Marker"),
            (.text, "character.textbox", "Text — লেখো"),
        ]
        // Visual order top→bottom: pen, line, arrow, rectangle, marker,
        // text, color, undo. (AppKit y grows upward, so place from the top.)
        let rowHeight: CGFloat = 38
        let totalRows = toolDefs.count + 2
        let barHeight = CGFloat(totalRows) * rowHeight + 8
        func rowY(_ row: Int) -> CGFloat {
            barHeight - CGFloat(row + 1) * rowHeight - 2
        }
        for (index, (tool, symbol, tooltip)) in toolDefs.enumerated() {
            let button = makeButton(symbol: symbol, tooltip: tooltip,
                                    action: #selector(toolButtonClicked(_:)))
            button.tag = index
            button.frame.origin = CGPoint(x: 4, y: rowY(index))
            toolsBar.addSubview(button)
            toolButtons[tool] = button
        }
        let colorBtn = NSButton(frame: CGRect(
            x: 9, y: rowY(toolDefs.count) + 5, width: 26, height: 26))
        colorBtn.isBordered = false
        colorBtn.wantsLayer = true
        colorBtn.layer?.cornerRadius = 5
        colorBtn.layer?.backgroundColor = color.cgColor
        colorBtn.layer?.borderWidth = 1
        colorBtn.layer?.borderColor = NSColor(white: 0.8, alpha: 1).cgColor
        colorBtn.toolTip = "Color বাছো"
        colorBtn.target = self
        colorBtn.action = #selector(colorButtonClicked)
        toolsBar.addSubview(colorBtn)
        colorButton = colorBtn

        let undo = makeButton(symbol: "arrow.uturn.backward", tooltip: "Undo (⌘Z)",
                              action: #selector(undoClicked))
        undo.frame.origin = CGPoint(x: 4, y: rowY(toolDefs.count + 1))
        toolsBar.addSubview(undo)
        toolsBar.frame = CGRect(x: 0, y: 0, width: 44, height: barHeight)

        let actionDefs: [(String, String, Selector)] = [
            ("link", "Upload & copy link — Google Drive (Return)", #selector(uploadClicked)),
            ("doc.on.doc", "Copy image (⌘C)", #selector(copyClicked)),
            ("square.and.arrow.down", "Save PNG (⌘S)", #selector(saveClicked)),
            ("printer", "Print", #selector(printClicked)),
            ("xmark", "বাতিল (Esc)", #selector(closeClicked)),
        ]
        var x: CGFloat = 4
        for (symbol, tooltip, action) in actionDefs {
            let button = makeButton(symbol: symbol, tooltip: tooltip, action: action)
            button.frame.origin = CGPoint(x: x, y: 4)
            actionsBar.addSubview(button)
            x += 38
        }
        actionsBar.frame = CGRect(x: 0, y: 0, width: x, height: 44)
    }

    private func layoutToolbars() {
        guard let selection, selectionFinalized else {
            toolsBar.isHidden = true
            actionsBar.isHidden = true
            return
        }
        toolsBar.isHidden = false
        actionsBar.isHidden = false

        var toolsX = selection.maxX + 8
        if toolsX + toolsBar.frame.width > bounds.width - 4 {
            toolsX = selection.maxX - toolsBar.frame.width - 8
        }
        let toolsY = min(max(selection.midY - toolsBar.frame.height / 2, 4),
                         bounds.height - toolsBar.frame.height - 4)
        toolsBar.frame.origin = CGPoint(x: max(toolsX, 4), y: toolsY)

        var actionsY = selection.minY - actionsBar.frame.height - 8
        if actionsY < 4 { actionsY = selection.minY + 8 }
        let actionsX = min(max(selection.maxX - actionsBar.frame.width, 4),
                           bounds.width - actionsBar.frame.width - 4)
        actionsBar.frame.origin = CGPoint(x: actionsX, y: actionsY)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // y-up NSView: CGImage draws upright with no transform (Claude review).
        context.draw(frozen.image, in: bounds)

        // Dim everything outside the selection.
        let dimPath = CGMutablePath()
        dimPath.addRect(bounds)
        if let selection { dimPath.addRect(selection) }
        context.saveGState()
        context.addPath(dimPath)
        context.clip(using: .evenOdd)
        context.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.fill(bounds)
        context.restoreGState()

        guard let selection else {
            drawHint(in: context)
            return
        }

        // Annotations, clipped to the selection.
        context.saveGState()
        context.clip(to: selection)
        for annotation in annotations { annotation.draw(in: context) }
        preview?.draw(in: context)
        context.restoreGState()

        // Dashed border + handles.
        context.saveGState()
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [6, 4])
        context.stroke(selection.insetBy(dx: 0.5, dy: 0.5))
        context.setLineDash(phase: 0, lengths: [])
        if selectionFinalized {
            for handle in handlePoints(for: selection) {
                let rect = CGRect(x: handle.x - 4, y: handle.y - 4, width: 8, height: 8)
                context.setFillColor(NSColor.white.cgColor)
                context.fill(rect)
                context.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
                context.stroke(rect)
            }
        }
        context.restoreGState()

        drawSizeLabel(for: selection)
    }

    private func drawHint(in context: CGContext) {
        let text = "Drag করে screenshot-এর area select করো  ·  Esc = বাতিল"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let rect = CGRect(x: bounds.midX - size.width / 2 - 16,
                          y: bounds.height - 90,
                          width: size.width + 32, height: size.height + 18)
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil))
        context.fillPath()
        (text as NSString).draw(
            at: CGPoint(x: rect.minX + 16, y: rect.minY + 9), withAttributes: attributes)
        context.restoreGState()
    }

    private func drawSizeLabel(for selection: CGRect) {
        let text = "\(Int(selection.width))×\(Int(selection.height))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        var origin = CGPoint(x: selection.minX, y: selection.maxY + 6)
        if origin.y + size.height + 8 > bounds.height {
            origin.y = selection.maxY - size.height - 14
        }
        let rect = CGRect(x: origin.x, y: origin.y,
                          width: size.width + 12, height: size.height + 6)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.75).cgColor)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.fillPath()
        (text as NSString).draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + 3),
                                withAttributes: attributes)
        context.restoreGState()
    }

    private func handlePoints(for rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.midY),
        ]
    }

    // MARK: Mouse

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseDown(with event: NSEvent) {
        commitTextField()
        let point = convert(event.locationInWindow, from: nil)
        if (!toolsBar.isHidden && toolsBar.frame.contains(point)) ||
           (!actionsBar.isHidden && actionsBar.frame.contains(point)) { return }
        dragStart = point

        if selectionFinalized, let selection {
            if let handle = handlePoints(for: selection).firstIndex(where: {
                abs($0.x - point.x) <= 8 && abs($0.y - point.y) <= 8
            }) {
                dragMode = .resizing(handle: handle)
                selectionAtDragStart = selection
                return
            }
            if selection.contains(point) {
                if tool == .text {
                    placeTextField(at: point)
                    dragMode = .none
                    return
                }
                if tool != .none {
                    dragMode = .drawing
                    currentPoints = [point]
                    updatePreview(to: point)
                    return
                }
                dragMode = .moving
                selectionAtDragStart = selection
                return
            }
            // Clicked outside: start a fresh selection, old marks go with it.
            annotations.removeAll()
            preview = nil
        }
        selection = CGRect(origin: point, size: .zero)
        selectionFinalized = false
        dragMode = .selecting
        layoutToolbars()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .selecting:
            let clamped = CGPoint(x: min(max(point.x, 0), bounds.width),
                                  y: min(max(point.y, 0), bounds.height))
            selection = CGRect(
                x: min(dragStart.x, clamped.x), y: min(dragStart.y, clamped.y),
                width: abs(clamped.x - dragStart.x), height: abs(clamped.y - dragStart.y))
        case .drawing:
            currentPoints.append(point)
            updatePreview(to: point)
        case .moving:
            let delta = CGPoint(x: point.x - dragStart.x, y: point.y - dragStart.y)
            var moved = selectionAtDragStart.offsetBy(dx: delta.x, dy: delta.y)
            moved.origin.x = min(max(moved.origin.x, 0), bounds.width - moved.width)
            moved.origin.y = min(max(moved.origin.y, 0), bounds.height - moved.height)
            selection = moved
            layoutToolbars()
        case .resizing(let handle):
            selection = resized(selectionAtDragStart, handle: handle, to: point)
            layoutToolbars()
        case .none:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .selecting:
            if let selection, selection.width >= 8, selection.height >= 8 {
                selectionFinalized = true
            } else {
                selection = nil
            }
            layoutToolbars()
        case .drawing:
            if let preview { annotations.append(preview) }
            preview = nil
        default:
            break
        }
        dragMode = .none
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        if selection != nil {
            selection = nil
            selectionFinalized = false
            annotations.removeAll()
            layoutToolbars()
            needsDisplay = true
        } else {
            onFinish(.cancelled)
        }
    }

    private func resized(_ rect: CGRect, handle: Int, to point: CGPoint) -> CGRect {
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        switch handle {
        case 0: minX = point.x; minY = point.y
        case 1: minY = point.y
        case 2: maxX = point.x; minY = point.y
        case 3: maxX = point.x
        case 4: maxX = point.x; maxY = point.y
        case 5: maxY = point.y
        case 6: minX = point.x; maxY = point.y
        case 7: minX = point.x
        default: break
        }
        let result = CGRect(x: min(minX, maxX), y: min(minY, maxY),
                            width: abs(maxX - minX), height: abs(maxY - minY))
        return result.intersection(bounds)
    }

    private func updatePreview(to point: CGPoint) {
        switch tool {
        case .pen:
            preview = .path(points: currentPoints, color: color, width: lineWidth, marker: false)
        case .marker:
            preview = .path(points: currentPoints, color: color, width: lineWidth, marker: true)
        case .line:
            preview = .line(from: dragStart, to: point, color: color, width: lineWidth, arrow: false)
        case .arrow:
            preview = .line(from: dragStart, to: point, color: color, width: lineWidth, arrow: true)
        case .rectangle:
            preview = .rectangle(rect: CGRect(
                x: min(dragStart.x, point.x), y: min(dragStart.y, point.y),
                width: abs(point.x - dragStart.x), height: abs(point.y - dragStart.y)),
                color: color, width: lineWidth)
        case .none, .text:
            preview = nil
        }
    }

    // MARK: Text tool

    private func placeTextField(at point: CGPoint) {
        textOrigin = point
        let field = NSTextField(frame: CGRect(x: point.x, y: point.y - 4, width: 240, height: 30))
        field.font = NSFont.boldSystemFont(ofSize: 20)
        field.textColor = color
        field.backgroundColor = NSColor.white.withAlphaComponent(0.85)
        field.isBordered = false
        field.focusRingType = .none
        field.delegate = self
        field.target = self
        field.action = #selector(commitTextField)
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
    }

    @objc private func commitTextField() {
        guard let field = textField else { return }
        let string = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !string.isEmpty {
            annotations.append(.text(string: string, at: textOrigin,
                                     color: color, fontSize: 20))
        }
        textField = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitTextField()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch (event.keyCode, flags) {
        case (53, _): // Esc
            if tool != .none { setTool(.none) } else { onFinish(.cancelled) }
        case (36, []): // Return = cloud upload, like Lightshot
            uploadClicked()
        case (6, .command): // ⌘Z
            undoClicked()
        case (8, .command): // ⌘C
            copyClicked()
        case (1, .command): // ⌘S
            saveClicked()
        case (51, []): // Delete removes last mark
            undoClicked()
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: Actions

    private func setTool(_ newTool: Tool) {
        tool = (tool == newTool) ? .none : newTool
        for (candidate, button) in toolButtons {
            button.layer?.backgroundColor = candidate == tool
                ? NSColor.controlAccentColor.cgColor
                : NSColor.clear.cgColor
            button.contentTintColor = candidate == tool
                ? NSColor.white : NSColor.white.withAlphaComponent(0.82)
        }
    }

    @objc private func toolButtonClicked(_ sender: NSButton) {
        let tools: [Tool] = [.pen, .line, .arrow, .rectangle, .marker, .text]
        setTool(tools[sender.tag])
    }

    @objc private func colorButtonClicked() {
        let panel = NSColorPanel.shared
        panel.color = color
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        color = sender.color
        colorButton?.layer?.backgroundColor = color.cgColor
    }

    @objc func copy(_ sender: Any?) { copyClicked() }
    @objc func undo(_ sender: Any?) { undoClicked() }

    @objc private func undoClicked() {
        if !annotations.isEmpty { annotations.removeLast() }
        needsDisplay = true
    }

    private func rendered() -> (image: NSImage, pngData: Data)? {
        commitTextField()
        guard let selection, selectionFinalized else { return nil }
        return ShotRenderer.render(frozen: frozen, selection: selection,
                                   annotations: annotations, viewSize: bounds.size)
    }

    @objc private func uploadClicked() {
        guard let shot = rendered() else { return }
        onFinish(.upload(pngData: shot.pngData, image: shot.image))
    }

    @objc private func copyClicked() {
        guard let shot = rendered() else { return }
        onFinish(.copy(image: shot.image))
    }

    @objc private func saveClicked() {
        guard let shot = rendered() else { return }
        onFinish(.save(pngData: shot.pngData))
    }

    @objc private func printClicked() {
        guard let shot = rendered() else { return }
        onFinish(.print(image: shot.image))
    }

    @objc private func closeClicked() {
        onFinish(.cancelled)
    }
}
