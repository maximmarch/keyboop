import Foundation

var passedChecks = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("FAIL [\(file):\(line)]: \(message)\n", stderr)
        exit(1)
    }
    passedChecks += 1
}

// MARK: - 1. Graceful Fallback Tests (Missing / Corrupt / Unsupported Version)

do {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("keyboop-morph-fallback-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // Missing resource
    let missingURL = tempDir.appendingPathComponent("does_not_exist.json")
    let missingMorph = RussianMorphology.load(from: missingURL)
    expect(!missingMorph.isAvailable, "Missing resource must disable morphology")
    expect(missingMorph.morphologicalAnalysis(for: "предложение").isEmpty, "Missing resource must return empty parses")
    let missingScore = missingMorph.agreementScore(leftContextWords: ["ваше"], candidateWord: "предложение", prefix: "предлож")
    expect(missingScore.score == 0.0, "Missing resource must return neutral score 0.0")
    expect(missingScore.reason == .unavailable, "Missing resource reason must be .unavailable")

    // Corrupted JSON
    let corruptURL = tempDir.appendingPathComponent("corrupt.json")
    try Data("{not valid json!!!".utf8).write(to: corruptURL)
    let corruptMorph = RussianMorphology.load(from: corruptURL)
    expect(!corruptMorph.isAvailable, "Corrupt JSON must disable morphology cleanly")
    expect(corruptMorph.agreementScore(leftContextWords: ["ваше"], candidateWord: "предложение", prefix: "предлож").score == 0.0,
           "Corrupt JSON must return neutral score 0.0")

    // Binary garbage
    let garbageURL = tempDir.appendingPathComponent("garbage.json")
    try Data([0x00, 0xFF, 0xDE, 0xAD, 0xBE, 0xEF]).write(to: garbageURL)
    let garbageMorph = RussianMorphology.load(from: garbageURL)
    expect(!garbageMorph.isAvailable, "Binary garbage must disable morphology cleanly")
    expect(garbageMorph.agreementScore(leftContextWords: ["к", "новому"], candidateWord: "проекту", prefix: "проект").score == 0.0,
           "Binary garbage must return neutral score 0.0")

    // Unsupported version (too new)
    let futureVersionURL = tempDir.appendingPathComponent("future.json")
    try Data("""
    {"version":999,"source":"test","openCorporaRevision":"417150","tags":[],"lemmas":"","entries":""}
    """.utf8).write(to: futureVersionURL)
    let futureMorph = RussianMorphology.load(from: futureVersionURL)
    expect(!futureMorph.isAvailable, "Unsupported future version must disable morphology cleanly")
    expect(futureMorph.agreementScore(leftContextWords: ["ваше"], candidateWord: "предложение", prefix: "предлож").reason == .unavailable,
           "Unsupported version must report .unavailable")

    // Unsupported version (0)
    let zeroVersionURL = tempDir.appendingPathComponent("zero.json")
    try Data("""
    {"version":0,"source":"test","openCorporaRevision":"417150","tags":[],"lemmas":"","entries":""}
    """.utf8).write(to: zeroVersionURL)
    let zeroMorph = RussianMorphology.load(from: zeroVersionURL)
    expect(!zeroMorph.isAvailable, "Version 0 must disable morphology cleanly")

    // Corrupted entries payload inside valid JSON envelope
    let badPayloadURL = tempDir.appendingPathComponent("bad_payload.json")
    try Data("""
    {"version":1,"source":"test","openCorporaRevision":"417150","tags":[1],"lemmas":"тест","entries":"слово\\t99999999999999999999"}
    """.utf8).write(to: badPayloadURL)
    let badPayloadMorph = RussianMorphology.load(from: badPayloadURL)
    expect(!badPayloadMorph.isAvailable, "Out-of-range parse codes must disable morphology cleanly")
}

// MARK: - 2. Load Bundled Resource & Measure Load Latency

let loadStart = DispatchTime.now().uptimeNanoseconds
let morph = RussianMorphology.loadDefault()
let loadEnd = DispatchTime.now().uptimeNanoseconds
let loadMs = Double(loadEnd - loadStart) / 1_000_000.0

expect(morph.isAvailable, "Bundled morphology_ru_v1.json must load cleanly via KEYBOOP_DATA_DIR")
expect(morph.wordCount >= 30_000, "Bundled morphology index should cover substantial Russian vocabulary (got \(morph.wordCount))")
expect(morph.openCorporaRevision == "417150", "Resource must reference OpenCorpora revision 417150")

func score(_ context: [String], _ candidate: String, prefix: String = "") -> MorphAgreementResult {
    let result = morph.agreementScore(leftContextWords: context, candidateWord: candidate, prefix: prefix)
    expect(abs(result.score) <= RussianMorphology.maxAdjustment + 1e-9,
           "Score \(result.score) exceeded soft bound \(RussianMorphology.maxAdjustment) for \(context) -> \(candidate)")
    expect(result.confidence >= 0.0 && result.confidence <= 1.0,
           "Confidence \(result.confidence) out of [0, 1] for \(context) -> \(candidate)")
    return result
}

func expectPreferred(_ context: [String], preferred: String, over alternatives: [String], prefix: String, label: String) {
    let best = score(context, preferred, prefix: prefix)
    expect(best.score > 0.0, "\(label): expected positive score for '\(preferred)', got \(best.score) (\(best.reason))")
    for alt in alternatives {
        let other = score(context, alt, prefix: prefix)
        expect(best.score > other.score,
               "\(label): expected '\(preferred)' (\(best.score)) > '\(alt)' (\(other.score))")
    }
}

// MARK: - 3. Multiple Parses Retained Per Wordform

do {
    let staliParses = morph.morphologicalAnalysis(for: "стали")
    expect(staliParses.count >= 2, "'стали' must retain multiple parses, got \(staliParses.count)")
    let hasNounStal = staliParses.contains { $0.pos == .noun && $0.gender == .femn && $0.cases.contains(.gent) }
    let hasVerbStat = staliParses.contains { $0.pos == .verb && $0.verbTense == .past && $0.number == .plur }
    expect(hasNounStal, "'стали' must retain NOUN femn gent parse (сталь)")
    expect(hasVerbStat, "'стали' must retain VERB past plur parse (стать)")

    let predlozheniya = morph.morphologicalAnalysis(for: "предложения")
    expect(predlozheniya.contains { $0.pos == .noun && $0.number == .sing && $0.cases.contains(.gent) },
           "'предложения' must retain sing gent parse")
    expect(predlozheniya.contains { $0.pos == .noun && $0.number == .plur && $0.cases.contains(.nomn) },
           "'предложения' must retain plur nomn parse")
    expect(predlozheniya.allSatisfy { $0.lemmaId > 0 && !$0.lemma.isEmpty },
           "'предложения' parses must carry valid lemma and lemmaId")

    let pechParses = morph.morphologicalAnalysis(for: "печь")
    expect(pechParses.contains { $0.pos == .noun } && pechParses.contains { $0.pos == .infinitive },
           "'печь' must retain both NOUN and INFN parses")

    let stekloParses = morph.morphologicalAnalysis(for: "стекло")
    expect(stekloParses.contains { $0.pos == .noun && $0.gender == .neut },
           "'стекло' must retain NOUN neut parse")
}

// MARK: - 4. Spec & Plan Agreement Cases on Identical Prefixes

expectPreferred(["ваше"], preferred: "предложение", over: ["предложения", "предложений"], prefix: "предлож", label: "ваше предлож…")
expectPreferred(["Рассмотрим", "ваше"], preferred: "предложение", over: ["предложения", "предложений"], prefix: "предлож", label: "Рассмотрим ваше предлож…")
expectPreferred(["ваши"], preferred: "предложения", over: ["предложение", "предложений"], prefix: "предлож", label: "ваши предлож…")
expectPreferred(["качественные"], preferred: "предложения", over: ["предложение", "предложений"], prefix: "предлож", label: "качественные предлож…")
expectPreferred(["нет"], preferred: "предложений", over: ["предложения", "предложение"], prefix: "предлож", label: "нет предлож…")
expectPreferred(["Нет", "новых"], preferred: "предложений", over: ["предложения", "предложение"], prefix: "предлож", label: "Нет новых предлож…")
expectPreferred(["нет", "нового"], preferred: "предложения", over: ["предложений", "предложение"], prefix: "предлож", label: "нет нового предлож…")
expectPreferred(["к", "новому"], preferred: "проекту", over: ["проекте", "проекта", "проект"], prefix: "проект", label: "к новому проект…")
expectPreferred(["о", "новом"], preferred: "проекте", over: ["проекту", "проекта", "проект"], prefix: "проект", label: "о новом проект…")

// MARK: - 5. General Non-Spec Lemmas & Constructions

// Adjective + Noun across genders, numbers, and cases
expectPreferred(["новая"], preferred: "задача", over: ["задачи", "задачу", "задачей"], prefix: "задач", label: "новая задач…")
expectPreferred(["новую"], preferred: "задачу", over: ["задача", "задачей", "задаче"], prefix: "задач", label: "новую задач…")
expectPreferred(["важного"], preferred: "решения", over: ["решение", "решению", "решением"], prefix: "решен", label: "важного решен…")
expectPreferred(["интересную"], preferred: "книгу", over: ["книга", "книге", "книгой"], prefix: "книг", label: "интересную книг…")
expectPreferred(["большие"], preferred: "изменения", over: ["изменение", "изменений", "изменением"], prefix: "изменен", label: "большие изменен…")
expectPreferred(["текущего"], preferred: "документа", over: ["документ", "документу", "документе"], prefix: "документ", label: "текущего документ…")

// Preposition + Adjective + Noun (various unambiguous & disambiguated prepositions)
expectPreferred(["для", "нашего"], preferred: "клиента", over: ["клиент", "клиенту", "клиенте"], prefix: "клиент", label: "для нашего клиент…")
expectPreferred(["без", "лишних"], preferred: "вопросов", over: ["вопрос", "вопросу", "вопросе"], prefix: "вопрос", label: "без лишних вопрос…")
expectPreferred(["перед", "важной"], preferred: "встречей", over: ["встреча", "встречу", "встрече"], prefix: "встреч", label: "перед важной встреч…")
expectPreferred(["при", "каждом"], preferred: "запуске", over: ["запуск", "запуску", "запуска"], prefix: "запуск", label: "при каждом запуск…")
expectPreferred(["к"], preferred: "документу", over: ["документ", "документа", "документе"], prefix: "документ", label: "к документ…")
expectPreferred(["для"], preferred: "системы", over: ["система", "систему", "системой"], prefix: "систем", label: "для систем…")

// Quantifiers governing genitive
expectPreferred(["много"], preferred: "вопросов", over: ["вопрос", "вопросу"], prefix: "вопрос", label: "много вопрос…")
expectPreferred(["несколько"], preferred: "вариантов", over: ["вариант", "варианту"], prefix: "вариант", label: "несколько вариант…")

// Subject + Verb agreement in simple constructions
expectPreferred(["мы"], preferred: "работаем", over: ["работает", "работаешь", "работают"], prefix: "работа", label: "мы работа…")
expectPreferred(["он"], preferred: "работает", over: ["работаем", "работаешь", "работают"], prefix: "работа", label: "он работа…")
expectPreferred(["они"], preferred: "работают", over: ["работает", "работаем", "работаешь"], prefix: "работа", label: "они работа…")
expectPreferred(["система"], preferred: "работает", over: ["работают", "работаем"], prefix: "работа", label: "система работа…")
expectPreferred(["участники"], preferred: "обсуждают", over: ["обсуждает", "обсуждаем"], prefix: "обсужд", label: "участники обсужд…")
expectPreferred(["она"], preferred: "пришла", over: ["пришли", "пришёл"], prefix: "приш", label: "она приш…")
expectPreferred(["они"], preferred: "пришли", over: ["пришла", "пришёл"], prefix: "приш", label: "они приш…")

// MARK: - 6. Homonymy & Multi-Case Preposition Safeguards

do {
    // 'стали' in verbal vs nominal contexts
    let oniStali = score(["они"], "стали", prefix: "ста")
    expect(oniStali.score > 0.0, "'они стали' should agree via verb past plur parse, got \(oniStali.score)")
    expect(oniStali.isAmbiguous, "'стали' candidate must flag ambiguity")

    let izStali = score(["из"], "стали", prefix: "ста")
    expect(izStali.score > 0.0, "'из стали' should agree via noun gent parse, got \(izStali.score)")
    expect(izStali.isAmbiguous, "'из стали' must flag ambiguity")

    // 'стали' as ambiguous left context must NOT falsely penalize valid continuations
    let staliRabotat = score(["стали"], "работать", prefix: "раб")
    expect(staliRabotat.score >= 0.0, "'стали работать' must not be penalized, got \(staliRabotat.score)")

    // Multi-case prepositions MUST NOT be treated as single-case!
    // "в": accs | loct
    let vProekt = score(["в"], "проект", prefix: "про")
    let vProekte = score(["в"], "проекте", prefix: "про")
    let vProektu = score(["в"], "проекту", prefix: "про")
    expect(vProekt.score >= 0.0 && vProekte.score >= 0.0, "'в' must allow BOTH accs ('проект') and loct ('проекте')")
    expect(abs(vProekt.score - vProekte.score) < 0.03,
           "Bare multi-case 'в' must not strongly force single case: 'проект'=\(vProekt.score) vs 'проекте'=\(vProekte.score)")
    expect(vProekt.isAmbiguous && vProekte.isAmbiguous, "Multi-case 'в' must report ambiguity")
    expect(vProektu.score < vProekte.score, "'в проекту' (datv) must score below valid 'в проекте'")

    // "на": accs | loct
    let naStol = score(["на"], "стол", prefix: "сто")
    let naStole = score(["на"], "столе", prefix: "сто")
    let naStolu = score(["на"], "столу", prefix: "сто")
    expect(naStol.score >= 0.0 && naStole.score >= 0.0, "'на' must allow BOTH accs and loct")
    expect(abs(naStol.score - naStole.score) < 0.03, "Bare multi-case 'на' must not force single case")
    expect(naStolu.score < naStole.score, "'на столу' (datv) must score below valid 'на столе'")

    // "о": accs | loct
    let oProekte = score(["о"], "проекте", prefix: "про")
    let oProekt = score(["о"], "проект", prefix: "про")
    let oProektu = score(["о"], "проекту", prefix: "про")
    expect(oProekte.score >= 0.0 && oProekt.score >= 0.0, "'о' must allow BOTH loct and accs")
    expect(oProekte.isAmbiguous, "Bare multi-case 'о' must report ambiguity")
    expect(oProektu.score < oProekte.score, "'о проекту' (datv) must score below 'о проекте'")

    // "с": gent | accs | ablt
    let sProekta = score(["с"], "проекта", prefix: "про")
    let sProektom = score(["с"], "проектом", prefix: "про")
    let sProekte = score(["с"], "проекте", prefix: "про")
    expect(sProekta.score >= 0.0 && sProektom.score >= 0.0, "'с' must allow BOTH gent and ablt")
    expect(sProekta.isAmbiguous && sProektom.isAmbiguous, "Multi-case 'с' must report ambiguity")
    expect(sProekte.score < sProektom.score, "'с проекте' (loct) must score below 'с проектом'")

    // "за": accs | ablt
    let zaProekt = score(["за"], "проект", prefix: "про")
    let zaProektom = score(["за"], "проектом", prefix: "про")
    let zaProekte = score(["за"], "проекте", prefix: "про")
    expect(zaProekt.score >= 0.0 && zaProektom.score >= 0.0, "'за' must allow BOTH accs and ablt")
    expect(zaProekte.score < zaProektom.score, "'за проекте' (loct) must score below 'за проектом'")

    // "по": datv | accs | loct
    let poProektu = score(["по"], "проекту", prefix: "про")
    let poProektom = score(["по"], "проектом", prefix: "про")
    expect(poProektu.score >= 0.0, "'по проекту' (datv) must be compatible")
    expect(poProektu.isAmbiguous, "Multi-case 'по' must report ambiguity")
    expect(poProektom.score < poProektu.score, "'по проектом' (ablt) must score below 'по проекту'")
}

// MARK: - 7. «е/ё» Handling (Lookup Without Prefix Modification)

do {
    // Explicit "всё" (neut sing) must NEVER fold to plural "все"
    let vsyoParses = morph.morphologicalAnalysis(for: "всё")
    expect(!vsyoParses.isEmpty, "'всё' must have parses")
    expect(vsyoParses.allSatisfy { $0.number == .sing && $0.gender == .neut },
           "'всё' must strictly stay sing neut, never fold to plural 'все'")
    expectPreferred(["всё"], preferred: "предложение", over: ["предложения", "предложений"], prefix: "предлож", label: "всё предлож…")

    // Exact "все" (plur)
    expectPreferred(["все"], preferred: "предложения", over: ["предложение", "предложений"], prefix: "предлож", label: "все предлож…")
    expectPreferred(["Все"], preferred: "участники", over: ["участник", "участнику"], prefix: "участн", label: "Все участн…")

    // "узнаем" vs "узнаём": both agree with "мы" when prefix is "узна"
    let myUznaem = score(["мы"], "узнаем", prefix: "узна")
    let myUznayom = score(["мы"], "узнаём", prefix: "узна")
    expect(myUznaem.score > 0.0, "'мы узнаем' with prefix 'узна' must agree")
    expect(myUznayom.score > 0.0, "'мы узнаём' with prefix 'узна' must agree")

    // NEVER modify already-typed prefix letters (е vs ё)!
    expect(!RussianMorphology.preservesTypedPrefix(prefix: "узнаем", candidate: "узнаём"),
           "prefix 'узнаем' must NOT match candidate 'узнаём' (would rewrite typed 'е' to 'ё')")
    expect(!RussianMorphology.preservesTypedPrefix(prefix: "узнаём", candidate: "узнаем"),
           "prefix 'узнаём' must NOT match candidate 'узнаем' (would rewrite typed 'ё' to 'е')")
    expect(RussianMorphology.preservesTypedPrefix(prefix: "узна", candidate: "узнаём"),
           "prefix 'узна' preserves all typed letters for 'узнаём'")

    let blockedYo = score(["мы"], "узнаём", prefix: "узнаем")
    expect(blockedYo.score == 0.0 && blockedYo.reason == .prefixMismatch,
           "Candidate modifying typed 'е' to 'ё' must be neutral .prefixMismatch, got \(blockedYo)")
    expect(blockedYo.features.contains(.prefixModificationBlocked),
           "Prefix modification block flag must be set")

    let blockedE = score(["мы"], "узнаем", prefix: "узнаём")
    expect(blockedE.score == 0.0 && blockedE.reason == .prefixMismatch,
           "Candidate modifying typed 'ё' to 'е' must be neutral .prefixMismatch")

    // "е -> ё" lookup in analysis and context without modifying typed letters
    let elkaParses = morph.morphologicalAnalysis(for: "елка")
    expect(elkaParses.contains { $0.pos == .noun && $0.gender == .femn && $0.matchedViaYoFallback },
           "'елка' must resolve to 'ёлка' via е->ё fallback")

    let chernyProekt = score(["черный"], "проект", prefix: "про")
    let chernyProektu = score(["черный"], "проекту", prefix: "про")
    expect(chernyProekt.score > 0.0 && chernyProekt.score > chernyProektu.score,
           "'черный' (via е->ё lookup to 'чёрный') must agree with 'проект' over 'проекту'")

    // Candidate with ё after untyped prefix vs inside typed prefix
    let novogoOtchetaBlocked = score(["нового"], "отчёта", prefix: "отче")
    expect(novogoOtchetaBlocked.score == 0.0 && novogoOtchetaBlocked.reason == .prefixMismatch,
           "'отче' must not be modified to 'отчёта'")
    let novogoOtchetaAllowed = score(["нового"], "отчёта", prefix: "отч")
    expect(novogoOtchetaAllowed.score > 0.0,
           "'отч' -> 'отчёта' keeps typed prefix intact and agrees with 'нового'")

    // Preposition + е-typed pronominal adjective ("о всем проекте", "о моем проекте") via е->ё disambiguation
    expectPreferred(["о", "всем"], preferred: "проекте", over: ["проекту", "проекта"], prefix: "проект", label: "о всем проект…")
    expectPreferred(["о", "моем"], preferred: "проекте", over: ["проекту", "проекта"], prefix: "проект", label: "о моем проект…")

    // ALL-CAPS and NFD decomposed Unicode (e.g. е + combining diaeresis)
    expectPreferred(["ВАШЕ"], preferred: "ПРЕДЛОЖЕНИЕ", over: ["ПРЕДЛОЖЕНИЯ", "ПРЕДЛОЖЕНИЙ"], prefix: "ПРЕДЛОЖ", label: "ВАШЕ ПРЕДЛОЖ…")
    expectPreferred(["К", "НОВОМУ"], preferred: "ПРОЕКТУ", over: ["ПРОЕКТЕ", "ПРОЕКТА"], prefix: "ПРОЕКТ", label: "К НОВОМУ ПРОЕКТ…")
    expectPreferred(["все\u{0308}"], preferred: "предложение", over: ["предложения", "предложений"], prefix: "предлож", label: "NFD всё предлож…")
    let nfdOtcheta = score(["нового"], "отче\u{0308}та", prefix: "отч")
    expect(nfdOtcheta.score > 0.0, "NFD 'отче\\u{0308}та' must normalize to NFC and agree with 'нового'")
}

// MARK: - 8. Neutrality & Safety Cases

do {
    // Proper names & surnames (both capitalized and tagged lowercase/sentence-initial) -> MUST be neutral (0.0)
    for (ctx, cand, pfx) in [
        (["для"], "Петрова", "Петр"),
        (["позвони"], "Иванову", "Иван"),
        (["Позвони", "Петрову"], "завтра", "зав"),
        (["Уважаемый"], "Александр", "Алекс"),
        (["с"], "Елкиным", "Елк"),
        (["в"], "Москве", "Моск"),
        (["Иванов"], "работает", "раб"),
        (["для"], "иванова", "иван"),
        (["в"], "москве", "моск")
    ] {
        let res = score(ctx, cand, prefix: pfx)
        expect(res.score == 0.0, "Proper name/surname case \(ctx) -> '\(cand)' must be neutral 0.0, got \(res.score) (\(res.reason))")
    }

    // Unknown words / neologisms -> MUST be neutral (0.0)
    for (ctx, cand, pfx) in [
        (["ваше"], "квазибрух", "кваз"),
        (["к", "новому"], "киберфлуксу", "киб"),
        (["квазибрух"], "предложение", "предлож"),
        (["для", "квазибруха"], "проекту", "проект")
    ] {
        let res = score(ctx, cand, prefix: pfx)
        expect(res.score == 0.0, "Unknown word case \(ctx) -> '\(cand)' must be neutral 0.0, got \(res.score) (\(res.reason))")
    }

    // Latin / technical terms -> MUST be neutral (0.0)
    for (ctx, cand, pfx) in [
        (["в"], "Xcode", "Xco"),
        (["на"], "Swift", "Swi"),
        (["к", "новому"], "API", "AP"),
        (["ваше"], "keyboop", "key"),
        (["в", "Xcode"], "проекту", "проект"),
        (["используем", "Swift"], "работает", "раб"),
        (["для"], "v2", "v")
    ] {
        let res = score(ctx, cand, prefix: pfx)
        expect(res.score == 0.0, "Latin/technical case \(ctx) -> '\(cand)' must be neutral 0.0, got \(res.score) (\(res.reason))")
    }

    // Punctuation boundaries -> MUST be neutral (0.0)
    for (ctx, cand, pfx) in [
        (["ваше,"], "предложения", "предлож"),
        (["к", "новому."], "проекта", "проект"),
        (["нет", "—"], "предложение", "предлож"),
        (["ваше)"], "предложений", "предлож"),
        (["мы:"], "работает", "раб"),
        (["для;"], "проект", "про")
    ] {
        let res = score(ctx, cand, prefix: pfx)
        expect(res.score == 0.0, "Punctuation boundary \(ctx) -> '\(cand)' must be neutral 0.0, got \(res.score) (\(res.reason))")
    }

    // Context truncation / empty context -> MUST be neutral (0.0)
    let emptyCtx = score([], "предложение", prefix: "предлож")
    expect(emptyCtx.score == 0.0 && emptyCtx.reason == .insufficientContext,
           "Empty context must return neutral .insufficientContext")
    let whitespaceCtx = score(["   ", ""], "предложение", prefix: "предлож")
    expect(whitespaceCtx.score == 0.0, "Blank/truncated context must return neutral 0.0")

    // Protected explicit personal term vs soft grammatical signal
    // Even in a worst-case grammatical mismatch, soft morphology adjustment cannot override a protected explicit term.
    let explicitPersonalTermBaseScore = 1.0
    let commonDictionaryBaseScore = 0.2
    let mismatchedPersonalTerm = score(["ваше"], "предложения", prefix: "предлож") // e.g., if user added a personal term
    let agreeingCommonWord = score(["ваше"], "предложение", prefix: "предлож")
    expect(explicitPersonalTermBaseScore + mismatchedPersonalTerm.score > commonDictionaryBaseScore + agreeingCommonWord.score,
           "Soft morphology adjustment must never override an explicit personal term's protected priority")
}

// MARK: - 8b. Stage 4.5 Audit TDD Tests (Paradigm Coverage, Precision & Contextual Discrimination)

do {
    // 1. Fixed paradigm induction gaps (previously dropped by over-strict heuristics)
    expect(!morph.morphologicalAnalysis(for: "большой").isEmpty, "'большой' must be covered despite 'больший'")
    expectPreferred(["большой"], preferred: "проект", over: ["проекта", "проекту", "проекте"], prefix: "про", label: "большой про…")

    let razvitiya = morph.morphologicalAnalysis(for: "развития")
    expect(razvitiya.contains { $0.pos == .noun && $0.gender == .neut }, "'развития' must be covered as neuter -ие noun despite adj stem 'развит-'")
    expectPreferred(["для"], preferred: "развития", over: ["развитие", "развитию", "развитием"], prefix: "развит", label: "для развит…")

    expectPreferred(["в", "конце"], preferred: "года", over: ["год", "году", "годом"], prefix: "год", label: "в конце год…")
    expect(!morph.morphologicalAnalysis(for: "конце").isEmpty, "'конце' (-ец fleeting vowel + stressed -ом/-ов) must be covered")
    expectPreferred(["новую"], preferred: "таблицу", over: ["таблица", "таблицы", "таблице"], prefix: "табл", label: "новую табл…")
    expectPreferred(["перед"], preferred: "началом", over: ["начало", "начала", "начале"], prefix: "начал", label: "перед начал…")
    expect(!morph.morphologicalAnalysis(for: "корректность").isEmpty, "'-ость' noun 'корректность' must be covered")
    expect(!morph.morphologicalAnalysis(for: "подъезде").isEmpty, "'подъезде' (masc noun without attested -ом/-ов) must be covered")
    expectPreferred(["в", "ближайшее"], preferred: "воскресенье", over: ["дня", "неделю"], prefix: "", label: "в ближайшее воскресенье")
    expect(!morph.morphologicalAnalysis(for: "деталях").isEmpty, "3rd-decl femn noun 'деталях' must be covered")

    // Missing adjectives recovered on dev/cal RLWE cases
    expectPreferred(["при", "комнатной"], preferred: "температуре", over: ["температура", "температуры"], prefix: "темпе", label: "при комнатной темпе…")
    expectPreferred(["плетёной"], preferred: "корзины", over: ["корзину", "корзина"], prefix: "корз", label: "плетёной корз…")
    expectPreferred(["отсканированную"], preferred: "квитанцию", over: ["квитанции", "квитанция"], prefix: "квит", label: "отсканированную квит…")

    // Substantivized adjectives as nouns in ADJF + NOUN context
    expectPreferred(["более", "качественные"], preferred: "данные", over: ["данных", "данного"], prefix: "данн", label: "более качественные данн…")
    expectPreferred(["в", "ближайшее"], preferred: "будущее", over: ["будущего", "будущем"], prefix: "будущ", label: "в ближайшее будущ…")

    // 2. Precision & noise guards (numerals and false verb induction)
    let pyatParses = morph.morphologicalAnalysis(for: "пять")
    expect(pyatParses.contains { $0.pos == .numeral }, "'пять' must be tagged .numeral")
    expect(!pyatParses.contains { $0.pos == .noun }, "'пять' must NOT be falsely tagged .noun")
    expect(morph.morphologicalAnalysis(for: "два").contains { $0.pos == .numeral }, "'два' must be tagged .numeral")

    let maloParses = morph.morphologicalAnalysis(for: "мало")
    expect(!maloParses.contains { $0.pos == .verb && $0.lemma == "мать" },
           "'мало' must NOT carry spurious VERB parse from noun 'мать'")

    // 3. Adverb bridging in Subject + Adverb + Finite Verb
    expectPreferred(["Мы", "обязательно"], preferred: "заглянем", over: ["заглянуть", "заглянет"], prefix: "загля", label: "Мы обязательно загля…")
    expectPreferred(["я", "наконец"], preferred: "разобрался", over: ["разобраться", "разобрались"], prefix: "разоб", label: "я наконец разоб…")

    // 4. Auxiliary & Modal + Infinitive vs Finite Verb
    expectPreferred(["будешь"], preferred: "проходить", over: ["проходит", "проходил"], prefix: "проход", label: "будешь проход…")
    expectPreferred(["можешь"], preferred: "посмотреть", over: ["посмотрит", "посмотрел"], prefix: "посмотр", label: "можешь посмотр…")
    expectPreferred(["хотел", "бы"], preferred: "уточнить", over: ["уточнит", "уточнил"], prefix: "уточн", label: "хотел бы уточн…")
    expectPreferred(["нужно"], preferred: "проверить", over: ["проверит", "проверил"], prefix: "провер", label: "нужно провер…")

    // 5. Pronominal / Determiner + Adjective Agreement
    expectPreferred(["какой"], preferred: "сильный", over: ["сильного", "сильным", "сильные"], prefix: "сильн", label: "какой сильн…")
    expectPreferred(["этот"], preferred: "новый", over: ["нового", "новому", "новые"], prefix: "нов", label: "этот нов…")

    // 6. Soft primary-case preference for 'о' (loct > rare accs) and 'по' (datv > rare accs), keeping all valid cases >= 0
    let oVstreche = score(["мы", "договорились", "о"], "встрече", prefix: "встр")
    let oVstrechu = score(["мы", "договорились", "о"], "встречу", prefix: "встр")
    let oVstrecha = score(["мы", "договорились", "о"], "встреча", prefix: "встр")
    expect(oVstreche.score > oVstrechu.score && oVstrechu.score >= 0.0 && oVstrecha.score < 0.0,
           "'мы договорились о': 'встрече' (\(oVstreche.score)) > 'встречу' (\(oVstrechu.score)) >= 0 > 'встреча' (\(oVstrecha.score))")

    let poDogovoru = score(["по"], "договору", prefix: "дого")
    let poDogovor = score(["по"], "договор", prefix: "дого")
    let poDogovorom = score(["по"], "договором", prefix: "дого")
    expect(poDogovoru.score > poDogovor.score && poDogovor.score >= 0.0 && poDogovorom.score < 0.0,
           "'по': 'договору' (\(poDogovoru.score)) > 'договор' (\(poDogovor.score)) >= 0 > 'договором' (\(poDogovorom.score))")

    // 7. Noun + Noun genitive chain (soft preference for gent, never penalizing valid datv/ablt)
    let korrRaboty = score(["нужно", "проверить", "корректность"], "работы", prefix: "раб")
    let korrRabota = score(["нужно", "проверить", "корректность"], "работа", prefix: "раб")
    expect(korrRaboty.score > korrRabota.score,
           "'корректность работы' (\(korrRaboty.score)) must score above 'корректность работа' (\(korrRabota.score))")
    let pismoKlientu = score(["отправил", "письмо"], "клиенту", prefix: "кли")
    expect(pismoKlientu.score >= 0.0, "'письмо клиенту' (valid datv complement) must NOT be penalized, got \(pismoKlientu.score)")
    let datvIndirectObj = score(["отправил", "клиенту"], "документа", prefix: "док")
    expect(datvIndirectObj.score == 0.0, "Pure dative indirect object ('клиенту') must NOT trigger noun-genitive chain, got \(datvIndirectObj.score)")
}

// MARK: - 9. Performance Benchmark (Load Latency, Lookup p95, Agreement p95)

do {
    let lookupWords = [
        "предложение", "предложения", "предложений", "проекту", "проекте",
        "стали", "новому", "новом", "ваше", "ваши", "нет", "работаем",
        "узнаем", "узнаём", "все", "всё", "елка", "Xcode", "квазибрух", "документа"
    ]
    let lookupIterations = 10_000
    var lookupSamplesNs: [UInt64] = []
    lookupSamplesNs.reserveCapacity(lookupIterations)
    for i in 0..<lookupIterations {
        let w = lookupWords[i % lookupWords.count]
        let t0 = DispatchTime.now().uptimeNanoseconds
        _ = morph.morphologicalAnalysis(for: w)
        let t1 = DispatchTime.now().uptimeNanoseconds
        lookupSamplesNs.append(t1 - t0)
    }
    lookupSamplesNs.sort()
    let lookupP50Us = Double(lookupSamplesNs[lookupIterations / 2]) / 1000.0
    let lookupP95Us = Double(lookupSamplesNs[Int(Double(lookupIterations) * 0.95)]) / 1000.0

    let agreementCases: [([String], String, String)] = [
        (["ваше"], "предложение", "предлож"),
        (["ваши"], "предложения", "предлож"),
        (["нет"], "предложений", "предлож"),
        (["к", "новому"], "проекту", "проект"),
        (["о", "новом"], "проекте", "проект"),
        (["они"], "стали", "ста"),
        (["в"], "проекте", "про"),
        (["мы"], "узнаем", "узна"),
        (["в"], "Xcode", "Xco"),
        (["для", "нашего"], "клиента", "клиент")
    ]
    let agreeIterations = 5_000
    var agreeSamplesNs: [UInt64] = []
    agreeSamplesNs.reserveCapacity(agreeIterations)
    for i in 0..<agreeIterations {
        let c = agreementCases[i % agreementCases.count]
        let t0 = DispatchTime.now().uptimeNanoseconds
        _ = morph.agreementScore(leftContextWords: c.0, candidateWord: c.1, prefix: c.2)
        let t1 = DispatchTime.now().uptimeNanoseconds
        agreeSamplesNs.append(t1 - t0)
    }
    agreeSamplesNs.sort()
    let agreeP50Us = Double(agreeSamplesNs[agreeIterations / 2]) / 1000.0
    let agreeP95Us = Double(agreeSamplesNs[Int(Double(agreeIterations) * 0.95)]) / 1000.0

    // Peak RSS in MB via getrusage
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let rssMB = Double(usage.ru_maxrss) / (1024.0 * 1024.0)

    print(String(format: "RussianMorphology tests passed (%d checks)", passedChecks))
    print(String(format: "  Resource: words=%d lemmas=%d parses=%d source=%@ rev=%@",
                 morph.wordCount, morph.lemmaCount, morph.parseCount, morph.source, morph.openCorporaRevision))
    print(String(format: "  Load latency: %.2f ms | Lookup p50=%.2f us p95=%.2f us | Agreement p50=%.2f us p95=%.2f us | Peak RSS=%.2f MB",
                 loadMs, lookupP50Us, lookupP95Us, agreeP50Us, agreeP95Us, rssMB))

    expect(loadMs < 500.0, "Load latency should be well under 500 ms (got \(loadMs) ms)")
    expect(lookupP95Us < 500.0, "Lookup p95 should be well under 0.5 ms (got \(lookupP95Us) us)")
}
