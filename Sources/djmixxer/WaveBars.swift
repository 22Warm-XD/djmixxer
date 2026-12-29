import DJKit
import MetalKit
import SwiftUI

/// Сами волны, доли и игла. Тысячи полосок рисует видеокарта одной командой, поэтому Мак не тормозит под бит.
struct WaveBars: NSViewRepresentable {
    let model: AppModel
    let zoom: CGFloat
    func makeNSView(context: Context) -> BarsView { BarsView(model, zoom) }
    func updateNSView(_ v: BarsView, context: Context) { if v.zoom != Double(zoom) { v.zoom = Double(zoom); model.stirred = CACurrentMediaTime() } }
}

/// Прямоугольник со скруглением и плавным цветом слева направо.
private struct Box { var rect: SIMD4<Float>, left: SIMD4<Float>, right: SIMD4<Float>, round: SIMD4<Float> }

final class BarsView: MTKView, MTKViewDelegate {
    private unowned let model: AppModel
    var zoom: Double
    private var queue: MTLCommandQueue?
    private var pipe: MTLRenderPipelineState?
    /// Время последних кадров, для проверок плавности.
    static var frames: [Double] = []
    /// Цвет волн перетекает за обложкой, а подписи сразу берут новый.
    private var tints = Paint.base.map(\.main), aims = Paint.base.map(\.main), ns = Paint.base.map { BarsView.ink($0.main) }
    private static func ink(_ c: SIMD3<Float>) -> NSColor { NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) }

    /// Подпись рисуется один раз, дальше слой просто переезжает.
    private final class Tag {
        let plate = CALayer(), words = CALayer()
        var look = "", width = 0.0, seen = 0
        init(_ scale: CGFloat) { plate.addSublayer(words); words.contentsScale = scale; plate.masksToBounds = true }
    }
    private var spare: [Box] = [], shown: [Box] = [], looked = 0.0, drawn = 0.0, canvas = CGSize.zero
    private let shelf = CALayer()
    private var tags: [String: Tag] = [:], turn = 0

    private func tag(_ key: String, _ text: String, _ x: Double, _ y: Double, room: Double = 400, size: Double, bold: Bool, ink: NSColor, plate: NSColor, height: Double, pad: Double, round: Double) -> Double {
        let scale = window?.backingScaleFactor ?? 2
        let t = tags[key] ?? { let t = Tag(scale); tags[key] = t; shelf.addSublayer(t.plate); return t }()
        t.seen = turn
        let look = "\(text)|\(bold)|\(ink.hash)|\(plate.hash)|\(Int(room / 6))"
        if t.look != look {
            t.look = look
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .medium)
            let tail = NSMutableParagraphStyle(); tail.lineBreakMode = .byTruncatingTail
            let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: tail])
            t.width = min(room, ceil(line.size().width) + 1)
            let tall = ceil(font.ascender - font.descender), box = CGSize(width: max(1, t.width), height: tall)
            let picture = NSImage(size: box, flipped: false) { r in
                line.draw(with: CGRect(x: 0, y: -font.descender, width: r.width, height: r.height), options: [.truncatesLastVisibleLine])
                return true
            }
            t.words.contents = picture.layerContents(forContentsScale: scale)
            t.words.frame = CGRect(x: pad, y: (height - tall) / 2, width: box.width, height: tall)
            t.plate.backgroundColor = plate.cgColor
            t.plate.cornerRadius = round
        }
        t.plate.isHidden = false
        t.plate.frame = CGRect(x: (x * scale).rounded() / scale, y: y, width: t.width + pad * 2, height: height)
        return t.width + pad * 2
    }

    private func labels(_ d: DeckModel, _ r: CGRect, _ x: (Double) -> Double, _ pos: Double, _ from: Double, _ to: Double) {
        guard let p = d.prepared else { return }
        let i = d.index, isNext = i != model.active, tint = ns[i], id = "\(i) \(p.track.id) "
        let mark = isNext ? model.plan.map { model.waiting(d) ? model.point(d) : $0.arrive } : model.leaveAt
        // Запеть песня может раньше, чем станет главной: горит та строчка, с которой её услышат.
        let sing = isNext ? model.plan.map { $0.enters - $0.arrive } ?? 0 : 0
        // Слова под волной: видно, на чём один уйдёт и на чём вступит другой
        if let l = p.sheet, l.synced {
            let hushed = model.hushed(d), picked = isNext ? d.line : d.last, row = picked.flatMap { l.row($0) }
            if near[i].0 != mark || near[i].1 != p.track.id { near[i] = (mark, p.track.id, mark.map { l.near($0 + sing, start: isNext) }) }
            var used = -Double.infinity
            for (k, line) in l.lines.enumerated() where line.time < to && (line.time > from - 8 || line.silent) {
                let next = k + 1 < l.lines.count ? l.lines[k + 1].time : line.time + 6
                guard next > from, !line.silent || next - line.time >= 4 else { continue }
                // Мелодия длинная: подпись держится на экране, пока она играет.
                let left = max(used, x(line.time), line.silent ? r.minX + 14 : -.infinity), room = x(next) - left - 10
                guard room > 24, left + room > 0 else { continue }
                let hot = row.map { $0 == k } ?? mark.map { line.text == near[i].2 && abs(line.time - $0 - sing) < 14 } ?? false
                // Голос этой песни сейчас убран: её слова не звучат, и гореть им незачем.
                let mute = hushed && !hot && (!isNext || line.time < (mark ?? 0) - 0.8), sung = !mute && line.time <= pos && next > pos
                let ink = hot ? Self.dark : mute ? Self.gone : line.hook ? tint : line.time < pos && !sung ? Self.gone : Self.lit
                used = left + 3 + tag(id + "\(k)", line.silent ? "♪ мелодия без слов" : line.text, left, r.maxY - 20, room: room,
                                      size: 12.5, bold: hot || sung, ink: ink, plate: hot ? tint : Self.shade, height: 17, pad: 5, round: 6)
            }
        }
        let replacing = model.current.replacing
        let reverse = replacing && model.style == .over
        let ahead = replacing ? (reverse ? "новый голос" : "её бит") : !model.decided ? "вступает" : model.plan?.style == .voice ? "её бит" : "выходит вперёд"
        let outgoing = replacing ? (model.plan == nil ? "выбрано" : reverse ? "новый бит" : "смена голоса") : "‹ уходит ›"
        if let mark, mark > from - 1, mark < to { _ = tag(id + "флаг", isNext ? ahead : d.quitDrag != nil ? "уйдёт в " + clockText(mark) : outgoing, x(mark) + 3, r.minY + 4, size: 11, bold: true, ink: Self.dark, plate: tint, height: 18, pad: 6, round: 9) }
        // До места ещё далеко, на экран оно не влезает: отсчёт стоит у правого края и потом сменяется самой меткой.
        var edge = Double.infinity
        if let mark, !isNext, mark >= to {
            let key = id + "скоро", left = clockText(model.wait(mark).rounded(.up))
            let wide = (tags[key]?.width ?? 116) + 16
            edge = r.maxX - wide - 12
            let change = replacing ? (model.plan == nil ? "выбрано " + clockText(mark) : (reverse ? "новый бит через " : "смена голоса через ") + left) : (model.leaving ? "уходит через " : "лучше уйти через ") + left
            _ = tag(key, (d.quitDrag != nil ? "уйдёт в " + clockText(mark) : change) + " ›", edge, r.minY + 4, size: 11, bold: true, ink: Self.dark, plate: tint, height: 18, pad: 8, round: 9)
        }
        if isNext, let plan = model.plan, plan.replacesLine, plan.style == .voice, plan.enters >= from, plan.enters < to {
            _ = tag(id + "голос", "новый голос", x(plan.enters) + 3, r.minY + 4, size: 11, bold: true, ink: Self.dark, plate: tint, height: 18, pad: 6, round: 9)
        }
        if let plan = model.plan, isNext, model.decided {
            // Отсюда новая песня зазвучит, а вперёд выйдет дальше, туда идёт отсчёт.
            if !plan.replacesLine, model.waiting(d), plan.entry < to, x(plan.arrive) - x(plan.entry) > 120 {
                _ = tag(id + "старт", "начнёт играть", x(plan.entry) + 3, r.minY + 4, size: 11, bold: true, ink: Self.dark, plate: tint, height: 18, pad: 6, round: 9)
            }
            if plan.arrive >= to {
                let key = id + "вперёд", left = plan.drop + (model.phase == 2 ? -model.mixer.mix.elapsed : model.wait(plan.exit))
                edge = r.maxX - (tags[key]?.width ?? 150) - 28
                _ = tag(key, ahead + " через " + clockText(max(0, left).rounded(.up)) + " ›", edge, r.minY + 4, size: 11, bold: true, ink: Self.dark, plate: tint, height: 18, pad: 6, round: 9)
            }
        }
        for (k, s) in p.analysis.sections.enumerated() where s.end > from && s.start < to {
            let px = max(r.minX + 14, x(s.start) + 5)
            guard x(s.end) - px > 70 else { continue }
            if px > edge - 90 { continue }
            if let mark, abs(x(mark) - px) < 90 { continue }
            if isNext, let plan = model.plan, plan.replacesLine, abs(x(plan.enters) - px) < 120 { continue }
            if isNext, model.decided, model.waiting(d), let plan = model.plan, abs(x(plan.entry) - px) < 110 { continue }
            _ = tag(id + "часть\(k)", s.kind.title, px - 6, r.minY + 4, size: 11, bold: true, ink: s.kind.hot ? tint : Self.lit, plate: Self.shade, height: 18, pad: 6, round: 9)
        }
    }
    /// Удар баса, рост волны вслед за громкостью и её яркость. Всё меняется плавно, даже когда громкость прыгает.
    /// 1 = голос песни звучит, 0 = убран на время сведения. Меняется плавно, вместе с ним гаснут и загораются спетые места.
    private var voiced = [1.0, 1.0]
    private var kick = [0.0, 0.0], tall = [1.0, 1.0], bright = [0.75, 0.75], since = 99.0
    private var line = Line()
    private var near: [(Double?, String, String?)] = [(nil, "", nil), (nil, "", nil)]
    private static let dark = NSColor(white: 0.07, alpha: 1), lit = NSColor(white: 1, alpha: 0.9), gone = NSColor(white: 1, alpha: 0.45), shade = NSColor(white: 0, alpha: 0.5)

    init(_ model: AppModel, _ zoom: CGFloat) {
        self.model = model; self.zoom = Double(zoom)
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm
        clearColor = .init(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preferredFramesPerSecond = 60
        framebufferOnly = Film.dir == nil
        delegate = self
        shelf.isGeometryFlipped = true
        layer?.addSublayer(shelf)
        guard let device else { return }
        queue = device.makeCommandQueue()
        do {
            let lib = try device.makeLibrary(source: Self.shader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "boxCorner")
            d.fragmentFunction = lib.makeFunction(name: "boxFill")
            let c = d.colorAttachments[0]!
            c.pixelFormat = colorPixelFormat
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipe = try device.makeRenderPipelineState(descriptor: d)
        } catch { NSLog("волна не собралась: \(error)") }
    }
    required init(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) { timed("рисую WaveBars") { paint() } }
    private func paint() {
        guard LiquidView.always || window?.occlusionState.contains(.visible) == true, let pipe, let queue, let device else { return }
        let now = CACurrentMediaTime(), calm = model.calm && !inLiveResize
        if calm, now - looked < 0.095 { return }
        let dt = min(0.05, now - looked)
        looked = now
        since = model.leadSince > 0 ? now - model.leadSince : 99
        for d in model.decks {
            let aim = Paint.shared.decks[d.index].main
            if aims[d.index] != aim { aims[d.index] = aim; ns[d.index] = Self.ink(aim) }
            if tints[d.index] != aim { let gap = aim - tints[d.index]; tints[d.index] = (gap * gap).sum() < 1e-5 ? aim : tints[d.index] + gap * Float(min(1, dt * 5)) }
            let s = d.clock.state, i = d.index, waits = i != model.active && model.phase != 2, loud = Double(s.params.0)
            let b = s.playing ? min(1, Double(s.bass) * 4.5) : 0
            kick[i] = b > kick[i] ? b : kick[i] < 0.004 ? 0 : kick[i] + (b - kick[i]) * min(1, dt * 9)
            func glide(_ x: inout Double, _ to: Double) { x = abs(to - x) < 0.002 ? to : x + (to - x) * min(1, dt * 11) }
            // Сводят: уходящая волна оседает, новая вырастает, ровно как их слышно.
            glide(&tall[i], waits ? 1 : 0.5 + 0.5 * min(1, loud))
            glide(&bright[i], waits ? 0.75 : 0.25 + 0.75 * loud)
            glide(&voiced[i], model.hushed(d) ? 0 : 1)
        }
        if LiquidView.always { Self.frames.append(CACurrentMediaTime()); if Self.frames.count > 300 { Self.frames.removeFirst(100) } }
        var out = spare // память прошлых кадров, чтобы не просить новую шестьдесят раз в секунду
        spare = []
        out.removeAll(keepingCapacity: true)
        out.reserveCapacity(4000)
        let h = bounds.height / 2
        turn += 1
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shelf.frame = bounds
        for d in model.decks { d.clock.update(); add(&out, d, CGRect(x: 0, y: CGFloat(d.index) * h, width: bounds.width, height: h)) }
        for (k, t) in tags where t.seen != turn { t.plate.isHidden = true; if turn - t.seen > 600 { t.plate.removeFromSuperlayer(); tags[k] = nil } }
        CATransaction.commit()
        // Игла только там, где есть волна: иначе она перечёркивает надпись на пустой половине.
        let live = model.decks.filter { $0.prepared != nil }.map(\.index)
        if let a = live.min(), let b = live.max() {
            // На каждый удар игла коротко светится цветом того, кто играет.
            let glow = max(kick[0], kick[1]) * 0.34 + (since < 1 ? 0.5 * (1 - since) : 0), c = tints[model.lead], top = Double(a) * h + 6, tail = Double(b - a + 1) * h - 12
            if glow > 0.01 {
                box(&out, bounds.width / 2 - 34, top, 34, tail, c, 0, glow)
                box(&out, bounds.width / 2, top, 34, tail, c, glow, 0)
            }
            box(&out, bounds.width / 2 - 1, Double(a) * h + 6, 2, Double(b - a + 1) * h - 12, .init(1, 1, 1), 1, round: 1) }
        defer { spare = shown; shown = out }
        // Всё стоит и картинка та же самая: экран не трогаем. Раз в секунду на всякий случай обновляем.
        if calm, now - drawn < 1, drawableSize == canvas, out.count == shown.count, out.withUnsafeBytes({ a in shown.withUnsafeBytes { b in a.count == 0 || memcmp(a.baseAddress!, b.baseAddress!, a.count) == 0 } }) { return }
        guard line.free else { drawn = 0; return } // пропущенное дорисуем на следующем шаге, даже если музыка стоит
        guard let pass = line.wait({ currentRenderPassDescriptor }), let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        drawn = now; canvas = drawableSize
        if !out.isEmpty, let data = device.makeBuffer(bytes: out, length: out.count * MemoryLayout<Box>.stride, options: .storageModeShared) {
            var size = SIMD4<Float>(Float(bounds.width), Float(bounds.height), Float(drawableSize.width / max(1, bounds.width)), 0)
            enc.setRenderPipelineState(pipe)
            enc.setVertexBuffer(data, offset: 0, index: 0)
            enc.setVertexBytes(&size, length: 16, index: 1)
            enc.setFragmentBytes(&size, length: 16, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: out.count)
        }
        enc.endEncoding()
        buffer.present(drawable)
        Film.time(buffer, "волна")
        buffer.commit()
        Film.shoot(drawable.texture, buffer, "wave", now)
    }

    private func box(_ out: inout [Box], _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ c: SIMD3<Float>, _ a: Double, _ b: Double? = nil, round: Double = 0) {
        out.append(Box(rect: .init(Float(x), Float(y), Float(w), Float(h)), left: .init(c, Float(a)), right: .init(c, Float(b ?? a)), round: .init(Float(round), 0, 0, 0)))
    }

    private func add(_ out: inout [Box], _ d: DeckModel, _ r: CGRect) {
        guard let a = d.prepared?.analysis else { return }
        let mid = r.midY - 8, tint = tints[d.index], white = SIMD3<Float>(1, 1, 1), plan = model.plan
        let isNext = d.index != model.active, state = d.clock.state
        let tempo = isNext && model.phase != 2 ? (plan?.tempo ?? 1) : Double(state.params.7)
        let pos = model.shown(d), center = r.midX, pps = zoom / max(0.05, tempo)
        func x(_ t: Double) -> Double { center + (t - pos) * pps }
        let from = pos - center / pps, to = pos + center / pps, half = r.height / 2 - 15

        // Зона перехода
        if let plan {
            let moved = isNext && model.waiting(d) ? model.point(d) - plan.arrive : 0
            let start = isNext ? plan.entry - plan.entryDelay * tempo + moved : plan.exit
            box(&out, x(start), r.minY + 3, plan.length * tempo * pps, r.height - 6, tint, isNext ? 0.02 : 0.20, isNext ? 0.20 : 0.02, round: 10)
        }
        // Такты и доли
        for g in a.grids where g.end > from && g.start < to {
            var k = Int(((max(from, g.start - 0.05) - g.firstDownbeat) / g.beat).rounded(.up))
            while true {
                let t = g.firstDownbeat + Double(k) * g.beat
                if t > min(to, g.end) { break }
                if k % 4 == 0 { box(&out, x(t) - 0.5, r.minY + 6, 1, r.height - 12, white, 0.20) } else { box(&out, x(t) - 0.5, mid - half * 0.35, 1, half * 0.7, white, 0.08) }
                k += 1
            }
        }
        // Волна: бас цветом деки, середина светлее, верх почти белый
        let rate = TrackAnalysis.waveRate, step = max(1, Int((2.6 / pps * rate).rounded(.up)))
        let first = max(0, Int(from * rate) / step), last = min(a.waveLow.count, Int(to * rate) + step) / step
        guard last > first else { return }
        let w = max(1.4, Double(step) / rate * pps - 0.9), n = a.waveLow.count
        let strength = bright[d.index], high_ = tall[d.index], hit = kick[d.index] * 0.18, wave = since < 1.6, front = since * 950, fade = max(0, 1 - since / 1.6)
        let light = tint + (white - tint) * 0.45
        // Поют: цвет горит в полную силу, под ним мягкая подложка. Только музыка: полоски те же, бит виден, но они спокойные и сероватые.
        let places = d.prepared?.singing ?? [], known = !places.isEmpty, open = voiced[d.index]
        // Голос новой песни откроется позже: дальше этого места её слова уже зазвучат, и гореть им можно.
        let opens = isNext ? (plan.map { model.waiting(d) ? model.point(d) : $0.enters } ?? 0) - 0.8 : .infinity
        let grey = SIMD3<Float>(repeating: (tint.x + tint.y + tint.z) / 3), dull = tint + (grey - tint) * 0.55, pale = dull + (white - dull) * 0.25
        let vivid = tint + (white - tint) * 0.12, core = tint + (white - tint) * 0.72
        if known {
            for p in places where p.upperBound > from && p.lowerBound < to {
                let on = p.lowerBound >= opens ? 1 : open, a = x(max(from, p.lowerBound)), b = x(min(to, p.upperBound))
                if on > 0.02 { box(&out, a - 3, mid - half * 0.98, b - a + 6, half * 1.96, tint, 0.13 * on * strength, round: 7) }
            }
        }
        var seat = 0
        places.withUnsafeBufferPointer { sung in a.waveLow.withUnsafeBufferPointer { low in a.waveMid.withUnsafeBufferPointer { middle in a.waveHigh.withUnsafeBufferPointer { high in
            for b in first..<last {
                let i = b * step
                var lo: UInt8 = 0, mi: UInt8 = 0, hi: UInt8 = 0
                for j in i..<min(i + step, n) { lo = max(lo, low[j]); mi = max(mi, middle[j]); hi = max(hi, high[j]) }
                let px = x(Double(i) / rate), gone = px < center
                // У иглы полоски подпрыгивают на удар. Спетое не гаснет сразу, а остывает.
                let away = abs(px + w / 2 - center), warm = gone ? 0.42 + 0.58 * exp(-away / 46) : 1
                var up = high_, shine = Float(0)
                if away < 70 { up *= 1 + hit * exp(-away * away / 900) }
                if wave { let k = (away - front) / 70; if abs(k) < 3 { let g = exp(-k * k) * fade; up *= 1 + 0.16 * g; shine = Float(0.75 * g) } }
                let hl = Double(lo) / 255 * half * up, hm = Double(mi) / 255 * half * 0.68 * up, hh = Double(hi) / 255 * half * 0.34 * up
                let glow = shine > 0.01 ? strength + (1 - strength) * Double(shine) : strength
                var one = tint, two = light, three = white, force = 1.0
                if known {
                    let t = (Double(i) + Double(step) / 2) / rate, v = Singing.level(t, sung, &seat) * (t >= opens ? 1 : open), f = Float(v)
                    one = dull + (vivid - dull) * f; two = pale + (core - pale) * f; three = pale + (white - pale) * f; force = 0.5 + 0.5 * v
                }
                if shine > 0.01 { one += (white - one) * shine; two += (white - two) * shine }
                box(&out, px, mid - hl, w, max(1, hl * 2), one, 0.95 * warm * glow * force, round: 1)
                box(&out, px, mid - hm, w, max(1, hm * 2), two, 0.85 * warm * glow * force, round: 1)
                box(&out, px, mid - hh, w, max(1, hh * 2), three, 0.85 * warm * glow * force, round: 1)
            }
        } } } }
        // Метка, где один уходит и второй вступает
        if let at = isNext ? plan.map({ model.waiting(d) ? model.point(d) : $0.arrive }) : model.leaveAt {
            let mark = x(at)
            if mark > r.minX, mark < r.maxX { for k in 0..<Int((r.height - 8) / 7) { box(&out, mark - 1, r.minY + 4 + Double(k) * 7, 2, 4, tint, 1) } }
        }
        if isNext, let plan, plan.replacesLine, plan.style == .voice, plan.enters > from, plan.enters < to {
            box(&out, x(plan.enters) - 1, r.minY + 4, 2, r.height - 8, tint, 0.9)
        }
        labels(d, r, x, pos, from, to)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Box { float4 rect, left, right, round; };
    struct V { float4 pos [[position]]; float2 at; float2 half_; float4 color; float r [[flat]]; };
    vertex V boxCorner(uint v [[vertex_id]], uint i [[instance_id]], const device Box *b [[buffer(0)]], constant float4 &size [[buffer(1)]]) {
        float2 q = float2(v & 1, v >> 1); Box x = b[i]; V o;
        float2 half_ = x.rect.zw * 0.5, p = (q * 2 - 1) * (half_ + 0.5);
        float2 s = (x.rect.xy + half_ + p) / size.xy;
        o.pos = float4(s.x * 2 - 1, 1 - s.y * 2, 0, 1);
        o.at = p; o.half_ = half_; o.color = mix(x.left, x.right, q.x); o.r = min(x.round.x, min(half_.x, half_.y));
        return o;
    }
    fragment float4 boxFill(V in [[stage_in]], constant float4 &size [[buffer(1)]]) {
        float2 d = abs(in.at) - in.half_ + in.r;
        float a = saturate(0.5 - (length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - in.r) * size.z) * in.color.a;
        return float4(in.color.rgb * a, a);
    }
    """
}
