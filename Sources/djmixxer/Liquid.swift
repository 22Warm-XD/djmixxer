import DJKit
import MetalKit
import SwiftUI

/// Капли с обложками, кольца из самой песни и жидкость между треками. Всё считает видеокарта одним проходом.
struct Drops: View {
    let model: AppModel
    /// Рисунок шире своего места, чтобы лучи и свет не упирались в невидимый край.
    static let spill: CGFloat = 120
    var body: some View {
        GeometryReader { geo in
            LiquidLayer(model: model)
                .frame(width: geo.size.width + Self.spill * 2, height: geo.size.height + Self.spill * 2)
                .offset(x: -Self.spill, y: -Self.spill)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct LiquidLayer: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> LiquidView { LiquidView(model) }
    func updateNSView(_ v: LiquidView, context: Context) {}
}

private struct Uniforms {
    var size = SIMD2<Float>(), scale: Float = 2, time: Float = 0
    var drop = (SIMD4<Float>(), SIMD4<Float>())     // x, y, радиус, видимость
    var color = (SIMD4<Float>(), SIMD4<Float>())    // цвет, громкость
    var misc = SIMD4<Float>()                       // сколько капель, сила слияния, секунд после вступления, ведущая
    var more = SIMD4<Float>()                       // есть обложка 0, есть обложка 1, размер, видимость жидкости
    var fx = (SIMD4<Float>(), SIMD4<Float>())       // эхо, фильтр, припев, поворот блика
    var ring = SIMD4<Float>()                       // сколько отсчитано, видимость кольца, где световой импульс, такт
}

final class LiquidView: MTKView, MTKViewDelegate {
    private unowned let model: AppModel
    private let motion = DropMotion()
    private var queue: MTLCommandQueue?
    private var pipe: MTLRenderPipelineState?
    private var covers: [MTLTexture?] = [nil, nil]
    /// Лента в последний миг перед вступлением: дальше она втягивается в новую обложку.
    private var tail: [SIMD4<Float>] = []
    private var drawn = 0.0, line = Line()
    /// То, что слышно, видно и на обложках: эхо, фильтр и припев. Каждое значение перетекает плавно.
    private var echo = [0.0, 0.0], muffle = [0.0, 0.0], hot = [0.0, 0.0], spin = [0.0, 0.0], hotSince = [-99.0, -99.0], ring = 0.0, full = 0.0
    static let melt = 2.8
    private var urls: [URL?] = [nil, nil]
    /// Цвет перетекает от прошлой песни к новой, а не щёлкает.
    private var tints = Paint.base.map(\.main)
    /// Проверочная копия рисует и тогда, когда окно закрыто другими.
    static let always = ProcessInfo.processInfo.environment["DJ_ROOT"] != nil
    private static let maxBlobs = 17, rays = 72

    init(_ model: AppModel) {
        self.model = model
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm
        clearColor = .init(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preferredFramesPerSecond = 60
        framebufferOnly = Film.dir == nil
        delegate = self
        guard let device else { return }
        queue = device.makeCommandQueue()
        do {
            let lib = try device.makeLibrary(source: Self.shader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "corner")
            d.fragmentFunction = lib.makeFunction(name: "liquid")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipe = try device.makeRenderPipelineState(descriptor: d)
        } catch { NSLog("капли не собрались: \(error)") }
    }
    required init(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func loadCover(_ i: Int) {
        let url = model.decks[i].track?.coverURL(400)
        guard urls[i] != url else { return }
        urls[i] = url
        covers[i] = nil
        guard let url, let device else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
            let t = try? await MTKTextureLoader(device: device).newTexture(data: data, options: [.SRGB: false, .generateMipmaps: true])
            if let self, self.urls[i] == url { self.covers[i] = t }
        }
    }

    private func tint(_ i: Int, _ dt: Double) -> SIMD3<Float> {
        Paint.shared.follow(i, model.decks[i].track)
        tints[i] += (Paint.shared.decks[i].main - tints[i]) * Float(min(1, dt * 5))
        return tints[i]
    }

    func draw(in view: MTKView) { timed("рисую Liquid") { paint() } }
    private func paint() {
        // Окно не видно: видеокарту не трогаем.
        guard Self.always || window?.occlusionState.contains(.visible) == true, let pipe, let queue else { return }
        let now = CACurrentMediaTime()
        // Музыка стоит, капли давно успокоились: десяти кадров в секунду хватает.
        if model.calm, !inLiveResize, now - drawn < 0.095 { return }
        guard line.free, let pass = line.wait({ currentRenderPassDescriptor }), let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let dt = min(0.05, now - drawn)
        drawn = now
        let p = motion.update(model, now: now)
        let spill = Drops.spill, box = CGSize(width: bounds.width - spill * 2, height: bounds.height - spill * 2)
        let big = min(box.height * 0.78, box.width * 0.40), lead = model.lead
        let since = model.leadSince > 0 ? now - model.leadSince : 99
        let burst = 1 + 1.1 * exp(-since * 2.6)

        var u = Uniforms()
        u.size = .init(Float(bounds.width), Float(bounds.height))
        u.scale = Float(drawableSize.width / max(1, bounds.width))
        u.time = Float(now.truncatingRemainder(dividingBy: 1000))
        var center = [SIMD2<Double>](), radius = [Double](), rays = [Float](repeating: 0, count: Self.rays * 2)
        for i in 0..<2 {
            loadCover(i)
            let r = max(1, big * p.size[i] * (1 + 0.05 * p.kick[i]) / 2)
            center.append(.init(bounds.width / 2 + p.x[i] * box.width, bounds.height / 2)); radius.append(r)
            let d = model.decks[i], loud = Double(d.clock.state.params.0)
            let v = SIMD4<Float>(Float(center[i].x), Float(center[i].y), Float(r), Float(p.show[i])), c = SIMD4<Float>(tint(i, dt), Float(loud))
            if i == 0 { u.drop.0 = v; u.color.0 = c } else { u.drop.1 = v; u.color.1 = c }
            let s = d.clock.state, a = s.playing ? d.prepared?.analysis : nil
            func glide(_ x: inout Double, _ to: Double, _ k: Double) { x = abs(to - x) < 0.002 ? to : x + (to - x) * min(1, dt * k) }
            let kind = a.flatMap { a in a.sections.first { $0.start <= d.clock.position && $0.end > d.clock.position } }?.kind.hot == true
            if kind, hot[i] < 0.05, now - hotSince[i] > 6 { hotSince[i] = now }
            glide(&echo[i], a == nil ? 0 : min(1, Double(s.params.5) * 1.6), 7)
            glide(&muffle[i], a == nil ? 0 : max(-1, min(1, Double(s.params.4))), 7)
            glide(&hot[i], kind ? loud : 0, 3)
            // Блик едет по стеклу, как по пластинке: оборот за восемь ударов, на паузе стоит.
            if let a { spin[i] = (spin[i] + dt * a.grid(at: d.clock.position).bpm * Double(s.params.7) / 60 / 8 * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi) }
            let e = SIMD4<Float>(Float(echo[i]), Float(muffle[i]), Float(hot[i]), Float(spin[i]))
            if i == 0 { u.fx.0 = e } else { u.fx.1 = e }
            guard let a else { continue }
            let lift = 1 + 0.22 * hot[i] + 0.9 * exp(-(now - hotSince[i]) * 2.2) * loud // припев начался: лучи выстреливают и дальше чуть длиннее
            let base = Int(d.clock.position * TrackAnalysis.waveRate), n = Self.rays
            for k in 0..<n {
                // Две половины зеркально: сверху «сейчас», вниз уходит прошлое.
                let back = k < n / 2 ? k : n - 1 - k, j = base - back * 2
                guard j >= 0, j < a.waveLow.count else { continue }
                let e = (Double(a.waveLow[j]) * 0.6 + Double(a.waveMid[j]) * 0.5 + Double(a.waveHigh[j]) * 0.3) / 255
                rays[i * n + k] = Float((2 + min(1, e * e) * r * 0.32 * loud * (1 - Double(back) / Double(n) * 0.9)) * (i == lead ? burst : 1) * lift)
            }
        }

        // Лента: крупные капли идут друг за другом по одной волне и сливаются. Мелких точек не бывает.
        var blobs = [SIMD4<Float>](repeating: .init(0, 0, 1, 0), count: Self.maxBlobs), count = 0
        let beat = max(p.kick[0], p.kick[1])
        if p.run > 0.02, lead == model.active, model.phase == 2 || since > Self.melt {
            let old = lead, new = 1 - lead, q = p.pull, n = 7
            for k in 0..<n {
                let s = p.flow - Double(k) / Double(n) * 0.98
                guard s > 0 else { continue } // эта капля ещё не вытекла
                let f = s.truncatingRemainder(dividingBy: 1), e = f * f * (3 - 2 * f)
                let a = center[old], b = center[new], from = a.x + (b.x - a.x) * 0.02, wave = sin(f * .pi)
                let x = from + (b.x - from) * e, y = a.y + sin(e * 2 * .pi + now * 0.8) * big * (0.13 - 0.07 * q) * wave
                let r = big * (0.10 + 0.06 * q + 0.02 * beat) * (0.72 + 0.5 * (1 - wave)) * p.run
                blobs[count] = .init(Float(x), Float(y), Float(r), Float(old == 0 ? e : 1 - e)); count += 1
            }
            tail = Array(blobs[..<count])
        } else if since < Self.melt {
            // Всплеск: новый трек выныривает, брызги разлетаются и падают обратно в него.
            // Потом желе оседает, стекает вниз и уходит под обложку раньше, чем капли исчезнут.
            func soft(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
            let t = since / Self.melt, out = soft(0, 0.13, t) * (1 - soft(0.13, 0.5, t)), sink = soft(0.3, 1, t), n = 7
            let pull = soft(0, 0.55, since), home = center[lead]
            if pull < 1 {
                for b in tail {
                    let x = Double(b.x) + (home.x - Double(b.x)) * pull, y = Double(b.y) + (home.y - Double(b.y)) * pull
                    blobs[count] = .init(Float(x), Float(y), b.z * Float(1 - 0.75 * pull), Float(lead)); count += 1
                }
            } else { tail = [] }
            for k in 0..<n {
                let seed = Double(k), ang = (seed + 0.42 * sin(seed * 7.3 + 1)) / Double(n) * 2 * .pi + t * 0.5
                let far = radius[lead] * (0.92 + (0.17 + 0.13 * sin(seed * 5.3)) * out - 0.42 * sink), r = big * (0.092 + 0.042 * sin(seed * 3.1)) * soft(0, 0.06, t) * (1 - 0.7 * sink)
                blobs[count] = .init(Float(center[lead].x + cos(ang) * far), Float(center[lead].y + sin(ang) * far * 0.95 + big * 0.10 * soft(0.15, 0.6, t) * (1 - sink)), Float(r), Float(lead)); count += 1
            }
        }
        // Кольцо вокруг новой песни заполняется ровно к её вступлению, а на вступлении разлетается.
        let old = model.decks[lead], counting = model.phase == 2 && lead == model.active
        if counting { full = p.pull }
        ring = counting ? min(1, ring + dt * 4) : since < 0.7 ? 1 - since / 0.7 : max(0, ring - dt * 4)
        var pulse = -1.0
        if p.run > 0.02, let g = old.prepared?.analysis.grid(at: old.clock.position) { let n = (old.clock.position - g.firstDownbeat) / g.beat; pulse = n - n.rounded(.down) }
        u.ring = .init(Float(full), Float(ring), Float(pulse), counting ? 0 : 1)

        u.misc = .init(Float(count), Float(2 + big * (0.17 + 0.14 * p.pull) * p.liquid), Float(since), Float(lead))
        u.more = .init(covers[0] == nil ? 0 : 1, covers[1] == nil ? 0 : 1, Float(big), Float(p.liquid))

        enc.setRenderPipelineState(pipe)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setFragmentBytes(rays, length: rays.count * 4, index: 1)
        enc.setFragmentBytes(blobs, length: blobs.count * 16, index: 2)
        for i in 0..<2 { enc.setFragmentTexture(covers[i], index: i) }
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        buffer.present(drawable)
        Film.time(buffer, "капли")
        buffer.commit()
        Film.shoot(drawable.texture, buffer, "drops", now)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct U { float2 size; float scale; float time; float4 drop[2]; float4 color[2]; float4 misc; float4 more; float4 fx[2]; float4 ring; };
    struct V { float4 pos [[position]]; float2 uv; };
    vertex V corner(uint i [[vertex_id]]) { float2 q = float2(i & 1, i >> 1); V o; o.pos = float4(q * 2 - 1, 0, 1); o.uv = float2(q.x, 1 - q.y); return o; }

    // Мягкое объединение: рядом стоящие капли тянутся друг к другу и сливаются.
    static float join(float a, float b, float k) { float h = max(k - abs(a - b), 0.0) / k; return min(a, b) - h * h * k * 0.25; }

    static float discs(float2 p, constant U &u) {
        float d = 1e4;
        for (int i = 0; i < 2; i++) if (u.drop[i].w > 0.02) d = join(d, length(p - u.drop[i].xy) - u.drop[i].z * smoothstep(0.0, 0.25, u.drop[i].w), u.misc.y);
        return d;
    }
    static float stream(float2 p, constant U &u, constant float4 *blob) {
        float d = 1e4;
        for (int i = 0; i < int(u.misc.x); i++) d = join(d, length(p - blob[i].xy) - blob[i].z, u.misc.y);
        return d;
    }
    static float field(float2 p, constant U &u, constant float4 *blob) { return join(discs(p, u), stream(p, u, blob), u.misc.y); }
    // Положить один слой на другой.
    static float4 over(float4 top, float4 low) { return top + low * (1 - top.a); }
    static float3 vivid(float3 c, float k) { float g = dot(c, float3(0.3, 0.59, 0.11)); return saturate(mix(float3(g), c, k)); }

    fragment float4 liquid(V in [[stage_in]], constant U &u [[buffer(0)]], constant float *rays [[buffer(1)]], constant float4 *blob [[buffer(2)]],
                           texture2d<float> art0 [[texture(0)]], texture2d<float> art1 [[texture(1)]]) {
        constexpr sampler smp(filter::linear, mip_filter::linear, address::mirrored_repeat);
        float2 p = in.uv * u.size;
        float big = u.more.z, since = u.misc.z;
        int lead = int(u.misc.w);
        float4 res = float4(0);

        // Свет в момент вступления: мягкое сияние цвета обложки, без жёстких кругов
        if (since < 1.5) {
            float e = 1 - pow(1 - since / 1.5, 3.0), r = length(p - u.drop[lead].xy);
            float rise = smoothstep(0.0, 0.12, since) * pow(1 - since / 1.5, 1.6);
            float a = saturate(exp(-max(r - u.drop[lead].z, 0.0) / (big * (0.14 + 0.34 * e))) * 0.75 * rise);
            res = float4(mix(vivid(u.color[lead].rgb, 1.6), float3(1), 0.18) * a, a);
        }

        // Эхо видно: от обложки одна за другой отходят мягкие тени её края
        for (int i = 0; i < 2; i++) {
            if (u.fx[i].x < 0.02 || u.drop[i].w < 0.02) continue;
            float r = length(p - u.drop[i].xy) - u.drop[i].z, a = 0;
            for (int k = 0; k < 3; k++) {
                float go = fract(u.time * 0.9 + k / 3.0), at = go * big * 0.34, w = big * (0.014 + 0.03 * go);
                a += exp(-pow((r - at) / w, 2.0)) * (1 - go) * smoothstep(0.0, 0.12, go);
            }
            a = saturate(a * 0.6 * u.fx[i].x * u.drop[i].w);
            res = over(float4(vivid(u.color[i].rgb, 1.4) * a, a), res);
        }

        float ribbon = u.misc.x > 0 ? stream(p, u, blob) : 1e4;
        // Кольца из самой песни. Там, где проходит жидкость, лучи расступаются.
        for (int i = 0; i < 2; i++) {
            float2 v = p - u.drop[i].xy; float r = u.drop[i].z, l = length(v);
            if (u.drop[i].w < 0.02 || r < 3 || l < r || l > r * 2.6) continue;
            float t = atan2(v.x, -v.y) / (2 * M_PI_F); t = t < 0 ? t + 1 : t;
            int k = min(71, int(t * 72)); float len = rays[i * 72 + k];
            if (len <= 0) continue;
            float g = (float(k) + 0.5) / 72 * 2 * M_PI_F; float2 dir = float2(sin(g), -cos(g));
            float along = dot(v, dir) - r - 5, side = dot(v, float2(-dir.y, dir.x));
            float d = length(float2(side, along - clamp(along, 0.0, len))) - max(0.7, r / big * 2.1);
            float a = saturate(0.5 - d * u.scale) * (0.35 + 0.6 * u.color[i].w) * u.drop[i].w * smoothstep(4.0, 22.0, ribbon);
            float3 tone = mix(u.color[i].rgb, float3(1), 0.45 * u.fx[i].z * saturate(along / max(len, 1.0))); // в припеве концы лучей светлеют
            res = over(float4(tone * a, a), res);
        }

        // Жидкое стекло: краски берутся с самих обложек, свет собирается по краю
        float d = field(p, u, blob);
        if (d < 40) {
            float w = saturate((p.x - u.drop[0].x) / max(u.drop[1].x - u.drop[0].x, 1.0));
            w = mix(float(lead), smoothstep(0.15, 0.85, w), u.misc.x > 0 && since < 3 ? 0.0 : smoothstep(3.0, 5.0, since));
            float2 g = float2(field(p + float2(1, 0), u, blob) - field(p - float2(1, 0), u, blob), field(p + float2(0, 1), u, blob) - field(p - float2(0, 1), u, blob));
            g = g / max(length(g), 1e-4);
            float deep = clamp(-d / (big * 0.095), 0.0, 1.0), lean = 1 - deep;
            float3 n = normalize(float3(g * lean, sqrt(max(0.015, 1 - lean * lean))));
            // Стекло преломляет обложку, из которой вытекло
            float2 q0 = (p - u.drop[0].xy) / (big * 1.25) + 0.5 - n.xy * 0.22 + float2(0, u.time * 0.03), q1 = (p - u.drop[1].xy) / (big * 1.25) + 0.5 - n.xy * 0.22 + float2(0, u.time * 0.03);
            float3 c0 = u.more.x > 0.5 ? art0.sample(smp, q0, level(4.2)).rgb : u.color[0].rgb, c1 = u.more.y > 0.5 ? art1.sample(smp, q1, level(4.2)).rgb : u.color[1].rgb;
            c0 = mix(vivid(c0, 1.9), vivid(u.color[0].rgb, 1.7), 0.35); c1 = mix(vivid(c1, 1.9), vivid(u.color[1].rgb, 1.7), 0.35);
            float3 col = mix(c0, c1, w); col = col / max(max(col.r, max(col.g, col.b)), 0.25) * 0.92;
            // На каждый удар по ленте пробегает свет, от старой песни к новой
            if (u.ring.z >= 0 && u.misc.x > 0 && u.ring.w < 0.5) {
                float way = saturate((p.x - u.drop[lead].x) / (u.drop[1 - lead].x - u.drop[lead].x + (lead == 0 ? 1e-3 : -1e-3)));
                float at = u.ring.z * 1.25 - 0.12;
                col = mix(col, float3(1), 0.55 * exp(-pow((way - at) / 0.13, 2.0)) * u.more.w);
            }
            float glow = exp(-max(d, 0.0) / 7.0) * 0.15 * u.more.w * (d > 0 ? 1.0 : 0.0);
            res = over(float4(mix(vivid(u.color[0].rgb, 1.5), vivid(u.color[1].rgb, 1.5), w) * glow, glow), res);
            float inside = saturate(0.5 - d * u.scale);
            if (inside > 0) {
                float edge = pow(1 - n.z, 2.2);
                // Переливы по самому краю, как у мыльного пузыря
                float3 film = 0.5 + 0.5 * cos(6.2832 * (edge * 0.9 + float3(0.0, 0.33, 0.67)) + dot(g, float2(1.4, 2.1)));
                float top = pow(max(dot(n.xy, normalize(float2(-0.35, -0.94))), 0.0), 3.0), low = pow(max(dot(n.xy, normalize(float2(0.35, 0.94))), 0.0), 2.0);
                float spark = pow(max(dot(reflect(-normalize(float3(-0.35, -0.8, 0.62)), n), float3(0, 0, 1)), 0.0), 70.0);
                float3 body = col * (0.34 + 0.30 * deep) + col * low * 0.75 + mix(col, film, 0.35) * edge * 0.75 + float3(1) * (top * 0.38 + spark * 0.9);
                float a = saturate(0.46 + edge * 0.5 + top * 0.3 + spark) * inside * max(u.drop[0].w, max(u.drop[1].w, u.more.w));
                res = over(float4(saturate(body) * a, a), res);
            }
        }

        // Обложки под выпуклым стеклом, ведущая сверху
        for (int o = 0; o < 2; o++) {
            int i = o == 0 ? 1 - lead : lead;
            float r = u.drop[i].z * 0.90; float2 v = (p - u.drop[i].xy) / max(r, 1.0); float l = length(v);
            float a = saturate(0.5 + (1 - l) * r * u.scale) * u.drop[i].w;
            if (a <= 0) continue;
            // Новый трек проступает из жидкости: сначала размытый и приближенный, потом собирается в резкость
            // Фильтр слышно и видно: «под водой» обложка мутнеет и колышется, «из телефона» теряет цвет
            float wet = saturate(-u.fx[i].y * 1.3), dry = saturate(u.fx[i].y * 1.3);
            float fog = max(i == lead ? pow(saturate(1 - since / 0.95), 2.0) : 0.0, wet * 0.6);
            float2 turn = float2(sin(v.y * 5 + u.time * 6), cos(v.x * 5 + u.time * 5)) * 0.10 * fog;
            float2 uv = (v + turn) * (1 - 0.10 * (1 - min(l * l, 1.0))) * (1 - 0.32 * fog) * 0.5 + 0.5;
            float lod = max(0.0, log2(400.0 / max(2 * r * u.scale, 1.0))) + fog * 5;
            float3 c = i == 0 ? art0.sample(smp, uv, level(lod)).rgb : art1.sample(smp, uv, level(lod)).rgb;
            float3 none = mix(u.color[i].rgb * 0.55, float3(0.13), saturate(uv.y * 0.9));
            c = (i == 0 ? u.more.x : u.more.y) > 0.5 ? c : none;
            c = mix(c, vivid(c, 1.5) * 1.25, fog);
            c = mix(c, float3(dot(c, float3(0.3, 0.59, 0.11))) * 0.9, dry * 0.8);
            float up = saturate(-v.y * 0.7 - v.x * 0.35), bend = smoothstep(0.55, 1.0, l);
            c += bend * up * 0.35;
            // Блик пластинки: две мягкие полосы света кружатся вместе с песней
            float shine = abs(dot(v / max(l, 1e-3), float2(cos(u.fx[i].w), sin(u.fx[i].w))));
            c += pow(shine, 28.0) * smoothstep(0.12, 0.75, l) * (0.10 + 0.10 * u.fx[i].z) * u.color[i].w;
            c *= 1 - bend * saturate(v.y * 0.6) * 0.35;
            res = over(float4(saturate(c) * a, a), res);
        }
        // Отсчёт: кольцо вокруг новой песни замыкается к её вступлению
        if (u.ring.y > 0.01) {
            bool done = u.ring.w > 0.5; int i = done ? lead : 1 - lead;
            float2 v = p - u.drop[i].xy; float out = done ? (1 - u.ring.y) * big * 0.30 : 0.0;
            float r = u.drop[i].z + 3.5 + out, wide = done ? 1.1 + 2.0 * (1 - u.ring.y) : 1.5, l = length(v);
            if (abs(l - r) < wide + 12) {
                float t = atan2(v.x, -v.y) / (2 * M_PI_F); t = t < 0 ? t + 1 : t;
                float on = done ? 1.0 : smoothstep(0.0, 0.004, u.ring.x - t), line = saturate(0.5 - (abs(l - r) - wide) * (done ? 0.4 : u.scale));
                float g = u.ring.x * 2 * M_PI_F; float head = done ? 0.0 : exp(-pow(length(v - float2(sin(g), -cos(g)) * r) / 4.0, 2.0)) * 0.8;
                float a = saturate(line * mix(0.16, 0.95, on) + head) * u.ring.y * (done ? 0.7 : 1.0);
                res = over(float4(mix(vivid(u.color[i].rgb, 1.3), float3(1), saturate(0.35 + head)) * a, a), res);
            }
        }
        // К краю холста всё сходит на нет, границы не видно
        float2 m = min(p, u.size - p);
        return res * smoothstep(0.0, 26.0, min(m.x, m.y));
    }
    """
}
