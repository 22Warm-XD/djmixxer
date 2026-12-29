import DJKit
import SwiftUI

extension AppModel {
    func togglePin(_ p: Playlist) {
        if pins.has(p) { pins.remove(p); message = "Откреплён: \(p.title)" } else {
            pins.add(p)
            message = "Закреплён слева внизу: \(p.title)"
            // Список песен сразу кладём на диск, чтобы плейлист открылся и без интернета.
            let uid = reader(p), store = store
            Task.detached(priority: .utility) { if let t = try? await Yandex.shared.tracks(in: p, as: uid), !t.isEmpty { store.save(t, Pins.file(p)) } }
        }
        store.save(pins, "pins")
    }

    /// Чьим входом открывать плейлист. Закреплённый плейлист друга открывается, даже когда выбран твой аккаунт.
    func reader(_ p: Playlist) -> String? { accounts.contains { $0.id == p.owner } ? p.owner : accountID }

    /// Все плейлисты, которые программа знает: свои и закреплённые.
    var knownPlaylists: [Playlist] { playlists + pins.list.filter { p in !playlists.contains { $0.id == p.id } } }

    /// Название для боковой панели. «Мне нравится» есть у каждого аккаунта, поэтому чужое подписываем.
    func label(_ p: Playlist) -> String {
        p.isLikes && p.owner != accountID ? "\(p.title): \(accounts.first { $0.id == p.owner }?.name ?? "другой аккаунт")" : p.title
    }
    func showing(_ p: Playlist) -> Bool { if case .playlist(let q) = shelf { q.id == p.id } else { false } }
}

/// Строчка боковой панели. У плейлистов под курсором появляется булавка.
struct SideRow: View {
    let title: String
    let icon: String
    let on: Bool
    var pinned: Bool?
    var pin: () -> Void = {}
    let act: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 0) {
            Button(action: act) {
                HStack(spacing: 7) { Image(systemName: icon).frame(width: 18).accessibilityHidden(true); Text(title) }.font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(on ? Theme.text : Theme.text.opacity(0.8))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8).padding(.trailing, pinned != nil && hover ? 0 : 8).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(.tap)
            if let pinned, hover {
                Button(action: pin) { Image(systemName: pinned ? "pin.slash.fill" : "pin.fill").font(.system(size: 11)).frame(width: 28, height: 32).contentShape(Rectangle()) }
                    .buttonStyle(.tap).foregroundStyle(Theme.dim).help(pinned ? "Открепить" : "Закрепить слева внизу").accessibilityLabel(pinned ? "Открепить \(title)" : "Закрепить \(title)")
            }
        }
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(on ? 0.12 : hover && pinned != nil ? 0.06 : 0)))
        .hovering($hover).help(title)
        .accessibilityAction(named: pinned == true ? "Открепить" : "Закрепить") { if pinned != nil { pin() } }
    }
}

/// Закреплённые плейлисты в левом нижнем углу. Стоят на месте, пока остальное над ними листается.
struct PinBoard: View {
    let model: AppModel
    /// Не выше этого: на маленьком окне остальной панели тоже нужно место.
    let limit: CGFloat
    private static let head: CGFloat = 34, step: CGFloat = 34
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
            HStack(spacing: 0) {
                Text("Закреплённые").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim).padding(.leading, 16)
                Spacer(minLength: 4)
                Choice(width: 290) { close in chooser(close) } label: { Image(systemName: "plus").font(.system(size: 12, weight: .medium)).frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .buttonStyle(.tap).foregroundStyle(Theme.dim).help("Закрепить плейлист").accessibilityLabel("Закрепить плейлист").padding(.trailing, 8)
            }.frame(height: Self.head - 1)
            if !model.pins.list.isEmpty {
                ScrollView {
                    Pile(count: model.pins.list.count, spacing: 2) {
                        ForEach(model.pins.list) { p in
                            SideRow(title: model.label(p), icon: p.isLikes ? "heart.fill" : "pin.fill", on: model.showing(p), pinned: true, pin: { model.togglePin(p) }) { model.open(p) }
                        }
                    }.padding(.horizontal, 8)
                }
                .scrollIndicators(.never).frame(height: min(max(Self.step, limit - Self.head - 6), CGFloat(model.pins.list.count) * Self.step)).padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private func chooser(_ close: @escaping () -> Void) -> some View {
        let free = model.playlists.filter { !model.pins.has($0) }
        if !free.isEmpty {
            Text("Какой закрепить").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim).padding(.horizontal, 10).padding(.vertical, 4)
            PlaylistChoice(list: free) { p in ChoiceRow(title: p.title, icon: p.isLikes ? "heart.fill" : "music.note.list") { model.togglePin(p); close() } }
        } else if model.accounts.isEmpty {
            Text("Войди в Яндекс Музыку справа сверху, и тут появятся твои плейлисты").font(.system(size: 12.5)).foregroundStyle(Theme.dim).padding(10)
        } else if model.playlists.isEmpty {
            ChoiceRow(title: "Загрузить плейлисты ещё раз", hint: "В прошлый раз не вышло: возможно, нет интернета", icon: "arrow.clockwise") { model.loadPlaylists(); close() }
        } else { Text("Все твои плейлисты уже закреплены").font(.system(size: 12.5)).foregroundStyle(Theme.dim).padding(10) }
    }
}
