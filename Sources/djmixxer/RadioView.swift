import DJKit
import SwiftUI

extension Radio.Kind {
    var symbol: String { switch self { case .own: "heart.fill"; case .remix: "waveform.badge.plus"; case .similar: "sparkles" } }
}

/// Раздел «Радио» из главного меню.
struct RadioView: View {
    let model: AppModel
    private var radio: RadioModel { model.radio }
    var body: some View {
        ScrollView { content }.easing()
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 26, weight: .semibold))
                    .frame(width: 60, height: 60).background(Circle().fill(Theme.tint(model.active).opacity(radio.on ? 0.45 : 0.16)))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Радио").font(.system(size: 20, weight: .bold))
                    Text(state).font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(2)
                }
                Spacer(minLength: 8)
                if radio.busy { ProgressView().controlSize(.small) }
                Button { radio.toggle() } label: { Text(radio.on ? "Выключить" : "Включить радио").font(.system(size: 13.5, weight: .semibold)).padding(.horizontal, 6) }
                    .buttonStyle(.glassProminent).tint(radio.on ? Color.white.opacity(0.18) : Theme.tint(model.active).opacity(0.8)).controlSize(.large)
            }
            HStack(spacing: 8) {
                ForEach(Radio.Kind.allCases, id: \.self) { k in
                    Toggle(isOn: Binding(get: { radio.kinds.contains(k) }, set: { radio.set(k, $0) })) { Label(k.title, systemImage: k.symbol) }
                        .toggleStyle(.button).buttonStyle(.glass).tint(radio.kinds.contains(k) ? Theme.tint(model.active) : nil)
                }
                Spacer(minLength: 8)
                Choice(width: 300) { close in
                    ChoiceRow(title: "Все мои песни", hint: "Лайки, плейлисты и файлы", icon: "music.note.house", on: radio.source == nil) { radio.use(nil); close() }
                    PlaylistChoice(list: model.knownPlaylists) { p in
                        ChoiceRow(title: p.title, icon: p.isLikes ? "heart.fill" : "music.note.list", on: radio.source?.id == p.id) { radio.use(p); close() }
                    }
                } label: { Label(radio.source?.title ?? "Все мои песни", systemImage: "music.note.list").lineLimit(1).frame(maxWidth: 190) }
                    .buttonStyle(.glass).help("По каким песням крутить радио")
            }
            if !radio.log.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Поставило радио").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim).padding(.bottom, 4)
                    ForEach(radio.log) { p in row(p) }
                }
            }
        }
        .padding(14)
    }

    private var state: String {
        if let n = radio.note { return n }
        guard radio.on else { return "Твои песни, ремиксы на них и похожие без остановки" }
        if radio.busy, radio.log.isEmpty { return "Собираю твои песни, несколько секунд" }
        let word = plural(radio.size, "твоей песне", "твоим песням", "твоим песням")
        return radio.size > 0 ? "Играет по \(radio.size) \(word), сводит автопилот" : "Играет, сводит автопилот"
    }

    private func row(_ p: Radio.Pick) -> some View {
        HStack(spacing: 10) {
            Cover(url: p.track.coverURL(100)).frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(p.track.fullTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text("\(p.track.artist) · \(p.why)").font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(spot(p.track)).font(.system(size: 11.5)).foregroundStyle(Theme.dim)
        }
        .frame(height: 42)
    }
    private func spot(_ t: Track) -> String {
        if model.current.track == t { return "играет" }
        if model.next.track == t { return "следующая" }
        return model.queue.contains(t) ? "в очереди" : ""
    }
}

/// Плейлисты в окошке выбора. Их бывает много, поэтому список листается и не выше трёхсот точек.
struct PlaylistChoice<Row: View>: View {
    let list: [Playlist]
    @ViewBuilder let row: (Playlist) -> Row
    var body: some View {
        ScrollView {
            Pile(count: list.count, spacing: 2) { ForEach(list) { row($0) } }
        }
        .frame(height: min(300, CGFloat(list.count) * 38))
    }
}
