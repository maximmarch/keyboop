import AppKit

final class AppSettings {
    static let shared = AppSettings()
    var language = "ru"
}
var count = 0
func check(_ condition: @autoclosure () -> Bool, _ what: String) {
    count += 1
    if !condition() { print("FAIL \(what)"); exit(1) }
}

let app = NSApplication.shared
for (language, basic, advanced) in [("ru", "Базовый", "Расширенный"), ("en", "Basic", "Advanced")] {
    AppSettings.shared.language = language
    check(L10n.t("mode.simple") == basic && L10n.t("mode.pro") == advanced, "\(language) mode selector")
}

check(BasicSettingsPage.rows == [.layout, .suggestions, .dictation, .snippets, .privacy], "five everyday pages")
check(BasicSettingsPage.rows.map(\.advanced) == [.switching, .predictiveInput, .voice, .snippets, .privacy], "matching advanced pages")
check(BasicSettingsPage.weekly.advanced == .weekly, "weekly screen remains selected across modes")
check(Set(SettingsSection.sidebarCases) == Set(SettingsSection.allCases).subtracting([.ambiguous]), "all advanced destinations")
check(SettingsSection.sidebarCases.first == .switching && SettingsSection.sidebarCases.last == .about, "sidebar order")
check(SettingsSection(rawValue: 12) == .about, "preserve old section identifiers")
for language in ["ru", "en"] {
    AppSettings.shared.language = language
    for section in SettingsSection.sidebarCases {
        check(L10n.t(section.l10nKey) != section.l10nKey, "\(section) title")
        check(NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil) != nil, "\(section) icon")
    }
    var visited: [BasicSettingsPage] = []
    for page in BasicSettingsPage.rows {
        let name = L10n.t(page.key)
        check(name != page.key, "\(page) label")
        let button = SettingsPageButton(page: page, detail: "Example", status: "⌥⇧") { visited.append($0) }
        check(button.accessibilityLabel() == name && button.accessibilityValue() as? String == "Example, ⌥⇧", "accessible state")
        check(button.cell?.accessibilityLabel() == name, "accessible button cell")
        check(button.isEnabled && button.acceptsFirstResponder, "keyboard row")
        button.performClick(nil)
    }
    check(visited == BasicSettingsPage.rows, "every button navigates exactly once")
}
print("Settings modes passed \(count) checks")
