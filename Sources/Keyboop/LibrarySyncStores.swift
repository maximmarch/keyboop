import Foundation

enum LibraryCategory: String, CaseIterable, Codable {
    case dictionary, snippets, profiles, settings
    var suffix: String { "." + rawValue + ".v1.json" }
}

// Wire types deliberately omit local activation of expansions, clipboard permission,
// profile prompts, display names, project selection and all unrelated preferences.
enum LibraryValue: Codable, Equatable {
    struct Snippet: Codable, Equatable {
        let trigger: String
        let kind: SnippetKind
        let body: String
        let fields: [SnippetField]

        init(_ source: SnippetV2) {
            trigger = source.trigger
            kind = source.kind
            body = source.body
            fields = source.fields
        }

        var safe: Bool {
            guard !trigger.isEmpty, safeText(trigger, limit: 128), !trigger.contains(where: \.isWhitespace),
                  safeText(body, limit: 32_768, multiline: true), fields.count <= 64 else { return false }
            let parsed = SnippetTemplateParser.parse(body)
            guard !parsed.usesClipboard else { return false }
            if kind == .plain { return fields.isEmpty }
            guard parsed.isValid, parsed.fieldKeysInOrder.count <= 64,
                  Set(fields.map(\.id)).count == fields.count, Set(fields.map(\.key)).count == fields.count,
                  parsed.tokens.allSatisfy({ token in
                      if case .builtin(let builtin) = token { return (builtin.format?.utf8.count ?? 0) <= 128 }
                      return true
                  }) else { return false }
            let keys = Set(parsed.fieldKeysInOrder)
            return fields.allSatisfy { field in
                keys.contains(field.key) && safeText(field.key, limit: 128) && safeText(field.label, limit: 512)
                    && safeText(field.defaultValue, limit: 4096, multiline: true) && (0...4096).contains(field.sortOrder)
                    && field.options.count <= 128 && field.options.allSatisfy { safeText($0, limit: 512) }
            }
        }
    }

    struct Profile: Codable, Equatable {
        let bundleID: String
        let category: VoiceContextCategory
        let noCapital: Bool?
        let noFinalPeriod: Bool?
        let enabled: Bool
    }

    case term(PersonalTerm)
    case snippet(Snippet)
    case profile(Profile)
    case option(Bool)

    // Only non-default values need records. Restoring a default sends a versioned
    // removal, so an unconfigured Mac cannot reset an existing preference on first sync.
    static let preferences = [
        "voiceNoCapital": false, "voiceNoFinalPeriod": false, "voiceNoEmDash": false,
        "voiceTrailingSpace": true, "voiceRemoveFillers": true, "voiceCollapseStutters": true,
        "voiceHudTop": false, "voiceHudIsland": false, "menuBarShowLanguage": true,
        "voiceSoundEnabled": true, "soundEnabled": true, "silentMode": false
    ]

    static func valid(key: String, value: Self?, in category: LibraryCategory) -> Bool {
        switch category {
        case .dictionary, .snippets:
            guard UUID(uuidString: key)?.uuidString == key else { return false }
        case .profiles:
            guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { return false }
        case .settings:
            guard preferences[key] != nil else { return false }
        }
        guard let value else { return true }
        switch (category, value) {
        case (.dictionary, .term(let term)):
            return term.id.uuidString == key && (try? term.normalized()) == term
                && (term.bundleID.isEmpty || validBundleID(term.bundleID))
                && [term.heard, term.spelling, term.project].allSatisfy { safeText($0, limit: 1024) }
        case (.snippets, .snippet(let snippet)): return snippet.safe
        case (.profiles, .profile(let profile)):
            let id = profile.bundleID
            return validBundleID(id) && id == id.lowercased() && PredictionSyncLedger.key(id) == key
        case (.settings, .option(let value)): return preferences[key] != value
        default: return false
        }
    }

    private static func validBundleID(_ value: String) -> Bool {
        safeText(value, limit: 255) && value.contains(".") && !value.hasPrefix(".") && !value.hasSuffix(".")
            && !value.contains("..") && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45
            }
    }

    // Guard obvious credentials, service locations and local paths even inside
    // ordinary prose. Free text still requires the owner's review before opt-in.
    private static let sensitive = try? NSRegularExpression(pattern: #"""
        (?ix)
          private\s+key-----
        | \b(?:authorization\s*:\s*\S|bearer\s+\S|basic\s+[a-z0-9+/_=-]{8,})
        | \b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[a-z0-9_-]{10,}
        | \b(?:api[_-]?key|password|secret|token)\s*[:=]\s*\S
        | (?:https?|file|smb|ssh|s?ftp|wss?|grpcs?)://
        | \b(?:localhost|(?:[0-9]{1,3}\.){3}[0-9]{1,3})(?=[/:])
        | \[[0-9a-f:]{2,48}\]:[0-9]
        | \b[a-z][a-z0-9.-]{0,252}:[0-9]{2,5}\b
        | \b[a-z][a-z0-9.-]{0,252}\.[a-z]{2,}/(?:api|v[0-9]+)\b
        | ~/|/(?:users|home|root|private|volumes|library|applications|tmp|var|etc|opt|usr)/
        """#)

    private static func safeText(_ value: String, limit: Int, multiline: Bool = false) -> Bool {
        guard value.utf8.count <= limit, value.unicodeScalars.allSatisfy({ scalar in
            (multiline && (scalar == "\n" || scalar == "\t" || scalar == "\r")) ||
                !CharacterSet.controlCharacters.contains(scalar)
        }) else { return false }
        guard let sensitive else { return false }
        return sensitive.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil
    }
}

struct LibrarySyncStores {
    let dictionary: PersonalDictionary
    let snippets: SnippetStore
    let profiles: VoiceContextProfileStore

    struct Snapshot: Equatable {
        var values = [String: LibraryValue]()
        var excluded = Set<String>()
        var terms = [PersonalTerm]()
        var snippets = [SnippetV2]()
        var profiles = [String: VoiceContextRule]()

        mutating func include(_ key: String, _ value: LibraryValue, in category: LibraryCategory) {
            if LibraryValue.valid(key: key, value: value, in: category) { values[key] = value }
            else { excluded.insert(key) }
        }

        // Parse templates, inspect free text and hash profile IDs on the worker,
        // outside the input path and outside the snippet store's lock.
        func checked() -> Self {
            var result = self
            for term in terms { result.include(term.id.uuidString, .term(term), in: .dictionary) }
            for snippet in snippets {
                let key = snippet.id.uuidString
                guard !snippet.isPrivate, !snippet.allowClipboard else { result.excluded.insert(key); continue }
                result.include(key, .snippet(.init(snippet)), in: .snippets)
            }
            for (key, rule) in profiles {
                let profile = LibraryValue.Profile(bundleID: key, category: rule.category, noCapital: rule.noCapitalOverride,
                    noFinalPeriod: rule.noFinalPeriodOverride, enabled: rule.enabled)
                result.include(PredictionSyncLedger.key(key), .profile(profile), in: .profiles)
            }
            return result
        }

        func permits(_ incoming: LibraryValue?, for key: String) -> Bool {
            guard !excluded.contains(key) else { return false }
            guard case .profile(let existing) = values[key], let original = profiles[existing.bundleID],
                  !original.customPrompt.isEmpty else { return true }
            // Don't erase, or remotely reactivate, a locally authored prompt.
            guard case .profile(let profile) = incoming else { return false }
            return !profile.enabled || profile.category == .general || (original.enabled && original.category != .general)
        }
    }

    func snapshot(_ category: LibraryCategory, defaults: UserDefaults) throws -> Snapshot {
        var snapshot = Snapshot()
        switch category {
        case .dictionary:
            snapshot.terms = try dictionary.syncEntries()
        case .snippets:
            snapshot.snippets = try snippets.syncSnippets()
        case .profiles:
            snapshot.profiles = try profiles.syncRules()
        case .settings:
            for (key, initial) in LibraryValue.preferences {
                guard let raw = defaults.object(forKey: key) else { continue }
                guard let value = raw as? Bool, CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID()
                else { throw CocoaError(.fileReadCorruptFile) }
                if value != initial { snapshot.values[key] = .option(value) }
            }
        }
        return snapshot
    }

    // Apply one checked batch per store, preserving the ordering of local items.
    func install(_ values: [String: LibraryValue], in category: LibraryCategory, expected: Snapshot,
                 defaults: UserDefaults) throws {
        let changed = Set(values.keys).union(expected.values.keys).filter { values[$0] != expected.values[$0] }
        guard !changed.isEmpty else { return }

        switch category {
        case .dictionary:
            let existing = expected.terms.map { $0.id.uuidString }
            var result = expected.terms.compactMap { term -> PersonalTerm? in
                guard changed.contains(term.id.uuidString) else { return term }
                guard case .term(let replacement) = values[term.id.uuidString] else { return nil }
                return replacement
            }
            for key in changed.subtracting(existing).sorted() {
                if case .term(let term) = values[key] { result.append(term) }
            }
            try dictionary.replaceSyncedEntries(result)
        case .snippets:
            func item(_ key: String, previous: SnippetV2?) -> SnippetV2? {
                guard changed.contains(key) else { return previous }
                guard let id = UUID(uuidString: key), case .snippet(let incoming) = values[key] else { return nil }
                return SnippetV2(id: id, trigger: incoming.trigger, kind: incoming.kind, body: incoming.body,
                                 fields: incoming.fields, enabled: false, createdAt: previous?.createdAt ?? Date())
            }
            var result = expected.snippets.compactMap { item($0.id.uuidString, previous: $0) }
            let additions = changed.subtracting(expected.snippets.map { $0.id.uuidString })
            result += additions.sorted().compactMap { item($0, previous: nil) }
            try snippets.replaceSyncedSnippets(result, expected: expected.snippets)
        case .profiles:
            var result = expected.profiles
            for digest in changed {
                guard case .profile(let profile) = values[digest] else {
                    if case .profile(let old) = expected.values[digest] { result[old.bundleID] = nil }
                    continue
                }
                let key = profile.bundleID
                let builtin = VoiceContextProfileStore.builtInDefaults.first { $0.id == key }
                // appName can be interpolated into an AI prompt. Only a
                // locally known name may cross that boundary.
                result[key] = VoiceContextRule(id: key, appName: result[key]?.appName ?? builtin?.appName ?? "",
                    category: profile.category, noFinalPeriodOverride: profile.noFinalPeriod,
                    noCapitalOverride: profile.noCapital, customPrompt: result[key]?.customPrompt ?? "", enabled: profile.enabled)
            }
            try profiles.replaceSyncedRules(result, expected: expected.profiles)
        case .settings:
            for key in changed {
                guard let initial = LibraryValue.preferences[key] else { throw CocoaError(.fileReadCorruptFile) }
                if case .option(let value) = values[key] { defaults.set(value, forKey: key) }
                else { defaults.set(initial, forKey: key) }
            }
        }
    }
}
