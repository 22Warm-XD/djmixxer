import AppKit

/// Если клавишу никто не ждёт, Мак громко «бумкает», и это слышно в колонках. Здесь этот звук выключен для всей программы.
@MainActor enum Quiet {
    static var saved = 0
    private static var done = false

    static func start() {
        guard !done else { return }
        done = true
        let silent: @convention(block) (NSResponder, Selector?) -> Void = { _, event in
            if event == #selector(NSResponder.keyDown(with:)) { MainActor.assumeIsolated { Quiet.saved += 1 } }
        }
        let name = #selector(NSResponder.noResponder(for:))
        for c in [NSResponder.self, NSWindow.self, NSApplication.self] as [AnyClass] {
            if let m = class_getInstanceMethod(c, name) { method_setImplementation(m, imp_implementationWithBlock(silent)) }
        }
    }
}
