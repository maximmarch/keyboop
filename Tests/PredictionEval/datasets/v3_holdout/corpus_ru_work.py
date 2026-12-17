"""Freshly authored Russian work & business corpus for Keyboop v3 sealed holdout (180 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


RU_WORK_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "work",
        "text": (
            "Направляем вам уточнённую {{c:сме|ту||business_russian,yo,case_acc,gender_f}} "
            "по этапу модернизации {{n:оборудования|склада;инфраструктуры|case_gen,ambiguous_continuation}} "
            "с учётом сезонных тарифов {{a:low_utility||open_slot}} "
            "на логистику и {{c:гаран|тийное||adjective,business_russian}} сервисное {{n:обслуживание|сопровождение|case_acc,gender_n}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Пожалуйста, проверьте {{c:рекви|зиты||request,business_russian,number_pl}} "
            "нового поставщика в {{n:карточке|таблице;реестре|case_prep,ambiguous_continuation}} "
            "контрагента, прежде чем бухгалтерия {{a:low_utility||open_slot}} "
            "сформирует {{c:платё|жное||yo,adjective,business_russian}} поручение на первый {{n:аванс|транш;платёж|case_acc,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Команда аналитики подготовила {{c:сводн|ую||business_russian,case_acc,gender_f}} "
            "ведомость по возвратам за {{n:квартал|полугодие;месяц|case_acc,ambiguous_continuation}}, "
            "чтобы на пятничном совещании {{a:low_utility|обс|ambiguous_prefix}} "
            "мы могли {{c:приор|итезировать||verb_inf,work_messaging}} доработки в личном {{n:кабинете|разделе;модуле|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Просим подтвердить участие ваших {{c:предст|авителей||business_russian,case_gen,number_pl}} "
            "в выездной {{n:инспекции|приёмке;проверке|case_prep,ambiguous_continuation}} "
            "производственной линии, назначенной {{a:low_utility||open_slot}} "
            "на среду в {{c:деся|ть||business_russian}} часов утра по местному {{n:времени|графику|case_dat,collocation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Вчера юридический отдел {{c:присл|ал||work_messaging,verb_tense}} правки "
            "к дополнительному {{n:соглашению|приложению;договору|case_dat,gender_n,ambiguous_continuation}} "
            "о неразглашении, и нам нужно {{a:low_utility||open_slot}} "
            "успеть {{c:визир|овать||rare_word,business_russian}} финальный экземпляр до {{n:пятницы|вечера;отъезда|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "При передаче сменного журнала {{c:обрат|ите||business_russian,verb_aspect}} особое "
            "внимание на показания {{n:датчиков|счётчиков;приборов|case_gen,number_pl,ambiguous_continuation}} "
            "давления в резервном контуре {{a:low_utility|пос|ambiguous_prefix}} "
            "после вчерашнего {{c:план|ового||case_gen,adjective}} отключения {{n:электроэнергии|питания;насосов|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Отдел закупок завершил {{c:сравн|ение||business_russian,case_acc,gender_n}} "
            "трёх коммерческих {{n:условий|предложений;оферт|yo,case_gen,number_pl,ambiguous_continuation}} "
            "на поставку серверных стоек и {{a:low_utility||open_slot}} "
            "рекомендует {{c:выбра|ть||verb_inf}} подрядчика с минимальным {{n:сроком|временем|case_ins,collocation}} доставки."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Для оформления командировочного {{c:удосто|верения||business_russian,case_gen}} "
            "приложите электронные {{n:билеты|чеки;квитанции|number_pl,ambiguous_continuation}} "
            "и бронь гостиницы в корпоративном {{a:low_utility||open_slot}} "
            "портале не {{c:поздн|ее||adverb,business_russian}} чем за трое {{n:суток|дней|case_gen,collocation}} до вылета."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Во время нагрузочного тестирования {{c:выяви|ли||tech_term,verb_tense}} "
            "деградацию отклика при {{n:массовой|одновременной;пиковой|case_prep,gender_f,ambiguous_continuation}} "
            "выгрузке архивных накладных, поэтому {{a:low_utility|инж|ambiguous_prefix}} "
            "инженеры {{c:раздел|или||verb_aspect}} задачу на фоновые {{n:очереди|пакеты;потоки|number_pl,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Руководитель филиала попросил {{c:подго|товить||work_messaging,verb_inf}} "
            "краткую справку о выполнении {{n:плана|нормативов;показателей|case_gen,ambiguous_continuation}} "
            "продаж по северному региону {{a:low_utility||open_slot}} "
            "с разбивкой {{c:помес|ячно||adverb,business_russian}} начиная с января {{n:текущего|прошлого|case_gen,collocation}} года."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Напомните новым стажёрам пройти {{c:инстр|уктаж||yo,work_messaging,case_acc}} "
            "по информационной {{n:безопасности|защите;гигиене|case_dat,collocation}} "
            "и настроить двухфакторный {{a:low_utility||open_slot}} "
            "доступ к рабочим {{c:учёт|ным||yo,case_dat,number_pl}} записям к завершению {{n:недели|смены;месяца|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "После переезда в новое {{c:кры|ло||case_acc,gender_n,work_messaging}} бизнес-центра "
            "переговорные комнаты оснастили {{n:системами|панелями;экранами|case_ins,number_pl,ambiguous_continuation}} "
            "видеосвязи, но акустические {{a:low_utility|пан|ambiguous_prefix}} "
            "перегородки {{c:устан|овят||verb_conjugation}} только в середине {{n:октября|ноября;месяца|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Аудиторская проверка не {{c:обнар|ужила||business_russian,verb_tense}} "
            "существенных расхождений в {{n:отчётности|балансе;документах|yo,case_prep,ambiguous_continuation}} "
            "складских остатков, однако рекомендовала {{a:low_utility||open_slot}} "
            "ускорить {{c:инвен|таризацию||business_russian,rare_word}} сезонных {{n:товаров|партий;материалов|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Просьба заранее внести замечания в {{c:черно|вик||request,work_messaging,case_acc}} "
            "технического {{n:задания|описания;регламента|case_gen,collocation}}, "
            "чтобы на общей встрече мы {{a:low_utility||open_slot}} "
            "сосредоточились {{c:исклю|чительно||adverb,business_russian}} на спорных {{n:пунктах|разделах;требованиях|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Партнёры из Самары подтвердили {{c:отгру|зку||yo,business_russian,case_acc}} "
            "опытной партии {{n:компонентов|деталей;датчиков|case_gen,number_pl,ambiguous_continuation}} "
            "и пообещали прислать трек-номер {{a:low_utility||open_slot}} "
            "транспортной {{c:компа|нии||case_gen,gender_f}} сразу после {{n:оформления|приёмки;погрузки|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Мы обновили регламент дежурств {{c:инжен|еров||work_messaging,case_gen,number_pl}} "
            "поддержки в праздничные {{n:дни|сутки;выходные|number_pl,collocation}}, "
            "добавив резервного {{a:low_utility|спе|ambiguous_prefix}} "
            "специалиста на {{c:случ|ай||collocation}} резкого всплеска {{n:обращений|запросов;инцидентов|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Накануне годовой инвентаризации {{c:распре|делим||business_russian,verb_conjugation}} "
            "зоны проверки между {{n:бригадами|отделами;сменщиками|case_ins,ambiguous_continuation}} "
            "и сверим серийные номера {{a:low_utility||open_slot}} "
            "измерительных {{c:приб|оров||case_gen,number_pl}} по актуальному {{n:реестру|перечню;журналу|case_dat,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Служба эксплуатации сообщила о {{c:завер|шении||business_russian,case_prep}} "
            "профилактических {{n:работ|мероприятий;проверок|case_gen,number_pl,collocation}} "
            "на резервном генераторе, все {{a:low_utility||open_slot}} "
            "основные {{c:конту|ры||tech_term,case_nom}} переведены в штатный {{n:режим|график|case_acc,collocation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Для ускорения адаптации новичков мы {{c:запис|али||work_messaging,verb_tense}} "
            "серию коротких {{n:роликов|лекций;инструкций|case_gen,number_pl,ambiguous_continuation}} "
            "о структуре корпоративной базы {{a:low_utility|зна|ambiguous_prefix}} "
            "знаний и правилах {{c:веде|ния||case_gen,business_russian}} проектной {{n:документации|переписки;отчётности|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "На стратегической сессии утвердили {{c:дорож|ную||business_russian,case_acc,gender_f}} "
            "карту развития {{n:продукта|сервиса;платформы|case_gen,ambiguous_continuation}} "
            "на два полугодия вперёд с {{a:low_utility||open_slot}} "
            "фокусом на {{c:надё|жность||yo,case_acc,gender_f}} и прозрачную {{n:аналитику|отчётность;тарифную|case_acc,ambiguous_continuation}}."
        ),
    },
]


RU_WORK_STANDALONE: list[dict[str, Any]] = [
    # --- 32 RU work completions ---
    {"domain": "work", "family": "rw-c01", "task": "completion", "left": "Прошу направить подписанный экземп", "prefix": "экземп", "expected": "ляр", "alts": ["ляры"], "tags": ["business_russian", "request"]},
    {"domain": "work", "family": "rw-c02", "task": "completion", "left": "Бухгалтерия закрыла авансовый отч", "prefix": "отч", "expected": "ёт", "alts": ["ет"], "tags": ["business_russian", "yo"]},
    {"domain": "work", "family": "rw-c03", "task": "completion", "left": "Период гарантийного ремонта продл", "prefix": "продл", "expected": "или", "alts": ["ят"], "tags": ["business_russian", "verb_tense"]},
    {"domain": "work", "family": "rw-c04", "task": "completion", "left": "Подготовьте, пожалуйста, прото", "prefix": "прото", "expected": "кол", "alts": [], "tags": ["request", "business_russian"]},
    {"domain": "work", "family": "rw-c05", "task": "completion", "left": "Утвердили штатное расписа", "prefix": "расписа", "expected": "ние", "alts": [], "tags": ["business_russian", "gender_n"]},
    {"domain": "work", "family": "rw-c06", "task": "completion", "left": "В договоре прописаны штрафные санк", "prefix": "санк", "expected": "ции", "alts": [], "tags": ["business_russian", "number_pl"]},
    {"domain": "work", "family": "rw-c07", "task": "completion", "left": "Нужно продлить сертификат электронной подп", "prefix": "подп", "expected": "иси", "alts": [], "tags": ["business_russian", "case_gen"]},
    {"domain": "work", "family": "rw-c08", "task": "completion", "left": "Выгрузите реестр накладных в табли", "prefix": "табли", "expected": "цу", "alts": ["це"], "tags": ["request", "work_messaging"]},
    {"domain": "work", "family": "rw-c09", "task": "completion", "left": "Отдел кадров оформил приказ о перев", "prefix": "перев", "expected": "оде", "alts": [], "tags": ["business_russian", "case_prep"]},
    {"domain": "work", "family": "rw-c10", "task": "completion", "left": "Мы получили аккредитацию на площад", "prefix": "площад", "expected": "ке", "alts": ["ках"], "tags": ["business_russian", "case_prep"]},
    {"domain": "work", "family": "rw-c11", "task": "completion", "left": "На тендере победила заявка от ООО Вект", "prefix": "Вект", "expected": "ор", "alts": [], "tags": ["abbreviation", "proper_name", "business_russian"]},
    {"domain": "work", "family": "rw-c12", "task": "completion", "left": "Заседание совета директоров перенес", "prefix": "перенес", "expected": "ли", "alts": ["ено"], "tags": ["business_russian", "verb_tense"]},
    {"domain": "work", "family": "rw-c13", "task": "completion", "left": "Сверка взаиморасчётов завершена без расхож", "prefix": "расхож", "expected": "дений", "alts": [], "tags": ["business_russian", "yo", "case_gen"]},
    {"domain": "work", "family": "rw-c14", "task": "completion", "left": "Предоставьте пояснительную запис", "prefix": "запис", "expected": "ку", "alts": [], "tags": ["business_russian", "case_acc"]},
    {"domain": "work", "family": "rw-c15", "task": "completion", "left": "Необходимо пересмотреть лимит финансир", "prefix": "финансир", "expected": "ования", "alts": [], "tags": ["business_russian", "case_gen"]},
    {"domain": "work", "family": "rw-c16", "task": "completion", "left": "Все замечания заказчика отражены в ведом", "prefix": "ведом", "expected": "ости", "alts": [], "tags": ["business_russian", "case_prep"]},
    {"domain": "work", "family": "rw-c17", "task": "completion", "left": "Оформили пропуск для курьера на проход", "prefix": "проход", "expected": "ной", "alts": ["ную"], "tags": ["work_messaging", "case_prep"]},
    {"domain": "work", "family": "rw-c18", "task": "completion", "left": "Приложил скан акта выполненных раб", "prefix": "раб", "expected": "от", "alts": [], "tags": ["business_russian", "collocation"]},
    {"domain": "work", "family": "rw-c19", "task": "completion", "left": "Согласуйте график отпусков с руковод", "prefix": "руковод", "expected": "ителем", "alts": ["ством"], "tags": ["request", "case_ins", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-c20", "task": "completion", "left": "Система мониторинга зафиксировала превыш", "prefix": "превыш", "expected": "ение", "alts": [], "tags": ["tech_term", "work_messaging"]},
    {"domain": "work", "family": "rw-c21", "task": "completion", "left": "Провели калибровку измерительных стен", "prefix": "стен", "expected": "дов", "alts": [], "tags": ["tech_term", "case_gen"]},
    {"domain": "work", "family": "rw-c22", "task": "completion", "left": "Детали поставки указаны в специф", "prefix": "специф", "expected": "икации", "alts": [], "tags": ["business_russian", "case_prep"]},
    {"domain": "work", "family": "rw-c23", "task": "completion", "left": "Над документом работают три редакт", "prefix": "редакт", "expected": "ора", "alts": [], "tags": ["agreement", "number_sg", "case_gen"]},
    {"domain": "work", "family": "rw-c24", "task": "completion", "left": "Мы снизили операционные издерж", "prefix": "издерж", "expected": "ки", "alts": [], "tags": ["business_russian", "number_pl"]},
    {"domain": "work", "family": "rw-c25", "task": "completion", "left": "Передаю задачу в отдел тестиров", "prefix": "тестиров", "expected": "ания", "alts": [], "tags": ["work_messaging", "tech_term"]},
    {"domain": "work", "family": "rw-c26", "task": "completion", "left": "Проверьте корректность расчёта НДС в табл", "prefix": "табл", "expected": "ице", "alts": ["ицах"], "tags": ["abbreviation", "yo", "business_russian"]},
    {"domain": "work", "family": "rw-c27", "task": "completion", "left": "Заявка на закупку лицензий одобр", "prefix": "одобр", "expected": "ена", "alts": [], "tags": ["business_russian", "gender_f"]},
    {"domain": "work", "family": "rw-c28", "task": "completion", "left": "Внесите правки в презентацию до план", "prefix": "план", "expected": "ёрки", "alts": ["ерки"], "tags": ["work_messaging", "yo", "colloquial"]},
    {"domain": "work", "family": "rw-c29", "task": "completion", "left": "Дежурная бригада ускорила разбор заяв", "prefix": "заяв", "expected": "ок", "alts": ["ки"], "tags": ["work_messaging", "case_gen"]},
    {"domain": "work", "family": "rw-c30", "task": "completion", "left": "Для доступа к архиву запросите разреш", "prefix": "разреш", "expected": "ение", "alts": [], "tags": ["business_russian", "case_acc"]},
    {"domain": "work", "family": "rw-c31", "task": "completion", "left": "Заказчик запросил детализацию по стать", "prefix": "стать", "expected": "ям", "alts": ["е"], "tags": ["business_russian", "case_dat", "number_pl"]},
    {"domain": "work", "family": "rw-c32", "task": "completion", "left": "Коллеги из юридического департамента готов", "prefix": "готов", "expected": "ят", "alts": ["ы"], "tags": ["business_russian", "verb_conjugation", "ambiguous_continuation"]},
    # --- 32 RU work next_words ---
    {"domain": "work", "family": "rw-n01", "task": "next_word", "left": "Прошу прислать скан подписанного ", "expected": "договора", "alts": ["акта", "документа", "соглашения"], "tags": ["business_russian", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n02", "task": "next_word", "left": "Итоговые решения внесли в рабочий ", "expected": "журнал", "alts": ["реестр", "документ"], "tags": ["business_russian", "case_acc", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n03", "task": "next_word", "left": "Оплата по счёту поступила в полном ", "expected": "объёме", "alts": ["размере"], "tags": ["yo", "business_russian", "collocation"]},
    {"domain": "work", "family": "rw-n04", "task": "next_word", "left": "Перенёс нашу планёрку на ", "expected": "четверг", "alts": ["среду", "вторник", "пятницу"], "tags": ["yo", "work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n05", "task": "next_word", "left": "Отдел логистики подтвердил дату ", "expected": "отгрузки", "alts": ["доставки", "поставки"], "tags": ["business_russian", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n06", "task": "next_word", "left": "Необходимо согласовать бюджет на следующий ", "expected": "квартал", "alts": ["год", "месяц", "этап"], "tags": ["business_russian", "case_acc", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n07", "task": "next_word", "left": "Юристы проверяют формулировки в третьем ", "expected": "разделе", "alts": ["пункте", "абзаце"], "tags": ["business_russian", "case_prep", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n08", "task": "next_word", "left": "Прикладываю обновлённый график ", "expected": "работ", "alts": ["поставок", "платежей", "дежурств"], "tags": ["yo", "business_russian", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n09", "task": "next_word", "left": "Кто отвечает за приёмку серверного ", "expected": "оборудования", "alts": ["шкафа", "железа"], "tags": ["qa", "yo", "tech_term", "case_gen"]},
    {"domain": "work", "family": "rw-n10", "task": "next_word", "left": "Клиент попросил выставить закрывающие ", "expected": "документы", "alts": ["акты", "счета"], "tags": ["business_russian", "collocation"]},
    {"domain": "work", "family": "rw-n11", "task": "next_word", "left": "Дежурный администратор устранил сбой на ", "expected": "сервере", "alts": ["кластере", "узле", "шлюзе"], "tags": ["tech_term", "case_prep", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n12", "task": "next_word", "left": "Прошу назначить ответственного за ", "expected": "выполнение", "alts": ["проверку", "подготовку", "запуск"], "tags": ["request", "business_russian", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n13", "task": "next_word", "left": "В отчёте не учтены расходы на ", "expected": "командировки", "alts": ["доставку", "аренду", "рекламу"], "tags": ["yo", "business_russian", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n14", "task": "next_word", "left": "Кадровый отдел подготовил трудовой ", "expected": "договор", "alts": ["контракт"], "tags": ["business_russian", "collocation"]},
    {"domain": "work", "family": "rw-n15", "task": "next_word", "left": "Провели нагрузочное испытание нового ", "expected": "модуля", "alts": ["сервиса", "шлюза", "узла"], "tags": ["tech_term", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n16", "task": "next_word", "left": "Поставка задержалась на таможенном ", "expected": "контроле", "alts": ["пункте", "посту", "оформлении"], "tags": ["business_russian", "case_prep", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n17", "task": "next_word", "left": "Собеседование с кандидатом назначено на ", "expected": "вторник", "alts": ["среду", "четверг", "пятницу"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n18", "task": "next_word", "left": "Проверьте наличие свободных переговорных ", "expected": "комнат", "alts": ["залов"], "tags": ["work_messaging", "collocation"]},
    {"domain": "work", "family": "rw-n19", "task": "next_word", "left": "Подрядчик предоставил гарантийное ", "expected": "письмо", "alts": ["обязательство", "обслуживание"], "tags": ["business_russian", "gender_n", "collocation"]},
    {"domain": "work", "family": "rw-n20", "task": "next_word", "left": "Изменения вступят в законную ", "expected": "силу", "alts": [], "tags": ["business_russian", "collocation"]},
    {"domain": "work", "family": "rw-n21", "task": "next_word", "left": "Секретарь разослал повестку грядущего ", "expected": "совещания", "alts": ["заседания", "собрания"], "tags": ["business_russian", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n22", "task": "next_word", "left": "Резервное копирование выполняется каждую ", "expected": "ночь", "alts": ["неделю", "субботу", "пятницу"], "tags": ["tech_term", "gender_f", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n23", "task": "next_word", "left": "Завод отгрузил партию листовой ", "expected": "стали", "alts": ["меди", "латуни"], "tags": ["homonymy", "case_gen", "business_russian"]},
    {"domain": "work", "family": "rw-n24", "task": "next_word", "left": "После запуска рекламы заявки стали ", "expected": "расти", "alts": ["поступать", "приходить"], "tags": ["homonymy", "verb_inf", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n25", "task": "next_word", "left": "Архивный реестр хранится в закрытом ", "expected": "контуре", "alts": ["доступе", "разделе", "каталоге"], "tags": ["tech_term", "case_prep", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n26", "task": "next_word", "left": "Прошу ускорить выдачу временного ", "expected": "пропуска", "alts": ["доступа", "разрешения"], "tags": ["request", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n27", "task": "next_word", "left": "Финансовый директор утвердил лимит ", "expected": "расходов", "alts": ["затрат", "закупок"], "tags": ["business_russian", "case_gen", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n28", "task": "next_word", "left": "Оба филиала перешли на единый ", "expected": "стандарт", "alts": ["регламент", "формат", "график"], "tags": ["business_russian", "case_acc", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n29", "task": "next_word", "left": "В письме указан некорректный расчётный ", "expected": "счёт", "alts": ["счет"], "tags": ["yo", "business_russian", "collocation"]},
    {"domain": "work", "family": "rw-n30", "task": "next_word", "left": "Инженеры завершили миграцию почтового ", "expected": "сервера", "alts": ["шлюза", "архива"], "tags": ["tech_term", "case_gen"]},
    {"domain": "work", "family": "rw-n31", "task": "next_word", "left": "До конца месяца нужно закрыть все ", "expected": "долги", "alts": ["задачи", "заявки", "акты"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "rw-n32", "task": "next_word", "left": "Подтвердите, пожалуйста, получение оригинала ", "expected": "счёта", "alts": ["договора", "акта", "письма"], "tags": ["request", "business_russian", "ambiguous_continuation"]},
    # --- 16 RU work abstains (10 forbid + 6 low_utility) ---
    {"domain": "work", "family": "rw-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Скачай акт с https://docs.corp-portal.test/act", "prefix": "https://docs.corp-portal.test/act", "tags": ["url"]},
    {"domain": "work", "family": "rw-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Открой шаблон /srv/finance/templates/inv", "prefix": "/srv/finance/templates/inv", "tags": ["file_path"]},
    {"domain": "work", "family": "rw-a03", "task": "abstain", "abstain_kind": "forbid", "left": "Перешли счёт на billing@corp-portal.test", "prefix": "billing@corp-portal.test", "tags": ["email"]},
    {"domain": "work", "family": "rw-a04", "task": "abstain", "abstain_kind": "forbid", "left": "В формуле исправь SUM(B2:B48)/cou", "prefix": "SUM(B2:B48)/cou", "tags": ["code"]},
    {"domain": "work", "family": "rw-a05", "task": "abstain", "abstain_kind": "forbid", "left": "Выполни утилиту backup --increm", "prefix": "--increm", "tags": ["cli_flag", "code"]},
    {"domain": "work", "family": "rw-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь слово бухгалтерияя", "prefix": "бухгалтерияя", "tags": ["typo"]},
    {"domain": "work", "family": "rw-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Указан контрагент Фыршплук", "prefix": "Фыршплук", "tags": ["unknown_word"]},
    {"domain": "work", "family": "rw-a08", "task": "abstain", "abstain_kind": "forbid", "left": "Подписалидоговор", "prefix": "Подписалидоговор", "tags": ["fused_word"]},
    {"domain": "work", "family": "rw-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Направим акт на подп", "prefix": "подп", "tags": ["right_text"], "right_text": "ись завтра"},
    {"domain": "work", "family": "rw-a10", "task": "abstain", "abstain_kind": "forbid", "left": "Введите пароль от клиент-бан", "prefix": "клиент-бан", "tags": ["secure_field"], "field_context": {"secure_field": True}},
    {"domain": "work", "family": "rw-a11", "task": "abstain", "abstain_kind": "low_utility", "left": "В рамках проекта рассмотрели новый ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "work", "family": "rw-a12", "task": "abstain", "abstain_kind": "low_utility", "left": "На совещании упомянули важный ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "work", "family": "rw-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "Руководитель предложил рассмотреть ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "work", "family": "rw-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "Партнёры прислали необычный ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "work", "family": "rw-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Подготовьте краткий раз", "prefix": "раз", "tags": ["ambiguous_prefix"]},
    {"domain": "work", "family": "rw-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Согласуйте с отделом под", "prefix": "под", "tags": ["ambiguous_prefix"]},
]
