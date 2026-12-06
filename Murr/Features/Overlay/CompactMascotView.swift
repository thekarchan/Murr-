import SwiftUI

enum MascotMorphPhase: Equatable, Sendable {
    case idle
    case arrivingFromCaptions
    case expandingToCaptions
}

struct CompactMascotView: View {
    let appearance: CaptionAppearance
    let isListening: Bool
    let voiceActive: Bool
    let hovering: Bool
    var morphPhase: MascotMorphPhase = .idle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var pose: BotVisorPose = .neutral
    @State private var lastHoverExpression = -1
    @State private var activeHoverExpression = 0
    @State private var hoverTrigger = 0

    private static let hoverExpressionCount = 11
    private static let morphSpring: Animation = .spring(duration: 0.25, bounce: 0.14)
    private static let snappySpring: Animation = .spring(duration: 0.19, bounce: 0.18)
    private static let gentleSpring: Animation = .spring(duration: 0.38, bounce: 0.08)
    private static let blinkClose: Animation = .easeOut(duration: 0.07)
    private static let blinkOpen: Animation = .spring(duration: 0.12, bounce: 0.12)

    var body: some View {
        let baseOpacity = max(0.92, appearance.originalOpacity)
        let awake = isListening || hovering || morphPhase != .idle
        let activeOpacity = awake ? baseOpacity : baseOpacity * 0.68
        let eyeColor = appearance.originalColor.color.opacity(activeOpacity)

        BotVisorCanvas(
            pose: pose,
            eyeColor: eyeColor,
            glowEnabled: !reduceTransparency && awake
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            pose = initialPoseForCurrentState()
        }
        .onChange(of: morphPhase) { oldPhase, newPhase in
            guard !hovering else { return }
            switch newPhase {
            case .arrivingFromCaptions:
                let dir: Double = Bool.random() ? 1 : -1
                let greet: BotVisorPose = Bool.random()
                    ? .happyGreet(dir: dir)
                    : initialHoverPose(for: 1)
                applyPose(greet, animation: Self.morphSpring)
            case .expandingToCaptions:
                let perk = BotEyeSpec(openness: 1.16, widthScale: 1.12, roundness: 0.78)
                let wakePose = BotVisorPose(left: perk, right: perk, lookX: 0, lookY: -0.14, tilt: 0, bounceY: -1.1)
                applyPose(wakePose, animation: Self.snappySpring)
            case .idle:
                if oldPhase == .arrivingFromCaptions, !isListening, !reduceMotion {
                    Task { @MainActor in
                        await performBlink(double: false, restore: .pausedSleep)
                    }
                } else {
                    applyPose(targetRestPose(listening: isListening, voice: voiceActive), animation: Self.gentleSpring)
                }
            }
        }
        .onChange(of: voiceActive) { _, active in
            guard isListening, !hovering, morphPhase == .idle else { return }
            applyPose(targetRestPose(listening: true, voice: active),
                      animation: Self.snappySpring)
        }
        .onChange(of: hovering) { _, isHovering in
            if isHovering {
                let next = pickNextHoverExpression()
                lastHoverExpression = next
                activeHoverExpression = next
                hoverTrigger &+= 1
                applyPose(initialHoverPose(for: next), animation: Self.snappySpring)
            } else if morphPhase == .idle {
                applyPose(targetRestPose(listening: isListening, voice: voiceActive),
                          animation: Self.morphSpring)
            }
        }
        .onChange(of: isListening) { _, listening in
            guard !hovering, morphPhase == .idle else { return }
            applyPose(targetRestPose(listening: listening, voice: voiceActive),
                      animation: Self.morphSpring)
        }
        .task(id: hoverTrigger) {
            guard hoverTrigger > 0, hovering, !reduceMotion else { return }
            await runHoverAccent(activeHoverExpression)
        }
        .task(id: AnimationLoopKey(enabled: !reduceMotion, listening: isListening)) {
            guard !reduceMotion else {
                if !hovering {
                    pose = targetRestPose(listening: isListening, voice: voiceActive)
                }
                return
            }
            guard isListening else {
                if !hovering, morphPhase == .idle {
                    withAnimation(Self.gentleSpring) {
                        pose = .pausedSleep
                    }
                }
                return
            }

            if !hovering, morphPhase == .idle {
                withAnimation(Self.morphSpring) {
                    pose = targetRestPose(listening: true, voice: voiceActive)
                }
            }

            var lastAction = -1
            while !Task.isCancelled {
                let pause = Double.random(in: 0.90...2.25)
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { break }

                if hovering {
                    continue
                }

                if voiceActive {
                    if Bool.random() {
                        await performBlink(double: false, restore: .listeningPerk)
                    }
                    continue
                }

                let action = pickNextIdleAction(excluding: lastAction)
                lastAction = action
                await runIdleExpression(action)
            }
        }
        .accessibilityHidden(true)
    }

    private func initialPoseForCurrentState() -> BotVisorPose {
        switch morphPhase {
        case .arrivingFromCaptions:
            return .happyGreet(dir: Bool.random() ? 1 : -1)
        case .expandingToCaptions:
            let perk = BotEyeSpec(openness: 1.16, widthScale: 1.12, roundness: 0.78)
            return BotVisorPose(left: perk, right: perk, lookX: 0, lookY: -0.14, tilt: 0, bounceY: -1.1)
        case .idle:
            return targetRestPose(listening: isListening, voice: voiceActive)
        }
    }

    private func targetRestPose(listening: Bool, voice: Bool) -> BotVisorPose {
        if !listening {
            return .pausedSleep
        }
        return voice ? .listeningPerk : .neutral
    }

    private func pickNextHoverExpression() -> Int {
        guard Self.hoverExpressionCount > 1 else { return 0 }
        var candidate = Int.random(in: 0..<Self.hoverExpressionCount)
        if candidate == lastHoverExpression {
            candidate = (candidate + Int.random(in: 1..<Self.hoverExpressionCount)) % Self.hoverExpressionCount
        }
        return candidate
    }

    private func initialHoverPose(for index: Int) -> BotVisorPose {
        let dir: Double = Bool.random() ? 1 : -1
        switch index {
        case 0:
            // 1. Happy upward crescent smile (◠ ◠)
            return .happyGreet(dir: dir)

        case 1:
            // 2. Playful crescent wink (◠ ▮ / ▮ ◠)
            let leftWinks = dir < 0
            let wink = BotEyeSpec(openness: 0.78, widthScale: 1.10, arcBend: 0.96)
            let open = BotEyeSpec(openness: 1.08, widthScale: 1.02)
            return BotVisorPose(
                left: leftWinks ? wink : open,
                right: leftWinks ? open : wink,
                lookX: dir * 0.14,
                lookY: -0.10,
                tilt: dir * 3.8,
                bounceY: -0.7
            )

        case 2:
            // 3. Squeezed chevron laugh (> <)
            let chev = BotEyeSpec(openness: 0.96, widthScale: 0.90, chevron: 1.0)
            return BotVisorPose(left: chev, right: chev, lookX: 0, lookY: -0.12, tilt: dir * 1.8, bounceY: -1.1)

        case 3:
            // 4. Sparkle star-struck (✦ ✦)
            let star = BotEyeSpec(openness: 1.16, widthScale: 1.28, starPinch: 1.0)
            return BotVisorPose(left: star, right: star, lookX: 0, lookY: -0.16, tilt: dir * 2.6, bounceY: -1.0)

        case 4:
            // 5. Affectionate glowing hearts (♥ ♥)
            let heart = BotEyeSpec(openness: 1.06, widthScale: 1.22, heartMorph: 1.0)
            return BotVisorPose(left: heart, right: heart, lookX: 0, lookY: -0.10, tilt: dir * 3.0, bounceY: -0.8)

        case 5:
            // 6. Curious asymmetric puppy head-tilt (/ \ + O o)
            let big = BotEyeSpec(openness: 1.14, widthScale: 1.12, roundness: 0.82, topSlant: -0.52)
            let small = BotEyeSpec(openness: 0.88, widthScale: 0.96, roundness: 0.72, topSlant: -0.52)
            let leftBig = dir < 0
            return BotVisorPose(
                left: leftBig ? big : small,
                right: leftBig ? small : big,
                lookX: dir * 0.28,
                lookY: -0.16,
                tilt: dir * 5.2,
                bounceY: -0.4
            )

        case 6:
            // 7. Surprised wide round pop (● ●)
            let wide = BotEyeSpec(openness: 1.12, widthScale: 1.22, roundness: 1.0)
            return BotVisorPose(left: wide, right: wide, lookX: dir * 0.22, lookY: -0.20, tilt: 0, bounceY: -1.2)

        case 7:
            // 8. Cool skeptical brow raise (▄ ▮ / ▮ ▄)
            let squint = BotEyeSpec(openness: 0.48, widthScale: 1.10, bottomCrop: 0.32)
            let raised = BotEyeSpec(openness: 1.16, widthScale: 1.04)
            let leftSquints = dir < 0
            return BotVisorPose(
                left: leftSquints ? squint : raised,
                right: leftSquints ? raised : squint,
                lookX: dir * 0.48,
                lookY: -0.12,
                tilt: dir * 3.6,
                bounceY: -0.3
            )

        case 8:
            // 9. Camera aperture focus rings (◯ ◯)
            let ring = BotEyeSpec(openness: 1.06, widthScale: 1.20, roundness: 1.0, innerCutout: 0.56)
            return BotVisorPose(left: ring, right: ring, lookX: dir * 0.30, lookY: -0.06, tilt: dir * 1.6, bounceY: -0.4)

        case 9:
            // 10. Crisp chevron wink (> ▮ / ▮ <)
            let rightWinks = dir > 0
            let bar = BotEyeSpec(openness: 1.08, widthScale: 0.52, roundness: 0.5)
            let chev = BotEyeSpec(openness: 0.98, widthScale: 0.88, chevron: 1.0)
            return BotVisorPose(
                left: rightWinks ? bar : chev,
                right: rightWinks ? chev : bar,
                lookX: rightWinks ? -0.16 : 0.16,
                lookY: -0.08,
                tilt: rightWinks ? 3.5 : -3.5,
                bounceY: -0.8
            )

        default:
            // 11. Shy cozy downward smile (◡ ◡)
            let cozy = BotEyeSpec(openness: 0.88, widthScale: 1.08, arcBend: -0.94)
            return BotVisorPose(left: cozy, right: cozy, lookX: dir * 0.24, lookY: 0.14, tilt: dir * 3.0, bounceY: 0.4)
        }
    }

    private func runHoverAccent(_ index: Int) async {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, hovering else { return }

        switch index {
        case 2:
            // Little chuckle settle bounce on `> <`
            withAnimation(.spring(duration: 0.16, bounce: 0.24)) {
                pose.bounceY = 0.5
            }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, hovering else { return }
            withAnimation(Self.snappySpring) {
                pose.bounceY = -0.8
            }

        case 3:
            // Twinkle pulse on `✦ ✦`
            let pulse = BotEyeSpec(openness: 1.24, widthScale: 1.34, starPinch: 1.0)
            withAnimation(.spring(duration: 0.20, bounce: 0.22)) {
                pose.left = pulse
                pose.right = pulse
                pose.tilt = -pose.tilt * 0.75
            }

        case 4:
            // Heartbeat pulse on `♥ ♥`
            let beat = BotEyeSpec(openness: 1.16, widthScale: 1.32, heartMorph: 1.0)
            withAnimation(.spring(duration: 0.18, bounce: 0.24)) {
                pose.left = beat
                pose.right = beat
                pose.bounceY = -1.2
            }

        case 8:
            // Aperture focus lock-in tighten on `◯ ◯`
            let locked = BotEyeSpec(openness: 0.94, widthScale: 1.06, roundness: 1.0, innerCutout: 0.42)
            withAnimation(Self.snappySpring) {
                pose.left = locked
                pose.right = locked
                pose.lookX = 0
            }

        default:
            break
        }
    }

    private func applyPose(_ next: BotVisorPose, animation: Animation) {
        if reduceMotion {
            pose = next
        } else {
            withAnimation(animation) {
                pose = next
            }
        }
    }

    private var canContinueIdle: Bool {
        !Task.isCancelled && isListening && !hovering && !voiceActive
    }

    private func sleepIdle(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return canContinueIdle
    }

    private func pickNextIdleAction(excluding previous: Int) -> Int {
        // Weighted table across all 18 spontaneous idle expressions (#5..#22)
        let weights: [(Int, Double)] = [
            (0, 0.16), // saccadeAround (8-way 3D visor gaze)
            (1, 0.12), // blink (single / double)
            (2, 0.08), // chevronWink (|< or >|)
            (3, 0.06), // squeezedLaugh (> <)
            (4, 0.05), // lazyChevron (- < or > -)
            (5, 0.05), // sereneContent (◡ ◡)
            (6, 0.05), // puppyTilt (/ \)
            (7, 0.04), // surprisedPop (● ●)
            (8, 0.05), // sparkleStar (✦ ✦)
            (9, 0.04), // radarRing (◯ ◯)
            (10, 0.05), // unamusedSideEye (¬ ¬)
            (11, 0.03), // dizzyShake (× ×)
            (12, 0.06), // sneakyScan (= =)
            (13, 0.05), // skepticalRaise (▄ ▮)
            (14, 0.04), // playfulWink (◠ ▮)
            (15, 0.04), // happySmile (◠ ◠)
            (16, 0.04), // focusedPonder (\ /)
            (17, 0.03)  // drowsySnap (▄ ▄ -> ▮ ▮)
        ]
        for _ in 0..<4 {
            let total = weights.reduce(0) { $0 + $1.1 }
            var r = Double.random(in: 0..<total)
            var chosen = 0
            for (id, w) in weights {
                r -= w
                if r <= 0 {
                    chosen = id
                    break
                }
            }
            if chosen != previous || chosen <= 1 {
                return chosen
            }
        }
        return 0
    }

    private func runIdleExpression(_ action: Int) async {
        guard canContinueIdle else { return }
        let dir: Double = Bool.random() ? 1 : -1

        switch action {
        case 0:
            // #15 Eight-direction 3D visor saccade
            let targets: [(Double, Double)] = [
                (-0.85, -0.45), (0.85, -0.45),
                (-0.92, 0.05), (0.92, 0.05),
                (-0.65, 0.50), (0.65, 0.50),
                (0, -0.62), (0, 0)
            ]
            let (lx, ly) = targets.randomElement() ?? (0, 0)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(
                    left: .standard,
                    right: .standard,
                    lookX: lx,
                    lookY: ly,
                    tilt: lx * 2.4,
                    bounceY: 0
                )
            }

        case 1:
            // #22 Crisp single or double blink
            let restore = BotVisorPose(
                left: .standard,
                right: .standard,
                lookX: Double.random(in: 0..<1) < 0.55 ? 0 : pose.lookX,
                lookY: Double.random(in: 0..<1) < 0.55 ? 0 : pose.lookY,
                tilt: 0,
                bounceY: 0
            )
            await performBlink(double: Double.random(in: 0..<1) < 0.38, restore: restore)

        case 2:
            // #5 Single-side chevron wink: |< or >|
            let rightWinks = Bool.random()
            let barEye = BotEyeSpec(openness: 1.06, widthScale: 0.44, roundness: 0.5)
            let chevEye = BotEyeSpec(openness: 0.96, widthScale: 0.85, chevron: 1.0)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(
                    left: rightWinks ? barEye : chevEye,
                    right: rightWinks ? chevEye : barEye,
                    lookX: rightWinks ? -0.15 : 0.15,
                    lookY: 0,
                    tilt: rightWinks ? 3.2 : -3.2,
                    bounceY: -0.6
                )
            }
            guard await sleepIdle(Double.random(in: 0.62...0.95)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 3:
            // #6 Tightly squeezed laugh: > < with chuckle bounce
            let chev = BotEyeSpec(openness: 0.94, widthScale: 0.88, chevron: 1.0)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: chev, right: chev, lookX: 0, lookY: -0.1, tilt: 0, bounceY: -1.1)
            }
            guard await sleepIdle(0.16) else { return }
            withAnimation(.spring(duration: 0.15, bounce: 0.25)) {
                pose.bounceY = 0.7
            }
            guard await sleepIdle(0.16) else { return }
            withAnimation(.spring(duration: 0.15, bounce: 0.25)) {
                pose.bounceY = -0.9
            }
            guard await sleepIdle(0.38) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 4:
            // #7 Lazy half-slit + chevron mix: — < or > —
            let rightChev = Bool.random()
            let flatBar = BotEyeSpec(openness: 0.16, widthScale: 1.08, roundness: 0.5)
            let chev = BotEyeSpec(openness: 0.92, widthScale: 0.86, chevron: 1.0)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(
                    left: rightChev ? flatBar : chev,
                    right: rightChev ? chev : flatBar,
                    lookX: rightChev ? -0.22 : 0.22,
                    lookY: 0.08,
                    tilt: rightChev ? -2.8 : 2.8,
                    bounceY: 0.3
                )
            }
            guard await sleepIdle(Double.random(in: 0.70...1.05)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 5:
            // #8 Serene downward curves: ◡ ◡ with gentle sway
            let serene = BotEyeSpec(openness: 0.86, widthScale: 1.06, arcBend: -0.92)
            withAnimation(Self.gentleSpring) {
                pose = BotVisorPose(left: serene, right: serene, lookX: dir * 0.2, lookY: 0.15, tilt: dir * 2.6, bounceY: 0.5)
            }
            guard await sleepIdle(0.55) else { return }
            withAnimation(Self.gentleSpring) {
                pose = BotVisorPose(left: serene, right: serene, lookX: -dir * 0.2, lookY: 0.15, tilt: -dir * 2.6, bounceY: 0.5)
            }
            guard await sleepIdle(0.55) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 6:
            // #9 Puppy-dog outward brow slant: / \
            let puppy = BotEyeSpec(openness: 1.06, widthScale: 1.04, roundness: 0.65, topSlant: -0.58)
            withAnimation(Self.gentleSpring) {
                pose = BotVisorPose(left: puppy, right: puppy, lookX: dir * 0.25, lookY: -0.18, tilt: dir * 4.5, bounceY: 0.4)
            }
            guard await sleepIdle(Double.random(in: 0.85...1.25)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 7:
            // #10 Surprised round pop: ● ●
            let shrink = BotEyeSpec(openness: 0.72, widthScale: 0.82, roundness: 0.9)
            withAnimation(.easeOut(duration: 0.09)) {
                pose = BotVisorPose(left: shrink, right: shrink, lookX: 0, lookY: 0, tilt: 0, bounceY: 0.6)
            }
            guard await sleepIdle(0.10) else { return }
            let roundWide = BotEyeSpec(openness: 1.06, widthScale: 1.18, roundness: 1.0)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: roundWide, right: roundWide, lookX: dir * 0.3, lookY: -0.2, tilt: 0, bounceY: -1.1)
            }
            guard await sleepIdle(0.68) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 8:
            // #11 Grok 4-point sparkle stars: ✦ ✦
            let star = BotEyeSpec(openness: 1.12, widthScale: 1.24, starPinch: 1.0)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: star, right: star, lookX: 0, lookY: -0.12, tilt: dir * 2.4, bounceY: -0.9)
            }
            guard await sleepIdle(0.42) else { return }
            let starPulse = BotEyeSpec(openness: 1.20, widthScale: 1.32, starPinch: 1.0)
            withAnimation(.spring(duration: 0.22, bounce: 0.2)) {
                pose = BotVisorPose(left: starPulse, right: starPulse, lookX: 0, lookY: -0.18, tilt: -dir * 1.8, bounceY: -1.2)
            }
            guard await sleepIdle(0.48) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 9:
            // #12 AI camera focus hollow rings: ◯ ◯
            let ringWide = BotEyeSpec(openness: 1.04, widthScale: 1.18, roundness: 1.0, innerCutout: 0.56)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(left: ringWide, right: ringWide, lookX: dir * 0.35, lookY: 0, tilt: 0, bounceY: 0)
            }
            guard await sleepIdle(0.40) else { return }
            let ringTight = BotEyeSpec(openness: 0.90, widthScale: 1.02, roundness: 1.0, innerCutout: 0.42)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: ringTight, right: ringTight, lookX: dir * 0.35, lookY: 0, tilt: dir * 1.6, bounceY: 0)
            }
            guard await sleepIdle(0.45) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 10:
            // #13 Unamused flat-lid side-eye: ¬ ¬
            let flatLid = BotEyeSpec(openness: 0.84, widthScale: 1.06, topCrop: 0.44)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(left: flatLid, right: flatLid, lookX: dir * 0.96, lookY: 0.08, tilt: 0, bounceY: 0.2)
            }
            guard await sleepIdle(Double.random(in: 0.85...1.30)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 11:
            // #14 Dizzy cross-eye head shake: × ×
            withAnimation(.easeOut(duration: 0.11)) {
                pose = BotVisorPose(left: .standard, right: .standard, lookX: -0.95, lookY: -0.2, tilt: -3, bounceY: 0)
            }
            guard await sleepIdle(0.12) else { return }
            withAnimation(.easeOut(duration: 0.11)) {
                pose = BotVisorPose(left: .standard, right: .standard, lookX: 0.95, lookY: 0.2, tilt: 3, bounceY: 0)
            }
            guard await sleepIdle(0.12) else { return }
            let cross = BotEyeSpec(openness: 0.95, widthScale: 1.0, crossMorph: 1.0)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: cross, right: cross, lookX: 0, lookY: 0, tilt: -4.8, bounceY: 0.4)
            }
            guard await sleepIdle(0.18) else { return }
            withAnimation(Self.snappySpring) {
                pose.tilt = 4.8
            }
            guard await sleepIdle(0.18) else { return }
            withAnimation(Self.snappySpring) {
                pose.tilt = 0
            }
            guard await sleepIdle(0.28) else { return }
            await performBlink(double: true, restore: .neutral)

        case 12:
            // #16 Sneaky left-right narrow scan: = =
            let scanEye = BotEyeSpec(openness: 0.50, widthScale: 1.08, bottomCrop: 0.18)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(left: scanEye, right: scanEye, lookX: dir * 0.88, lookY: -0.08, tilt: dir * 2.2, bounceY: 0)
            }
            guard await sleepIdle(Double.random(in: 0.34...0.50)) else { return }
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(left: scanEye, right: scanEye, lookX: -dir * 0.88, lookY: -0.08, tilt: -dir * 2.2, bounceY: 0)
            }
            guard await sleepIdle(Double.random(in: 0.40...0.62)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 13:
            // #17 Skeptical asymmetric one-eye squint: ▄ ▮
            let squint = BotEyeSpec(openness: 0.48, widthScale: 1.08, bottomCrop: 0.30)
            let wide = BotEyeSpec(openness: 1.12, widthScale: 1.02)
            let leftSquints = Bool.random()
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(
                    left: leftSquints ? squint : wide,
                    right: leftSquints ? wide : squint,
                    lookX: dir * 0.45,
                    lookY: -0.12,
                    tilt: (leftSquints ? -1 : 1) * 3.8,
                    bounceY: 0
                )
            }
            guard await sleepIdle(Double.random(in: 0.78...1.20)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 14:
            // #18 Playful crescent wink: ◠ ▮
            let wink = BotEyeSpec(openness: 0.76, widthScale: 1.08, arcBend: 0.95)
            let open = BotEyeSpec(openness: 1.04, widthScale: 1.0)
            let leftWinks = Bool.random()
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(
                    left: leftWinks ? wink : open,
                    right: leftWinks ? open : wink,
                    lookX: 0,
                    lookY: -0.06,
                    tilt: (leftWinks ? -1 : 1) * 3.4,
                    bounceY: -0.5
                )
            }
            guard await sleepIdle(0.52) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 15:
            // #19 Spontaneous happy smile: ◠ ◠
            let smile = BotEyeSpec(openness: 0.84, widthScale: 1.08, arcBend: 0.92)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: smile, right: smile, lookX: 0, lookY: -0.14, tilt: dir * 2.0, bounceY: -1.1)
            }
            guard await sleepIdle(Double.random(in: 0.65...0.95)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        case 16:
            // #20 Focused pondering inward slant: \ /
            let focus = BotEyeSpec(openness: 0.82, widthScale: 1.02, topSlant: 0.54)
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(left: focus, right: focus, lookX: dir * 0.58, lookY: -0.38, tilt: dir * 2.0, bounceY: 0)
            }
            guard await sleepIdle(Double.random(in: 0.80...1.20)) else { return }
            withAnimation(Self.morphSpring) { pose = .neutral }

        default:
            // #21 Drowsy nod off -> snap wide awake: ▄ ▄ -> ▮ ▮
            let heavy = BotEyeSpec(openness: 0.54, widthScale: 1.04, topCrop: 0.48)
            withAnimation(.easeInOut(duration: 0.55)) {
                pose = BotVisorPose(left: heavy, right: heavy, lookX: 0, lookY: 0.42, tilt: dir * 2.2, bounceY: 1.4)
            }
            guard await sleepIdle(0.62) else { return }
            let startled = BotEyeSpec(openness: 1.15, widthScale: 1.04)
            withAnimation(Self.snappySpring) {
                pose = BotVisorPose(left: startled, right: startled, lookX: 0, lookY: -0.15, tilt: 0, bounceY: -1.2)
            }
            guard await sleepIdle(0.22) else { return }
            await performBlink(double: true, restore: .neutral)
        }
    }

    private func performBlink(double: Bool, restore: BotVisorPose) async {
        let closed = BotEyeSpec(openness: 0.11, widthScale: 1.14, roundness: 0.5)
        var blinkPose = restore
        blinkPose.left = closed
        blinkPose.right = closed

        withAnimation(Self.blinkClose) {
            pose = blinkPose
        }
        try? await Task.sleep(for: .milliseconds(72))
        guard !Task.isCancelled else { return }
        withAnimation(Self.blinkOpen) {
            pose = restore
        }
        guard double else { return }
        try? await Task.sleep(for: .milliseconds(105))
        guard !Task.isCancelled else { return }
        withAnimation(Self.blinkClose) {
            pose = blinkPose
        }
        try? await Task.sleep(for: .milliseconds(68))
        guard !Task.isCancelled else { return }
        withAnimation(Self.blinkOpen) {
            pose = restore
        }
    }
}

private struct AnimationLoopKey: Equatable {
    let enabled: Bool
    let listening: Bool
}

private struct BotEyeSpec: VectorArithmetic, Sendable {
    var openness: Double = 1.0
    var widthScale: Double = 1.0
    var roundness: Double = 0.42
    var arcBend: Double = 0.0
    var topSlant: Double = 0.0
    var topCrop: Double = 0.0
    var bottomCrop: Double = 0.0
    var chevron: Double = 0.0
    var starPinch: Double = 0.0
    var heartMorph: Double = 0.0
    var innerCutout: Double = 0.0
    var crossMorph: Double = 0.0

    static let standard = BotEyeSpec()
    static let zero = BotEyeSpec(
        openness: 0, widthScale: 0, roundness: 0, arcBend: 0,
        topSlant: 0, topCrop: 0, bottomCrop: 0, chevron: 0,
        starPinch: 0, heartMorph: 0, innerCutout: 0, crossMorph: 0
    )

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            openness: lhs.openness + rhs.openness,
            widthScale: lhs.widthScale + rhs.widthScale,
            roundness: lhs.roundness + rhs.roundness,
            arcBend: lhs.arcBend + rhs.arcBend,
            topSlant: lhs.topSlant + rhs.topSlant,
            topCrop: lhs.topCrop + rhs.topCrop,
            bottomCrop: lhs.bottomCrop + rhs.bottomCrop,
            chevron: lhs.chevron + rhs.chevron,
            starPinch: lhs.starPinch + rhs.starPinch,
            heartMorph: lhs.heartMorph + rhs.heartMorph,
            innerCutout: lhs.innerCutout + rhs.innerCutout,
            crossMorph: lhs.crossMorph + rhs.crossMorph
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            openness: lhs.openness - rhs.openness,
            widthScale: lhs.widthScale - rhs.widthScale,
            roundness: lhs.roundness - rhs.roundness,
            arcBend: lhs.arcBend - rhs.arcBend,
            topSlant: lhs.topSlant - rhs.topSlant,
            topCrop: lhs.topCrop - rhs.topCrop,
            bottomCrop: lhs.bottomCrop - rhs.bottomCrop,
            chevron: lhs.chevron - rhs.chevron,
            starPinch: lhs.starPinch - rhs.starPinch,
            heartMorph: lhs.heartMorph - rhs.heartMorph,
            innerCutout: lhs.innerCutout - rhs.innerCutout,
            crossMorph: lhs.crossMorph - rhs.crossMorph
        )
    }

    mutating func scale(by rhs: Double) {
        openness *= rhs
        widthScale *= rhs
        roundness *= rhs
        arcBend *= rhs
        topSlant *= rhs
        topCrop *= rhs
        bottomCrop *= rhs
        chevron *= rhs
        starPinch *= rhs
        heartMorph *= rhs
        innerCutout *= rhs
        crossMorph *= rhs
    }

    var magnitudeSquared: Double {
        openness * openness + widthScale * widthScale + roundness * roundness
            + arcBend * arcBend + topSlant * topSlant + topCrop * topCrop
            + bottomCrop * bottomCrop + chevron * chevron + starPinch * starPinch
            + heartMorph * heartMorph + innerCutout * innerCutout + crossMorph * crossMorph
    }
}

private struct BotVisorPose: VectorArithmetic, Sendable {
    var left: BotEyeSpec = .standard
    var right: BotEyeSpec = .standard
    var lookX: Double = 0
    var lookY: Double = 0
    var tilt: Double = 0
    var bounceY: Double = 0

    static let neutral = BotVisorPose()

    static let listeningPerk = BotVisorPose(
        left: BotEyeSpec(openness: 1.13, widthScale: 1.03, roundness: 0.46),
        right: BotEyeSpec(openness: 1.13, widthScale: 1.03, roundness: 0.46),
        lookX: 0,
        lookY: -0.08,
        tilt: 0,
        bounceY: -0.9
    )

    static func happyGreet(dir: Double) -> BotVisorPose {
        let happy = BotEyeSpec(openness: 0.84, widthScale: 1.08, arcBend: 0.92)
        return BotVisorPose(
            left: happy,
            right: happy,
            lookX: 0,
            lookY: -0.10,
            tilt: dir * 2.4,
            bounceY: -0.6
        )
    }

    static let pausedSleep = BotVisorPose(
        left: BotEyeSpec(openness: 0.15, widthScale: 1.04, roundness: 0.5),
        right: BotEyeSpec(openness: 0.15, widthScale: 1.04, roundness: 0.5),
        lookX: 0,
        lookY: 0.28,
        tilt: 0,
        bounceY: 0.5
    )

    static let zero = BotVisorPose(
        left: .zero, right: .zero, lookX: 0, lookY: 0, tilt: 0, bounceY: 0
    )

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            left: lhs.left + rhs.left,
            right: lhs.right + rhs.right,
            lookX: lhs.lookX + rhs.lookX,
            lookY: lhs.lookY + rhs.lookY,
            tilt: lhs.tilt + rhs.tilt,
            bounceY: lhs.bounceY + rhs.bounceY
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            left: lhs.left - rhs.left,
            right: lhs.right - rhs.right,
            lookX: lhs.lookX - rhs.lookX,
            lookY: lhs.lookY - rhs.lookY,
            tilt: lhs.tilt - rhs.tilt,
            bounceY: lhs.bounceY - rhs.bounceY
        )
    }

    mutating func scale(by rhs: Double) {
        left.scale(by: rhs)
        right.scale(by: rhs)
        lookX *= rhs
        lookY *= rhs
        tilt *= rhs
        bounceY *= rhs
    }

    var magnitudeSquared: Double {
        left.magnitudeSquared + right.magnitudeSquared
            + lookX * lookX + lookY * lookY
            + tilt * tilt + bounceY * bounceY
    }
}

private struct BotVisorCanvas: View, Animatable {
    var pose: BotVisorPose
    let eyeColor: Color
    let glowEnabled: Bool

    var animatableData: BotVisorPose {
        get { pose }
        set { pose = newValue }
    }

    // Tuned for the 58 × 30 pt mini visor capsule
    private static let baseEyeWidth: CGFloat = 8.8
    private static let baseEyeHeight: CGFloat = 11.8
    private static let eyeCenterSpacing: CGFloat = 15.4
    private static let maxLookOffsetX: CGFloat = 5.0
    private static let maxLookOffsetY: CGFloat = 2.6

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(
                x: size.width * 0.5 + CGFloat(pose.lookX) * Self.maxLookOffsetX,
                y: size.height * 0.5 + CGFloat(pose.lookY) * Self.maxLookOffsetY + CGFloat(pose.bounceY)
            )

            if glowEnabled {
                context.addFilter(.shadow(color: eyeColor.opacity(0.32), radius: 2.8, x: 0, y: 0))
            }

            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: .degrees(pose.tilt))

            // 3D spherical visor perspective foreshortening
            let clampedLookX = max(-1, min(1, CGFloat(pose.lookX)))
            let leftPerspH = 1.0 - clampedLookX * 0.085
            let rightPerspH = 1.0 + clampedLookX * 0.085
            let narrowFactor = 1.0 - abs(clampedLookX) * 0.06

            let halfSpacing = Self.eyeCenterSpacing * 0.5 * (1.0 - abs(clampedLookX) * 0.05)

            drawEye(
                in: &context,
                spec: pose.left,
                center: CGPoint(x: -halfSpacing, y: 0),
                isLeft: true,
                perspW: narrowFactor * (clampedLookX < 0 ? 1.03 : 0.96),
                perspH: leftPerspH
            )
            drawEye(
                in: &context,
                spec: pose.right,
                center: CGPoint(x: halfSpacing, y: 0),
                isLeft: false,
                perspW: narrowFactor * (clampedLookX > 0 ? 1.03 : 0.96),
                perspH: rightPerspH
            )
        }
    }

    private func drawEye(
        in context: inout GraphicsContext,
        spec: BotEyeSpec,
        center: CGPoint,
        isLeft: Bool,
        perspW: CGFloat,
        perspH: CGFloat
    ) {
        let w = max(2.2, Self.baseEyeWidth * CGFloat(max(0.2, spec.widthScale)) * perspW)
        let h = max(1.6, Self.baseEyeHeight * CGFloat(max(0.08, spec.openness)) * perspH)

        let crossT = max(0, min(1, CGFloat(spec.crossMorph)))
        if crossT > 0.01 {
            drawCrossEye(in: &context, center: center, w: w, h: h, progress: crossT)
            return
        }

        let chevT = max(0, min(1, CGFloat(spec.chevron)))
        if chevT > 0.005 {
            drawChevronEye(in: &context, center: center, w: w, h: h, isLeft: isLeft, progress: chevT)
            return
        }

        let heartT = max(0, min(1, CGFloat(spec.heartMorph)))
        if heartT > 0.005 {
            let path = makeHeartEyePath(center: center, w: w, h: h, progress: heartT)
            context.fill(path, with: .color(eyeColor))
            return
        }

        let arc = max(-1, min(1, CGFloat(spec.arcBend)))
        let slant = max(-1, min(1, CGFloat(spec.topSlant)))
        let tCrop = max(0, min(0.78, CGFloat(spec.topCrop)))
        let bCrop = max(0, min(0.78, CGFloat(spec.bottomCrop)))
        let starT = max(0, min(1, CGFloat(spec.starPinch)))
        let cutout = max(0, min(0.72, CGFloat(spec.innerCutout)))
        let roundT = max(0.25, min(1.0, CGFloat(spec.roundness)))

        let needsMask = abs(arc) > 0.01 || abs(slant) > 0.01 || tCrop > 0.01 || bCrop > 0.01 || cutout > 0.01

        if !needsMask {
            let basePath = makeBaseEyePath(center: center, w: w, h: h, roundness: roundT, starPinch: starT)
            context.fill(basePath, with: .color(eyeColor))
            return
        }

        context.drawLayer { layer in
            let liftY = -arc * 0.9
            let eyeCenter = CGPoint(x: center.x, y: center.y + liftY)
            let basePath = makeBaseEyePath(center: eyeCenter, w: w, h: h, roundness: roundT, starPinch: starT)
            layer.fill(basePath, with: .color(eyeColor))

            layer.blendMode = .destinationOut

            // 1. Center focus ring cutout (◯ ◯)
            if cutout > 0.01 {
                let cw = w * cutout
                let ch = h * cutout
                let cutRect = CGRect(x: eyeCenter.x - cw * 0.5, y: eyeCenter.y - ch * 0.5, width: cw, height: ch)
                let cutRadius = min(cw, ch) * 0.5 * roundT
                layer.fill(
                    Path(roundedRect: cutRect, cornerRadius: cutRadius, style: .continuous),
                    with: .color(.black)
                )
            }

            // 2. Happy upward crescent (◠) or serene downward curve (◡)
            if abs(arc) > 0.01 {
                let strength = abs(arc)
                let maskR = max(w, h) * 0.72
                let travel = h * 0.64 * strength
                let maskCenterY = arc > 0
                    ? (eyeCenter.y + h * 0.5 + maskR - travel)
                    : (eyeCenter.y - h * 0.5 - maskR + travel)
                let maskRect = CGRect(
                    x: eyeCenter.x - maskR,
                    y: maskCenterY - maskR,
                    width: maskR * 2,
                    height: maskR * 2
                )
                layer.fill(Path(ellipseIn: maskRect), with: .color(.black))
            }

            // 3. Top eyelid flat crop & angled brow slant (\ / or / \)
            if tCrop > 0.01 || abs(slant) > 0.01 {
                // Positive slant lowers inner edge (\ on left eye, / on right eye)
                let dirSign: CGFloat = isLeft ? 1 : -1
                let angleSlope = slant * dirSign * 0.48
                let baseDrop = tCrop * h + abs(slant) * h * 0.18
                let topEdgeY = eyeCenter.y - h * 0.5 + baseDrop
                let span: CGFloat = w * 1.4

                var lid = Path()
                lid.move(to: CGPoint(x: eyeCenter.x - span, y: eyeCenter.y - h * 2))
                lid.addLine(to: CGPoint(x: eyeCenter.x + span, y: eyeCenter.y - h * 2))
                lid.addLine(to: CGPoint(x: eyeCenter.x + span, y: topEdgeY + span * angleSlope))
                lid.addLine(to: CGPoint(x: eyeCenter.x - span, y: topEdgeY - span * angleSlope))
                lid.closeSubpath()
                layer.fill(lid, with: .color(.black))
            }

            // 4. Bottom eyelid flat crop
            if bCrop > 0.01 {
                let bottomEdgeY = eyeCenter.y + h * 0.5 - bCrop * h
                let rect = CGRect(
                    x: eyeCenter.x - w,
                    y: bottomEdgeY,
                    width: w * 2,
                    height: h * 2
                )
                layer.fill(Path(rect), with: .color(.black))
            }
        }
    }

    private func makeBaseEyePath(
        center: CGPoint,
        w: CGFloat,
        h: CGFloat,
        roundness: CGFloat,
        starPinch: CGFloat
    ) -> Path {
        if starPinch <= 0.01 {
            let rect = CGRect(x: center.x - w * 0.5, y: center.y - h * 0.5, width: w, height: h)
            let radius = min(w, h) * 0.5 * roundness
            return Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        }

        // Smooth morph between plump squircle (0) and 4-point Grok sparkle star ✦ (1)
        let rx = w * 0.5
        let ry = h * 0.5
        let ctrlFactor = 0.82 * (1 - starPinch) + 0.16 * starPinch
        let cx = rx * ctrlFactor
        let cy = ry * ctrlFactor

        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - ry))
        path.addQuadCurve(
            to: CGPoint(x: center.x + rx, y: center.y),
            control: CGPoint(x: center.x + cx, y: center.y - cy)
        )
        path.addQuadCurve(
            to: CGPoint(x: center.x, y: center.y + ry),
            control: CGPoint(x: center.x + cx, y: center.y + cy)
        )
        path.addQuadCurve(
            to: CGPoint(x: center.x - rx, y: center.y),
            control: CGPoint(x: center.x - cx, y: center.y + cy)
        )
        path.addQuadCurve(
            to: CGPoint(x: center.x, y: center.y - ry),
            control: CGPoint(x: center.x - cx, y: center.y - cy)
        )
        path.closeSubpath()
        return path
    }

    private func makeHeartEyePath(
        center: CGPoint,
        w: CGFloat,
        h: CGFloat,
        progress: CGFloat
    ) -> Path {
        let rx = w * 0.5
        let ry = h * 0.5
        let p = progress

        let top = CGPoint(x: center.x, y: center.y - ry * (1 - 0.66 * p))
        let sideY = center.y - ry * 0.14 * p
        let sideX = rx * (1 + 0.08 * p)
        let right = CGPoint(x: center.x + sideX, y: sideY)
        let left = CGPoint(x: center.x - sideX, y: sideY)
        let bottom = CGPoint(x: center.x, y: center.y + ry * (1 - 0.04 * p))

        let topOutX = rx * (0.55 * (1 - p) + 0.38 * p)
        let topOutY = center.y - ry * (1.0 * (1 - p) + 1.08 * p)
        let lobeSideX = rx * (1.0 * (1 - p) + 1.12 * p)
        let lobeSideY = center.y - ry * (0.55 * (1 - p) + 0.72 * p)
        let waistX = rx * (1.0 * (1 - p) + 1.02 * p)
        let waistY = center.y + ry * (0.55 * (1 - p) + 0.34 * p)
        let tipInX = rx * (0.55 * (1 - p) + 0.26 * p)
        let tipInY = center.y + ry * (1.0 * (1 - p) + 0.72 * p)

        var path = Path()
        path.move(to: top)
        path.addCurve(
            to: right,
            control1: CGPoint(x: center.x + topOutX, y: topOutY),
            control2: CGPoint(x: center.x + lobeSideX, y: lobeSideY)
        )
        path.addCurve(
            to: bottom,
            control1: CGPoint(x: center.x + waistX, y: waistY),
            control2: CGPoint(x: center.x + tipInX, y: tipInY)
        )
        path.addCurve(
            to: left,
            control1: CGPoint(x: center.x - tipInX, y: tipInY),
            control2: CGPoint(x: center.x - waistX, y: waistY)
        )
        path.addCurve(
            to: top,
            control1: CGPoint(x: center.x - lobeSideX, y: lobeSideY),
            control2: CGPoint(x: center.x - topOutX, y: topOutY)
        )
        path.closeSubpath()
        return path
    }

    private func drawChevronEye(
        in context: inout GraphicsContext,
        center: CGPoint,
        w: CGFloat,
        h: CGFloat,
        isLeft: Bool,
        progress: CGFloat
    ) {
        // Left eye bends inward to `>`, right eye bends inward to `<`.
        // At progress == 0, stroked vertical spine equals the solid capsule seamlessly.
        let inward: CGFloat = isLeft ? 1 : -1
        let targetStroke: CGFloat = 2.7
        let strokeW = w * (1 - progress) + targetStroke * progress
        let straightHalfLen = max(0.1, (h - w) * 0.5)
        let bentHalfLen = max(3.2, h * 0.37)
        let armY = straightHalfLen * (1 - progress) + bentHalfLen * progress

        let tipShift = inward * 2.3 * progress
        let armShift = -inward * 2.1 * progress

        var path = Path()
        path.move(to: CGPoint(x: center.x + armShift, y: center.y - armY))
        path.addLine(to: CGPoint(x: center.x + tipShift, y: center.y))
        path.addLine(to: CGPoint(x: center.x + armShift, y: center.y + armY))

        context.stroke(
            path,
            with: .color(eyeColor),
            style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawCrossEye(
        in context: inout GraphicsContext,
        center: CGPoint,
        w: CGFloat,
        h: CGFloat,
        progress: CGFloat
    ) {
        let strokeW = w * (1 - progress) + 2.5 * progress
        let dx = 3.4 * progress
        let dy = max(0.2, (h - w) * 0.5) * (1 - progress) + 3.6 * progress

        var line1 = Path()
        line1.move(to: CGPoint(x: center.x - dx, y: center.y - dy))
        line1.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))

        var line2 = Path()
        line2.move(to: CGPoint(x: center.x + dx, y: center.y - dy))
        line2.addLine(to: CGPoint(x: center.x - dx, y: center.y + dy))

        let style = StrokeStyle(lineWidth: strokeW, lineCap: .round)
        context.stroke(line1, with: .color(eyeColor), style: style)
        context.stroke(line2, with: .color(eyeColor), style: style)
    }
}
