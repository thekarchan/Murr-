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
