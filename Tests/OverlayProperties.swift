import AppKit
import Testing

@Test func mascotStandbyOffersAll38ActionsBeforeRepeating() {
    var expressions = MascotIdleExpressions()
    var previous: Int?
    for _ in 0..<6 {
        let cycle = (0..<38).map { _ in expressions.next() }
        #expect(Set(cycle) == Set(0..<38))
        #expect(cycle.first != previous)
        previous = cycle.last
    }
}

@Test(arguments: Array(0..<96))
@MainActor
func movingToAnotherDisplayFitsTheVisibleFrame(seed: Int) {
    var random = SeededValues(seed)
    let source = NSRect(x: -1440, y: -180, width: 1440, height: 900)
    let target = NSRect(x: Int.random(in: -3200...1600, using: &random), y: Int.random(in: -800...1100, using: &random),
                        width: Int.random(in: 300...1600, using: &random), height: Int.random(in: 200...1200, using: &random))
    let original = NSRect(x: Int.random(in: -1440...0, using: &random), y: Int.random(in: -180...500, using: &random),
                          width: Int.random(in: 260...1400, using: &random), height: Int.random(in: 82...850, using: &random))
    let moved = OverlayWindow.relocatedFrame(original, from: source, to: target)
    #expect(target.contains(moved))
    #expect(moved.width == min(original.width, target.width))
    #expect(moved.height == min(original.height, target.height))
    if original.width > target.width { #expect(moved.minX == target.minX) }
    if original.height > target.height { #expect(moved.minY == target.minY) }
}

@Test(arguments: Array(0..<96))
func captionRevealKeepsUnchangedTokensAndBothLayersUseTheSameText(seed: Int) {
    var random = SeededValues(seed)
    let vocabulary = ["Mixed", "測", "試", "한", "語", "🙂", "café", "end"]
    let first = vocabulary.shuffled(using: &random)
    let edited = Array(first.prefix(3)) + ["new"] + Array(first.dropFirst(4).dropLast())
    let previous = first.joined(separator: " ")
    let current = edited.joined(separator: " ")
    let initial = CaptionReveal(text: previous, previous: [], startTime: 100)
    let update = CaptionReveal(text: current, previous: initial.tokens, startTime: 200)
    #expect(update.tokens.map(\.text).joined() == current)
    for unchanged in edited where unchanged != "new" {
        #expect(update.tokens.first { $0.text == unchanged }?.startTime == initial.tokens.first { $0.text == unchanged }?.startTime)
    }
    #expect(update.tokens.first { $0.text == "new" }?.startTime == 200)
    let layers = update.layers(at: 200.09, color: .primary, opacity: 1)
    #expect(String(layers.sharp.characters) == current)
    #expect(layers.soft.map { String($0.characters) } == current)
    let settled = update.layers(at: 201, color: .primary, opacity: 1)
    #expect(settled.soft == nil)
    #expect(String(settled.sharp.characters) == current)
}

@Test(arguments: Array(0..<24))
@MainActor
func reopeningCaptionsKeepsDraftAndFinalTextWithoutReplayingAnimation(seed: Int) {
    let live = LiveCaptions()
    live.setVisible(true)
    let caption = Caption(start: 0, end: 1, original: "Final \(seed)", sourceLanguage: "en")
    live.setDraft("Draft \(seed)")
    live.append(caption)
    #expect(live.originalTiming(for: caption.id) != nil)
    #expect(live.draftHandoff(for: caption.id) == "Draft \(seed)")
    live.setVisible(false)
    live.update(caption.id, translation: "Translation \(seed)", target: "fr")
    live.setDraft("Next \(seed)")
    live.setVisible(true)
    #expect(live.captions.first?.original == caption.original)
    #expect(live.captions.first?.translation == "Translation \(seed)")
    #expect(live.originalTiming(for: caption.id) == nil)
    #expect(live.translationTiming(for: caption.id) == nil)
    #expect(live.draftHandoff(for: caption.id) == nil)
    #expect(live.draft == "Next \(seed)")
    #expect(live.draftTiming == nil)
}

@Test(arguments: ["System Audio", "Application", "System Audio + Microphone", "Microphone"])
func savedAudioModeStillDecodesToOneInput(raw: String) throws {
    let data = try JSONEncoder().encode(raw)
    let mode = try JSONDecoder().decode(InputMode.self, from: data)
    #expect(mode.usesSystem != mode.usesMicrophone)
    #expect(mode == (raw == "Microphone" ? .microphone : .system))
}

@Test(arguments: LanguageChoice.common)
func mascotQuipsCoverAllLinesWithoutImmediateRepeats(language: String) {
    var quips = MascotQuips()
    for kind in MascotQuipKind.allCases {
        let pool = MascotQuips.lines(for: kind, language: language)
        #expect(!pool.isEmpty)
        var previous: String?
        for _ in 0..<4 {
            let cycle = (0..<pool.count).map { _ in quips.next(for: kind, language: language) }
            #expect(Set(cycle) == Set(pool))
            if pool.count > 1 {
                #expect(cycle.first != previous)
            }
            previous = cycle.last
        }
    }
}

@Test(arguments: Array(0..<96))
func mascotDodgeStaysInsideVisibleFrameAndEscapesCorner(seed: Int) {
    var random = SeededValues(seed)
    let visible = NSRect(
        x: Int.random(in: -1440...400, using: &random),
        y: Int.random(in: -200...200, using: &random),
        width: Int.random(in: 640...2560, using: &random),
        height: Int.random(in: 480...1440, using: &random)
    )
    let size = NSSize(width: 58, height: 30)
    // Test both top-right corner (home position) and random interior positions.
    let origin: NSPoint
    if seed % 3 == 0 {
        origin = NSPoint(x: visible.maxX - size.width - 16, y: visible.maxY - size.height - 12)
    } else {
        origin = NSPoint(
            x: Int.random(in: Int(visible.minX + 16)...Int(visible.maxX - size.width - 16), using: &random),
            y: Int.random(in: Int(visible.minY + 16)...Int(visible.maxY - size.height - 16), using: &random)
        )
    }
    let mascot = NSRect(origin: origin, size: size)
    let cursor = NSPoint(
        x: mascot.midX + CGFloat(Int.random(in: -45...45, using: &random)),
        y: mascot.midY + CGFloat(Int.random(in: -35...35, using: &random))
    )
    let target = MascotDodgePlanner.targetOrigin(
        for: mascot,
        awayFrom: cursor,
        within: visible,
        distance: 92,
        angleJitter: CGFloat(Int.random(in: -40...40, using: &random)) / 100
    )
    let moved = NSRect(origin: target, size: size)
    #expect(visible.contains(moved))
    #expect(hypot(target.x - origin.x, target.y - origin.y) >= 35)
}

@Test(arguments: Array(0..<64))
func mascotSpeechBubbleFitsVisibleFrameAndFlipsNearLeftEdge(seed: Int) {
    var random = SeededValues(seed)
    let visible = NSRect(x: 0, y: 0, width: 1280, height: 800)
    let bubbleSize = NSSize(width: Int.random(in: 68...150, using: &random), height: 28)
    let nearLeft = seed % 2 == 0
    let mascotX: CGFloat = nearLeft
        ? CGFloat(Int.random(in: 16...48, using: &random))
        : CGFloat(Int.random(in: 400...1200, using: &random))
    let mascot = NSRect(
        x: mascotX,
        y: CGFloat(Int.random(in: 20...740, using: &random)),
        width: 58,
        height: 30
    )
    let layout = MascotBubbleLayout.frame(for: bubbleSize, beside: mascot, within: visible)
    #expect(visible.contains(layout.frame))
    if nearLeft {
        #expect(!layout.tailOnRight)
        #expect(layout.frame.minX >= mascot.maxX)
    } else {
        #expect(layout.tailOnRight)
        #expect(layout.frame.maxX <= mascot.minX)
    }
}

@Test
func mascotQuipsFollowTargetLanguage() {
    var quips = MascotQuips()
    for kind in MascotQuipKind.allCases {
        let pools = LanguageChoice.common.map { MascotQuips.lines(for: kind, language: $0) }
        #expect(Set(pools).count == LanguageChoice.common.count)
        for language in LanguageChoice.common {
            let line = quips.next(for: kind, language: language)
            #expect(MascotQuips.lines(for: kind, language: language).contains(line))
        }
    }
}

@Test
func disabledDesktopLiveCaptionsNeverShowsOverlay() {
    for userHidden in [false, true] {
        for hasPersistentNotice in [false, true] {
            for hideWhenPaused in [false, true] {
                for manualShowOverride in [false, true] {
                    for inStandby in [false, true] {
                        #expect(!OverlayVisibilityPolicy.shouldShow(
                            showLiveCaptionsOnDesktop: false,
                            userHidden: userHidden,
                            hasPersistentNotice: hasPersistentNotice,
                            hideWhenPaused: hideWhenPaused,
                            manualShowOverride: manualShowOverride,
                            inStandby: inStandby
                        ))
                    }
                }
            }
        }
    }

    #expect(OverlayVisibilityPolicy.shouldShow(
        showLiveCaptionsOnDesktop: true,
        userHidden: false,
        hasPersistentNotice: false,
        hideWhenPaused: false,
        manualShowOverride: false,
        inStandby: true
    ))
    #expect(!OverlayVisibilityPolicy.shouldShow(
        showLiveCaptionsOnDesktop: true,
        userHidden: false,
        hasPersistentNotice: false,
        hideWhenPaused: true,
        manualShowOverride: false,
        inStandby: true
    ))
    #expect(OverlayVisibilityPolicy.shouldShow(
        showLiveCaptionsOnDesktop: true,
        userHidden: false,
        hasPersistentNotice: true,
        hideWhenPaused: true,
        manualShowOverride: false,
        inStandby: true
    ))
}

@Test
@MainActor
func editingSpeakerKeepsOverlayExpandedUntilFinished() {
    let live = LiveCaptions()
    live.setVisible(true)
    #expect(live.shouldShowCompactMascot)
    live.setEditingSpeaker(true)
    #expect(!live.shouldShowCompactMascot)
    live.setHoldExpanded(false)
    #expect(!live.shouldShowCompactMascot)
    live.setEditingSpeaker(false)
    #expect(live.shouldShowCompactMascot)
}
