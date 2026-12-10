import SwiftUI

enum MascotMorphPhase: Equatable, Sendable {
    case idle, arrivingFromCaptions, expandingToCaptions
}

struct CompactMascotView: View {
    let appearance: CaptionAppearance
    let processingAudio: Bool
    let voiceActive: Bool
    let hovering: Bool
    let visible: Bool
    var morphPhase: MascotMorphPhase = .idle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var pose: BotVisorPose = .neutral
    @State private var lastHoverExpression = -1
    @State private var activeHoverExpression = 0
    @State private var hoverTrigger = 0
    @State private var sleeping = false
    @State private var idleExpressions = MascotIdleExpressions()

    private static let hoverExpressionCount = 11
    private static let morphSpring: Animation = .spring(duration: 0.25, bounce: 0.14)
    private static let snappySpring: Animation = .spring(duration: 0.19, bounce: 0.18)
    private static let gentleSpring: Animation = .spring(duration: 0.38, bounce: 0.08)
    private static let blinkClose: Animation = .easeOut(duration: 0.07)
    private static let blinkOpen: Animation = .spring(duration: 0.12, bounce: 0.12)

    var body: some View {
        let baseOpacity = max(0.92, appearance.originalOpacity)
        let awake = !sleeping || processingAudio || hovering || morphPhase != .idle
        let eyeColor = appearance.originalColor.color.opacity(awake ? baseOpacity : baseOpacity * 0.68)

        BotVisorCanvas(pose: pose, eyeColor: eyeColor, glowEnabled: !reduceTransparency && awake)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { pose = initialPoseForCurrentState() }
            .onChange(of: morphPhase) { _, newPhase in
                guard !hovering else { return }
                switch newPhase {
                case .arrivingFromCaptions:
                    let dir: Double = Bool.random() ? 1 : -1
                    applyPose(Bool.random() ? .happyGreet(dir: dir) : initialHoverPose(for: 1), animation: Self.morphSpring)
                case .expandingToCaptions:
                    applyPose(.wakeExpand, animation: Self.snappySpring)
                case .idle:
                    applyPose(restingPose, animation: Self.gentleSpring)
                }
            }
            .onChange(of: voiceActive) { _, active in
                guard processingAudio, !hovering, morphPhase == .idle else { return }
                applyPose(active ? .listeningPerk : .neutral, animation: Self.snappySpring)
            }
            .onChange(of: hovering) { _, isHovering in
                if isHovering {
                    let next = pickNextHoverExpression()
                    lastHoverExpression = next
                    activeHoverExpression = next
                    hoverTrigger &+= 1
                    applyPose(initialHoverPose(for: next), animation: Self.snappySpring)
                } else if morphPhase == .idle {
                    applyPose(restingPose, animation: Self.morphSpring)
                }
            }
            .onChange(of: processingAudio) { _, _ in
                guard !hovering, morphPhase == .idle else { return }
                applyPose(restingPose, animation: Self.morphSpring)
            }
            .task(id: hovering ? hoverTrigger : nil) {
                guard hoverTrigger > 0, hovering, !reduceMotion else { return }
                await runHoverAccent(activeHoverExpression)
            }
            .task(id: StandbyCycle(available: inStandby, reduceMotion: reduceMotion)) {
                guard canContinueIdle else { return }
                await runStandbyCycle()
            }
            .accessibilityHidden(true)
    }

    private func initialPoseForCurrentState() -> BotVisorPose {
        switch morphPhase {
        case .arrivingFromCaptions: .happyGreet(dir: Bool.random() ? 1 : -1)
        case .expandingToCaptions: .wakeExpand
        case .idle: restingPose
        }
    }

    private var restingPose: BotVisorPose {
        processingAudio && voiceActive ? .listeningPerk : .neutral
    }

    private var inStandby: Bool {
        visible && !hovering && !processingAudio && !voiceActive && morphPhase == .idle
    }

    private func runStandbyCycle() async {
        sleeping = false
        applyPose(.neutral, animation: Self.morphSpring)
        let clock = ContinuousClock()
        let end = clock.now + .seconds(16)

        if reduceMotion {
            try? await clock.sleep(until: end)
        } else {
            while canContinueIdle, clock.now < end {
                let next = clock.now + .seconds(Double.random(in: 0.90...2.25))
                try? await clock.sleep(until: min(next, end))
                guard canContinueIdle, clock.now < end else { break }
                await runIdleExpression(idleExpressions.next())
            }
        }

        guard canContinueIdle else { return }
        sleeping = true
        applyPose(.pausedSleep, animation: Self.gentleSpring)
    }

    private func pickNextHoverExpression() -> Int {
        var candidate = Int.random(in: 0..<Self.hoverExpressionCount)
        if candidate == lastHoverExpression {
            candidate = (candidate + Int.random(in: 1..<Self.hoverExpressionCount)) % Self.hoverExpressionCount
        }
        return candidate
    }

    private func initialHoverPose(for index: Int) -> BotVisorPose {
        let dir: Double = Bool.random() ? 1 : -1
        switch index {
        case 0: return .happyGreet(dir: dir)
        case 1: return .asymmetric(leftFirst: dir < 0, a: BotEyeSpec(openness: 0.78, widthScale: 1.10, arcBend: 0.96),
                                   b: BotEyeSpec(openness: 1.08, widthScale: 1.02), lookX: dir * 0.14, lookY: -0.10, tilt: dir * 3.8, bounceY: -0.7)
        case 2: return .symmetric(BotEyeSpec(openness: 0.96, widthScale: 0.90, chevron: 1.0), lookY: -0.12, tilt: dir * 1.8, bounceY: -1.1)
        case 3: return .symmetric(BotEyeSpec(openness: 1.16, widthScale: 1.28, starPinch: 1.0), lookY: -0.16, tilt: dir * 2.6, bounceY: -1.0)
        case 4: return .symmetric(BotEyeSpec(openness: 1.06, widthScale: 1.22, heartMorph: 1.0), lookY: -0.10, tilt: dir * 3.0, bounceY: -0.8)
        case 5: return .asymmetric(leftFirst: dir < 0, a: BotEyeSpec(openness: 1.14, widthScale: 1.12, roundness: 0.82, topSlant: -0.52),
                                   b: BotEyeSpec(openness: 0.88, widthScale: 0.96, roundness: 0.72, topSlant: -0.52),
                                   lookX: dir * 0.28, lookY: -0.16, tilt: dir * 5.2, bounceY: -0.4)
        case 6: return .symmetric(BotEyeSpec(openness: 1.12, widthScale: 1.22, roundness: 1.0), lookX: dir * 0.22, lookY: -0.20, bounceY: -1.2)
        case 7: return .asymmetric(leftFirst: dir < 0, a: BotEyeSpec(openness: 0.48, widthScale: 1.10, bottomCrop: 0.32),
                                   b: BotEyeSpec(openness: 1.16, widthScale: 1.04), lookX: dir * 0.48, lookY: -0.12, tilt: dir * 3.6, bounceY: -0.3)
        case 8: return .symmetric(BotEyeSpec(openness: 1.06, widthScale: 1.20, roundness: 1.0, innerCutout: 0.56),
                                  lookX: dir * 0.30, lookY: -0.06, tilt: dir * 1.6, bounceY: -0.4)
        case 9: return .asymmetric(leftFirst: dir > 0, a: BotEyeSpec(openness: 1.08, widthScale: 0.52, roundness: 0.5),
                                   b: BotEyeSpec(openness: 0.98, widthScale: 0.88, chevron: 1.0),
                                   lookX: dir > 0 ? -0.16 : 0.16, lookY: -0.08, tilt: dir > 0 ? 3.5 : -3.5, bounceY: -0.8)
        default: return .symmetric(BotEyeSpec(openness: 0.88, widthScale: 1.08, arcBend: -0.94), lookX: dir * 0.24, lookY: 0.14, tilt: dir * 3.0, bounceY: 0.4)
        }
    }

    private func runHoverAccent(_ index: Int) async {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, hovering else { return }
        switch index {
        case 2:
            withAnimation(.spring(duration: 0.16, bounce: 0.24)) { pose.bounceY = 0.5 }
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, hovering else { return }
            withAnimation(Self.snappySpring) { pose.bounceY = -0.8 }
        case 3:
            let pulse = BotEyeSpec(openness: 1.24, widthScale: 1.34, starPinch: 1.0)
            withAnimation(.spring(duration: 0.20, bounce: 0.22)) { pose.left = pulse; pose.right = pulse; pose.tilt = -pose.tilt * 0.75 }
        case 4:
            let beat = BotEyeSpec(openness: 1.16, widthScale: 1.32, heartMorph: 1.0)
            withAnimation(.spring(duration: 0.18, bounce: 0.24)) { pose.left = beat; pose.right = beat; pose.bounceY = -1.2 }
        case 8:
            let locked = BotEyeSpec(openness: 0.94, widthScale: 1.06, roundness: 1.0, innerCutout: 0.42)
            withAnimation(Self.snappySpring) { pose.left = locked; pose.right = locked; pose.lookX = 0 }
        default: break
        }
    }

    private func applyPose(_ next: BotVisorPose, animation: Animation) {
        if reduceMotion { pose = next } else { withAnimation(animation) { pose = next } }
    }

    private var canContinueIdle: Bool {
        !Task.isCancelled && inStandby
    }

    private func playSequence(_ steps: [(BotVisorPose, Animation, Double)], returnToNeutral: Bool = true) async {
        for (target, animation, hold) in steps {
            guard canContinueIdle else { return }
            withAnimation(animation) { pose = target }
            if hold > 0 {
                try? await Task.sleep(for: .seconds(hold))
                guard canContinueIdle else { return }
            }
        }
        if returnToNeutral, canContinueIdle {
            withAnimation(Self.morphSpring) { pose = .neutral }
        }
    }

    private func runIdleExpression(_ action: Int) async {
        guard canContinueIdle else { return }
        let dir: Double = Bool.random() ? 1 : -1

        switch action {
        case 0:
            let targets: [(Double, Double)] = [(-0.85, -0.45), (0.85, -0.45), (-0.92, 0.05), (0.92, 0.05),
                                               (-0.65, 0.50), (0.65, 0.50), (0, -0.62), (0, 0)]
            let (lx, ly) = targets.randomElement() ?? (0, 0)
            withAnimation(Self.morphSpring) { pose = .symmetric(.standard, lookX: lx, lookY: ly, tilt: lx * 2.4) }
        case 1:
            let restore = BotVisorPose(lookX: Double.random(in: 0..<1) < 0.55 ? 0 : pose.lookX,
                                       lookY: Double.random(in: 0..<1) < 0.55 ? 0 : pose.lookY)
            await performBlink(double: Double.random(in: 0..<1) < 0.38, restore: restore)
        case 2:
            let rightWinks = Bool.random()
            await playSequence([(.asymmetric(leftFirst: rightWinks, a: BotEyeSpec(openness: 1.06, widthScale: 0.44, roundness: 0.5),
                                             b: BotEyeSpec(openness: 0.96, widthScale: 0.85, chevron: 1.0),
                                             lookX: rightWinks ? -0.15 : 0.15, tilt: rightWinks ? 3.2 : -3.2, bounceY: -0.6),
                                 Self.snappySpring, Double.random(in: 0.62...0.95))])
        case 3:
            let chev = BotEyeSpec(openness: 0.94, widthScale: 0.88, chevron: 1.0)
            let bounce = Animation.spring(duration: 0.15, bounce: 0.25)
            await playSequence([(.symmetric(chev, lookY: -0.1, bounceY: -1.1), Self.snappySpring, 0.16),
                                (.symmetric(chev, lookY: -0.1, bounceY: 0.7), bounce, 0.16),
                                (.symmetric(chev, lookY: -0.1, bounceY: -0.9), bounce, 0.38)])
        case 4:
            let rightChev = Bool.random()
            await playSequence([(.asymmetric(leftFirst: rightChev, a: BotEyeSpec(openness: 0.16, widthScale: 1.08, roundness: 0.5),
                                             b: BotEyeSpec(openness: 0.92, widthScale: 0.86, chevron: 1.0),
                                             lookX: rightChev ? -0.22 : 0.22, lookY: 0.08, tilt: rightChev ? -2.8 : 2.8, bounceY: 0.3),
                                 Self.morphSpring, Double.random(in: 0.70...1.05))])
        case 5:
            let serene = BotEyeSpec(openness: 0.86, widthScale: 1.06, arcBend: -0.92)
            await playSequence([(.symmetric(serene, lookX: dir * 0.2, lookY: 0.15, tilt: dir * 2.6, bounceY: 0.5), Self.gentleSpring, 0.55),
                                (.symmetric(serene, lookX: -dir * 0.2, lookY: 0.15, tilt: -dir * 2.6, bounceY: 0.5), Self.gentleSpring, 0.55)])
        case 6:
            await playSequence([(.symmetric(BotEyeSpec(openness: 1.06, widthScale: 1.04, roundness: 0.65, topSlant: -0.58),
                                            lookX: dir * 0.25, lookY: -0.18, tilt: dir * 4.5, bounceY: 0.4),
                                 Self.gentleSpring, Double.random(in: 0.85...1.25))])
        case 7:
            await playSequence([(.symmetric(BotEyeSpec(openness: 0.72, widthScale: 0.82, roundness: 0.9), bounceY: 0.6), .easeOut(duration: 0.09), 0.10),
                                (.symmetric(BotEyeSpec(openness: 1.06, widthScale: 1.18, roundness: 1.0), lookX: dir * 0.3, lookY: -0.2, bounceY: -1.1),
                                 Self.snappySpring, 0.68)])
        case 8:
            await playSequence([(.symmetric(BotEyeSpec(openness: 1.12, widthScale: 1.24, starPinch: 1.0), lookY: -0.12, tilt: dir * 2.4, bounceY: -0.9),
                                 Self.snappySpring, 0.42),
                                (.symmetric(BotEyeSpec(openness: 1.20, widthScale: 1.32, starPinch: 1.0), lookY: -0.18, tilt: -dir * 1.8, bounceY: -1.2),
                                 .spring(duration: 0.22, bounce: 0.2), 0.48)])
        case 9:
            await playSequence([(.symmetric(BotEyeSpec(openness: 1.04, widthScale: 1.18, roundness: 1.0, innerCutout: 0.56), lookX: dir * 0.35),
                                 Self.morphSpring, 0.40),
                                (.symmetric(BotEyeSpec(openness: 0.90, widthScale: 1.02, roundness: 1.0, innerCutout: 0.42), lookX: dir * 0.35, tilt: dir * 1.6),
                                 Self.snappySpring, 0.45)])
        case 10:
            await playSequence([(.symmetric(BotEyeSpec(openness: 0.84, widthScale: 1.06, topCrop: 0.44), lookX: dir * 0.96, lookY: 0.08, bounceY: 0.2),
                                 Self.morphSpring, Double.random(in: 0.85...1.30))])
        case 11:
            let cross = BotEyeSpec(openness: 0.95, widthScale: 1.0, crossMorph: 1.0)
            await playSequence([(.symmetric(.standard, lookX: -0.95, lookY: -0.2, tilt: -3), .easeOut(duration: 0.11), 0.12),
                                (.symmetric(.standard, lookX: 0.95, lookY: 0.2, tilt: 3), .easeOut(duration: 0.11), 0.12),
                                (.symmetric(cross, tilt: -4.8, bounceY: 0.4), Self.snappySpring, 0.18),
                                (.symmetric(cross, tilt: 4.8, bounceY: 0.4), Self.snappySpring, 0.18),
                                (.symmetric(cross, bounceY: 0.4), Self.snappySpring, 0.28)], returnToNeutral: false)
            if canContinueIdle { await performBlink(double: true, restore: .neutral) }
        case 12:
            let scan = BotEyeSpec(openness: 0.50, widthScale: 1.08, bottomCrop: 0.18)
            await playSequence([(.symmetric(scan, lookX: dir * 0.88, lookY: -0.08, tilt: dir * 2.2), Self.morphSpring, Double.random(in: 0.34...0.50)),
                                (.symmetric(scan, lookX: -dir * 0.88, lookY: -0.08, tilt: -dir * 2.2), Self.morphSpring, Double.random(in: 0.40...0.62))])
        case 13:
            let leftSquints = Bool.random()
            await playSequence([(.asymmetric(leftFirst: leftSquints, a: BotEyeSpec(openness: 0.48, widthScale: 1.08, bottomCrop: 0.30),
                                             b: BotEyeSpec(openness: 1.12, widthScale: 1.02),
                                             lookX: dir * 0.45, lookY: -0.12, tilt: (leftSquints ? -1 : 1) * 3.8),
                                 Self.morphSpring, Double.random(in: 0.78...1.20))])
        case 14:
            let leftWinks = Bool.random()
            await playSequence([(.asymmetric(leftFirst: leftWinks, a: BotEyeSpec(openness: 0.76, widthScale: 1.08, arcBend: 0.95),
                                             b: BotEyeSpec(openness: 1.04, widthScale: 1.0),
                                             lookY: -0.06, tilt: (leftWinks ? -1 : 1) * 3.4, bounceY: -0.5),
                                 Self.snappySpring, 0.52)])
        case 15:
            await playSequence([(.symmetric(BotEyeSpec(openness: 0.84, widthScale: 1.08, arcBend: 0.92), lookY: -0.14, tilt: dir * 2.0, bounceY: -1.1),
                                 Self.snappySpring, Double.random(in: 0.65...0.95))])
        case 16:
            await playSequence([(.symmetric(BotEyeSpec(openness: 0.82, widthScale: 1.02, topSlant: 0.54), lookX: dir * 0.58, lookY: -0.38, tilt: dir * 2.0),
                                 Self.morphSpring, Double.random(in: 0.80...1.20))])
        case 17:
            await playSequence([(.symmetric(BotEyeSpec(openness: 0.54, widthScale: 1.04, topCrop: 0.48), lookY: 0.42, tilt: dir * 2.2, bounceY: 1.4),
                                 .easeInOut(duration: 0.55), 0.62),
                                (.symmetric(BotEyeSpec(openness: 1.15, widthScale: 1.04), lookY: -0.15, bounceY: -1.2), Self.snappySpring, 0.22)],
                               returnToNeutral: false)
            if canContinueIdle { await performBlink(double: true, restore: .neutral) }
        case 18..<29:
            await playSequence([(initialHoverPose(for: action - 18), Self.morphSpring, 0.65)])
        case 29..<MascotIdleExpressions.count:
            await playSequence([(extraIdlePose(for: action, direction: dir), Self.gentleSpring, 0.85)])
        default:
            break
        }
    }

    private func extraIdlePose(for action: Int, direction: Double) -> BotVisorPose {
        switch action {
        case 29:
            return .symmetric(.standard, lookX: direction * 0.58, lookY: -0.72, tilt: direction * -4)
        case 30:
            return .symmetric(BotEyeSpec(openness: 0.63, widthScale: 1.25, roundness: 0.82), lookY: 0.52, bounceY: 0.9)
        case 31:
            return .asymmetric(leftFirst: direction > 0, a: BotEyeSpec(widthScale: 1.19, starPinch: 0.95),
                               b: BotEyeSpec(openness: 0.32, widthScale: 1.1, arcBend: 0.68), tilt: direction * 4)
        case 32:
            return .symmetric(BotEyeSpec(openness: 0.82, widthScale: 1.06, chevron: 0.82), lookX: direction * 0.15, lookY: 0.37, tilt: direction * 7)
        case 33:
            return .asymmetric(leftFirst: direction > 0, a: BotEyeSpec(openness: 1.12, widthScale: 1.2, heartMorph: 0.9),
                               b: BotEyeSpec(openness: 0.84, arcBend: 0.94), lookX: direction * 0.18, bounceY: -0.8)
        case 34:
            return .symmetric(BotEyeSpec(openness: 0.52, widthScale: 1.22, topSlant: -0.72), lookX: direction * 0.45, tilt: direction * -3)
        case 35:
            return .asymmetric(leftFirst: direction < 0, a: BotEyeSpec(openness: 1.18, widthScale: 1.24, roundness: 1.0, innerCutout: 0.65),
                               b: BotEyeSpec(openness: 0.56, roundness: 0.5, bottomCrop: 0.3), lookX: direction * 0.42)
        case 36:
            return .asymmetric(leftFirst: direction > 0, a: BotEyeSpec(openness: 0.92, crossMorph: 0.9),
                               b: BotEyeSpec(openness: 0.88, chevron: 0.9), lookY: 0.16, tilt: direction * 5)
        default:
            return .symmetric(BotEyeSpec(openness: 1.28, widthScale: 0.64, roundness: 1.0), lookY: -0.66, bounceY: -1.2)
        }
    }

    private func performBlink(double: Bool, restore: BotVisorPose) async {
        let closed = BotEyeSpec(openness: 0.11, widthScale: 1.14, roundness: 0.5)
        var blinkPose = restore
        blinkPose.left = closed
        blinkPose.right = closed
        for (closeMs, reopenGapMs) in double ? [(72, 105), (68, 0)] : [(72, 0)] {
            guard !Task.isCancelled, !hovering, morphPhase == .idle else { return }
            withAnimation(Self.blinkClose) { pose = blinkPose }
            try? await Task.sleep(for: .milliseconds(closeMs))
            guard !Task.isCancelled, !hovering, morphPhase == .idle else { return }
            withAnimation(Self.blinkOpen) { pose = restore }
            if reopenGapMs > 0 { try? await Task.sleep(for: .milliseconds(reopenGapMs)) }
        }
    }
}

private struct StandbyCycle: Equatable {
    let available: Bool
    let reduceMotion: Bool
}

struct MascotIdleExpressions {
    static let count = 38
    private var remaining: [Int] = []
    private var previous: Int?

    mutating func next() -> Int {
        if remaining.isEmpty {
            remaining = (0..<Self.count).shuffled()
            if remaining.last == previous {
                remaining.swapAt(0, remaining.count - 1)
            }
        }
        let action = remaining.removeLast()
        previous = action
        return action
    }
}

private struct BotEyeSpec: VectorArithmetic, Sendable {
    var v: SIMD16<Double>

    init(openness: Double = 1.0, widthScale: Double = 1.0, roundness: Double = 0.42, arcBend: Double = 0,
         topSlant: Double = 0, topCrop: Double = 0, bottomCrop: Double = 0, chevron: Double = 0,
         starPinch: Double = 0, heartMorph: Double = 0, innerCutout: Double = 0, crossMorph: Double = 0) {
        v = SIMD16(openness, widthScale, roundness, arcBend, topSlant, topCrop, bottomCrop, chevron,
                   starPinch, heartMorph, innerCutout, crossMorph, 0, 0, 0, 0)
    }

    private init(_ v: SIMD16<Double>) { self.v = v }

    var openness: Double { v[0] }
    var widthScale: Double { v[1] }
    var roundness: Double { v[2] }
    var arcBend: Double { v[3] }
    var topSlant: Double { v[4] }
    var topCrop: Double { v[5] }
    var bottomCrop: Double { v[6] }
    var chevron: Double { v[7] }
    var starPinch: Double { v[8] }
    var heartMorph: Double { v[9] }
    var innerCutout: Double { v[10] }
    var crossMorph: Double { v[11] }

    static let standard = BotEyeSpec()
    static let zero = BotEyeSpec(.zero)
    static func + (lhs: Self, rhs: Self) -> Self { Self(lhs.v + rhs.v) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(lhs.v - rhs.v) }
    mutating func scale(by rhs: Double) { v *= rhs }
    var magnitudeSquared: Double { (v * v).sum() }
}

private struct BotVisorPose: VectorArithmetic, Sendable {
    var left: BotEyeSpec = .standard
    var right: BotEyeSpec = .standard
    var meta: SIMD4<Double> = .zero

    init(left: BotEyeSpec = .standard, right: BotEyeSpec = .standard,
         lookX: Double = 0, lookY: Double = 0, tilt: Double = 0, bounceY: Double = 0) {
        self.left = left
        self.right = right
        self.meta = SIMD4(lookX, lookY, tilt, bounceY)
    }

    private init(left: BotEyeSpec, right: BotEyeSpec, meta: SIMD4<Double>) {
        self.left = left; self.right = right; self.meta = meta
    }

    var lookX: Double { get { meta[0] } set { meta[0] = newValue } }
    var lookY: Double { get { meta[1] } set { meta[1] = newValue } }
    var tilt: Double { get { meta[2] } set { meta[2] = newValue } }
    var bounceY: Double { get { meta[3] } set { meta[3] = newValue } }

    static func symmetric(_ eye: BotEyeSpec, lookX: Double = 0, lookY: Double = 0, tilt: Double = 0, bounceY: Double = 0) -> Self {
        Self(left: eye, right: eye, lookX: lookX, lookY: lookY, tilt: tilt, bounceY: bounceY)
    }

    static func asymmetric(leftFirst: Bool, a: BotEyeSpec, b: BotEyeSpec,
                           lookX: Double = 0, lookY: Double = 0, tilt: Double = 0, bounceY: Double = 0) -> Self {
        Self(left: leftFirst ? a : b, right: leftFirst ? b : a, lookX: lookX, lookY: lookY, tilt: tilt, bounceY: bounceY)
    }

    static let neutral = BotVisorPose()
    static let listeningPerk = symmetric(BotEyeSpec(openness: 1.13, widthScale: 1.03, roundness: 0.46), lookY: -0.08, bounceY: -0.9)
    static let wakeExpand = symmetric(BotEyeSpec(openness: 1.16, widthScale: 1.12, roundness: 0.78), lookY: -0.14, bounceY: -1.1)
    static let pausedSleep = symmetric(BotEyeSpec(openness: 0.15, widthScale: 1.04, roundness: 0.5), lookY: 0.28, bounceY: 0.5)
    static func happyGreet(dir: Double) -> Self {
        symmetric(BotEyeSpec(openness: 0.84, widthScale: 1.08, arcBend: 0.92), lookY: -0.10, tilt: dir * 2.4, bounceY: -0.6)
    }

    static let zero = BotVisorPose(left: .zero, right: .zero, meta: .zero)
    static func + (lhs: Self, rhs: Self) -> Self { Self(left: lhs.left + rhs.left, right: lhs.right + rhs.right, meta: lhs.meta + rhs.meta) }
    static func - (lhs: Self, rhs: Self) -> Self { Self(left: lhs.left - rhs.left, right: lhs.right - rhs.right, meta: lhs.meta - rhs.meta) }
    mutating func scale(by rhs: Double) { left.scale(by: rhs); right.scale(by: rhs); meta *= rhs }
    var magnitudeSquared: Double { left.magnitudeSquared + right.magnitudeSquared + (meta * meta).sum() }
}

private struct BotVisorCanvas: View, Animatable {
    var pose: BotVisorPose
    let eyeColor: Color
    let glowEnabled: Bool

    var animatableData: BotVisorPose {
        get { pose }
        set { pose = newValue }
    }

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

            let clampedLookX = max(-1, min(1, CGFloat(pose.lookX)))
            let narrowFactor = 1.0 - abs(clampedLookX) * 0.06
            let halfSpacing = Self.eyeCenterSpacing * 0.5 * (1.0 - abs(clampedLookX) * 0.05)

            drawEye(in: &context, spec: pose.left, center: CGPoint(x: -halfSpacing, y: 0), isLeft: true,
                    perspW: narrowFactor * (clampedLookX < 0 ? 1.03 : 0.96), perspH: 1.0 - clampedLookX * 0.085)
            drawEye(in: &context, spec: pose.right, center: CGPoint(x: halfSpacing, y: 0), isLeft: false,
                    perspW: narrowFactor * (clampedLookX > 0 ? 1.03 : 0.96), perspH: 1.0 + clampedLookX * 0.085)
        }
    }

    private func drawEye(in context: inout GraphicsContext, spec: BotEyeSpec, center: CGPoint,
                         isLeft: Bool, perspW: CGFloat, perspH: CGFloat) {
        let w = max(2.2, Self.baseEyeWidth * CGFloat(max(0.2, spec.widthScale)) * perspW)
        let h = max(1.6, Self.baseEyeHeight * CGFloat(max(0.08, spec.openness)) * perspH)

        let crossT = max(0, min(1, CGFloat(spec.crossMorph)))
        if crossT > 0.01 { drawCrossEye(in: &context, center: center, w: w, h: h, progress: crossT); return }
        let chevT = max(0, min(1, CGFloat(spec.chevron)))
        if chevT > 0.005 { drawChevronEye(in: &context, center: center, w: w, h: h, isLeft: isLeft, progress: chevT); return }
        let heartT = max(0, min(1, CGFloat(spec.heartMorph)))
        if heartT > 0.005 { context.fill(makeHeartEyePath(center: center, w: w, h: h, progress: heartT), with: .color(eyeColor)); return }

        let arc = max(-1, min(1, CGFloat(spec.arcBend)))
        let slant = max(-1, min(1, CGFloat(spec.topSlant)))
        let tCrop = max(0, min(0.78, CGFloat(spec.topCrop)))
        let bCrop = max(0, min(0.78, CGFloat(spec.bottomCrop)))
        let starT = max(0, min(1, CGFloat(spec.starPinch)))
        let cutout = max(0, min(0.72, CGFloat(spec.innerCutout)))
        let roundT = max(0.25, min(1.0, CGFloat(spec.roundness)))

        guard abs(arc) > 0.01 || abs(slant) > 0.01 || tCrop > 0.01 || bCrop > 0.01 || cutout > 0.01 else {
            context.fill(makeBaseEyePath(center: center, w: w, h: h, roundness: roundT, starPinch: starT), with: .color(eyeColor))
            return
        }

        context.drawLayer { layer in
            let eyeCenter = CGPoint(x: center.x, y: center.y - arc * 0.9)
            layer.fill(makeBaseEyePath(center: eyeCenter, w: w, h: h, roundness: roundT, starPinch: starT), with: .color(eyeColor))
            layer.blendMode = .destinationOut

            if cutout > 0.01 {
                let cw = w * cutout, ch = h * cutout
                let cutRect = CGRect(x: eyeCenter.x - cw * 0.5, y: eyeCenter.y - ch * 0.5, width: cw, height: ch)
                layer.fill(Path(roundedRect: cutRect, cornerRadius: min(cw, ch) * 0.5 * roundT, style: .continuous), with: .color(.black))
            }
            if abs(arc) > 0.01 {
                let maskR = max(w, h) * 0.72
                let travel = h * 0.64 * abs(arc)
                let maskCenterY = arc > 0 ? (eyeCenter.y + h * 0.5 + maskR - travel) : (eyeCenter.y - h * 0.5 - maskR + travel)
                layer.fill(Path(ellipseIn: CGRect(x: eyeCenter.x - maskR, y: maskCenterY - maskR, width: maskR * 2, height: maskR * 2)),
                           with: .color(.black))
            }
            if tCrop > 0.01 || abs(slant) > 0.01 {
                let angleSlope = slant * (isLeft ? 1 : -1) * 0.48
                let topEdgeY = eyeCenter.y - h * 0.5 + tCrop * h + abs(slant) * h * 0.18
                let span: CGFloat = w * 1.4
                var lid = Path()
                lid.move(to: CGPoint(x: eyeCenter.x - span, y: eyeCenter.y - h * 2))
                lid.addLine(to: CGPoint(x: eyeCenter.x + span, y: eyeCenter.y - h * 2))
                lid.addLine(to: CGPoint(x: eyeCenter.x + span, y: topEdgeY + span * angleSlope))
                lid.addLine(to: CGPoint(x: eyeCenter.x - span, y: topEdgeY - span * angleSlope))
                lid.closeSubpath()
                layer.fill(lid, with: .color(.black))
            }
            if bCrop > 0.01 {
                layer.fill(Path(CGRect(x: eyeCenter.x - w, y: eyeCenter.y + h * 0.5 - bCrop * h, width: w * 2, height: h * 2)),
                           with: .color(.black))
            }
        }
    }

    private func makeBaseEyePath(center: CGPoint, w: CGFloat, h: CGFloat, roundness: CGFloat, starPinch: CGFloat) -> Path {
        if starPinch <= 0.01 {
            return Path(roundedRect: CGRect(x: center.x - w * 0.5, y: center.y - h * 0.5, width: w, height: h),
                        cornerRadius: min(w, h) * 0.5 * roundness, style: .continuous)
        }
        let rx = w * 0.5, ry = h * 0.5
        let ctrl = 0.82 * (1 - starPinch) + 0.16 * starPinch
        let cx = rx * ctrl, cy = ry * ctrl
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - ry))
        path.addQuadCurve(to: CGPoint(x: center.x + rx, y: center.y), control: CGPoint(x: center.x + cx, y: center.y - cy))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y + ry), control: CGPoint(x: center.x + cx, y: center.y + cy))
        path.addQuadCurve(to: CGPoint(x: center.x - rx, y: center.y), control: CGPoint(x: center.x - cx, y: center.y + cy))
        path.addQuadCurve(to: CGPoint(x: center.x, y: center.y - ry), control: CGPoint(x: center.x - cx, y: center.y - cy))
        path.closeSubpath()
        return path
    }

    private func makeHeartEyePath(center: CGPoint, w: CGFloat, h: CGFloat, progress p: CGFloat) -> Path {
        let rx = w * 0.5, ry = h * 0.5
        let top = CGPoint(x: center.x, y: center.y - ry * (1 - 0.66 * p))
        let sideY = center.y - ry * 0.14 * p, sideX = rx * (1 + 0.08 * p)
        let right = CGPoint(x: center.x + sideX, y: sideY), left = CGPoint(x: center.x - sideX, y: sideY)
        let bottom = CGPoint(x: center.x, y: center.y + ry * (1 - 0.04 * p))
        let topOutX = rx * (0.55 * (1 - p) + 0.38 * p), topOutY = center.y - ry * (1.0 * (1 - p) + 1.08 * p)
        let lobeSideX = rx * (1.0 * (1 - p) + 1.12 * p), lobeSideY = center.y - ry * (0.55 * (1 - p) + 0.72 * p)
        let waistX = rx * (1.0 * (1 - p) + 1.02 * p), waistY = center.y + ry * (0.55 * (1 - p) + 0.34 * p)
        let tipInX = rx * (0.55 * (1 - p) + 0.26 * p), tipInY = center.y + ry * (1.0 * (1 - p) + 0.72 * p)

        var path = Path()
        path.move(to: top)
        path.addCurve(to: right, control1: CGPoint(x: center.x + topOutX, y: topOutY), control2: CGPoint(x: center.x + lobeSideX, y: lobeSideY))
        path.addCurve(to: bottom, control1: CGPoint(x: center.x + waistX, y: waistY), control2: CGPoint(x: center.x + tipInX, y: tipInY))
        path.addCurve(to: left, control1: CGPoint(x: center.x - tipInX, y: tipInY), control2: CGPoint(x: center.x - waistX, y: waistY))
        path.addCurve(to: top, control1: CGPoint(x: center.x - lobeSideX, y: lobeSideY), control2: CGPoint(x: center.x - topOutX, y: topOutY))
        path.closeSubpath()
        return path
    }

    private func drawChevronEye(in context: inout GraphicsContext, center: CGPoint, w: CGFloat, h: CGFloat, isLeft: Bool, progress: CGFloat) {
        let inward: CGFloat = isLeft ? 1 : -1
        let strokeW = w * (1 - progress) + 2.7 * progress
        let armY = max(0.1, (h - w) * 0.5) * (1 - progress) + max(3.2, h * 0.37) * progress
        let tipShift = inward * 2.3 * progress, armShift = -inward * 2.1 * progress
        var path = Path()
        path.move(to: CGPoint(x: center.x + armShift, y: center.y - armY))
        path.addLine(to: CGPoint(x: center.x + tipShift, y: center.y))
        path.addLine(to: CGPoint(x: center.x + armShift, y: center.y + armY))
        context.stroke(path, with: .color(eyeColor), style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round))
    }

    private func drawCrossEye(in context: inout GraphicsContext, center: CGPoint, w: CGFloat, h: CGFloat, progress: CGFloat) {
        let strokeW = w * (1 - progress) + 2.5 * progress
        let dx = 3.4 * progress
        let dy = max(0.2, (h - w) * 0.5) * (1 - progress) + 3.6 * progress
        let style = StrokeStyle(lineWidth: strokeW, lineCap: .round)
        var l1 = Path(); l1.move(to: CGPoint(x: center.x - dx, y: center.y - dy)); l1.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))
        var l2 = Path(); l2.move(to: CGPoint(x: center.x + dx, y: center.y - dy)); l2.addLine(to: CGPoint(x: center.x - dx, y: center.y + dy))
        context.stroke(l1, with: .color(eyeColor), style: style)
        context.stroke(l2, with: .color(eyeColor), style: style)
    }
}
