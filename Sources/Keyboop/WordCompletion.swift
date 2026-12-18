import AppKit
import ApplicationServices
import Carbon

final class WordCompletion {
    typealias Trigger = PredictionDecision.Trigger

    private struct Field {
        let element: AXUIElement
        let pid: pid_t
        let position: Int
        let length: Int
        let before: String
        let after: String
        let startsAtFieldStart: Bool
        let endsAtFieldEnd: Bool
        let geometry: CaretLocator.Geometry
        var bounds: CGRect { geometry.rect }
        let viewport: CGRect?

        func matches(_ other: Field) -> Bool {
            pid == other.pid && position == other.position
                && startsAtFieldStart == other.startsAtFieldStart && endsAtFieldEnd == other.endsAtFieldEnd
                && before.utf16.elementsEqual(other.before.utf16) && after.utf16.elementsEqual(other.after.utf16)
                && CFEqual(element, other.element)
        }

        func matchesInfill(_ other: Field) -> Bool {
            length == other.length && matches(other)
        }

        func hasSameLayout(as other: Field) -> Bool {
            bounds == other.bounds && viewport == other.viewport && geometry.font == other.geometry.font
        }
    }

    private struct ReplyContext {
        let host: ReplyMessageReader.Host
        let source: ReplyMessageReader.Source

        func matches(_ field: Field, request: WordCompletionRequest) -> Bool {
            guard AppSettings.shared.predictionReplyContextEnabled else { return false }
            let current = WordCompletion.replySource(in: field, host: host,
                allowOCR: source.usedOCR && AppSettings.shared.predictionReplyOCREnabled, previous: source, request: request)
            return source.matches(current)
        }
    }

    private static func replySource(in field: Field, host: ReplyMessageReader.Host, allowOCR: Bool,
                                    previous: ReplyMessageReader.Source? = nil, request: WordCompletionRequest) -> ReplyMessageReader.Source? {
        if host == .browser, let bid = NSRunningApplication(processIdentifier: field.pid)?.bundleIdentifier,
           WebsiteContextProvider.shared.blocksPrivateReplyContext(in: bid) { return nil }
        return ReplyMessageReader.read(host: host, editor: field.element, pid: field.pid, position: field.position,
                                length: field.length, caret: field.bounds, allowOCR: allowOCR,
                                allowPrivateBrowser: false,
                                previous: previous, cancelled: { request.isCancelled || !AppSettings.shared.predictionReplyContextEnabled })
    }

    /// Custom terms remain local to the app, project and browser context that
    /// supplied them, including during partial typing and deferred acceptance.
    private struct DictionaryContext {
        let scope: WebsiteContextProvider.LearningScope
        let revision = PersonalDictionary.shared.revision

        var isCurrent: Bool {
            PersonalDictionary.shared.revision == revision &&
                WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope
        }

        func completion(for prefix: String) -> String? {
            PersonalDictionary.shared.snapshot(for: scope.bundleID).completion(for: prefix)
        }
    }

    /// Capture these inexpensive identities on the command, before the first
    /// asynchronous AX read. A tab change need not change the process or text.
    private struct Binding: Equatable {
        let pid: pid_t
        let scope: WebsiteContextProvider.LearningScope
        let focus = TextReplacer.Target.currentGeneration.focus
        let observer = TextReplacer.Target.observedEditor

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && lhs.scope == rhs.scope && lhs.focus == rhs.focus
        }

        var isCurrent: Bool {
            focus == TextReplacer.Target.currentGeneration.focus &&
                (observer == nil || observer?.afterKey() != nil) &&
                WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope
        }
    }

    private struct Command {
        let binding: Binding
        let completion: Bool
        let nextWord: Bool
        let infill: Bool

        func trigger(in field: Field) -> Trigger? {
            if let first = field.after.first, !first.isNewline { return infill ? .infill : nil }
            if field.before.last?.isWhitespace == true { return nextWord ? .nextWord : nil }
            return completion ? .completion(useContext: nextWord) : nil
        }
    }

    private struct Suggestion {
        var field: Field
        let trigger: Trigger
        let prefix: String
        var suffix: String
        let inputSource: String
        var replyContext: ReplyContext? = nil
        var dictionaryContext: DictionaryContext? = nil
        var usesTerm = false
        var binding: Binding?
        var alternatives: [String] = []
        var alternativeSources: [PredictionTelemetry.Source] = []
        var choice: Int?
        var marker: String {
            guard let choice, alternatives.count > 1 else { return "" }
            return "  \(choice + 1)/\(alternatives.count)"
        }
        var isCurrent: Bool {
            binding?.isCurrent != false && (!usesTerm || dictionaryContext?.isCurrent == true)
        }
        var displayedSuffix = ""
        var typedRevision = ""
        var usageLanguage: PredictionUsage.Language?
        var telemetryAttribution: PredictionTelemetry.SourceAttribution? = nil
        var currentSource: PredictionTelemetry.Source = .none
        var modelCategory: PredictionTelemetry.ModelCategory = .none
        var telemetryLanguage: PredictionTelemetry.Language? = nil
        var telemetryCorrelationID: UInt64? = nil
        var readyUptime: TimeInterval? = nil
        var usesUnifiedRanker: Bool = false
    }

    enum InvalidationReason {
        case unknown
        case typingCancelled
        case accepted
        case superseded
        case dismissedEsc
    }

    enum Insertion {
        case confirmed(prefix: String, suffix: String)
        case confirmedInfill
        case unconfirmed
    }

    private let worker = DispatchQueue(label: "ru.keyboop.word-completion", qos: .userInitiated)
    private let renderPreview: ((String) -> Bool)?
    private let policyProvider: () -> PredictionDecision.Policy

    init(renderPreview: ((String) -> Bool)? = nil,
         policyProvider: @escaping () -> PredictionDecision.Policy = { PredictionDecision.Policy.localCurrent() }) {
        self.renderPreview = renderPreview
        self.policyProvider = policyProvider
    }
    private func resolvedPolicy(for trigger: Trigger, before rawBefore: String) -> PredictionDecision.Policy {
        policyProvider().resolved(for: trigger, before: rawBefore)
    }
    private var accessibilityRequestedPID: pid_t?
    private lazy var localModel = PredictiveLocalModel()
    private var glossaryIndex = (text: "", index: PredictionReferenceIndex(glossary: ""))
    // Worker-only identity for the field receiving consecutive model requests.
    private var inferenceContext: (pid: pid_t, element: AXUIElement, source: String, id: UUID)?
    private lazy var index: WordCompletionIndex = {
        let words = LayoutData.shared.wordsRu.union(LayoutData.shared.wordsEn)
        if let resources = Bundle.main.resourceURL, let index = try? CompletionVocabulary.index(words: words, resources: resources) {
            return index
        }
        return WordCompletionIndex(words: words)
    }()
    private lazy var nextWordIndex: NextWordIndex? = {
        if let resources = Bundle.main.resourceURL,
           let loaded = try? NextWordIndex.load(in: resources) {
            return loaded
        }
        guard let url = Bundle.main.url(forResource: "next_words", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(NextWordIndex.self, from: data)
    }()
    private lazy var infillWords: [String: String] = {
        guard let url = Bundle.main.url(forResource: "infill_words", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()
    // Loaded lazily off the key-event thread on worker; degrades cleanly to .unavailable if missing/corrupt.
    private lazy var morphology: RussianMorphology = RussianMorphology.loadDefault()

    // Warm immutable bundled data on its owning queue, without inspecting a
    // field, fetching history or requesting a model connection.
    func prepareIndexes(for preferences: AppSettings.SuggestionPreferences) {
        guard PredictionDecision.shouldPrepareIndexes(completion: preferences.completion, next: preferences.next,
                paused: preferences.paused, manual: preferences.manual) else { return }
        let next = preferences.next
        worker.async { [weak self] in
            guard let self else { return }
            _ = self.index
            if next {
                _ = self.nextWordIndex
                _ = self.morphology
            }
        }
    }
    // State owned by main. The worker only sees each request's cancellation flag.
    private var stabilizer = PredictionRanker.DisplayStabilizer()
    private var stabilizerRequestCounter: UInt64 = 0
    private var activeStabilizerRequestID: UInt64 = 0
    private var request: WordCompletionRequest?
    private var lookupBinding: Binding?
    private var manualLookup: Binding?
    private var originLanguage: PredictionUsage.Language?
    private var queuedCommands = 0
    private var pendingCycles = 0
    private var debounce: DispatchWorkItem?
    private var suggestion: Suggestion?
    private var typingTrigger: Trigger?
    private var keyLookup: WordCompletionRequest?
    private var preparedNextWord: String?
    private var lastUsageKeyTime: TimeInterval?
    private struct UndoObservation {
        let id = UUID()
        let original: Field
        let rightLimit: Int
        let language: PredictionUsage.Language
        let saved: Int
        let acceptedUptime: TimeInterval
        let acceptedAt = Date()
        let telemetryToken: PredictionTelemetry.UndoToken?
    }
    private var pendingUndo: UndoObservation?
    private var undoAtKeyDown: UndoObservation?
    private var undoRead: WordCompletionRequest?
    private struct TypedTail {
        let original: Suggestion
        var typed: String
    }
    private var deferredAccept: (() -> Void)?
    private var pendingTail: TypedTail?
    private var keySeed: TypedTail?
    private var overlay: NSPanel?
    private let telemetry = PredictionTelemetry.SessionTracker(store: .shared)
    private var activeOpportunityID: UInt64?
    private var activeOpportunityTrigger: PredictionTelemetry.Trigger = .auto
    private var escProbeActive = false
    private var didObserveAllowedTyping = false
    var hasSuggestion: Bool { suggestion != nil || pendingTail != nil }
    // Automatic punctuation would invalidate the pending field before a
    // cold model can answer, or silently replace a visible completion.
    var defersAutomaticProofreading: Bool { request != nil || hasSuggestion }
    var canDismiss: Bool {
        let dismissable: Bool
        if let visible = suggestion ?? pendingTail?.original { dismissable = visible.isCurrent }
        else { dismissable = manualLookup?.isCurrent == true }
        if dismissable { escProbeActive = true }
        return dismissable
    }

    private struct PersonalAnchor {
        let field: Field
        let session: UInt64
    }
    private struct PersonalEditor: Equatable {
        let pid: pid_t
        let element: AXUIElement
        init(_ field: Field) { pid = field.pid; element = field.element }
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && CFEqual(lhs.element, rhs.element)
        }
    }
    private typealias PersonalTail = PersonalPredictionTail<PersonalEditor>
    private var personalTail: PersonalTail?
    private var learningScope: WebsiteContextProvider.LearningScope?
    private(set) var personalLearningEnabled = false
    private var separateLearning = false
    private var style = PredictionStyle() // worker only
    private var learning = PendingPredictionLearning<PersonalAnchor>()
    private var learningEpoch: UInt64 = 0
    private var didPassPersonalKey = false
    private var manuallyTyped = ""
    private var manualBoundary: UInt64 = 0
    private var personalForward = ""

    func invalidate() {
        let reason: InvalidationReason = escProbeActive ? .dismissedEsc : .unknown
        invalidate(reason: reason)
    }

    func dismissByEscape() {
        invalidate(reason: .dismissedEsc)
    }

    func invalidate(reason: InvalidationReason) {
        escProbeActive = false
        clearRequest(reason: reason)
        keySeed = nil
        if overlay?.isVisible == true { overlay?.orderOut(nil) }
    }

    func cancelPostShowTracking() {
        telemetry.recordFocusLossOrSilence()
        activeOpportunityID = nil
    }

    func resetInferenceContext() {
        lastUsageKeyTime = nil
        pendingUndo = nil
        undoRead?.cancel()
        invalidate(reason: .unknown)
        telemetry.recordFocusLossOrSilence()
        activeOpportunityID = nil
        cancelPersonalLearningContext()
        worker.async { [weak self] in self?.inferenceContext = nil }
    }

    func configurePersonalLearning(_ enabled: Bool) {
        let separate = enabled && AppSettings.shared.predictionAppStyleEnabled
        guard enabled != personalLearningEnabled || separate != separateLearning else { return }
        separateLearning = separate
        personalLearningEnabled = enabled
        PersonalPredictionStore.shared.setEnabled(enabled)
        resetPersonalStyle()
    }

    func resetPersonalStyle() {
        worker.async { [weak self] in self?.style.reset() }
        resetInferenceContext()
    }

    func cancelPersonalLearningContext() {
        learningEpoch &+= 1
        learning.cancel()
        personalTail = nil
        learningScope = nil
        manuallyTyped = ""
        personalForward = ""
    }

    private func enterLearningScope(_ scope: WebsiteContextProvider.LearningScope?) {
        guard scope != learningScope else { return }
        cancelPersonalLearningContext()
        learningScope = scope
    }

    private static func observation(_ word: String, in field: Field, following: String = "",
                                    tail: PersonalTail?) -> PersonalPredictionObservation? {
        let start = field.position - following.utf16.count - word.utf16.count - 1
        let context = tail?.context(editor: PersonalEditor(field), start: start) ?? []
        let observation = PersonalPredictionObservation.manual(word, in: field.before, startsAtFieldStart: field.startsAtFieldStart,
                                                               followedBy: following, confirmedContext: context)
        return observation?.excludingReservedWords(PersonalDictionary.shared.reservesForLearning)
    }

    private func cacheScope(for field: Field, source: String) -> UUID {
        if let context = inferenceContext, context.pid == field.pid, context.source == source,
           CFEqual(context.element, field.element) { return context.id }
        let id = UUID()
        inferenceContext = (field.pid, field.element, source, id)
        return id
    }

    private static func telemetryTask(for trigger: Trigger) -> PredictionTelemetry.Task {
        switch trigger {
        case .completion: return .completion
        case .nextWord: return .nextWord
        case .infill: return .infill
        }
    }

    private static func telemetrySource(for origin: PredictionDecision.Origin?) -> PredictionTelemetry.Source {
        guard let origin else { return .none }
        return PredictionTelemetry.Source(rawValue: origin.rawValue) ?? .none
    }

    private static func telemetryAttribution(for attribution: PredictionDecision.SourceAttribution?) -> PredictionTelemetry.SourceAttribution? {
        guard let attribution else { return nil }
        let sources = attribution.agreeing.compactMap { PredictionTelemetry.Source(rawValue: $0.rawValue) }
        return PredictionTelemetry.Source.attribute(sources)
    }

    private static func telemetryModelCategory(modelID: String?, hasAPIKey: Bool) -> PredictionTelemetry.ModelCategory {
        if !hasAPIKey && modelID == nil { return .externalServer }
        return PredictionTelemetry.ModelCategory.classify(modelID: modelID, usesExternalServer: false, enabled: true)
    }

    static func resolveConfidenceProfile(
        modelID: String?,
        policy: PredictionDecision.Policy,
        trigger: Trigger,
        language: PredictionTelemetry.Language,
        isManagedBuiltInLocalServer: Bool
    ) -> PredictiveLocalModel.ActiveConfidenceProfile {
        let policyKind: PredictiveLocalModel.PolicyKind
        if !isManagedBuiltInLocalServer {
            policyKind = .legacy
        } else {
            switch policy.mode {
            case .legacy: policyKind = .legacy
            case .weightedConfidence: policyKind = .weightedConfidence
            case .unifiedRanker: policyKind = .unifiedRanker
            }
        }
        let taskKind: PredictiveLocalModel.TaskKind
        switch trigger {
        case .completion: taskKind = .completion
        case .nextWord: taskKind = .nextWord
        case .infill: taskKind = .infill
        }
        let langKind: PredictiveLocalModel.LanguageKind
        switch language {
        case .ru: langKind = .ru
        case .en: langKind = .en
        case .mixed: langKind = .mixed
        case .other: langKind = .other
        }
        return PredictiveLocalModel.ConfidenceProfileResolver.resolve(
            modelID: modelID,
            policyKind: policyKind,
            task: taskKind,
            language: langKind
        )
    }

    private static func stabilizerNowMS() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    private static func stabilizerContextBinding(
        field: Field,
        binding: Binding?,
        dictionary: DictionaryContext?
    ) -> PredictionRanker.DisplayStabilizer.ContextBinding {
        let fieldID = String(CFHash(field.element))
        let tabID = binding.map { "\($0.focus):\(String(describing: $0.scope))" } ?? "focus:\(TextReplacer.Target.currentGeneration.focus)"
        let dictScope = dictionary.map { "\($0.scope.bundleID):\($0.revision)" } ?? "default"
        return PredictionRanker.DisplayStabilizer.ContextBinding(
            appID: "\(field.pid)",
            fieldID: fieldID,
            tabID: tabID,
            dictionaryScopeID: dictScope
        )
    }

    private func clearRequest(reason: InvalidationReason = .unknown) {
        let stabilizerReason: PredictionRanker.DisplayStabilizer.InvalidationReason
        switch reason {
        case .dismissedEsc: stabilizerReason = .escapeDismissed
        case .typingCancelled: stabilizerReason = .divergentTyping
        case .accepted: stabilizerReason = .delayedTabAccepted
        case .superseded: stabilizerReason = .contextMismatch
        case .unknown: stabilizerReason = .tabOrWindowSwitch
        }
        _ = stabilizer.invalidate(stabilizerReason)
        // The tap has already consumed these switches. If cancelled before
        // display, charge their actions without claiming a successful cycle.
        let outstanding = manualLookup == nil ? pendingCycles : 1 + queuedCommands
        chargeUnshown(outstanding, language: suggestion?.usageLanguage ?? originLanguage,
                      suggestion: suggestion)
        if let oppID = activeOpportunityID {
            switch reason {
            case .dismissedEsc:
                telemetry.recordDismissEsc(correlationID: oppID)
                activeOpportunityID = nil
            case .typingCancelled:
                telemetry.recordUnshownOutcome(.typingCancelled, correlationID: oppID, isLate: true)
                activeOpportunityID = nil
            case .unknown:
                telemetry.recordFocusLossOrSilence(correlationID: oppID)
                activeOpportunityID = nil
            case .accepted, .superseded:
                break
            }
        }
        request?.cancel()
        request = nil
        lookupBinding = nil
        manualLookup = nil
        originLanguage = nil
        queuedCommands = 0
        pendingCycles = 0
        debounce?.cancel()
        debounce = nil
        typingTrigger = nil
        keyLookup = nil
        preparedNextWord = nil
        suggestion = nil
        pendingTail = nil
        deferredAccept = nil
    }

    // The event tap calls these around a physical key. Only input that survives all hotkeys,
    // layout fixes and snippet handling reaches continueTyping.
    func beginUsageAcceptance() {
        escProbeActive = false
        lastUsageKeyTime = ProcessInfo.processInfo.systemUptime
        pendingUndo = nil
        undoRead?.cancel()
    }

    func beginKeyDown() {
        escProbeActive = false
        didObserveAllowedTyping = false
        telemetry.recordNextKeyTiming(at: ProcessInfo.processInfo.systemUptime)
        lastUsageKeyTime = nil
        undoRead?.cancel()
        undoRead = nil
        undoAtKeyDown = pendingUndo
        pendingUndo = nil
        didPassPersonalKey = false
        keySeed = pendingTail ?? suggestion.map { TypedTail(original: $0, typed: "") }
        if typingTrigger != nil, keySeed == nil {
            keyLookup = request
        } else {
            clearRequest(reason: keySeed != nil ? .superseded : .unknown)
        }
    }

    func endKeyDown() {
        undoAtKeyDown = nil
        // A shortcut, edit or navigation key never advances a pending text lookup.
        if let keyLookup, request === keyLookup { invalidate(reason: .typingCancelled) }
        if !didObserveAllowedTyping && (keySeed != nil || suggestion == nil) {
            telemetry.recordFocusLossOrSilence()
            if suggestion == nil && pendingTail == nil { activeOpportunityID = nil }
        }
        if personalLearningEnabled && !didPassPersonalKey { cancelPersonalLearningContext() }
        keySeed = nil
        if suggestion == nil && pendingTail == nil && overlay?.isVisible == true { overlay?.orderOut(nil) }
    }

    // Called only for letters and a plain space that the engine lets through to the editor.
    func observePersonalInput(_ text: String, scope: WebsiteContextProvider.LearningScope,
                              isEligible: @escaping () -> Bool) {
        guard personalLearningEnabled else { return }
        enterLearningScope(scope)
        didPassPersonalKey = true
        let boundary = text == " "
        let typedWord = boundary ? manuallyTyped : ""
        if boundary {
            manuallyTyped = ""
            manualBoundary &+= 1
        } else if manuallyTyped.count <= 32 {
            manuallyTyped.append(text)
        }

        let pending = learning.pending
        guard pending != nil || (1...32).contains(typedWord.count) else { return }
        if pending != nil {
            personalForward += text
            if personalForward.utf16.count > 128 {
                learning.cancel()
                personalForward = ""
            }
        }
        let appended = personalForward
        let epoch = learningEpoch
        let boundaryNumber = manualBoundary
        // Allow the editor to process the physical key and the existing boundary corrections.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(boundary ? 80 : 20)) { [weak self] in
            guard let self, self.learningEpoch == epoch, isEligible(),
                  let session = PersonalPredictionStore.shared.session,
                  let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == scope.bundleID else { return }
            let pid = front.processIdentifier
            let tail = self.personalTail
            let verifiesPending = pending?.anchor.session == session && !appended.isEmpty &&
                self.learning.pending?.observation.id == pending?.observation.id && self.personalForward == appended
            let checksWord = (1...32).contains(typedWord.count) && self.manualBoundary == boundaryNumber
            let laterTyping = checksWord ? self.manuallyTyped : ""
            guard verifiesPending || checksWord else { return }
            self.worker.async { [weak self] in
                let current = Self.readField(pid: pid)
                let forwardConfirmed = verifiesPending && Self.matchesPersonalAdvance(from: pending?.anchor.field,
                                                                                        to: current, text: appended)
                let word = current.flatMap { field -> PersonalPredictionObservation? in
                    guard checksWord, field.after.isEmpty || field.after.first?.isNewline == true else { return nil }
                    return Self.observation(typedWord, in: field, following: laterTyping, tail: tail)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.learningEpoch == epoch, isEligible() else { return }
                    if verifiesPending, let pending, self.personalForward == appended,
                       self.learning.pending?.observation.id == pending.observation.id {
                        self.personalForward = ""
                        if let accepted = self.learning.advance(pending.observation.id, verified: forwardConfirmed) {
                            self.savePersonalObservation(accepted, session: session, scope: scope)
                        }
                    }
                    if checksWord, self.manualBoundary == boundaryNumber {
                        guard let word, let current else { self.personalTail = nil; return }
                        self.personalTail = PersonalTail(editor: PersonalEditor(current),
                            end: current.position - laterTyping.utf16.count, observation: word)
                        self.savePersonalObservation(word, session: session, scope: scope)
                    }
                }
            }
        }
    }

    private static func matchesPersonalAdvance(from anchor: Field?, to current: Field?, text: String) -> Bool {
        guard let anchor, let current, anchor.pid == current.pid, CFEqual(anchor.element, current.element) else { return false }
        return PredictionPhrase.matchesEdit(before: anchor.before, after: anchor.after, inserted: text,
                                            position: anchor.position, newBefore: current.before, newAfter: current.after,
                                            newPosition: current.position)
    }

    private func savePersonalObservation(_ observation: PersonalPredictionObservation, session: UInt64,
                                         scope: WebsiteContextProvider.LearningScope) {
        guard observation.word.count >= 2 else { return }
        let separate = separateLearning
        worker.async { [weak self] in
            // A word can become private between verification and this queued save.
            guard separate == AppSettings.shared.predictionAppStyleEnabled,
                  WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope,
                  let safe = observation.excludingReservedWords(PersonalDictionary.shared.reservesForLearning) else { return }
            if separate {
                guard PersonalPredictionStore.shared.session == session else { return }
                self?.style.record(safe, in: scope.bundleID, session: session)
            } else {
                PersonalPredictionStore.shared.record(safe, session: session)
            }
        }
    }

    func continueTyping(_ characters: String, isEligible: @escaping (Trigger) -> Bool) -> Bool {
        guard !characters.isEmpty else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let eligibleForTyping = isEligible(.completion(useContext: false)) || isEligible(.nextWord)
        if eligibleForTyping {
            let typedLang = PredictionTelemetry.Language.classify(before: characters)
            telemetry.recordTypedCharacters(count: characters.count, language: typedLang)
        }
        guard var tail = keySeed, !tail.original.trigger.isInfill,
              tail.original.isCurrent,
              isEligible(tail.original.trigger) else {
            if eligibleForTyping {
                didObserveAllowedTyping = true
                telemetry.observeAllowedCharacter(characters, at: now)
            }
            return false
        }
        didObserveAllowedTyping = true
        tail.typed += characters
        guard let remainder = PredictionPhrase.remaining(tail.original.suffix, afterTyping: tail.typed) else {
            if tail.original.usesUnifiedRanker {
                _ = stabilizer.invalidate(.divergentTyping)
            }
            telemetry.observeAllowedCharacter(characters, at: now)
            return false
        }
        if tail.original.usesUnifiedRanker {
            _ = stabilizer.handleTypedText(characters, nowMS: now * 1000.0)
        }
        if let oppID = tail.original.telemetryCorrelationID {
            telemetry.recordPartialTyped(correlationID: oppID, characters: characters, newRemainder: remainder, at: now)
        }
        keySeed = nil
        pendingTail = tail
        let current = WordCompletionRequest()
        request = current
        let expected = tail
        worker.asyncAfter(deadline: .now() + .milliseconds(15)) { [weak self] in
            var advanced = Self.readAdvanced(expected.original, inserted: expected.typed, remainder: remainder, request: current)
            advanced?.usageLanguage = expected.original.usageLanguage
            advanced?.telemetryCorrelationID = expected.original.telemetryCorrelationID
            advanced?.telemetryAttribution = expected.original.telemetryAttribution
            advanced?.currentSource = expected.original.currentSource
            advanced?.modelCategory = expected.original.modelCategory
            advanced?.telemetryLanguage = expected.original.telemetryLanguage
            let next = advanced
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === current else { return }
                self.pendingTail = nil
                let accept = self.deferredAccept
                self.deferredAccept = nil
                guard let next, self.present(next, request: current, isEligible: { isEligible(next.trigger) }) else {
                    self.invalidate(reason: .unknown)
                    return
                }
                // A queued Tab refers to the previously visible text. A personal
                // term that just superseded it must first be shown to the user.
                if next.suffix == remainder { accept?() }
            }
        }
        return true
    }

    private func present(_ candidate: Suggestion, request: WordCompletionRequest, isEligible: @escaping () -> Bool) -> Bool {
        guard !AppSettings.shared.predictionPaused, !IsSecureEventInputEnabled(),
              isEligible(), candidate.isCurrent, Self.keyboardLayoutID() == candidate.inputSource,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == candidate.field.pid else {
            PredictionDiagnostic.shared.record("prediction.changed")
            return false
        }
        let first = suggestion == nil
        var displayed = candidate
        guard show(&displayed) else {
            PredictionDiagnostic.shared.record("prediction.noRoom")
            if displayed.field.pid != ProcessInfo.processInfo.processIdentifier,
               displayed.telemetryCorrelationID == nil,
               let oppID = activeOpportunityID {
                let lang = PredictionTelemetry.Language.classify(prefix: displayed.prefix, suffix: displayed.suffix,
                                                                 before: displayed.field.before)
                telemetry.recordUnshownOutcome(.noRoom, correlationID: oppID, isLate: false,
                                               language: lang, source: displayed.currentSource)
                activeOpportunityID = nil
            }
            return false
        }
        if displayed.field.pid != ProcessInfo.processInfo.processIdentifier {
            displayed.usageLanguage = displayed.usageLanguage ?? suggestion?.usageLanguage
            displayed.telemetryCorrelationID = displayed.telemetryCorrelationID ?? suggestion?.telemetryCorrelationID
            displayed.telemetryLanguage = displayed.telemetryLanguage ?? suggestion?.telemetryLanguage
            displayed.telemetryAttribution = displayed.telemetryAttribution ?? suggestion?.telemetryAttribution
            let visibleText = displayed.trigger.isInfill ? displayed.suffix : displayed.displayedSuffix
            if displayed.telemetryCorrelationID == nil {
                let shownAt = ProcessInfo.processInfo.systemUptime
                let v1Language = displayed.usageLanguage ?? PredictionUsage.Language.infer(
                    from: displayed.prefix + visibleText, after: displayed.field.before)
                displayed.usageLanguage = v1Language
                let telLang = displayed.telemetryLanguage ?? PredictionTelemetry.Language.classify(
                    prefix: displayed.prefix, suffix: visibleText, before: displayed.field.before)
                displayed.telemetryLanguage = telLang
                let oppID = activeOpportunityID ?? telemetry.beginOpportunity(
                    task: Self.telemetryTask(for: displayed.trigger),
                    trigger: activeOpportunityTrigger,
                    language: telLang,
                    profile: .current,
                    model: displayed.modelCategory,
                    keyUptime: lastUsageKeyTime,
                    computeStartUptime: request.computeStartUptime
                )
                activeOpportunityID = oppID
                displayed.telemetryCorrelationID = oppID
                if let readyAt = displayed.readyUptime {
                    telemetry.recordCandidateReady(correlationID: oppID, readyUptime: readyAt)
                }
                telemetry.recordModelCategory(correlationID: oppID, model: displayed.modelCategory)
                if manualLookup != nil {
                    // The preview can be in a different language from its cue (or the
                    // cue can be numeric). Charge the same language as the display.
                    telemetry.recordManualRequest(correlationID: oppID, language: telLang,
                                                  v1Language: v1Language ?? originLanguage)
                    manualLookup = nil
                }
                let fallbackSource: PredictionTelemetry.Source = displayed.currentSource != .none
                    ? displayed.currentSource
                    : (Self.telemetryTask(for: displayed.trigger) == .nextWord ? .nextWordPhrases : .frequencyDict)
                let attribution = displayed.telemetryAttribution
                    ?? PredictionTelemetry.Source.attribute([fallbackSource])
                    ?? PredictionTelemetry.SourceAttribution(primary: .frequencyDict, agreeing: [.frequencyDict])
                displayed.telemetryAttribution = attribution
                if displayed.currentSource == .none { displayed.currentSource = attribution.primary }
                telemetry.recordShow(correlationID: oppID, language: telLang,
                                     task: Self.telemetryTask(for: displayed.trigger),
                                     trigger: activeOpportunityTrigger,
                                     attribution: attribution, displayedSuffix: visibleText,
                                     shownUptime: shownAt, v1Language: v1Language,
                                     inputLanguage: .classify(before: displayed.field.before))
            } else if let oppID = displayed.telemetryCorrelationID,
                      let attribution = displayed.telemetryAttribution {
                let telLang = displayed.telemetryLanguage ?? PredictionTelemetry.Language.classify(
                    prefix: displayed.prefix, suffix: visibleText, before: displayed.field.before)
                if manualLookup != nil {
                    telemetry.recordManualRequest(correlationID: oppID, language: telLang,
                                                  v1Language: displayed.usageLanguage ?? originLanguage)
                    manualLookup = nil
                }
                // Stream updates, partial typing and layout reflows keep the same impression.
                _ = telemetry.recordShow(correlationID: oppID, language: telLang,
                                         task: Self.telemetryTask(for: displayed.trigger),
                                         trigger: activeOpportunityTrigger,
                                         attribution: attribution, displayedSuffix: visibleText,
                                         shownUptime: ProcessInfo.processInfo.systemUptime,
                                         v1Language: displayed.usageLanguage)
            }
        } else {
            // Keyboop's own Settings preview field must never charge v1 or emit telemetry.
            manualLookup = nil
            telemetry.discardActive()
            activeOpportunityID = nil
        }
        suggestion = displayed
        typingTrigger = nil
        prepareFollowingWord(for: displayed, request: request)
        if first { watch(candidate, request: request, until: .now() + .seconds(6), isEligible: isEligible) }
        return true
    }

    private func recordAcceptance(_ candidate: Suggestion, insertion: String) {
        let saved = PredictionUsage.savedKeys(for: insertion)
        let acceptedUptime = ProcessInfo.processInfo.systemUptime
        let token: PredictionTelemetry.UndoToken?
        if let oppID = candidate.telemetryCorrelationID {
            token = telemetry.recordAcceptConfirmed(correlationID: oppID, saved: saved,
                                                    acceptedUptime: acceptedUptime,
                                                    v1Language: candidate.usageLanguage)
            if activeOpportunityID == oppID { activeOpportunityID = nil }
        } else {
            token = nil
            if let language = candidate.usageLanguage {
                PredictionUsageStore.shared.record(.accepted(saved: saved), language: language)
            }
        }
        guard let language = candidate.usageLanguage ?? token?.v1Language else { return }
        let observation = UndoObservation(original: candidate.field,
            rightLimit: candidate.trigger.isInfill ? PredictionPhrase.InfillContext.rightLimit : 12,
            language: language, saved: saved, acceptedUptime: acceptedUptime, telemetryToken: token)
        // Uptime bounds undo detection. Keep the wall-clock instant for the
        // original local day even if the next keystroke lands after midnight.
        WeeklyActivity.shared.record(.saved(saved), at: observation.acceptedAt)
        pendingUndo = observation
        let id = observation.id
        DispatchQueue.main.asyncAfter(deadline: .now() + PredictionUsage.undoWindow) { [weak self] in
            if self?.pendingUndo?.id == id { self?.pendingUndo = nil }
        }
    }

    // Called after the engine has handled this physical key, including its navigation resets.
    func observeUsageKey(keyCode: Int64, characters: String, flags: CGEventFlags, at time: TimeInterval) {
        lastUsageKeyTime = time
        guard let observation = undoAtKeyDown,
              (0...PredictionUsage.undoWindow).contains(time - observation.acceptedUptime) else { return }
        let modifiers = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let undo = modifiers == .maskCommand && (keyCode == 6 || characters.lowercased() == "z")
        let delete = keyCode == 51 && !modifiers.contains(.maskControl)
        guard undo || delete else { return }
        // A series of backspaces may take more than one press to remove the entire insertion.
        if delete { pendingUndo = observation }
        let check = WordCompletionRequest()
        undoRead = check
        worker.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            for attempt in 0..<3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.025) }
                guard !check.isCancelled, let current = Self.readField(pid: observation.original.pid,
                      rightLimit: observation.rightLimit), CFEqual(current.element, observation.original.element) else { return }
                guard observation.original.matchesInfill(current) else { continue }
                DispatchQueue.main.async {
                    guard let self, self.undoRead === check, !check.isCancelled else { return }
                    self.pendingUndo = nil
                    self.undoRead = nil
                    if let token = observation.telemetryToken {
                        _ = self.telemetry.recordUndo(token: token, undoUptime: time)
                    } else {
                        PredictionUsageStore.shared.record(.undone(saved: observation.saved), language: observation.language)
                    }
                    WeeklyActivity.shared.record(.undoSavings(observation.saved, acceptedAt: observation.acceptedAt))
                }
                return
            }
        }
    }

    private func prepareFollowingWord(for visible: Suggestion, request: WordCompletionRequest) {
        preparedNextWord = nil
        guard !visible.trigger.isInfill, AppSettings.shared.nextWordEnabled, !AppSettings.shared.predictionManualOnly else { return }
        let before = (visible.field.before + visible.displayedSuffix + " ").replacingOccurrences(of: "\u{00a0}", with: " ")
        let resolved = resolvedPolicy(for: .nextWord, before: before)
        let currentPolicy: PredictionDecision.Policy = PredictionRuntime.shared.routingSnapshot().usesExternalServer
            ? .legacy : resolved
        worker.async { [weak self] in
            guard let self, !request.isCancelled else { return }
            guard let word = PredictionDecision.prepareNextWord(
                before: before,
                startsAtFieldStart: visible.field.startsAtFieldStart,
                next: self.nextWordIndex,
                morphology: currentPolicy.mode == .unifiedRanker ? self.morphology : nil,
                policy: currentPolicy
            ) else { return }
            DispatchQueue.main.async {
                guard self.request === request, let current = self.suggestion,
                      current.field.matches(visible.field), current.displayedSuffix == visible.displayedSuffix else { return }
                self.preparedNextWord = word
            }
        }
    }

    func schedule(_ trigger: Trigger, useLocalModel: Bool, useInfill: Bool, typed: String = "",
                  isEligible: @escaping (Trigger) -> Bool) {
        guard !AppSettings.shared.predictionPaused, !AppSettings.shared.predictionManualOnly else { return }
        if !trigger.isInfill, let active = keyLookup, request === active, active.appendWithinWord(typed) {
            keyLookup = nil
            typingTrigger = trigger
            // The original debounce and inference deadline stay in force during this burst.
            return
        }
        startLookup(trigger, useLocalModel: useLocalModel, useInfill: useInfill,
                    delayMS: trigger.automaticDelayMS, isEligible: isEligible)
    }

    /// No synchronous AX, model, file, or window work in the shortcut callback.
    /// Resolve the actual trigger from the verified editor, not a typing buffer
    /// that may be empty after a click or a switch from another application.
    func requestSuggestion(pid: pid_t, bundleID: String, useLocalModel: Bool,
                           isEligible: @escaping (Trigger) -> Bool) -> Bool {
        let settings = AppSettings.shared
        escProbeActive = false
        guard !settings.predictionPaused, !AppHealth.secureInputOn,
              PredictionLength(bundleID: bundleID, adaptive: settings.predictionAdaptiveLength) != .disabled,
              let scope = WebsiteContextProvider.shared.learningScope(in: bundleID) else { return false }
        let binding = Binding(pid: pid, scope: scope)
        let command = Command(binding: binding, completion: isEligible(.completion(useContext: false)),
                              nextWord: isEligible(.nextWord), infill: isEligible(.infill))
        guard command.completion || command.nextWord || command.infill else { return false }
        if deferredAccept != nil, let committed = suggestion ?? pendingTail?.original {
            // A switch after the acceptance key cannot mutate its pending selection.
            guard committed.binding == binding, committed.isCurrent, isEligible(committed.trigger) else { return false }
            chargeUnshown(1, language: committed.usageLanguage, suggestion: committed)
            return true
        }
        if let visible = suggestion, let request {
            guard visible.binding == binding, isEligible(visible.trigger), visible.isCurrent else { return false }
            cycle(visible, request: request, isEligible: isEligible)
            return true
        }
        if let manualLookup {
            guard manualLookup == binding, manualLookup.isCurrent else { return false }
            // A fast second press must not cancel or duplicate an inference.
            if queuedCommands < 8 { queuedCommands += 1 }
            else { chargeUnshown(1, language: originLanguage) }
            return true
        }
        lastUsageKeyTime = ProcessInfo.processInfo.systemUptime
        if request?.hasInference == true {
            // Promote a still-unseen automatic response in place. Cancelling
            // and starting it again would submit the same prompt twice.
            guard lookupBinding == binding, lookupBinding?.isCurrent == true else { return false }
            manualLookup = binding
            typingTrigger = nil
            activeOpportunityTrigger = .manual
            if let oppID = activeOpportunityID { telemetry.promoteToManual(correlationID: oppID) }
            return true
        }
        let initial: Trigger = command.completion ? .completion(useContext: false) : (command.nextWord ? .nextWord : .infill)
        startLookup(initial, useLocalModel: useLocalModel, useInfill: command.infill, delayMS: 0,
                    command: command, isEligible: isEligible)
        return true
    }

    private func cycle(_ original: Suggestion, request: WordCompletionRequest,
                       isEligible: @escaping (Trigger) -> Bool) {
        guard original.alternatives.count > 1, pendingCycles < 8 else {
            chargeUnshown(1, language: original.usageLanguage, suggestion: original)
            return
        }
        pendingCycles += 1
        worker.async { [weak self] in
            guard !request.isCancelled else { return }
            let field = Self.readField(pid: original.field.pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === request, var current = self.suggestion else { return }
                guard let field, !IsSecureEventInputEnabled(),
                      !PredictionReferenceIndex.isInsideCode(field.before),
                      current.field.matchesInfill(field), current.alternatives == original.alternatives else {
                    self.invalidate(reason: .unknown)
                    return
                }
                let i = ((current.choice ?? 0) + 1) % current.alternatives.count
                current.field = field
                current.choice = i
                current.suffix = current.alternatives[i]
                if current.usesUnifiedRanker {
                    _ = self.stabilizer.handleManualCycle(alternatives: current.alternatives)
                }
                if i < current.alternativeSources.count {
                    current.currentSource = current.alternativeSources[i]
                }
                guard self.present(current, request: request, isEligible: { isEligible(original.trigger) }) else {
                    self.invalidate(reason: .unknown)
                    return
                }
                self.pendingCycles -= 1
                if let oppID = current.telemetryCorrelationID {
                    self.telemetry.recordCandidateSwitch(correlationID: oppID,
                                                         newSource: current.currentSource,
                                                         newDisplayedSuffix: current.displayedSuffix,
                                                         v1Language: current.usageLanguage)
                } else if let language = current.usageLanguage {
                    PredictionUsageStore.shared.record(.cycled, language: language)
                }
                if self.pendingCycles == 0 {
                    let accept = self.deferredAccept
                    self.deferredAccept = nil
                    accept?()
                }
            }
        }
    }

    private func startLookup(_ trigger: Trigger, useLocalModel: Bool, useInfill: Bool, delayMS: Int,
                             command: Command? = nil,
                             anchor: Field? = nil, anchorSource: String? = nil, requireExactText: Bool = false, preparedWord: String? = nil,
                             isEligible: @escaping (Trigger) -> Bool) {
        let cancelReason: InvalidationReason = (suggestion == nil && request != nil && typingTrigger != nil) ? .typingCancelled : .superseded
        invalidate(reason: cancelReason)
        let request = WordCompletionRequest()
        self.request = request
        stabilizerRequestCounter &+= 1
        let stabilizerReqID = stabilizerRequestCounter
        activeStabilizerRequestID = stabilizerReqID
        manualLookup = command?.binding
        typingTrigger = trigger.isInfill || command != nil ? nil : trigger
        let telemetryTrigger: PredictionTelemetry.Trigger = command != nil ? .manual : .auto
        activeOpportunityTrigger = telemetryTrigger
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let initialPID = command?.binding.pid ?? anchor?.pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let oppID: UInt64?
        if initialPID != selfPID {
            oppID = telemetry.beginOpportunity(
                task: Self.telemetryTask(for: trigger),
                trigger: telemetryTrigger,
                language: .other,
                profile: .current,
                model: .none,
                keyUptime: lastUsageKeyTime
            )
            activeOpportunityID = oppID
        } else {
            oppID = nil
            telemetry.discardActive()
            activeOpportunityID = nil
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.request === request else { return }
            self.debounce = nil
            let trigger = self.typingTrigger ?? trigger
            let issued = request.typedAhead
            let settings = AppSettings.shared
            guard !settings.predictionPaused, command != nil || !settings.predictionManualOnly,
                  isEligible(trigger), let source = Self.keyboardLayoutID(),
                  let app = NSWorkspace.shared.frontmostApplication,
                  anchor.map({ $0.pid == app.processIdentifier && anchorSource == source }) ?? true else {
                PredictionDiagnostic.shared.record("prediction.ineligible")
                self.telemetry.discardActive()
                self.invalidate(reason: .superseded)
                self.activeOpportunityID = nil
                return
            }
            let pid = app.processIdentifier
            if pid == selfPID {
                self.telemetry.discardActive()
                self.activeOpportunityID = nil
            }
            let length = PredictionLength(bundleID: app.bundleIdentifier ?? "", adaptive: settings.predictionAdaptiveLength)
            let references = settings.predictionReferencePreferences
            let host = ReplyMessageReader.Host(bundleID: app.bundleIdentifier)
            let scope = app.bundleIdentifier.flatMap { WebsiteContextProvider.shared.learningScope(in: $0) }
            let separate = self.separateLearning
            let offerAlternatives = command != nil || settings.hasPredictionRequest
            let binding = offerAlternatives || separate ? scope.map { Binding(pid: pid, scope: $0) } : nil
            guard length != .disabled, command == nil || command?.binding == binding && command?.binding.isCurrent == true else {
                self.telemetry.discardActive()
                self.invalidate(reason: .superseded)
                self.activeOpportunityID = nil
                return
            }
            self.lookupBinding = binding
            let usePersonal = self.personalLearningEnabled
            let useSystemSpelling = settings.predictionSystemSpellingEnabled
            let effectiveBinding = command?.binding ?? binding
            self.worker.async { [weak self] in
                guard let self, !request.isCancelled else { return }
                request.markComputeStarted()
                self.makeSuggestion(pid: pid, trigger: trigger, source: source, request: request,
                                    lengthMode: length, stabilizerRequestID: stabilizerReqID,
                                    stabilizerBinding: effectiveBinding,
                                    command: command, offerAlternatives: offerAlternatives, separate: separate,
                                    useLocalModel: useLocalModel, useInfill: useInfill, references: references,
                                    host: host, dictionaryScope: scope, usePersonal: usePersonal, useSystemSpelling: useSystemSpelling,
                                    anchor: anchor, requireExactText: requireExactText, preparedWord: preparedWord, baseline: issued,
                                    isEligible: isEligible) { [weak self] candidate, reason, origin in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.request === request,
                              self.pendingCycles == 0, self.suggestion?.choice == nil else { return }
                        let typed = request.typedAhead
                        guard var candidate, candidate.typedRevision == typed, let suffix = length.limit(candidate.suffix) else {
                            if self.suggestion != nil && reason == "prediction.timeout" { return }
                            // A later score covers the whole phrase. Rejecting that extension
                            // must not withdraw an already approved word from the same stream.
                            if reason == "prediction.lowConfidence", let visible = self.suggestion,
                               visible.usesUnifiedRanker, visible.typedRevision == typed,
                               visible.isCurrent, isEligible(visible.trigger), !IsSecureEventInputEnabled(),
                               Self.keyboardLayoutID() == visible.inputSource,
                               NSWorkspace.shared.frontmostApplication?.processIdentifier == visible.field.pid {
                                return
                            }
                            if let latest = self.typingTrigger, let origin, !typed.isEmpty {
                                self.startLookup(latest, useLocalModel: useLocalModel, useInfill: useInfill,
                                                 delayMS: 15, anchor: origin, anchorSource: source, isEligible: isEligible)
                            } else {
                                PredictionDiagnostic.shared.record(reason)
                                if let oppID, pid != selfPID {
                                    self.recordUnshownFailure(reason: reason, origin: origin, typed: typed,
                                                              request: request, oppID: oppID)
                                }
                                self.invalidate(reason: .superseded)
                                if let oppID, self.activeOpportunityID == oppID { self.activeOpportunityID = nil }
                            }
                            return
                        }
                        candidate.suffix = suffix
                        candidate.binding = command?.binding ?? binding
                        if candidate.usesUnifiedRanker,
                           let visible = self.suggestion,
                           !visible.trigger.isInfill {
                            // DisplayStabilizer strict invariant: late updates may ONLY extend the visible text
                            // without ever replacing or mutating the already-visible first word.
                            let visibleFirst = PredictionPhrase.firstChunk(visible.suffix)
                            let candidateFirst = PredictionPhrase.firstChunk(candidate.suffix)
                            guard candidateFirst == visibleFirst, candidate.suffix.hasPrefix(visible.suffix) else {
                                return
                            }
                        }
                        if length == .word, candidate.alternatives.count > 1 {
                            var trimmed: [String] = []
                            var trimmedSources: [PredictionTelemetry.Source] = []
                            for (idx, alt) in candidate.alternatives.enumerated() {
                                let chunk = PredictionPhrase.firstChunk(alt)
                                if !trimmed.contains(chunk) {
                                    trimmed.append(chunk)
                                    let src = idx < candidate.alternativeSources.count ? candidate.alternativeSources[idx] : candidate.currentSource
                                    trimmedSources.append(src)
                                }
                            }
                            candidate.alternatives = trimmed
                            candidate.alternativeSources = trimmedSources
                        }
                        if self.manualLookup != nil, candidate.alternatives.count > 1 { candidate.choice = 0 }
                        if let visible = self.suggestion, visible.suffix == candidate.suffix,
                           visible.field.hasSameLayout(as: candidate.field) { return }
                        guard self.present(candidate, request: request, isEligible: { isEligible(candidate.trigger) }) else {
                            self.invalidate(reason: .superseded)
                            return
                        }
                        if self.queuedCommands > 0, let visible = self.suggestion {
                            for _ in 0..<self.queuedCommands { self.cycle(visible, request: request, isEligible: isEligible) }
                            self.queuedCommands = 0
                        }
                        PredictionDiagnostic.shared.record(reason, geometry: candidate.field.geometry.source.rawValue)
                    }
                }
            }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMS), execute: work)
    }

    private func recordUnshownFailure(reason: String, origin: Field?, typed: String,
                                      request: WordCompletionRequest, oppID: UInt64) {
        guard let origin, origin.pid != ProcessInfo.processInfo.processIdentifier else { return }
        let outcome: PredictionTelemetry.Outcome?
        var isLate = false
        switch reason {
        case "prediction.lowConfidence",
             "prediction.weakOneWord", "prediction.singleObservation",
             "prediction.lowMargin", "prediction.lowSupport",
             "prediction.shortSuffix", "prediction.ambiguous",
             "prediction.unweightedOneWord", "prediction.contextConflict":
            outcome = .lowConfidence
        case "prediction.timeout":
            outcome = .timedOut
            isLate = true
        case "prediction.modelNotReady", "prediction.unavailable",
             "prediction.modelDisabled",
             "prediction.infill.waiting", "prediction.infill.checking",
             "prediction.infill.unavailable", "prediction.infill.unsuitable":
            outcome = .modelNotReady
        case "prediction.changed":
            if !typed.isEmpty || request.isCancelled {
                outcome = .typingCancelled
                isLate = true
            } else {
                outcome = .unknown
            }
        case "prediction.noMatch", "prediction.spellcheck",
             "prediction.completedWord", "prediction.insideCode", "prediction.urlOrPath":
            outcome = .noCandidate
        default:
            outcome = nil
        }
        guard let outcome else { return }
        let lang = PredictionTelemetry.Language.classify(before: origin.before)
        telemetry.recordUnshownOutcome(outcome, correlationID: oppID, isLate: isLate, language: lang)
    }

    // Freeze the displayed phrase before touching the field. Late streaming updates and watchers
    // from its original request cannot replace the tail while an accepted word is being inserted.
    func accept(_ mode: PredictionPhrase.Acceptance, scope: WebsiteContextProvider.LearningScope?,
                isEligible: @escaping (Trigger) -> Bool,
                finished: @escaping (Insertion) -> Void) -> Bool {
        guard !AppSettings.shared.predictionPaused else { return false }
        if pendingCycles > 0, let suggestion, isEligible(suggestion.trigger), suggestion.isCurrent {
            deferredAccept = { [weak self] in
                _ = self?.acceptPresented(mode, scope: scope, visibleLimit: nil, isEligible: isEligible, finished: finished)
            }
            return true
        }
        if let pendingTail, isEligible(pendingTail.original.trigger), pendingTail.original.isCurrent,
           Self.keyboardLayoutID() == pendingTail.original.inputSource {
            // The old overlay is still visible while the host applies the typed letter.
            // Retain this explicit accept until its new AX position has been verified.
            let visibleRemainder = String(pendingTail.original.displayedSuffix.dropFirst(pendingTail.typed.count))
            guard mode == .word || !visibleRemainder.isEmpty else { return false }
            deferredAccept = { [weak self] in
                _ = self?.acceptPresented(mode, scope: scope, visibleLimit: visibleRemainder, isEligible: isEligible, finished: finished)
            }
            return true
        }
        return acceptPresented(mode, scope: scope, visibleLimit: nil, isEligible: isEligible, finished: finished)
    }

    private func acceptPresented(_ mode: PredictionPhrase.Acceptance, scope: WebsiteContextProvider.LearningScope?, visibleLimit: String?,
                                 isEligible: @escaping (Trigger) -> Bool, finished: @escaping (Insertion) -> Void) -> Bool {
        guard let candidate = suggestion, isEligible(candidate.trigger), candidate.isCurrent,
              Self.keyboardLayoutID() == candidate.inputSource else { return false }
        if candidate.trigger.isInfill { return acceptInfill(candidate, finished: finished) }
        if candidate.usesUnifiedRanker, stabilizer.visibleSuggestion != nil {
            let ctxBinding = Self.stabilizerContextBinding(
                field: candidate.field, binding: candidate.binding, dictionary: candidate.dictionaryContext
            )
            if case .cleared(.contextMismatch) = stabilizer.accept(mode, contextBinding: ctxBinding) {
                invalidate(reason: .superseded)
                return false
            }
        }
        var visible = candidate.displayedSuffix
        if let visibleLimit, visible.hasPrefix(visibleLimit) { visible = visibleLimit }
        guard let accepted = PredictionPhrase.accept(mode, suffix: candidate.suffix, visible: visible) else { return false }
        let following = accepted.insertion == candidate.displayedSuffix + " " ? preparedNextWord : nil
        if let oppID = candidate.telemetryCorrelationID {
            telemetry.recordAcceptAttempt(correlationID: oppID)
        }
        invalidate(reason: .accepted)
        let current = WordCompletionRequest()
        request = current
        let learn = personalLearningEnabled && candidate.replyContext == nil && !candidate.usesTerm && scope != nil
        enterLearningScope(learn ? scope : nil)
        let verifiedTail = personalTail
        let epoch = learningEpoch
        worker.async { [weak self] in
            let session = scope.flatMap { scope -> UInt64? in
                guard learn, NSRunningApplication(processIdentifier: candidate.field.pid)?.bundleIdentifier == scope.bundleID,
                      WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope else { return nil }
                return PersonalPredictionStore.shared.session
            }
            let result = Self.insert(candidate, chunk: accepted.insertion, request: current)
            var next: Suggestion?
            if case .confirmed = result?.insertion, !accepted.remainder.isEmpty {
                next = Self.readAdvanced(candidate, inserted: accepted.insertion, remainder: accepted.remainder, request: current)
                next?.telemetryAttribution = PredictionTelemetry.Source.attribute([candidate.currentSource])
                next?.currentSource = candidate.currentSource
                next?.modelCategory = candidate.modelCategory
                // Remainder after accepting first word becomes the NEXT impression (fresh correlation ID).
                next?.telemetryCorrelationID = nil
                next?.usageLanguage = nil
            }
            let observation: PersonalPredictionObservation? = session.flatMap { _ in
                result?.field.flatMap { field in
                    let words = (candidate.prefix + accepted.insertion).split(separator: " ")
                    guard let last = words.last else { return nil }
                    return Self.observation(String(last), in: field, tail: verifiedTail)
                }
            }
            let tail = next
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let valid = self.request === current && isEligible(candidate.trigger)
                if valid, case .confirmed = result?.insertion {
                    self.recordAcceptance(candidate, insertion: accepted.insertion)
                } else if let oppID = candidate.telemetryCorrelationID {
                    self.telemetry.recordAcceptUnconfirmed(correlationID: oppID)
                    if self.activeOpportunityID == oppID { self.activeOpportunityID = nil }
                }
                if self.learningEpoch == epoch, learn {
                    if valid, let scope, WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope,
                       let observation, let session, let newField = result?.field,
                       PersonalPredictionStore.shared.session == session {
                        let anchor = PersonalAnchor(field: newField, session: session)
                        if let last = self.learning.accepted(observation, at: anchor, follows: {
                            $0.session == session && $0.field.matches(candidate.field)
                        }) { self.savePersonalObservation(last, session: session, scope: scope) }
                        self.personalTail = PersonalTail(editor: PersonalEditor(newField), end: newField.position, observation: observation)
                        self.manuallyTyped = ""
                        self.personalForward = ""
                    } else {
                        self.cancelPersonalLearningContext()
                    }
                }
                if self.request === current {
                    if let tail, valid {
                        self.activeOpportunityTrigger = .auto
                        self.activeOpportunityID = self.telemetry.beginRemainderOpportunity(
                            after: candidate.telemetryCorrelationID ?? 0,
                            task: .nextWord,
                            language: candidate.telemetryLanguage ?? .other,
                            profile: .current,
                            model: candidate.modelCategory,
                            source: candidate.currentSource,
                            keyUptime: self.lastUsageKeyTime
                        )
                        if !self.present(tail, request: current, isEligible: { isEligible(candidate.trigger) }) {
                            self.invalidate(reason: .superseded)
                        }
                    } else if valid, !AppSettings.shared.predictionManualOnly, accepted.remainder.isEmpty,
                              let field = result?.field, isEligible(.nextWord) {
                        self.startLookup(.nextWord, useLocalModel: AppSettings.shared.predictiveLocalModelEnabled,
                                         useInfill: false, delayMS: 0, anchor: field, anchorSource: candidate.inputSource, requireExactText: true,
                                         preparedWord: following, isEligible: isEligible)
                    } else {
                        self.invalidate(reason: .superseded)
                    }
                }
                if let result { finished(valid ? result.insertion : .unconfirmed) }
            }
        }
        return true
    }

    /// Capture only the inferred language for commands that never produce a preview.
    private func rememberLanguage(in field: Field, request: WordCompletionRequest) {
        guard field.pid != ProcessInfo.processInfo.processIdentifier,
              let language = PredictionUsage.Language.infer(from: "", after: field.before) else { return }
        DispatchQueue.main.async { [weak self] in
            if self?.request === request { self?.originLanguage = language }
        }
    }

    private func chargeUnshown(_ count: Int, language: PredictionUsage.Language?, suggestion: Suggestion? = nil) {
        guard count > 0, let language else { return }
        let telLang: PredictionTelemetry.Language = suggestion?.telemetryLanguage
            ?? (language == .ru ? .ru : .en)
        let task: PredictionTelemetry.Task = suggestion.map { Self.telemetryTask(for: $0.trigger) } ?? .completion
        let source: PredictionTelemetry.Source = suggestion?.telemetryAttribution?.primary ?? suggestion?.currentSource ?? .none
        let model: PredictionTelemetry.ModelCategory = suggestion?.modelCategory ?? .none
        let inputLanguage = suggestion.map { PredictionTelemetry.Language.classify(before: $0.field.before) } ?? telLang
        let key = PredictionTelemetry.SliceKey(language: telLang, task: task, trigger: .manual,
                                               source: source, profile: .current.routed(language: inputLanguage, task: task),
                                               model: model)
        PredictionUsageStore.shared.recordTelemetry(.manualRequest(key: key, count: count, v1Language: language))
    }

    private func makeSuggestion(pid: pid_t, trigger initial: Trigger, source: String, request: WordCompletionRequest,
                                lengthMode: PredictionLength, stabilizerRequestID: UInt64,
                                stabilizerBinding: Binding?,
                                command: Command?, offerAlternatives: Bool, separate: Bool,
                                useLocalModel: Bool, useInfill: Bool, references: PredictionReferenceIndex.Preferences,
                                host: ReplyMessageReader.Host?, dictionaryScope: WebsiteContextProvider.LearningScope?,
                                usePersonal: Bool, useSystemSpelling: Bool,
                                anchor: Field?, requireExactText: Bool, preparedWord: String?, baseline: String,
                                isEligible: @escaping (Trigger) -> Bool, afterWake: PredictionRoutingSnapshot? = nil,
                                complete: @escaping (Suggestion?, String, Field?) -> Void) {
        guard !request.isCancelled, !IsSecureEventInputEnabled(), command?.binding.isCurrent != false,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            complete(nil, "prediction.ineligible", nil)
            return
        }
        if accessibilityRequestedPID != pid, host == .browser || host == .chatGPT || host == .antigravity {
            // Electron activates the HTML accessibility tree on an assistive client's request.
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.04)
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            accessibilityRequestedPID = pid
        }
        if command == nil, initial.isInfill {
            makeInfillSuggestion(pid: pid, source: source, request: request, useLocalModel: useLocalModel) { complete($0, $1, nil) }
            return
        }
        var fieldReason = "prediction.field"
        guard let field = Self.readField(pid: pid, report: { fieldReason = $0 }),
              anchor.map({ CFEqual($0.element, field.element) }) ?? true else {
            complete(nil, fieldReason, nil)
            return
        }
        guard !request.isCancelled else { return }
        func finished(_ result: Suggestion?, _ reason: String) { complete(result, reason, field) }
        if offerAlternatives { rememberLanguage(in: field, request: request) }
        let trigger: Trigger
        if let command {
            guard command.binding.isCurrent else { finished(nil, "prediction.changed"); return }
            guard !PredictionReferenceIndex.isInsideCode(field.before), let actual = command.trigger(in: field) else {
                finished(nil, "prediction.noMatch")
                return
            }
            trigger = actual
        } else {
            trigger = initial
        }
        guard !requireExactText || anchor?.matches(field) == true, request.typedAhead == baseline,
              baseline.isEmpty || field.before.replacingOccurrences(of: "\u{00a0}", with: " ").hasSuffix(baseline) else {
            finished(nil, "prediction.changed")
            return
        }
        let fillGap: Bool
        if case .nextWord = trigger { fillGap = useInfill && field.after.first?.isNewline == false }
        else { fillGap = trigger.isInfill }
        if fillGap {
            makeInfillSuggestion(pid: pid, source: source, request: request, useLocalModel: useLocalModel,
                                 anchor: field, binding: command?.binding, finished: finished)
            return
        }
        let replyHost = references.replyContext ? host : nil
        var replyContext: ReplyContext?
        func replySuffix(_ before: String, _ prefix: String) -> String? {
            guard let host = replyHost, AppSettings.shared.predictionReplyContextEnabled,
                  let message = Self.replySource(in: field, host: host, allowOCR: references.replyOCR, request: request),
                  let suffix = ReplyMessageText.suffix(in: message.text, before: before, prefix: prefix) else { return nil }
            replyContext = ReplyContext(host: host, source: message)
            return suffix
        }
        let dictionary = dictionaryScope.map { DictionaryContext(scope: $0) }
        func history() -> PersonalPredictionHistory? {
            guard usePersonal else { return nil }
            guard separate else { return PersonalPredictionStore.shared.snapshot() }
            guard let scope = dictionaryScope,
                  WebsiteContextProvider.shared.learningScope(in: scope.bundleID) == scope else { return nil }
            return style.snapshot(in: scope.bundleID, session: PersonalPredictionStore.shared.session)
        }
        let personalHistory = history()
        let refIndex = referenceIndex(for: references)
        let runtimeSnapshot = PredictionRuntime.shared.routingSnapshot()
        if let afterWake, runtimeSnapshot != afterWake {
            finished(nil, "prediction.changed")
            return
        }
        let rawPolicy = policyProvider()
        // Custom user servers MUST strictly retain legacy 0.6.2 request boundaries and context limits.
        let currentPolicy = runtimeSnapshot.usesExternalServer
            ? .legacy : rawPolicy.resolved(for: trigger, before: field.before)
        let guards = PredictionDecision.GuardContext(
            secureInput: IsSecureEventInputEnabled(),
            privateField: false,
            modeDisabled: false,
            hasSelection: false,
            cancelled: request.isCancelled,
            allowLocalModel: useLocalModel,
            requested: command != nil,
            isManagedBuiltInLocalServer: runtimeSnapshot.isManagedBuiltInLocalServer,
            usesExternalServer: runtimeSnapshot.usesExternalServer
        )
        let activeMorphology: RussianMorphology? = currentPolicy.mode == .unifiedRanker ? self.morphology : nil
        let unifiedEval: PredictionDecision.UnifiedEvaluation?
        let initialDecision: PredictionDecision.Decision
        if currentPolicy.mode == .unifiedRanker {
            let evaluated = PredictionDecision.evaluateUnified(
                before: field.before, after: field.after,
                startsAtFieldStart: field.startsAtFieldStart,
                endsAtFieldEnd: field.endsAtFieldEnd, trigger: trigger,
                index: index, next: nextWordIndex,
                references: refIndex,
                useFieldReferences: references.useField, replySuffix: replyHost == nil ? nil : replySuffix,
                personal: personalHistory,
                preparedNextWord: preparedWord, dictionaryCompletion: dictionary?.completion,
                morphology: activeMorphology,
                lengthMode: lengthMode,
                policy: currentPolicy, guards: guards
            )
            unifiedEval = evaluated
            initialDecision = evaluated.decision
        } else {
            unifiedEval = nil
            initialDecision = PredictionDecision.evaluate(
                before: field.before, after: field.after,
                startsAtFieldStart: field.startsAtFieldStart,
                endsAtFieldEnd: field.endsAtFieldEnd, trigger: trigger,
                index: index, next: nextWordIndex,
                references: refIndex,
                useFieldReferences: references.useField, replySuffix: replyHost == nil ? nil : replySuffix,
                personal: personalHistory,
                preparedNextWord: preparedWord, dictionaryCompletion: dictionary?.completion,
                policy: currentPolicy, guards: guards
            )
        }
        if initialDecision.isForbidden {
            finished(nil, initialDecision.diagnosticReason)
            return
        }
        if afterWake == nil, useLocalModel, runtimeSnapshot.needsLocalStart, !request.isCancelled,
           case let .uncertain(info) = initialDecision, info.action == .queryLocalModel,
           !initialDecision.shouldQueryModel, currentPolicy.mode != .legacy,
           PredictionRuntime.shared.prepareForPrediction(ifCurrent: runtimeSnapshot), command == nil {
            // The user may stop at the space that woke the model. Retry once
            // for that exact field, without blocking the input or lookup queue.
            let deadline = DispatchTime.now() + .milliseconds(1500)
            func resumeIfReady() {
                guard !request.isCancelled else { return }
                let current = PredictionRuntime.shared.routingSnapshot()
                guard current.generation == runtimeSnapshot.generation, current.enabled,
                      current.modelID == runtimeSnapshot.modelID, !current.usesExternalServer,
                      request.typedAhead == baseline else {
                    finished(nil, "prediction.changed")
                    return
                }
                guard DispatchTime.now() < deadline else { finished(nil, "prediction.modelNotReady"); return }
                guard current.isManagedBuiltInLocalServer else {
                    self.worker.asyncAfter(deadline: .now() + .milliseconds(50),
                                           execute: DispatchWorkItem(block: resumeIfReady))
                    return
                }
                let revalidate = DispatchWorkItem { [weak self] in
                    guard let self, self.request === request, !request.isCancelled else { return }
                    let settings = AppSettings.shared
                    guard !settings.predictionPaused, !settings.predictionManualOnly,
                          settings.predictiveLocalModelEnabled, isEligible(trigger),
                          Self.keyboardLayoutID() == source, stabilizerBinding?.isCurrent != false,
                          dictionary?.isCurrent != false, DispatchTime.now() < deadline else {
                        complete(nil, "prediction.ineligible", field)
                        return
                    }
                    let refreshedReferences = settings.predictionReferencePreferences
                    let spelling = settings.predictionSystemSpellingEnabled
                    let personal = self.personalLearningEnabled
                    let retry = DispatchWorkItem {
                        guard DispatchTime.now() < deadline else {
                            complete(nil, "prediction.modelNotReady", field)
                            return
                        }
                        self.makeSuggestion(pid: pid, trigger: trigger, source: source, request: request,
                            lengthMode: lengthMode, stabilizerRequestID: stabilizerRequestID,
                            stabilizerBinding: stabilizerBinding, command: nil, offerAlternatives: offerAlternatives,
                            separate: separate, useLocalModel: true, useInfill: useInfill, references: refreshedReferences,
                            host: host, dictionaryScope: dictionaryScope, usePersonal: personal,
                            useSystemSpelling: spelling, anchor: field, requireExactText: true,
                            preparedWord: preparedWord, baseline: baseline, isEligible: isEligible,
                            afterWake: current, complete: complete)
                    }
                    self.worker.async(execute: retry)
                }
                DispatchQueue.main.async(execute: revalidate)
            }
            resumeIfReady()
            return
        }
        func computeAttribution(for finalChoice: PredictionDecision.Choice, resolvedSuffix: String? = nil) -> PredictionTelemetry.SourceAttribution? {
            let decisionAttr = PredictionDecision.attribute(
                finalChoice, trigger: trigger, before: field.before, after: field.after,
                startsAtFieldStart: field.startsAtFieldStart, endsAtFieldEnd: field.endsAtFieldEnd,
                index: index, next: nextWordIndex, references: refIndex,
                useFieldReferences: references.useField, personal: personalHistory,
                preparedNextWord: preparedWord, resolvedSuffix: resolvedSuffix
            )
            return Self.telemetryAttribution(for: decisionAttr)
        }
        func deliver(_ gatedDecision: PredictionDecision.Decision) {
            guard !request.isCancelled else { return }
            guard command?.binding.isCurrent != false else { finished(nil, "prediction.changed"); return }
            if gatedDecision.isForbidden {
                finished(nil, gatedDecision.diagnosticReason)
                return
            }
            let finalDecision: PredictionDecision.Decision
            let alternatives: [String]
            if command != nil {
                let manual = PredictionDecision.applyManualTrigger(
                    to: gatedDecision, before: field.before,
                    startsAtFieldStart: field.startsAtFieldStart,
                    index: index, next: nextWordIndex
                )
                finalDecision = manual.decision
                alternatives = offerAlternatives ? manual.alternatives : []
                if finalDecision.isForbidden {
                    finished(nil, finalDecision.diagnosticReason)
                    return
                }
            } else {
                finalDecision = gatedDecision
                if let unifiedEval, !unifiedEval.manualAlternatives.isEmpty {
                    alternatives = offerAlternatives ? unifiedEval.manualAlternatives : []
                } else {
                    alternatives = offerAlternatives ? PredictionAlternatives.suffixes(
                        for: gatedDecision, before: field.before,
                        startsAtFieldStart: field.startsAtFieldStart,
                        index: index, next: nextWordIndex
                    ) : []
                }
            }
            if case .uncertain = finalDecision, !finalDecision.shouldQueryModel {
                finished(nil, finalDecision.diagnosticReason)
                return
            }
            if let unifiedEval, currentPolicy.mode == .unifiedRanker, let rankResult = unifiedEval.rankResult {
                let nowMS = Self.stabilizerNowMS()
                let deadlineMS = nowMS + Double(PredictionDecision.modelBudgetMS)
                let ctxBinding = Self.stabilizerContextBinding(field: field, binding: stabilizerBinding, dictionary: dictionary)
                let allowDefer = finalDecision.shouldQueryModel && useLocalModel
                let prefix = unifiedEval.rankContext?.prefix ?? ""
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === request else { return }
                    _ = self.stabilizer.beginFastEvaluation(
                        requestID: stabilizerRequestID,
                        nowMS: nowMS,
                        deadlineMS: deadlineMS,
                        contextBinding: ctxBinding,
                        prefix: prefix,
                        rankResult: rankResult,
                        lengthMode: lengthMode,
                        allowDeferToModel: allowDefer,
                        allowAsyncExtension: false
                    )
                }
            }
            finishSuggestion(finalDecision.choice, field: field, trigger: trigger, source: source, request: request,
                             useLocalModel: useLocalModel, runtimeSnapshot: runtimeSnapshot,
                             replyContext: replyContext, dictionary: dictionary,
                             alternatives: alternatives, binding: command?.binding, baseline: baseline,
                             unifiedEval: unifiedEval, unifiedPolicy: currentPolicy,
                             activeMorphology: activeMorphology, stabilizerRequestID: stabilizerRequestID,
                             stabilizerBinding: stabilizerBinding,
                             lengthMode: lengthMode,
                             attribution: computeAttribution, finished: finished)
        }

        // System spelling check runs BEFORE manual promotion and BEFORE any model call.
        if command == nil, case .uncertain = initialDecision, !initialDecision.shouldQueryModel {
            deliver(initialDecision)
            return
        }
        guard useSystemSpelling,
              let query = initialDecision.systemQuery(before: field.before, startsAtFieldStart: field.startsAtFieldStart),
              query.mode != .previous || !index.contains(query.word) else {
            deliver(initialDecision)
            return
        }
        SystemWordRecognizer.shared.recognize(query, replyOn: worker, isCancelled: { request.isCancelled }) { finding in
            deliver(query.gate(initialDecision, finding: finding))
        }
    }

    private func makeInfillSuggestion(pid: pid_t, source: String, request: WordCompletionRequest, useLocalModel: Bool,
                                      anchor: Field? = nil, binding: Binding? = nil,
                                      finished: @escaping (Suggestion?, String) -> Void) {
        guard !request.isCancelled, !IsSecureEventInputEnabled() else { return }
        guard let field = Self.readField(pid: pid, rightLimit: PredictionPhrase.InfillContext.rightLimit),
              binding?.isCurrent != false,
              anchor.map({ CFEqual($0.element, field.element) && $0.length == field.length && $0.position == field.position
                && $0.before == field.before && field.after.utf16.starts(with: $0.after.utf16) }) ?? true,
              let context = Self.infillContext(field), !request.isCancelled else {
            finished(nil, "prediction.rightText")
            return
        }
        if anchor == nil, AppSettings.shared.hasPredictionRequest { rememberLanguage(in: field, request: request) }
        func publish(_ word: String, sourceKind: PredictionTelemetry.Source,
                     modelCategory: PredictionTelemetry.ModelCategory = .none, deadline: DispatchTime? = nil) {
            guard !request.isCancelled,
                  let current = Self.readField(pid: pid, rightLimit: PredictionPhrase.InfillContext.rightLimit),
                  field.matchesInfill(current) else { finished(nil, "prediction.changed"); return }
            if let deadline, DispatchTime.now() >= deadline { finished(nil, "prediction.timeout"); return }
            var candidate = Suggestion(field: current, trigger: .infill, prefix: "", suffix: word, inputSource: source)
            candidate.telemetryAttribution = PredictionTelemetry.Source.attribute([sourceKind])
            candidate.currentSource = sourceKind
            candidate.modelCategory = modelCategory
            candidate.readyUptime = ProcessInfo.processInfo.systemUptime
            finished(candidate, "prediction.infill")
        }
        if let word = context.dictionaryWord(in: infillWords) { publish(word, sourceKind: .nextWordPhrases); return }
        if AppSettings.shared.predictionGapPilotEnabled, let nextWordIndex,
           let word = GapPrediction.word(in: context, next: nextWordIndex, infill: infillWords,
                                         startsAtFieldStart: field.startsAtFieldStart) {
            publish(word, sourceKind: .nextWordPhrases)
            return
        }
        guard useLocalModel else { finished(nil, "prediction.noMatch"); return }
        guard let endpoint = PredictionRuntime.shared.infillConnection(),
              endpoint.isManagedBuiltInLocalServer,
              PredictionRuntime.shared.isConnectionCurrent(endpoint),
              let key = endpoint.apiKey else {
            finished(nil, PredictionRuntime.shared.infillStatus.messageKey)
            return
        }
        let modelCat = Self.telemetryModelCategory(modelID: endpoint.modelID, hasAPIKey: true)
        let infillLang = PredictionTelemetry.Language.classify(before: field.before)
        let infillPolicy = resolvedPolicy(for: .infill, before: field.before)
        let infillProfile = Self.resolveConfidenceProfile(
            modelID: endpoint.modelID, policy: infillPolicy, trigger: .infill,
            language: infillLang, isManagedBuiltInLocalServer: endpoint.isManagedBuiltInLocalServer
        )
        let deadline = DispatchTime.now() + .milliseconds(PredictionDecision.modelBudgetMS)
        localModel.infill(context, endpoint: endpoint.baseURL, apiKey: key,
                          cacheScope: cacheScope(for: field, source: source), request: request,
                          deadline: deadline, confidence: infillProfile.confidence) { [weak self] event in
            self?.worker.async {
                guard !request.isCancelled, PredictionRuntime.shared.isConnectionCurrent(endpoint) else { return }
                guard DispatchTime.now() < deadline else { finished(nil, "prediction.timeout"); return }
                switch event {
                case .finished(let word):
                    guard let word else { finished(nil, "prediction.lowConfidence"); return }
                    guard context.edit(for: word) != nil else { finished(nil, "prediction.lowConfidence"); return }
                    publish(word, sourceKind: .localModel, modelCategory: modelCat, deadline: deadline)
                case .failed(let reason): finished(nil, reason)
                case .partial: break
                }
            }
        }
    }

    private static func infillContext(_ field: Field) -> PredictionPhrase.InfillContext? {
        PredictionPhrase.InfillContext(before: field.before, after: field.after, endsAtFieldEnd: field.endsAtFieldEnd)
    }

    private func acceptInfill(_ candidate: Suggestion, finished: @escaping (Insertion) -> Void) -> Bool {
        guard let edit = Self.infillContext(candidate.field)?.edit(for: candidate.suffix) else { return false }
        if let oppID = candidate.telemetryCorrelationID {
            telemetry.recordAcceptAttempt(correlationID: oppID)
        }
        invalidate(reason: .accepted)
        let current = WordCompletionRequest()
        request = current
        worker.async { [weak self] in
            let result = Self.insertInfill(candidate, edit: edit, request: current)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === current else { return }
                self.invalidate(reason: .superseded)
                self.cancelPersonalLearningContext()
                if case .confirmedInfill = result {
                    self.recordAcceptance(candidate, insertion: edit.insertion)
                } else if let oppID = candidate.telemetryCorrelationID {
                    self.telemetry.recordAcceptUnconfirmed(correlationID: oppID)
                    if self.activeOpportunityID == oppID { self.activeOpportunityID = nil }
                }
                finished(result)
            }
        }
        return true
    }

    private func finishSuggestion(_ choice: PredictionDecision.Choice, field: Field, trigger: Trigger, source: String,
                                  request: WordCompletionRequest, useLocalModel: Bool,
                                  runtimeSnapshot: PredictionRoutingSnapshot,
                                  replyContext: ReplyContext?,
                                  dictionary: DictionaryContext?, alternatives: [String], binding: Binding?, baseline: String,
                                  unifiedEval: PredictionDecision.UnifiedEvaluation?,
                                  unifiedPolicy: PredictionDecision.Policy,
                                  activeMorphology: RussianMorphology?,
                                  stabilizerRequestID: UInt64,
                                  stabilizerBinding: Binding?,
                                  lengthMode: PredictionLength,
                                  attribution: @escaping (PredictionDecision.Choice, String?) -> PredictionTelemetry.SourceAttribution?,
                                  finished: @escaping (Suggestion?, String) -> Void) {
        let pid = field.pid
        func publish(_ suffix: String, prefix: String, reason: String, usesTerm: Bool = false,
                     modelCategory: PredictionTelemetry.ModelCategory = .none) {
            guard !request.isCancelled else { return }
            let readyUptime = ProcessInfo.processInfo.systemUptime
            let typed = request.typedAhead
            let appended = String(typed.dropFirst(baseline.count))
            let computedAttr = attribution(choice, suffix)
            let primarySrc = computedAttr?.primary ?? Self.telemetrySource(for: choice.origin(for: trigger))
            var candidate = Suggestion(field: field, trigger: trigger, prefix: prefix, suffix: suffix, inputSource: source,
                                       replyContext: replyContext, dictionaryContext: dictionary, usesTerm: usesTerm)
            candidate.usesUnifiedRanker = unifiedPolicy.mode == .unifiedRanker && unifiedEval != nil
            candidate.telemetryAttribution = computedAttr
            candidate.currentSource = primarySrc
            candidate.modelCategory = modelCategory
            candidate.readyUptime = readyUptime
            if appended.isEmpty {
                guard let current = Self.readField(pid: pid), field.matches(current),
                      replyContext?.matches(current, request: request) != false else {
                    finished(nil, "prediction.changed")
                    return
                }
                candidate.field = current
                if !alternatives.isEmpty {
                    let altSource: PredictionTelemetry.Source = prefix.isEmpty ? .nextWordPhrases : .frequencyDict
                    let others = alternatives.filter { $0 != suffix }
                    let allAlts = Array(([suffix] + others).prefix(3))
                    candidate.alternatives = allAlts
                    candidate.alternativeSources = allAlts.enumerated().map { idx, _ in idx == 0 ? primarySrc : altSource }
                }
            } else {
                guard let remainder = PredictionPhrase.remaining(suffix, afterTyping: appended),
                      var advanced = Self.readAdvanced(candidate, inserted: appended, remainder: remainder, request: request) else {
                    finished(nil, "prediction.changed")
                    return
                }
                if advanced.usesTerm && !usesTerm {
                    advanced.telemetryAttribution = PredictionTelemetry.Source.attribute([.personalTerm])
                    advanced.currentSource = .personalTerm
                } else {
                    advanced.telemetryAttribution = computedAttr
                    advanced.currentSource = primarySrc
                }
                advanced.modelCategory = modelCategory
                advanced.readyUptime = readyUptime
                candidate = advanced
            }
            candidate.typedRevision = typed
            finished(candidate, candidate.usesTerm ? PredictionReferenceIndex.Source.personalDictionary.rawValue : reason)
        }
        func publishWord(_ suffix: String, prefix: String, reason: String) {
            let delay = trigger.settlingDelayMS(suffix: suffix, manual: binding != nil)
            guard delay > 0 else {
                publish(suffix, prefix: prefix, reason: reason)
                return
            }
            // Wait before AX revalidation, not after it. A new boundary
            // cancels the request and publish also checks any typed-ahead text.
            worker.asyncAfter(deadline: .now() + .milliseconds(delay)) {
                publish(suffix, prefix: prefix, reason: reason)
            }
        }
        let before, prefix, contextWord: String
        switch choice {
        case let .skip(reason):
            finished(nil, reason.rawValue)
            return
        case let .dictionary(prefix, suffix):
            publishWord(suffix, prefix: prefix, reason: "prediction.dictionary")
            return
        case let .reference(prefix, suffix, origin):
            publish(suffix, prefix: prefix, reason: origin.rawValue, usesTerm: origin == .personalDictionary)
            return
        case let .personal(prefix, suffix):
            publishWord(suffix, prefix: prefix, reason: "prediction.personal")
            return
        case let .model(text, stem, word):
            guard useLocalModel else { finished(nil, "prediction.noMatch"); return }
            (before, prefix, contextWord) = (text, stem, word)
        }
        guard !request.isCancelled, !IsSecureEventInputEnabled(),
              let current = Self.readField(pid: pid), field.matches(current), binding?.isCurrent != false else {
            finished(nil, "prediction.changed")
            return
        }
        guard let connection = PredictionRuntime.shared.connection() else { finished(nil, "prediction.modelNotReady"); return }
        // Race & privacy boundary guard immediately before HTTP dispatch:
        // 1) Runtime server/model/settings must not have changed since evaluation snapshot.
        // 2) Experimental expanded routing is strictly limited to the managed built-in local server.
        guard connection.generation == runtimeSnapshot.generation,
              PredictionRuntime.shared.isConnectionCurrent(connection) else {
            finished(nil, "prediction.changed")
            return
        }
        if !connection.isManagedBuiltInLocalServer && unifiedPolicy.mode != .legacy {
            finished(nil, "prediction.noMatch")
            return
        }
        let modelCat = Self.telemetryModelCategory(modelID: connection.modelID, hasAPIKey: connection.apiKey != nil)
        let telLang = PredictionTelemetry.Language.classify(prefix: prefix, suffix: "", before: before)
        let activeProfile = Self.resolveConfidenceProfile(
            modelID: connection.modelID,
            policy: unifiedPolicy,
            trigger: trigger,
            language: telLang,
            isManagedBuiltInLocalServer: connection.isManagedBuiltInLocalServer
        )
        // Only the managed server has our private single slot and no shared prompt cache.
        let scope = connection.isManagedBuiltInLocalServer ? connection.apiKey.map { _ in cacheScope(for: current, source: source) } : nil
        let context = scope == nil ? before : PredictiveLocalModel.stableContext(before, caretPosition: current.position)
        // A matching burst may consume the beginning of the returned phrase.
        let modelStartMS = Self.stabilizerNowMS()
        let deadline = DispatchTime.now() + .milliseconds(PredictionDecision.modelBudgetMS)
        localModel.predictScored(before: context, contextWord: contextWord, completing: !prefix.isEmpty,
                                 endpoint: connection.baseURL, apiKey: connection.apiKey, cacheScope: scope,
                                 request: request, deadline: deadline, confidence: activeProfile.candidateConfidence) { [weak self] event in
            self?.worker.async {
                guard let self, !request.isCancelled else { return }
                guard PredictionRuntime.shared.isConnectionCurrent(connection) else {
                    finished(nil, "prediction.changed")
                    return
                }
                switch event {
                case .partial(let text, let metrics), .finished(.some(let text), .some(let metrics)):
                    guard DispatchTime.now() <= deadline else { finished(nil, "prediction.timeout"); return }
                    if let unifiedEval, unifiedPolicy.mode == .unifiedRanker, let baseCtx = unifiedEval.rankContext {
                        let latencyMS = max(0.0, Self.stabilizerNowMS() - modelStartMS)
                        let modelScore = PredictionRanker.ModelScore.calibrated(
                            meanLogProb: metrics.meanLogProb,
                            firstContentTokenProb: metrics.firstContentTokenProb,
                            minTokenProb: metrics.minTokenProb,
                            tokenCount: metrics.tokenCount,
                            marginOverSecond: metrics.marginOverSecond,
                            modelID: connection.modelID,
                            task: baseCtx.task,
                            confidenceThreshold: activeProfile.activeThreshold,
                            latencyMS: latencyMS,
                            profile: activeProfile.profileID
                        )
                        guard modelScore.effectiveScore != nil else {
                            if case .finished = event { finished(nil, "prediction.lowConfidence") }
                            return
                        }
                        let modelRaw = PredictionRanker.RawCandidate(
                            insertionSuffix: text,
                            fullForm: prefix + text,
                            task: baseCtx.task,
                            sources: [.localModel],
                            modelScore: modelScore
                        )
                        let reranked = PredictionRanker.rank(
                            candidates: unifiedEval.rawFastCandidates + [modelRaw],
                            context: baseCtx,
                            poolConfig: unifiedPolicy.rankerPoolConfig,
                            scoringConfig: unifiedPolicy.rankerScoringConfig,
                            utilityPolicy: unifiedPolicy.rankerUtilityPolicy,
                            morphology: activeMorphology
                        )
                        guard let winner = reranked.decision.shownCandidate else {
                            if case .finished = event { finished(nil, "prediction.lowConfidence") }
                            return
                        }
                        let ctxBinding = Self.stabilizerContextBinding(field: field, binding: stabilizerBinding, dictionary: dictionary)
                        let nowMS = Self.stabilizerNowMS()
                        let winningSuffix = winner.candidate.insertionSuffix
                        let isFinalEvent: Bool
                        if case .finished = event { isFinalEvent = true } else { isFinalEvent = false }
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.request === request else { return }
                            let transition = self.stabilizer.receiveAsyncResponse(
                                requestID: stabilizerRequestID,
                                nowMS: nowMS,
                                contextBinding: ctxBinding,
                                rankResult: reranked
                            )
                            switch transition {
                            case .showedImmediately, .extendedVisible:
                                self.worker.async {
                                    publish(winningSuffix, prefix: prefix, reason: "prediction.model", modelCategory: modelCat)
                                }
                            case let .ignoredStaleResponse(staleReason):
                                let stabKey = PredictionTelemetry.SliceKey(
                                    language: telLang,
                                    task: Self.telemetryTask(for: trigger),
                                    trigger: self.activeOpportunityTrigger,
                                    source: .localModel,
                                    profile: .current,
                                    model: modelCat
                                )
                                self.telemetry.recordStability(key: stabKey, staleIgnored: 1)
                                if isFinalEvent && self.suggestion == nil {
                                    let reason: String
                                    switch staleReason {
                                    case .deadlinePassed: reason = "prediction.timeout"
                                    case .utilityAbstained: reason = "prediction.lowConfidence"
                                    default: reason = "prediction.changed"
                                    }
                                    self.worker.async { finished(nil, reason) }
                                }
                            case .noChange:
                                if isFinalEvent && self.suggestion == nil {
                                    self.worker.async { finished(nil, "prediction.lowConfidence") }
                                }
                            case .cleared, .deferredPendingAsync, .trimmedOnTypeAhead, .accepted, .cycled:
                                if isFinalEvent && self.suggestion == nil {
                                    self.worker.async { finished(nil, "prediction.changed") }
                                }
                            }
                        }
                        return
                    }
                    publish(text, prefix: prefix, reason: "prediction.model", modelCategory: modelCat)
                case .failed(let reason): finished(nil, reason)
                case .finished: finished(nil, "prediction.noMatch")
                }
            }
        }
    }

    // Runs on the prediction worker, after the request passes the same context guards as other sources.
    private func referenceIndex(for preferences: PredictionReferenceIndex.Preferences) -> PredictionReferenceIndex? {
        if glossaryIndex.text != preferences.glossary {
            glossaryIndex = (preferences.glossary, PredictionReferenceIndex(glossary: preferences.glossary))
        }
        return preferences.useField || !glossaryIndex.index.isEmpty ? glossaryIndex.index : nil
    }

    private static func readAdvanced(_ candidate: Suggestion, inserted: String, remainder: String,
                                     request: WordCompletionRequest) -> Suggestion? {
        let target = candidate.field
        for attempt in 0..<4 {
            guard !request.isCancelled else { return nil }
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.015) }
            guard let field = readField(pid: target.pid), CFEqual(target.element, field.element) else { return nil }
            if field.length == target.length + inserted.utf16.count,
               PredictionPhrase.matchesEdit(before: target.before, after: target.after, inserted: inserted, position: target.position,
                                            newBefore: field.before, newAfter: field.after, newPosition: field.position) {
                guard candidate.replyContext?.matches(field, request: request) != false else { return nil }
                if !candidate.usesTerm, let dictionary = candidate.dictionaryContext, AppSettings.shared.wordCompletionEnabled,
                   let term = PredictionDecision.completionStart(before: field.before, after: field.after,
                       startsAtFieldStart: field.startsAtFieldStart, dictionaryCompletion: dictionary.completion)?.term {
                    guard case let .reference(prefix, suffix, .personalDictionary) = term else { return nil }
                    return Suggestion(field: field, trigger: .completion(useContext: false), prefix: prefix,
                                      suffix: suffix, inputSource: candidate.inputSource, dictionaryContext: dictionary, usesTerm: true,
                                      binding: candidate.binding, usesUnifiedRanker: candidate.usesUnifiedRanker)
                }
                let prefix = field.before.reversed().prefix(while: { $0.isLetter }).reversed()
                return Suggestion(field: field, trigger: candidate.trigger, prefix: String(prefix),
                                  suffix: remainder, inputSource: candidate.inputSource, replyContext: candidate.replyContext,
                                  dictionaryContext: candidate.dictionaryContext, usesTerm: candidate.usesTerm, binding: candidate.binding,
                                  usesUnifiedRanker: candidate.usesUnifiedRanker)
            }
        }
        return nil
    }

    private func watch(_ candidate: Suggestion, request: WordCompletionRequest, until expiry: DispatchTime,
                       isEligible: @escaping () -> Bool) {
        // Reflow, scrolling and a growing composer can move the same insertion point between
        // AX reads. Keep the latest streamed suffix and place it at the current coordinates.
        let interval = candidate.replyContext?.source.usedOCR == true ? 1000 : 300
        worker.asyncAfter(deadline: .now() + .milliseconds(interval)) { [weak self] in
            guard !request.isCancelled else { return }
            let rightLimit = candidate.trigger.isInfill ? PredictionPhrase.InfillContext.rightLimit : 12
            let current: Field? = request.readForWatch { report in
                guard DispatchTime.now() < expiry else { return nil }
                return Self.readField(pid: candidate.field.pid, rightLimit: rightLimit, report: report)
            }
            let sameReply = current.map { candidate.replyContext?.matches($0, request: request) != false } ?? false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === request, var visible = self.suggestion else { return }
                guard let current, sameReply, visible.isCurrent, visible.field.matches(current), isEligible(),
                      !visible.trigger.isInfill || visible.field.length == current.length else { self.invalidate(); return }
                if !visible.field.hasSameLayout(as: current) {
                    visible.field = current
                    guard self.present(visible, request: request, isEligible: isEligible) else {
                        self.invalidate()
                        return
                    }
                }
                self.watch(visible, request: request, until: expiry, isEligible: isEligible)
            }
        }
    }

    private static func insert(_ suggestion: Suggestion, chunk: String,
                               request: WordCompletionRequest) -> (insertion: Insertion, field: Field?)? {
        let target = suggestion.field
        var validated: Field?
        let result = request.insert(readTarget: { () -> Field? in
            guard let current = readField(pid: target.pid),
                  target.matches(current), suggestion.replyContext?.matches(current, request: request) != false,
                  !IsSecureEventInputEnabled() else { return nil }
            if suggestion.replyContext != nil {
                guard let latest = readField(pid: target.pid), target.matches(latest) else { return nil }
            }
            return current
        }, write: { field in
            guard suggestion.isCurrent else { return false }
            if let host = suggestion.replyContext?.host, host != .mail && host != .messages {
                var writable = DarwinBoolean(false)
                if AXUIElementIsAttributeSettable(field.element, kAXSelectedTextAttribute as CFString, &writable) == .success,
                   writable.boolValue {
                    // Chromium/Electron editors may discard a posted Unicode payload. A writable
                    // AX selection targets the verified composer directly. Never retry a timed-out edit.
                    return AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString,
                                                        chunk as CFString) == .success
                }
            }
            return TextReplacer.postSuggestion(chunk, to: field.pid)
        }, verify: {
            // The target processes a posted keystroke asynchronously. Only reread the field.
            for attempt in 0..<5 {
                guard !request.isCancelled else { return false }
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.02) }
                guard let updated = readField(pid: target.pid),
                      CFEqual(updated.element, target.element) else { return false }
                guard updated.position == target.position + chunk.utf16.count else { continue }
                guard PredictionPhrase.matchesEdit(before: target.before, after: target.after, inserted: chunk,
                                                    position: target.position, newBefore: updated.before,
                                                    newAfter: updated.after, newPosition: updated.position) else { return false }
                validated = updated
                return true
            }
            return false
        })
        switch result {
        case .skipped: return nil
        case .unconfirmed: return (.unconfirmed, nil)
        case .confirmed: return (.confirmed(prefix: suggestion.prefix, suffix: chunk), validated)
        }
    }

    private static func insertInfill(_ suggestion: Suggestion, edit: PredictionPhrase.InfillEdit,
                                     request: WordCompletionRequest) -> Insertion {
        let target = suggestion.field
        let rightLimit = PredictionPhrase.InfillContext.rightLimit
        func read() -> Field? { readField(pid: target.pid, rightLimit: rightLimit) }
        func verify(advanced: Bool) -> Field? {
            let expectedPosition = target.position + edit.insertion.utf16.count
                + (advanced ? edit.borrowedSpace.utf16.count : 0)
            for attempt in 0..<5 {
                guard !request.isCancelled else { return nil }
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.02) }
                guard let updated = read(), CFEqual(updated.element, target.element) else { return nil }
                if updated.position != expectedPosition { continue }
                guard updated.length == target.length + edit.insertion.utf16.count,
                      edit.verifies(before: target.before, after: target.after, position: target.position,
                                    newBefore: updated.before, newAfter: updated.after, newPosition: updated.position,
                                    advanced: advanced) else { return nil }
                return updated
            }
            return nil
        }
        let result = request.insert(readTarget: { () -> Field? in
            guard let field = read(), target.matchesInfill(field),
                  infillContext(field)?.edit(for: edit.word) == edit else { return nil }
            return field
        }, write: { field in
            suggestion.isCurrent && !IsSecureEventInputEnabled() && TextReplacer.postSuggestion(edit.insertion, to: field.pid)
        }, verify: {
            guard let written = verify(advanced: false) else { return false }
            guard !edit.borrowedSpace.isEmpty else { return true }
            guard !request.isCancelled, let latest = read(), written.matchesInfill(latest),
                  !request.isCancelled else { return false }
            let next = latest.position + edit.borrowedSpace.utf16.count
            guard advanceCaret(in: latest, to: next, request: request) else { return false }
            return verify(advanced: true) != nil
        })
        return result == .confirmed ? .confirmedInfill : .unconfirmed
    }

    private static func advanceCaret(in field: Field, to position: Int, request: WordCompletionRequest) -> Bool {
        var writable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(field.element, kAXSelectedTextRangeAttribute as CFString, &writable)
        guard !request.isCancelled, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == field.pid else { return false }
        if result == .success, writable.boolValue {
            var range = CFRange(location: position, length: 0)
            guard let selection = AXValueCreate(.cfRange, &range) else { return false }
            return AXUIElementSetAttributeValue(field.element, kAXSelectedTextRangeAttribute as CFString, selection) == .success
        }
        // Marker-only editors can accept the same single right arrow as an ordinary keyboard event.
        return TextReplacer.postSuggestionRightArrow(to: field.pid)
    }

    private static func readField(pid: pid_t, rightLimit: Int = 12, report: (String) -> Void = { _ in }) -> Field? {
        guard !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        let focused: CFTypeRef?
        if let systemFocus = attribute(system, kAXFocusedUIElementAttribute) {
            focused = systemFocus
        } else {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.15)
            focused = attribute(app, kAXFocusedUIElementAttribute)
        }
        guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success else { return nil }
        guard WordCompletionRequest.acceptsFocus(owner: actualPID, foreground: pid,
            isBrowser: ReplyMessageReader.Host(bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) == .browser,
            browserConfirms: {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.10)
            guard let appFocus = attribute(app, kAXFocusedUIElementAttribute) else { return false }
            return CFEqual(appFocus, element)
        }) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)
        guard isEditableText(element) else { return nil }
        return snapshot(element: element, pid: pid, rightLimit: rightLimit, report: report)
    }

    private static func isEditableText(_ element: AXUIElement) -> Bool {
        let role = attribute(element, kAXRoleAttribute) as? String
        let subrole = attribute(element, kAXSubroleAttribute) as? String
        let secureRole = kAXSecureTextFieldSubrole as String
        guard role != secureRole, subrole != secureRole,
              attribute(element, kAXEnabledAttribute) as? Bool != false else { return false }

        // Web editors and some custom controls declare editability directly.
        let editable = (attribute(element, "AXIsEditable") as? Bool) ?? (attribute(element, "AXEditable") as? Bool)
        if let editable { return editable }

        // Native text controls normally advertise writable text through their AX setters.
        guard role == kAXTextAreaRole as String || role == kAXTextFieldRole as String
                || role == kAXComboBoxRole as String || role == kAXGroupRole as String else { return false }
        return [kAXSelectedTextAttribute, kAXValueAttribute].contains { name in
            var writable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success && writable.boolValue
        }
    }

    private static func snapshot(element: AXUIElement, pid: pid_t, rightLimit: Int, report: (String) -> Void) -> Field? {
        var range = CFRange()
        guard let selected = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(selected) == AXValueGetTypeID(),
              AXValueGetValue(selected as! AXValue, .cfRange, &range) else {
            if let field = markerSnapshot(element: element, pid: pid, rightLimit: rightLimit) { return field }
            report("prediction.caret")
            return nil
        }
        guard range.length == 0, range.location > 0 else { return nil }
        let left = max(0, range.location - 128)
        let nearby: (before: String, after: String, length: Int)?
        if let length = attribute(element, kAXNumberOfCharactersAttribute) as? Int, length >= range.location,
           let before = text(element, from: left, length: range.location - left),
           let after = text(element, from: range.location, length: min(rightLimit, length - range.location)) {
            nearby = (before, after, length)
        } else if let value = attribute(element, kAXValueAttribute) as? NSString,
                  value.length >= range.location {
            nearby = (value.substring(with: NSRange(location: left, length: range.location - left)),
                      value.substring(with: NSRange(location: range.location, length: min(rightLimit, value.length - range.location))),
                      value.length)
        } else {
            if let field = markerSnapshot(element: element, pid: pid, rightLimit: rightLimit) { return field }
            report("prediction.field")
            return nil
        }
        guard let (before, after, length) = nearby,
              let geometry = CaretLocator.inlineGeometry(in: element, at: range.location, before: before, after: after, viewport: frame(of: element)) else {
            if let field = markerSnapshot(element: element, pid: pid, rightLimit: rightLimit) { return field }
            report("prediction.caret")
            return nil
        }
        return Field(element: element, pid: pid, position: range.location, length: length, before: before, after: after,
                     startsAtFieldStart: left == 0, endsAtFieldEnd: length - range.location <= rightLimit,
                     geometry: geometry, viewport: frame(of: element))
    }

    // Web editors can expose selection and bounds as text markers instead of UTF-16 ranges.
    private static func markerSnapshot(element: AXUIElement, pid: pid_t, rightLimit: Int) -> Field? {
        func parameter(_ name: String, _ value: CFTypeRef) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element, name as CFString, value, &result) == .success else { return nil }
            return result
        }

        let length = "AXLengthForTextMarkerRange"
        let start = "AXStartTextMarkerForTextMarkerRange"
        let end = "AXEndTextMarkerForTextMarkerRange"
        let span = "AXTextMarkerRangeForUnorderedTextMarkers"
        let string = "AXStringForTextMarkerRange"
        guard let selected = attribute(element, "AXSelectedTextMarkerRange"),
              parameter(length, selected) as? Int == 0,
              let cursor = parameter(start, selected),
              let full = parameter("AXTextMarkerRangeForUIElement", element),
              let count = parameter(length, full) as? Int, (1...16_384).contains(count),
              let first = parameter(start, full), let last = parameter(end, full),
              let left = parameter(span, [first, cursor] as CFArray),
              let right = parameter(span, [cursor, last] as CFArray),
              let before = parameter(string, left) as? NSString,
              let after = parameter(string, right) as? NSString,
              before.length > 0, before.length + after.length == count else { return nil }
        let leftText = before.substring(from: max(0, before.length - 128))
        let rightText = after.substring(to: min(rightLimit, after.length))
        guard let geometry = CaretLocator.inlineGeometry(in: element, at: before.length,
            before: leftText, after: rightText, viewport: frame(of: element), selectedMarker: selected) else { return nil }
        return Field(element: element, pid: pid, position: before.length, length: count,
                     before: leftText,
                     after: rightText, startsAtFieldStart: before.length <= 128,
                     endsAtFieldEnd: after.length <= rightLimit,
                     geometry: geometry, viewport: frame(of: element))
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func text(_ element: AXUIElement, from start: Int, length: Int) -> String? {
        guard length > 0 else { return "" }
        var range = CFRange(location: start, length: length)
        guard let value = AXValueCreate(.cfRange, &range) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                         value, &result) == .success,
              let string = result as? String, string.utf16.count == length else { return nil }
        return string
    }

    private static func keyboardLayoutID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let type = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
              CFEqual(Unmanaged<CFString>.fromOpaque(type).takeUnretainedValue(), kTISTypeKeyboardLayout),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    private func show(_ candidate: inout Suggestion) -> Bool {
        // The ordinal is presentation only. Neither the accepted string nor
        // the text verified by AX can contain the separator or number.
        candidate.displayedSuffix = candidate.suffix
        let marker = candidate.marker
        let title = candidate.displayedSuffix + marker
        if let renderPreview { return renderPreview(title) }
        let caret = CaretLocator.flipToCocoa(candidate.field.bounds)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(caret.insetBy(dx: -1, dy: 0)) }) else { return false }
        let label = NSTextField(labelWithString: title)
        label.font = candidate.field.geometry.font ?? .systemFont(ofSize: min(32, max(9, caret.height * 0.78)))
        label.textColor = .systemGray
        if candidate.trigger.isInfill {
            return showBubble(label, near: caret, on: screen)
        }
        let fieldRight = candidate.field.viewport.map { CaretLocator.flipToCocoa($0).maxX } ?? screen.visibleFrame.maxX
        func fit() -> NSRect? {
            label.sizeToFit()
            label.setFrameOrigin(.zero)
            let frame = CaretLocator.inlineFrame(caret: caret, label: label)
            return screen.visibleFrame.contains(frame) && frame.maxX <= fieldRight ? frame : nil
        }
        var fitted = fit()
        // Close to the right edge, show exactly the word the shortcut would accept.
        if fitted == nil {
            candidate.displayedSuffix = PredictionPhrase.firstChunk(candidate.suffix)
            label.stringValue = candidate.displayedSuffix + marker
            fitted = fit()
        }
        guard let frame = fitted else { return showBubble(label, near: caret, on: screen) }

        displayOverlay(label, frame: frame)
        return true
    }

    private func showBubble(_ label: NSTextField, near caret: CGRect, on screen: NSScreen) -> Bool {
        label.sizeToFit()
        let padding = NSSize(width: 7, height: 3)
        let size = NSSize(width: label.frame.width + padding.width * 2, height: label.frame.height + padding.height * 2)
        guard let frame = CaretLocator.suggestionBubble(caret: caret, size: size,
                                                        visible: screen.visibleFrame) else { return false }
        let bubble = NSView(frame: CGRect(origin: .zero, size: size))
        bubble.wantsLayer = true
        bubble.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        bubble.layer?.cornerRadius = 5
        bubble.layer?.borderWidth = 1
        bubble.layer?.borderColor = NSColor.separatorColor.cgColor
        label.textColor = .labelColor
        label.setFrameOrigin(CGPoint(x: padding.width, y: padding.height))
        bubble.addSubview(label)
        displayOverlay(bubble, frame: frame)
        return true
    }

    private func displayOverlay(_ content: NSView, frame: CGRect) {
        if overlay == nil {
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            // A fading completion can remain onscreen after its request
            // has been cancelled and overlap the next word's preview.
            window.animationBehavior = .none
            window.level = .floating
            window.ignoresMouseEvents = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.collectionBehavior = [.moveToActiveSpace, .ignoresCycle, .fullScreenAuxiliary]
            overlay = window
        }
        overlay?.contentView = content
        overlay?.setFrame(frame, display: true)
        overlay?.orderFrontRegardless()
    }
}
