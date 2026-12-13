import Foundation

/// Тип сниппета автозамены (KB-004).
enum SnippetKind: String, Codable, Equatable {
    case plain
    case template
}

/// Тип пользовательского поля в динамическом шаблоне.
enum SnippetFieldType: String, Codable, CaseIterable, Equatable {
    case text
    case multiline
    case date
    case choice
}

/// Описание пользовательской переменной в форме заполнения шаблона.
struct SnippetField: Codable, Identifiable, Equatable {
    var id: UUID
    var key: String
    var label: String
    var type: SnippetFieldType
    var defaultValue: String
    var required: Bool
    var options: [String]
    var sortOrder: Int

    init(
        id: UUID = UUID(),
        key: String,
        label: String = "",
        type: SnippetFieldType = .text,
        defaultValue: String = "",
        required: Bool = false,
        options: [String] = [],
        sortOrder: Int = 0
    ) {
        self.id = id
        self.key = key
        self.label = label
        self.type = type
        self.defaultValue = defaultValue
        self.required = required
        self.options = options
        self.sortOrder = sortOrder
    }

    var displayLabel: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? key : trimmed
    }
}

/// Сниппет автозамены версии V2: поддерживает как обычный статический текст (`plain`),
/// так и динамический шаблон с переменными и формой (`template`).
struct SnippetV2: Codable, Identifiable, Equatable {
    static let currentSchemaVersion = 2

    var id: UUID
    var trigger: String
    var kind: SnippetKind
    var body: String
    var fields: [SnippetField]
    var sortOrder: Int
    var enabled: Bool
    var allowClipboard: Bool
    var isPrivate: Bool
    var createdAt: Date
    var updatedAt: Date
    var schemaVersion: Int

    init(
        id: UUID = UUID(),
        trigger: String,
        kind: SnippetKind = .plain,
        body: String,
        fields: [SnippetField] = [],
        sortOrder: Int = 0,
        enabled: Bool = true,
        allowClipboard: Bool = false,
        isPrivate: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        schemaVersion: Int = SnippetV2.currentSchemaVersion
    ) {
        self.id = id
        self.trigger = trigger
        self.kind = kind
        self.body = body
        self.fields = fields
        self.sortOrder = sortOrder
        self.enabled = enabled
        self.allowClipboard = allowClipboard
        self.isPrivate = isPrivate
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.schemaVersion = schemaVersion
    }

    /// Итоговый список полей формы для шаблона: настроенные поля в `fields` (с учётом `sortOrder`)
    /// плюс переменные, упомянутые в `body`, но ещё не оформленные явно в `fields`.
    func resolvedFormFields(using parsed: ParsedSnippetTemplate? = nil) -> [SnippetField] {
        guard kind == .template else { return [] }
        let tree = parsed ?? SnippetTemplateParser.parse(body)
        let usedKeys = Set(tree.fieldKeysInOrder)

        var byKey: [String: SnippetField] = [:]
        for field in fields where usedKeys.contains(field.key) {
            if byKey[field.key] == nil {
                byKey[field.key] = field
            }
        }

        // Сохраняем порядок явных полей по sortOrder, затем добавляем не настроенные в порядке появления в тексте.
        var ordered: [SnippetField] = fields
            .filter { usedKeys.contains($0.key) }
            .sorted {
                if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
                let lhsIdx = tree.fieldKeysInOrder.firstIndex(of: $0.key) ?? Int.max
                let rhsIdx = tree.fieldKeysInOrder.firstIndex(of: $1.key) ?? Int.max
                return lhsIdx < rhsIdx
            }

        var nextOrder = (ordered.map(\.sortOrder).max() ?? -1) + 1
        for key in tree.fieldKeysInOrder where byKey[key] == nil {
            let synthetic = SnippetField(
                key: key,
                label: key,
                type: .text,
                defaultValue: "",
                required: false,
                options: [],
                sortOrder: nextOrder
            )
            byKey[key] = synthetic
            ordered.append(synthetic)
            nextOrder += 1
        }
        return ordered
    }

    /// Нужно ли показывать интерактивную форму при срабатывании триггера (FR-1:
    /// если нет пользовательских полей, окно не показывается).
    func requiresInteractiveForm(using parsed: ParsedSnippetTemplate? = nil) -> Bool {
        guard kind == .template else { return false }
        let tree = parsed ?? SnippetTemplateParser.parse(body)
        return tree.hasUserFields
    }
}

enum SnippetStoreError: Error, Equatable {
    case unreadableArchive
    case emptyTrigger
    case triggerContainsWhitespace
    case duplicateCanonicalTrigger(existingID: UUID, existingTrigger: String)
    case invalidTemplateSyntax([SnippetTemplateDiagnostic])
}

extension Notification.Name {
    static let keyboopSnippetsChanged = Notification.Name("KeyboopSnippetsChanged")
    static let keyboopSnippetSharingRestricted = Notification.Name("KeyboopSnippetSharingRestricted")
}

protocol SnippetDraftSource: AnyObject {
    var hasSnippetDraft: Bool { get }
}

/// Хранилище сниппетов автозамены: триггер -> текст или динамический шаблон KB-004.
/// Сохраняет обратную совместимость со старыми ключами `snippetsOrdered` / `snippets`
/// и протоколом `PairListStore`.
final class SnippetStore {
    static let shared = SnippetStore()

    private let d: UserDefaults
    private let v2Key = "snippetsV2"
    private let legacyOrderedKey = "snippetsOrdered"
    private let legacyDictKey = "snippets"
    private let lock = NSLock()

    private(set) var archiveUnavailable = false
    private var savedArchive: Data?
    private let draftSources = NSHashTable<AnyObject>.weakObjects()
    private var orderedSnippets: [SnippetV2] = []
    private var byCanonical: [String: SnippetV2] = [:]

    init(defaults: UserDefaults = .standard) {
        self.d = defaults
        loadAndMigrateIfNeeded()
    }

    /// Канонический вид триггера: всегда латиница и нижний регистр,
    /// поэтому `!ee`, `!уу` и `!EE` считаются одним триггером.
    static func canonical(_ s: String) -> String {
        Keymap.convert(s, toCyrillic: false).lowercased()
    }

    private func loadAndMigrateIfNeeded() {
        lock.lock()
        defer { lock.unlock() }

        if d.object(forKey: v2Key) != nil {
            guard let raw = d.data(forKey: v2Key),
                  let decoded = try? JSONDecoder().decode([SnippetV2].self, from: raw),
                  decoded.allSatisfy({ $0.schemaVersion == SnippetV2.currentSchemaVersion }),
                  Set(decoded.map(\.id)).count == decoded.count else {
                archiveUnavailable = true
                return
            }
            orderedSnippets = normalizeOrder(decoded)
            savedArchive = raw
            rebuildIndex()
            return
        }

        // Одноразовая миграция V1 → V2 с сохранением порядка и содержимого старых сниппетов.
        let now = Date()
        guard let rawPairs = loadLegacyPairsLocked() else {
            archiveUnavailable = true
            return
        }
        var migrated: [SnippetV2] = []
        var seenCanonical = Set<String>()

        for (index, pair) in rawPairs.enumerated() {
            let trig = pair.0.trimmingCharacters(in: .whitespaces)
            guard !trig.isEmpty else { continue }
            let canon = Self.canonical(trig)
            // Старый стор при дублях держал активным первый, второй оставался в списке — помечаем дубль выключенным.
            let isFirst = seenCanonical.insert(canon).inserted
            migrated.append(SnippetV2(
                id: UUID(),
                trigger: trig,
                kind: .plain,
                body: pair.1,
                fields: [],
                sortOrder: index,
                enabled: isFirst,
                allowClipboard: false,
                isPrivate: false,
                createdAt: now,
                updatedAt: now,
                schemaVersion: SnippetV2.currentSchemaVersion
            ))
        }

        orderedSnippets = normalizeOrder(migrated)
        rebuildIndex()
        // The legacy values are also a recovery source. Publish only the new format during migration.
        if let encoded = try? JSONEncoder().encode(orderedSnippets) {
            d.set(encoded, forKey: v2Key)
            savedArchive = encoded
        }
    }

    private func loadLegacyPairsLocked() -> [(String, String)]? {
        if let value = d.object(forKey: legacyOrderedKey) {
            guard let rows = value as? [[String]], rows.allSatisfy({ $0.count >= 2 }) else { return nil }
            return rows.map { ($0[0], $0[1]) }
        }
        if let value = d.object(forKey: legacyDictKey) {
            guard let legacy = value as? [String: String] else { return nil }
            return legacy.keys.sorted().map { ($0, legacy[$0] ?? "") }
        }
        return []
    }

    private func normalizeOrder(_ list: [SnippetV2]) -> [SnippetV2] {
        list.enumerated().map { idx, item in
            var copy = item
            copy.sortOrder = idx
            return copy
        }
    }

    private func rebuildIndex() {
        var map: [String: SnippetV2] = [:]
        for item in orderedSnippets where item.enabled {
            let trig = item.trigger.trimmingCharacters(in: .whitespaces)
            guard !trig.isEmpty else { continue }
            let c = Self.canonical(trig)
            if map[c] == nil {
                map[c] = item
            }
        }
        byCanonical = map
    }

    private func persistV2Locked() {
        savedArchive = try? JSONEncoder().encode(orderedSnippets)
        if let savedArchive { d.set(savedArchive, forKey: v2Key) }
        // Поддерживаем также `snippetsOrdered` для обратной читаемости (без затирания при экспорте V2).
        // The legacy format has no disabled bit. Never turn a disabled import
        // into an active expansion when opening an older version of the app.
        d.set(orderedSnippets.filter(\.enabled).map { [$0.trigger, $0.body] }, forKey: legacyOrderedKey)
    }

    // MARK: - Runtime Lookup

    /// Поиск активного сниппета по набранному слову без учёта раскладки и регистра.
    func snippet(forTyped word: String) -> SnippetV2? {
        guard !word.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return byCanonical[Self.canonical(word)]
    }

    /// Обратно-совместимый поиск для статических `.plain`-сниппетов.
    func expansion(forTyped word: String) -> String? {
        guard let item = snippet(forTyped: word), item.kind == .plain else { return nil }
        return item.body
    }

    // MARK: - Rich V2 CRUD

    /// Inline editing updates existing records by identity. A blank or conflicting
    /// trigger is an unfinished draft. Only remove(id:) deletes a saved snippet.
    func syncInlineRows(_ rows: [(id: UUID?, trigger: String, body: String)]) -> [UUID?] {
        guard !archiveUnavailable else { return rows.map(\.id) }
        lock.lock()
        var index = Dictionary(uniqueKeysWithValues: orderedSnippets.indices.map { (orderedSnippets[$0].id, $0) })
        var active = byCanonical.mapValues(\.id)
        var assigned = rows.map(\.id)
        let now = Date()
        var changed = false
        for (i, row) in rows.enumerated() {
            let trigger = row.trigger.trimmingCharacters(in: .whitespaces)
            guard !trigger.isEmpty, trigger.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { continue }
            let canonical = Self.canonical(trigger)
            if let id = row.id {
                // A stale editor cannot recreate a deleted template as a public plain row.
                guard let position = index[id] else { continue }
                var item = orderedSnippets[position]
                if item.enabled, let owner = active[canonical], owner != id { continue }
                let body = item.kind == .plain && !item.isPrivate ? row.body : item.body
                guard item.trigger != trigger || item.body != body else { continue }
                if item.enabled {
                    active.removeValue(forKey: Self.canonical(item.trigger))
                    active[canonical] = id
                }
                item.trigger = trigger
                item.body = body
                item.updatedAt = now
                orderedSnippets[position] = item
            } else {
                guard active[canonical] == nil else { continue }
                let item = SnippetV2(trigger: trigger, body: row.body, sortOrder: orderedSnippets.count,
                                     createdAt: now, updatedAt: now)
                active[canonical] = item.id
                index[item.id] = orderedSnippets.count
                orderedSnippets.append(item)
                assigned[i] = item.id
            }
            changed = true
        }
        // A draft above a newer row can become valid later. Preserve the
        // editor's order only when it accounts for every current ID once.
        let positions = assigned.compactMap { $0.flatMap { index[$0] } }
        if positions.count == orderedSnippets.count, !positions.elementsEqual(orderedSnippets.indices),
           Set(positions).count == positions.count {
            orderedSnippets = normalizeOrder(positions.map { orderedSnippets[$0] })
            changed = true
        }
        if changed {
            rebuildIndex()
            persistV2Locked()
        }
        lock.unlock()
        if changed { NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self) }
        return assigned
    }

    func allSnippets() -> [SnippetV2] {
        lock.lock()
        defer { lock.unlock() }
        return orderedSnippets
    }

    private func checkedSnippetsLocked() throws -> [SnippetV2] {
        guard !archiveUnavailable, let savedArchive, savedArchive == d.data(forKey: v2Key)
        else { throw SnippetStoreError.unreadableArchive }
        return orderedSnippets
    }

    func syncSnippets() throws -> [SnippetV2] {
        try lock.withLock { try checkedSnippetsLocked() }
    }

    // Editors own their unfinished fields. Sync consults only a busy flag on
    // the main thread and never obtains draft text or keeps an editor alive.
    func registerDraftSource(_ editor: SnippetDraftSource) {
        precondition(Thread.isMainThread)
        draftSources.add(editor)
    }

    var hasSnippetDraft: Bool {
        precondition(Thread.isMainThread)
        return draftSources.allObjects.contains { ($0 as? SnippetDraftSource)?.hasSnippetDraft == true }
    }

    func replaceSyncedSnippets(_ updated: [SnippetV2], expected: [SnippetV2]) throws {
        try lock.withLock {
            guard try checkedSnippetsLocked() == expected, Set(updated.map(\.id)).count == updated.count
            else { throw SnippetStoreError.unreadableArchive }
            orderedSnippets = normalizeOrder(updated)
            rebuildIndex()
            persistV2Locked()
        }
        NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self)
    }

    func snippet(id: UUID) -> SnippetV2? {
        lock.lock()
        defer { lock.unlock() }
        return orderedSnippets.first { $0.id == id }
    }

    func conflictingActiveSnippet(forTrigger trigger: String, excludingID: UUID? = nil) -> SnippetV2? {
        let trimmed = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let targetCanon = Self.canonical(trimmed)
        lock.lock()
        defer { lock.unlock() }
        return orderedSnippets.first {
            $0.enabled && $0.id != excludingID && Self.canonical($0.trigger.trimmingCharacters(in: .whitespacesAndNewlines)) == targetCanon
        }
    }

    func upsert(_ snippet: SnippetV2) throws {
        guard !archiveUnavailable else { throw SnippetStoreError.unreadableArchive }
        var cleaned = snippet
        cleaned.trigger = snippet.trigger.trimmingCharacters(in: .whitespaces)
        cleaned.updatedAt = Date()
        cleaned.schemaVersion = SnippetV2.currentSchemaVersion

        guard !cleaned.trigger.isEmpty else {
            throw SnippetStoreError.emptyTrigger
        }
        guard cleaned.trigger.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw SnippetStoreError.triggerContainsWhitespace
        }

        var restricted = cleaned.isPrivate || cleaned.allowClipboard
        if cleaned.kind == .template {
            let parsed = SnippetTemplateParser.parse(cleaned.body)
            if !parsed.isValid {
                throw SnippetStoreError.invalidTemplateSyntax(parsed.diagnostics)
            }
            restricted = restricted || parsed.usesClipboard
        }

        lock.lock()
        if cleaned.enabled {
            let targetCanon = Self.canonical(cleaned.trigger)
            if let conflict = orderedSnippets.first(where: {
                $0.enabled && $0.id != cleaned.id && Self.canonical($0.trigger.trimmingCharacters(in: .whitespaces)) == targetCanon
            }) {
                lock.unlock()
                throw SnippetStoreError.duplicateCanonicalTrigger(existingID: conflict.id, existingTrigger: conflict.trigger)
            }
        }

        var withdraw = false
        if let idx = orderedSnippets.firstIndex(where: { $0.id == cleaned.id }) {
            let previous = orderedSnippets[idx]
            withdraw = restricted && !previous.isPrivate && !previous.allowClipboard
            cleaned.sortOrder = orderedSnippets[idx].sortOrder
            orderedSnippets[idx] = cleaned
        } else {
            cleaned.sortOrder = orderedSnippets.count
            orderedSnippets.append(cleaned)
        }
        orderedSnippets = normalizeOrder(orderedSnippets)
        rebuildIndex()
        persistV2Locked()
        lock.unlock()

        if withdraw { NotificationCenter.default.post(name: .keyboopSnippetSharingRestricted, object: self) }
        NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self)
    }

    func remove(id: UUID) {
        guard !archiveUnavailable else { return }
        lock.lock()
        let before = orderedSnippets.count
        orderedSnippets.removeAll { $0.id == id }
        guard orderedSnippets.count != before else {
            lock.unlock()
            return
        }
        orderedSnippets = normalizeOrder(orderedSnippets)
        rebuildIndex()
        persistV2Locked()
        lock.unlock()

        NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self)
    }

    func setEnabled(id: UUID, enabled: Bool) throws {
        guard !archiveUnavailable else { throw SnippetStoreError.unreadableArchive }
        lock.lock()
        guard let idx = orderedSnippets.firstIndex(where: { $0.id == id }) else {
            lock.unlock()
            return
        }
        var target = orderedSnippets[idx]
        if enabled {
            let targetCanon = Self.canonical(target.trigger.trimmingCharacters(in: .whitespaces))
            if let conflict = orderedSnippets.first(where: {
                $0.enabled && $0.id != id && Self.canonical($0.trigger.trimmingCharacters(in: .whitespaces)) == targetCanon
            }) {
                lock.unlock()
                throw SnippetStoreError.duplicateCanonicalTrigger(existingID: conflict.id, existingTrigger: conflict.trigger)
            }
        }
        target.enabled = enabled
        target.updatedAt = Date()
        orderedSnippets[idx] = target
        rebuildIndex()
        persistV2Locked()
        lock.unlock()

        NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self)
    }

    // MARK: - PairListStore compatibility (legacy inline editor / copyFromAutoreplace)

    func pairs() -> [(String, String)] {
        lock.lock()
        defer { lock.unlock() }
        return orderedSnippets.map { ($0.trigger, $0.body) }
    }

    func setAll(_ pairs: [(String, String)]) {
        guard !archiveUnavailable else { return }
        lock.lock()
        let existing = orderedSnippets
        var remainingByCanon: [String: [SnippetV2]] = [:]
        for item in existing {
            let c = Self.canonical(item.trigger.trimmingCharacters(in: .whitespaces))
            remainingByCanon[c, default: []].append(item)
        }

        let now = Date()
        var next: [SnippetV2] = []
        var seenCanon = Set<String>()

        for (index, raw) in pairs.enumerated() {
            let trig = raw.0.trimmingCharacters(in: .whitespaces)
            guard !trig.isEmpty else { continue }
            let c = Self.canonical(trig)
            let isFirst = seenCanon.insert(c).inserted

            if var queue = remainingByCanon[c], !queue.isEmpty {
                var matched = queue.removeFirst()
                remainingByCanon[c] = queue
                matched.trigger = trig
                // Не перетираем многострочное тело шаблона однострочным представлением, если
                // вызвано старым редактором и тело совпадает по первой строке или режиму.
                if matched.kind == .plain {
                    matched.body = raw.1
                }
                matched.sortOrder = index
                matched.enabled = isFirst ? matched.enabled : false
                matched.updatedAt = now
                next.append(matched)
            } else {
                next.append(SnippetV2(
                    id: UUID(),
                    trigger: trig,
                    kind: .plain,
                    body: raw.1,
                    fields: [],
                    sortOrder: index,
                    enabled: isFirst,
                    allowClipboard: false,
                    isPrivate: false,
                    createdAt: now,
                    updatedAt: now,
                    schemaVersion: SnippetV2.currentSchemaVersion
                ))
            }
        }

        orderedSnippets = normalizeOrder(next)
        rebuildIndex()
        persistV2Locked()
        lock.unlock()

        NotificationCenter.default.post(name: .keyboopSnippetsChanged, object: self)
    }
}
