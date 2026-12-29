import ImageIO
import SwiftUI

/// Обложки, которые уже показывали. Раньше при прокрутке каждая строка заново грузила и распаковывала свою картинку,
/// теперь распаковка идёт один раз и в стороне от экрана, а дальше картинка берётся из памяти.
@MainActor enum Covers {
    private final class Box { let image: CGImage; init(_ i: CGImage) { image = i } }
    private static let kept: NSCache<NSURL, Box> = { let c = NSCache<NSURL, Box>(); c.totalCostLimit = 48 << 20; return c }()
    private static var coming: [URL: Task<CGImage?, Never>] = [:]

    static func ready(_ url: URL) -> CGImage? { kept.object(forKey: url as NSURL)?.image }

    /// Одну и ту же обложку, которую просят сразу несколько мест, качаем один раз.
    static func load(_ url: URL) async -> CGImage? {
        if let i = ready(url) { return i }
        if let t = coming[url] { return await t.value }
        let t = Task.detached(priority: .utility) { () -> CGImage? in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let s = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        coming[url] = t
        let i = await t.value
        coming[url] = nil
        if let i { kept.setObject(Box(i), forKey: url as NSURL, cost: i.bytesPerRow * i.height) }
        return i
    }
}

struct Cover: View {
    var url: URL?
    var tint: Color = Theme.graphite
    var body: some View { Picture(url: url, tint: tint).id(url) } // иначе на пустой деке остаётся старая обложка

    private struct Picture: View {
        let url: URL?
        let tint: Color
        @State private var image: CGImage?
        init(url: URL?, tint: Color) { self.url = url; self.tint = tint; _image = State(initialValue: url.flatMap(Covers.ready)) }
        var body: some View {
            ZStack {
                if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() } else {
                    LinearGradient(colors: [tint.opacity(0.55), Theme.graphite], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.title2).foregroundStyle(.white.opacity(0.45))
                }
            }
            .task {
                guard image == nil, let url, let i = await Covers.load(url), !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.25)) { image = i }
            }
        }
    }
}
