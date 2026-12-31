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
    private let playState = MascotPlayState()
    private var quips = MascotQuips()
    private var window: NSWindow?
    private var speechPanel: NSPanel?
    private var speechHostingView: NSHostingView<MascotSpeechBubbleView>?
    private var speechTailOnRight = true
    private var speechDismissTask: Task<Void, Never>?
    private var mouseMoveGlobalMonitor: Any?
    private var mouseMoveLocalMonitor: Any?
    private var lastMouseSampleTime: TimeInterval = 0
    private var dodgeBudget = 2
    private var dodgeCooldownUntil: TimeInterval = 0
    private var dodgeAnimatingUntil: TimeInterval = 0
    private var lastDodgeEndTime: TimeInterval = 0
    private var lastHoverQuipTime: TimeInterval = 0
    /// Where the mascot rested before its first playful dodge; it glides back here once play ends.
    private var dodgeHomeOrigin: NSPoint?
    private var returnHomeTask: Task<Void, Never>?
    private var returningHomeUntil: TimeInterval = 0
    private static let returnHomeDelay: Double = 2.4
    private static let returnHomeNearDistance: CGFloat = 150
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
        super.init()
        playState.onRequestIdleChatter = { [weak self] in
            self?.triggerIdleChatter()
        }
    }

    isolated deinit {
        stopStandbyInteractionMonitors()
        dismissSpeechBubble(animated: false)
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
        syncStandbyMonitors()
    }

    func moveToNextDisplay() {
        let screens = NSScreen.screens
        guard screens.count > 1 else { return }
        if !visible { show() }
        guard let panel = window as? FloatingCaptionPanel else { return }
        if isMorphing { finishMorph(on: panel) }
        clearDodgeHome()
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
        snapHomeIfDisplaced()
        stopStandbyInteractionMonitors()
        dismissSpeechBubble(animated: false)
        playState.reset()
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
        clearDodgeHome()
        isCompact = compact
        panel.isCompactMode = compact
        if !compact {
            stopStandbyInteractionMonitors()
            dismissSpeechBubble(animated: false)
            playState.reset()
        } else {
            dismissSpeechBubble(animated: false)
        }

        let expandedTarget = clampedExpandedFrame(expandedFrame, on: panel.screen)
        expandedFrame = expandedTarget
        let compactTarget = compactFrame(for: expandedTarget, on: panel.screen)
        let target = compact ? compactTarget : expandedTarget

        let shouldAnimate = animated && visible && panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard shouldAnimate else {
            isMorphing = false
            morphGeneration &+= 1
            withoutAnimation {
                morphState.isCanvasMode = false
                morphState.progress = compact ? 1.0 : 0.0
                morphState.expandedSize = expandedTarget.size
                morphState.phase = .idle
            }
            configureResizable(panel, compact: compact)
            panel.ignoresMouseEvents = false
            panel.hasShadow = true
            panel.setFrame(target, display: true)
            syncStandbyMonitors()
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

            withoutAnimation {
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

        withoutAnimation {
            morphState.progress = finalCompact ? 1.0 : 0.0
            morphState.expandedSize = expandedFrame.size
            morphState.isCanvasMode = false
            if !finalCompact {
                morphState.phase = .idle
            }
        }

        configureResizable(panel, compact: finalCompact)
        if !finalCompact {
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
                self.syncStandbyMonitors()
            }
        } else {
            stopStandbyInteractionMonitors()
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
        if let speechPanel {
            speechPanel.isFloatingPanel = pinned
            speechPanel.level = panel.level
            speechPanel.collectionBehavior = panel.collectionBehavior
        }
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
    func windowDidMove(_ notification: Notification) {
        saveFrame()
        let now = Date.timeIntervalSinceReferenceDate
        if isCompact, !isMorphing, dodgeHomeOrigin != nil,
           now >= dodgeAnimatingUntil, now >= returningHomeUntil,
           NSEvent.pressedMouseButtons != 0 {
            // The user dragged the mascot somewhere new; that becomes its resting place.
            clearDodgeHome()
        }
        if isCompact, !isMorphing {
            repositionSpeechBubble()
            playState.noteActivity()
        }
    }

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
            playState: playState,
            pin: { [weak self] in self?.controller.preferences.pinned.toggle() },
            hide: { [weak self] in
                self?.onUserHide?()
                self?.hide()
            },
            setCompact: { [weak self] compact in self?.setCompact(compact) },
            onMascotHoverChange: { [weak self] hovering in self?.handleMascotHoverChange(hovering) },
            onBeginTextEditing: { [weak self] in self?.focusForTextEditing() }
        ))
        host.sizingOptions = []
        host.safeAreaRegions = []
        // Keep the panel's frame under AppKit control during SwiftUI animations.
        let contentView = NSView(frame: NSRect(origin: .zero, size: initialFrame.size))
        host.frame = contentView.bounds
        host.autoresizingMask = [.width, .height]
        contentView.addSubview(host)
        panel.contentView = contentView
        panel.onFinishResize = { [weak self] in self?.saveFrame() }
        panel.onCompactTap = { [weak self] in self?.handleCompactTap() }
        panel.delegate = self
        window = panel
    }

    private var canPlayStandby: Bool {
        visible && isCompact && !isMorphing && !controller.isWorking
            && !controller.live.voiceActive && !controller.live.playbackActive
    }

    private func focusForTextEditing() {
        guard let panel = window, !isCompact else { return }
        if !panel.isKeyWindow {
            panel.makeKey()
        }
    }

    private func syncStandbyMonitors() {
        if visible && isCompact && !isMorphing {
            startStandbyInteractionMonitors()
        } else {
            stopStandbyInteractionMonitors()
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx, body)
    }

    private func configureResizable(_ panel: FloatingCaptionPanel, compact: Bool) {
        if compact {
            panel.minSize = Self.compactSize
            panel.styleMask.remove(.resizable)
        } else {
            panel.minSize = Self.expandedMinSize
            panel.styleMask.insert(.resizable)
        }
    }

    private func startStandbyInteractionMonitors() {
        if mouseMoveGlobalMonitor == nil {
            mouseMoveGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handlePointerMoved()
                }
            }
        }
        if mouseMoveLocalMonitor == nil {
            mouseMoveLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.handlePointerMoved()
                return event
            }
        }
    }

    private func stopStandbyInteractionMonitors() {
        if let monitor = mouseMoveGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMoveGlobalMonitor = nil
        }
        if let monitor = mouseMoveLocalMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMoveLocalMonitor = nil
        }
    }

    private func handlePointerMoved() {
        let now = Date.timeIntervalSinceReferenceDate
        guard now - lastMouseSampleTime >= 0.032 else { return }
        lastMouseSampleTime = now

        guard canPlayStandby, let panel = window as? FloatingCaptionPanel, panel.isVisible else {
            if playState.lookTarget != nil { playState.lookTarget = nil }
            if speechPanel?.isVisible == true, !isCompact || controller.isWorking {
                dismissSpeechBubble(animated: true)
            }
            return
        }

        let cursor = NSEvent.mouseLocation
        let frame = panel.frame
        let dx = cursor.x - frame.midX
        let dy = cursor.y - frame.midY
        let distSq = dx * dx + dy * dy

        if distSq >= 230 * 230 {
            if playState.lookTarget != nil { playState.lookTarget = nil }
            if dodgeHomeOrigin != nil, returnHomeTask == nil {
                scheduleReturnHome(after: 0.8)
            }
            return
        }

        if playState.sleeping && distSq < 165 * 165 {
            playState.noteActivity()
            playState.trigger(.wake)
            showSpeech(kind: .wake, duration: 2.3)
        }

        let lookX = max(-1, min(1, dx / 150))
        let lookY = max(-1, min(1, -dy / 120))
        let next = CGPoint(x: lookX, y: lookY)
        if let current = playState.lookTarget {
            let ldx = current.x - next.x
            let ldy = current.y - next.y
            if ldx * ldx + ldy * ldy > 0.04 * 0.04 {
                playState.lookTarget = next
            }
        } else {
            playState.lookTarget = next
        }

        guard distSq < 56 * 56,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              now >= dodgeAnimatingUntil,
              NSEvent.pressedMouseButtons == 0,
              NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        else { return }

        if now >= dodgeCooldownUntil && dodgeBudget == 0 {
            dodgeBudget = Int.random(in: 1...2)
        }
        guard dodgeBudget > 0, now >= dodgeCooldownUntil else { return }

        performPlayfulDodge(panel: panel, awayFrom: cursor, now: now)
    }

    private func performPlayfulDodge(panel: FloatingCaptionPanel, awayFrom cursor: NSPoint, now: TimeInterval) {
        guard let visibleFrame = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        let origin = panel.frame.origin
        let distance = CGFloat.random(in: 76...112)
        let jitter = CGFloat.random(in: -0.45...0.45)
        let target = MascotDodgePlanner.targetOrigin(
            for: panel.frame,
            awayFrom: cursor,
            within: visibleFrame,
            distance: distance,
            angleJitter: jitter
        )
        let moveX = target.x - origin.x
        let moveY = target.y - origin.y
        let moveLen = hypot(moveX, moveY)
        guard moveLen >= 18 else { return }

        if dodgeHomeOrigin == nil {
            dodgeHomeOrigin = origin
        }
        scheduleReturnHome(after: Self.returnHomeDelay)

        dodgeBudget -= 1
        if dodgeBudget <= 0 {
            dodgeCooldownUntil = now + Double.random(in: 13...18)
        }
        dodgeAnimatingUntil = now + 0.30
        lastDodgeEndTime = now + 0.30

        playState.noteActivity()
        playState.trigger(.dodge(dirX: Double(moveX / moveLen), dirY: Double(-moveY / moveLen)))

        let targetFrame = NSRect(origin: target, size: panel.frame.size)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
            panel.animator().setFrame(targetFrame, display: true)
        }

        if dodgeBudget == 1 || Double.random(in: 0..<1) < 0.78 {
            showSpeech(kind: .dodge, duration: 2.3, anchorFrame: targetFrame)
        } else {
            repositionSpeechBubble(anchorFrame: targetFrame, animated: true)
        }
    }

    private func handleMascotHoverChange(_ hovering: Bool) {
        if !hovering {
            if dodgeHomeOrigin != nil { scheduleReturnHome(after: Self.returnHomeDelay) }
            return
        }
        guard canPlayStandby else { return }
        let now = Date.timeIntervalSinceReferenceDate
        playState.noteActivity()
        if now - lastDodgeEndTime < 4.2 && dodgeBudget == 0 {
            lastDodgeEndTime = 0
            playState.trigger(.caught)
            showSpeech(kind: .poke, duration: 2.5)
        } else if now - lastHoverQuipTime > 9.0, Double.random(in: 0..<1) < 0.45 {
            lastHoverQuipTime = now
            showSpeech(kind: .hover, duration: 2.4)
        }
    }

    /// Glides the mascot back to where it rested before dodging, once the pointer has left and play has ended.
    private func scheduleReturnHome(after delay: Double) {
        returnHomeTask?.cancel()
        guard dodgeHomeOrigin != nil else {
            returnHomeTask = nil
            return
        }
        returnHomeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.returnHomeTask = nil
            self.returnHomeIfIdle()
        }
    }

    private func returnHomeIfIdle() {
        guard let home = dodgeHomeOrigin else { return }
        guard visible, isCompact, !isMorphing, let panel = window as? FloatingCaptionPanel, panel.isVisible else {
            return
        }
        let now = Date.timeIntervalSinceReferenceDate
        let cursor = NSEvent.mouseLocation
        let frame = panel.frame
        let stillPlaying = now < dodgeAnimatingUntil
            || NSEvent.pressedMouseButtons != 0
            || hypot(cursor.x - frame.midX, cursor.y - frame.midY) < Self.returnHomeNearDistance
        if stillPlaying {
            scheduleReturnHome(after: 1.0)
            return
        }

        let screen = panel.screen ?? NSScreen.screens.first(where: { $0.frame.contains(home) }) ?? NSScreen.main
        var target = home
        if let visibleFrame = screen?.visibleFrame {
            target.x = max(visibleFrame.minX, min(visibleFrame.maxX - frame.width, target.x))
            target.y = max(visibleFrame.minY, min(visibleFrame.maxY - frame.height, target.y))
        }
        dodgeHomeOrigin = nil
        guard hypot(target.x - frame.minX, target.y - frame.minY) >= 1 else { return }

        let targetFrame = NSRect(origin: target, size: frame.size)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(targetFrame, display: true)
            repositionSpeechBubble(anchorFrame: targetFrame)
            return
        }
        returningHomeUntil = now + 0.55
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0.0, 1.0)
            panel.animator().setFrame(targetFrame, display: true)
        }
        repositionSpeechBubble(anchorFrame: targetFrame, animated: true)
    }

    /// Immediately restores the resting position (used when the mascot is hidden mid-play).
    private func snapHomeIfDisplaced() {
        returnHomeTask?.cancel()
        returnHomeTask = nil
        guard let home = dodgeHomeOrigin else { return }
        dodgeHomeOrigin = nil
        guard isCompact, !isMorphing, let panel = window as? FloatingCaptionPanel else { return }
        panel.setFrameOrigin(home)
    }

    private func clearDodgeHome() {
        returnHomeTask?.cancel()
        returnHomeTask = nil
        dodgeHomeOrigin = nil
    }

    private func handleCompactTap() {
        if controller.live.hasCaptions {
            dismissSpeechBubble(animated: false)
            controller.live.expandFromPeek()
            return
        }
        guard canPlayStandby else { return }
        playState.noteActivity()
        playState.trigger(.poke)
        showSpeech(kind: .poke, duration: 2.4)
    }

    private func triggerIdleChatter() {
        guard canPlayStandby, speechPanel?.isVisible != true else { return }
        playState.trigger(.chatter)
        showSpeech(kind: .idle, duration: 2.8)
    }

    private func showSpeech(kind: MascotQuipKind, duration: Double, anchorFrame: NSRect? = nil) {
        guard canPlayStandby, let panel = window as? FloatingCaptionPanel, panel.isVisible else { return }
        let line = quips.next(for: kind, language: controller.preferences.targetLanguage)
        guard !line.isEmpty else { return }
        let mascotRect = anchorFrame ?? panel.frame
        let visibleFrame = (panel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let speech = MascotSpeech(text: line)
        playState.speech = speech

        let bubble = ensureSpeechPanel(matching: panel)
        let appearance = controller.preferences.appearance
        let hosting: NSHostingView<MascotSpeechBubbleView>
        if let existing = speechHostingView {
            existing.rootView = MascotSpeechBubbleView(text: line, appearance: appearance, tailOnRight: speechTailOnRight)
            hosting = existing
        } else {
            hosting = NSHostingView(rootView: MascotSpeechBubbleView(text: line, appearance: appearance, tailOnRight: true))
            speechHostingView = hosting
            bubble.contentView = hosting
        }
        let measured = hosting.fittingSize
        let layout = MascotBubbleLayout.frame(for: measured, beside: mascotRect, within: visibleFrame)
        if layout.tailOnRight != speechTailOnRight {
            speechTailOnRight = layout.tailOnRight
            hosting.rootView = MascotSpeechBubbleView(text: line, appearance: appearance, tailOnRight: layout.tailOnRight)
        }
        hosting.frame = NSRect(origin: .zero, size: layout.frame.size)
        bubble.setFrame(layout.frame, display: true)

        speechDismissTask?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            bubble.alphaValue = 1
            bubble.order(.above, relativeTo: panel.windowNumber)
        } else {
            let startOrigin = NSPoint(
                x: layout.frame.origin.x + (layout.tailOnRight ? 6 : -6),
                y: layout.frame.origin.y
            )
            bubble.setFrameOrigin(startOrigin)
            bubble.alphaValue = 0
            bubble.order(.above, relativeTo: panel.windowNumber)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.20
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                bubble.animator().alphaValue = 1
                bubble.animator().setFrameOrigin(layout.frame.origin)
            }
        }

        let speechID = speech.id
        speechDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.playState.speech?.id == speechID else { return }
            self.dismissSpeechBubble(animated: true)
        }
    }

    private func repositionSpeechBubble(anchorFrame: NSRect? = nil, animated: Bool = false) {
        guard let bubble = speechPanel, bubble.isVisible,
              let panel = window as? FloatingCaptionPanel else { return }
        let mascotRect = anchorFrame ?? panel.frame
        let visibleFrame = (panel.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let layout = MascotBubbleLayout.frame(for: bubble.frame.size, beside: mascotRect, within: visibleFrame)
        if layout.tailOnRight != speechTailOnRight,
           let text = playState.speech?.text,
           let host = bubble.contentView as? NSHostingView<MascotSpeechBubbleView> {
            speechTailOnRight = layout.tailOnRight
            host.rootView = MascotSpeechBubbleView(
                text: text,
                appearance: controller.preferences.appearance,
                tailOnRight: layout.tailOnRight
            )
        }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                bubble.animator().setFrameOrigin(layout.frame.origin)
            }
        } else {
            bubble.setFrameOrigin(layout.frame.origin)
        }
    }

    private func dismissSpeechBubble(animated: Bool) {
        speechDismissTask?.cancel()
        speechDismissTask = nil
        playState.speech = nil
        guard let bubble = speechPanel, bubble.isVisible else { return }
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            bubble.orderOut(nil)
            bubble.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.0, 0.5, 1.0)
            bubble.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.playState.speech == nil else { return }
                self.speechPanel?.orderOut(nil)
                self.speechPanel?.alphaValue = 1
            }
        }
    }

    private func ensureSpeechPanel(matching parent: NSPanel) -> NSPanel {
        if let speechPanel {
            speechPanel.isFloatingPanel = parent.isFloatingPanel
            speechPanel.level = parent.level
            speechPanel.collectionBehavior = parent.collectionBehavior
            return speechPanel
        }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 28),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = parent.isFloatingPanel
        panel.level = parent.level
        panel.collectionBehavior = parent.collectionBehavior
        speechPanel = panel
        return panel
    }
}

enum MascotDodgePlanner {
    static let defaultPadding: CGFloat = 16

    static func targetOrigin(
        for mascotFrame: NSRect,
        awayFrom cursor: NSPoint,
        within visibleFrame: NSRect,
        padding: CGFloat = defaultPadding,
        distance: CGFloat = 92,
        angleJitter: CGFloat = 0
    ) -> NSPoint {
        let padX = min(padding, max(0, (visibleFrame.width - mascotFrame.width) * 0.5))
        let padY = min(padding, max(0, (visibleFrame.height - mascotFrame.height) * 0.5))
        let minX = visibleFrame.minX + padX
        let maxX = max(minX, visibleFrame.maxX - mascotFrame.width - padX)
        let minY = visibleFrame.minY + padY
        let maxY = max(minY, visibleFrame.maxY - mascotFrame.height - padY)

        let center = NSPoint(x: mascotFrame.midX, y: mascotFrame.midY)
        let awayX = center.x - cursor.x
        let awayY = center.y - cursor.y
        let baseAngle = hypot(awayX, awayY) > 1 ? atan2(awayY, awayX) : .pi

        func clamp(_ point: NSPoint) -> NSPoint {
            NSPoint(
                x: max(minX, min(maxX, point.x)).rounded(),
                y: max(minY, min(maxY, point.y)).rounded()
            )
        }

        let candidateAngles: [CGFloat] = [
            baseAngle + angleJitter,
            baseAngle + .pi * 0.36,
            baseAngle - .pi * 0.36,
            baseAngle + .pi * 0.65,
            baseAngle - .pi * 0.65,
            baseAngle + .pi * 0.92,
            baseAngle - .pi * 0.92
        ]

        var bestPoint = clamp(mascotFrame.origin)
        var bestScore: CGFloat = -.greatestFiniteMagnitude

        for (index, angle) in candidateAngles.enumerated() {
            let proposed = clamp(NSPoint(
                x: mascotFrame.origin.x + cos(angle) * distance,
                y: mascotFrame.origin.y + sin(angle) * distance
            ))
            let moveDist = hypot(proposed.x - mascotFrame.origin.x, proposed.y - mascotFrame.origin.y)
            let proposedCenter = NSPoint(
                x: proposed.x + mascotFrame.width * 0.5,
                y: proposed.y + mascotFrame.height * 0.5
            )
            let cursorDist = hypot(proposedCenter.x - cursor.x, proposedCenter.y - cursor.y)
            let primaryBonus: CGFloat = index == 0 && moveDist >= distance * 0.65 ? 18 : 0
            let score = min(moveDist, distance) + cursorDist * 1.15 + primaryBonus
            if score > bestScore {
                bestScore = score
                bestPoint = proposed
            }
        }
        return bestPoint
    }
}

enum MascotBubbleLayout {
    static let gap: CGFloat = 8
    static let screenMargin: CGFloat = 8

    static func frame(for bubbleSize: NSSize, beside mascotFrame: NSRect, within visibleFrame: NSRect) -> (frame: NSRect, tailOnRight: Bool) {
        let width = max(1, bubbleSize.width.rounded(.up))
        let height = max(1, bubbleSize.height.rounded(.up))

        let leftX = mascotFrame.minX - gap - width
        let rightX = mascotFrame.maxX + gap
        let fitsLeft = leftX >= visibleFrame.minX + screenMargin
        let fitsRight = rightX + width <= visibleFrame.maxX - screenMargin

        let tailOnRight: Bool
        let rawX: CGFloat
        if fitsLeft || !fitsRight {
            tailOnRight = true
            rawX = leftX
        } else {
            tailOnRight = false
            rawX = rightX
        }

        let minX = visibleFrame.minX + screenMargin
        let maxX = max(minX, visibleFrame.maxX - width - screenMargin)
        let minY = visibleFrame.minY + screenMargin
        let maxY = max(minY, visibleFrame.maxY - height - screenMargin)

        let clampedX = max(minX, min(maxX, rawX)).rounded()
        let clampedY = max(minY, min(maxY, mascotFrame.midY - height * 0.5)).rounded()
        return (NSRect(x: clampedX, y: clampedY, width: width, height: height), tailOnRight)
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
    private var activeCustomCursor: NSCursor?
    private var localSpaceDown = false
    private var lastObservedSpace = false
    private var pointerInside = false
    private var spacePollTimer: Timer?
    private var keyMonitor: Any?
    var isCompactMode = false {
        didSet {
            if isCompactMode {
                resizeStart = nil
                stopSpacePolling()
                if showingCustomCursor {
                    restoreDefaultCursorRects()
                }
            } else if pointerInside {
                startSpacePolling()
            }
        }
    }
    var onFinishResize: (() -> Void)?
    var onCompactTap: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { !isFloatingPanel }

    private var isEditingText: Bool {
        firstResponder is NSTextView || NSApp.keyWindow?.firstResponder is NSTextView
    }

    var isSpaceDragging: Bool { dragStart?.isSpaceDrag == true }

    var isSpacePressed: Bool {
        guard !isEditingText else { return false }
        return localSpaceDown
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Space))
            || CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_Space))
    }

    func mouseEnteredPanel(at windowPoint: NSPoint) {
        pointerInside = true
        installKeyMonitor()
        if !isCompactMode {
            startSpacePolling()
        }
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
            guard let self, event.keyCode == UInt16(kVK_Space), self.isVisible, !self.isEditingText else { return event }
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

    private func desiredCursor(at windowPoint: NSPoint) -> NSCursor? {
        if isCompactMode {
            return (dragStart != nil && compactDragMoved) ? .closedHand : nil
        }
        if let drag = dragStart, drag.isSpaceDrag { return .closedHand }
        if let active = resizeStart { return active.edge.bidirectionalCursor }
        let bounds = NSRect(origin: .zero, size: frame.size)
        if isSpacePressed, bounds.contains(windowPoint) { return .openHand }
        return ResizeEdge.detect(at: windowPoint, in: bounds)?.bidirectionalCursor
    }

    func refreshCursor(at windowPoint: NSPoint) {
        if let cursor = desiredCursor(at: windowPoint) {
            applyCustomCursor(cursor)
        } else if showingCustomCursor {
            restoreDefaultCursorRects()
        }
    }

    func applyCustomCursorIfNeeded(at windowPoint: NSPoint) -> Bool {
        guard let cursor = desiredCursor(at: windowPoint) else { return false }
        applyCustomCursor(cursor)
        return true
    }

    isolated deinit {
        stopSpacePolling()
        removeKeyMonitor()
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
        if activeCustomCursor !== cursor {
            activeCustomCursor = cursor
            cursor.set()
        }
    }

    private func restoreDefaultCursorRects() {
        showingCustomCursor = false
        activeCustomCursor = nil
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
        case .keyDown where event.keyCode == UInt16(kVK_Space) && !isEditingText:
            if !localSpaceDown {
                localSpaceDown = true
                updateCursorState()
            }
            return
        case .keyUp where event.keyCode == UInt16(kVK_Space) && !isEditingText:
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
