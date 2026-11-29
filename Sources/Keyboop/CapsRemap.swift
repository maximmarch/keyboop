import Foundation

/// Caps Lock как мгновенный переключатель языка — БЕЗ включения самого капса.
///
/// Почему не event tap: замок Caps (LED + верхний регистр) включается в HID-драйвере, НИЖЕ
/// session-тапа — проглатывание flagsChanged событие прячет, но замок уже включён (проверено
/// 24.07 на живой машине: капс загорался, язык не переключался). Ровно поэтому референсный
/// опенсорс (CapsLockSwitcher) идёт другим путём, и мы за ним:
///
/// РЕМАП НА УРОВНЕ HID: usage 0x700000039 (Caps) → 0x700000090 (LANG1, «корейская» клавиша,
/// у которой в macOS НЕТ никакого системного действия — ни замка, ни LED). Применяется через
/// `hidutil property --set UserKeyMapping` (официальный механизм Apple, TN2450: root не нужен,
/// действует на все клавиатуры). Физический Caps приходит к нам обычным keyDown с keyCode 104
/// (LANG1) — EventTap его глотает и переключает язык.
///
/// Свойства механизма:
/// - НЕ переживает перезагрузку (TN2450) → повторно применяем при каждом старте (reconcile).
/// - Читаем таблицу HID перед каждым изменением. Удаляем только свою подтверждённую пару.
/// - Снимаем: при выключении тумблера/смене комбинации, при выходе приложения. После падения
///   без restore ремап снимет reconcile() следующего запуска (настройка выключена → remove).
enum CapsRemap {
    /// Виртуальный keyCode, которым LANG1 приходит в CGEventTap.
    static let lang1KeyCode: Int64 = 104

    private static let queue = DispatchQueue(label: "ru.keyboop.caps-remap", qos: .userInitiated)
    private static let statusLock = NSLock()
    private static var lastFailure: Failure?
    private static let source = "HIDKeyboardModifierMappingSrc"
    private static let destination = "HIDKeyboardModifierMappingDst"
    private static let caps: UInt64 = 0x700000039
    private static let lang1: UInt64 = 0x700000090
    typealias Mapping = [String: Any]

    /// Нужен ли ремап при текущих настройках?
    ///
    /// ⚠️ ДВЕ ФУНКЦИИ, А НЕ ОДНА (21.08.2026, отзыв #160 и ещё несколько до него). Caps Lock можно
    /// отдать либо мгновенной смене языка, либо ручному переключению последнего слова — механизм у
    /// них общий, отличается только то, кого зовём на LANG1. Одновременно两 не бывает: страж
    /// комбинаций (`HotkeyGuard`) сравнивает голые модификаторы по keyCode и не даст назначить
    /// одну клавишу двум функциям.
    static var wanted: Bool {
        let s = AppSettings.shared
        let instant = s.instantSwitchEnabled && s.instantSwitchMode == "modkey" && s.instantSwitchKeyCode == 57
        let manual  = s.hotkeyMode == "modkey" && s.hotkeyKeyCode == 57
        return instant || manual
    }

    /// Привести состояние системы к настройкам. Звать: на старте, после изменения настроек
    /// мгновенного переключения, при выходе (через removeIfOurs). Работает асинхронно (subprocess).
    static func reconcile() {
        let want = wanted
        queue.async { update(wanted: want) }
    }

    enum Failure: Equatable { case foreignMapping, hidutilFailed }

    static var failure: Failure? { statusLock.withLock { lastFailure } }

    static func removeIfOurs() {
        queue.sync { update(wanted: false) }
    }

    private static func update(wanted: Bool) {
        let result = reconcileTable(wanted: wanted, owned: AppSettings.shared.capsRemapApplied,
            read: { run(["property", "--get", "UserKeyMapping"]).flatMap(parseTable) },
            write: { mappings in
                guard let data = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": mappings]),
                      let body = String(data: data, encoding: .utf8) else { return false }
                return run(["property", "--set", body]) != nil
            }, setOwned: { AppSettings.shared.capsRemapApplied = $0 })
        let changed = statusLock.withLock {
            let changed = lastFailure != result
            lastFailure = result
            return changed
        }
        if changed {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .capsRemapStatusChanged, object: nil) }
        }
    }

    // hidutil prints an OpenStep property list, whose integer values can parse as strings.
    static func parseTable(_ raw: String) -> [Mapping]? {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines) == "(null)" { return [] }
        let data = Data(raw.utf8)
        let value = (try? PropertyListSerialization.propertyList(from: data, format: nil))
            ?? (try? JSONSerialization.jsonObject(with: data))
        guard let mappings = value as? [Mapping] else { return nil }
        var result: [Mapping] = []
        for var mapping in mappings {
            guard let src = usage(mapping[source]), let dst = usage(mapping[destination]) else { return nil }
            mapping[source] = NSNumber(value: src)
            mapping[destination] = NSNumber(value: dst)
            result.append(mapping)
        }
        return result
    }

    private static func usage(_ value: Any?) -> UInt64? {
        if let n = value as? NSNumber { return UInt64(n.stringValue) }
        guard let s = value as? String else { return nil }
        return s.lowercased().hasPrefix("0x") ? UInt64(s.dropFirst(2), radix: 16) : UInt64(s)
    }

    static func reconcileTable(wanted: Bool, owned: Bool, read: () -> [Mapping]?,
                               write: ([Mapping]) -> Bool, setOwned: (Bool) -> Void) -> Failure? {
        if !wanted && !owned { return nil }
        guard var table = read() else { return .hidutilFailed }
        let matches: (Mapping) -> Bool = { usage($0[source]) == caps && usage($0[destination]) == lang1 }
        if wanted {
            if table.contains(where: matches) { return owned ? nil : .foreignMapping }
            // A user replacing the Caps rule takes ownership of the key.
            guard !table.contains(where: { usage($0[source]) == caps }) else { return .foreignMapping }
            table.append([source: NSNumber(value: caps), destination: NSNumber(value: lang1)])
            setOwned(true) // A crash or ambiguous write must leave a cleanup obligation.
        } else {
            guard table.contains(where: matches) else { setOwned(false); return nil }
            table.removeAll(where: matches)
        }
        guard write(table), let confirmed = read(),
              confirmed.contains(where: matches) == wanted else { return .hidutilFailed }
        setOwned(wanted)
        return nil
    }

    /// Синхронный вызов hidutil; nil = не запустился/ненулевой код выхода.
    private static func run(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
