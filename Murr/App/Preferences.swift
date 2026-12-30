import AppKit
import Carbon
import SwiftUI

struct CaptionAppearance: Codable, Equatable {
    var fontName: String?
    var originalSize = 20.0
    var translationSize = 20.0
    var originalColor = ColorValue(red: 1, green: 1, blue: 1)
    var translationColor = ColorValue(red: 0.741, green: 0.741, blue: 0.741)
    var background = ColorValue(red: 0.125, green: 0.125, blue: 0.125)
    var originalOpacity = 1.0
    var translationOpacity = 1.0
    var backgroundOpacity = 0.85
    var lines = 2

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontName = try? container.decodeIfPresent(String.self, forKey: .fontName)
        originalSize = Self.clampSize((try? container.decodeIfPresent(Double.self, forKey: .originalSize)) ?? 20.0)
        translationSize = Self.clampSize((try? container.decodeIfPresent(Double.self, forKey: .translationSize)) ?? 20.0)
        originalColor = (try? container.decodeIfPresent(ColorValue.self, forKey: .originalColor)) ?? ColorValue(red: 1, green: 1, blue: 1)
        translationColor = (try? container.decodeIfPresent(ColorValue.self, forKey: .translationColor)) ?? ColorValue(red: 0.741, green: 0.741, blue: 0.741)
        background = (try? container.decodeIfPresent(ColorValue.self, forKey: .background)) ?? ColorValue(red: 0.125, green: 0.125, blue: 0.125)
        originalOpacity = Self.clampUnit((try? container.decodeIfPresent(Double.self, forKey: .originalOpacity)) ?? 1.0)
        translationOpacity = Self.clampUnit((try? container.decodeIfPresent(Double.self, forKey: .translationOpacity)) ?? 1.0)
        backgroundOpacity = Self.clampUnit((try? container.decodeIfPresent(Double.self, forKey: .backgroundOpacity)) ?? 0.85)
        lines = max(1, min(8, (try? container.decodeIfPresent(Int.self, forKey: .lines)) ?? 2))
    }

    private static func clampSize(_ value: Double) -> Double { value.isFinite ? min(72, max(10, value)) : 20.0 }
    private static func clampUnit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 1.0 }

    func font(size: Double) -> Font {
        if let fontName, NSFont(name: fontName, size: size) != nil {
            return .custom(fontName, size: size)
        }
        return .system(size: size)
    }
}

struct ColorValue: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

    init(red: Double, green: Double, blue: Double) {
        self.red = red.isFinite ? min(1, max(0, red)) : 1
        self.green = green.isFinite ? min(1, max(0, green)) : 1
        self.blue = blue.isFinite ? min(1, max(0, blue)) : 1
    }

    init(_ color: Color) {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }
}

enum ShortcutAction: Int, Identifiable, CaseIterable, Codable {
    case capture = 1, visibility, newArchive, pin, switchSource, backgroundMode
    var id: Self { self }
    var label: String {
        switch self {
        case .capture: "Start or Stop Recognition"
        case .visibility: "Show or Hide Captions"
        case .newArchive: "New Archive"
        case .pin: "Toggle Always on Top"
        case .switchSource: "Switch Audio Source"
        case .backgroundMode: "Toggle Desktop Live Captions"
        }
    }
    var standard: HotKey {
        let key: Int
        switch self {
        case .capture: key = kVK_ANSI_M
        case .visibility: key = kVK_ANSI_H
        case .newArchive: key = kVK_ANSI_N
        case .pin: key = kVK_ANSI_P
        case .switchSource: key = kVK_ANSI_S
        case .backgroundMode: key = kVK_ANSI_B
        }
        return HotKey(code: UInt32(key), modifiers: UInt32(controlKey | optionKey))
    }
}

struct HotKey: Equatable, Codable {
    var code: UInt32
    var modifiers: UInt32

    var modifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    var keyName: String {
        switch Int(code) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        default: break
        }
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return "Key \(code)" }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var state: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let result = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, characters.count, &length, &characters)
        guard result == noErr, length > 0 else { return "Key \(code)" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }

    var menuKeyEquivalent: String? {
        switch Int(code) {
        case kVK_Space: return " "
        case kVK_Return: return "\r"
        case kVK_Tab: return "\t"
        case kVK_Escape: return "\u{1b}"
        case kVK_Delete: return "\u{8}"
        default:
            let name = keyName
            return name.count == 1 ? name.lowercased() : nil
        }
    }

    var label: String {
        let flags = modifierFlags
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + keyName
    }
}

struct Preferences: Codable, Equatable {
    var mode = InputMode.system
    var microphoneUID: String?
    var microphoneNoiseThresholdDB = VoiceGate.defaultMicrophoneThresholdDB
    var neuralVadEnabled = true
    var showLiveCaptionsOnDesktop = true
    var pinned = true
    var hideWhenPaused = false
    var captionMode = CaptionMode.bilingual
    var appearance = CaptionAppearance()
    var sourceLanguage = "auto"
    var targetLanguage = "zh-CN"
    var translates = false
    var languageNotices = true
    var engine = SpeechEngine.automatic
    var model = SpeechModel.tiny
    var lowLatency = true
    var voiceprintEnabled = true
    var shortcuts: [ShortcutAction: HotKey] = [:]

    private enum CodingKeys: String, CodingKey {
        case mode, microphoneUID, microphoneNoiseThresholdDB, neuralVadEnabled, showLiveCaptionsOnDesktop, pinned, hideWhenPaused, captionMode, appearance
        case sourceLanguage, targetLanguage, translates, languageNotices
        case engine, model, lowLatency, voiceprintEnabled, shortcuts
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case displayMode
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        mode = (try? container.decodeIfPresent(InputMode.self, forKey: .mode)) ?? .system
        microphoneUID = try? container.decodeIfPresent(String.self, forKey: .microphoneUID)
        microphoneNoiseThresholdDB = VoiceGate.clampThresholdDB(
            (try? container.decodeIfPresent(Double.self, forKey: .microphoneNoiseThresholdDB)) ?? VoiceGate.defaultMicrophoneThresholdDB
        )
        neuralVadEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .neuralVadEnabled)) ?? true
        if let saved = try? container.decodeIfPresent(Bool.self, forKey: .showLiveCaptionsOnDesktop) {
            showLiveCaptionsOnDesktop = saved
        } else if let legacyMode = try? legacy.decodeIfPresent(String.self, forKey: .displayMode) {
            showLiveCaptionsOnDesktop = legacyMode != "Background Transcription"
        } else {
            showLiveCaptionsOnDesktop = true
        }
        pinned = (try? container.decodeIfPresent(Bool.self, forKey: .pinned)) ?? true
        hideWhenPaused = (try? container.decodeIfPresent(Bool.self, forKey: .hideWhenPaused)) ?? false
        captionMode = (try? container.decodeIfPresent(CaptionMode.self, forKey: .captionMode)) ?? .bilingual
        appearance = (try? container.decodeIfPresent(CaptionAppearance.self, forKey: .appearance)) ?? CaptionAppearance()
        sourceLanguage = (try? container.decodeIfPresent(String.self, forKey: .sourceLanguage)) ?? "auto"
        targetLanguage = (try? container.decodeIfPresent(String.self, forKey: .targetLanguage)) ?? "zh-CN"
        translates = (try? container.decodeIfPresent(Bool.self, forKey: .translates)) ?? false
        languageNotices = (try? container.decodeIfPresent(Bool.self, forKey: .languageNotices)) ?? true
        engine = (try? container.decodeIfPresent(SpeechEngine.self, forKey: .engine)) ?? .automatic
        model = (try? container.decodeIfPresent(SpeechModel.self, forKey: .model)) ?? .tiny
        lowLatency = (try? container.decodeIfPresent(Bool.self, forKey: .lowLatency)) ?? true
        voiceprintEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .voiceprintEnabled)) ?? true
        shortcuts = (try? container.decodeIfPresent([ShortcutAction: HotKey].self, forKey: .shortcuts)) ?? [:]
    }

    var effectiveCaptionMode: CaptionMode { translates ? captionMode : .original }
    var input: CaptureSource { CaptureSource(mode: mode, deviceUID: microphoneUID) }
    var recognition: RecognitionOptions { RecognitionOptions(language: sourceLanguage, engine: engine, model: model, lowLatency: lowLatency) }
    var translation: TranslationOptions { TranslationOptions(enabled: translates, source: sourceLanguage, target: targetLanguage) }
    func hotKey(_ action: ShortcutAction) -> HotKey { shortcuts[action] ?? action.standard }
}

enum OverlayVisibilityPolicy {
    static func shouldShow(
        showLiveCaptionsOnDesktop: Bool,
        userHidden: Bool,
        hasPersistentNotice: Bool,
        hideWhenPaused: Bool,
        manualShowOverride: Bool,
        inStandby: Bool
    ) -> Bool {
        if !showLiveCaptionsOnDesktop {
            return false
        }
        if userHidden {
            return false
        }
        if hasPersistentNotice {
            return true
        }
        if !hideWhenPaused {
            return true
        }
        if manualShowOverride {
            return true
        }
        return !inStandby
    }
}
