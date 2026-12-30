import CoreAudio
import Foundation
import SwiftUI
import Testing

@Test(arguments: Array(0..<64))
func voiceGateDoesNotFlickerAfterLongDigitalSilence(seed: Int) {
    var random = SeededValues(seed)
    let count = Int.random(in: 256...1024, using: &random)
    let silence = [Float](repeating: 0, count: count)
    var gate = VoiceGate()
    var time = 0.0
    // Sit in digital silence for > 5.5 seconds so unvoicedDuration >= 5.0 and restingOnUnvoiced == false.
    let silentFrames = Int(ceil(5.6 * Double(AudioFrame.rate) / Double(count)))
    for _ in 0..<silentFrames {
        _ = gate.process(AudioFrame(track: .system, time: time, samples: silence))
        time += Double(count) / Double(AudioFrame.rate)
    }
    // Now deliver two frames of quiet hum (above wakesFromSilence 0.00012, below voiced threshold).
    let amp: Float = 0.00018
    let hum = (0..<count).map { $0.isMultiple(of: 2) ? amp : -amp }
    let (_, wake1) = gate.process(AudioFrame(track: .system, time: time, samples: hum))
    time += Double(count) / Double(AudioFrame.rate)
    let (_, wake2) = gate.process(AudioFrame(track: .system, time: time, samples: hum))
    #expect(wake1 == true)
    #expect(wake2 != false)
}

@Test(arguments: Array(0..<96))
func phraseAccumulatorNeverEmitsUncompletableDraft(seed: Int) {
    var random = SeededValues(seed)
    var acc = PhraseAccumulator(firstDraftSamples: 3_680, interimStepSamples: 4_000, silenceThreshold: 4_480)
    var time = 0.0
    var emittedDraft = false
    for _ in 0..<60 {
        let count = [256, 512, 1024][Int.random(in: 0..<3, using: &random)]
        let voiced = Int.random(in: 0..<4, using: &random) == 0
        let frame = AudioFrame(track: .system, time: time, samples: [Float](repeating: voiced ? 0.1 : 0, count: count))
        time += frame.duration
        if let work = acc.add(SpeechFrame(frame: frame, voiced: voiced), interim: true) {
            if work.final {
                emittedDraft = false
            } else {
                emittedDraft = true
            }
        }
    }
    let finalPhrase = acc.complete()
    if emittedDraft {
        #expect(finalPhrase != nil)
        #expect(finalPhrase?.final == true)
    }
}

@Test(arguments: Array(0..<64))
func audioDrainTimestampIsMonotonic(seed: Int) {
    var random = SeededValues(seed)
    var expected: Double? = nil
    for step in 0..<48 {
        let candidate: Double = switch step % 5 {
        case 0: Double.random(in: -5...50, using: &random)
        case 1: (expected ?? 1) - Double.random(in: 0.12...2.0, using: &random)
        case 2: (expected ?? 1) + Double.random(in: -0.11...0.11, using: &random)
        case 3: .nan
        default: (expected ?? 0) + Double.random(in: 0...1.0, using: &random)
        }
        let next = AudioCapture.nextFrameTime(seconds: candidate, expected: expected)
        #expect(next.isFinite)
        #expect(next >= 0)
        if let prev = expected { #expect(next >= prev) }
        expected = next + 0.032
    }
}

@Test(arguments: Array(0..<32))
func audioRingPreservesOrderDownmixAndCapacityBounds(seed: Int) throws {
    var random = SeededValues(seed)
    let ring = try #require(MRRingCreate())
    defer { MRRingDestroy(ring) }

    // Write 40 stereo frames (wrapping the 32-slot ring) by reading as we go.
    var scratch = [Float](repeating: 0, count: Int(MRRingFrameCapacity))
    for i in 0..<40 {
        let frames = Int.random(in: 16...256, using: &random)
        let leftVal = Float(i) * 0.25
        let rightVal = Float(i) * 0.75
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for f in 0..<frames {
            interleaved[f * 2] = leftVal
            interleaved[f * 2 + 1] = rightVal
        }
        interleaved.withUnsafeMutableBufferPointer { buf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2,
                    mDataByteSize: UInt32(frames * 2 * MemoryLayout<Float>.size),
                    mData: buf.baseAddress
                )
            )
            MRRingWrite(ring, &abl, UInt64(i + 1))
        }
        var hostTime: UInt64 = 0
        let cap = UInt32(min(frames, 128))
        let readCount = MRRingRead(ring, &scratch, cap, &hostTime)
        #expect(readCount == cap)
        #expect(hostTime == UInt64(i + 1))
        let expected = 0.5 * (leftVal + rightVal)
        for f in 0..<Int(readCount) {
            #expect(abs(scratch[f] - expected) < 0.0001)
        }
    }
    #expect(!MRRingTakeOverflow(ring))
}

private func referenceClean(_ raw: String) -> String {
    guard !raw.isEmpty else { return "" }
    let strippedTags = raw.replacingOccurrences(of: #"<\|[^>]*\|>|\[[^\]]*\]|[♪🎵🎶]+"#, with: " ", options: .regularExpression)
    let chars = Array(strippedTags)
    let preserved: Set<Character> = ["'", "’", "-"]
    let joiners: Set<Character> = [".", ":"]
    var out = String()
    for index in chars.indices {
        let ch = chars[index]
        if ch.isLetter || ch.isNumber || ch.isCurrencySymbol || ch == "%"
            || ch.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) {
            out.append(ch)
        } else if ch.isWhitespace {
            out.append(" ")
        } else {
            let prev = index > 0 ? chars[index - 1] : nil
            let next = index + 1 < chars.count ? chars[index + 1] : nil
            if joiners.contains(ch), let prev, let next, prev.isNumber, next.isNumber {
                out.append(ch)
            } else if preserved.contains(ch), let prev, let next,
                      (prev.isLetter || prev.isNumber), (next.isLetter || next.isNumber) {
                out.append(ch)
            } else {
                out.append(" ")
            }
        }
    }
    return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

@Test(arguments: Array(0..<96))
func captionFormattingCleanMatchesRegexReferenceAndIsIdempotent(seed: Int) {
    var random = SeededValues(seed)
    let pieces = [
        "Hello,", "don't", "well-known", "12:30", "3.14%", "$99.5", "測試。", "粵語！",
        "<|zh|>", "<|NEUTRAL|>", "[MUSIC]", "[applause]", "♪", "🎵🎶", "   ", "...", "—", "café's", "a-b", "<|broken>tag|>"
    ]
    let raw = (0..<Int.random(in: 1...12, using: &random))
        .map { _ in pieces[Int.random(in: 0..<pieces.count, using: &random)] }
        .joined(separator: seed.isMultiple(of: 2) ? " " : "")
    let actual = CaptionFormatting.clean(raw)
    let expected = referenceClean(raw)
    #expect(actual == expected)
    #expect(CaptionFormatting.clean(actual) == actual)
}

@Test(arguments: Array(0..<64))
func whisperDecoderClampsNegativeAndOversizedTimestamps(seed: Int) {
    var random = SeededValues(seed)
    let duration = Double.random(in: 0...30, using: &random)
    let t0 = Int64.random(in: -500...4000, using: &random)
    let t1 = Int64.random(in: -500...4000, using: &random)
    let range = WhisperDecoder.clampedSegmentRange(t0: t0, t1: t1, duration: duration)
    #expect(range.start >= 0)
    #expect(range.start <= range.end)
    #expect(range.end <= duration)
}

@Test(arguments: Array(0..<16))
func archiveStoreSupportsUnicodeCaseInsensitiveAndShortSearch(seed: Int) async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = ArchiveStore(url: url)
    let session = ArchiveEntry(title: "Café Éclair \(seed)", source: "Microphone", started: Date(timeIntervalSince1970: Double(seed)))
    let caption = Caption(start: 0, end: 1, original: "測試 Über", sourceLanguage: "zh-TW")
    try await store.append(caption, to: session)
    // NaN timestamps must be safely ignored rather than failing NOT NULL.
    try await store.append(Caption(start: .nan, end: 2, original: "bad", sourceLanguage: "en"), to: session)
    #expect(try await store.sessions(matching: "éclair").map(\.id) == [session.id])
    #expect(try await store.sessions(matching: "über").map(\.id) == [session.id])
    #expect(try await store.sessions(matching: "測試").map(\.id) == [session.id])
    #expect(try await store.captions(in: session.id).count == 1)
}

@Test(arguments: Array(0..<32))
func transcriptFileSanitizesArrowsAndClampsTimestamps(seed: Int) throws {
    let session = ArchiveEntry(title: "Test \(seed)", source: "System Audio", started: Date(timeIntervalSince1970: 0))
    let caption = Caption(
        start: seed.isMultiple(of: 2) ? -5 : .nan,
        end: seed.isMultiple(of: 3) ? 10 : -1,
        original: "A --> B\n\nNext line",
        sourceLanguage: "en",
        translation: "C --> D"
    )
    let transcript = ArchivedTranscript(session: session, captions: [caption])
    for format in ExportFormat.allCases {
        let data = try TranscriptFile.encode(transcript, format: format)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.isEmpty)
        if format == .srt || format == .vtt {
            // Only the single timing line should contain "-->".
            let arrowLines = text.split(separator: "\n").filter { $0.contains("-->") }
            #expect(arrowLines.count == 1)
        }
    }
}

@Test(arguments: Array(1...16))
func liveTranslationTargetSwitchClearsStalePendingFinals(revision: Int) async throws {
    let url = try temporaryArchive()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let store = ArchiveStore(url: url)
    let translator = LiveTranslation(store: store, event: { _, _, _ in }, notice: { _ in })
    await translator.configure(TranslationOptions(enabled: true, target: "fr"), revision: revision)
    let caption = Caption(start: 0, end: 1, original: "Hello \(revision)", sourceLanguage: "en")
    await translator.submit(caption)
    await translator.configure(TranslationOptions(enabled: true, target: "de"), revision: revision + 1)
    let targets = await translator.pendingFinalTargets()
    #expect(!targets.contains("fr"))
    await translator.finish()
}

@Test(arguments: Array(0..<24))
@MainActor
func liveCaptionsReplacePreservesDraftTranslationAndSyncsPlayback(seed: Int) {
    let live = LiveCaptions()
    live.setVisible(true)
    live.setDraft("Hello \(seed)", mergesWithLast: false)
    #expect(live.playbackActive)
    #expect(live.voiceActive)
    live.setDraftTranslation("Bonjour \(seed)", mergesWithLast: false)
    let unseen = Caption(start: 0, end: 1, original: "Hello \(seed)", sourceLanguage: "en")
    live.replace(unseen)
    #expect(live.captions.first?.translation == "Bonjour \(seed)")
    #expect(live.translationDraftHandoff(for: unseen.id) == "Bonjour \(seed)")
}

@Test(arguments: Array(0..<24))
func preferencesResilientDecodingClampsOutOfRangeValues(seed: Int) throws {
    let json = """
    {
      "mode": "Application",
      "pinned": false,
      "appearance": {
        "originalSize": -50,
        "translationSize": 999,
        "originalOpacity": 5.0,
        "backgroundOpacity": -2.0,
        "lines": 0
      },
      "sourceLanguage": "ja-JP"
    }
    """
    let decoded = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    #expect(decoded.mode == .system)
    #expect(decoded.showLiveCaptionsOnDesktop == true)
    #expect(decoded.microphoneNoiseThresholdDB == VoiceGate.defaultMicrophoneThresholdDB)
    #expect(decoded.pinned == false)
    #expect(decoded.sourceLanguage == "ja-JP")
    #expect(decoded.appearance.originalSize == 10)
    #expect(decoded.appearance.translationSize == 72)
    #expect(decoded.appearance.originalOpacity == 1)
    #expect(decoded.appearance.backgroundOpacity == 0)
    #expect(decoded.appearance.lines == 1)

    let legacyBackgroundJSON = #"{"displayMode": "Background Transcription"}"#
    let legacyBackground = try JSONDecoder().decode(Preferences.self, from: Data(legacyBackgroundJSON.utf8))
    #expect(legacyBackground.showLiveCaptionsOnDesktop == false)

    let legacyOverlayJSON = #"{"displayMode": "Live Captions"}"#
    let legacyOverlay = try JSONDecoder().decode(Preferences.self, from: Data(legacyOverlayJSON.utf8))
    #expect(legacyOverlay.showLiveCaptionsOnDesktop == true)

    var hiddenDesktopPrefs = Preferences()
    hiddenDesktopPrefs.showLiveCaptionsOnDesktop = false
    hiddenDesktopPrefs.microphoneNoiseThresholdDB = -26
    let roundTrip = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(hiddenDesktopPrefs))
    #expect(roundTrip.showLiveCaptionsOnDesktop == false)
    #expect(roundTrip.microphoneNoiseThresholdDB == -26)
    #expect(VoiceGate.clampThresholdDB(-100) == VoiceGate.microphoneThresholdDBRange.lowerBound)
    #expect(VoiceGate.clampThresholdDB(5) == VoiceGate.microphoneThresholdDBRange.upperBound)
    #expect(VoiceGate.clampThresholdDB(.nan) == VoiceGate.defaultMicrophoneThresholdDB)
}

@Test
func languageStabilizerProtectsUnclearChineseAndAllowsGenuineSwitches() {
    // 1. SenseVoice: first short mumbled Chinese misclassified as Korean is rescued via preferredHint.
    var sv = LanguageStabilizer(preferredHint: "zh")
    #expect(sv.evaluateSenseVoice(detected: "ko", text: "그", duration: 0.9, final: true) == .redecode("zh"))
    sv.confirmFinal(language: "zh", visualLength: 2)
    #expect(sv.dominant == "zh")

    // Unclear Chinese misclassified as ko/ja/yue/short en stays locked to zh.
    #expect(sv.evaluateSenseVoice(detected: "ko", text: "그거는", duration: 1.4, final: true) == .redecode("zh"))
    #expect(sv.evaluateSenseVoice(detected: "ja", text: "えっとね", duration: 1.1, final: true) == .redecode("zh"))
    #expect(sv.evaluateSenseVoice(detected: "yue", text: "呢個係", duration: 1.0, final: true) == .redecode("zh"))
    #expect(sv.evaluateSenseVoice(detected: "en", text: "yeah", duration: 0.8, final: true) == .redecode("zh"))
    #expect(sv.dominant == "zh")

    // Genuine multi-word English utterance switches immediately.
    #expect(sv.evaluateSenseVoice(
        detected: "en",
        text: "Welcome everyone to today's design review",
        duration: 2.3,
        final: true
    ) == .accept("en"))
    #expect(sv.dominant == "en")

    // Two consecutive substantial Japanese phrases switch dominant to ja.
    #expect(sv.evaluateSenseVoice(detected: "ja", text: "ありがとうございます", duration: 1.5, final: true) == .redecode("en"))
    #expect(sv.dominant == "en")
    #expect(sv.evaluateSenseVoice(detected: "ja", text: "よろしくお願いします", duration: 1.6, final: true) == .accept("ja"))
    #expect(sv.dominant == "ja")

    // Non-speech event filtering.
    #expect(LanguageStabilizer.isNonSpeechEvent("<|BGM|>"))
    #expect(LanguageStabilizer.isNonSpeechEvent("<|Breath|>"))
    #expect(!LanguageStabilizer.isNonSpeechEvent("<|Speech|>"))
    #expect(!LanguageStabilizer.isNonSpeechEvent(nil))

    // 2. Whisper: uncertain first phrase prefers preferredHint when close behind.
    var wh = LanguageStabilizer(preferredHint: "zh")
    #expect(wh.resolveWhisper(
        topLanguage: "cy", topProbability: 0.32, dominantProbability: 0, preferredProbability: 0.25,
        duration: 0.9, final: true
    ) == "zh")
    #expect(wh.dominant == "zh")

    // Ambiguous / short flip away from zh stays locked to zh.
    #expect(wh.resolveWhisper(
        topLanguage: "ko", topProbability: 0.58, dominantProbability: 0.22, preferredProbability: 0.22,
        duration: 1.1, final: true
    ) == "zh")
    #expect(wh.dominant == "zh")

    // High-confidence long English phrase switches cleanly.
    #expect(wh.resolveWhisper(
        topLanguage: "en", topProbability: 0.92, dominantProbability: 0.03, preferredProbability: 0.03,
        duration: 2.2, final: true
    ) == "en")
    #expect(wh.dominant == "en")
}

@Test
func speechNoiseFilterRejectsNonSpeechAndHallucinations() {
    // Non-speech events with short hallucinated text are rejected.
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "谢谢", duration: 0.8, isNonSpeechEvent: true))
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "哈哈哈", duration: 1.0, isNonSpeechEvent: true))
    // Substantial real speech over BGM is preserved.
    #expect(!SpeechNoiseFilter.isLikelyHallucination(text: "今天我们来讨论一下方案", duration: 2.2, isNonSpeechEvent: true))

    // High Whisper no_speech_prob is rejected.
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "Hello everyone", duration: 1.2, noSpeechProb: 0.65))
    // Known silence boilerplate with moderate no_speech_prob is rejected.
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "Thanks for watching.", duration: 1.0, noSpeechProb: 0.42))
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "字幕由社区提供", duration: 1.0, noSpeechProb: 0.40))

    // Isolated short fillers when idle are rejected, but allowed in active conversation.
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "嗯", duration: 0.35, inActiveConversation: false))
    #expect(SpeechNoiseFilter.isLikelyHallucination(text: "uh", duration: 0.40, inActiveConversation: false))
    #expect(!SpeechNoiseFilter.isLikelyHallucination(text: "嗯", duration: 0.35, inActiveConversation: true))
    // Normal short words are preserved.
    #expect(!SpeechNoiseFilter.isLikelyHallucination(text: "好的", duration: 0.45, inActiveConversation: false))
    #expect(!SpeechNoiseFilter.isLikelyHallucination(text: "OK sure", duration: 0.50, inActiveConversation: false))
}

@Test
@MainActor
func liveCaptionsExpandsOnlyOnRecognizedText() {
    let live = LiveCaptions()
    #expect(live.shouldShowCompactMascot)
    // Raw voice/sound activity alone must not expand the desktop caption overlay.
    live.setVoiceActive(true)
    #expect(live.shouldShowCompactMascot)
    // Recognized draft text immediately expands the overlay.
    live.setDraft("你好")
    #expect(!live.shouldShowCompactMascot)
    live.setDraft("")
    // Confirmed caption also keeps the overlay expanded.
    live.append(Caption(start: 0, end: 1, original: "你好世界", sourceLanguage: "zh"))
    #expect(!live.shouldShowCompactMascot)
}
