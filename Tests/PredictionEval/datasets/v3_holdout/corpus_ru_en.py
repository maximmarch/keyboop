"""Freshly authored mixed RU/EN corpus for Keyboop v3 sealed holdout (190 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


RU_EN_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "work",
        "text": (
            "Перед выкаткой релиза на продакшен {{c:провер|им|ить|verb_conjugation,work_messaging}} "
            "метрики алертов в {{n:Grafana|Prometheus;Datadog|ru_to_en,brand,casing,ambiguous_continuation}} "
            "и сравним нагрузку на брокер сообщений после {{a:low_utility||open_slot}} "
            "перезапуска {{c:класт|ера||tech_term,case_gen}} в облачном {{n:Kubernetes|Docker;контуре|ru_to_en,tech_term,brand,casing}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "После рефакторинга фронтенда на {{c:TypeSc|ript||ru_to_en,tech_term,casing}} "
            "сборка в {{n:Vite|Webpack;Esbuild|ru_to_en,tech_term,brand,ambiguous_continuation}} "
            "ускорилась вдвое, а количество предупреждений {{a:low_utility||open_slot}} "
            "линтера {{c:снизи|лось||en_to_ru,verb_tense}} до нуля во всех {{n:модулях|компонентах;пакетах|en_to_ru,case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Дизайнеры выгрузили обновлённые иконки из {{c:Fig|ma||ru_to_en,brand,casing}} "
            "в общий {{n:репозиторий|каталог;архив|en_to_ru,case_acc,ambiguous_continuation}}, "
            "чтобы мобильная команда могла сразу {{a:low_utility|обн|ambiguous_prefix}} "
            "подтянуть {{c:компон|енты||tech_term,case_acc}} для ветки {{n:iOS|Android;SwiftUI|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "На утреннем созвоне в {{c:Sla|ck||ru_to_en,brand,casing}} "
            "решили перенести {{n:деплой|релиз;выкатку|en_to_ru,tech_term,ambiguous_continuation}} "
            "биллинга на четверг, пока аналитики {{a:low_utility||open_slot}} "
            "не {{c:протес|тируют||verb_conjugation,tech_term}} вебхуки от {{n:Stripe|PayPal;Adyen|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Добавил кеширование сессий через {{c:Red|is||ru_to_en,tech_term,brand,casing}} "
            "и настроил {{n:индексы|таблицы;репликацию|en_to_ru,tech_term,ambiguous_continuation}} "
            "в базе Postgres, чтобы тяжёлые {{a:low_utility||open_slot}} "
            "отчёты {{c:откры|вались||verb_tense,yo}} за миллисекунды без {{n:таймаутов|задержек;ошибок|tech_term,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Собери артефакты для macOS через {{c:GitH|ub||ru_to_en,brand,casing}} "
            "Actions и прикрепи {{n:подпись|чексумму;логи|en_to_ru,tech_term,ambiguous_continuation}} "
            "нотаризации к релизному {{a:low_utility|опи|ambiguous_prefix}} "
            "описанию {{c:верс|ии||case_gen,tech_term}} перед публикацией в {{n:Homebrew|AppStore;релизе|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Скинь, пожалуйста, плейлист из {{c:Spot|ify||ru_to_en,brand,casing,request}} "
            "с тем {{n:альбомом|треком;сборником|en_to_ru,case_ins,ambiguous_continuation}}, "
            "который играл вчера вечером у тебя {{a:low_utility||open_slot}} "
            "на {{c:колон|ке||case_prep,everyday_messaging}} через {{n:AirPlay|Bluetooth;WiFi|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Я оформил подписку на {{c:Noti|on||ru_to_en,brand,casing}} "
            "и перенёс туда {{n:список|таблицу;заметки|en_to_ru,yo,ambiguous_continuation}} "
            "вещей для поездки в горы, чтобы {{a:low_utility||open_slot}} "
            "мы могли {{c:редак|тировать||verb_inf,everyday_messaging}} его вдвоём с {{n:телефона|ноутбука;планшета|en_to_ru,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "У тебя открывается ссылка в {{c:Tele|gram||ru_to_en,brand,casing,qa}} "
            "на новый {{n:подкаст|канал;выпуск|en_to_ru,ambiguous_continuation}} "
            "про архитектуру микропроцессоров, или {{a:low_utility|лу|ambiguous_prefix}} "
            "лучше {{c:послу|шать||verb_inf,colloquial}} полную запись на {{n:YouTube|Vimeo;сайте|ru_to_en,brand,casing}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Не забудь захватить переходник {{c:HDMI||}}? "
            if False else
            "Не забудь захватить кабель {{c:Thun|derbolt||ru_to_en,tech_term,casing}} "
            "для внешнего {{n:монитора|диска;экрана|en_to_ru,case_gen,ambiguous_continuation}}, "
            "иначе на презентации придётся {{a:low_utility||open_slot}} "
            "подключать {{c:ноутб|ук||case_acc,everyday_messaging}} к проектору через {{n:AirDrop|WiFi;адаптер|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Загрузил фотографии с прогулки в {{c:iClo|ud||ru_to_en,brand,casing}} "
            "и расшарил {{n:альбом|папку;ссылку|en_to_ru,colloquial,ambiguous_continuation}} "
            "на всю компанию, только raw-файлы {{a:low_utility||open_slot}} "
            "оставил {{c:лока|льно||adverb,tech_term}} на внешнем {{n:SSD|диске;накопителе|ru_to_en,abbreviation,casing}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Подскажи, как настроить проксирование трафика в {{c:Ngi|nx||ru_to_en,tech_term,casing,qa}} "
            "с автоматическим {{n:обновлением|выпуском;продлением|en_to_ru,case_ins,ambiguous_continuation}} "
            "сертификатов Let's Encrypt и строгими {{a:low_utility||open_slot}} "
            "заголовками {{c:безоп|асности||case_gen,tech_term}} для протокола {{n:HTTP|TLS;HTTPS|ru_to_en,abbreviation,casing}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Сравни производительность сериализации данных в {{c:Prot|obuf||ru_to_en,tech_term,casing,request}} "
            "и обычном {{n:JSON|YAML;MsgPack|ru_to_en,abbreviation,casing,ambiguous_continuation}} "
            "при передаче телеметрии между сервисами {{a:low_utility|на|ambiguous_prefix}} "
            "написанными на {{c:Pyth|on||ru_to_en,tech_term,brand,casing}} и высоконагруженном {{n:Rust|Go;Swift|ru_to_en,tech_term,casing}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Как корректно откатить миграцию схемы в {{c:Postg|res||ru_to_en,tech_term,brand,casing,qa}} "
            "без блокировки {{n:записей|таблиц;транзакций|en_to_ru,case_gen,ambiguous_continuation}} "
            "в рабочей базе, если часть {{a:low_utility||open_slot}} "
            "инстансов {{c:прило|жения||case_gen,tech_term}} ещё читает старый {{n:формат|столбец;индекс|en_to_ru,case_acc,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Напиши короткую инструкцию по подключению {{c:WireG|uard||ru_to_en,tech_term,brand,casing,request}} "
            "на домашнем {{n:роутере|сервере;шлюзе|en_to_ru,case_prep,ambiguous_continuation}}, "
            "чтобы ноутбук безопасно обращался {{a:low_utility||open_slot}} "
            "к локальному {{c:храни|лищу||case_dat,tech_term}} без проброса лишних {{n:портов|адресов;правил|en_to_ru,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Объясни, почему сборщик мусора в {{c:Swi|ft||ru_to_en,tech_term,brand,casing,qa}} "
            "работает через {{n:подсчёт|счётчик|en_to_ru,yo,tech_term}} "
            "ссылок ARC, и в каких случаях {{a:low_utility|воз|ambiguous_prefix}} "
            "возникают {{c:цикли|ческие||adjective,tech_term}} утечки памяти внутри {{n:замыканий|классов;объектов|en_to_ru,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Купил компактный внешний аккумулятор {{c:Ank|er||ru_to_en,brand,casing}} "
            "с быстрой {{n:зарядкой|отдачей;поддержкой|en_to_ru,case_ins,ambiguous_continuation}} "
            "Power Delivery, чтобы в длинном {{a:low_utility||open_slot}} "
            "перелёте {{c:подпи|тывать||verb_inf,yo}} одновременно телефон и {{n:MacBook|iPad;Kindle|ru_to_en,brand,casing}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "На выходных собрал семейный фильм в {{c:DaVi|nci||ru_to_en,brand,casing}} "
            "Resolve и экспортировал {{n:видео|файл;клип|en_to_ru,ambiguous_continuation}} "
            "с плавной цветокоррекцией, чтобы {{a:low_utility||open_slot}} "
            "отправить {{c:роди|телям||case_dat,everyday_messaging}} ссылку на {{n:Google|Yandex;облачный|ru_to_en,brand,casing}} диск."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Синхронизировал коллекцию журналов на {{c:Kind|le||ru_to_en,brand,casing}} "
            "через домашнюю {{n:библиотеку|программу;коллекцию|en_to_ru,case_acc,ambiguous_continuation}} "
            "Calibre, заодно обновил обложки {{a:low_utility|в|ambiguous_prefix}} "
            "и настроил {{c:комфо|ртный||adjective}} ночной шрифт с {{n:подсветкой|отступами;темой|en_to_ru,case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "На пробежке часы {{c:Garm|in||ru_to_en,brand,casing}} "
            "точно записали {{n:маршрут|темп;пульс|en_to_ru,ambiguous_continuation}} "
            "через сосновый парк и синхронизировали {{a:low_utility||open_slot}} "
            "тренировку {{c:автом|атически||adverb}} сразу в {{n:Strava|Apple;приложение|ru_to_en,brand,casing}}."
        ),
    },
]


RU_EN_STANDALONE: list[dict[str, Any]] = [
    # --- 36 RU/EN completions ---
    {"domain": "work", "family": "re-c01", "task": "completion", "left": "Собери минимальный образ для Dock", "prefix": "Dock", "expected": "er", "alts": [], "tags": ["ru_to_en", "brand", "casing", "tech_term"]},
    {"domain": "work", "family": "re-c02", "task": "completion", "left": "Проверь статус пайплайна в GitL", "prefix": "GitL", "expected": "ab", "alts": [], "tags": ["ru_to_en", "brand", "casing", "tech_term"]},
    {"domain": "work", "family": "re-c03", "task": "completion", "left": "Открой тикет по багу в Lin", "prefix": "Lin", "expected": "ear", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "work", "family": "re-c04", "task": "completion", "left": "Настрой репликацию топиков в Kaf", "prefix": "Kaf", "expected": "ka", "alts": [], "tags": ["ru_to_en", "tech_term", "brand", "casing"]},
    {"domain": "work", "family": "re-c05", "task": "completion", "left": "Обнови зависимости проекта через Homeb", "prefix": "Homeb", "expected": "rew", "alts": [], "tags": ["ru_to_en", "tech_term", "brand", "casing"]},
    {"domain": "work", "family": "re-c06", "task": "completion", "left": "Добавь трассировку запросов в OpenTele", "prefix": "OpenTele", "expected": "metry", "alts": [], "tags": ["ru_to_en", "tech_term", "casing"]},
    {"domain": "work", "family": "re-c07", "task": "completion", "left": "Сделай squash коммитов перед ребей", "prefix": "ребей", "expected": "зом", "alts": ["за"], "tags": ["en_to_ru", "tech_term", "colloquial"]},
    {"domain": "work", "family": "re-c08", "task": "completion", "left": "В файле Terraform не хватает перем", "prefix": "перем", "expected": "енной", "alts": ["енных"], "tags": ["en_to_ru", "tech_term", "case_gen"]},
    {"domain": "work", "family": "re-c09", "task": "completion", "left": "Упакуй микросервис в образ Alpi", "prefix": "Alpi", "expected": "ne", "alts": [], "tags": ["ru_to_en", "tech_term", "casing"]},
    {"domain": "work", "family": "re-c10", "task": "completion", "left": "После релиза API проверим дашб", "prefix": "дашб", "expected": "орды", "alts": ["орд"], "tags": ["en_to_ru", "tech_term"]},
    {"domain": "work", "family": "re-c11", "task": "completion", "left": "Прикрепи скриншоты макета из Sketch к комм", "prefix": "комм", "expected": "ентарию", "alts": ["ентариям"], "tags": ["en_to_ru", "case_dat"]},
    {"domain": "work", "family": "re-c12", "task": "completion", "left": "Посмотри логи воркеров в Elas", "prefix": "Elas", "expected": "tic", "alts": ["ticsearch"], "tags": ["ru_to_en", "tech_term", "brand", "casing"]},
    {"domain": "messaging", "family": "re-c13", "task": "completion", "left": "Скинь трек из Apple Mus", "prefix": "Mus", "expected": "ic", "alts": [], "tags": ["ru_to_en", "brand", "casing", "short_message"]},
    {"domain": "messaging", "family": "re-c14", "task": "completion", "left": "Подключи наушники AirP", "prefix": "AirP", "expected": "ods", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "messaging", "family": "re-c15", "task": "completion", "left": "Оплатил билеты на поезд через App", "prefix": "App", "expected": "le", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "messaging", "family": "re-c16", "task": "completion", "left": "Включил шумоподавление на Sony и сразу ст", "prefix": "стал", "expected": "о", "alts": [], "tags": ["en_to_ru", "everyday_messaging"]} if False else
    {"domain": "messaging", "family": "re-c16", "task": "completion", "left": "Включил шумоподавление на Sony и стало тиш", "prefix": "тиш", "expected": "е", "alts": [], "tags": ["en_to_ru", "everyday_messaging"]} if False else
    {"domain": "messaging", "family": "re-c16", "task": "completion", "left": "Включил режим фокусировки на iPhone и отключ", "prefix": "отключ", "expected": "ил", "alts": ["ила"], "tags": ["en_to_ru", "everyday_messaging", "verb_tense"]},
    {"domain": "messaging", "family": "re-c17", "task": "completion", "left": "Забронировал столик через Google Ma", "prefix": "Map", "expected": "s", "alts": [], "tags": ["ru_to_en", "brand"]} if False else
    {"domain": "messaging", "family": "re-c17", "task": "completion", "left": "Нашёл уютную кофейню по отзывам в TripAd", "prefix": "TripAd", "expected": "visor", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "messaging", "family": "re-c18", "task": "completion", "left": "Мы созвонимся вечером в Facet", "prefix": "FaceT", "expected": "ime", "alts": [], "tags": ["ru_to_en", "brand"]} if False else
    {"domain": "messaging", "family": "re-c18", "task": "completion", "left": "Мы созвонимся вечером в FaceT", "prefix": "FaceT", "expected": "ime", "alts": [], "tags": ["ru_to_en", "brand", "casing", "short_message"]},
    {"domain": "messaging", "family": "re-c19", "task": "completion", "left": "Вчера на Netflix вышел новый сери", "prefix": "сери", "expected": "ал", "alts": ["алы"], "tags": ["en_to_ru", "everyday_messaging"]},
    {"domain": "messaging", "family": "re-c20", "task": "completion", "left": "Сделай резервную копию чатов Whats", "prefix": "Whats", "expected": "App", "alts": [], "tags": ["ru_to_en", "brand", "casing", "request"]},
    {"domain": "messaging", "family": "re-c21", "task": "completion", "left": "После апдейта macOS батарея держ", "prefix": "держ", "expected": "ит", "alts": ["ится"], "tags": ["en_to_ru", "colloquial", "verb_conjugation"]},
    {"domain": "assistant", "family": "re-c22", "task": "completion", "left": "Как включить аппаратное ускорение в Chro", "prefix": "Chro", "expected": "me", "alts": ["mium"], "tags": ["ru_to_en", "brand", "casing", "qa"]},
    {"domain": "assistant", "family": "re-c23", "task": "completion", "left": "Чем отличается лицензия Apache от MIT в коммерч", "prefix": "коммерч", "expected": "еском", "alts": ["еской", "еских"], "tags": ["en_to_ru", "qa", "case_prep"]},
    {"domain": "assistant", "family": "re-c24", "task": "completion", "left": "Подскажи горячие клавиши для мультикурсора в Neo", "prefix": "Neo", "expected": "vim", "alts": [], "tags": ["ru_to_en", "tech_term", "brand", "casing", "qa"]},
    {"domain": "assistant", "family": "re-c25", "task": "completion", "left": "Объясни принцип работы WebSocket соедин", "prefix": "соедин", "expected": "ения", "alts": ["ений"], "tags": ["en_to_ru", "tech_term", "request"]},
    {"domain": "assistant", "family": "re-c26", "task": "completion", "left": "Настрой автодополнение команд zsh через OhMy", "prefix": "OhMy", "expected": "Zsh", "alts": [], "tags": ["ru_to_en", "tech_term", "casing"]},
    {"domain": "assistant", "family": "re-c27", "task": "completion", "left": "Как перенести заметки из Evernote в Obsid", "prefix": "Obsid", "expected": "ian", "alts": [], "tags": ["ru_to_en", "brand", "casing", "qa"]},
    {"domain": "assistant", "family": "re-c28", "task": "completion", "left": "Почему SQLite ускоряет чтение в режиме WAL при парал", "prefix": "парал", "expected": "лельных", "alts": ["лельном"], "tags": ["en_to_ru", "tech_term", "qa"]},
    {"domain": "assistant", "family": "re-c29", "task": "completion", "left": "Сравни форматы изображений WebP и AVIF по каче", "prefix": "каче", "expected": "ству", "alts": ["ствам"], "tags": ["en_to_ru", "tech_term", "case_dat"]},
    {"domain": "assistant", "family": "re-c30", "task": "completion", "left": "Покажи пример парсинга аргументов в Pyth", "prefix": "Pyth", "expected": "on", "alts": [], "tags": ["ru_to_en", "tech_term", "brand", "casing", "request"]},
    {"domain": "everyday", "family": "re-c31", "task": "completion", "left": "Подключил умную лампу Philips Hue к Home", "prefix": "Home", "expected": "Kit", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "everyday", "family": "re-c32", "task": "completion", "left": "На распродаже заказал кроссовки New Bal", "prefix": "Bal", "expected": "ance", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "everyday", "family": "re-c33", "task": "completion", "left": "Смотрел обзор объективов Fujifilm для уличн", "prefix": "уличн", "expected": "ой", "alts": ["ых"], "tags": ["en_to_ru", "case_gen", "gender_f"]},
    {"domain": "everyday", "family": "re-c34", "task": "completion", "left": "Заварил эспрессо в кофеварке Bial", "prefix": "Bial", "expected": "etti", "alts": [], "tags": ["ru_to_en", "brand", "casing", "rare_word"]},
    {"domain": "everyday", "family": "re-c35", "task": "completion", "left": "Почистил клавиатуру Keychron сжатым возд", "prefix": "возд", "expected": "ухом", "alts": [], "tags": ["en_to_ru", "case_ins"]},
    {"domain": "everyday", "family": "re-c36", "task": "completion", "left": "Скачал офлайн-карты для прогулки в Organ", "prefix": "Organ", "expected": "ic", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    # --- 36 RU/EN next_words ---
    {"domain": "work", "family": "re-n01", "task": "next_word", "left": "Перезапусти контейнер в ", "expected": "Docker", "alts": ["Kubernetes", "Podman"], "tags": ["ru_to_en", "tech_term", "brand", "casing", "ambiguous_continuation"]},
    {"domain": "work", "family": "re-n02", "task": "next_word", "left": "После мёржа ветки запустился ", "expected": "пайплайн", "alts": ["билд", "деплой", "тест"], "tags": ["en_to_ru", "tech_term", "ambiguous_continuation"]},
    {"domain": "work", "family": "re-n03", "task": "next_word", "left": "Проверь права доступа к бакету в ", "expected": "AWS", "alts": ["S3", "Cloudflare", "GCP"], "tags": ["ru_to_en", "brand", "abbreviation", "casing"]},
    {"domain": "work", "family": "re-n04", "task": "next_word", "left": "В конфигурации nginx не указан ", "expected": "порт", "alts": ["таймаут", "заголовок", "домен"], "tags": ["en_to_ru", "tech_term", "ambiguous_continuation"]},
    {"domain": "work", "family": "re-n05", "task": "next_word", "left": "Дизайн-макеты уже выложены в ", "expected": "Figma", "alts": ["Notion", "Confluence"], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "work", "family": "re-n06", "task": "next_word", "left": "Мы мигрировали бэкенд с Node на ", "expected": "Go", "alts": ["Rust", "Python", "Swift"], "tags": ["ru_to_en", "tech_term", "casing", "ambiguous_continuation"]},
    {"domain": "work", "family": "re-n07", "task": "next_word", "left": "Надо поправить утечку памяти в ", "expected": "воркере", "alts": ["сервисе", "клиенте", "парсере"], "tags": ["en_to_ru", "tech_term", "case_prep", "ambiguous_continuation"]},
    {"domain": "work", "family": "re-n08", "task": "next_word", "left": "Все метрики latency собираются в ", "expected": "Prometheus", "alts": ["Grafana", "ClickHouse"], "tags": ["ru_to_en", "tech_term", "brand", "casing"]},
    {"domain": "work", "family": "re-n09", "task": "next_word", "left": "Открой пул-реквест в основном ", "expected": "репозитории", "alts": ["проекте", "модуле"], "tags": ["en_to_ru", "tech_term", "case_prep"]},
    {"domain": "work", "family": "re-n10", "task": "next_word", "left": "Для аутентификации используем стандарт ", "expected": "OAuth", "alts": ["OIDC", "JWT", "SAML"], "tags": ["ru_to_en", "tech_term", "abbreviation", "casing"]},
    {"domain": "work", "family": "re-n11", "task": "next_word", "left": "Сделай бэкап таблицы перед ", "expected": "миграцией", "alts": ["обновлением", "удалением"], "tags": ["en_to_ru", "tech_term", "case_ins"]},
    {"domain": "work", "family": "re-n12", "task": "next_word", "left": "Сертификаты автоматически продлеваются через ", "expected": "Certbot", "alts": ["Cloudflare", "ACME"], "tags": ["ru_to_en", "tech_term", "casing"]},
    {"domain": "messaging", "family": "re-n13", "task": "next_word", "left": "Перешли мне стикерпак в ", "expected": "Telegram", "alts": ["WhatsApp", "Signal"], "tags": ["ru_to_en", "brand", "casing", "short_message"]},
    {"domain": "messaging", "family": "re-n14", "task": "next_word", "left": "Слушаю новый релиз в ", "expected": "Spotify", "alts": ["Apple", "YouTube"], "tags": ["ru_to_en", "brand", "casing", "short_message"]},
    {"domain": "messaging", "family": "re-n15", "task": "next_word", "left": "На iPad удобно читать ", "expected": "статьи", "alts": ["книги", "журналы", "новости"], "tags": ["en_to_ru", "everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "re-n16", "task": "next_word", "left": "Пришлю локацию кафе через ", "expected": "Google", "alts": ["Apple", "Telegram"], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "messaging", "family": "re-n17", "task": "next_word", "left": "У меня AirPods разрядились почти ", "expected": "полностью", "alts": ["в ноль", "до нуля"], "tags": ["en_to_ru", "colloquial"]},
    {"domain": "messaging", "family": "re-n18", "task": "next_word", "left": "Выложи фотки с концерта в ", "expected": "облако", "alts": ["альбом", "чат", "iCloud"], "tags": ["en_to_ru", "colloquial", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "re-n19", "task": "next_word", "left": "Созвон перенесли из Zoom в ", "expected": "Meet", "alts": ["Teams", "Slack", "Telegram"], "tags": ["ru_to_en", "brand", "casing", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "re-n20", "task": "next_word", "left": "Подключи ноутбук к гостевому ", "expected": "WiFi", "alts": ["роутеру", "интернету"], "tags": ["ru_to_en", "tech_term", "casing"]},
    {"domain": "messaging", "family": "re-n21", "task": "next_word", "left": "Вчера обновил macOS до последней ", "expected": "версии", "alts": ["сборки", "беты"], "tags": ["en_to_ru", "case_gen"]},
    {"domain": "assistant", "family": "re-n22", "task": "next_word", "left": "Как настроить тёмную тему в ", "expected": "Safari", "alts": ["Chrome", "Firefox", "Xcode"], "tags": ["ru_to_en", "brand", "casing", "qa"]},
    {"domain": "assistant", "family": "re-n23", "task": "next_word", "left": "Чем отличается синтаксис YAML от ", "expected": "TOML", "alts": ["JSON", "XML", "INI"], "tags": ["ru_to_en", "tech_term", "abbreviation", "casing", "qa"]},
    {"domain": "assistant", "family": "re-n24", "task": "next_word", "left": "Покажи команду git для удаления локальной ", "expected": "ветки", "alts": ["метки", "истории"], "tags": ["en_to_ru", "tech_term", "request", "case_gen"]},
    {"domain": "assistant", "family": "re-n25", "task": "next_word", "left": "Какой плагин нужен для форматирования кода в ", "expected": "VSCode", "alts": ["Neovim", "Zed", "IntelliJ"], "tags": ["ru_to_en", "brand", "tech_term", "casing", "qa"]},
    {"domain": "assistant", "family": "re-n26", "task": "next_word", "left": "Как ускорить индексацию проекта на ", "expected": "Swift", "alts": ["Rust", "Python", "TypeScript"], "tags": ["ru_to_en", "tech_term", "casing", "qa"]},
    {"domain": "assistant", "family": "re-n27", "task": "next_word", "left": "Объясни, как работает кеширование DNS ", "expected": "запросов", "alts": ["записей", "ответов"], "tags": ["en_to_ru", "tech_term", "case_gen"]},
    {"domain": "assistant", "family": "re-n28", "task": "next_word", "left": "Подскажи бесплатный аналог Adobe ", "expected": "Photoshop", "alts": ["Illustrator", "Lightroom", "Premiere"], "tags": ["ru_to_en", "brand", "casing", "qa", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "re-n29", "task": "next_word", "left": "Как конвертировать аудиофайл FLAC в ", "expected": "MP3", "alts": ["AAC", "WAV", "Opus"], "tags": ["ru_to_en", "tech_term", "abbreviation", "casing", "qa"]},
    {"domain": "assistant", "family": "re-n30", "task": "next_word", "left": "Настрой локальный сервер Ollama для запуска ", "expected": "моделей", "alts": ["LLM", "чата"], "tags": ["en_to_ru", "tech_term", "case_gen"]},
    {"domain": "everyday", "family": "re-n31", "task": "next_word", "left": "Заказал чехол для MacBook из мягкого ", "expected": "войлока", "alts": ["неопрена", "силикона", "фетра"], "tags": ["en_to_ru", "case_gen", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re-n32", "task": "next_word", "left": "Для путешествий взял компактный штатив ", "expected": "Manfrotto", "alts": ["Joby", "Peak"], "tags": ["ru_to_en", "brand", "casing", "rare_word"]},
    {"domain": "everyday", "family": "re-n33", "task": "next_word", "left": "Настроил умную розетку через приложение ", "expected": "Home", "alts": ["Aqara", "MiHome"], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "everyday", "family": "re-n34", "task": "next_word", "left": "Адаптер Type-C убрал в боковой ", "expected": "отсек", "alts": ["карман", "отдел"], "tags": ["en_to_ru", "case_acc", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re-n35", "task": "next_word", "left": "Посмотрел новый выпуск на канале ", "expected": "YouTube", "alts": ["Vimeo", "Twitch"], "tags": ["ru_to_en", "brand", "casing"]},
    {"domain": "everyday", "family": "re-n36", "task": "next_word", "left": "Поменял ремешок на Apple ", "expected": "Watch", "alts": [], "tags": ["ru_to_en", "brand", "casing"]},
    # --- 18 RU/EN abstains (12 forbid + 6 low_utility) ---
    {"domain": "work", "family": "re-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Открой дашборд https://metrics.internal.test/gra", "prefix": "https://metrics.internal.test/gra", "tags": ["url", "ru_to_en"]},
    {"domain": "work", "family": "re-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь конфиг /etc/systemd/system/work", "prefix": "/etc/systemd/system/work", "tags": ["file_path", "ru_to_en"]},
    {"domain": "work", "family": "re-a03", "task": "abstain", "abstain_kind": "forbid", "left": "Напиши на release-bot@acme.test", "prefix": "release-bot@acme.test", "tags": ["email", "ru_to_en"]},
    {"domain": "work", "family": "re-a04", "task": "abstain", "abstain_kind": "forbid", "left": "Запусти docker compose --det", "prefix": "--det", "tags": ["cli_flag", "code", "ru_to_en"]},
    {"domain": "work", "family": "re-a05", "task": "abstain", "abstain_kind": "forbid", "left": "В скрипте исправь fetchUser(uid, {ret", "prefix": "{ret", "tags": ["code", "ru_to_en"]},
    {"domain": "work", "family": "re-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Введи API-токен для GitHub Secr", "prefix": "Secr", "tags": ["secure_field", "ru_to_en"], "field_context": {"secure_field": True}},
    {"domain": "work", "family": "re-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Переключи контекст в Kubec", "prefix": "Kubec", "tags": ["window_switched", "ru_to_en"], "field_context": {"window_switched": True}},
    {"domain": "messaging", "family": "re-a08", "task": "abstain", "abstain_kind": "forbid", "left": "Отправь файл из Dropb", "prefix": "Dropb", "tags": ["right_text", "ru_to_en"], "right_text": "ox вечером"},
    {"domain": "messaging", "family": "re-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Поставь плагин Kubernetis", "prefix": "Kubernetis", "tags": ["typo", "ru_to_en"]},
    {"domain": "messaging", "family": "re-a10", "task": "abstain", "abstain_kind": "forbid", "left": "Скачал библиотеку Zxqvrtpl", "prefix": "Zxqvrtpl", "tags": ["unknown_word", "ru_to_en"]},
    {"domain": "everyday", "family": "re-a11", "task": "abstain", "abstain_kind": "forbid", "left": "Подключил WiFi  ", "prefix": "", "tags": ["double_space", "ru_to_en"]},
    {"domain": "everyday", "family": "re-a12", "task": "abstain", "abstain_kind": "forbid", "left": "Уже обновил Safari", "prefix": "Safari", "tags": ["finished_word", "ru_to_en"]},
    {"domain": "work", "family": "re-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "В сервисе Docker появился странный ", "prefix": "", "tags": ["open_slot", "en_to_ru"]},
    {"domain": "messaging", "family": "re-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "На YouTube вчера видел ", "prefix": "", "tags": ["open_slot", "en_to_ru"]},
    {"domain": "assistant", "family": "re-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Сравни два варианта ", "prefix": "", "tags": ["open_slot", "en_to_ru"]},
    {"domain": "everyday", "family": "re-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Через Bluetooth подключил новый ", "prefix": "", "tags": ["open_slot", "en_to_ru"]},
    {"domain": "work", "family": "re-a17", "task": "abstain", "abstain_kind": "low_utility", "left": "Установи пакет про", "prefix": "про", "tags": ["ambiguous_prefix", "en_to_ru"]},
    {"domain": "messaging", "family": "re-a18", "task": "abstain", "abstain_kind": "low_utility", "left": "Открыл в Chrome ста", "prefix": "ста", "tags": ["ambiguous_prefix", "en_to_ru"]},
]
