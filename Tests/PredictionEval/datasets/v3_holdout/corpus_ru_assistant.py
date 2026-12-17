"""Freshly authored Russian assistant / Q&A corpus for Keyboop v3 sealed holdout (180 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


RU_ASSISTANT_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "assistant",
        "text": (
            "Объясни простым языком, как {{c:работ|ает||qa,verb_conjugation}} индукционная "
            "плита и почему для неё {{n:подходит|нужна;требуется|yo,ambiguous_continuation}} "
            "только посуда с ферромагнитным {{a:low_utility||open_slot}} "
            "дном, а алюминиевые {{c:сково|родки||number_pl,noun}} остаются совершенно {{n:холодными|непрогретыми|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Составь пошаговый план подготовки {{c:дерев|янного||request,case_gen,adjective}} "
            "пола на террасе к {{n:покраске|обработке;зимовке|case_dat,ambiguous_continuation}}, "
            "учитывая шлифовку старого {{a:low_utility||open_slot}} "
            "покрытия и нанесение {{c:защит|ного||case_gen,adjective}} масла в два {{n:слоя|прохода;этапа|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "В чём ключевая разница между {{c:компр|ессорным||qa,tech_term,case_ins}} "
            "и ультразвуковым {{n:увлажнителем|очистителем|case_ins,tech_term}} воздуха "
            "для небольшой спальни, если в кране {{a:low_utility|ж|ambiguous_prefix}} "
            "течёт {{c:жёстк|ая||yo,adjective,gender_f}} водопроводная {{n:вода|жидкость|case_nom,gender_f}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Подбери пять коротких упражнений для {{c:разми|нки||request,case_gen,gender_f}} "
            "шейного отдела после {{n:работы|дня;сидения|case_gen,ambiguous_continuation}} "
            "за монитором, которые можно {{a:low_utility||open_slot}} "
            "выполнять {{c:споко|йно||adverb}} прямо на офисном {{n:стуле|кресле;месте|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Расскажи, как астрономы измеряют {{c:расст|ояние||qa,case_acc,gender_n}} "
            "до далёких галактик с {{n:помощью|использованием|yo,case_ins,collocation}} "
            "метода стандартных свечей и {{a:low_utility||open_slot}} "
            "красного {{c:смеще|ния||case_gen,tech_term}} спектральных {{n:линий|полос;волн|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Сопоставь сильные стороны хранения {{c:домаш|них||request,case_gen,number_pl}} "
            "фотоархивов на локальном {{n:накопителе|диске;сервере|case_prep,ambiguous_continuation}} "
            "и в распределённом облачном {{a:low_utility|хра|ambiguous_prefix}} "
            "хранилище с учётом {{c:стоим|ости||case_gen,yo}} резервного {{n:копирования|восстановления|case_gen,tech_term}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Почему при выпечке ржаного {{c:хле|ба||qa,case_gen,gender_m}} "
            "на закваске мякиш иногда {{n:получается|выходит;становится|verb_conjugation,ambiguous_continuation}} "
            "слишком влажным, и как {{a:low_utility||open_slot}} "
            "скорректировать {{c:темпе|ратуру||case_acc,gender_f}} духовки в первые {{n:пятнадцать|десять;двадцать|ambiguous_continuation}} минут?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Помоги сформулировать вежливое {{c:пись|мо||request,case_acc,gender_n}} "
            "в управляющую компанию с {{n:просьбой|требованием|case_ins,collocation}} "
            "проверить вентиляционную шахту {{a:low_utility||open_slot}} "
            "в ванной {{c:комна|те||case_prep,gender_f}} и составить акт {{n:осмотра|проверки;обследования|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Как правильно подобрать фокусное {{c:расст|ояние||qa,tech_term,gender_n}} "
            "объектива для портретной {{n:съёмки|фотографии|yo,case_gen,collocation}} "
            "в тесной квартире, чтобы {{a:low_utility|изб|ambiguous_prefix}} "
            "избежать {{c:искаж|ений||case_gen,number_pl}} перспективы на переднем {{n:плане|фоне|case_prep,collocation}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Напиши краткую памятку для {{c:путеш|ественника||request,case_gen,gender_m}} "
            "о том, как защитить банковскую {{n:карту|информацию;почту|case_acc,ambiguous_continuation}} "
            "при подключении к публичным {{a:low_utility||open_slot}} "
            "точкам {{c:дост|упа||case_gen,tech_term}} в аэропортах и {{n:отелях|кафе;вокзалах|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Объясни, почему высокогорные озёра {{c:име|ют||qa,yo,verb_conjugation}} "
            "насыщенный бирюзовый {{n:оттенок|цвет|case_acc,ambiguous_continuation}} "
            "и какую роль в этом {{a:low_utility||open_slot}} "
            "играет {{c:ледни|ковая||adjective,gender_f}} взвесь мелких {{n:частиц|минералов;пород|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Подскажи, какие многолетние {{c:расте|ния||qa,number_pl}} хорошо переносят "
            "полутень на северном {{n:балконе|окне;подоконнике|case_prep,ambiguous_continuation}} "
            "и не требуют ежедневного {{a:low_utility||open_slot}} "
            "опрыскивания {{c:листь|ев||case_gen,number_pl}} во время летнего {{n:отпуска|отъезда;сезона|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Разбери типичные ошибки при {{c:настр|ойке||request,tech_term,case_prep}} "
            "домашней акустической {{n:системы|техники;колонки|case_gen,ambiguous_continuation}} "
            "в комнате с голыми стенами {{a:low_utility|где|ambiguous_prefix}} "
            "и предложи {{c:бюдже|тные||adjective,number_pl}} способы уменьшить {{n:эхо|реверберацию;гул|case_acc,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Каким образом навигационные {{c:спутн|ики||qa,tech_term,number_pl}} "
            "учитывают релятивистские {{n:поправки|эффекты;сдвиги|number_pl,ambiguous_continuation}} "
            "хода атомных часов на орбите, {{a:low_utility||open_slot}} "
            "чтобы {{c:погре|шность||case_nom,gender_f}} определения координат не {{n:росла|накапливалась;увеличивалась|verb_tense,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Предложи структуру резюме для {{c:инжен|ера||request,case_gen,gender_m}} "
            "по автоматизации тестирования, {{n:которая|чтобы|ambiguous_continuation}} "
            "наглядно покажет измеримый {{a:low_utility||open_slot}} "
            "эффект от {{c:внедр|ения||case_gen,business_russian}} регрессионных {{n:проверок|тестов;сценариев|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Почему литий-ионные аккумуляторы {{c:теря|ют||qa,tech_term,verb_conjugation}} "
            "ёмкость быстрее на сильном {{n:морозе|холоде|yo,case_prep,collocation}}, "
            "и стоит ли держать ноутбук {{a:low_utility|пос|ambiguous_prefix}} "
            "постоянно {{c:подкл|ючённым||yo,case_ins}} к сетевому {{n:адаптеру|блоку;питанию|case_dat,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Составь список контрольных {{c:вопро|сов||request,case_gen,number_pl}} "
            "при осмотре подержанного {{n:велосипеда|автомобиля;самоката|case_gen,ambiguous_continuation}} "
            "перед покупкой, уделяя особое {{a:low_utility||open_slot}} "
            "внимание износу {{c:подши|пников||rare_word,case_gen}} и целостности {{n:рамы|кузова;вилки|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Чем отличается шифрование с {{c:симме|тричным||qa,tech_term,case_ins}} "
            "ключом от асимметричной {{n:криптографии|схемы;модели|case_gen,tech_term}}, "
            "и почему защищённые соединения {{a:low_utility||open_slot}} "
            "обычно {{c:комби|нируют||verb_conjugation,tech_term}} оба этих {{n:подхода|метода;алгоритма|case_gen,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Посоветуй методику интервального {{c:повто|рения||request,case_gen,gender_n}} "
            "для запоминания неправильных {{n:глаголов|форм;слов|case_gen,number_pl,ambiguous_continuation}} "
            "иностранного языка, если на {{a:low_utility||open_slot}} "
            "занятия удаётся {{c:выдел|ять||verb_inf}} всего двадцать {{n:минут|секунд|case_gen,collocation}} в день."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Как безопасно удалить старую {{c:термо|пасту||qa,tech_term,case_acc}} "
            "с крышки процессора при {{n:замене|установке;чистке|case_prep,ambiguous_continuation}} "
            "кулера и какое количество {{a:low_utility|нов|ambiguous_prefix}} "
            "свежего {{c:сост|ава||case_gen,tech_term}} нужно нанести перед {{n:сборкой|монтажом;установкой|case_ins,ambiguous_continuation}}?"
        ),
    },
]


RU_ASSISTANT_STANDALONE: list[dict[str, Any]] = [
    # --- 32 RU assistant completions ---
    {"domain": "assistant", "family": "ra-c01", "task": "completion", "left": "Переведи эту инструкцию на немец", "prefix": "немец", "expected": "кий", "alts": [], "tags": ["request", "case_acc"]},
    {"domain": "assistant", "family": "ra-c02", "task": "completion", "left": "Объясни разницу между диффузией и осм", "prefix": "осм", "expected": "осом", "alts": [], "tags": ["qa", "rare_word", "case_ins"]},
    {"domain": "assistant", "family": "ra-c03", "task": "completion", "left": "Какая средняя плотность насел", "prefix": "насел", "expected": "ения", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c04", "task": "completion", "left": "Сгенерируй таблицу калорийности для завтра", "prefix": "завтра", "expected": "ков", "alts": ["ка"], "tags": ["request", "case_gen"]},
    {"domain": "assistant", "family": "ra-c05", "task": "completion", "left": "Как работает компенсация экспозиции в фотоапп", "prefix": "фотоапп", "expected": "арате", "alts": ["аратах"], "tags": ["qa", "tech_term", "case_prep"]},
    {"domain": "assistant", "family": "ra-c06", "task": "completion", "left": "Сократи этот абзац без потери смыс", "prefix": "смыс", "expected": "ла", "alts": [], "tags": ["request", "collocation"]},
    {"domain": "assistant", "family": "ra-c07", "task": "completion", "left": "Почему океанские течения влияют на клим", "prefix": "клим", "expected": "ат", "alts": [], "tags": ["qa", "case_acc"]},
    {"domain": "assistant", "family": "ra-c08", "task": "completion", "left": "Подскажи формулу расчёта сложного проц", "prefix": "проц", "expected": "ента", "alts": ["ентов"], "tags": ["qa", "yo", "business_russian"]},
    {"domain": "assistant", "family": "ra-c09", "task": "completion", "left": "Какие документы нужны для замены загранп", "prefix": "загранп", "expected": "аспорта", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c10", "task": "completion", "left": "Сравни скорость зарядки через разные кабе", "prefix": "кабе", "expected": "ли", "alts": [], "tags": ["request", "tech_term", "number_pl"]},
    {"domain": "assistant", "family": "ra-c11", "task": "completion", "left": "Объясни происхождение выражения белая вор", "prefix": "вор", "expected": "она", "alts": [], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "ra-c12", "task": "completion", "left": "Как измерить влажность воздуха без гигром", "prefix": "гигром", "expected": "етра", "alts": [], "tags": ["qa", "rare_word", "case_gen"]},
    {"domain": "assistant", "family": "ra-c13", "task": "completion", "left": "Напиши регулярное выражение для проверки индекс", "prefix": "индекс", "expected": "ов", "alts": ["а"], "tags": ["request", "tech_term"]},
    {"domain": "assistant", "family": "ra-c14", "task": "completion", "left": "Чем полезны дыхательные практики перед сн", "prefix": "сн", "expected": "ом", "alts": [], "tags": ["qa"]} if False else
    {"domain": "assistant", "family": "ra-c14", "task": "completion", "left": "Чем полезны дыхательные упражнения для расслаб", "prefix": "расслаб", "expected": "ления", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c15", "task": "completion", "left": "Как очистить чугунную сковороду от наг", "prefix": "наг", "expected": "ара", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c16", "task": "completion", "left": "Перечисли основные причины выгорания у разработ", "prefix": "разработ", "expected": "чиков", "alts": [], "tags": ["request", "case_gen", "number_pl"]},
    {"domain": "assistant", "family": "ra-c17", "task": "completion", "left": "Почему пчёлы строят соты в форме шестиуг", "prefix": "шестиуг", "expected": "ольников", "alts": ["ольника"], "tags": ["qa", "yo", "case_gen"]},
    {"domain": "assistant", "family": "ra-c18", "task": "completion", "left": "Как настроить автоматическое резервирование контак", "prefix": "контак", "expected": "тов", "alts": [], "tags": ["qa", "tech_term", "case_gen"]},
    {"domain": "assistant", "family": "ra-c19", "task": "completion", "left": "Проверь пунктуацию в этом сложноподчин", "prefix": "сложноподчин", "expected": "ённом", "alts": ["енном"], "tags": ["request", "yo", "rare_word"]},
    {"domain": "assistant", "family": "ra-c20", "task": "completion", "left": "Сколько граммов муки помещается в гранёном стак", "prefix": "стак", "expected": "ане", "alts": [], "tags": ["qa", "yo", "case_prep"]},
    {"domain": "assistant", "family": "ra-c21", "task": "completion", "left": "Как отличить оригинальный кашемир от синтет", "prefix": "синтет", "expected": "ики", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c22", "task": "completion", "left": "Расшифруй медицинскую аббревиатуру МРТ и обсл", "prefix": "обсл", "expected": "едование", "alts": ["едования"], "tags": ["abbreviation", "request"]},
    {"domain": "assistant", "family": "ra-c23", "task": "completion", "left": "Почему в горах вода закипает при меньш", "prefix": "меньш", "expected": "ей", "alts": ["ем"], "tags": ["qa", "case_prep", "gender_f"]},
    {"domain": "assistant", "family": "ra-c24", "task": "completion", "left": "Помоги составить маршрут на три дня по Карел", "prefix": "Карел", "expected": "ии", "alts": [], "tags": ["request", "proper_name", "case_dat"]},
    {"domain": "assistant", "family": "ra-c25", "task": "completion", "left": "Как выбрать ортопедическую подушку для шейног", "prefix": "шейног", "expected": "о", "alts": [], "tags": ["qa"]} if False else
    {"domain": "assistant", "family": "ra-c25", "task": "completion", "left": "Как выбрать удобное кресло для длитель", "prefix": "длитель", "expected": "ной", "alts": ["ного"], "tags": ["qa", "case_gen", "agreement"]},
    {"domain": "assistant", "family": "ra-c26", "task": "completion", "left": "Что означает термин амортизация в бухгалт", "prefix": "бухгалт", "expected": "ерском", "alts": ["ерии"], "tags": ["qa", "business_russian", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-c27", "task": "completion", "left": "Как правильно хранить оливковое масло после вскры", "prefix": "вскры", "expected": "тия", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c28", "task": "completion", "left": "Объясни на примере, что такое рекур", "prefix": "рекур", "expected": "сия", "alts": ["сивная"], "tags": ["qa", "tech_term"]},
    {"domain": "assistant", "family": "ra-c29", "task": "completion", "left": "Какие специи лучше всего сочетаются с тыквен", "prefix": "тыквен", "expected": "ным", "alts": ["ной", "ными"], "tags": ["qa", "case_ins", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-c30", "task": "completion", "left": "Как измерить скорость домашнего интерн", "prefix": "интерн", "expected": "ета", "alts": [], "tags": ["qa", "case_gen"]},
    {"domain": "assistant", "family": "ra-c31", "task": "completion", "left": "Назови три ключевых открытия Михаила Ломон", "prefix": "Ломон", "expected": "осова", "alts": [], "tags": ["request", "proper_name"]},
    {"domain": "assistant", "family": "ra-c32", "task": "completion", "left": "Какой антоним подходит к определению скрупул", "prefix": "скрупул", "expected": "ёзный", "alts": ["езный"], "tags": ["qa", "yo", "rare_word"]},
    # --- 32 RU assistant next_words ---
    {"domain": "assistant", "family": "ra-n01", "task": "next_word", "left": "Какая столица у современной ", "expected": "Австралии", "alts": ["Канады", "Бразилии", "Норвегии"], "tags": ["qa", "proper_name", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n02", "task": "next_word", "left": "Сколько минут нужно варить куриные ", "expected": "яйца", "alts": ["грудки", "ножки"], "tags": ["qa", "number_pl", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n03", "task": "next_word", "left": "Объясни принцип работы теплового ", "expected": "насоса", "alts": ["двигателя", "расширения"], "tags": ["qa", "tech_term", "case_gen"]},
    {"domain": "assistant", "family": "ra-n04", "task": "next_word", "left": "Напиши короткий отзыв о прочитанной ", "expected": "книге", "alts": ["статье", "повести"], "tags": ["request", "case_prep", "gender_f"]},
    {"domain": "assistant", "family": "ra-n05", "task": "next_word", "left": "Как вывести пятно от красного ", "expected": "вина", "alts": ["соуса", "сока"], "tags": ["qa", "case_gen", "collocation"]},
    {"domain": "assistant", "family": "ra-n06", "task": "next_word", "left": "Почему небо на закате становится ", "expected": "красным", "alts": ["оранжевым", "розовым", "алым"], "tags": ["qa", "case_ins", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n07", "task": "next_word", "left": "Составь список покупок для домашней ", "expected": "аптечки", "alts": ["выпечки", "уборки"], "tags": ["request", "case_gen", "gender_f", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n08", "task": "next_word", "left": "Как проверить уровень заряда беспроводной ", "expected": "мыши", "alts": ["клавиатуры", "колонки", "гарнитуры"], "tags": ["qa", "tech_term", "case_gen", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n09", "task": "next_word", "left": "Чем отличается арбитражный суд от ", "expected": "районного", "alts": ["мирового", "гражданского", "третейского"], "tags": ["qa", "business_russian", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n10", "task": "next_word", "left": "Переведи на английский фразу «обратная ", "expected": "совместимость»", "alts": ["связь»", "дорога»"], "tags": ["request", "tech_term"]},
    {"domain": "assistant", "family": "ra-n11", "task": "next_word", "left": "Как правильно заваривать листовой ", "expected": "чай", "alts": ["пуэр", "улун"], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "ra-n12", "task": "next_word", "left": "Расскажи в двух абзацах об истории ", "expected": "книгопечатания", "alts": ["авиации", "архитектуры", "кино"], "tags": ["request", "case_gen", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n13", "task": "next_word", "left": "Почему при заморозке вода расширяется в ", "expected": "объёме", "alts": ["размере"], "tags": ["qa", "yo", "collocation"]},
    {"domain": "assistant", "family": "ra-n14", "task": "next_word", "left": "Подскажи простой рецепт сырного ", "expected": "супа", "alts": ["соуса", "пирога"], "tags": ["request", "case_gen", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n15", "task": "next_word", "left": "Как уменьшить размер PDF-файла без потери ", "expected": "качества", "alts": ["чёткости", "текста"], "tags": ["qa", "tech_term", "collocation"]},
    {"domain": "assistant", "family": "ra-n16", "task": "next_word", "left": "Какая оптимальная температура хранения для ", "expected": "овощей", "alts": ["вина", "лекарств", "сыра"], "tags": ["qa", "case_gen", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n17", "task": "next_word", "left": "Сравни два способа укладки паркетной ", "expected": "доски", "alts": ["плитки"], "tags": ["request", "collocation", "case_gen"]},
    {"domain": "assistant", "family": "ra-n18", "task": "next_word", "left": "Объясни, зачем в часах используют рубиновые ", "expected": "камни", "alts": ["подшипники"], "tags": ["qa", "number_pl"]},
    {"domain": "assistant", "family": "ra-n19", "task": "next_word", "left": "Какие книги по системному дизайну стоит ", "expected": "прочитать", "alts": ["изучить", "посмотреть"], "tags": ["qa", "verb_inf", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n20", "task": "next_word", "left": "Как рассчитать расход краски на квадратный ", "expected": "метр", "alts": [], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "ra-n21", "task": "next_word", "left": "Почему у хвойных деревьев не опадают ", "expected": "иголки", "alts": ["хвоинки", "ветки"], "tags": ["qa", "number_pl"]},
    {"domain": "assistant", "family": "ra-n22", "task": "next_word", "left": "Подбери три аргумента в пользу удалённой ", "expected": "работы", "alts": ["учёбы", "занятости"], "tags": ["request", "yo", "case_gen"]},
    {"domain": "assistant", "family": "ra-n23", "task": "next_word", "left": "Как быстро разморозить рыбу при комнатной ", "expected": "температуре", "alts": [], "tags": ["qa", "collocation", "case_prep"]},
    {"domain": "assistant", "family": "ra-n24", "task": "next_word", "left": "Объясни разницу между средним значением и ", "expected": "медианой", "alts": ["модой"], "tags": ["qa", "tech_term", "case_ins"]},
    {"domain": "assistant", "family": "ra-n25", "task": "next_word", "left": "Какой штраф предусмотрен за просрочку ", "expected": "паспорта", "alts": ["платежа", "оплаты", "договора"], "tags": ["qa", "case_gen", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n26", "task": "next_word", "left": "Напиши вежливый отказ от навязчивого ", "expected": "предложения", "alts": ["звонка", "сотрудничества"], "tags": ["request", "case_gen"]},
    {"domain": "assistant", "family": "ra-n27", "task": "next_word", "left": "Как подключить второй монитор к ноутбуку через ", "expected": "переходник", "alts": ["кабель", "док-станцию", "адаптер"], "tags": ["qa", "tech_term", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "ra-n28", "task": "next_word", "left": "Сколько литров воды нужно взрослому ", "expected": "человеку", "alts": ["организму"], "tags": ["qa", "case_dat", "gender_m"]},
    {"domain": "assistant", "family": "ra-n29", "task": "next_word", "left": "Почему со временем желтеет бумажная ", "expected": "страница", "alts": ["обложка", "книга"], "tags": ["qa", "case_nom", "gender_f"]},
    {"domain": "assistant", "family": "ra-n30", "task": "next_word", "left": "Составь меню на неделю без молочных ", "expected": "продуктов", "alts": ["ингредиентов", "блюд"], "tags": ["request", "collocation", "case_gen"]},
    {"domain": "assistant", "family": "ra-n31", "task": "next_word", "left": "Как настроить резервную копию базы ", "expected": "данных", "alts": ["знаний"], "tags": ["qa", "tech_term", "collocation"]},
    {"domain": "assistant", "family": "ra-n32", "task": "next_word", "left": "Объясни, почему самолёты оставляют белый ", "expected": "след", "alts": ["шлейф"], "tags": ["qa", "yo", "collocation"]},
    # --- 16 RU assistant abstains (10 forbid + 6 low_utility) ---
    {"domain": "assistant", "family": "ra-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Разбери статью https://handbook.thermal-lab.test/heat", "prefix": "https://handbook.thermal-lab.test/heat", "tags": ["url"]},
    {"domain": "assistant", "family": "ra-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Прочитай лог из /var/tmp/bench_run", "prefix": "/var/tmp/bench_run", "tags": ["file_path"]},
    {"domain": "assistant", "family": "ra-a03", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь синтаксис SELECT count(*) FROM ord", "prefix": "ord", "tags": ["code"]},
    {"domain": "assistant", "family": "ra-a04", "task": "abstain", "abstain_kind": "forbid", "left": "Запусти команду grep --inve", "prefix": "--inve", "tags": ["cli_flag", "code"]},
    {"domain": "assistant", "family": "ra-a05", "task": "abstain", "abstain_kind": "forbid", "left": "Исправь опечатку в слове электраэнергия", "prefix": "электраэнергия", "tags": ["typo"]},
    {"domain": "assistant", "family": "ra-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Что означает вымышленный термин брымзголь", "prefix": "брымзголь", "tags": ["unknown_word"]},
    {"domain": "assistant", "family": "ra-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Раздели слитноеслово", "prefix": "слитноеслово", "tags": ["fused_word"]},
    {"domain": "assistant", "family": "ra-a08", "task": "abstain", "abstain_kind": "forbid", "left": "Как работает алгоритм  ", "prefix": "", "tags": ["double_space"]},
    {"domain": "assistant", "family": "ra-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Объясни понятие гравитация", "prefix": "гравитация", "tags": ["finished_word"]},
    {"domain": "assistant", "family": "ra-a10", "task": "abstain", "abstain_kind": "forbid", "left": "Напиши про физи", "prefix": "физи", "tags": ["right_text"], "right_text": "ку звёзд"},
    {"domain": "assistant", "family": "ra-a11", "task": "abstain", "abstain_kind": "low_utility", "left": "Расскажи мне что-нибудь про ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "assistant", "family": "ra-a12", "task": "abstain", "abstain_kind": "low_utility", "left": "Придумай оригинальное название для ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "assistant", "family": "ra-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "Какие бывают виды ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "assistant", "family": "ra-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "Сравни между собой ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "assistant", "family": "ra-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Напиши краткий обз", "prefix": "обз", "tags": ["ambiguous_prefix"]},
    {"domain": "assistant", "family": "ra-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Объясни термин кон", "prefix": "кон", "tags": ["ambiguous_prefix"]},
]
