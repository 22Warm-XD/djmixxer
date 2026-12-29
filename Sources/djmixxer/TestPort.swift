import SwiftUI
import AppKit
import CoreAudio
import QuartzCore
import MetalKit
import DJKit
import Foundation

/// Управление из файла для проверок. Работает, только если программа запущена с DJ_ROOT.
/// Команды по одной на строку в DJ_ROOT/cmd, состояние пишется в DJ_ROOT/state.
@MainActor
final class TestPort {
    private let root: URL
    private unowned let model: AppModel
    private var timer: Timer?
    private var fakePhones = AudioDeviceID(0)

    init?(_ model: AppModel) {
        guard let path = ProcessInfo.processInfo.environment["DJ_ROOT"] else { return nil }
        root = URL(filePath: path)
        self.model = model
        try? FileManager.default.removeItem(at: root.appending(path: "cmd"))
        // Невидимая проверка: ни окна поверх чужой работы, ни значка в Dock, ни звука.
        if ProcessInfo.processInfo.environment["DJ_HIDE"] != nil {
            model.master = 0
            NSApplication.shared.setActivationPolicy(.accessory)
            for n in [NSWindow.didUpdateNotification, NSWindow.didChangeOcclusionStateNotification] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated { if let w = note.object as? NSWindow, w.alphaValue > 0 { w.alphaValue = 0; w.ignoresMouseEvents = true } }
                }
            }
        }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func poll() {
        let file = root.appending(path: "cmd")
        if let text = try? String(contentsOf: file, encoding: .utf8) {
            try? FileManager.default.removeItem(at: file)
            for line in text.split(separator: "\n") { run(line.split(separator: " ").map(String.init)) }
        }
        let m = model
        let decks = m.decks.map { d in
            "\(d.track?.title ?? "-") \(m.playing[d.index] ? "играет" : "стоит") \(String(format: "%.2f", d.clock.position)) темп \(String(format: "%.4f", d.clock.state.params.7))\(["↓", "", "↑"][d.clock.trend + 1]) громк \(String(format: "%.2f", d.clock.state.params.0)) голос \(String(format: "%.2f", d.clock.state.params.8)) бит \(String(format: "%.2f", d.clock.state.params.9)) \(d.loading ? "грузится" : "") \(d.error ?? "")"
        }
        let ears = m.decks.map { d in "слух \(d.index): " + (d.prepared.map { p in "\(p.ear == nil ? "нет" : "есть, голос \(p.ear!.voice.count)") голос отдельно \(p.stem) кусков пения \(p.mix.vocals.count) вслепую \(p.mix.voiceUnknown) \(p.analysis.key)" } ?? "пусто") }
        let plans = m.plans.map { "\($0.moment.rawValue)/\($0.style.rawValue) выход \(String(format: "%.1f", $0.exit)) вход \(String(format: "%.1f", $0.entry)) главный с \(String(format: "%.2f", $0.arrive)) длина \(String(format: "%.1f", $0.length)) темп \(String(format: "%.3f за %.0f с, свой %.3f", $0.pace, $0.lead, $0.tempo)) уйдёт \(String(format: "%.1f", $0.leave)) \($0.reasons.joined(separator: ", "))" }
        let s = (decks + ears + ["фаза \(m.phase) активна \(m.active) авто \(m.auto.rawValue) взведён \(m.armed?.style.rawValue ?? "-") заглушено \(Quiet.saved) радио \(model.radio.on) \(model.radio.note ?? "-") блюр \(m.blur) \(m.decks.map { m.hides($0) ? "прячу" : "нет" }.joined(separator: "/")) \(m.decks.map { $0.blurring ? "ищет\($0.patches?.count ?? 0)" : "\($0.patches?.count ?? -1)" }.joined(separator: "/")) очередь \(m.queue.count) готовлю \(m.making.map { "\($0.done)/\($0.total)" } ?? "-") сообщение \(m.message ?? "-") уровень \(m.mixer.mix.level) стиль \(m.style?.rawValue ?? "-")"] + plans + m.advice.map { "совет\($0.yandex ? " Я" : "")\($0.checked ? "" : " ?") \(String(format: "%.2f", $0.score)) \($0.track.artist) — \($0.track.title): \($0.reason)" }).joined(separator: "\n")
        let f = BarsView.frames.suffix(180), gaps = zip(f.dropFirst(), f).map { ($0 - $1) * 1000 }.sorted()
        let smooth = gaps.isEmpty ? "" : String(format: "\nкадры: обычно %.1f мс, худший %.1f мс, дольше 25 мс: %d из %d", gaps[gaps.count / 2], gaps.last!, gaps.filter { $0 > 25 }.count, gaps.count)
        let ears2 = "\nнаушники \(m.ahead.jack?.name ?? "нет") \(m.ahead.on ? "звучат" : "молчат") \(m.ahead.line ?? "-") | зал «\(m.mixer.sound.name)» провалов \(m.mixer.sound.gaps) заново \(m.mixer.sound.restarts) | \(m.message ?? "-")"
        let screen = "\nэкран: \(Film.words.joined(separator: " ¦ ")) ¦ волна \(m.decks.map { String(format: "%.2f", $0.rest?.shown ?? m.point($0)) }.joined(separator: " ")) ¦ дорожка \(m.decks.map { String(format: "%.2f", m.needle($0)) }.joined(separator: " "))"
        try? (s + ears2 + smooth + screen + "\n" + Film.report()).write(to: root.appending(path: "state"), atomically: true, encoding: .utf8)
    }

    private func run(_ c: [String]) {
        let n = c.count > 1 ? Double(c[1]) ?? 0 : 0
        switch c[0] {
        case "vol": model.master = Float(n)
        case "files": model.showFiles()
        case "add": model.add(model.files[Int(n)])
        case "queue": model.queue.append(model.files[Int(n)])
        case "play": model.togglePlay(Int(n))
        case "seek": model.seek(model.active, n)
        case "mix": model.mixButton()
        case "panic": model.panic()
        case "loop": model.toggleLoop(model.active, beats: Int(n))
        case "style": model.setStyle(MixStyle(rawValue: c[1]))
        case "instead": model.setReplacement(n > 0)
        case "list": if model.playlists.indices.contains(Int(n)) { model.open(model.playlists[Int(n)]) }
        case "cut": model.results.removeLast(min(Int(n), model.results.count)) // как будто песни добавили только что
        case "renew": model.renew()
        case "fake": LoudBar.fake = n > 0
        case "lists": try? ("полка \(model.playlists.count) песен \(model.results.count) занят \(model.busy) \(model.renewing) сообщение \(model.message ?? "-")\n" + model.playlists.map(\.title).joined(separator: "\n")).write(to: root.appending(path: "lists"), atomically: true, encoding: .utf8)
        case "ahead": model.ahead.toggle()
        case "stand": // подставные наушники вместо разъёма мака, видны только этой копии: 1 воткнуть, 0 вынуть
            if n > 0, let mac = model.mixer.sound.outs.first(where: { $0.kind == .mac }) {
                let uid = "djmixxer.test.phones", d: [String: Any] = [kAudioAggregateDeviceNameKey: "Наушники", kAudioAggregateDeviceUIDKey: uid, kAudioAggregateDeviceIsPrivateKey: 1,
                                                                      kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: mac.uid]], kAudioAggregateDeviceMainSubDeviceKey: mac.uid]
                if AudioHardwareCreateAggregateDevice(d as CFDictionary, &fakePhones) == noErr { model.ahead.volume = 0; model.ahead.stand = .init(uid: uid, name: "Наушники", kind: .jack) }
            } else { model.ahead.stand = nil; if fakePhones != 0 { AudioHardwareDestroyAggregateDevice(fakePhones); fakePhones = 0 } }
        case "autoahead": model.ahead.auto = n > 0
        case "moment": model.setMoment(MixMoment(rawValue: c[1]) ?? .soon)
        case "auto": model.auto = AppModel.AutoMode(rawValue: c[1]) ?? .off
        case "nudge": model.nudge(exit: Int(n))
        case "find": model.query = c.dropFirst().joined(separator: " "); model.search()
        case "key": // нажать клавишу изнутри: код, потом cmd, если нужно
            for w in NSApp.windows {
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: c.count > 2 ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: UInt16(n)) { NSApp.postEvent(e, atStart: false) } }
        case "get": model.add(model.visible[Int(n)])
        case "line": let d = model.decks[1 - model.active]; if let l = d.prepared?.sheet, l.lines.indices.contains(Int(n)) { model.enter(d, line: l.lines[Int(n)].time) }
        case "last": let d = model.decks[model.active]; if let l = d.prepared?.sheet, l.lines.indices.contains(Int(n)) { model.quit(d, after: l.lines[Int(n)].time) }
        case "quit": model.quit(model.decks[model.active], at: n)
        case "step": model.quit(model.decks[model.active], shift: Int(n))
        case "anylast": model.quitAnywhere(model.decks[model.active])
        case "anyline": model.enterAnywhere(model.decks[1 - model.active])
        case "shelf": try? (["полка \(model.results.count) busy \(model.busy)"] + model.results.map { "\(model.marks[$0.id]?.place ?? 0) \($0.artist) — \($0.title)" }).joined(separator: "\n").write(to: root.appending(path: "shelf"), atomically: true, encoding: .utf8)
        case "menu": // снимок меню «Стиль»: в фоновом окне оно не раскрывается
            let r = ImageRenderer(content: VStack(alignment: .leading, spacing: 2) { if c.count > 1 { AheadPanel(model: model) {} } else { StyleMenu(model: model) {} } }.padding(8).frame(width: c.count > 1 ? 320 : 640).foregroundStyle(Theme.text).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
            r.scale = 2
            if let i = r.nsImage, let t = i.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: root.appending(path: "menu.png")) }
        case "center": // снимок центра. Обложки рисует видеокарта, на снимок они не попадают
            let r = ImageRenderer(content: MixView(model: model).frame(width: 340, height: 286).foregroundStyle(Theme.text).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
            r.scale = 2
            if let i = r.nsImage, let t = i.tiffRepresentation { try? NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:])?.write(to: root.appending(path: "center.png")) }
        case "text": // снимок текста играющего трека: стекло окна на снимок не попадает
            let v = NSHostingView(rootView: LyricsView(model: model, deck: model.decks[Int(n)], tint: .mint).padding(14).frame(width: 460, height: 170).background(Color(white: 0.13)).foregroundStyle(Theme.text).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: .init(x: -3000, y: -3000, width: 460, height: 170), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = v; w.orderBack(nil)
            Task {
                try? await Task.sleep(for: .seconds(c.count > 2 ? Double(c[2]) ?? 1.2 : 1.2))
                if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: root.appending(path: "text.png")) }
                w.close()
            }
        case "head": // снимок шапки плеера: темп и стрелка
            let v = NSHostingView(rootView: DeckView(model: model, deck: model.decks[Int(n)]).header.padding(14).frame(width: 460, height: 90).background(Color(white: 0.13)).foregroundStyle(Theme.text))
            let w = NSWindow(contentRect: .init(x: -3000, y: -3000, width: 460, height: 90), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = v; w.orderBack(nil)
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: root.appending(path: "head.png")) }
                w.close()
            }
        case "loud": // снимок общей громкости: ручка, уровень, защита. Звука при этом нет
            let v = Float(n), level = Float(c[2]) ?? 0, lim = Float(c[3]) ?? 1
            let h = NSHostingView(rootView: LoudBar(read: { v }, write: { _ in }, sound: { (level, lim) }, tint: { Color(red: 0.36, green: 0.55, blue: 0.95) }).padding(14).frame(width: 560, height: 60).background(Color(white: 0.16)).foregroundStyle(Theme.text))
            let w = NSWindow(contentRect: .init(x: -3000, y: -3000, width: 560, height: 60), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = h; w.orderBack(nil)
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                if let r = h.bitmapImageRepForCachingDisplay(in: h.bounds), let g = NSGraphicsContext(bitmapImageRep: r) {
                    g.cgContext.translateBy(x: 0, y: h.bounds.height); g.cgContext.scaleBy(x: 1, y: -1)
                    h.layer?.render(in: g.cgContext); g.flushGraphics()
                    try? r.representation(using: .png, properties: [:])?.write(to: root.appending(path: "loud\(c[1]).png"))
                }
                w.close()
            }
        case "wave": // снимок подписей большой дорожки и дорожек обоих плееров. Сами полоски рисует видеокарта, на снимок они не попадают
            func find(_ v: NSView) -> BarsView? { v as? BarsView ?? v.subviews.lazy.compactMap { find($0) }.first }
            func save(_ size: CGSize, _ name: String, _ draw: (CGContext) -> Void) {
                guard let c = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                c.scaleBy(x: 2, y: 2); c.setFillColor(gray: 0.13, alpha: 1); c.fill(CGRect(origin: .zero, size: size)); draw(c)
                if let i = c.makeImage() { try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: root.appending(path: name)) }
            }
            if let v = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(find) }).first, let l = v.layer { save(v.bounds.size, "wave.png") { l.render(in: $0) } }
            let v = NSHostingView(rootView: VStack(spacing: 26) { ForEach(0..<2, id: \.self) { k in Overview(model: self.model, deck: self.model.decks[k]).frame(height: 34) } }.padding(20).frame(width: 400, height: 134).background(Color(white: 0.13)).environment(\.colorScheme, .dark))
            let w = NSWindow(contentRect: .init(x: -3000, y: -3000, width: 400, height: 134), styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.contentView = v; w.orderBack(nil)
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                if let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) { v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: root.appending(path: "over.png")) }
                w.close()
            }
        case "swap": model.decks[1 - model.active].clear()
        case "crash": Task.detached { let a: [Int] = []; print(a[Int(n)]) }
        case "arrange": model.arrangeQueue()
        case "drop": model.queue = []
        case "download": model.downloadAll()
        case "chart": model.open(c.count > 1 ? Chart(rawValue: c[1]) ?? .russia : .russia)
        case "artist": model.openArtist(of: model.results[Int(n)])
        case "take": model.take(model.advice[Int(n)])
        case "advise": model.refreshAdvice(force: true)
        case "scrub": model.decks[Int(n)].scrub = Double(c[2])
        case "release": model.drop(model.decks[Int(n)])
        case "flag": model.current.quitDrag = model.current.prepared?.analysis.exitBar(near: n) // тащим флажок ухода
        case "flagoff": model.current.release(model)
        case "blur": model.setBlur(n > 0)
        case "blurone": if c.count > 2 { model.setBlur(c[2] == "1", only: model.decks[Int(n)]) } // blurone <дека> <0 или 1>
        case "voice": model.setVoice(n > 0)
        case "friend": // выдуманный второй аккаунт без входа: 1 перейти на него, 0 обратно, 2 выйти из него. Настоящий вход не трогает
            guard let f = try? JSONDecoder().decode(Account.self, from: Data(#"{"id":"999","name":"Проба","hasPlus":false}"#.utf8)) else { return }
            if n == 2 { model.logout(f) } else if n == 1 { if !model.accounts.contains(f) { model.accounts.append(f) }; model.use(f) } else if let a = model.accounts.first(where: { $0.id != f.id }) { model.use(a) }
        case "radio": if c.count > 1 { if (n > 0) != model.radio.on { model.radio.toggle() } } else { model.openRadio() }
        case "pin": if model.knownPlaylists.indices.contains(Int(n)) { model.togglePin(model.knownPlaylists[Int(n)]) }
        case "help": model.help.toggle()
        case "look": // снимок всего окна: слова и кнопки. Картинки с видеокарты кладутся рядом через DJ_FILM
            if let v = NSApp.windows.first(where: { $0.title == "djmixxer" })?.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: root.appending(path: "look.png"))
            }
        default: break
        }
    }
}

/// Замер для проверок: записывает, что держало экран дольше 12 мс.
@MainActor func timed<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
    guard LiquidView.always else { return try work() }
    let t = CACurrentMediaTime()
    defer { let ms = (CACurrentMediaTime() - t) * 1000; if ms > 12, let root = ProcessInfo.processInfo.environment["DJ_ROOT"] { let line = String(format: "%.1f %@ %.0f мс\n", CACurrentMediaTime(), name, ms); if let h = FileHandle(forWritingAtPath: root + "/slow") { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() } } }
    return try work()
}

/// Только для проверок (DJ_ROOT): сколько работает видеокарта, и картинки с неё, если задан DJ_FILM.
@MainActor enum Film {
    static let dir = ProcessInfo.processInfo.environment["DJ_FILM"].flatMap { $0.isEmpty ? nil : $0 }
    private static var spent: [String: [Double]] = [:], shots: [String: Int] = [:]

    static func time(_ b: MTLCommandBuffer, _ name: String) {
        guard LiquidView.always else { return }
        b.addCompletedHandler { b in
            let ms = (b.gpuEndTime - b.gpuStartTime) * 1000
            Task { @MainActor in spent[name, default: []].append(ms); if spent[name]!.count > 360 { spent[name]!.removeFirst(180) } }
        }
    }
    /// Что на самом деле написано на экране: 0 и 1 текст под плеерами, 2 центр.
    private(set) static var words = ["", "", ""]
    static func said(_ i: Int, _ text: String) { if LiquidView.always { words[i] = text } }
    static func report() -> String {
        spent.sorted { $0.key < $1.key }.map { k, v in let s = v.suffix(180).sorted(); return String(format: "видеокарта %@ %.2f мс, худший %.2f", k, s[s.count / 2], s.last ?? 0) }.joined(separator: " | ")
    }
    /// Каждый двенадцатый кадр.
    static func shoot(_ t: MTLTexture, _ b: MTLCommandBuffer, _ name: String, _ now: Double) {
        guard let dir else { return }
        shots[name, default: 0] += 1
        guard shots[name]! % 12 == 0 else { return }
        b.waitUntilCompleted()
        var raw = [UInt8](repeating: 0, count: t.width * t.height * 4)
        t.getBytes(&raw, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let p = CGDataProvider(data: Data(raw) as CFData),
              let img = CGImage(width: t.width, height: t.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: t.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(filePath: String(format: "%@/%@-%09d.png", dir, name, Int(now * 1000))))
    }
}
