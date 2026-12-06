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

    var hex: String {
        String(format: "%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ color: Color) {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
    }
}

enum ShortcutAction: Int, Identifiable, CaseIterable, Codable {
    case capture = 1, visibility, newArchive, pin, switchSource
    var id: Self { self }
    var label: String {
        switch self {
        case .capture: "Start or Stop Recognition"
        case .visibility: "Show or Hide Captions"
        case .newArchive: "New Archive"
        case .pin: "Toggle Always on Top"
        case .switchSource: "Switch Audio Source"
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

struct Preferences: Codable {
    var mode = InputMode.system
    var microphoneUID: String?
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
    var shortcuts: [ShortcutAction: HotKey] = [:]

    private enum CodingKeys: String, CodingKey {
        case mode, microphoneUID, pinned, hideWhenPaused, captionMode, appearance
        case sourceLanguage, targetLanguage, translates, languageNotices
        case engine, model, lowLatency, shortcuts
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decodeIfPresent(InputMode.self, forKey: .mode) ?? .system
        microphoneUID = try container.decodeIfPresent(String.self, forKey: .microphoneUID)
        pinned = try container.decodeIfPresent(Bool.self, forKey: .pinned) ?? true
        hideWhenPaused = try container.decodeIfPresent(Bool.self, forKey: .hideWhenPaused) ?? false
        captionMode = try container.decodeIfPresent(CaptionMode.self, forKey: .captionMode) ?? .bilingual
        appearance = try container.decodeIfPresent(CaptionAppearance.self, forKey: .appearance) ?? CaptionAppearance()
        sourceLanguage = try container.decodeIfPresent(String.self, forKey: .sourceLanguage) ?? "auto"
        targetLanguage = try container.decodeIfPresent(String.self, forKey: .targetLanguage) ?? "zh-CN"
        translates = try container.decodeIfPresent(Bool.self, forKey: .translates) ?? false
        languageNotices = try container.decodeIfPresent(Bool.self, forKey: .languageNotices) ?? true
        engine = try container.decodeIfPresent(SpeechEngine.self, forKey: .engine) ?? .automatic
        model = try container.decodeIfPresent(SpeechModel.self, forKey: .model) ?? .tiny
        lowLatency = try container.decodeIfPresent(Bool.self, forKey: .lowLatency) ?? true
        shortcuts = try container.decodeIfPresent([ShortcutAction: HotKey].self, forKey: .shortcuts) ?? [:]
    }

    var effectiveCaptionMode: CaptionMode { translates ? captionMode : .original }
    var input: CaptureSource { CaptureSource(mode: mode, deviceUID: microphoneUID) }
    var recognition: RecognitionOptions { RecognitionOptions(language: sourceLanguage, engine: engine, model: model, lowLatency: lowLatency) }
    var translation: TranslationOptions { TranslationOptions(enabled: translates, source: sourceLanguage, target: targetLanguage) }
    func hotKey(_ action: ShortcutAction) -> HotKey { shortcuts[action] ?? action.standard }
}
