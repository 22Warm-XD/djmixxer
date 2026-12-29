import DJKit
import MetalKit
import SwiftUI

/// Фон окна: графит с оттенком трека и волна, которая на каждую долю расходится от обложки по всему экрану.
struct Backdrop: View {
    let model: AppModel
    var body: some View { BackLayer(model: model).ignoresSafeArea().accessibilityHidden(true) }
}

private struct BackLayer: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> BackView { BackView(model) }
    func updateNSView(_ v: BackView, context: Context) {}
}

private struct Scene {
    var size = SIMD4<Float>()                                  // ширина, высота, центр волны x и y
    var now = SIMD4<Float>(), next = SIMD4<Float>()            // цвет играющего и следующего, их доля
    var beat = SIMD4<Float>()                                  // сколько долей прошло, сила, первая доля такта, секунд с вступления
    var soft = SIMD4<Float>()                                  // второй цвет обложки, есть ли он
    var fresh = SIMD4<Float>()                                 // цвет нового трека, сколько сведения прошло
}

final class BackView: MTKView, MTKViewDelegate {
    private unowned let model: AppModel
    private var queue: MTLCommandQueue?
    private var pipe: MTLRenderPipelineState?
    private var tone = SIMD3<Float>(0.2, 0.2, 0.22), soft = SIMD3<Float>(0.2, 0.2, 0.22), near = SIMD3<Float>(0.2, 0.2, 0.22), power = Float(0), show = Float(0), side = Float(0.5), tide = Float(0)
    private var last = Scene(), drawn = 0.0, canvas = CGSize.zero

    init(_ model: AppModel) {
        self.model = model
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        colorPixelFormat = .bgra8Unorm
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        preferredFramesPerSecond = 30
        autoResizeDrawable = false // картинка мягкая, половины точек хватает
        framebufferOnly = Film.dir == nil
        delegate = self
        guard let device else { return }
        queue = device.makeCommandQueue()
        do {
            let lib = try device.makeLibrary(source: Self.shader, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "backCorner")
            d.fragmentFunction = lib.makeFunction(name: "back")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipe = try device.makeRenderPipelineState(descriptor: d)
        } catch { NSLog("фон не собрался: \(error)") }
    }
    required init(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); drawableSize = CGSize(width: max(1, bounds.width / 2), height: max(1, bounds.height / 2)) }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Главный цвет обложки. Пустая дека не красит ничего.
    private func color(_ d: DeckModel) -> SIMD3<Float> { d.track == nil ? .init(0.2, 0.2, 0.22) : Paint.shared.decks[d.index].main }

    func draw(in view: MTKView) { timed("рисую Backdrop") { paint() } }
    private func paint() {
        guard LiquidView.always || window?.occlusionState.contains(.visible) == true, let pipe, let queue else { return }
        let lead = model.decks[model.lead], other = model.decks[1 - model.lead]
        // Цвета перетекают плавно, что бы ни случилось с деками.
        func glide(_ x: inout Float, _ to: Float, _ k: Float) { x = abs(to - x) < 0.0004 ? to : x + (to - x) * k }
        let now = color(lead), then = color(other), pair = lead.track == nil ? now : Paint.shared.decks[lead.index].second
        for i in 0..<3 { glide(&tone[i], now[i], 0.07); glide(&near[i], then[i], 0.07); glide(&soft[i], pair[i], 0.05) }
        glide(&side, model.lead == 0 ? 0.445 : 0.555, 0.12)
        var s = Scene()
        s.size = .init(Float(bounds.width), Float(bounds.height), side, 0.38)
        s.now = .init(tone, 1); s.next = .init(near, 0.4)
        let state = lead.clock.state
        var want = Float(0)
        if state.playing, let a = lead.prepared?.analysis {
            let at = lead.clock.position, g = a.grid(at: at), n = (at - g.firstDownbeat) / g.beat
            s.beat.x = Float(n - n.rounded(.down))
            s.beat.z = Float(((Int(n.rounded(.down)) % 4) + 4) % 4)
            // Громкость места в песне: в припеве волна ярче, в тихом куплете почти не видна.
            let i = Int(at * TrackAnalysis.waveRate), range = max(0, i - 60)..<max(0, min(a.waveLow.count, i + 60))
            if !range.isEmpty, range.lowerBound < range.upperBound { want = Float(a.waveLow[range].reduce(0) { $0 + Int($1) }) / Float(range.count) / 255 * state.params.0 }
        }
        glide(&power, want, 0.12)
        s.beat.w = model.leadSince > 0 ? Float(min(9, CACurrentMediaTime() - model.leadSince)) : 9
        // Обычно волна еле заметна, а на смене трека разгорается и потом плавно гаснет.
        glide(&show, model.phase == 2 || s.beat.w < 3 ? 1 : 0, 0.05)
        s.beat.y = min(1, power * 1.9) * (0.16 + 0.84 * show)
        s.next.w = show
        let coming = model.phase == 2 && model.lead == model.active
        glide(&tide, coming ? Float(min(1, model.mixer.mix.elapsed / max(0.1, model.armed?.drop ?? 1))) : 0, coming ? 0.12 : 0.06)
        s.soft = .init(soft, 1)
        s.fresh = .init(now, tide)
        // Фон стоит: не трогаем экран, иначе система заново размывает всё стекло поверх него. Раз в секунду на всякий случай обновляем.
        let time = CACurrentMediaTime()
        if time - drawn < 1, drawableSize == canvas, withUnsafeBytes(of: &s, { a in withUnsafeBytes(of: &last) { memcmp(a.baseAddress!, $0.baseAddress!, a.count) == 0 } }) { return }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = queue.makeCommandBuffer(), let enc = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        last = s; drawn = time; canvas = drawableSize
        enc.setRenderPipelineState(pipe)
        enc.setFragmentBytes(&s, length: MemoryLayout<Scene>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        buffer.present(drawable)
        Film.time(buffer, "фон")
        buffer.commit()
        Film.shoot(drawable.texture, buffer, "back", time)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct S { float4 size, now, next, beat, soft, fresh; };
    struct V { float4 pos [[position]]; float2 uv; };
    vertex V backCorner(uint i [[vertex_id]]) { float2 q = float2(i & 1, i >> 1); V o; o.pos = float4(q * 2 - 1, 0, 1); o.uv = float2(q.x, 1 - q.y); return o; }
    fragment float4 back(V in [[stage_in]], constant S &s [[buffer(0)]]) {
        float2 uv = in.uv; float wide = s.size.x / s.size.y;
        float3 graphite = float3(0.173, 0.176, 0.192), ink = float3(0.066, 0.068, 0.078);
        // Окно в цветах обложки: сверху главный, снизу второй. Всё приглушено, чтобы текст читался.
        float low = smoothstep(0.0, 0.95, uv.y), lead = mix(uv.x, 1 - uv.x, smoothstep(0.445, 0.555, s.size.z));
        float3 c = mix(mix(graphite, s.now.rgb, 0.20 + 0.06 * s.next.w - 0.08 * lead), mix(ink, s.soft.rgb, 0.10), low);
        c = mix(c, s.soft.rgb, 0.12 * smoothstep(0.35, 1.0, lead) * smoothstep(0.25, 1.0, uv.y));
        float far = lead;
        c = mix(c, s.next.rgb, 0.06 * smoothstep(0.5, 1.0, far) * (1 - uv.y));
        // Идёт сведение: цвет новой песни наплывает с её стороны, край чуть колышется
        float shore = 1.02 - 0.62 * s.fresh.w + 0.03 * sin(uv.y * 7.0 + s.fresh.w * 9.0);
        c = mix(c, s.next.rgb, 0.24 * s.fresh.w * smoothstep(shore, shore + 0.45, far) * (1 - 0.6 * uv.y));
        float r = length(float2((uv.x - s.size.z) * wide, uv.y - s.size.w));
        float3 lit = mix(s.now.rgb, float3(1), 0.12);
        // Две последние доли: первая доля такта ярче остальных
        float light = 0;
        for (int k = 0; k < 2; k++) {
            float age = s.beat.x + k, idx = fmod(s.beat.z - k + 4, 4.0), edge = age * 0.62, w = 0.075 + 0.09 * age;
            float ring = exp(-pow((r - edge) / w, 2.0)), fade = pow(saturate(1 - age / 2), 1.5);
            light += ring * fade * (idx < 0.5 ? 0.62 : 0.36);
        }
        light += exp(-r * 3.2) * pow(1 - s.beat.x, 2.5) * 0.22;
        c += lit * light * s.beat.y;
        // Новый трек вступил: одна большая волна его цвета через всё окно
        if (s.beat.w < 1.7) {
            float t = s.beat.w / 1.7, e = 1 - pow(1 - t, 2.4);
            c += mix(s.fresh.rgb, float3(1), 0.15) * exp(-pow((r - e * 1.35) / (0.12 + 0.20 * e), 2.0)) * 0.44 * pow(1 - t, 1.3);
        }
        // Чуть шума, чтобы на плавных переходах не было полос
        c += (fract(sin(dot(in.pos.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;
        return float4(saturate(c), 1);
    }
    """
}
