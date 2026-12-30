import AppKit
import SwiftUI

struct CaptionOverlay: View {
    let controller: MurrController
    var morph: OverlayMorphState = OverlayMorphState()
    var playState: MascotPlayState = MascotPlayState()
    let pin: () -> Void
    let hide: () -> Void
    var setCompact: (Bool) -> Void = { _ in }
    var onMascotHoverChange: (Bool) -> Void = { _ in }
    var onBeginTextEditing: () -> Void = {}

    @State private var hovering = false
    @State private var contentHeight: CGFloat = 0
    @State private var compactDisplayed = true
    @State private var peekCollapseTask: Task<Void, Never>?
    @State private var editingSpeaker: EditingSpeaker?
    @FocusState private var focused: Control?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private enum Control: Hashable { case pin, hide }
    private struct EditingSpeaker: Equatable {
        let captionID: UUID
        let originalLabel: String
    }

    var body: some View {
        let appearance = controller.preferences.appearance
        let mode = controller.preferences.effectiveCaptionMode
        let live = controller.live
        let wantsCompact = live.shouldShowCompactMascot
        let bgColor = appearance.background.color.opacity(reduceTransparency ? 1 : appearance.backgroundOpacity)

        let activeProgress = morph.isCanvasMode ? morph.progress : (compactDisplayed ? 1.0 : 0.0)

        ZStack(alignment: .topTrailing) {
            if !compactDisplayed || morph.isCanvasMode {
                expandedCaptionsView(appearance: appearance, mode: mode, live: live)
                    .modifier(MorphLayerBlendModifier(
                        progress: activeProgress,
                        isCanvasMode: morph.isCanvasMode,
                        isCompactLayer: false,
                        expandedSize: morph.expandedSize
                    ))
            }
            if compactDisplayed || morph.isCanvasMode {
                compactMascotView(appearance: appearance, live: live)
                    .modifier(MorphLayerBlendModifier(
                        progress: activeProgress,
                        isCanvasMode: morph.isCanvasMode,
                        isCompactLayer: true,
                        expandedSize: morph.expandedSize
                    ))
            }
        }
        .modifier(MorphCapsuleFrameModifier(
            progress: activeProgress,
            isCanvasMode: morph.isCanvasMode,
            expandedLocal: morph.expandedLocal,
            compactLocal: morph.compactLocal,
            backgroundColor: bgColor,
            showContrastBorder: contrast == .increased
        ))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            compactDisplayed = wantsCompact
            setCompact(wantsCompact)
        }
        .onChange(of: live.visible) { _, isVisible in
            if isVisible {
                peekCollapseTask?.cancel()
                compactDisplayed = wantsCompact
                setCompact(wantsCompact)
            } else {
                hovering = false
                cancelSpeakerEdit()
                live.setHoldExpanded(false)
            }
        }
        .onChange(of: wantsCompact) { _, shouldCompact in
            peekCollapseTask?.cancel()
            if !shouldCompact {
                applyCompactState(false)
            } else if (!hovering && editingSpeaker == nil) || live.captions.isEmpty {
                applyCompactState(true)
            }
        }
        .onHover { isHovering in
            guard !morph.isCanvasMode else { return }
            peekCollapseTask?.cancel()
            if isHovering, !compactDisplayed {
                controller.refreshSourceBadge()
            }
            hovering = isHovering
            live.setHoldExpanded(!compactDisplayed && isHovering)
            if compactDisplayed {
                onMascotHoverChange(isHovering)
            }
            if !isHovering, editingSpeaker == nil {
                if live.userPeekExpanded, live.silentIdle {
                    peekCollapseTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled, !hovering, editingSpeaker == nil, live.silentIdle, live.draft.isEmpty else { return }
                        live.collapseToMascot()
                    }
                } else if live.shouldShowCompactMascot, !compactDisplayed {
                    applyCompactState(true)
                }
            }
        }
        .contextMenu {
            if compactDisplayed, !live.captions.isEmpty {
                Button("Show Recent Captions") {
                    live.expandFromPeek()
                }
            } else if !compactDisplayed, !live.captions.isEmpty, live.draft.isEmpty, live.persistentNotice == nil {
                Button("Minimize to Mascot") {
                    live.collapseToMascot()
                }
            }
            if !live.captions.isEmpty {
                Button("Copy Visible Transcript") {
                    let text = live.captions.map { caption in
                        let parts = mode == .original ? [caption.original]
                            : mode == .translated ? [caption.translation ?? caption.original]
                            : [caption.original, caption.translation].compactMap { $0 }
                        let body = parts.joined(separator: "\n")
                        return caption.speaker.map { "\($0): \(body)" } ?? body
                    }.joined(separator: "\n\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            Button(controller.preferences.pinned ? "Unpin" : "Always on Top", action: pin)
            Button("Hide Captions", action: hide)
        }
        .accessibilityLabel(compactDisplayed ? "Live Captions Standby" : "Live Captions")
    }

    @ViewBuilder
    private func compactMascotView(appearance: CaptionAppearance, live: LiveCaptions) -> some View {
        CompactMascotView(
            appearance: appearance,
            processingAudio: controller.isWorking,
            voiceActive: live.voiceActive,
            hovering: hovering && !morph.isCanvasMode,
            visible: live.visible,
            morphPhase: morph.phase,
            playState: playState
        )
        .overlay(alignment: .topTrailing) {
            Button(action: hide) {
                Image(systemName: "xmark")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 13, height: 13)
                    .background(.black.opacity(0.55), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(2.5)
            .opacity(hovering && !morph.isCanvasMode ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .help("Hide Captions")
            .accessibilityLabel("Hide Captions")
        }
    }

    private func applyCompactState(_ compact: Bool) {
        guard compactDisplayed != compact else { return }
        hovering = false
        if compact {
            cancelSpeakerEdit()
            controller.live.setHoldExpanded(false)
        }
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.18)) {
                compactDisplayed = compact
            }
        } else {
            compactDisplayed = compact
        }
        setCompact(compact)
    }

    @ViewBuilder
    private func expandedCaptionsView(appearance: CaptionAppearance, mode: CaptionMode, live: LiveCaptions) -> some View {
        let inlineDraft = !live.draft.isEmpty && live.draftMergesWithLast && !live.captions.isEmpty
            && (mode != .translated || !live.draftTranslation.isEmpty || live.captions.last?.translation != nil)
        let lastCaptionID = live.captions.last?.id
        let draftTrans = live.draftTranslation.isEmpty ? nil : live.draftTranslation
        let scrollTrigger = ScrollTrigger(
            lastID: lastCaptionID,
            lastOriginal: live.captions.last?.original,
            lastTranslation: live.captions.last?.translation,
            draft: live.draft,
            draftTranslation: live.draftTranslation,
            draftMerges: live.draftMergesWithLast
        )
        GeometryReader { geometry in
            let contentWidth = max(100, geometry.size.width - 44)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(live.captions) { caption in
                            let isInlineTarget = inlineDraft && caption.id == lastCaptionID
                            let displayOriginal = isInlineTarget
                                ? (caption.original + " " + live.draft)
                                : caption.original
                            let usesDraftTranslation = isInlineTarget && draftTrans != nil
                            let displayTranslated = usesDraftTranslation ? draftTrans : caption.translation
                            let committedOriginalTiming = live.originalTiming(for: caption.id)
                            let committedTranslationTiming = live.translationTiming(for: caption.id)
                            let originalTiming = if isInlineTarget, let timing = live.draftTiming {
                                CaptionTextTiming(at: timing.changeTime, entering: false, previous: committedOriginalTiming)
                            } else {
                                committedOriginalTiming
                            }
                            let translationTiming = if usesDraftTranslation, let timing = live.draftTranslationTiming {
                                caption.translation?.isEmpty == false
                                    ? CaptionTextTiming(at: timing.changeTime, entering: false, previous: committedTranslationTiming)
                                    : timing
                            } else {
                                committedTranslationTiming
                            }
                            let isEditingThisSpeaker = editingSpeaker?.captionID == caption.id
                            CaptionText(original: displayOriginal, translated: displayTranslated,
                                        mode: mode, appearance: appearance,
                                        width: contentWidth,
                                        speaker: caption.speaker,
                                        animate: !reduceMotion,
                                        originalTiming: originalTiming,
                                        translationTiming: translationTiming,
                                        draftHandoff: live.draftHandoff(for: caption.id),
                                        translationDraftHandoff: live.translationDraftHandoff(for: caption.id),
                                        isEditingSpeaker: isEditingThisSpeaker,
                                        enrolledSpeakerNames: availableSpeakerNames(live: live),
                                        onBeginEditSpeaker: { label in
                                            beginSpeakerEdit(captionID: caption.id, label: label)
                                        },
                                        onCommitSpeaker: { newName in
                                            commitSpeakerEdit(newName)
                                        },
                                        onCancelSpeaker: {
                                            if editingSpeaker?.captionID == caption.id {
                                                cancelSpeakerEdit()
                                            }
                                        })
                                .id(caption.id)
                        }
                        if !live.draft.isEmpty, !inlineDraft, (mode != .translated || draftTrans != nil) {
                            CaptionText(original: live.draft, translated: draftTrans,
                                        mode: mode == .bilingual && draftTrans == nil ? .original : mode,
                                        appearance: appearance, width: contentWidth,
                                        animate: !reduceMotion,
                                        originalTiming: live.draftTiming,
                                        translationTiming: live.draftTranslationTiming)
                                .opacity(CaptionMotion.draftOpacity)
                        }
                        Color.clear.frame(height: 1)
                            .id("latest")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 30)
                    .padding(.bottom, 14)
                    .background {
                        GeometryReader { stackGeometry in
                            Color.clear.preference(key: ContentHeightKey.self, value: stackGeometry.size.height)
                        }
                    }
                }
                .onPreferenceChange(ContentHeightKey.self) { newHeight in
                    let grew = newHeight > contentHeight
                    contentHeight = newHeight
                    guard !hovering, editingSpeaker == nil, grew, newHeight > geometry.size.height else { return }
                    scrollToLatest(scroll)
                }
                .scrollIndicators(.never)
                .mask {
                    let h = max(1, geometry.size.height)
                    let clearStop = min(0.18, 6.0 / h)
                    let opaqueStop = min(0.32, 26.0 / h)
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: clearStop),
                            .init(color: .black, location: opaqueStop),
                            .init(color: .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .onChange(of: scrollTrigger) { _, _ in
                    guard !hovering, editingSpeaker == nil, contentHeight > geometry.size.height else { return }
                    scrollToLatest(scroll)
                }
                .onChange(of: geometry.size) { _, newSize in
                    guard !hovering, editingSpeaker == nil, contentHeight > newSize.height else { return }
                    scroll.scrollTo("latest", anchor: .bottom)
                }
                .onChange(of: hovering) { wasHovering, isHovering in
                    guard wasHovering, !isHovering, editingSpeaker == nil, contentHeight > geometry.size.height else { return }
                    scrollToLatest(scroll)
                }
                .onChange(of: editingSpeaker) { wasEditing, isEditing in
                    guard wasEditing != nil, isEditing == nil, !hovering, contentHeight > geometry.size.height else { return }
                    scrollToLatest(scroll)
                }
                .onAppear {
                    if contentHeight > geometry.size.height {
                        scroll.scrollTo("latest", anchor: .bottom)
                    }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                overlayButton(controller.preferences.pinned ? "Unpin" : "Always on Top",
                              symbol: controller.preferences.pinned ? "pin.fill" : "pin", rotation: 45,
                              control: .pin, action: pin)
                overlayButton("Hide Captions", symbol: "xmark", control: .hide, action: hide)
            }
            .padding(5)
            .opacity(hovering || focused != nil ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        }
        .overlay(alignment: .topLeading) {
            if let notice = live.persistentNotice ?? live.notice {
                Label(notice, systemImage: live.persistentNotice == nil ? "info.circle" : "exclamationmark.triangle")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
                    .padding(6)
                    .padding(.trailing, 68)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            } else if let badge = live.sourceBadge {
                HStack(spacing: 5) {
                    if let icon = badge.icon {
                        Image(nsImage: icon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 14, height: 14)
                    } else if let symbol = badge.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    Text(badge.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                .padding(5)
                .padding(.trailing, 68)
                .opacity(hovering || focused != nil || (live.captions.isEmpty && live.draft.isEmpty) ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
                .allowsHitTesting(false)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Audio source: \(badge.name)")
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: live.notice == nil ? 0.15 : 0.18), value: live.notice)
    }

    private func scrollToLatest(_ scroll: ScrollViewProxy) {
        if reduceMotion {
            scroll.scrollTo("latest", anchor: .bottom)
        } else {
            withAnimation(CaptionMotion.scrollAnimation) {
                scroll.scrollTo("latest", anchor: .bottom)
            }
        }
    }

    private func availableSpeakerNames(live: LiveCaptions) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for name in controller.voiceprint.speakers.map(\.name) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }
        for caption in live.captions {
            guard let name = caption.speaker?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  !name.hasPrefix("Speaker ") else { continue }
            if seen.insert(name.lowercased()).inserted {
                result.append(name)
            }
        }
        return result
    }

    private func beginSpeakerEdit(captionID: UUID, label: String) {
        peekCollapseTask?.cancel()
        editingSpeaker = EditingSpeaker(captionID: captionID, originalLabel: label)
        controller.live.setEditingSpeaker(true)
        onBeginTextEditing()
    }

    private func cancelSpeakerEdit() {
        guard editingSpeaker != nil else { return }
        editingSpeaker = nil
        controller.live.setEditingSpeaker(false)
    }

    private func commitSpeakerEdit(_ rawName: String) {
        guard let target = editingSpeaker else { return }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelSpeakerEdit()
        guard !trimmed.isEmpty else { return }
        guard let sessionID = controller.currentArchiveID ?? controller.liveArchiveID else {
            if target.originalLabel != trimmed {
                controller.live.renameSpeaker(from: target.originalLabel, to: trimmed)
                controller.live.show("Renamed to \(trimmed)")
            }
            return
        }
        Task {
            do {
                let savedVoiceprint = try await controller.claimSpeaker(
                    from: target.originalLabel,
                    to: trimmed,
                    in: sessionID,
                    rememberVoiceprint: true
                )
                if savedVoiceprint {
                    controller.live.show("Saved voiceprint for \(trimmed)")
                } else if target.originalLabel != trimmed {
                    controller.live.show("Renamed to \(trimmed)")
                }
            } catch {
                controller.live.show(error.localizedDescription)
            }
        }
    }

    private func overlayButton(_ name: String, symbol: String, rotation: Double = 0, control: Control,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(rotation))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .focused($focused, equals: control)
        .help(name)
        .accessibilityLabel(name)
    }
}

private struct MorphLayerBlendModifier: AnimatableModifier {
    var progress: CGFloat
    let isCanvasMode: Bool
    let isCompactLayer: Bool
    let expandedSize: CGSize

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = max(0, min(1, progress))
        if !isCanvasMode {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !isCompactLayer {
            let expProgress = max(0, min(1, clamped / 0.46))
            let expEase = 1 - pow(1 - expProgress, 2.2)
            content
                .frame(width: expandedSize.width, height: expandedSize.height)
                .scaleEffect(1 - 0.08 * expEase, anchor: .topTrailing)
                .blur(radius: 4.2 * expEase)
                .opacity(clamped < 0.65 ? Double(1 - expEase) : 0)
                .allowsHitTesting(false)
        } else {
            let cmpProgress = max(0, min(1, (clamped - 0.30) / 0.70))
            let cmpEase = 1 - pow(1 - cmpProgress, 2.4)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scaleEffect(0.84 + 0.16 * cmpEase)
                .blur(radius: 3.4 * (1 - cmpEase))
                .opacity(clamped > 0.26 ? Double(cmpEase) : 0)
                .allowsHitTesting(false)
        }
    }
}

private struct MorphCapsuleFrameModifier: AnimatableModifier {
    var progress: CGFloat
    let isCanvasMode: Bool
    let expandedLocal: CGRect
    let compactLocal: CGRect
    let backgroundColor: Color
    let showContrastBorder: Bool

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        if !isCanvasMode {
            let restingCompact = progress > 0.5
            let radius: CGFloat = restingCompact ? 15 : 16
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(backgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    if showContrastBorder {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(.white.opacity(0.65), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            let clamped = max(0, min(1, progress))
            let travel = hypot(compactLocal.midX - expandedLocal.midX, compactLocal.midY - expandedLocal.midY)
            let arcLift = travel > 80 ? -sin(clamped * .pi) * min(20, travel * 0.042) : 0
            let currentX = expandedLocal.minX + (compactLocal.minX - expandedLocal.minX) * progress
            let currentY = expandedLocal.minY + (compactLocal.minY - expandedLocal.minY) * progress + arcLift
            let currentW = max(36, expandedLocal.width + (compactLocal.width - expandedLocal.width) * progress)
            let currentH = max(22, expandedLocal.height + (compactLocal.height - expandedLocal.height) * progress)
            let radius = 16 * (1 - clamped) + min(15, currentH * 0.5) * clamped
            let rimGlow = sin(clamped * .pi)

            content
                .frame(width: currentW, height: currentH, alignment: .topTrailing)
                .background(backgroundColor)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            .white.opacity(showContrastBorder ? 0.65 : Double(0.16 * rimGlow)),
                            lineWidth: showContrastBorder ? 1 : 0.85
                        )
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.34), radius: 13, x: 0, y: 5)
                .offset(x: currentX, y: currentY)
        }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct ScrollTrigger: Equatable {
    let lastID: UUID?
    let lastOriginal: String?
    let lastTranslation: String?
    let draft: String
    let draftTranslation: String
    let draftMerges: Bool
}

private enum CaptionMotion {
    static let draftOpacity: Double = 0.92
    static let tokenFadeDuration: Double = 0.18
    static let tokenBlurRadius: CGFloat = 3
    static let maxStaggerStep: Double = 0.028
    static let maxStaggerSpread: Double = 0.22
    static let scrollAnimation: Animation = .timingCurve(0.22, 1, 0.36, 1, duration: 0.24)
}

struct CaptionText: View {
    let original: String
    let translated: String?
    let mode: CaptionMode
    let appearance: CaptionAppearance
    let width: Double
    var speaker: String? = nil
    var animate: Bool = false
    var originalTiming: CaptionTextTiming? = nil
    var translationTiming: CaptionTextTiming? = nil
    var draftHandoff: String? = nil
    var translationDraftHandoff: String? = nil
    var isEditingSpeaker: Bool = false
    var enrolledSpeakerNames: [String] = []
    var onBeginEditSpeaker: ((String) -> Void)? = nil
    var onCommitSpeaker: ((String) -> Void)? = nil
    var onCancelSpeaker: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let speaker, !speaker.isEmpty {
                SpeakerOverlayBadge(
                    speaker: speaker,
                    fontSize: max(10, min(13, appearance.originalSize * 0.55)),
                    isEditing: isEditingSpeaker,
                    availableNames: enrolledSpeakerNames,
                    onBeginEdit: onBeginEditSpeaker,
                    onCommit: onCommitSpeaker,
                    onCancel: onCancelSpeaker
                )
            }
            if mode != .translated {
                SmoothCaptionBlock(
                    text: original,
                    font: appearance.font(size: appearance.originalSize),
                    baseColor: appearance.originalColor.color,
                    baseOpacity: appearance.originalOpacity,
                    animate: animate,
                    timing: originalTiming,
                    handoff: draftHandoff
                )
                .textSelection(.enabled)
            }
            if mode != .original, let translated, !translated.isEmpty {
                SmoothCaptionBlock(
                    text: translated,
                    font: appearance.font(size: appearance.translationSize),
                    baseColor: appearance.translationColor.color,
                    baseOpacity: appearance.translationOpacity,
                    animate: animate,
                    timing: translationTiming,
                    handoff: translationDraftHandoff
                )
                .textSelection(.enabled)
            }
        }
        .frame(width: width, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}

private struct SpeakerOverlayBadge: View {
    let speaker: String
    let fontSize: CGFloat
    let isEditing: Bool
    let availableNames: [String]
    let onBeginEdit: ((String) -> Void)?
    let onCommit: ((String) -> Void)?
    let onCancel: (() -> Void)?

    @State private var hovering = false

    private var tint: Color { SpeakerAppearance.color(for: speaker) }

    private var popoverPresented: Binding<Bool> {
        Binding(
            get: { isEditing },
            set: { presented in
                if !presented {
                    onCancel?()
                }
            }
        )
    }

    var body: some View {
        let interactive = onBeginEdit != nil
        Button {
            if isEditing {
                onCancel?()
            } else {
                onBeginEdit?(speaker)
            }
        } label: {
            HStack(spacing: 3) {
                Text(speaker)
                    .font(.system(size: fontSize, weight: .semibold))
                if interactive {
                    Image(systemName: "chevron.down")
                        .font(.system(size: max(7, fontSize - 3.5), weight: .bold))
                        .opacity(isEditing || hovering ? 0.9 : 0.55)
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                tint.opacity(isEditing ? 0.34 : (hovering && interactive ? 0.30 : 0.20)),
                in: Capsule()
            )
            .overlay {
                if isEditing {
                    Capsule().strokeBorder(tint.opacity(0.75), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!interactive)
        .textSelection(.disabled)
        .onHover { hovering = $0 }
        .help("Select or create speaker")
        .popover(isPresented: popoverPresented, arrowEdge: .bottom) {
            SpeakerPickerPopover(
                currentSpeaker: speaker,
                existingNames: availableNames,
                onSelect: { selected in
                    onCommit?(selected)
                },
                onCancel: {
                    onCancel?()
                }
            )
        }
    }
}

private struct SpeakerPickerPopover: View {
    let currentSpeaker: String
    let existingNames: [String]
    let onSelect: (String) -> Void
    let onCancel: () -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredNames: [String] {
        guard !trimmedQuery.isEmpty else { return existingNames }
        return existingNames.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var exactMatch: String? {
        guard !trimmedQuery.isEmpty else { return nil }
        return existingNames.first { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    private var canCreate: Bool {
        !trimmedQuery.isEmpty && exactMatch == nil
    }

    private func submitQuery() {
        guard !trimmedQuery.isEmpty else { return }
        onSelect(exactMatch ?? trimmedQuery)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("Search or new speaker…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($searchFocused)
                    .onSubmit {
                        submitQuery()
                    }
                    .onExitCommand {
                        onCancel()
                    }

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            if !filteredNames.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(filteredNames, id: \.self) { name in
                            let rowTint = SpeakerAppearance.color(for: name)
                            let isCurrent = name.caseInsensitiveCompare(currentSpeaker) == .orderedSame
                            Button {
                                onSelect(name)
                            } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(rowTint)
                                        .frame(width: 7, height: 7)
                                    Text(name)
                                        .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(rowTint)
                                    }
                                }
                            }
                            .buttonStyle(SpeakerOptionStyle())
                        }
                    }
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: filteredNames.count <= 6)
            } else if !canCreate {
                Text("Type a name to create a speaker")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }

            if canCreate {
                if !filteredNames.isEmpty {
                    Divider()
                }
                let newTint = SpeakerAppearance.color(for: trimmedQuery)
                Button {
                    onSelect(trimmedQuery)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(newTint)
                        Text("Create “\(trimmedQuery)”")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                }
                .buttonStyle(SpeakerOptionStyle())
            }
        }
        .padding(8)
        .frame(width: 220)
        .onAppear {
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
    }
}

private struct SpeakerOptionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { SpeakerOptionHighlight(isPressed: configuration.isPressed) }
            .contentShape(.rect)
    }
}

// SwiftUI can send an immediate hover exit inside the floating panel's popover.
// Track the visible part of each row without intercepting button clicks.
private struct SpeakerOptionHighlight: NSViewRepresentable {
    let isPressed: Bool

    func makeNSView(context: Context) -> HighlightView {
        let view = HighlightView()
        view.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeAlways],
            owner: view, userInfo: nil
        ))
        return view
    }

    func updateNSView(_ view: HighlightView, context: Context) {
        view.isPressed = isPressed
    }

    final class HighlightView: NSView {
        var isPressed = false { didSet { needsDisplay = true } }
        private var hovering = false { didSet { needsDisplay = true } }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { hovering = true }
        override func mouseExited(with event: NSEvent) { hovering = false }

        override func draw(_ dirtyRect: NSRect) {
            guard hovering || isPressed else { return }
            NSColor.controlAccentColor.withAlphaComponent(isPressed ? 0.36 : 0.22).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        }
    }
}

private struct SmoothCaptionBlock: View {
    let text: String
    let font: Font
    let baseColor: Color
    let baseOpacity: Double
    let animate: Bool
    let changeTime: TimeInterval?

    @State private var reveal: CaptionReveal?

    init(text: String, font: Font, baseColor: Color, baseOpacity: Double,
         animate: Bool, timing: CaptionTextTiming?, handoff: String?) {
        self.text = text
        self.font = font
        self.baseColor = baseColor
        self.baseOpacity = baseOpacity
        self.animate = animate
        changeTime = timing?.changeTime

        let now = Date.timeIntervalSinceReferenceDate
        let initial = animate ? CaptionReveal.onEntry(text: text, time: timing?.entryTime, handoff: handoff, now: now) : nil
        _reveal = State(initialValue: initial)
    }

    var body: some View {
        Group {
            if animate, let reveal {
                TimelineView(.animation) { context in
                    let layers = reveal.layers(at: context.date.timeIntervalSinceReferenceDate,
                                               color: baseColor, opacity: baseOpacity)
                    captionLine(Text(layers.sharp))
                        .overlay(alignment: .topLeading) {
                            if let soft = layers.soft {
                                captionLine(Text(soft))
                                    .blur(radius: CaptionMotion.tokenBlurRadius)
                                    .textSelection(.disabled)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            } else {
                captionLine(Text(text))
                    .foregroundStyle(baseColor.opacity(baseOpacity))
            }
        }
        .onChange(of: text) { oldValue, newValue in
            guard animate, let changeTime else {
                reveal = nil
                return
            }
            let now = Date.timeIntervalSinceReferenceDate
            let previous = reveal?.tokens ?? CaptionTokenizer.tokenize(oldValue).map { TokenReveal(text: $0) }
            let updated = CaptionReveal(text: newValue, previous: previous, startTime: changeTime)
            reveal = updated.endTime > now ? updated : nil
        }
        .onChange(of: animate) { _, enabled in
            if !enabled { reveal = nil }
        }
        .task(id: reveal?.endTime) {
            guard let endTime = reveal?.endTime else { return }
            let remaining = endTime - Date.timeIntervalSinceReferenceDate
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled, reveal?.endTime == endTime else { return }
            reveal = nil
        }
    }

    private func captionLine(_ text: Text) -> some View {
        text
            .font(font)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CaptionReveal {
    let text: String
    let tokens: [TokenReveal]
    let endTime: TimeInterval
    let hasBlurTokens: Bool

    static func onEntry(text: String, time: TimeInterval?, handoff: String?, now: TimeInterval) -> Self? {
        guard let time, time + CaptionMotion.tokenFadeDuration + CaptionMotion.maxStaggerSpread > now else { return nil }
        let previous = CaptionTokenizer.tokenize(handoff ?? "").map {
            TokenReveal(text: $0, startTime: time, startAlpha: CaptionMotion.draftOpacity)
        }
        let reveal = Self(text: text, previous: previous, startTime: time)
        return reveal.endTime > now ? reveal : nil
    }

    init(text: String, previous: [TokenReveal], startTime: TimeInterval) {
        self.text = text
        let next = CaptionTokenizer.tokenize(text)
        let difference = next.difference(from: previous.map(\.text))
        var insertionOffsets = Set<Int>()
        var removalOffsets = Set<Int>()
        for change in difference {
            switch change {
            case let .insert(offset, _, _): insertionOffsets.insert(offset)
            case let .remove(offset, _, _): removalOffsets.insert(offset)
            }
        }
        let lastStep = insertionOffsets.filter { !next[$0].allSatisfy(\.isWhitespace) }.count - 1
        let stagger = lastStep > 0 ? min(CaptionMotion.maxStaggerStep, CaptionMotion.maxStaggerSpread / Double(lastStep)) : 0

        var previousIndex = 0
        var step = 0
        var blurEligible = false
        tokens = next.enumerated().map { index, token in
            if insertionOffsets.contains(index) {
                guard !token.allSatisfy(\.isWhitespace) else { return TokenReveal(text: token) }
                let start = startTime + Double(step) * stagger
                step += 1
                blurEligible = true
                return TokenReveal(text: token, startTime: start, startAlpha: 0)
            }
            while removalOffsets.contains(previousIndex) {
                previousIndex += 1
            }
            let existing = previous[previousIndex]
            previousIndex += 1
            if existing.startTime != nil && existing.startAlpha == 0 { blurEligible = true }
            return existing
        }
        hasBlurTokens = blurEligible
        endTime = tokens.compactMap(\.endTime).max() ?? startTime
    }

    func layers(at now: TimeInterval, color: Color, opacity: Double) -> (sharp: AttributedString, soft: AttributedString?) {
        let settledColor = color.opacity(opacity)
        if now >= endTime {
            var settled = AttributedString(text)
            settled.foregroundColor = settledColor
            return (settled, nil)
        }

        let clearColor = color.opacity(0)
        var sharp = AttributedString()
        var soft = hasBlurTokens ? AttributedString() : nil
        var showsBlur = false
        var settledRun = ""
        settledRun.reserveCapacity(text.utf8.count)

        func flushSettled() {
            guard !settledRun.isEmpty else { return }
            var segment = AttributedString(settledRun)
            segment.foregroundColor = settledColor
            sharp.append(segment)
            if soft != nil {
                segment.foregroundColor = clearColor
                soft?.append(segment)
            }
            settledRun.removeAll(keepingCapacity: true)
        }

        // Both layers use the same text so glyph positions and line breaks match.
        for token in tokens {
            let (sharpAlpha, softAlpha) = token.layerOpacities(at: now)
            if sharpAlpha == 1 && softAlpha == 0 {
                settledRun.append(token.text)
                continue
            }
            flushSettled()
            var segment = AttributedString(token.text)
            segment.foregroundColor = color.opacity(opacity * sharpAlpha)
            sharp.append(segment)
            if soft != nil {
                segment.foregroundColor = color.opacity(opacity * softAlpha)
                soft?.append(segment)
                showsBlur = showsBlur || softAlpha > 0
            }
        }
        flushSettled()
        return (sharp, showsBlur ? soft : nil)
    }
}

struct TokenReveal {
    let text: String
    var startTime: TimeInterval? = nil
    var startAlpha: Double = 1

    var endTime: TimeInterval? {
        startTime.map { $0 + CaptionMotion.tokenFadeDuration }
    }

    func layerOpacities(at now: TimeInterval) -> (sharp: Double, soft: Double) {
        guard let startTime else { return (1, 0) }
        let progress = max(0, min(1, (now - startTime) / CaptionMotion.tokenFadeDuration))
        let eased = 1 - pow(1 - progress, 3)
        let alpha = startAlpha + (1 - startAlpha) * eased
        guard startAlpha == 0 else { return (alpha, 0) }
        let focus = progress * progress * (3 - 2 * progress)
        return (alpha * focus, alpha * (1 - focus))
    }
}

private enum CaptionTokenizer {
    static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var tokens: [String] = []
        var buffer = ""

        func flushBuffer() {
            if !buffer.isEmpty {
                tokens.append(buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }

        for ch in text {
            if CaptionFormatting.isWideCharacter(ch) || ch.isWhitespace {
                flushBuffer()
                tokens.append(String(ch))
            } else {
                buffer.append(ch)
            }
        }
        flushBuffer()
        return tokens
    }
}
