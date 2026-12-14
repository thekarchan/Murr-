import SwiftUI

enum MascotMorphPhase: Equatable, Sendable {
    case idle, arrivingFromCaptions, expandingToCaptions
}

enum MascotReaction: Equatable, Sendable {
    case dodge(dirX: Double, dirY: Double)
    case poke
    case caught
    case wake
    case chatter
}

enum MascotQuipKind: CaseIterable, Hashable, Sendable {
    case dodge, poke, hover, idle, wake
}

struct MascotSpeech: Equatable, Sendable {
    let id: UUID
    let text: String

    init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

@MainActor @Observable
final class MascotPlayState {
    var lookTarget: CGPoint?
    var reaction: MascotReaction?
    var reactionTrigger = 0
    var wakeEpoch = 0
    var sleeping = false
    var speech: MascotSpeech?
    @ObservationIgnored var onRequestIdleChatter: (() -> Void)?

    func trigger(_ reaction: MascotReaction) {
        self.reaction = reaction
        reactionTrigger &+= 1
    }

    func noteActivity() {
        wakeEpoch &+= 1
    }

    func reset() {
        lookTarget = nil
        reaction = nil
        sleeping = false
        speech = nil
    }
}

struct MascotQuips: Sendable {
    private var decks: [MascotQuipKind: [String]] = [:]
    private var previous: [MascotQuipKind: String] = [:]

    static func lines(for kind: MascotQuipKind, language: String) -> [String] {
        switch language {
        case "zh-CN":
            switch kind {
            case .dodge:
                return ["抓不到我~", "溜了溜了!", "嘿咻，躲开!", "别戳啦~", "差点被抓到!", "略略略~", "煤球闪现!", "在这边哦~"]
            case .poke:
                return ["哎呀被抓到了", "好痒好痒!", "干嘛戳我呀~", "煤球投降!", "嘻嘻，你好呀", "摸摸头~", "别捏扁啦!"]
            case .hover:
                return ["看什么看呀~", "随时待命!", "找我玩吗?", "眨眨眼~", "嘻嘻~", "我在哦!"]
            case .idle:
                return ["好安静呀~", "放点声音嘛", "煤球巡逻中…", "蹦跶一下!", "竖起耳朵听~", "今天听点啥?", "摸鱼中，勿扰~", "咕噜咕噜~", "有没有人说话呀?", "偷偷看你一眼"]
            case .wake:
                return ["唔！我没睡着!", "精神着呢!", "来啦来啦!", "被你吵醒啦~"]
            }
        case "zh-TW":
            switch kind {
            case .dodge: return ["抓不到我啦", "溜囉"]
            case .poke: return ["好癢喔", "被抓到了"]
            case .hover: return ["找我玩嗎？", "我在喔"]
            case .idle: return ["好安靜喔", "今天聽什麼？"]
            case .wake: return ["我醒了", "我才沒睡呢"]
            }
        case "yue-HK":
            switch kind {
            case .dodge: return ["捉我唔到啦", "閃先喇"]
            case .poke: return ["好痕呀", "畀你捉到添"]
            case .hover: return ["搵我玩呀？", "我喺度呀"]
            case .idle: return ["好靜喎", "今日聽咩呀？"]
            case .wake: return ["我醒咗喇", "我冇瞓呀"]
            }
        case "ja-JP":
            switch kind {
            case .dodge: return ["こっちだよ！", "ひょいっ！"]
            case .poke: return ["くすぐったい！", "つかまった！"]
            case .hover: return ["遊ぶ？", "やっほー！"]
            case .idle: return ["静かだね", "何を聴く？"]
            case .wake: return ["起きたよ！", "寝てないよ！"]
            }
        case "ko-KR":
            switch kind {
            case .dodge: return ["여기지롱!", "쏙!"]
            case .poke: return ["간지러워!", "잡혔다!"]
            case .hover: return ["같이 놀까?", "안녕!"]
            case .idle: return ["조용하네", "뭐 들을까?"]
            case .wake: return ["일어났어!", "안 잤어!"]
            }
        case "fr-FR":
            switch kind {
            case .dodge: return ["Raté !", "Par ici !"]
            case .poke: return ["Ça chatouille !", "Tu m’as eu !"]
            case .hover: return ["On joue ?", "Coucou !"]
            case .idle: return ["Quel calme…", "On écoute quoi ?"]
            case .wake: return ["Debout !", "Je dormais pas !"]
            }
        case "de-DE":
            switch kind {
            case .dodge: return ["Daneben!", "Hier drüben!"]
            case .poke: return ["Das kitzelt!", "Erwischt!"]
            case .hover: return ["Spielen wir?", "Hallo!"]
            case .idle: return ["So still hier…", "Was hören wir?"]
            case .wake: return ["Bin wach!", "Hab gar nicht geschlafen!"]
            }
        case "es-ES":
            switch kind {
            case .dodge: return ["¡Fallaste!", "¡Por aquí!"]
            case .poke: return ["¡Qué cosquillas!", "¡Me atrapaste!"]
            case .hover: return ["¿Jugamos?", "¡Hola!"]
            case .idle: return ["Qué silencio…", "¿Qué escuchamos?"]
            case .wake: return ["¡Ya desperté!", "¡No dormía!"]
            }
        case "it-IT":
            switch kind {
            case .dodge: return ["Mancato!", "Di qua!"]
            case .poke: return ["Che solletico!", "Mi hai preso!"]
            case .hover: return ["Giochiamo?", "Ciao!"]
            case .idle: return ["Che silenzio…", "Cosa ascoltiamo?"]
            case .wake: return ["Sono sveglio!", "Non dormivo!"]
            }
        case "pt-BR":
            switch kind {
            case .dodge: return ["Errou!", "Por aqui!"]
            case .poke: return ["Que cócegas!", "Me pegou!"]
            case .hover: return ["Vamos brincar?", "Oi!"]
            case .idle: return ["Que silêncio…", "Vamos ouvir o quê?"]
            case .wake: return ["Acordei!", "Nem dormi!"]
            }
        case "ru-RU":
            switch kind {
            case .dodge: return ["Мимо!", "Я тут!"]
            case .poke: return ["Щекотно!", "Попался!"]
            case .hover: return ["Поиграем?", "Привет!"]
            case .idle: return ["Как тихо…", "Что послушаем?"]
            case .wake: return ["Я проснулся!", "Я не спал!"]
            }
        case "ar-SA":
            switch kind {
            case .dodge: return ["لم تمسكني!", "أنا هنا!"]
            case .poke: return ["هذه دغدغة!", "أمسكت بي!"]
            case .hover: return ["هل نلعب؟", "مرحبًا!"]
            case .idle: return ["ما أهدأ المكان!", "ماذا نسمع؟"]
            case .wake: return ["استيقظت!", "لم أكن نائمًا!"]
            }
        case "hi-IN":
            switch kind {
            case .dodge: return ["चूक गए!", "इधर हूँ!"]
            case .poke: return ["गुदगुदी हो रही है!", "पकड़ लिया!"]
            case .hover: return ["खेलें?", "नमस्ते!"]
            case .idle: return ["कितनी शांति है…", "क्या सुनें?"]
            case .wake: return ["जाग गया!", "मैं सो नहीं रहा था!"]
            }
        case "nl-NL":
            switch kind {
            case .dodge: return ["Mis!", "Hierzo!"]
            case .poke: return ["Dat kriebelt!", "Je hebt me!"]
            case .hover: return ["Spelen?", "Hoi!"]
            case .idle: return ["Zo stil hier…", "Wat luisteren we?"]
            case .wake: return ["Ik ben wakker!", "Ik sliep niet!"]
            }
        case "pl-PL":
            switch kind {
            case .dodge: return ["Pudło!", "Tutaj!"]
            case .poke: return ["To łaskocze!", "Masz mnie!"]
            case .hover: return ["Pobawimy się?", "Cześć!"]
            case .idle: return ["Ale cicho…", "Czego posłuchamy?"]
            case .wake: return ["Już wstałem!", "Nie spałem!"]
            }
        case "tr-TR":
            switch kind {
            case .dodge: return ["Iskaladın!", "Buradayım!"]
            case .poke: return ["Gıdıklanıyorum!", "Yakaladın!"]
            case .hover: return ["Oynayalım mı?", "Selam!"]
            case .idle: return ["Çok sessiz…", "Ne dinleyelim?"]
            case .wake: return ["Uyandım!", "Uyumuyordum!"]
            }
        case "id-ID":
            switch kind {
            case .dodge: return ["Meleset!", "Di sini!"]
            case .poke: return ["Geli!", "Ketangkap!"]
            case .hover: return ["Mau main?", "Hai!"]
            case .idle: return ["Sepi sekali…", "Dengar apa, ya?"]
            case .wake: return ["Aku bangun!", "Aku nggak tidur!"]
            }
        case "vi-VN":
            switch kind {
            case .dodge: return ["Trượt rồi!", "Bên này!"]
            case .poke: return ["Nhột quá!", "Bị bắt rồi!"]
            case .hover: return ["Chơi không?", "Chào bạn!"]
            case .idle: return ["Yên tĩnh quá…", "Nghe gì nhỉ?"]
            case .wake: return ["Dậy rồi!", "Có ngủ đâu!"]
            }
        case "th-TH":
            switch kind {
            case .dodge: return ["พลาดแล้ว!", "ทางนี้!"]
            case .poke: return ["จั๊กจี้!", "โดนจับแล้ว!"]
            case .hover: return ["เล่นกันไหม?", "สวัสดี!"]
            case .idle: return ["เงียบจัง…", "ฟังอะไรดี?"]
            case .wake: return ["ตื่นแล้ว!", "ไม่ได้หลับนะ!"]
            }
        default:
            switch kind {
            case .dodge:
                return ["Too slow~", "Catch me!", "Nope, over here!", "Whoosh!", "Missed me~", "Hehe, nope!", "Boing!"]
            case .poke:
                return ["Okay, you got me!", "Hehe, tickles!", "Boop!", "I surrender~", "Hey there!", "Squishy!"]
            case .hover:
                return ["Peekaboo~", "Ready when you are!", "Wanna play?", "Hi there~", "Hehe~"]
            case .idle:
                return ["So quiet here~", "Play something!", "On patrol…", "Just vibing~", "Ears perked!", "Anyone talking?", "Purring along~"]
            case .wake:
                return ["I'm awake!", "Wasn't sleeping!", "Up and ready!"]
            }
        }
    }

    mutating func next(for kind: MascotQuipKind, language: String) -> String {
        let pool = Self.lines(for: kind, language: language)
        guard !pool.isEmpty else { return "" }
        var deck = decks[kind] ?? []
        if deck.isEmpty || !deck.allSatisfy(pool.contains) {
            deck = pool.shuffled()
            if deck.count > 1, deck.last == previous[kind] {
                deck.swapAt(0, deck.count - 1)
            }
        }
        let line = deck.removeLast()
        decks[kind] = deck
        previous[kind] = line
        return line
    }
}

struct CompactMascotView: View {
    let appearance: CaptionAppearance
    let processingAudio: Bool
    let voiceActive: Bool
    let hovering: Bool
    let visible: Bool
    var morphPhase: MascotMorphPhase = .idle
    var playState: MascotPlayState = MascotPlayState()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var pose: BotVisorPose = .neutral
    @State private var lastHoverExpression = -1
    @State private var activeHoverExpression = 0
    @State private var hoverTrigger = 0
    @State private var sleeping = false
    @State private var playingReaction = false
    @State private var idleExpressions = MascotIdleExpressions()

    private static let hoverExpressionCount = 11
    private static let standbyAwakeSeconds: Double = 150
    private static let morphSpring: Animation = .spring(duration: 0.25, bounce: 0.14)
    private static let snappySpring: Animation = .spring(duration: 0.19, bounce: 0.18)
    private static let bouncySpring: Animation = .spring(duration: 0.22, bounce: 0.34)
    private static let gentleSpring: Animation = .spring(duration: 0.38, bounce: 0.08)
    private static let blinkClose: Animation = .easeOut(duration: 0.07)
    private static let blinkOpen: Animation = .spring(duration: 0.12, bounce: 0.12)

    var body: some View {
        let baseOpacity = max(0.92, appearance.originalOpacity)
        let awake = !sleeping || processingAudio || hovering || morphPhase != .idle || playingReaction
        let eyeColor = appearance.originalColor.color.opacity(awake ? baseOpacity : baseOpacity * 0.72)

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
                    sleeping = false
                    playState.sleeping = false
                    let next = pickNextHoverExpression()
                    lastHoverExpression = next
                    activeHoverExpression = next
                    hoverTrigger &+= 1
                    applyPose(initialHoverPose(for: next), animation: Self.snappySpring)
                } else if morphPhase == .idle, !playingReaction {
                    applyPose(restingPose, animation: Self.morphSpring)
                }
            }
            .onChange(of: processingAudio) { _, active in
                if active {
                    sleeping = false
                    playState.sleeping = false
                }
                guard !hovering, morphPhase == .idle else { return }
                applyPose(restingPose, animation: Self.morphSpring)
            }
            .onChange(of: playState.lookTarget) { _, target in
                guard inStandby, !sleeping, !playingReaction, !reduceMotion else { return }
                if let target {
                    withAnimation(.spring(duration: 0.16, bounce: 0.12)) {
                        pose.lookX = Double(target.x)
                        pose.lookY = Double(target.y)
                        pose.tilt = Double(target.x) * 3.6
                    }
                } else {
                    withAnimation(Self.gentleSpring) {
                        pose.lookX = 0
                        pose.lookY = 0
                        pose.tilt = 0
                    }
                }
            }
            .task(id: playState.reactionTrigger) {
                guard playState.reactionTrigger > 0, let reaction = playState.reaction else { return }
                await runReaction(reaction)
            }
            .task(id: hovering ? hoverTrigger : nil) {
                guard hoverTrigger > 0, hovering, !reduceMotion else { return }
                await runHoverAccent(activeHoverExpression)
            }
            .task(id: StandbyCycle(available: inStandby, reduceMotion: reduceMotion, wakeEpoch: playState.wakeEpoch)) {
                guard canContinueIdle else {
                    if !inStandby {
                        sleeping = false
                        playState.sleeping = false
                    }
                    return
                }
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
        playState.sleeping = false
        if !playingReaction {
            applyPose(.neutral, animation: Self.morphSpring)
        }
        let clock = ContinuousClock()
        let end = clock.now + .seconds(Self.standbyAwakeSeconds)
        var nextChatter = clock.now + .seconds(Double.random(in: 14...26))

        if reduceMotion {
            try? await clock.sleep(until: end)
        } else {
            while canContinueIdle, clock.now < end {
                let next = clock.now + .seconds(Double.random(in: 0.78...1.95))
                try? await clock.sleep(until: min(next, end))
                guard canContinueIdle, clock.now < end else { break }
                if playingReaction { continue }
                if let target = playState.lookTarget {
                    // Cursor is nearby: stay attentively tracking it with occasional playful blinks or bounces.
                    if Double.random(in: 0..<1) < 0.35 {
                        let focused = BotVisorPose(lookX: Double(target.x), lookY: Double(target.y), tilt: Double(target.x) * 3.6)
                        await performBlink(double: Bool.random(), restore: focused)
                    } else {
                        let curious = BotVisorPose.symmetric(
                            BotEyeSpec(openness: 1.12, widthScale: 1.06, roundness: 0.56),
                            lookX: Double(target.x),
                            lookY: Double(target.y),
                            tilt: Double(target.x) * 4.5,
                            bounceY: -0.9
                        )
                        withAnimation(Self.bouncySpring) { pose = curious }
                        try? await Task.sleep(for: .milliseconds(260))
                        guard canContinueIdle, !playingReaction else { continue }
                        withAnimation(Self.morphSpring) {
                            pose = BotVisorPose(lookX: Double(target.x), lookY: Double(target.y), tilt: Double(target.x) * 3.4)
                        }
                    }
                    continue
                }
                if clock.now >= nextChatter {
                    nextChatter = clock.now + .seconds(Double.random(in: 22...38))
                    playState.onRequestIdleChatter?()
                    continue
                }
                await runIdleExpression(idleExpressions.next())
            }
        }

        guard canContinueIdle else { return }
        sleeping = true
        playState.sleeping = true
        applyPose(.pausedSleep, animation: Self.gentleSpring)

        // Even when napping, gently breathe/twitch occasionally so it feels alive.
        while canContinueIdle, sleeping, !reduceMotion {
            try? await clock.sleep(for: .seconds(Double.random(in: 12...22)))
            guard canContinueIdle, sleeping, !playingReaction else { break }
            withAnimation(.easeInOut(duration: 0.65)) {
                pose = BotVisorPose.symmetric(
                    BotEyeSpec(openness: 0.22, widthScale: 1.06, roundness: 0.5),
                    lookY: 0.22,
                    tilt: Bool.random() ? 2.4 : -2.4,
                    bounceY: 0.1
                )
            }
            try? await Task.sleep(for: .milliseconds(720))
            guard canContinueIdle, sleeping, !playingReaction else { break }
            withAnimation(Self.gentleSpring) { pose = .pausedSleep }
        }
    }

    private func runReaction(_ reaction: MascotReaction) async {
        sleeping = false
        playState.sleeping = false
        playingReaction = true
        defer { playingReaction = false }

        if reduceMotion {
            applyPose(.happyGreet(dir: 1), animation: Self.morphSpring)
            try? await Task.sleep(for: .milliseconds(360))
            guard !Task.isCancelled else { return }
            if !hovering, morphPhase == .idle { applyPose(restingPose, animation: Self.gentleSpring) }
            return
        }

        switch reaction {
        case let .dodge(dirX, dirY):
            let lookBackX = max(-0.9, min(0.9, -dirX * 0.75))
            let lookBackY = max(-0.5, min(0.5, -dirY * 0.4))
            let hopTilt = max(-8, min(8, dirX * 7.5))
            let startled = BotVisorPose.symmetric(
                BotEyeSpec(openness: 1.24, widthScale: 1.18, roundness: 0.85),
                lookX: lookBackX,
                lookY: lookBackY,
                tilt: hopTilt,
                bounceY: -1.6
            )
            withAnimation(Self.bouncySpring) { pose = startled }
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled else { return }
            let cheeky = BotVisorPose.asymmetric(
                leftFirst: dirX >= 0,
                a: BotEyeSpec(openness: 0.82, widthScale: 1.08, arcBend: 0.96),
                b: BotEyeSpec(openness: 1.08, widthScale: 1.02),
                lookX: lookBackX * 0.8,
                lookY: -0.1,
                tilt: -hopTilt * 0.45,
                bounceY: -0.7
            )
            withAnimation(Self.snappySpring) { pose = cheeky }
            try? await Task.sleep(for: .milliseconds(520))
        case .poke:
            let dir: Double = Bool.random() ? 1 : -1
            let squish = BotVisorPose.symmetric(
                BotEyeSpec(openness: 0.36, widthScale: 1.26, roundness: 0.65),
                lookY: 0.2,
                tilt: dir * 4.0,
                bounceY: 1.6
            )
            withAnimation(.easeOut(duration: 0.08)) { pose = squish }
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled else { return }
            let springUp = BotVisorPose.symmetric(
                BotEyeSpec(openness: 1.12, widthScale: 1.22, starPinch: 1.0),
                lookY: -0.18,
                tilt: -dir * 4.5,
                bounceY: -1.7
            )
            withAnimation(Self.bouncySpring) { pose = springUp }
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            let giggle = BotVisorPose.symmetric(
                BotEyeSpec(openness: 0.94, widthScale: 0.90, chevron: 1.0),
                lookY: -0.12,
                tilt: dir * 2.5,
                bounceY: -0.9
            )
            withAnimation(Self.snappySpring) { pose = giggle }
            try? await Task.sleep(for: .milliseconds(480))
        case .caught:
            let chev = BotEyeSpec(openness: 0.94, widthScale: 0.90, chevron: 1.0)
            withAnimation(Self.bouncySpring) { pose = .symmetric(chev, lookY: -0.14, tilt: -3.2, bounceY: -1.3) }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(Self.bouncySpring) { pose = .symmetric(chev, lookY: -0.06, tilt: 3.2, bounceY: 0.6) }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            withAnimation(Self.snappySpring) { pose = .symmetric(chev, lookY: -0.12, tilt: 0, bounceY: -0.8) }
            try? await Task.sleep(for: .milliseconds(360))
        case .wake:
            let perk = BotVisorPose.symmetric(
                BotEyeSpec(openness: 1.22, widthScale: 1.12, roundness: 0.72),
                lookY: -0.18,
                bounceY: -1.4
            )
            withAnimation(Self.bouncySpring) { pose = perk }
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
            await performBlink(double: true, restore: .happyGreet(dir: Bool.random() ? 1 : -1))
            try? await Task.sleep(for: .milliseconds(280))
        case .chatter:
            let dir: Double = Bool.random() ? 1 : -1
            let hop = BotVisorPose.symmetric(
                BotEyeSpec(openness: 0.88, widthScale: 1.08, arcBend: 0.92),
                lookX: -0.25,
                lookY: -0.12,
                tilt: dir * 3.8,
                bounceY: -1.3
            )
            withAnimation(Self.bouncySpring) { pose = hop }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            withAnimation(Self.snappySpring) {
                pose.bounceY = 0.2
                pose.tilt = -dir * 2.2
            }
            try? await Task.sleep(for: .milliseconds(420))
        }

        guard !Task.isCancelled, !hovering, morphPhase == .idle else { return }
        if let target = playState.lookTarget {
            withAnimation(Self.morphSpring) {
                pose = BotVisorPose(lookX: Double(target.x), lookY: Double(target.y), tilt: Double(target.x) * 3.4)
            }
        } else {
            withAnimation(Self.morphSpring) { pose = restingPose }
        }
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
    let wakeEpoch: Int
}

struct MascotSpeechBubbleView: View {
    let text: String
    let appearance: CaptionAppearance
    let tailOnRight: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let bgColor = appearance.background.color.opacity(reduceTransparency ? 1 : max(0.84, appearance.backgroundOpacity))
        let textColor = appearance.originalColor.color.opacity(max(0.94, appearance.originalOpacity))

        HStack(spacing: 4) {
            if !tailOnRight {
                bubbleDots(bgColor: bgColor)
            }
            Text(text)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(bgColor, in: Capsule(style: .continuous))
                .overlay {
                    Capsule(style: .continuous)
                        .strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.16), lineWidth: contrast == .increased ? 1 : 0.75)
                }
            if tailOnRight {
                bubbleDots(bgColor: bgColor)
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 2)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func bubbleDots(bgColor: Color) -> some View {
        HStack(spacing: 2.5) {
            if tailOnRight {
                Circle().fill(bgColor).frame(width: 5, height: 5)
                Circle().fill(bgColor).frame(width: 3, height: 3)
            } else {
                Circle().fill(bgColor).frame(width: 3, height: 3)
                Circle().fill(bgColor).frame(width: 5, height: 5)
            }
        }
        .overlay {
            HStack(spacing: 2.5) {
                if tailOnRight {
                    Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5).frame(width: 5, height: 5)
                    Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5).frame(width: 3, height: 3)
                } else {
                    Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5).frame(width: 3, height: 3)
                    Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5).frame(width: 5, height: 5)
                }
            }
        }
    }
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
