import Foundation
import MixCore
import Testing
@testable import DJKit

/// «Свожу» пишется с первым звуком новой песни: пустое начало отрезано, а всё слышимое осталось на своих местах.
@Test func mixStartsWithTheFirstSound() {
    typealias L = TransitionPlan.Lane
    var plan = TransitionPlan(from: 0, style: .voice, moment: .soon, exit: 40, entry: 12, entryDelay: 9, length: 26, tempo: 1.03, tempoGlide: 4, echoTime: 0.3, beat: 0.5, beatMatched: true, lanes: [
        L(toDeck: false, param: DJ_TEMPO, points: [(0, 1.05)]),
        L(toDeck: false, param: DJ_FADER, points: [(18, 1), (26, 0)]),
        L(toDeck: true, param: DJ_VOICE, points: [(8.9, 0), (9.1, 1.2), (20, 1.2), (22, 1)]),
        L(toDeck: true, param: DJ_LOW, points: [(17, 0), (19, 1)]),
    ], score: 0, reasons: [])
    plan.drop = 18; plan.pace = 1.05; plan.lead = 12; plan.leaveOffset = 18 * 1.05
    let t = plan.tight(1), cut = plan.entryDelay - t.entryDelay
    #expect(t.entryDelay > 0 && t.entryDelay < 0.2)
    #expect(abs(t.exit - (plan.exit + cut * 1.05)) < 1e-4 && abs(t.leave - plan.leave) < 1e-4 && abs(t.arrive - plan.arrive) < 1e-4)
    #expect(abs(t.drop - (plan.drop - cut)) < 1e-4 && abs(t.length - (plan.length - cut)) < 1e-4)
    for x in stride(from: cut, through: plan.length, by: 0.05) {
        for (was, now) in zip(plan.lanes, t.lanes) { #expect(abs(was.value(at: x) - now.value(at: x - cut)) < 1e-4) }
    }
    // Уже с первой секунды что-то слышно: трогать нечего.
    plan.entryDelay = 0.3
    #expect(plan.tight(1).exit == plan.exit)
}

/// Горит та строчка, которую услышат: начатая, если впереди больше половины, иначе следующая.
@Test func theLineYouHearIsTheLineYouSee() {
    var l = Lyrics(lrc: "[00:01.00]раз\n[00:05.00]два")
    l.lines = [LyricLine]([.init(time: 10, text: "первая"), .init(time: 15, text: "вторая"), .init(time: 20, text: "♪"), .init(time: 30, text: "третья"), .init(time: 34, text: "")])
    #expect(l.opens(at: 9) == 0 && l.opens(at: 10.4) == 0 && l.opens(at: 11.2) == 0)
    #expect(l.opens(at: 14) == 1 && l.opens(at: 16) == 1)
    #expect(l.opens(at: 22) == 3 && l.opens(at: 33.5) == nil)
    #expect(l.near(33.5, start: true) == "проигрыш")
}
