import AppKit

// Exercise the whole final-recognition path with both production dictionaries.
// Only the speech engine, proofreaders and external editor supply fixture data.
func checkPersonalDictation(in store: PersonalDictionary) throws {
    let app = "org.example.editor"
    let oldRules = VoiceDictionary.shared.pairs()
    VoiceDictionary.shared.setAll([("тайм прогресс", "Legacy"), ("кейбуп", "Keyboop")])
    defer {
        set_recognized_phrase("")
        VoiceDictionary.shared.setAll(oldRules)
        Engine.bundleID = "test"
        settings.voiceNoCapital = false
        settings.voicePostProcessEnabled = false
        URLSession.lock.withLock { URLSession.reply = nil }
        SageRuntime.reply = nil
    }

    func dictate(_ label: String, _ heard: String, _ expected: String, bundle: String = "org.example.editor",
                 noCapital: Bool = false, sage: String? = nil, ai: String? = nil, explicitAI: Bool = false, requests: Int = 0,
                 afterStart: () throws -> Void = {}) throws {
        resetEditor()
        Engine.bundleID = bundle
        settings.voiceNoCapital = noCapital
        settings.voicePostProcessProvider = .local
        settings.voicePostProcessEnabled = ai != nil && !explicitAI
        SageRuntime.reply = sage
        URLSession.lock.withLock {
            URLSession.hosts = []
            URLSession.reply = ai
        }
        set_recognized_phrase(heard)
        start(force: explicitAI)
        try afterStart()
        voice.end()
        finished()
        check(TextReplacer.text == expected && insertions == 1 && NSPasteboard.general.contents == "unchanged", label)
        if ai != nil {
            check(URLSession.lock.withLock { URLSession.hosts.count == requests }, label + " (requests)")
        }
    }

    try dictate("legacy rules without personal terms", "тайм прогресс и кейбуп", "Legacy и Keyboop")
    try dictate("ordinary AI without personal terms", "новая фраза", "Новая фраза.", ai: "Новая фраза.", requests: 1)

    var term = PersonalTerm(heard: "тайм прогресс", spelling: "TimeProgress", dictation: true, suggestions: false,
                            protection: false, bundleID: app, project: "Alpha")
    try store.upsert(term)
    try store.upsert(PersonalTerm(heard: term.heard, spelling: "NextProject", bundleID: app, project: "Beta"))
    try store.selectProject("Alpha")
    try dictate("local spelling wins, other words still use legacy rules", "тайм прогресс и кейбуп.", "TimeProgress и Keyboop.",
                noCapital: true, sage: "тайм прогрес и кейбуп.", ai: "Чужой ответ.")
    check(WeeklyActivity.shared.counts == [3], "weekly word count uses final spelling, once")
    try dictate("canonical spelling and sentence case", "Сначала. timeprogress и кейбуп.", "сначала. TimeProgress и Keyboop.",
                noCapital: true, ai: "Чужой ответ.", explicitAI: true)
    try dictate("local proofreading can add punctuation around a dictation term", "Открой тайм прогресс", "Открой TimeProgress!",
                sage: "Открой тайм прогресс!")
    try dictate("removing fillers reveals a personal term before AI", "тайм эм прогресс", "TimeProgress", ai: "Чужой ответ.")
    try dictate("local correction reveals a personal term before AI", "Открой тайм прогрес", "Открой TimeProgress.",
                sage: "Открой тайм прогресс.", ai: "Чужой ответ.")
    try dictate("another application keeps its legacy rule", "тайм прогресс", "Legacy", bundle: "org.example.other")
    TextReplacer.receiver = 12348
    TextReplacer.observation = TextReplacer.Target.EditorChanges(pid: 12348)
    TextReplacer.field = AXUIElementCreateApplication(12348)
    try dictate("nonactivating panel does not inherit another app's entry", "тайм прогресс", "Legacy")
    try store.upsert(PersonalTerm(heard: term.heard, spelling: "OverlayTerm", bundleID: "org.example.overlay"))
    try dictate("nonactivating panel gets its own entry", "тайм прогресс", "OverlayTerm")
    TextReplacer.receiver = 12345
    TextReplacer.observation = TextReplacer.Target.EditorChanges(pid: 12345)
    TextReplacer.field = AXUIElementCreateApplication(12345)
    try dictate("scope fixed at recording start", "тайм прогресс", "TimeProgress", noCapital: true) {
        Engine.bundleID = "org.example.other"
        try store.selectProject("Beta")
    }
    try dictate("subsequent recording uses new project", "тайм прогресс", "NextProject", noCapital: true)
    try store.selectProject("Alpha")
    resetEditor()
    set_recognized_phrase(term.heard)
    try withHeldRecognition {
        start(); voice.end()
        try store.selectProject("Beta")
        start(); voice.end()
        try store.selectProject("Alpha")
    }
    check(TextReplacer.text == "TimeProgressNextProject" && insertions == 2,
          "queued phrases each retain their own project and spelling")
    VoiceDictionary.shared.setAll(VoiceDictionary.shared.pairs() + [("источник", "TimeProgress")])
    try dictate("legacy output introducing a personal spelling stays local", "источник", "TimeProgress", ai: "Чужой ответ.")
    try dictate("editing a rule during recording affects future sessions", "тайм прогресс", "TimeProgress") {
        term.dictation = false
        term.suggestions = true
        try store.upsert(term)
    }
    try dictate("suggestion-only entry does not replace speech", "тайм прогресс", "Legacy")
    try store.upsert(PersonalTerm(heard: "эм эн", spelling: "MName"))
    try dictate("pronunciation survives filler removal", "эм эн и кейбуп", "MName и Keyboop", ai: "Чужой ответ.")

    try store.upsert(PersonalTerm(spelling: "Север", dictation: false, suggestions: false, protection: true))
    try dictate("SAGE cannot rename a protected term", "Наш проект Север.", "Наш проект Север.", sage: "Наш проект Сервер.")
    try dictate("AI cannot change a protected term's case", "Наш проект Север.", "Наш проект Север.",
                ai: "Наш проект север.", requests: 1)
    try dictate("punctuation around a protected term is allowed", "Наш проект Север", "Наш проект Север!",
                sage: "Наш проект Север!")
    try dictate("explicit case survives output settings", "Север работает.", "Север работает.", noCapital: true)
    VoiceDictionary.shared.setAll([("север", "Юг"), ("кейбуп", "Keyboop")])
    try dictate("old dictionary may change only unprotected fragments", "Север и кейбуп.", "Север и Keyboop.")
    try store.upsert(PersonalTerm(heard: "биржа", spelling: "Биржа Inc.", protection: false))
    settings.voiceNoFinalPeriod = true
    try dictate("period belongs to a personal spelling", "биржа", "Биржа Inc.")
    try dictate("ordinary trailing period still removed", "биржа работает.", "Биржа Inc. работает")
    settings.voiceNoFinalPeriod = false
    try store.upsert(PersonalTerm(heard: "бета", spelling: "Альфа–Бета"))
    settings.voiceNoEmDash = true
    try dictate("keep dash inside name only", "бета — проект.", "Альфа–Бета - проект.")
    check(WeeklyActivity.shared.counts == [2], "standalone punctuation is not a dictated word")
    settings.voiceNoEmDash = false
}
