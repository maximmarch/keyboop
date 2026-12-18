import Foundation

precondition(SageCorrectionText.supports("Я думаю что это опичатка."))
precondition(!SageCorrectionText.supports("A sentence in English"))
precondition(!SageCorrectionText.supports("Фото\u{FFFC} внутри текста"))
precondition(!SageCorrectionText.supports("`комментарий` https://example.com"))
precondition(SageCorrectionText.validated("Я думаю, что это опечатка.", for: "  Я думаю что это опичатка.\r\n") == "  Я думаю, что это опечатка.\r\n")
precondition(SageCorrectionText.validated("Первая. Вторая.", for: "Первая\nВторая") == nil)
precondition(SageCorrectionText.validated("Проверь https://bad.test", for: "Проверь https://site.test") == nil)
precondition(SageCorrectionText.validated("Проверь `user_id`.", for: "Проверь `user_id`") == "Проверь `user_id`.")
precondition(SageCorrectionText.validated("Создай MR.", for: "Создай PR.") == nil)
precondition(SageCorrectionText.validated("Сумма 50 рублей.", for: "Сумма 500 рублей.") == nil)
precondition(SageCorrectionText.validated("Имя\u{0000}", for: "Имя") == nil)
print("SAGE correction: Russian text, formatting and protected fragments passed")

func automaticResult(_ typed: String, _ answer: String) -> String {
    guard let edit = SageCorrectionText.typingEdit(from: typed, to: answer, mode: .automatic) else { return typed }
    return (typed as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
}
for (text, answer) in [("Я хотел бы ", "Я хотел бы."), ("Хорошего", "Хорошего!"),
                       ("До скорой ", "До скорой..."), ("Буду признателен за  ", "Буду признателен за?"),
                       ("Давайте обсудим ", "Давайте обсудим…"), ("Я думаю ", "Я думаю,"),
                       ("Как дела? ", "Как дела."), ("Уже готово. ", "Уже готово")] {
    precondition(automaticResult(text, answer) == text, "automatic punctuation changed the open end")
}
precondition(automaticResult("Я думаю что это опичатка ", "Я думаю, что это опечатка.") == "Я думаю, что это опечатка ")
precondition(automaticResult("Я думаю что это опичатка! ", "Я думаю, что это опечатка!") == "Я думаю, что это опечатка! ")
precondition(SageCorrectionText.typingEdit(from: "Хорошего ", to: "Хорошего!", mode: .confirmation) != nil)

let typed = "Старый текст. Я думаю что это опичатка. "
let current = SageCorrectionText.typingRange(before: typed, startsAtFieldStart: true)!
precondition((typed as NSString).substring(with: current) == "Я думаю что это опичатка. ")
let multiline = "🙂 Заголовок\r\nЯ пичатаю"
let line = SageCorrectionText.typingRange(before: multiline, startsAtFieldStart: false)!
precondition((multiline as NSString).substring(with: line) == "Я пичатаю")
precondition(SageCorrectionText.typingRange(before: "хвост длинного предложения", startsAtFieldStart: false) == nil)
precondition(SageCorrectionText.typingRange(before: "Only English", startsAtFieldStart: true) == nil)
precondition(SageCorrectionText.typingRange(before: "Я", startsAtFieldStart: true) == nil)
let edit = SageCorrectionText.typingEdit(from: "Я думаю что это опичатка. ", to: "Я думаю, что это опечатка. ")!
precondition(edit.range == NSRange(location: 7, length: 12))
precondition(("Я думаю что это опичатка. " as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == "Я думаю, что это опечатка. ")
let insertion = SageCorrectionText.typingEdit(from: "Я думаю что да.", to: "Я думаю, что да.")!
precondition(insertion.range == NSRange(location: 7, length: 0) && insertion.replacement == ",")
precondition(SageCorrectionText.typingEdit(from: "Увидимся послезавтра!", to: "Больше никогда не встречаемся.") == nil)
precondition(SageCorrectionText.typingEdit(from: "Один и тот же текст", to: "Один и тот же текст") == nil)
for (before, after, count) in [
    ("Я думаю что это опичатка.", "Я думаю, что это опечатка.", 1),
    ("я пичатаю текст", "Я печатаю текст", 2),
    ("Я думаю что да.", "Я думаю, что да.", 0),
    ("Есть 3 слова", "Есть 3 новых слова", 0),
    ("Раз два", "Раз-два", 0),
    ("Раз раз два", "Раз два три", 1),
    ("Утром дома", "дома Утром", 0)
] {
    precondition(SageCorrectionText.changedWordCount(from: before, to: after) == count, "Changed words in a typing correction")
}
print("SAGE typing: sentence boundaries and minimal guarded edits passed")

final class TypingEditor: SageTypingEditor {
    var value: String
    var isFocused = true
    var selection: NSRange?
    var expandsSelection = false
    var rejectsSelection = false
    var rejectedCaretMoves = 0
    private(set) var writes = 0
    private(set) var keyboardCollapses = 0

    init(_ text: String, caret: Int) {
        value = text
        selection = NSRange(location: caret, length: 0)
    }

    func select(_ range: NSRange) -> Bool {
        if range.length == 0 && rejectedCaretMoves > 0 {
            rejectedCaretMoves -= 1
            return false
        }
        if range.length > 0 && expandsSelection {
            selection = NSRange(location: 0, length: value.utf16.count)
            return !rejectsSelection
        }
        selection = range
        return true
    }

    func text(in range: NSRange) -> String? {
        let source = value as NSString
        guard NSMaxRange(range) <= source.length else { return nil }
        return source.substring(with: range)
    }

    func replaceSelection(with text: String) -> Bool {
        guard let selection else { return false }
        writes += 1
        value = (value as NSString).replacingCharacters(in: selection, with: text)
        // Some editors keep a selection around the new text.
        self.selection = NSRange(location: selection.location, length: text.utf16.count)
        return true
    }

    func collapseSelection() {
        guard let selection else { return }
        keyboardCollapses += 1
        self.selection = NSRange(location: NSMaxRange(selection), length: 0)
    }
}

let sentence = "Я думаю что это опичатка. "
let corrected = "Я думаю, что это опечатка. "
let prefix = "🙂 Заголовок\n"
let suffix = "\nСледующий абзац"
let originalCaret = prefix.utf16.count + sentence.utf16.count
let correctedCaret = prefix.utf16.count + corrected.utf16.count
for rejectsSelection in [false, true] {
    let editor = TypingEditor(prefix + sentence + suffix, caret: originalCaret)
    editor.expandsSelection = true
    editor.rejectsSelection = rejectsSelection
    precondition(!edit.apply(to: sentence, startingAt: prefix.utf16.count, in: editor))
    precondition(editor.writes == 0 && editor.selection == NSRange(location: originalCaret, length: 0))
    precondition((editor.value as NSString).replacingCharacters(in: editor.selection!, with: "Е")
                 == prefix + sentence + "Е" + suffix)
}

for rejectedCaretMoves in [0, 1] {
    let editor = TypingEditor(prefix + sentence + suffix, caret: originalCaret)
    editor.rejectedCaretMoves = rejectedCaretMoves
    precondition(edit.apply(to: sentence, startingAt: prefix.utf16.count, in: editor))
    precondition(editor.writes == 1 && editor.selection == NSRange(location: correctedCaret, length: 0))
    precondition((editor.value as NSString).replacingCharacters(in: editor.selection!, with: "Е")
                 == prefix + corrected + "Е" + suffix)
}

let fallbackEditor = TypingEditor(sentence, caret: sentence.utf16.count)
fallbackEditor.expandsSelection = true
fallbackEditor.rejectedCaretMoves = 2
precondition(!edit.apply(to: sentence, startingAt: 0, in: fallbackEditor))
precondition(fallbackEditor.writes == 0 && fallbackEditor.keyboardCollapses == 1)
precondition(fallbackEditor.selection == NSRange(location: sentence.utf16.count, length: 0))
print("SAGE typing: normal edits, over-selection, caret retry and next-key safety passed")

let longDictation = String(repeating: "Проверь, пожалуйста, адрес перед отправкой. ", count: 24)
    + "\r\n" + String(repeating: "a", count: 800) + "  " + "Готово."
let dictationParts = SageCorrectionText.dictationChunks(longDictation)
precondition(dictationParts.joined() == longDictation && dictationParts.contains("\r\n"))
precondition(dictationParts.filter(SageCorrectionText.supports).allSatisfy {
    $0.utf8.count <= SageCorrectionText.dictationChunkBytes
})
precondition(SageCorrectionText.validatedDictation("Я не знал, что ты придёшь.", for: "Я не знал что ты придешь") == "Я не знал, что ты придёшь.")
precondition(SageCorrectionText.validatedDictation("отправь 50 писем.", for: "отправь 5 писем") == nil)
precondition(SageCorrectionText.validatedDictation("отправь в ChatGPT.", for: "отправь в Codex") == nil)
print("SAGE dictation: bounded fragments, local edits and protected identifiers passed")

for (original, changed) in [
    ("Температура была −15 градусов.", "Температура была 15 градусов."),
    ("Ставка составила 12%.", "Ставка составила 12."),
    ("Планируем заплатить 120 ₽.", "Планируем заплатить 120 €."),
    ("Расстояние около 15 км.", "Расстояние около 15 м."),
    ("Держать при −1,5 °С.", "Держать при +1,5 °С."),
    ("Ждём примерно 10–15 дней.", "Ждём примерно 10 15 дней."),
    ("Мощность была 4 МВт.", "Мощность была 4 мВт."),
    ("Ожидаем минус 15 градусов.", "Ожидаем 15 градусов."),
    ("Площадь составляет 15 м².", "Площадь составляет 15 м³."),
    ("Сумма около 5 млн рублей.", "Сумма около 5 млн евро."),
    ("Заказ пока не оплачен.", "Заказ пока оплачен."),
    ("Заказ уже оплачен.", "Заказ уже не оплачен."),
    ("Вход пока недоступен.", "Вход пока доступен."),
    ("Я не говорил про заказ.", "Я говорил не про заказ.")
] {
    precondition(SageCorrectionText.typingEdit(from: original, to: changed) == nil, original)
    precondition(SageCorrectionText.validatedDictation(changed, for: original) == nil, original)
}
for (original, corrected) in [
    ("Я не знал что ты придешь", "Я не знал, что ты придёшь."),
    ("Скидка 12% спасибо", "Скидка 12 %, спасибо."),
    ("Сумма 20 ₽ верна", "Сумма 20 ₽ верна.")
] {
    precondition(SageCorrectionText.typingEdit(from: original, to: corrected) != nil, original)
    precondition(SageCorrectionText.validatedDictation(corrected, for: original) == corrected, original)
}

precondition(SageCorrectionText.preservesDictationFacts("я открыл Keyboop", "Я открыл Keyboop."))
precondition(!SageCorrectionText.preservesDictationFacts("звонок в 15:30", "Звонок в 15:00."))
precondition(!SageCorrectionText.preservesDictationFacts("do not send", "Do send."))
precondition(!SageCorrectionText.preservesDictationFacts("don’t send", "Do send."))
precondition(SageCorrectionText.preservesDictationFacts("don't send", "Don’t send."))
precondition(!SageCorrectionText.preservesDictationFacts("поменяй file_ID", "Поменяй другой файл."))


let days = "Согласовали два дня на проверку проекта."
let changedDays = "Согласовали три дня на проверку проекта."
precondition(SageCorrectionText.validatedDictation(changedDays, for: days) == nil)
precondition(!SageCorrectionText.preservesDictationFacts(days, changedDays))
precondition(SageCorrectionText.preservesDictationFacts("согласовали два дня", "Согласовали два дня!"))
precondition(!SageCorrectionText.preservesDictationFacts("Пять часов и три дня", "Три часа и пять дней"))
precondition(!SageCorrectionText.preservesDictationFacts("двумя часами", "тремя часами"))
precondition(!SageCorrectionText.preservesDictationFacts("one week and two days", "one day and two weeks"))
precondition(SageCorrectionText.preservesDictationFacts("twenty-one days", "Twenty-one days."))

var failedCases = [String]()
for (original, changed) in [
    ("Не более пяти дней на проверку.", "Не менее пяти дней на проверку."),
    ("Завершить не более чем за пять дней.", "Завершить не менее чем за пять дней."),
    ("Не более 5 дней на проверку.", "Не менее 5 дней на проверку."),
    ("Проверить не более чем за 5 дней.", "Проверить не менее чем за 5 дней."),
    ("До минус 5 градусов.", "От минус 5 градусов."),
    ("Не меньше 5 дней.", "Не больше 5 дней."),
    ("Не больше пяти дней.", "Не меньше пяти дней."),
    ("Не больше чем на 5 минут.", "Не меньше чем на 5 минут."),
    ("Температура – пять градусов.", "Температура пять градусов."),
    ("Срок ожидания до десяти дней.", "Срок ожидания от десяти дней."),
    ("Срок ожидания до 10 дней.", "Срок ожидания от 10 дней."),
    ("Резерв от десяти тысяч рублей.", "Резерв до десяти тысяч рублей."),
    ("Платёж составит пятнадцать тысяч рублей.", "Платёж составит шестнадцать тысяч рублей."),
    ("У нас от двух до пяти дней.", "У нас до двух до пяти дней."),
    ("Получено минус 5 кг", "Получено плюс 5 кг"),
    ("Минус пять градусов", "Плюс пять градусов"),
    ("Вычесть −пять градусов", "Вычесть +пять градусов"),
    ("Было — пять градусов.", "Было пять градусов."),
    ("Стоимость пять рублей", "Стоимость шесть рублей"),
    ("Пока ждём полчаса.", "Пока ждём полдня."),
    ("Встреча назначена на двадцать пятого декабря", "Встреча назначена на двадцать шестого декабря"),
    ("Ожидаем три с половиной километра.", "Ожидаем три с половиной килограмма."),
    ("Заказ был передан дважды на проверку.", "Заказ был передан трижды на проверку."),
    ("Было −пять градусов.", "Было +пять градусов."),
    ("Было - пять градусов.", "Было пять градусов."),
    ("До минус пяти градусов.", "От минус пяти градусов."),
    ("Ждём решение к третьей встрече.", "Ждём решение к первой встрече.")
] {
    if SageCorrectionText.typingEdit(from: original, to: changed) != nil ||
        SageCorrectionText.validatedDictation(changed, for: original) != nil ||
        SageCorrectionText.preservesDictationFacts(original, changed) {
        failedCases.append("changed quantity: " + original)
    }
}
for (original, corrected) in [
    ("не более пяти дней", "Не более пяти дней."),
    ("срок до десяти дней", "Срок до десяти дней!"),
    ("до 10 дней", "До 10 дней."),
    ("проверить не более чем за 5 дней", "Проверить не более чем за 5 дней."),
    ("до минус 5 градусов", "До минус 5 градусов!"),
    ("Я думаю что нужно не меньше 5 дней", "Я думаю, что нужно не меньше 5 дней."),
    ("У нас двадцать один день", "У нас двадцать один день."),
    ("Рабочий диапазон от двух до пяти градусов.", "Рабочий диапазон от двух до пяти градусов!"),
    ("Мы ждём полчаса", "Мы ждём полчаса."),
    ("Мы дважды проверили", "Мы дважды проверили."),
    ("У нас три с половиной дня", "У нас три с половиной дня!"),
    ("Было − пять градусов", "Было −пять градусов."),
    ("Я думаю что их пять", "Я думаю, что их пять.")
] {
    precondition(SageCorrectionText.typingEdit(from: original, to: corrected) != nil, original)
    precondition(SageCorrectionText.validatedDictation(corrected, for: original) == corrected, original)
    precondition(SageCorrectionText.preservesDictationFacts(original, corrected), original)
}

// Cleanup precedes both proofreaders. Facts deleted here cannot be recovered downstream.
for (input, expected) in [
    ("Зазор 5 мм и глубина 12 мм.", "Зазор 5 мм и глубина 12 мм."),
    ("Отступ 20 мм, ширина 30 мм.", "Отступ 20 мм, ширина 30 мм."),
    ("10 мм рт. ст.", "10 мм рт. ст."),
    ("Отступ пять мм, ширина 30 мм.", "Отступ пять мм, ширина 30 мм."),
    ("- 5 градусов", "- 5 градусов"),
    ("Ээ, - пять градусов", "- пять градусов"),
    ("Код один один один два", "Код один один один два"),
    ("Номер ноль ноль ноль", "Номер ноль ноль ноль"),
    ("One one one two", "One one one two"),
    ("Ээ, я я я хочу мм домой.", "Я хочу домой."),
    ("Мм, - я я я согласен.", "Я согласен."),
    ("uh I I I agree.", "I agree."),
    ("Мы отправили отчёт в ER.", "Мы отправили отчёт в ER."),
    ("Er, I I I agree.", "I agree.")
] {
    let language = input.contains("ER") || input.hasPrefix("Er,") ? "en" : "auto"
    let actual = VoiceTextCleaner.clean(input, languageHint: language, removeFillers: true, collapseStutters: true)
    if actual != expected { failedCases.append("cleanup: " + input + " -> " + actual) }
}
precondition(failedCases.isEmpty, failedCases.joined(separator: "\n"))
print("SAGE and dictation cleanup preserve bounds, signs, units and repeated number words")
