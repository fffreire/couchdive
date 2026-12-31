import CoreGraphics
import Foundation
import Testing
@testable import CouchdiveCore

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct Motion {
    @Test(arguments: [CGRect(x: 100, y: 50, width: 120, height: 32), CGRect(x: -900, y: 10, width: 16, height: 16), CGRect(x: 0, y: 0, width: 600, height: 20)])
    func clicksCoverTheWholeButtonButNeverTheCentre(rect: CGRect) {
        var motion = HumanMotion(random: Seeded(state: 1))
        let points = (0..<4000).map { _ in motion.clickPoint(in: rect) }
        #expect(points.allSatisfy { rect.contains($0) && $0 != CGPoint(x: rect.midX, y: rect.midY) })
        for column in 0..<4 {
            for row in 0..<2 {
                let share = points.filter {
                    Int(($0.x - rect.minX) / rect.width * 4) == column && Int(($0.y - rect.minY) / rect.height * 2) == row
                }.count
                #expect(share > 200)
            }
        }
    }

    @Test func tinyTargetsStillGetAPoint() {
        var motion = HumanMotion(random: Seeded(state: 2))
        let rect = CGRect(x: 5, y: 5, width: 1, height: 1)
        #expect(rect.contains(motion.clickPoint(in: rect)))
    }

    @Test func pathsEndOnTargetCurveAndDiffer() {
        var motion = HumanMotion(random: Seeded(state: 3))
        let start = CGPoint(x: 0, y: 0), end = CGPoint(x: 900, y: 500)
        let paths = (0..<200).map { _ in motion.path(from: start, to: end, targetSize: CGSize(width: 80, height: 30)) }
        for path in paths {
            #expect(path.last?.point == end)
            let furthest = path.map { abs($0.point.x * 500 - $0.point.y * 900) / hypot(500, 900) }.max() ?? 0
            #expect(furthest > 5)
            #expect(path.reduce(0) { $0 + $1.delay } < 2)
        }
        #expect(Set(paths.map { $0.count }).count > 20)
    }

    @Test func movesStartAndStopSlowly() {
        var motion = HumanMotion(random: Seeded(state: 4))
        let path = motion.path(from: .zero, to: CGPoint(x: 300, y: 0), targetSize: CGSize(width: 40, height: 40))
        let middle = path.count / 2
        #expect(path[1].point.x - path[0].point.x < path[middle + 1].point.x - path[middle - 1].point.x)
    }

    @Test func farAndSmallTakesLonger() {
        var motion = HumanMotion(random: Seeded(state: 5))
        func mean(_ d: Double, _ w: Double) -> Double { (0..<300).map { _ in motion.duration(distance: d, width: w) }.reduce(0, +) / 300 }
        #expect(mean(1000, 20) > mean(100, 20))
        #expect(mean(500, 10) > mean(500, 100))
    }

    /// The paper's example: a 20 px button 500 px away. Its formula gives 805 ms (it prints about 750).
    @Test func matchesThePapersExample() {
        var motion = HumanMotion(random: Seeded(state: 7))
        let times = (0..<2000).map { _ in motion.duration(distance: 500, width: 20) }
        #expect(abs(times.reduce(0, +) / 2000 - 0.805) < 0.01)
    }

    @Test func widthDependsOnTheDirectionOfTravel() {
        let size = CGSize(width: 200, height: 20)
        #expect(HumanMotion<Seeded>.width(of: size, alongX: 300, y: 0) == 200)
        #expect(HumanMotion<Seeded>.width(of: size, alongX: 0, y: -300) == 20)
    }

    @Test func curvesStayOnOneSide() {
        var motion = HumanMotion(random: Seeded(state: 8))
        for _ in 0..<200 {
            let path = motion.path(from: .zero, to: CGPoint(x: 340, y: 0), targetSize: CGSize(width: 60, height: 30))
            let sides = path.map(\.point.y)
            // Only tremor may cross the line.
            #expect(min(abs(sides.min() ?? 0), abs(sides.max() ?? 0)) < 2.5)
        }
    }

    @Test func menusGetALongerLook() {
        var motion = HumanMotion(random: Seeded(state: 9))
        func mean(_ onMenu: Bool) -> Double { (0..<500).map { _ in motion.pauseBeforeClick(onMenu: onMenu) }.reduce(0, +) / 500 }
        #expect(mean(true) > mean(false) * 1.5)
    }

    @Test func pausesVaryWithinBounds() {
        var motion = HumanMotion(random: Seeded(state: 6))
        let pauses = (0..<500).map { _ in motion.pauseBeforeClick() }
        #expect(pauses.allSatisfy { (0.05...0.8).contains($0) })
        #expect(Set(pauses).count > 400)
    }
}

@Suite struct Steps {
    @Test func decodes() throws {
        let json = #"{"say":"Hi","status":"working","actions":[{"kind":"double_click","element":3,"risky":false}]}"#
        let step = try JSONDecoder().decode(Step.self, from: Data(json.utf8))
        #expect(step == Step(say: "Hi", status: .working, actions: [Action(kind: .doubleClick, element: 3)]))
    }

    @Test func schemaIsValidAndListsEveryKind() throws {
        let object = try JSONSerialization.jsonObject(with: Data(Step.schema.utf8))
        #expect(object is [String: Any])
        for kind in Action.Kind.allCases { #expect(Step.schema.contains("\"\(kind.rawValue)\"")) }
    }

    @Test func sayIsReadableBeforeTheStepEnds() {
        #expect(PartialSay.complete(in: #"{"say":"On it"#) == nil)
        #expect(PartialSay.complete(in: #"{"say":"On it","sta"#) == "On it")
        #expect(PartialSay.complete(in: #"{ "say": "Say \"hi\" é","#) == "Say \"hi\" é")
        #expect(PartialSay.complete(in: #"{"say":"trailing \"#) == nil)
    }
}

@Suite struct SafetyRules {
    @Test func asksBeforeRiskyClicks() {
        let click = Action(kind: .click, element: 1)
        #expect(Safety.needsApproval(click, elementLabel: "Send Message", appBundleID: nil))
        #expect(Safety.needsApproval(click, elementLabel: "Excluir", appBundleID: nil))
        #expect(!Safety.needsApproval(click, elementLabel: "Sender details", appBundleID: nil))
        #expect(!Safety.needsApproval(click, elementLabel: "Ana Lima, your order has shipped today, 10:42", appBundleID: nil))
        #expect(Safety.needsApproval(Action(kind: .wait, risky: true), elementLabel: nil, appBundleID: nil))
    }

    @Test func returnIsRiskyWhereItSendsOrRuns() {
        let enter = Action(kind: .key, text: "enter")
        #expect(Safety.needsApproval(enter, elementLabel: nil, appBundleID: "com.tinyspeck.slackmacgap"))
        #expect(Safety.needsApproval(enter, elementLabel: nil, appBundleID: "com.apple.Terminal"))
        #expect(!Safety.needsApproval(enter, elementLabel: nil, appBundleID: "com.apple.Safari"))
        #expect(Safety.needsApproval(Action(kind: .type, text: "rm x\n"), elementLabel: nil, appBundleID: "com.apple.Terminal"))
    }

    @Test func onlyAClearYesIsAYes() {
        #expect(Safety.answer("Yeah, go ahead") == .yes)
        #expect(Safety.answer("sim") == .yes)
        #expect(Safety.answer("yes, no, wait") == .no)
        #expect(Safety.answer("don’t") == .no)
        #expect(Safety.answer("what does it say") == .unclear)
        #expect(Safety.answer("") == .unclear)
    }

    @Test func knowsWhenToStopListening() {
        #expect(Safety.isGoodbye("Stop listening."))
        #expect(Safety.isGoodbye("ok, go to sleep"))
        #expect(!Safety.isGoodbye("why did it stop listening to the server"))
        for line in ["You can stop hearing now", "ok thanks, you can stop hearing me", "great, you can stop listening now please", "turn off the microphone", "Don't listen"] {
            #expect(Safety.isGoodbye(line), "\(line)")
        }
        for line in ["don't stop listening", "tell Ana to stop listening", "stop the music", "write you can stop hearing now"] {
            #expect(!Safety.isGoodbye(line), "\(line)")
        }
        #expect(Safety.isWorthAnswering("open mail"))
        #expect(!Safety.isWorthAnswering("Uh."))
    }

    @Test func onlyWebLinksOpen() {
        #expect(Safety.webURL("https://example.com/a") != nil)
        #expect(Safety.webURL("file:///etc/passwd") == nil)
        #expect(Safety.webURL("javascript:alert(1)") == nil)
    }

    @Test func parsesShortcuts() {
        #expect(KeyCombo("cmd+shift+T")?.key == "t")
        #expect(KeyCombo("cmd+shift+T")?.modifiers == [.command, .shift])
        #expect(KeyCombo("banana+t") == nil)
        #expect(KeyCombo("") == nil)
    }
}

@Test(arguments: [CGSize(width: 1920, height: 1080), CGSize(width: 3440, height: 1440), CGSize(width: 1080, height: 1920), CGSize(width: 800, height: 600)])
func imagesFitTheModelLimit(size: CGSize) {
    let fitted = ImageSize.fitting(size)
    let tokens = (fitted.width / 28).rounded(.up) * (fitted.height / 28).rounded(.up)
    #expect(tokens <= 1568 && max(fitted.width, fitted.height) <= 1568)
    #expect(abs(fitted.width / fitted.height - size.width / size.height) < 0.01)
}

@Suite struct Bar {
    let screen = CGRect(x: 0, y: 80, width: 1500, height: 850)
    let strip = CGSize(width: 50, height: 140)

    @Test func turnsOnlyAtTheSides() {
        func edge(_ x: CGFloat, pointer: CGFloat) -> ScreenEdge? {
            BarPlacement.edge(bar: CGRect(x: x, y: 300, width: 380, height: 50), pointer: CGPoint(x: pointer, y: 320), screen: screen)
        }
        #expect(edge(500, pointer: 700) == nil)
        #expect(edge(-60, pointer: 100) == .left)
        #expect(edge(1115, pointer: 1300) == .right)
        #expect(edge(40, pointer: 300) == nil)
    }

    @Test func secondScreenToTheLeftWorks() {
        let second = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        #expect(BarPlacement.edge(bar: CGRect(x: -1925, y: 300, width: 380, height: 50), pointer: CGPoint(x: -1700, y: 320), screen: second) == .left)
        #expect(BarPlacement.edge(bar: CGRect(x: -1000, y: 300, width: 380, height: 50), pointer: CGPoint(x: -800, y: 320), screen: second) == nil)
    }

    @Test func aWordBubbleGrowsInwards() {
        let center = CGPoint(x: 1467, y: 400)
        let small = BarPlacement.frame(size: strip, edge: .right, center: center, bottom: 0, screen: screen)
        let wide = BarPlacement.frame(size: CGSize(width: 338, height: 140), edge: .right, center: center, bottom: 0, screen: screen)
        #expect(small.maxX == wide.maxX && small.midY == wide.midY)
    }

    @Test(arguments: [CGPoint(x: -500, y: -500), CGPoint(x: 5000, y: 5000), CGPoint(x: 700, y: 85)])
    func neverLeavesTheScreen(center: CGPoint) {
        for edge in [nil, ScreenEdge.left, .right] {
            #expect(screen.contains(BarPlacement.frame(size: strip, edge: edge, center: center, bottom: center.y, screen: screen)))
        }
    }
}

@Suite struct OwnVoice {
    let question = "Should I click Send in Mail?"

    @Test func ignoresItself() {
        #expect(Echo.personWords(in: "should I click send in mail", whileSaying: question) == "")
        #expect(Echo.personWords(in: "Should I quick send", whileSaying: question) == "")
    }

    @Test func hearsThePersonOverIt() {
        #expect(Echo.personWords(in: "should I click no wait", whileSaying: question) == "no wait")
        #expect(Echo.personWords(in: "Should I stop", whileSaying: question) == "stop")
        #expect(Echo.personWords(in: "should I change the title first", whileSaying: question) == "change the title first")
    }

    /// Heard for real: the same speech, written down another way.
    @Test func ignoresItselfWrittenDifferently() {
        let spoken = "Published 1 deal-finding app banner. It may take a little while to show in the apps."
        #expect(Echo.personWords(in: "one deal finding app banner. It may take a little while to show in the apps", whileSaying: spoken) == "")
        #expect(Echo.personWords(in: "Published one deal finding app banner it may take a little wild to show in the ops", whileSaying: spoken) == "")
        #expect(Echo.personWords(in: "show in the apps", whileSaying: spoken) == "")
        #expect(Echo.personWords(in: "Your total is forty three twenty", whileSaying: "Your total is 43.20") == "")
        #expect(Echo.personWords(in: "should I quick sand in mail", whileSaying: question) == "")
    }

    @Test func keepsOnlyThePersonsPart() {
        let spoken = "Published 1 deal-finding app banner. It may take a little while to show in the apps."
        #expect(Echo.personWords(in: "one deal finding app banner please open my calendar", whileSaying: spoken) == "please open my calendar")
        #expect(Echo.personWords(in: "one deal finding app banner no stop It may take a little while to show", whileSaying: spoken) == "no stop")
        #expect(Echo.personWords(in: "The 1st one is with Anna 930 about the Q4 budget. No, wait", whileSaying: "The first one is with Ana at 9:30, about the Q4 budget.") == "No, wait")
        #expect(Echo.personWords(in: "open my calendar for tomorrow", whileSaying: spoken) == "open my calendar for tomorrow")
    }

    @Test func noticesRepeating() {
        #expect(Echo.repeats("You have two meetings today.", ["You have 2 meetings today"]))
        #expect(!Echo.repeats("You have three meetings today.", ["You have 2 meetings today"]))
        #expect(!Echo.repeats("", ["Hello"]))
    }

    @Test func onlySpeaksWhenItMatters() {
        #expect(Step.Status.allCases.filter(\.isSpoken) == [.ask, .answer, .problem])
    }

    @Test func keepsEverythingWhenItIsQuiet() {
        #expect(Echo.personWords(in: "Send it.", whileSaying: "") == "Send it.")
    }
}

@Suite struct DoingWhatWasAsked {
    private func asks(_ kind: Action.Kind, _ label: String? = nil, text: String? = nil, app: String? = nil, window: String = "",
                      askedFor: Bool? = true, doubleCheck: Bool? = nil, protection: Protection = .medium) -> Bool {
        Safety.needsApproval(Action(kind: kind, text: text, risky: true, askedFor: askedFor, doubleCheck: doubleCheck), elementLabel: label,
                             appBundleID: app, windowTitle: window, protection: protection)
    }

    @Test(arguments: ["Send", "Upload", "Delete", "Move to Trash", "Install", "Post", ""])
    func justDoesIt(label: String) { #expect(!asks(.click, label)) }

    @Test func keysAndCommandsToo() {
        #expect(!asks(.key, text: "return", app: "net.whatsapp.WhatsApp"))
        #expect(!asks(.key, text: "cmd+delete", app: "com.apple.finder"))
        #expect(!asks(.type, text: "ls\n", app: "com.apple.Terminal"))
    }

    @Test func asksWhenItWasNotAskedForOrIsOff() {
        #expect(asks(.click, "Send", askedFor: nil))
        #expect(asks(.click, "Delete", askedFor: false))
        #expect(asks(.click, "Delete", protection: .high))
        #expect(asks(.key, text: "return", app: "com.apple.Terminal", askedFor: nil))
    }

    @Test(arguments: ["Pay now", "Send money", "Buy", "Confirm order", "Merge pull request", "Delete ad", "Publish"])
    func bigButtonsAskAnyway(label: String) { #expect(asks(.click, label)) }

    @Test func bigPlacesAskAnyway() {
        #expect(asks(.click, "Close", window: "Fix login by ana · Pull Request #12 · GitHub"))
        #expect(asks(.click, "Delete", window: "Ads Manager - Manage ads"))
        #expect(asks(.click, "Delete", doubleCheck: true))
        #expect(!asks(.click, "Delete", window: "Inbox"))
    }

    @Test func lowNeverAsks() {
        #expect(!asks(.click, "Pay now", askedFor: nil, doubleCheck: true, protection: .low))
        #expect(!asks(.key, text: "return", app: "com.apple.Terminal", askedFor: nil, protection: .low))
    }

    @Test func highAsksOnlyAtTheStepThatCounts() {
        func asks(_ kind: Action.Kind, _ label: String? = nil, text: String? = nil, risky: Bool = false, askedFor: Bool? = true) -> Bool {
            Safety.needsApproval(Action(kind: kind, text: text, risky: risky, askedFor: askedFor), elementLabel: label,
                                 appBundleID: "net.whatsapp.WhatsApp", windowTitle: "Ana", protection: .high)
        }
        // "Send Ana a message on WhatsApp": open the chat, type, then send.
        #expect(!asks(.openApp, text: "WhatsApp"))
        #expect(!asks(.click, "Ana"))
        #expect(!asks(.type, text: "See you at eight"))
        #expect(asks(.key, text: "return"))
        #expect(asks(.click, "Send"))
        #expect(asks(.type, text: "See you at eight\n"))
        // A menu, then the thing itself.
        #expect(!asks(.click, "Share"))
        #expect(asks(.click, "Share", risky: true))
        #expect(asks(.click, "Share", askedFor: nil))
    }
}

@Suite struct Dragging {
    @Test func decodes() throws {
        let json = #"{"kind":"drag","x":100,"y":200,"to_x":400,"to_y":210,"risky":true}"#
        let drag = try JSONDecoder().decode(Action.self, from: Data(json.utf8))
        #expect(drag == Action(kind: .drag, x: 100, y: 200, toX: 400, toY: 210, risky: true))
    }

    @Test func onlyRiskyDropsAsk() {
        let drag = Action(kind: .drag)
        #expect(!Safety.needsApproval(drag, elementLabel: "photo.png", dropLabel: "Documents", appBundleID: nil))
        #expect(Safety.needsApproval(drag, elementLabel: "photo.png", dropLabel: "Trash", appBundleID: nil))
        #expect(Safety.needsApproval(Action(kind: .drag, risky: true), elementLabel: nil, appBundleID: nil))
        func asks(_ askedFor: Bool?) -> Bool {
            Safety.needsApproval(Action(kind: .drag, risky: true, askedFor: askedFor), elementLabel: "photo.png", dropLabel: "Trash", appBundleID: nil,
                                 windowTitle: "", protection: .medium)
        }
        #expect(asks(nil) && !asks(true))
    }
}

@Suite struct Shortcuts {
    /// #expect can't call mutating functions.
    final class Keys {
        private var detector: ChordDetector
        init(_ keys: Set<UInt16>) { detector = ChordDetector(keys: keys) }
        func handle(key: UInt16, isDown: Bool, isRepeat: Bool = false, hasModifiers: Bool = false, at time: Double) -> ChordDetector.Verdict {
            detector.handle(key: key, isDown: isDown, isRepeat: isRepeat, hasModifiers: hasModifiers, at: time)
        }
        func giveUp(at time: Double) -> Bool { detector.giveUp(at: time) }
        func reset() -> Bool { detector.reset() }
    }

    let space: UInt16 = 49, c: UInt16 = 8, i: UInt16 = 34

    @Test func saysWhatCanBeAShortcut() {
        let a = Shortcut.Key(code: 0, name: "A"), f5 = Shortcut.Key(code: 96, name: "F5")
        #expect(Shortcut.standard.problem == nil && Shortcut.standard.label == "Space + C")
        #expect(Shortcut(keys: [a], modifiers: [.option, .control]).label == "⌃⌥A")
        #expect(Shortcut(keys: [a], modifiers: [.option]).problem == nil)
        #expect(Shortcut(keys: [f5]).problem == nil)
        #expect(Shortcut(keys: [a]).problem != nil)
        #expect(Shortcut(keys: [a], modifiers: [.shift]).problem != nil)
        #expect(Shortcut(keys: [a], modifiers: [.command]).problem != nil)
        #expect(Shortcut(keys: [a, a]).problem != nil)
        #expect(Shortcut(keys: []).problem != nil)
    }

    @Test func survivesSaving() throws {
        let shortcut = Shortcut(keys: [.init(code: 0, name: "A")], modifiers: [.option, .command])
        #expect(try JSONDecoder().decode(Shortcut.self, from: JSONEncoder().encode(shortcut)) == shortcut)
    }

    @Test func bothKeysTogetherPressOnce() {
        let keys = Keys([space, c])
        #expect(keys.handle(key: c, isDown: true, at: 10) == .hold)
        #expect(keys.handle(key: space, isDown: true, at: 10.03) == .press)
        #expect(keys.handle(key: space, isDown: true, isRepeat: true, at: 10.5) == .swallow)
        #expect(keys.handle(key: c, isDown: false, at: 11) == .release)
        #expect(keys.handle(key: space, isDown: false, at: 11.02) == .swallow)
        // Again straight away, to turn it back off.
        #expect(keys.handle(key: space, isDown: true, at: 11.1) == .hold)
        #expect(keys.handle(key: c, isDown: true, at: 11.12) == .press)
    }

    @Test func typingIsLeftAlone() {
        let keys = Keys([space, c])
        // "i c" typed so fast that the keys overlap.
        #expect(keys.handle(key: i, isDown: true, at: 10) == .pass)
        #expect(keys.handle(key: space, isDown: true, at: 10.1) == .pass)
        #expect(keys.handle(key: c, isDown: true, at: 10.15) == .pass)
        // After a pause, with C too late.
        #expect(keys.handle(key: space, isDown: true, at: 20) == .hold)
        #expect(keys.handle(key: c, isDown: true, at: 20.1) == .passBoth)
        // Copying.
        #expect(keys.handle(key: c, isDown: true, hasModifiers: true, at: 30) == .pass)
        // Alone.
        #expect(keys.handle(key: space, isDown: true, at: 40) == .hold)
        #expect(keys.giveUp(at: 40.08))
        #expect(keys.handle(key: space, isDown: false, at: 40.2) == .pass)
        #expect(!keys.giveUp(at: 41))
    }

    @Test func aLostReleaseDoesNotEatKeys() {
        let keys = Keys([space, c])
        _ = keys.handle(key: space, isDown: true, at: 10)
        #expect(keys.handle(key: c, isDown: true, at: 10.02) == .press)
        #expect(keys.handle(key: space, isDown: true, at: 20) == .hold)
        #expect(keys.giveUp(at: 20.08))
        #expect(!keys.reset())
    }
}
