import DJKit
import SwiftUI
import WebKit

@main
enum Start {
    static func main() {
        EarHelper.serveIfAsked()
        EarHelper.program = Bundle.main.executableURL
        DJApp.main()
    }
}

struct DJApp: App {
    @State private var model = AppModel()
    init() {
        // После сбоя macOS спрашивает, открывать ли окна снова, и ждёт ответа. На дискотеке отвечать некому.
        UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
        // Восстанавливать окна мы не просим, а macOS всё равно их запоминала посреди музыки и каждый раз останавливала картинку на 40 мс.
        UserDefaults.standard.set(false, forKey: "ApplePersistence")
        Quiet.start()
    }
    var body: some Scene {
        Window("djmixxer", id: "main") {
            RootView(model: model).preferredColorScheme(.dark).frame(minWidth: 1240, minHeight: 760)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Сведение") {
                Button("Свести или отменить") { model.mixButton() }.keyboardShortcut(.return, modifiers: .command)
                Button("Срочно сменить трек") { model.panic() }.keyboardShortcut("k")
                Button("Пауза") { model.togglePlay(model.active) }.keyboardShortcut("p")
            }
        }
    }
}

struct RootView: View {
    @Bindable var model: AppModel
    @State private var login = false
    @FocusState private var searching: Bool
    @AppStorage("knobs") private var knobs = false
    @State private var keys: Any?

    var body: some View {
        ZStack {
            Backdrop(model: model)
            VStack(spacing: 12) {
                topBar
                WaveView(model: model).frame(height: 164).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)).panel()
                HStack(spacing: 12) {
                    DeckView(model: model, deck: model.decks[0])
                    MixView(model: model).frame(width: 340)
                    DeckView(model: model, deck: model.decks[1])
                }
                .frame(height: 286)
                LibraryView(model: model, focus: $searching)
            }
            .padding([.horizontal, .bottom], 14).padding(.top, 8)
            if let m = model.message {
                VStack {
                    Spacer()
                    Text(m).font(.system(size: 14, weight: .medium)).padding(.horizontal, 18).frame(minHeight: 42)
                        .glassEffect(.regular.tint(Theme.graphite.opacity(0.9)), in: .capsule).padding(.bottom, 26)
                        .onTapGesture { model.message = nil }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task(id: m) { try? await Task.sleep(for: .seconds(5)); if model.message == m { model.message = nil } }
            }
        }
        .foregroundStyle(Theme.text)
        .ignoresSafeArea(edges: .top)
        .animation(.smooth(duration: 0.3), value: model.message)
        .sheet(isPresented: $login) { LoginView(model: model) }
        .background(Button("") { searching = true }.keyboardShortcut("f").hidden())
        .overlay { if model.help { HelpView { model.help = false } } }
        .animation(.smooth(duration: 0.2), value: model.help)
        .onAppear {
            guard keys == nil else { return }
            keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { e in hotkey(e) ? nil : e }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
    }

    /// Клавиши ловим по месту на клавиатуре, поэтому раскладка не важна.
    private func hotkey(_ e: NSEvent) -> Bool {
        guard let w = e.window, w.sheets.isEmpty, w.title == "djmixxer" else { return false }
        let field = w.firstResponder as? NSTextView
        if e.type == .leftMouseDown {
            // Щелчок мимо поиска возвращает клавиши диджею.
            if let field, !field.convert(field.bounds, to: nil).insetBy(dx: -60, dy: -14).contains(e.locationInWindow) { w.makeFirstResponder(nil) }
            return false
        }
        guard e.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if e.keyCode == 53 { // Esc
            if model.help { model.help = false; return true }
            if field != nil { w.makeFirstResponder(nil); model.suggestions = []; return true }
            if model.phase == 1 { model.mixButton(); return true }
            return false
        }
        // Стирать в пустом поиске нечего, и Мак об этом тоже «бумкает».
        if let field { return field.string.isEmpty && [51, 117].contains(e.keyCode) }
        if e.isARepeat, ![27, 24].contains(e.keyCode) { return true }
        switch e.keyCode {
        case 49: model.togglePlay(model.active)
        case 36, 76: model.mixButton()
        case 1: model.panic()
        case 0: model.auto = model.auto == .off ? .hits : .off; model.persist(); model.message = model.auto == .off ? "Автопилот выключен" : "Автопилот включён: дальше свожу сам"
        case 3, 44: searching = true
        case 14: knobs.toggle()
        case 11: model.setBlur(!model.blur); model.message = model.blur ? "Мат вырезается во всех песнях" : "Мат больше не вырезается"
        case 4: model.help.toggle()
        case 37: model.ahead.toggle()
        case 8: model.open(Chart.russia)
        case 15: model.renew()
        case 51: model.back()
        case 27: model.master = Loud.step(model.master, up: false, held: e.isARepeat)
        case 24: model.master = Loud.step(model.master, up: true, held: e.isARepeat)
        case 18, 19, 20, 21, 23:
            let n = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4][Int(e.keyCode)]!
            if model.advice.indices.contains(n) { model.take(model.advice[n]) }
        case 48, 115, 116, 119, 121, 123...126: return false // Tab, стрелки и листание остаются системе
        default: break // остальные клавиши молчат
        }
        return true
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            MainMenu(model: model, knobs: $knobs, find: { searching = true }, login: { login = true }).padding(.leading, 84)
            Text("djmixxer").font(.system(size: 15, weight: .bold)).fontWidth(.expanded)
            Spacer(minLength: 8)
            LoudBar(read: { model.master }, write: { model.master = $0 }, sound: { let m = model.mixer.mix; return (m.level, m.limiter) }, tint: { Theme.tint(model.lead) })
            Spacer(minLength: 8)
            Button { knobs.toggle() } label: { Label(knobs ? "Спрятать ручки" : "Ручки", systemImage: "slider.horizontal.3") }
                .buttonStyle(.glass).help("Бас, фильтр, эхо и повторы. Клавиша E")
            Choice(width: 320) { close in
                AheadPanel(model: model, close: close)
                SoundNow(mixer: model.mixer)
            } label: { Label("Звук", systemImage: "headphones") }
                .buttonStyle(.glass)
            Button { model.help.toggle() } label: { Label("Клавиши", systemImage: "keyboard") }.buttonStyle(.glass).help("Горячие клавиши. Клавиша H")
            accountMenu
        }
        .controlSize(.large).frame(height: 38)
    }

    @ViewBuilder private var accountMenu: some View {
        if model.accounts.isEmpty {
            Button("Войти в Яндекс Музыку") { login = true }.buttonStyle(.glassProminent).tint(Theme.decks[0].opacity(0.8))
        } else {
            Choice(width: 260) { close in
                ForEach(model.accounts) { a in ChoiceRow(title: a.name, icon: "person.fill", on: a.id == model.accountID) { model.use(a); close() } }
                ChoiceRow(title: "Добавить аккаунт друга", icon: "plus") { close(); login = true }
                if let a = model.account { ChoiceRow(title: "Выйти из «\(a.name)»", icon: "rectangle.portrait.and.arrow.right") { model.logout(a); close() } }
            } label: { Label(model.account?.name ?? "Аккаунт", systemImage: "person.crop.circle.fill") }
                .buttonStyle(.glass)
        }
    }
}

struct HelpView: View {
    let close: () -> Void
    private let rows = [
        ("Пробел", "Играть или пауза"), ("Enter", "Свести, ещё раз: отменить"), ("S", "Сменить трек сразу"), ("L", "Послушать сведение заранее в наушниках"), ("1 … 5", "Взять трек из советов"),
        ("A", "Автопилот: сам выбирает и сводит"), ("F", "Искать музыку"), ("C", "Открыть чарт"), ("⌫", "Назад в списке"), ("R", "Обновить плейлисты"),
        ("−  =", "Общая громкость"), ("B", "Вырезать мат"), ("E", "Показать ручки"), ("Esc", "Закрыть или отменить"), ("H", "Эта подсказка"),
    ]
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 12) {
                Text("Горячие клавиши").font(.system(size: 20, weight: .bold))
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                    ForEach(rows, id: \.0) { r in
                        GridRow {
                            Text(r.0).font(.system(size: 13, weight: .bold, design: .rounded)).frame(width: 76, height: 26).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.14)))
                            Text(r.1).font(.system(size: 14))
                        }
                    }
                }
                Text("Работают в любой раскладке, когда курсор не в поиске").font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            .padding(26).glassEffect(.regular.tint(Theme.graphite.opacity(0.85)), in: .rect(cornerRadius: 24))
        }
        .ignoresSafeArea()
    }
}

struct LoginView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var site = true
    @State private var code: Yandex.DeviceCode?
    @State private var error: String?
    @State private var busy = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 16) {
            Text("Вход в Яндекс Музыку").font(.system(size: 20, weight: .bold))
            HStack(spacing: 6) { way("Через сайт", true); way("По коду с телефона", false) }
            if let error {
                Text(error).foregroundStyle(.yellow).multilineTextAlignment(.center)
                Button("Попробовать ещё раз") { self.error = nil; code = nil; attempt += 1 }.buttonStyle(.glass)
            } else if busy { ProgressView().frame(height: 120)
            } else if site {
                YandexPage(start: Yandex.shared.site) { token in finish { try await Yandex.shared.finishSite(token) } } failed: { error = $0 }
                    .id(attempt).frame(height: 520).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text("Это страница Яндекса. Войти можно по коду из письма, СМС или паролем.").font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            } else if let code {
                Text("Открой страницу Яндекса и введи код. Друг может сделать это со своего телефона.").foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                Text(code.userCode).font(.system(size: 38, weight: .bold, design: .monospaced)).textSelection(.enabled).padding(.horizontal, 22).padding(.vertical, 10).panel(16)
                Text(code.url.absoluteString.replacingOccurrences(of: "https://", with: "")).font(.system(size: 15, weight: .semibold))
                Button("Скопировать код и открыть страницу") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code.userCode, forType: .string); openURL(code.url)
                }.buttonStyle(.glassProminent).tint(Theme.decks[0])
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Жду подтверждения").foregroundStyle(Theme.dim) }
            } else { ProgressView() }
            Text("Вход сохранится на этом Маке. Он неофициальный: Яндекс может ограничить аккаунт.").font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24).frame(width: 480)
        .task(id: "\(attempt) \(site)") {
            guard !site else { return }
            do {
                let c = try await Yandex.shared.startLogin()
                code = c
                model.loggedIn(try await Yandex.shared.finishLogin(c))
                dismiss()
            } catch is CancellationError {} catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func way(_ title: String, _ value: Bool) -> some View {
        Button { site = value; error = nil; code = nil } label: {
            Text(title).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).padding(.vertical, 8).background(Capsule().fill(.white.opacity(site == value ? 0.2 : 0.06)))
        }.buttonStyle(.tap)
    }

    private func finish(_ work: @escaping () async throws -> Account) {
        busy = true
        Task {
            do { model.loggedIn(try await work()); dismiss() } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

/// Страница входа Яндекса внутри программы. Каждый раз чистая, поэтому входы твой и друга не мешают друг другу.
/// Программа не читает, что на ней вводят, а ждёт только адрес, которым Яндекс подтверждает вход.
private struct YandexPage: NSViewRepresentable {
    let start: URL
    let done: (String) -> Void
    let failed: (String) -> Void

    func makeCoordinator() -> Guide { Guide(self) }
    func makeNSView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        let v = WKWebView(frame: .zero, configuration: c)
        v.navigationDelegate = context.coordinator
        v.uiDelegate = context.coordinator
        v.load(URLRequest(url: start))
        return v
    }
    func updateNSView(_ v: WKWebView, context: Context) {}

    final class Guide: NSObject, WKNavigationDelegate, WKUIDelegate {
        let page: YandexPage
        private var over = false
        init(_ p: YandexPage) { page = p }
        func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let url = a.request.url else { return decisionHandler(.cancel) }
            if let token = Yandex.token(in: url) {
                decisionHandler(.cancel)
                if !over { over = true; page.done(token) }
                return
            }
            decisionHandler(url.scheme == "https" || url.scheme == "about" || url.scheme == "blob" ? .allow : .cancel)
        }
        // Ссылки «в новом окне» открываем в этом же.
        func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if a.request.url?.scheme == "https" { v.load(a.request) }
            return nil
        }
        func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
            let code = (e as NSError).code
            if !over, code != NSURLErrorCancelled, code != 102 { page.failed("Страница Яндекса не открылась: \(e.localizedDescription)") }
        }
    }
}

/// Куда сейчас идёт звук и всё ли с ним в порядке. Перед вечером достаточно глянуть сюда.
private struct SoundNow: View {
    let mixer: Mixer
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = mixer.sound
            VStack(alignment: .leading, spacing: 2) {
                Text(mixer.isRunning ? "Сейчас: \(s.name)" : "Звука нет, подключаюсь").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(s.gaps == 0 ? "Провалов звука не было" : "Провалов звука: \(s.gaps)").font(.system(size: 11.5)).foregroundStyle(s.gaps == 0 ? Theme.dim : Theme.decks[0])
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 10) }
        }
    }
}
