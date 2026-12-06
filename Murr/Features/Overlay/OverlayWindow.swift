import AppKit
import Carbon
import SwiftUI

@MainActor @Observable
final class OverlayMorphState {
    var isCanvasMode = false
    var progress: CGFloat = 1.0
    var expandedSize = CGSize(width: 580, height: 142)
    var expandedLocal = CGRect(x: 0, y: 0, width: 580, height: 142)
    var compactLocal = CGRect(x: 0, y: 0, width: 58, height: 30)
    var phase: MascotMorphPhase = .idle
}

@MainActor
final class OverlayWindow: NSObject, NSWindowDelegate {
    private static let frameKey = "FloatingCaptionFrame"
    private static let compactRightInset: CGFloat = 16
    private static let compactTopInset: CGFloat = 12
    private static let morphCanvasPadding: CGFloat = 28
    static let compactSize = NSSize(width: 58, height: 30)
    static let expandedMinSize = NSSize(width: 260, height: 82)

    private let controller: MurrController
    private let morphState = OverlayMorphState()
    private var window: NSWindow?
    private var expandedFrame: NSRect = .zero
    private var isCompact = false
    private var isMorphing = false
    private var morphGeneration = 0
    private var morphSettleTask: Task<Void, Never>?
    private var visibilityTask: Task<Void, Never>?
    var onUserHide: (() -> Void)?
    private(set) var visible = false

    init(controller: MurrController) {
        self.controller = controller
    }

    func show() {
        visibilityTask?.cancel()
        visibilityTask = nil
        let wasVisible = visible
        visible = true
        if window == nil { build() }
        apply()
        controller.live.setVisible(true)
        if !wasVisible {
            setCompact(controller.live.shouldShowCompactMascot, animated: false)
        }
        guard let panel = window else { return }
        let animateShow = !wasVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animateShow {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
    }

    func moveToNextDisplay() {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return }
        if !visible { show() }
        guard let panel = window as? FloatingCaptionPanel else { return }
        if isMorphing { finishMorph(on: panel) }
        let current = panel.screen ?? screens[0]
        let index = screens.firstIndex(of: current) ?? 0
        let targetScreen = screens[(index + 1) % screens.count]
        expandedFrame = Self.relocatedFrame(expandedFrame, from: current.visibleFrame, to: targetScreen.visibleFrame)
        morphState.expandedSize = expandedFrame.size
        let nextFrame = isCompact ? compactFrame(for: expandedFrame, on: targetScreen) : expandedFrame
        panel.setFrame(nextFrame, display: true)
        persistExpandedFrame()
    }

    func hide() {
        guard visible || window?.isVisible == true else { return }
        visible = false
        visibilityTask?.cancel()
        visibilityTask = nil
        if let panel = window as? FloatingCaptionPanel, isMorphing {
            finishMorph(on: panel)
        } else {
            saveFrame()
        }
        guard let panel = window, panel.isVisible else {
            controller.live.setVisible(false)
            return
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            panel.alphaValue = 1
            controller.live.setVisible(false)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            panel.animator().alphaValue = 0
        }
        visibilityTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(185))
            guard !Task.isCancelled, let self, !self.visible else { return }
            panel.orderOut(nil)
            panel.alphaValue = 1
            self.controller.live.setVisible(false)
            self.visibilityTask = nil
        }
    }

    func setCompact(_ compact: Bool, animated: Bool = true) {
        guard let panel = window as? FloatingCaptionPanel, isCompact != compact else { return }
        if compact, !isMorphing, panel.frame.width >= Self.expandedMinSize.width, panel.frame.height >= Self.expandedMinSize.height {
            expandedFrame = panel.frame
            persistExpandedFrame()
        }

        morphSettleTask?.cancel()
        morphSettleTask = nil
        isCompact = compact
        panel.isCompactMode = compact

        let expandedTarget = clampedExpandedFrame(expandedFrame, on: panel.screen)
        expandedFrame = expandedTarget
        let compactTarget = compactFrame(for: expandedTarget, on: panel.screen)
        let target = compact ? compactTarget : expandedTarget

        let shouldAnimate = animated && visible && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard shouldAnimate else {
            isMorphing = false
            morphGeneration &+= 1
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                morphState.isCanvasMode = false
                morphState.progress = compact ? 1.0 : 0.0
                morphState.expandedSize = expandedTarget.size
                morphState.phase = .idle
            }
            if compact {
                panel.minSize = Self.compactSize
                panel.styleMask.remove(.resizable)
            } else {
                panel.minSize = Self.expandedMinSize
                panel.styleMask.insert(.resizable)
            }
            panel.ignoresMouseEvents = false
            panel.hasShadow = true
            panel.setFrame(target, display: true)
            return
        }

        morphGeneration &+= 1
        let generation = morphGeneration
        let spring: Animation = compact
            ? .spring(response: 0.42, dampingFraction: 0.86)
            : .spring(response: 0.36, dampingFraction: 0.88)

        if !isMorphing {
            isMorphing = true
            let unionFrame = expandedTarget.union(compactTarget)
                .insetBy(dx: -Self.morphCanvasPadding, dy: -Self.morphCanvasPadding)
                .integral
            let expLocal = CGRect(
                x: expandedTarget.minX - unionFrame.minX,
                y: unionFrame.maxY - expandedTarget.maxY,
                width: expandedTarget.width,
                height: expandedTarget.height
            )
            let cmpLocal = CGRect(
                x: compactTarget.minX - unionFrame.minX,
                y: unionFrame.maxY - compactTarget.maxY,
                width: compactTarget.width,
                height: compactTarget.height
            )

            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                morphState.expandedSize = expandedTarget.size
                morphState.expandedLocal = expLocal
                morphState.compactLocal = cmpLocal
                morphState.progress = compact ? 0.0 : 1.0
                morphState.phase = compact ? .arrivingFromCaptions : .expandingToCaptions
                morphState.isCanvasMode = true
            }
            panel.minSize = Self.compactSize
            panel.styleMask.remove(.resizable)
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.setFrame(unionFrame, display: true)
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.contentView?.displayIfNeeded()

            DispatchQueue.main.async { [weak self] in
                guard let self, self.morphGeneration == generation else { return }
                withAnimation(spring) {
                    self.morphState.progress = compact ? 1.0 : 0.0
                }
            }
        } else {
            morphState.phase = compact ? .arrivingFromCaptions : .expandingToCaptions
            withAnimation(spring) {
                morphState.progress = compact ? 1.0 : 0.0
            }
        }

        let settleDelay = compact ? 500 : 440
        morphSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(settleDelay))
            guard !Task.isCancelled, let self, self.morphGeneration == generation,
                  let panel = self.window as? FloatingCaptionPanel else { return }
            self.finishMorph(on: panel)
        }
    }

    private func finishMorph(on panel: FloatingCaptionPanel) {
        morphSettleTask?.cancel()
        morphSettleTask = nil
        isMorphing = false
        let finalCompact = isCompact
        let finalFrame = finalCompact
            ? compactFrame(for: expandedFrame, on: panel.screen)
            : clampedExpandedFrame(expandedFrame, on: panel.screen)

        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            morphState.progress = finalCompact ? 1.0 : 0.0
            morphState.expandedSize = expandedFrame.size
            morphState.isCanvasMode = false
            if !finalCompact {
                morphState.phase = .idle
            }
        }

        if finalCompact {
            panel.minSize = Self.compactSize
            panel.styleMask.remove(.resizable)
        } else {
            panel.minSize = Self.expandedMinSize
            panel.styleMask.insert(.resizable)
            expandedFrame = finalFrame
            persistExpandedFrame()
        }

        panel.ignoresMouseEvents = false
        panel.hasShadow = true
        panel.setFrame(finalFrame, display: true)

        if finalCompact {
            let settleGeneration = morphGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard let self, self.morphGeneration == settleGeneration, self.isCompact else { return }
                self.morphState.phase = .idle
            }
        }
    }

    func apply() {
        guard let panel = window as? NSPanel else { return }
        let pinned = controller.preferences.pinned
        let wasFloating = panel.level == .floating || panel.isFloatingPanel
        panel.isFloatingPanel = pinned
        if pinned {
            panel.styleMask.insert(.nonactivatingPanel)
        } else {
            panel.styleMask.remove(.nonactivatingPanel)
        }
        panel.level = pinned ? .floating : .normal
        panel.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.canJoinAllSpaces]
        guard panel.isVisible else { return }
        if pinned {
            panel.orderFrontRegardless()
        } else if wasFloating {
            panel.orderBack(nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onUserHide?()
        hide()
        return false
    }

    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard let window, !isMorphing else { return }
        if isCompact {
            if let dragScreen = window.screen,
               let oldScreen = NSScreen.screens.first(where: { $0.frame.intersects(expandedFrame) }),
               dragScreen != oldScreen {
                expandedFrame = Self.relocatedFrame(expandedFrame, from: oldScreen.visibleFrame, to: dragScreen.visibleFrame)
                morphState.expandedSize = expandedFrame.size
                persistExpandedFrame()
            }
        } else if window.frame.width >= Self.expandedMinSize.width, window.frame.height >= Self.expandedMinSize.height {
            expandedFrame = window.frame
            morphState.expandedSize = window.frame.size
            persistExpandedFrame()
        }
    }

    private func persistExpandedFrame() {
        UserDefaults.standard.set(NSStringFromRect(expandedFrame), forKey: Self.frameKey)
    }

    static func relocatedFrame(_ frame: NSRect, from source: NSRect, to target: NSRect) -> NSRect {
        let width = min(frame.width, target.width)
        let height = min(frame.height, target.height)
        let horizontal = (frame.midX - source.minX) / max(1, source.width)
        let x = target.minX + target.width * horizontal - width / 2
        let y = target.minY + (frame.minY - source.minY)
        return NSRect(x: max(target.minX, min(target.maxX - width, x)),
                      y: max(target.minY, min(target.maxY - height, y)), width: width, height: height)
    }

    private func compactFrame(for expanded: NSRect, on screen: NSScreen?) -> NSRect {
        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(expanded) })
            ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else {
            return NSRect(
                x: (expanded.maxX - Self.compactSize.width).rounded(),
                y: (expanded.maxY - Self.compactSize.height).rounded(),
                width: Self.compactSize.width,
                height: Self.compactSize.height
            )
        }
        let x = max(visible.minX, (visible.maxX - Self.compactSize.width - Self.compactRightInset).rounded())
        let y = max(visible.minY, (visible.maxY - Self.compactSize.height - Self.compactTopInset).rounded())
        return NSRect(x: x, y: y, width: Self.compactSize.width, height: Self.compactSize.height)
    }

    private func clampedExpandedFrame(_ candidate: NSRect, on screen: NSScreen?) -> NSRect {
        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(candidate) })
            ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else { return candidate }
        let width = min(visible.width, max(Self.expandedMinSize.width, candidate.width))
        let height = min(visible.height, max(Self.expandedMinSize.height, candidate.height))
        let x = max(visible.minX, min(visible.maxX - width, candidate.minX))
        let y = max(visible.minY, min(visible.maxY - height, candidate.minY))
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func build() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 700)
        var savedExpanded = NSRect(x: screen.midX - 290, y: screen.minY + 55, width: 580, height: 142)
        if let saved = UserDefaults.standard.string(forKey: Self.frameKey) {
            let candidate = NSRectFromString(saved)
            if candidate.width >= Self.expandedMinSize.width, candidate.height >= Self.expandedMinSize.height,
               NSScreen.screens.contains(where: { $0.visibleFrame.intersection(candidate).width >= 80 && $0.visibleFrame.intersection(candidate).height >= 40 }) {
                savedExpanded = candidate
            }
        }
        expandedFrame = savedExpanded
        let targetScreen = NSScreen.screens.first(where: { $0.frame.intersects(savedExpanded) }) ?? NSScreen.main
        let startCompact = controller.live.shouldShowCompactMascot
        isCompact = startCompact
        morphState.expandedSize = savedExpanded.size
        morphState.progress = startCompact ? 1.0 : 0.0
        morphState.isCanvasMode = false
        let initialFrame = startCompact ? compactFrame(for: savedExpanded, on: targetScreen) : savedExpanded

        let pinned = controller.preferences.pinned
        var styleMask: NSWindow.StyleMask = [.borderless]
        if !startCompact { styleMask.insert(.resizable) }
        if pinned { styleMask.insert(.nonactivatingPanel) }
        let panel = FloatingCaptionPanel(contentRect: initialFrame, styleMask: styleMask,
                                         backing: .buffered, defer: false)
        panel.title = "Live Captions"
        panel.isCompactMode = startCompact
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = pinned
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = pinned
            ? [.canJoinAllSpaces, .fullScreenAuxiliary]
            : [.canJoinAllSpaces]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.setFrame(initialFrame, display: false)
        panel.acceptsMouseMovedEvents = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.tabbingMode = .disallowed
        panel.minSize = startCompact ? Self.compactSize : Self.expandedMinSize
        panel.level = pinned ? .floating : .normal
        let host = ResizeTrackingHostingView(rootView: CaptionOverlay(
            controller: controller,
            morph: morphState,
            pin: { [weak self] in self?.controller.preferences.pinned.toggle() },
            hide: { [weak self] in
                self?.onUserHide?()
                self?.hide()
            },
            setCompact: { [weak self] compact in self?.setCompact(compact) }
        ))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.onFinishResize = { [weak self] in self?.saveFrame() }
        panel.onCompactTap = { [weak self] in self?.controller.live.expandFromPeek() }
        panel.delegate = self
        window = panel
    }
}

private enum ResizeEdge: Equatable {
    case top, bottom, left, right
    case topLeft, topRight, bottomLeft, bottomRight

    var modifiesLeft: Bool { self == .left || self == .topLeft || self == .bottomLeft }
    var modifiesRight: Bool { self == .right || self == .topRight || self == .bottomRight }
    var modifiesTop: Bool { self == .top || self == .topLeft || self == .topRight }
    var modifiesBottom: Bool { self == .bottom || self == .bottomLeft || self == .bottomRight }

    static let edgeMargin: CGFloat = 7
    static let cornerMargin: CGFloat = 16

    static func detect(at point: NSPoint, in bounds: NSRect) -> Self? {
        guard bounds.insetBy(dx: -2, dy: -2).contains(point) else { return nil }
        // Keep the top-right pin/hide buttons clickable inside their 5pt inset
        let inControlCluster = point.x >= bounds.width - 58 && point.x <= bounds.width - 5
            && point.y >= bounds.height - 30 && point.y <= bounds.height - 5
        if inControlCluster { return nil }

        let nearLeft = point.x <= edgeMargin
        let nearRight = point.x >= bounds.width - edgeMargin
        let nearBottom = point.y <= edgeMargin
        let nearTop = point.y >= bounds.height - edgeMargin

        let inLeftCorner = point.x <= cornerMargin
        let inRightCorner = point.x >= bounds.width - cornerMargin
        let inBottomCorner = point.y <= cornerMargin
        let inTopCorner = point.y >= bounds.height - cornerMargin

        if (nearLeft && inTopCorner) || (nearTop && inLeftCorner) { return .topLeft }
        if (nearRight && inTopCorner) || (nearTop && inRightCorner) { return .topRight }
        if (nearLeft && inBottomCorner) || (nearBottom && inLeftCorner) { return .bottomLeft }
        if (nearRight && inBottomCorner) || (nearBottom && inRightCorner) { return .bottomRight }
        if nearLeft { return .left }
        if nearRight { return .right }
        if nearTop { return .top }
        if nearBottom { return .bottom }
        return nil
    }

    var bidirectionalCursor: NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch self {
            case .top: .top
            case .bottom: .bottom
            case .left: .left
            case .right: .right
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            return NSCursor.frameResize(position: position, directions: .all)
        }
        switch self {
        case .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight:
            return .resizeLeftRight
        case .top, .bottom:
            return .resizeUpDown
        }
    }
}

private final class ResizeTrackingHostingView<Content: View>: NSHostingView<Content> {
    private var hoverTracking: NSTrackingArea?
    private var cursorTracking: NSTrackingArea?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        if let cursorTracking { removeTrackingArea(cursorTracking) }

        let hover = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        let cursor = NSTrackingArea(
            rect: .zero,
            options: [.cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(hover)
        addTrackingArea(cursor)
        hoverTracking = hover
        cursorTracking = cursor
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        (window as? FloatingCaptionPanel)?.mouseEnteredPanel(at: event.locationInWindow)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        (window as? FloatingCaptionPanel)?.refreshCursor(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        (window as? FloatingCaptionPanel)?.mouseExitedPanel()
    }

    override func cursorUpdate(with event: NSEvent) {
        if let panel = window as? FloatingCaptionPanel, panel.applyCustomCursorIfNeeded(at: event.locationInWindow) {
            return
        }
        super.cursorUpdate(with: event)
    }
}

private final class FloatingCaptionPanel: NSPanel {
    private var dragStart: (pointer: NSPoint, window: NSPoint, isSpaceDrag: Bool)?
    private var compactDragMoved = false
    private var resizeStart: (edge: ResizeEdge, pointer: NSPoint, frame: NSRect)?
    private var showingCustomCursor = false
    private var localSpaceDown = false
    private var lastObservedSpace = false
    private var pointerInside = false
    private var spacePollTimer: Timer?
    private var keyMonitor: Any?
    var isCompactMode = false {
        didSet {
            if isCompactMode {
                resizeStart = nil
                if showingCustomCursor {
                    restoreDefaultCursorRects()
                }
            }
        }
    }
    var onFinishResize: (() -> Void)?
    var onCompactTap: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !isFloatingPanel }

    var isSpaceDragging: Bool { dragStart?.isSpaceDrag == true }

    var isSpacePressed: Bool {
        localSpaceDown
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Space))
            || CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space))
    }

    func mouseEnteredPanel(at windowPoint: NSPoint) {
        pointerInside = true
        installKeyMonitor()
        startSpacePolling()
        refreshCursor(at: windowPoint)
    }

    func mouseExitedPanel() {
        pointerInside = false
        stopSpacePolling()
        clearCustomCursorIfIdle()
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, event.keyCode == UInt16(kVK_Space), self.isVisible else { return event }
            let activeForPanel = self.pointerInside || self.isKeyWindow || self.isSpaceDragging
            guard activeForPanel else { return event }
            let down = event.type == .keyDown
            if self.localSpaceDown != down {
                self.localSpaceDown = down
                self.updateCursorState()
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func updateCursorState() {
        if let contentView {
            invalidateCursorRects(for: contentView)
        }
        let point = convertPoint(fromScreen: NSEvent.mouseLocation)
        refreshCursor(at: point)
    }

    private func startSpacePolling() {
        guard spacePollTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pointerInside else { return }
                let spaceNow = self.isSpacePressed
                if spaceNow != self.lastObservedSpace {
                    self.lastObservedSpace = spaceNow
                    self.updateCursorState()
                } else {
                    let point = self.convertPoint(fromScreen: NSEvent.mouseLocation)
                    self.refreshCursor(at: point)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        spacePollTimer = timer
    }

    private func stopSpacePolling() {
        spacePollTimer?.invalidate()
        spacePollTimer = nil
    }

    func refreshCursor(at windowPoint: NSPoint) {
        if isCompactMode {
            if dragStart != nil, compactDragMoved {
                applyCustomCursor(.closedHand)
            } else if showingCustomCursor {
                restoreDefaultCursorRects()
            }
            return
        }
        if let drag = dragStart, drag.isSpaceDrag {
            applyCustomCursor(.closedHand)
            return
        }
        if let active = resizeStart {
            applyCustomCursor(active.edge.bidirectionalCursor)
            return
        }
        if isSpacePressed, NSRect(origin: .zero, size: frame.size).contains(windowPoint) {
            applyCustomCursor(.openHand)
            return
        }
        if let edge = ResizeEdge.detect(at: windowPoint, in: NSRect(origin: .zero, size: frame.size)) {
            applyCustomCursor(edge.bidirectionalCursor)
        } else if showingCustomCursor {
            restoreDefaultCursorRects()
        }
    }

    func applyCustomCursorIfNeeded(at windowPoint: NSPoint) -> Bool {
        if isCompactMode {
            if dragStart != nil, compactDragMoved {
                applyCustomCursor(.closedHand)
                return true
            }
            return false
        }
        if let drag = dragStart, drag.isSpaceDrag {
            applyCustomCursor(.closedHand)
            return true
        }
        if let active = resizeStart {
            applyCustomCursor(active.edge.bidirectionalCursor)
            return true
        }
        if isSpacePressed, NSRect(origin: .zero, size: frame.size).contains(windowPoint) {
            applyCustomCursor(.openHand)
            return true
        }
        if let edge = ResizeEdge.detect(at: windowPoint, in: NSRect(origin: .zero, size: frame.size)) {
            applyCustomCursor(edge.bidirectionalCursor)
            return true
        }
        return false
    }

    func clearCustomCursorIfIdle() {
        guard resizeStart == nil, dragStart == nil, showingCustomCursor else { return }
        restoreDefaultCursorRects()
    }

    private func applyCustomCursor(_ cursor: NSCursor) {
        if !showingCustomCursor {
            showingCustomCursor = true
            if areCursorRectsEnabled {
                disableCursorRects()
            }
        }
        cursor.set()
    }

    private func restoreDefaultCursorRects() {
        showingCustomCursor = false
        if !areCursorRectsEnabled {
            enableCursorRects()
            resetCursorRects()
        }
        NSCursor.arrow.set()
    }

    override func orderOut(_ sender: Any?) {
        pointerInside = false
        localSpaceDown = false
        lastObservedSpace = false
        resizeStart = nil
        dragStart = nil
        if showingCustomCursor {
            restoreDefaultCursorRects()
        }
        stopSpacePolling()
        removeKeyMonitor()
        super.orderOut(sender)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown where event.keyCode == UInt16(kVK_Space):
            if !localSpaceDown {
                localSpaceDown = true
                updateCursorState()
            }
            return
        case .keyUp where event.keyCode == UInt16(kVK_Space):
            if localSpaceDown {
                localSpaceDown = false
                updateCursorState()
            }
            return
        case .mouseMoved:
            refreshCursor(at: event.locationInWindow)
        case .leftMouseDown:
            let point = event.locationInWindow
            if isCompactMode {
                let inCloseButton = point.x >= frame.width - 17 && point.y >= frame.height - 17
                if !inCloseButton {
                    dragStart = (screenPoint(for: event), frame.origin, false)
                    compactDragMoved = false
                    return
                }
                if !isKeyWindow { makeKey() }
                break
            }
            if isSpacePressed {
                dragStart = (screenPoint(for: event), frame.origin, true)
                updateCursorState()
                return
            }
            if let edge = ResizeEdge.detect(at: point, in: NSRect(origin: .zero, size: frame.size)) {
                resizeStart = (edge, screenPoint(for: event), frame)
                applyCustomCursor(edge.bidirectionalCursor)
                return
            }
            if point.y >= frame.height - 26, point.y < frame.height - ResizeEdge.edgeMargin,
               point.x > ResizeEdge.edgeMargin, point.x <= frame.width - 72 {
                dragStart = (screenPoint(for: event), frame.origin, false)
                return
            }
            if !isKeyWindow {
                makeKey()
            }
        case .leftMouseDragged:
            if let resize = resizeStart {
                let pointer = screenPoint(for: event)
                let dx = pointer.x - resize.pointer.x
                let dy = pointer.y - resize.pointer.y
                var next = resize.frame

                if resize.edge.modifiesLeft {
                    let maxLeft = resize.frame.maxX - minSize.width
                    let newMinX = min(maxLeft, resize.frame.minX + dx)
                    next.origin.x = newMinX
                    next.size.width = resize.frame.maxX - newMinX
                } else if resize.edge.modifiesRight {
                    next.size.width = max(minSize.width, resize.frame.width + dx)
                }

                if resize.edge.modifiesBottom {
                    let maxBottom = resize.frame.maxY - minSize.height
                    let newMinY = min(maxBottom, resize.frame.minY + dy)
                    next.origin.y = newMinY
                    next.size.height = resize.frame.maxY - newMinY
                } else if resize.edge.modifiesTop {
                    next.size.height = max(minSize.height, resize.frame.height + dy)
                }

                setFrame(next, display: true)
                applyCustomCursor(resize.edge.bidirectionalCursor)
                return
            }
            if let start = dragStart {
                let pointer = screenPoint(for: event)
                let dx = pointer.x - start.pointer.x
                let dy = pointer.y - start.pointer.y
                if isCompactMode, !compactDragMoved, hypot(dx, dy) < 3 {
                    return
                }
                compactDragMoved = true
                setFrameOrigin(NSPoint(x: start.window.x + dx, y: start.window.y + dy))
                if start.isSpaceDrag || isCompactMode {
                    applyCustomCursor(.closedHand)
                }
                return
            }
        case .leftMouseUp:
            if resizeStart != nil {
                resizeStart = nil
                onFinishResize?()
                updateCursorState()
                return
            }
            if dragStart != nil {
                let wasCompactTap = isCompactMode && !compactDragMoved
                dragStart = nil
                compactDragMoved = false
                if wasCompactTap {
                    onCompactTap?()
                } else {
                    onFinishResize?()
                }
                updateCursorState()
                return
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    private func screenPoint(for event: NSEvent) -> NSPoint {
        if event.window == nil { return NSEvent.mouseLocation }
        return convertPoint(toScreen: event.locationInWindow)
    }
}
