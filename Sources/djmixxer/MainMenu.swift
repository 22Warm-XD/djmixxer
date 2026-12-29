import DJKit
import SwiftUI

/// Главное меню за кнопкой с тремя полосками. Всё, что тут есть, кроме радио, осталось и на своих местах.
struct MainMenu: View {
    let model: AppModel
    @Binding var knobs: Bool
    let find: () -> Void
    let login: () -> Void
    var body: some View {
        Choice(width: 300) { close in MainMenuList(model: model, knobs: $knobs, find: find, login: login, close: close) } label: {
            Image(systemName: "line.3.horizontal").font(.system(size: 15, weight: .semibold)).frame(width: 22, height: 20)
        }
        .buttonStyle(.glass).help("Главное меню").accessibilityLabel("Главное меню")
    }
}

struct MainMenuList: View {
    let model: AppModel
    @Binding var knobs: Bool
    let find: () -> Void
    let login: () -> Void
    let close: () -> Void
    var body: some View {
        ChoiceRow(title: "Радио", hint: model.radio.on ? "Играет. Открыть и настроить" : "Твои песни, ремиксы на них и похожие без остановки", icon: "dot.radiowaves.left.and.right", on: model.radio.on) { model.openRadio(); close() }
        line
        ChoiceRow(title: "Поиск", icon: "magnifyingglass") { model.shelf = .search; close(); find() }
        ChoiceRow(title: "Мои файлы", icon: "folder") { model.showFiles(); close() }
        line
        ChoiceRow(title: "Автопилот", hint: model.auto == .off ? "Выключен" : "Включён: \(model.auto.title.lowercased())", icon: "wand.and.stars", on: model.auto != .off) {
            model.auto = model.auto == .off ? .hits : .off; model.persist(); model.replan(); close()
        }
        ChoiceRow(title: knobs ? "Спрятать ручки" : "Показать ручки", icon: "slider.horizontal.3") { knobs.toggle(); close() }
        ChoiceRow(title: "Горячие клавиши", icon: "keyboard") { close(); model.help = true }
        ChoiceRow(title: model.accounts.isEmpty ? "Войти в Яндекс Музыку" : "Добавить аккаунт друга", icon: "person.crop.circle.badge.plus") { close(); login() }
    }
    private var line: some View { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 10).padding(.vertical, 3) }
}
