import DJKit
import SwiftUI

struct LibraryView: View {
    @Bindable var model: AppModel
    var focus: FocusState<Bool>.Binding
    @State private var pick = false
    @State private var over = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            sidebar.frame(width: 190)
            VStack(spacing: 8) { searchBar; list }.frame(maxWidth: .infinity)
            QueueView(model: model).frame(width: 330)
        }
        .fileImporter(isPresented: $pick, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { if case .success(let u) = $0 { model.addFiles(u) } }
    }

    private var sidebar: some View {
        GeometryReader { g in
            VStack(spacing: 0) { shelves; PinBoard(model: model, limit: g.size.height * 0.5) }
        }.panel(18)
    }

    private var shelves: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                row("Поиск", "magnifyingglass", model.shelf == .search) { model.shelf = .search; focus.wrappedValue = true }
                HStack(spacing: 0) {
                    row("Мои файлы", "folder", model.shelf == .files) { model.showFiles() }
                    Button { pick = true } label: { Image(systemName: "plus").frame(width: 32, height: 32).contentShape(Rectangle()) }
                        .buttonStyle(.tap).foregroundStyle(Theme.dim).help("Добавить файлы или папку").accessibilityLabel("Добавить файлы или папку")
                }
                ForEach(Chart.allCases, id: \.self) { c in row(c.title, c.symbol, model.shelf == .chart(c)) { model.open(c) } }
                if model.accountID != nil {
                    HStack(spacing: 0) {
                        Text("Плейлисты: \(model.account?.name ?? "")").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim).lineLimit(1).padding(.leading, 8)
                        Spacer(minLength: 0)
                        RenewButton(model: model)
                    }.padding(.top, 6)
                    ForEach(model.playlists) { p in SideRow(title: p.title, icon: p.isLikes ? "heart.fill" : "music.note.list", on: model.showing(p), pinned: model.pins.has(p), pin: { model.togglePin(p) }) { model.open(p) } }
                }
            }
            .padding(8)
        }
        .scrollIndicators(.never).frame(maxHeight: .infinity)
    }

    private func row(_ title: String, _ icon: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        SideRow(title: title, icon: icon, on: on, act: act)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            if model.canGoBack {
                Button { model.back() } label: { Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 20, height: 22) }.buttonStyle(.glass).help("Назад").accessibilityLabel("Назад")
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField("Песня, артист, строчка или ссылка", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 14)).focused(focus).onSubmit { model.search(); focus.wrappedValue = false }
                    .onChange(of: model.query) { model.typing() }
                if model.busy { ProgressView().controlSize(.small) }
                if !model.query.isEmpty {
                    Button { model.query = ""; model.suggestions = [] } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)).frame(width: 28, height: 28) }.buttonStyle(.tap).foregroundStyle(Theme.dim).accessibilityLabel("Очистить поиск")
                }
            }
            .padding(.horizontal, 12).frame(height: 36).glassEffect(.regular, in: .capsule)
            Toggle("Без мата", isOn: $model.cleanOnly).toggleStyle(.button).buttonStyle(.glass).tint(model.cleanOnly ? Theme.tint(model.active) : nil).onChange(of: model.cleanOnly) { model.persist() }.help("Прячет треки, которые Яндекс пометил как 18+")
            Toggle("Вырезать мат", isOn: Binding(get: { model.blur }, set: { model.setBlur($0) })).toggleStyle(.button).buttonStyle(.glass).tint(model.blur ? Theme.tint(model.active) : nil).help("Убирает голос на русском мате во всех песнях. Для одной песни жми значок на её деке")
            Button { model.downloadAll() } label: {
                if let d = model.download { Text("\(d.done) из \(d.total)").monospacedDigit() }
                else if let m = model.making { Text("Готовлю \(m.done) из \(m.total)").monospacedDigit() }
                else { Label("Скачать всё", systemImage: "arrow.down.circle") }
            }
            .buttonStyle(.glass).disabled(model.visible.isEmpty && model.download == nil).help(model.making == nil ? "Скачать и разобрать весь список, чтобы играть без интернета" : "Отделяю голоса и ищу мат. Пока идёт, программу не закрывай")
        }
    }

    private var list: some View {
        ZStack(alignment: .top) {
            if model.shelf == .radio { RadioView(model: model) } else if model.visible.isEmpty && !model.busy {
                VStack(spacing: 8) {
                    Text(emptyTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(emptyText).font(.system(size: 13)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                    if case .playlist = model.shelf { Button("Обновить") { model.renew() }.buttonStyle(.glass).disabled(model.renewing) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Pile(count: model.visible.count, spacing: 0) {
                        if let c = model.corrected { Text("Показываю по запросу «\(c)»").font(.system(size: 12)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading).padding(10) }
                        if case .artist(let a) = model.shelf { artistCard(a) }
                        if case .playlist(let p) = model.shelf { playlistCard(p) }
                        if !model.foundArtists.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 14) {
                                    ForEach(model.foundArtists) { a in ArtistChip(artist: a) { model.open(a) } }
                                }.padding(8)
                            }.scrollIndicators(.never)
                        }
                        if !model.foundPlaylists.isEmpty {
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(model.foundPlaylists.prefix(12)) { p in
                                        Button { model.open(p) } label: { Label(p.title, systemImage: "music.note.list").lineLimit(1) }.buttonStyle(.glass)
                                    }
                                }.padding(8)
                            }.scrollIndicators(.never)
                        }
                        ForEach(Array(model.visible.enumerated()), id: \.offset) { _, t in TrackRow(model: model, track: t) }
                    }.padding(6)
                }
                .easing()
            }
            if !model.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.suggestions, id: \.self) { s in
                        Button { model.query = s; model.search() } label: { Text(s).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).frame(height: 30).contentShape(Rectangle()) }.buttonStyle(.tap)
                    }
                }.padding(.vertical, 6).glassEffect(.regular.tint(Theme.graphite.opacity(0.8)), in: .rect(cornerRadius: 16)).padding(6)
            }
        }
        .frame(maxHeight: .infinity).panel(18)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(over ? 0.6 : 0), lineWidth: 2))
        .dropDestination(for: URL.self) { u, _ in model.addFiles(u); return true } isTargeted: { over = $0 }
    }

    private func artistCard(_ a: Artist) -> some View {
        HStack(spacing: 14) {
            Cover(url: a.coverURL(200) ?? model.results.first?.coverURL(200)).frame(width: 64, height: 64).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(a.name).font(.system(size: 20, weight: .bold))
                Text("Популярное сначала\(model.foundArtists.isEmpty ? "" : ", ниже похожие артисты")").font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            Spacer()
        }.padding(10)
    }

    private func playlistCard(_ p: Playlist) -> some View {
        let pinned = model.pins.has(p)
        return HStack(spacing: 8) {
            Text(model.label(p)).font(.system(size: 16, weight: .bold)).lineLimit(1)
            Spacer(minLength: 8)
            Button { model.renew() } label: { Label(model.renewing ? "Обновляю…" : "Обновить", systemImage: "arrow.clockwise") }
                .buttonStyle(.glass).disabled(model.renewing).help("Забрать новые песни из Яндекса. Клавиша R. Открытый плейлист сам проверяется каждую минуту")
            Button { model.togglePin(p) } label: { Label(pinned ? "Открепить" : "Закрепить", systemImage: pinned ? "pin.slash.fill" : "pin.fill") }
                .buttonStyle(.glass).help(pinned ? "Убрать из левого нижнего угла" : "Закрепить в левом нижнем углу")
        }.padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var emptyTitle: String {
        switch model.shelf {
        case .files: "Тут будут твои файлы"
        case .search: model.query.isEmpty ? "Найди первый трек" : "Нажми Enter, чтобы искать"
        default: "Пусто"
        }
    }
    private var emptyText: String {
        switch model.shelf {
        case .files: "Перетащи сюда музыку или папку, можно с внешнего диска"
        case .search: model.accounts.isEmpty ? "Искать можно сразу. Чтобы играть, войди в Яндекс Музыку справа сверху" : "Двойной щелчок отправляет трек на свободную деку"
        default: model.cleanOnly ? "Возможно, всё спрятал фильтр «Без мата»" : "В этом списке нет доступных треков"
        }
    }
}

/// Стрелка «обновить» крутится, пока ждём ответ Яндекса.
struct RenewButton: View {
    let model: AppModel
    var body: some View {
        Button { model.renew() } label: {
            Image(systemName: "arrow.clockwise").font(.system(size: 12, weight: .medium)).symbolEffect(.rotate, options: .repeating, isActive: model.renewing).frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.tap).foregroundStyle(Theme.dim).help("Обновить плейлисты из Яндекса. Клавиша R").accessibilityLabel("Обновить плейлисты")
    }
}

struct ArtistChip: View {
    let artist: Artist
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            VStack(spacing: 4) {
                Cover(url: artist.coverURL(200)).frame(width: 58, height: 58).clipShape(Circle())
                Text(artist.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if artist.count > 0 {
                    let word = plural(artist.count, "трек", "трека", "треков")
                    Text("\(artist.count) \(word)").font(.system(size: 10.5)).foregroundStyle(Theme.dim)
                }
            }.frame(width: 84).contentShape(Rectangle())
        }.buttonStyle(.tap).help("Открыть артиста")
    }
}

struct TrackRow: View {
    let model: AppModel
    let track: Track
    @State private var hover = false
    @State private var artistHover = false
    @State private var more = false
    var body: some View {
        HStack(spacing: 10) {
            if let m = model.marks[track.id] {
                VStack(spacing: 0) {
                    Text("\(m.place)").font(.system(size: 14, weight: .bold)).monospacedDigit()
                    if m.isNew { Text("новое").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.decks[0]) }
                    else if m.shift != 0 { Text(m.shift > 0 ? "▲\(m.shift)" : "▼\(-m.shift)").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(m.shift > 0 ? Theme.decks[1] : Theme.dim) }
                }.frame(width: 34)
            }
            Cover(url: track.coverURL(100)).frame(width: 36, height: 36).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(track.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Theme.text)
                    if let v = track.version { Text(v).font(.system(size: 12)).foregroundStyle(Theme.dim) }
                    if track.explicit { Text("мат").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.ink).padding(.horizontal, 5).background(Capsule().fill(.yellow)) }
                }.lineLimit(1)
                Button { model.openArtist(of: track) } label: { Text(track.artist).font(.system(size: 12)).foregroundStyle(Theme.dim).underline(artistHover).lineLimit(1) }
                    .buttonStyle(.tap).hovering($artistHover).help("Открыть артиста")
            }
            Spacer(minLength: 6)
            if model.played.contains(track.id) { Text("уже играл").font(.system(size: 11)).foregroundStyle(Theme.dim) }
            if hover {
                Button { model.enqueue([track]) } label: { Image(systemName: "text.badge.plus").frame(width: 34, height: 36).contentShape(Rectangle()) }.buttonStyle(.tap).help("В очередь").accessibilityLabel("В очередь")
            }
            if hover || more {
                Button { more = true } label: { Image(systemName: "ellipsis").frame(width: 34, height: 36).contentShape(Rectangle()) }.buttonStyle(.tap).help("Ещё").accessibilityLabel("Ещё")
                    .popover(isPresented: $more, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            ChoiceRow(title: "Поставить слева", icon: "rectangle.lefthalf.filled") { model.load(track, on: 0); more = false }
                            ChoiceRow(title: "Поставить справа", icon: "rectangle.righthalf.filled") { model.load(track, on: 1); more = false }
                            if case .yandex = track.source { ChoiceRow(title: "Похожие треки", icon: "sparkles") { more = false; model.similar(to: track) } }
                            if case .file = track.source { ChoiceRow(title: "Убрать из списка", icon: "trash") { more = false; model.forget(track) } }
                        }.padding(8).frame(width: 220).foregroundStyle(Theme.text).preferredColorScheme(.dark)
                    }
            }
            if model.ready.contains(track.id) { Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.text.opacity(0.7)).help("Скачан, играет без интернета") }
            Text(clockText(track.duration)).font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.dim).frame(width: 38, alignment: .trailing)
        }
        .padding(.horizontal, 8).frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(hover ? 0.08 : 0)))
        .contentShape(Rectangle()).hovering($hover)
        .onTapGesture(count: 2) { model.add(track) }
        .draggable(track)
        .accessibilityElement(children: .contain).accessibilityAction { model.add(track) }
    }
}

/// Что дальше: сначала очередь, под ней советы.
struct QueueView: View {
    @Bindable var model: AppModel
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Дальше").font(.system(size: 14, weight: .semibold))
                Spacer()
                Choice(width: 300) { close in
                    ForEach(AppModel.AutoMode.allCases, id: \.self) { m in
                        ChoiceRow(title: m.title, hint: m.hint, on: model.auto == m) { model.auto = m; model.persist(); model.replan(); close() }
                    }
                } label: { HStack(spacing: 5) { Text(model.auto == .off ? "Автопилот" : "Автопилот включён"); KeyHint("A") }.font(.system(size: 12, weight: .medium)) }
                    .buttonStyle(.glass).tint(model.auto == .off ? nil : Theme.tint(model.active))
            }
            .padding([.horizontal, .top], 12)
            if model.radio.on {
                HStack(spacing: 7) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.tint(model.active))
                    Button { model.openRadio() } label: { Text(model.radio.note ?? "Радио играет").font(.system(size: 12, weight: .medium)).lineLimit(1).frame(height: 24).contentShape(Rectangle()) }.buttonStyle(.tap).help("Открыть радио")
                    if model.radio.busy { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 4)
                    Button { model.radio.toggle() } label: { Text("Выключить").font(.system(size: 12)).foregroundStyle(Theme.dim).frame(height: 24).contentShape(Rectangle()) }.buttonStyle(.tap)
                }.padding(.horizontal, 14)
            }
            ScrollView {
                Pile(count: model.queue.count + model.advice.count, spacing: 2) {
                    if model.queue.count > 2 {
                        HStack(spacing: 6) {
                            Text("Очередь").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                            Spacer()
                            if model.arranging { ProgressView().controlSize(.mini) }
                            Button { model.arrangeQueue() } label: { Label("Расставить", systemImage: "wand.and.stars").font(.system(size: 12, weight: .medium)).frame(height: 28).contentShape(Rectangle()) }
                                .buttonStyle(.tap).disabled(model.arranging).help("Поставить песни в таком порядке, чтобы соседние хорошо сводились")
                        }.padding(.horizontal, 8)
                    }
                    ForEach(Array(model.queue.enumerated()), id: \.offset) { n, t in queued(n, t) }
                    HStack(spacing: 6) {
                        Text("Советую").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                        if model.advising { ProgressView().controlSize(.mini); Text("слушаю варианты").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                        Spacer()
                        if model.current.prepared != nil {
                            Button { model.refreshAdvice(force: true) } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)).frame(width: 32, height: 28).contentShape(Rectangle()) }
                                .buttonStyle(.tap).foregroundStyle(Theme.dim).help("Подобрать заново").accessibilityLabel("Подобрать заново")
                        }
                    }
                    .padding(.horizontal, 8).padding(.top, model.queue.isEmpty ? 0 : 8)
                    if model.advice.isEmpty, !model.advising {
                        Text(model.current.prepared == nil ? "Включи первый трек, и я подберу, что поставить за ним" : "Ничего подходящего. Открой плейлист или чарт и подбери заново")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.dim).padding(8)
                    }
                    ForEach(Array(model.advice.enumerated()), id: \.element.id) { n, a in AdviceRow(model: model, advice: a, key: n < 5 ? n + 1 : nil) }
                }
                .padding(.horizontal, 6).padding(.bottom, 8)
            }
        }
        .foregroundStyle(Theme.text).panel(18)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(over ? 0.6 : 0), lineWidth: 2))
        .dropDestination(for: Track.self) { t, _ in model.enqueue(t); return true } isTargeted: { over = $0 }
    }

    private func queued(_ n: Int, _ t: Track) -> some View {
        HStack(spacing: 8) {
            Text("\(n + 1)").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(Theme.dim).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(model.radio.pick(t).map { "\($0.tag) · \(t.artist)" } ?? t.artist).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: 2)
            if model.ready.contains(t.id) { Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.text.opacity(0.7)).help("Скачан") }
            if n > 0 { icon("arrow.up", "Поднять выше") { if model.queue.indices.contains(n) { model.queue.swapAt(n, n - 1) } } }
            icon("xmark", "Убрать из очереди") { if model.queue.indices.contains(n) { model.queue.remove(at: n) } }
        }
        .padding(.horizontal, 6).frame(height: 38)
    }

    private func icon(_ name: String, _ label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name).font(.system(size: 10, weight: .bold)).frame(width: 28, height: 34).contentShape(Rectangle()) }
            .buttonStyle(.tap).foregroundStyle(Theme.dim).help(label).accessibilityLabel(label)
    }
}

struct AdviceRow: View {
    let model: AppModel
    let advice: Advice
    let key: Int?
    @State private var hover = false
    var body: some View {
        Button { model.take(advice) } label: {
            HStack(spacing: 8) {
                Cover(url: advice.track.coverURL(100)).frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(advice.track.title).font(.system(size: 13, weight: .medium))
                        Text(advice.track.artist).font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }.lineLimit(1)
                    HStack(spacing: 5) {
                        if advice.yandex { YandexMark() }
                        Text(advice.checked ? advice.reason : "считаю темп…").font(.system(size: 11)).foregroundStyle(advice.fits ? Theme.tint(model.active) : Theme.dim).lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if let key { KeyHint("\(key)") }
            }
            .padding(.horizontal, 6).frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(hover ? 0.1 : 0))).contentShape(Rectangle())
        }
        .buttonStyle(.tap).hovering($hover).draggable(advice.track)
        .help("\(advice.track.artist): \(advice.track.title). \(advice.reason)\(advice.yandex ? ". Советует Яндекс" : "")")
    }
}

/// Значок Яндекса: этот трек посоветовал он.
struct YandexMark: View {
    var body: some View {
        Text("Я").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
            .frame(width: 15, height: 15).background(Circle().fill(Color(red: 0.988, green: 0.247, blue: 0.114)))
            .accessibilityLabel("Советует Яндекс")
    }
}
