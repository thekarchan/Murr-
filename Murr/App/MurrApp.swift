import AppKit
import SwiftUI

@main
struct MurrApp: App {
    @NSApplicationDelegateAdaptor(MurrAppDelegate.self) private var delegate

    var body: some Scene {
        Settings { SettingsView(controller: delegate.controller) }
            .commands {
                CommandMenu("Captions") {
                    Button(delegate.controller.phase.isListening ? "Stop Recognition" : "Start Recognition") { delegate.toggleCapture() }
                        .disabled(delegate.controller.phase.busy)
                    Toggle("Show Live Captions on Desktop", isOn: Binding(
                        get: { delegate.controller.preferences.showLiveCaptionsOnDesktop },
                        set: { delegate.setShowLiveCaptionsOnDesktop($0) }
                    ))
                    Button("Show or Hide Captions") { delegate.toggleOverlay() }
                        .disabled(!delegate.controller.preferences.showLiveCaptionsOnDesktop)
                    Button("Switch Audio Source") { delegate.toggleAudioSource() }
                        .disabled(delegate.controller.phase.busy)
                    if delegate.controller.preferences.showLiveCaptionsOnDesktop, NSScreen.screens.count > 1 {
                        Button("Move Captions to Next Display") { delegate.moveOverlay() }
                    }
                    if delegate.controller.phase.isListening {
                        Button("New Archive") { delegate.splitArchive() }
                    }
                    Divider()
                    Button("Archives…") { delegate.showArchive() }
                }
            }
    }
}

@MainActor
final class MurrAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let controller = MurrController()
    private lazy var overlay = OverlayWindow(controller: controller)
    private var statusItem: NSStatusItem?
    private var statusDot: NSView?
    private var cachedTemplateIcon: NSImage?
    private var cachedRecordingIcon: NSImage?
    private var lastStatusVisual: StatusIconVisual?
    private var shortcuts: GlobalShortcuts?

    private struct StatusIconVisual: Equatable {
        let description: String
        let hasErrorDot: Bool
        let dimmed: Bool
        let recording: Bool
    }
    private var archiveWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var userHidden = false
    private var manualShowOverride = false
    private var quitting = false
    private var terminationSignal: (any DispatchSourceSignal)?
    private var workspaceObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        shortcuts = GlobalShortcuts { [weak self] action in self?.invoke(action) }
        registerShortcuts()

        overlay.onUserHide = { [weak self] in
            guard let self else { return }
            self.userHidden = true
            self.manualShowOverride = false
        }
        controller.showCaptions = { [weak self] in
            guard let self else { return }
            self.userHidden = false
            self.syncOverlayVisibility()
        }
        controller.hideCaptions = { [weak self] in
            guard let self else { return }
            self.manualShowOverride = false
            self.overlay.hide()
        }
        controller.live.onStateChange = { [weak self] in
            guard let self else { return }
            self.updateStatusIcon()
            self.syncOverlayVisibility()
        }
        controller.onPhaseChange = { [weak self] in
            guard let self else { return }
            self.updateStatusIcon()
            self.syncOverlayVisibility()
        }
        controller.onPreferencesChange = { [weak self] old, new in
            guard let self else { return }
            if old.appearance != new.appearance || old.pinned != new.pinned
                || old.captionMode != new.captionMode || old.translates != new.translates {
                self.overlay.apply()
            }
            if old.showLiveCaptionsOnDesktop != new.showLiveCaptionsOnDesktop {
                if new.showLiveCaptionsOnDesktop {
                    self.userHidden = false
                }
                self.manualShowOverride = false
                self.updateStatusIcon()
                self.syncOverlayVisibility()
            }
            if old.hideWhenPaused != new.hideWhenPaused {
                if !new.hideWhenPaused {
                    self.userHidden = false
                }
                self.manualShowOverride = false
                self.syncOverlayVisibility()
            }
            if old.shortcuts != new.shortcuts { self.registerShortcuts() }
        }
        updateStatusIcon()
        watchWorkspace()
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self, !self.quitting else { return }
                self.quitting = true
                await self.controller.shutdown()
                self.shortcuts?.invalidate()
                exit(EXIT_SUCCESS)
            }
        }
        termination.activate()
        terminationSignal = termination

        Task { @MainActor [weak self] in
            guard let self else { return }
            let started = await self.controller.startIfReady()
            if !started {
                self.showOnboarding()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        quitting = true
        Task {
            await controller.shutdown()
            shortcuts?.invalidate()
            terminationSignal?.cancel()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        controller.permissions.refresh()
        if !controller.permissions.hasRequiredPermissions(for: controller.preferences) {
            showOnboarding()
        } else if !controller.phase.isListening && !controller.phase.busy {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !(await self.controller.startIfReady()) {
                    self.showOnboarding()
                }
            }
        } else if !controller.preferences.showLiveCaptionsOnDesktop {
            showArchive()
        } else if !overlay.visible {
            revealOverlay()
        } else if !hasVisibleWindows {
            showSettings()
        }
        return false
    }

    private func watchWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWorkspace.willSleepNotification { self?.controller.systemWillSleep() }
                    else { self?.controller.systemDidWake() }
                }
            })
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        controller.permissions.refresh()
        if case .failed(let message) = controller.phase {
            add(message, icon: "exclamationmark.triangle", selector: nil, to: menu)
            menu.addItem(.separator())
        }
        if !controller.permissions.hasRequiredPermissions(for: controller.preferences) {
            add("Permissions Needed…", icon: "exclamationmark.shield", selector: #selector(showOnboarding), to: menu)
            menu.addItem(.separator())
        }

        add(controller.phase.isListening ? "Stop Recognition" : "Start Recognition",
            icon: controller.phase.isListening ? "stop.fill" : "play.fill",
            selector: controller.phase.busy ? nil : #selector(toggleCapture), shortcut: .capture, to: menu)
        let desktopCaptions = add("Show Live Captions on Desktop", icon: "captions.bubble",
                                  selector: #selector(toggleDesktopCaptions), shortcut: .backgroundMode, to: menu)
        desktopCaptions.state = controller.preferences.showLiveCaptionsOnDesktop ? .on : .off
        if controller.preferences.showLiveCaptionsOnDesktop {
            add(overlay.visible ? "Hide Captions" : "Show Captions",
                icon: overlay.visible ? "eye.slash" : "eye", selector: #selector(toggleOverlay), shortcut: .visibility, to: menu)
            if overlay.visible, NSScreen.screens.count > 1 {
                add("Move Captions to Next Display", icon: "display.2", selector: #selector(moveOverlay), to: menu)
            }
        }
        if controller.phase.isListening {
            add("New Archive", icon: "plus.square", selector: #selector(splitArchive), shortcut: .newArchive, to: menu)
        }

        menu.addItem(.separator())
        let audio = add("Audio Source", icon: "waveform", selector: nil, to: menu)
        let audioMenu = NSMenu()
        let current = controller.preferences.input
        for mode in InputMode.allCases {
            let item = add(mode.rawValue, icon: nil, selector: #selector(changeSource(_:)), to: audioMenu)
            item.representedObject = mode.rawValue
            item.state = current.mode == mode ? .on : .off
        }
        audioMenu.addItem(.separator())
        add("Switch Audio Source", icon: "arrow.triangle.2.circlepath",
            selector: controller.phase.busy ? nil : #selector(toggleAudioSource), shortcut: .switchSource, to: audioMenu)
        audio.submenu = audioMenu

        let language = add("Translation", icon: "globe", selector: nil, to: menu)
        let languageMenu = NSMenu()
        let translation = add("Translate Captions", icon: nil, selector: #selector(toggleTranslation), to: languageMenu)
        translation.state = controller.preferences.translates ? .on : .off
        if controller.preferences.translates {
            languageMenu.addItem(.separator())
            let currentLanguage = controller.preferences.targetLanguage
            for option in Set(LanguageChoice.common + [currentLanguage]).map({ LanguageChoice(id: $0) })
                .sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                let item = add(option.name, icon: nil, selector: #selector(changeTarget(_:)), to: languageMenu)
                item.representedObject = option.id
                item.state = currentLanguage == option.id ? .on : .off
            }
        }
        language.submenu = languageMenu

        menu.addItem(.separator())
        add("Archives…", icon: "archivebox", selector: #selector(showArchive), to: menu)
        let settings = add("Settings…", icon: "gearshape", selector: #selector(showSettings), to: menu)
        settings.keyEquivalent = ","
        if !controller.shortcutErrors.isEmpty {
            add("Shortcut Needs Attention", icon: "exclamationmark.triangle", selector: #selector(showSettings), to: menu)
        }
        menu.addItem(.separator())
        let quit = add("Quit Murr", icon: nil, selector: #selector(quitApp), to: menu)
        quit.keyEquivalent = "q"
    }

    private func updateStatusIcon() {
        let background = !controller.preferences.showLiveCaptionsOnDesktop
        let visual: StatusIconVisual
        switch controller.phase {
        case .idle:
            visual = .init(
                description: background ? "Murr, background transcription stopped" : "Murr, recognition stopped",
                hasErrorDot: false, dimmed: false, recording: false
            )
        case .listening:
            visual = controller.isWorking
                ? .init(
                    description: background ? "Murr, transcribing in background" : "Murr, capturing audio",
                    hasErrorDot: false, dimmed: false, recording: true
                )
                : .init(
                    description: background ? "Murr, background transcription — waiting for playback" : "Murr, standby — waiting for playback",
                    hasErrorDot: false, dimmed: false, recording: false
                )
        case .starting:
            visual = .init(
                description: background ? "Murr, starting background transcription" : "Murr, starting recognition",
                hasErrorDot: false, dimmed: true, recording: false
            )
        case .stopping:
            visual = .init(
                description: background ? "Murr, saving transcript" : "Murr, saving captions",
                hasErrorDot: false, dimmed: true, recording: false
            )
        case .failed:
            visual = .init(
                description: background ? "Murr, background transcription needs attention" : "Murr, recognition needs attention",
                hasErrorDot: true, dimmed: false, recording: false
            )
        }
        guard visual != lastStatusVisual, let item = statusItem, let button = item.button else { return }
        lastStatusVisual = visual

        if visual.recording, let image = recordingStatusImage() {
            item.length = NSStatusItem.variableLength
            button.image = image
        } else {
            item.length = NSStatusItem.squareLength
            if cachedTemplateIcon == nil {
                let image = NSImage(named: "MenuIcon")
                image?.isTemplate = true
                cachedTemplateIcon = image
            }
            button.image = cachedTemplateIcon
        }
        button.alphaValue = visual.dimmed ? 0.5 : 1
        let dot = statusDot(in: button)
        dot.layer?.backgroundColor = visual.hasErrorDot ? NSColor.systemOrange.cgColor : nil
        dot.isHidden = !visual.hasErrorDot
        button.toolTip = visual.description
        button.setAccessibilityLabel(visual.description)
    }

    private func recordingStatusImage() -> NSImage? {
        if let cachedRecordingIcon { return cachedRecordingIcon }
        guard let symbol = NSImage(named: "MenuIcon") else { return nil }
        let pillSize = NSSize(width: 26, height: 18)
        let image = NSImage(size: pillSize, flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()

            let iconHeight: CGFloat = 12
            let aspect = symbol.size.height > 0 ? symbol.size.width / symbol.size.height : (12.0 / 14.0)
            let iconWidth = (iconHeight * aspect).rounded(.toNearestOrAwayFromZero)
            let iconRect = NSRect(
                x: (rect.width - iconWidth) / 2,
                y: (rect.height - iconHeight) / 2,
                width: iconWidth,
                height: iconHeight
            )

            let tinted = NSImage(size: iconRect.size, flipped: false) { drawRect in
                symbol.draw(in: drawRect)
                NSColor.white.setFill()
                drawRect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: iconRect)
            return true
        }
        image.isTemplate = false
        cachedRecordingIcon = image
        return image
    }

    private func statusDot(in button: NSStatusBarButton) -> NSView {
        if let statusDot { return statusDot }
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.isHidden = true
        dot.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            dot.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 5),
            dot.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: 6)
        ])
        statusDot = dot
        return dot
    }

    @discardableResult
    private func add(_ title: String, icon: String?, selector: Selector?, shortcut: ShortcutAction? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        if let icon { item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        if let shortcut, !controller.shortcutErrors.contains(shortcut) {
            let key = controller.preferences.hotKey(shortcut)
            if let equivalent = key.menuKeyEquivalent {
                item.keyEquivalent = equivalent
                item.keyEquivalentModifierMask = key.modifierFlags
            }
        }
        menu.addItem(item)
        return item
    }

    private func registerShortcuts() {
        let failures = shortcuts?.register(controller.preferences) ?? []
        for action in ShortcutAction.allCases {
            controller.setShortcutError(action, failed: failures.contains(action))
        }
    }

    private func invoke(_ action: ShortcutAction) {
        switch action {
        case .capture: toggleCapture()
        case .visibility: toggleOverlay()
        case .newArchive: splitArchive()
        case .pin: togglePin()
        case .switchSource: toggleAudioSource()
        case .backgroundMode: toggleDesktopCaptions()
        }
    }

    @objc fileprivate func toggleCapture() { controller.toggleCapture() }
    @objc fileprivate func splitArchive() { controller.newArchive() }
    @objc private func togglePin() { controller.preferences.pinned.toggle() }
    @objc fileprivate func toggleAudioSource() { controller.toggleAudioSource() }
    @objc fileprivate func moveOverlay() { overlay.moveToNextDisplay() }
    fileprivate func setShowLiveCaptionsOnDesktop(_ enabled: Bool) {
        controller.preferences.showLiveCaptionsOnDesktop = enabled
    }
    @objc fileprivate func toggleDesktopCaptions() {
        controller.preferences.showLiveCaptionsOnDesktop.toggle()
    }
    @objc fileprivate func toggleOverlay() {
        guard controller.preferences.showLiveCaptionsOnDesktop else { return }
        if overlay.visible {
            userHidden = true
            manualShowOverride = false
            overlay.hide()
        } else {
            revealOverlay()
        }
    }

    private func revealOverlay() {
        guard controller.preferences.showLiveCaptionsOnDesktop else { return }
        userHidden = false
        if controller.preferences.hideWhenPaused {
            if controller.live.hasCaptions, controller.phase.isListening {
                controller.live.expandFromPeek()
            } else {
                manualShowOverride = true
            }
        }
        syncOverlayVisibility()
    }
    @objc private func toggleTranslation() { controller.preferences.translates.toggle() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private func syncOverlayVisibility() {
        let live = controller.live
        let activeListening = controller.phase.isListening || controller.phase == .starting
        let inStandby = !activeListening || live.shouldShowCompactMascot

        if !inStandby {
            manualShowOverride = false
        }

        let shouldShow = OverlayVisibilityPolicy.shouldShow(
            showLiveCaptionsOnDesktop: controller.preferences.showLiveCaptionsOnDesktop,
            userHidden: userHidden,
            hasPersistentNotice: live.persistentNotice != nil,
            hideWhenPaused: controller.preferences.hideWhenPaused,
            manualShowOverride: manualShowOverride,
            inStandby: inStandby
        )

        if shouldShow {
            if !overlay.visible {
                overlay.show()
            }
        } else if overlay.visible {
            overlay.hide()
        }
    }

    @objc private func changeSource(_ sender: NSMenuItem) {
        guard let title = sender.representedObject as? String, let mode = InputMode(rawValue: title) else { return }
        var source = controller.preferences.input
        source.mode = mode
        controller.chooseSource(source)
    }

    @objc private func changeTarget(_ sender: NSMenuItem) {
        if let language = sender.representedObject as? String {
            controller.preferences.targetLanguage = language
        }
    }

    @objc fileprivate func showArchive() {
        if archiveWindow == nil {
            archiveWindow = makeWindow("Murr Archives", size: NSSize(width: 860, height: 590),
                                       autosave: "MurrArchives", fullSizeContent: true,
                                       root: ArchiveView(controller: controller))
            archiveWindow?.delegate = self
        }
        controller.archiveVisible = true
        show(archiveWindow)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === archiveWindow {
            controller.archiveVisible = false
        }
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            settingsWindow = makeWindow("Murr Settings", size: NSSize(width: 740, height: 520),
                                        autosave: "MurrSettings", fullSizeContent: true,
                                        root: SettingsView(controller: controller))
        }
        show(settingsWindow)
    }

    @objc private func showOnboarding() {
        if onboardingWindow == nil {
            let root = OnboardingView(
                controller: controller,
                close: { [weak self] in self?.onboardingWindow?.close() }
            )
            onboardingWindow = makeWindow("Welcome to Murr", size: NSSize(width: 600, height: 560),
                                          autosave: "MurrWelcome", root: root)
        }
        show(onboardingWindow)
    }

    private func makeWindow<Content: View>(_ title: String, size: NSSize, autosave: String,
                                           fullSizeContent: Bool = false, root: Content) -> NSWindow {
        var styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable, .miniaturizable]
        if fullSizeContent {
            styleMask.insert(.fullSizeContentView)
        }
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = [.minSize]
        hosting.sceneBridgingOptions = fullSizeContent ? .all : .toolbars
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: styleMask, backing: .buffered, defer: false)
        window.title = title
        if fullSizeContent {
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .automatic
        }
        window.contentViewController = hosting
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()
        window.setFrameAutosaveName(autosave)
        return window
    }

    private func show(_ window: NSWindow?) {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}
