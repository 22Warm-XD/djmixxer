import Foundation
import Testing
@testable import DJKit

func ready(_ store: Store, _ id: String) -> Prepared? {
    let t = Track(source: .yandex(id: id, albumID: nil), title: id, artist: "", duration: 0)
    guard let f = store.file(for: t), let d = try? Data(contentsOf: store.root.appending(path: "info/\(t.id).json")), let a = try? JSONDecoder().decode(TrackAnalysis.self, from: d) else { return nil }
    return Prepared(track: t, file: f, analysis: a)
}

/// Нейросеть работает только впрок и в тишине. HTROOT=/папка HTSONG=номер
@Test(.enabled(if: ProcessInfo.processInfo.environment["HTROOT"] != nil)) func networkKeepsAwayFromMusic() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["HTROOT"]!)), p = try #require(ready(store, e["HTSONG"]!))
    let shelf = store.root.appending(path: HTDemucs.vocalAvailable ? HTDemucs.vocalFolder : HTDemucs.standardFolder)
    func count() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: shelf.path)) ?? []).count { $0.hasSuffix(".caf") } }
    func took(_ name: String, _ work: () async -> Bool) async -> Double { let t = Date.now, ok = await work(), s = Date.now.timeIntervalSince(t); print(String(format: "%@: %.2f с, голос %@, на полке %d", name, s, "\(ok)", count())); return s }
    #expect(store.usesHTDemucs && count() == 0)
    _ = await took("дека, готового нет") { await store.split(p) != nil }
    #expect(count() == 0)
    store.loud = true
    _ = await took("впрок при музыке") { await store.split(p, settled: true) != nil }
    #expect(count() == 0 && store.voiceReady(p.track))
    store.loud = false
    #expect(!store.voiceReady(p.track))
    let cut = Task { try? await Task.sleep(for: .seconds(4)); store.loud = true }
    let left = await took("заиграла музыка через 4 с") { await store.split(p, settled: true) != nil }
    await cut.value
    #expect(count() == 0 && left < 9)
    store.loud = false
    _ = await took("впрок в тишине") { await store.split(p, settled: true) != nil }
    #expect(count() == 1 && store.voiceReady(p.track))
    store.loud = true
    let again = await took("дека, готово, музыка играет") { await store.split(p) != nil }
    #expect(again < 3 && store.voiceMap(p.track) != nil)
}

/// Программа раз в секунду пишет рядом с песнями, играет ли музыка. Старая запись не в счёт.
func sounding() -> Bool {
    struct Now: Decodable { var playing: Bool }
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "djmixxer/session.json")
    guard let at = try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date, Date.now.timeIntervalSince(at) < 15,
          let d = try? Data(contentsOf: u), let n = try? JSONDecoder().decode(Now.self, from: d) else { return false }
    return n.playing
}

/// Приготовить голоса заранее. HTPREP=/папка LIST=файл с номерами LIMIT=секунд
@Test(.enabled(if: ProcessInfo.processInfo.environment["HTPREP"] != nil)) func prepareVoices() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["HTPREP"]!)), start = Date.now
    let ids = try String(contentsOfFile: e["LIST"]!, encoding: .utf8).split(separator: "\n").map(String.init)
    var made = 0, bad: [String] = [], again: [String] = [], todo = ids[...]
    while Date.now.timeIntervalSince(start) < Double(e["LIMIT"] ?? "") ?? 1e9 {
        if todo.isEmpty { todo = again[...]; again = [] } // на них помешала музыка
        guard let id = todo.popFirst() else { break }
        guard let p = ready(store, id) else { bad.append(id); continue }
        if store.voiceReady(p.track) { continue }
        while sounding() { try await Task.sleep(for: .seconds(10)) } // в программе играет музыка: не мешаем
        let t = Date.now
        guard let pcm = try? PCM.decode(p.file), let v = await HTDemucs.separate(pcm, vocal: HTDemucs.vocalAvailable, stop: { sounding() }) else { if sounding() { again.append(id) } else { bad.append(id) }; continue }
        store.keepHT(p, v, Voice.map(v, pcm), vocal: HTDemucs.vocalAvailable)
        made += 1
        FileHandle.standardError.write(Data(String(format: "готов %@ %.1f с, песня %.0f с, всего %d\n", id, Date.now.timeIntervalSince(t), Double(pcm.frames) / mixRate, made).utf8))
    }
    FileHandle.standardError.write(Data("конец: сделано \(made), не вышло \(bad.count) \(bad.prefix(20))\n".utf8))
}
