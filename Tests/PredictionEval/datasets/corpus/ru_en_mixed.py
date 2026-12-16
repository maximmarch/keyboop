"""RU/EN mixed corpus: 300 positions (150 dev, 75 calibration, 75 holdout).

Covers bidirectional RU->EN and EN->RU code-switching, CamelCase/ALLCAPS/lowercase casing,
brands, developer & Mac technical terms, and mixed boundary abstain cases.
"""

from __future__ import annotations
from typing import Any
from .common import build_bucket

# 18 dev passages * 5 steps (2c, 2nw, 1abs) = 90 positions
DEV_PASSAGES: list[dict[str, Any]] = [
    {"domain": "work", "text": "Запушил фикс в ветку, открой {{c:GitH|ub||ru_to_en,casing,brand}} и проверь {{n:diff|статус;сборку|ru_to_en,tech_term}}, там обновился {{a:low_utility||open_slot}}конфиг для {{c:Docker|file||ru_to_en,casing,tech_term}} и скрипт {{n:деплоя|запуска;сборки|en_to_ru,case_gen}}."},
    {"domain": "assistant", "text": "Объясни, как настроить {{c:WebSoc|ket||ru_to_en,casing,tech_term}} прокси через {{n:Nginx|Caddy;HAProxy|ru_to_en,casing,brand}} без обрыва {{a:low_utility|сое|ambiguous_prefix}}динения, и приведи пример {{c:конфи|гурации||en_to_ru,case_gen}} для {{n:macOS|Linux;сервера|ru_to_en,casing,brand}}."},
    {"domain": "work", "text": "В макете из {{c:Fig|ma||ru_to_en,casing,brand}} поменяли отступы для {{n:карточек|кнопок;заголовков|en_to_ru,case_gen}}, проверь {{a:forbid|https://figma.example.org/file/991|url}} и обнови {{c:Swift|UI||ru_to_en,casing,tech_term}} вёрстку до {{n:релиза|демо;пятницы|en_to_ru,case_gen}}."},
    {"domain": "messaging", "text": "Саша, напиши мне в {{c:Sla|ck||ru_to_en,casing,brand}}, когда завершится {{n:миграция|синхронизация;загрузка|en_to_ru,case_nom}} в {{a:low_utility||open_slot}}кластере, я перезапущу {{c:Postg|reSQL||ru_to_en,casing,brand}} и проверю {{n:логи|метрики;таблицы|en_to_ru,case_acc}}."},
    {"domain": "assistant", "text": "Напиши короткий запрос на {{c:TypeS|cript||ru_to_en,casing,tech_term}} для валидации {{n:JSON|схемы;данных|ru_to_en,casing,tech_term}}, чтобы {{a:low_utility|оши|ambiguous_prefix}}бки возвращались {{c:читае|мым||en_to_ru,case_ins}} списком на {{n:русском|экране|en_to_ru,case_prep}}."},
    {"domain": "work", "text": "После обновления {{c:Homeb|rew||ru_to_en,casing,brand}} перестал запускаться {{n:Python|локальный;скрипт|ru_to_en,casing,tech_term}}, видимо сбился {{a:forbid|/opt/homebrew/bin/|file_path}} путь, надо {{c:пересо|брать||en_to_ru,verb_aspect}} виртуальное {{n:окружение|ядро|en_to_ru,case_acc}}."},
    {"domain": "messaging", "text": "Привет! Залила заметки по {{c:сприн|ту||case_dat,tech_term}} в наш {{n:Notion|документ;чат|ru_to_en,casing,brand}}, глянь {{a:low_utility||open_slot}}таблицу приоритетов и {{c:доба|вь||en_to_ru,verb_conjugation}} свои оценки в {{n:Linear|Jira;трекер|ru_to_en,casing,brand}}."},
    {"domain": "everyday", "text": "На новый {{c:MacB|ook||ru_to_en,casing,brand}} нужно перенести {{n:закладки|фотографии;файлы|en_to_ru,case_acc}} из старого {{a:low_utility||open_slot}}профиля и включить {{c:iClo|ud||ru_to_en,casing,brand}} синхронизацию для {{n:заметок|документов;папок|en_to_ru,case_gen}}."},
    {"domain": "work", "text": "В дашборде {{c:Grafa|na||ru_to_en,casing,brand}} вырос график {{n:задержки|памяти;нагрузки|en_to_ru,case_gen}} на чтение, {{a:low_utility|про|ambiguous_prefix}}верим запросы в {{c:ClickH|ouse||ru_to_en,casing,brand}} и алерты в {{n:Sentry|Slack;почте|ru_to_en,casing,brand}}."},
    {"domain": "assistant", "text": "Сравни производительность {{c:FastA|PI||ru_to_en,casing,tech_term}} и стандартного {{n:Django|Flask|ru_to_en,casing,brand}} для микросервиса {{a:low_utility||open_slot}}обработки вебхуков, {{c:учиты|вая||en_to_ru,verb_aspect}} работу с {{n:Redis|кэшем;очередью|ru_to_en,casing,brand}}."},
    {"domain": "work", "text": "We migrated the billing {{c:serv|ice||tech_term}} to the new {{n:кластер|сервер|en_to_ru,case_acc}}, now check the {{a:forbid|metrics|finished_word}} and update {{c:описа|ние||en_to_ru,case_acc}} in our {{n:runbook|README;wiki|ru_to_en,tech_term}}."},
    {"domain": "messaging", "text": "Please ping me after the {{c:stand|up||tech_term}} so we can {{n:обсудить|проверить;уточнить|en_to_ru,verb_aspect}} релизные {{a:low_utility||open_slot}}флаги и закрыть {{c:тике|ты||en_to_ru,case_acc}} before {{n:Friday|lunch;evening|ru_to_en,proper_name}}."},
    {"domain": "assistant", "text": "Explain why {{c:URLSes|sion||casing,tech_term}} caches old {{n:заголовки|ответы;данные|en_to_ru,case_acc}} on redirect, and {{a:low_utility|sho|ambiguous_prefix}}w a minimal {{c:при|мер||en_to_ru,case_acc}} using {{n:ephemeral|default|ru_to_en,tech_term}} configuration."},
    {"domain": "everyday", "text": "Настроил семейный {{c:AirPl|ay||ru_to_en,casing,brand}} на колонке в {{n:гостиной|спальне;кухне|en_to_ru,case_prep}}, теперь {{a:low_utility||open_slot}}музыка с {{c:iPho|ne||ru_to_en,casing,brand}} переключается без {{n:задержки|проводов;паузы|en_to_ru,case_gen}}."},
    {"domain": "work", "text": "В пайплайне {{c:Terra|form||ru_to_en,casing,brand}} сломался стейт после {{n:обновления|переноса;правки|en_to_ru,case_gen}}, не {{a:low_utility|зап|ambiguous_prefix}}ускай apply пока не {{c:прове|рим||en_to_ru,verb_conjugation}} план в {{n:Cloudflare|AWS;консоли|ru_to_en,casing,brand}}."},
    {"domain": "assistant", "text": "Помоги оптимизировать обучение {{c:PyTor|ch||ru_to_en,casing,brand}} модели на {{n:Apple|встроенном|ru_to_en,casing,brand}} GPU, чтобы {{a:low_utility||open_slot}}ускорить расчёт {{c:батч|ей||en_to_ru,tech_term}} и снизить расход {{n:памяти|энергии|en_to_ru,case_gen}}."},
    {"domain": "messaging", "text": "Кирилл, скинь инвайт в {{c:Tele|gram||ru_to_en,casing,brand}} канал по {{n:фронтенду|проекту;дизайну|en_to_ru,case_dat}}, хочу {{a:forbid|почитать|finished_word}} обсуждение {{c:Playwr|ight||ru_to_en,casing,brand}} тестов для {{n:браузера|формы;авторизации|en_to_ru,case_gen}}."},
    {"domain": "everyday", "text": "Купил адаптер с {{c:Thunde|rbolt||ru_to_en,casing,brand}} на внешний {{n:монитор|диск;кабель|en_to_ru,case_acc}}, теперь {{a:low_utility||open_slot}}зарядка идёт по {{c:одно|му||en_to_ru,case_dat}} кабелю без лишнего {{n:хаба|блока;переходника|en_to_ru,case_gen}}."},
]

# 60 dev standalone (24c, 24nw, 12abs)
DEV_STANDALONE: list[dict[str, Any]] = [
    # 24 completion
    {"domain": "work", "family": "cc-apple", "doc": "m1", "task": "completion", "left": "Проверь права доступа в Keych", "prefix": "Keych", "expected": "ain", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-apple", "doc": "m2", "task": "completion", "left": "Служба запускается через LaunchA", "prefix": "LaunchA", "expected": "gents", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "cc-apple", "doc": "m3", "task": "completion", "left": "Окно рисуется на базе AppK", "prefix": "AppK", "expected": "it", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "cc-apple", "doc": "m4", "task": "completion", "left": "Локальное хранилище на CoreD", "prefix": "CoreD", "expected": "ata", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "cc-web", "doc": "m5", "task": "completion", "left": "Собери схему запроса для Graph", "prefix": "Graph", "expected": "QL", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "cc-web", "doc": "m6", "task": "completion", "left": "Как включить кэширование в Cloudfl", "prefix": "Cloudfl", "expected": "are", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "cc-web", "doc": "m7", "task": "completion", "left": "Напиши конфиг для Kubern", "prefix": "Kubern", "expected": "etes", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "cc-web", "doc": "m8", "task": "completion", "left": "Покажи пример метрик в Promet", "prefix": "Promet", "expected": "heus", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "en-ru-c", "doc": "m9", "task": "completion", "left": "The dashboard shows wrong метр", "prefix": "метр", "expected": "ики", "tags": ["en_to_ru", "tech_term", "number_pl"]},
    {"domain": "work", "family": "en-ru-c", "doc": "m10", "task": "completion", "left": "Please upload the final презе", "prefix": "презе", "expected": "нтацию", "tags": ["en_to_ru", "case_acc", "gender_f"]},
    {"domain": "messaging", "family": "en-ru-c", "doc": "m11", "task": "completion", "left": "Thanks, I will check докум", "prefix": "докум", "expected": "енты", "tags": ["en_to_ru", "number_pl", "case_acc"]},
    {"domain": "messaging", "family": "en-ru-c", "doc": "m12", "task": "completion", "left": "Can we move our созв", "prefix": "созв", "expected": "он", "tags": ["en_to_ru", "case_acc", "gender_m"]},
    {"domain": "everyday", "family": "brands-d", "doc": "m13", "task": "completion", "left": "Послушал новый плейлист в Spoti", "prefix": "Spoti", "expected": "fy", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "brands-d", "doc": "m14", "task": "completion", "left": "Отправил фотографии через AirDr", "prefix": "AirDr", "expected": "op", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "brands-d", "doc": "m15", "task": "completion", "left": "Зарядил наушники AirPo", "prefix": "AirPo", "expected": "ds", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "brands-d", "doc": "m16", "task": "completion", "left": "Открыл маршрут в Apple Maps на iPad", "prefix": "iPad", "expected": "OS", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "dev-c1", "doc": "m17", "task": "completion", "left": "Проверь логику ретраев в Proto", "prefix": "Proto", "expected": "buf", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "dev-c1", "doc": "m18", "task": "completion", "left": "Сделай дамп таблицы в SQLi", "prefix": "SQLi", "expected": "te", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "dev-c2", "doc": "m19", "task": "completion", "left": "Перепиши функцию на JavaS", "prefix": "JavaS", "expected": "cript", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "dev-c2", "doc": "m20", "task": "completion", "left": "Объясни разницу между OAu", "prefix": "OAu", "expected": "th", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "messaging", "family": "dev-c3", "doc": "m21", "task": "completion", "left": "Добавь меня в проект на GitL", "prefix": "GitL", "expected": "ab", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "dev-c3", "doc": "m22", "task": "completion", "left": "Мы перенесли доски из Trel", "prefix": "Trel", "expected": "lo", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "dev-c4", "doc": "m23", "task": "completion", "left": "Собери трейсы ошибок в DataD", "prefix": "DataD", "expected": "og", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "dev-c4", "doc": "m24", "task": "completion", "left": "Проверь совместимость с Open", "prefix": "Open", "expected": "AI", "tags": ["ru_to_en", "casing", "brand"]},
    # 24 next_word
    {"domain": "work", "family": "nw-sw1", "doc": "mn1", "task": "next_word", "left": "Перед мерджем прогони локальные ", "expected": "tests", "alts": ["тесты", "проверки"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nw-sw1", "doc": "mn2", "task": "next_word", "left": "Добавь переменные окружения в файл ", "expected": "env", "alts": ["конфига", "настроек"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nw-sw1", "doc": "mn3", "task": "next_word", "left": "Не забудь прописать новый ", "expected": "endpoint", "alts": ["маршрут", "адрес"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nw-sw1", "doc": "mn4", "task": "next_word", "left": "Сервер вернул неожиданный статус ", "expected": "timeout", "alts": ["ошибки", "ответа"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nw-sw2", "doc": "mn5", "task": "next_word", "left": "Покажи минимальный пример на ", "expected": "Swift", "alts": ["Python", "Rust"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "nw-sw2", "doc": "mn6", "task": "next_word", "left": "Как запустить локальный сервер ", "expected": "Docker", "alts": ["Nginx", "Redis"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "nw-sw2", "doc": "mn7", "task": "next_word", "left": "Сделай парсер заголовков ", "expected": "HTTP", "alts": ["HTML", "CSV"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "nw-sw2", "doc": "mn8", "task": "next_word", "left": "Проверь регулярное выражение в ", "expected": "Python", "alts": ["Swift", "JavaScript"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "nw-er1", "doc": "mn9", "task": "next_word", "left": "After updating the schema, run ", "expected": "миграцию", "alts": ["проверку", "скрипт"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "work", "family": "nw-er1", "doc": "mn10", "task": "next_word", "left": "Please attach the updated ", "expected": "таблицу", "alts": ["схему", "файл"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "messaging", "family": "nw-er1", "doc": "mn11", "task": "next_word", "left": "I sent the draft in ", "expected": "личку", "alts": ["чат", "почту"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "messaging", "family": "nw-er1", "doc": "mn12", "task": "next_word", "left": "Let us sync right after ", "expected": "обеда", "alts": ["встречи", "звонка"], "tags": ["en_to_ru", "case_gen"]},
    {"domain": "messaging", "family": "nw-chat1", "doc": "mn13", "task": "next_word", "left": "Скинь ссылку на презентацию в ", "expected": "Google", "alts": ["Notion", "Slack"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "nw-chat1", "doc": "mn14", "task": "next_word", "left": "Звонок перенесли из Meet в ", "expected": "Teams", "alts": ["Slack", "Telegram"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "nw-ev1", "doc": "mn15", "task": "next_word", "left": "Обновил систему до свежей ", "expected": "macOS", "alts": ["версии", "сборки"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "nw-ev1", "doc": "mn16", "task": "next_word", "left": "Сохранил билеты прямо в ", "expected": "Wallet", "alts": ["телефон", "папку"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "nw-tech2", "doc": "mn17", "task": "next_word", "left": "Для отладки включи подробный ", "expected": "debug", "alts": ["лог", "режим"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nw-tech2", "doc": "mn18", "task": "next_word", "left": "Нужно настроить автоматический ", "expected": "backup", "alts": ["запуск", "деплой"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nw-tech3", "doc": "mn19", "task": "next_word", "left": "Напиши Dockerfile с базовым образом ", "expected": "Alpine", "alts": ["Ubuntu", "Debian"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "nw-tech3", "doc": "mn20", "task": "next_word", "left": "Переведи этот макет из Sketch в ", "expected": "Figma", "alts": ["HTML", "CSS"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "nw-er2", "doc": "mn21", "task": "next_word", "left": "Great job on the latest ", "expected": "релиз", "alts": ["отчёт", "макет"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "messaging", "family": "nw-er2", "doc": "mn22", "task": "next_word", "left": "Could you share your ", "expected": "экран", "alts": ["экранчик", "заметки"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "everyday", "family": "nw-ev2", "doc": "mn23", "task": "next_word", "left": "Проверь подключение к домашнему ", "expected": "Wi-Fi", "alts": ["роутеру", "серверу"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "everyday", "family": "nw-ev2", "doc": "mn24", "task": "next_word", "left": "Включил режим экономии заряда на ", "expected": "iPhone", "alts": ["ноутбуке", "часах"], "tags": ["ru_to_en", "casing", "brand"]},
    # 12 abstain
    {"domain": "work", "family": "abs-m1", "doc": "am1", "task": "abstain", "abstain_kind": "forbid", "left": "Запусти команду git rebase --", "prefix": "--", "expected": None, "tags": ["cli_flag", "ru_to_en"]},
    {"domain": "work", "family": "abs-m2", "doc": "am2", "task": "abstain", "abstain_kind": "forbid", "left": "Открой репозиторий github.com/team/keyb", "prefix": "github.com/team/keyb", "expected": None, "tags": ["url", "ru_to_en"]},
    {"domain": "work", "family": "abs-m3", "doc": "am3", "task": "abstain", "abstain_kind": "forbid", "left": "Поправь импорт в Sources/Core/Netw", "prefix": "Sources/Core/Netw", "expected": None, "tags": ["file_path", "ru_to_en"]},
    {"domain": "messaging", "family": "abs-m4", "doc": "am4", "task": "abstain", "abstain_kind": "forbid", "left": "Сделай deplooy", "prefix": "deplooy", "expected": None, "tags": ["typo", "ru_to_en"]},
    {"domain": "messaging", "family": "abs-m5", "doc": "am5", "task": "abstain", "abstain_kind": "forbid", "left": "запушьPR", "prefix": "запушьPR", "expected": None, "tags": ["fused_word", "ru_to_en"]},
    {"domain": "work", "family": "abs-m6", "doc": "am6", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь Docker  ", "prefix": "", "expected": None, "tags": ["double_space", "ru_to_en"]},
    {"domain": "work", "family": "abs-m7", "doc": "am7", "task": "abstain", "abstain_kind": "forbid", "left": "Обнови токен для API", "prefix": "API", "expected": None, "field_context": {"secure_field": True}, "tags": ["secure_field", "ru_to_en"]},
    {"domain": "assistant", "family": "abs-m8", "doc": "am8", "task": "abstain", "abstain_kind": "forbid", "left": "Сравни Swift", "prefix": "Swift", "expected": None, "right_text": " и Kotlin для клиента", "tags": ["right_text", "ru_to_en"]},
    {"domain": "messaging", "family": "abs-m9", "doc": "am9", "task": "abstain", "abstain_kind": "low_utility", "left": "Надо установить новый ", "prefix": "", "expected": None, "tags": ["open_slot", "ru_to_en"]},
    {"domain": "work", "family": "abs-m10", "doc": "am10", "task": "abstain", "abstain_kind": "low_utility", "left": "Проверь модуль con", "prefix": "con", "expected": None, "tags": ["ambiguous_prefix", "ru_to_en"]},
    {"domain": "assistant", "family": "abs-m11", "doc": "am11", "task": "abstain", "abstain_kind": "low_utility", "left": "Настрой плагин для ", "prefix": "", "expected": None, "tags": ["open_slot", "ru_to_en"]},
    {"domain": "everyday", "family": "abs-m12", "doc": "am12", "task": "abstain", "abstain_kind": "low_utility", "left": "Открой вкладку pre", "prefix": "pre", "expected": None, "tags": ["ambiguous_prefix", "ru_to_en"]},
]

# 9 cal passages * 5 steps = 45 positions
CAL_PASSAGES: list[dict[str, Any]] = [
    {"domain": "work", "text": "В конфиге {{c:GitHub|Actions||ru_to_en,casing,brand}} обновили версию {{n:раннера|образа;сборки|en_to_ru,case_gen}}, ссылка {{a:forbid|https://ci.example.org/runs/412|url}} показывает, что {{c:прове|рки||en_to_ru,number_pl}} прошли без {{n:ошибок|падений;предупреждений|en_to_ru,case_gen}}."},
    {"domain": "assistant", "text": "Помоги переписать скрипт с {{c:PowerS|hell||ru_to_en,casing,tech_term}} на чистый {{n:Python|Swift;Go|ru_to_en,casing,tech_term}}, чтобы {{a:low_utility|кор|ambiguous_prefix}}ректно обрабатывать пути с {{c:пробе|лами||en_to_ru,case_ins}} под {{n:macOS|Linux|ru_to_en,casing,brand}}."},
    {"domain": "messaging", "text": "Дима, залей свежую сборку в {{c:TestFl|ight||ru_to_en,casing,brand}}, я проверю {{n:уведомления|экраны;кнопки|en_to_ru,case_acc}} на {{a:low_utility||open_slot}}телефоне и отпишусь в {{c:кана|ле||en_to_ru,case_prep}} до {{n:вечера|обеда|en_to_ru,case_gen}}."},
    {"domain": "work", "text": "We enabled strict {{c:lint|ing||tech_term}} rules for the {{n:клиента|модуля;сервера|en_to_ru,case_gen}}, please {{a:forbid|rebase|finished_word}} your branch and {{c:переза|пусти||en_to_ru,verb_conjugation}} интеграционные {{n:checks|тесты|ru_to_en,tech_term}}."},
    {"domain": "everyday", "text": "Подключил внешний {{c:Thunder|bolt||ru_to_en,casing,brand}} диск для архива {{n:фотографий|видео;фильмов|en_to_ru,case_gen}}, настроил {{a:low_utility||open_slot}}резервную копию через {{c:TimeM|achine||ru_to_en,casing,brand}} раз в {{n:неделю|день;месяц|en_to_ru,case_acc}}."},
    {"domain": "assistant", "text": "Объясни, почему {{c:Safa|ri||ru_to_en,casing,brand}} блокирует сторонние {{n:cookies|скрипты;запросы|ru_to_en,tech_term}} во фрейме, и {{a:low_utility|как|ambiguous_prefix}} настроить заголовок {{c:SameS|ite||ru_to_en,casing,tech_term}} на стороне {{n:бэкенда|сервера|en_to_ru,case_gen}}."},
    {"domain": "work", "text": "Команда аналитики перенесла {{c:витри|ны||case_acc,number_pl}} в {{n:BigQuery|ClickHouse;Snowflake|ru_to_en,casing,brand}}, теперь {{a:low_utility||open_slot}}выгрузка в {{c:Look|er||ru_to_en,casing,brand}} занимает две {{n:минуты|секунды|en_to_ru,case_gen}}."},
    {"domain": "messaging", "text": "Can you drop the {{c:desi|gn||tech_term}} tokens into {{n:общую|нашу|en_to_ru,case_acc}} папку? Я {{a:low_utility||open_slot}}сразу обновлю палитру в {{c:Storyb|ook||ru_to_en,casing,brand}} перед {{n:демо|ревью;релизом|en_to_ru,case_ins}}."},
    {"domain": "everyday", "text": "В приложении {{c:Spot|ify||ru_to_en,casing,brand}} скачал пару {{n:подкастов|альбомов;плейлистов|en_to_ru,case_gen}} в офлайн, чтобы {{a:low_utility|слу|ambiguous_prefix}}шать их в {{c:само|лёте||en_to_ru,yo,case_prep}} без {{n:интернета|роуминга|en_to_ru,case_gen}}."},
]

# 30 cal standalone (12c, 12nw, 6abs)
CAL_STANDALONE: list[dict[str, Any]] = [
    {"domain": "work", "family": "cc-cal1", "doc": "mc1", "task": "completion", "left": "Проверь статус воркеров в Cele", "prefix": "Cele", "expected": "ry", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-cal1", "doc": "mc2", "task": "completion", "left": "Настроили очереди сообщений в Rabb", "prefix": "Rabb", "expected": "itMQ", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "cc-cal2", "doc": "mc3", "task": "completion", "left": "Как сделать миграцию в Alemb", "prefix": "Alemb", "expected": "ic", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "cc-cal2", "doc": "mc4", "task": "completion", "left": "Покажи пример парсинга в Pydan", "prefix": "Pydan", "expected": "tic", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "er-cal1", "doc": "mc5", "task": "completion", "left": "Before release, check local настро", "prefix": "настро", "expected": "йки", "tags": ["en_to_ru", "number_pl", "case_acc"]},
    {"domain": "messaging", "family": "er-cal1", "doc": "mc6", "task": "completion", "left": "I left two comments in зада", "prefix": "зада", "expected": "че", "tags": ["en_to_ru", "case_prep", "gender_f"]},
    {"domain": "everyday", "family": "br-cal1", "doc": "mc7", "task": "completion", "left": "Настроил синхронизацию заметок в Obsid", "prefix": "Obsid", "expected": "ian", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "br-cal1", "doc": "mc8", "task": "completion", "left": "Перенёс пароли из браузера в Bitwa", "prefix": "Bitwa", "expected": "rden", "tags": ["ru_to_en", "casing", "brand", "yo"]},
    {"domain": "work", "family": "cc-cal3", "doc": "mc9", "task": "completion", "left": "Профилируем утечку памяти в Instr", "prefix": "Instr", "expected": "uments", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "cc-cal3", "doc": "mc10", "task": "completion", "left": "Сделай сборку контейнера через Podm", "prefix": "Podm", "expected": "an", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "cc-cal4", "doc": "mc11", "task": "completion", "left": "Открыл доску со схемой в FigJ", "prefix": "FigJ", "expected": "am", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-cal4", "doc": "mc12", "task": "completion", "left": "Подняли тестовый кластер в Elasti", "prefix": "Elasti", "expected": "csearch", "tags": ["ru_to_en", "casing", "brand"]},
    # 12 next_word
    {"domain": "work", "family": "nwc-1", "doc": "mnc1", "task": "next_word", "left": "Посмотри свежие коммиты в ветке ", "expected": "main", "alts": ["develop", "release"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nwc-1", "doc": "mnc2", "task": "next_word", "left": "Добавь валидацию входящего ", "expected": "payload", "alts": ["запроса", "файла"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nwc-2", "doc": "mnc3", "task": "next_word", "left": "Объясни, как работает сборщик мусора в ", "expected": "Java", "alts": ["Go", "Python"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "nwc-2", "doc": "mnc4", "task": "next_word", "left": "Настрой автоматический деплой на ", "expected": "Vercel", "alts": ["Netlify", "сервер"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "nwc-3", "doc": "mnc5", "task": "next_word", "left": "Please verify the billing ", "expected": "отчёт", "alts": ["счёт", "файл"], "tags": ["en_to_ru", "yo", "case_acc"]},
    {"domain": "messaging", "family": "nwc-3", "doc": "mnc6", "task": "next_word", "left": "Send me the updated ", "expected": "ссылку", "alts": ["версию", "таблицу"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "everyday", "family": "nwc-4", "doc": "mnc7", "task": "next_word", "left": "Подключил беспроводную мышь по ", "expected": "Bluetooth", "alts": ["кабелю", "адаптеру"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "nwc-4", "doc": "mnc8", "task": "next_word", "left": "Загрузил книги в формате ", "expected": "EPUB", "alts": ["PDF", "FB2"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "messaging", "family": "nwc-5", "doc": "mnc9", "task": "next_word", "left": "Запиши короткий скринкаст в ", "expected": "Loom", "alts": ["QuickTime", "чат"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "nwc-5", "doc": "mnc10", "task": "next_word", "left": "Сделай откат до стабильного ", "expected": "commit", "alts": ["релиза", "тега"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nwc-6", "doc": "mnc11", "task": "next_word", "left": "Сгенерируй тестовую схему для ", "expected": "OpenAPI", "alts": ["GraphQL", "SQL"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "messaging", "family": "nwc-6", "doc": "mnc12", "task": "next_word", "left": "Let me double-check the ", "expected": "сроки", "alts": ["даты", "детали"], "tags": ["en_to_ru", "number_pl"]},
    # 6 abstain
    {"domain": "work", "family": "absc-1", "doc": "amc1", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь docker compose --", "prefix": "--", "expected": None, "tags": ["cli_flag", "ru_to_en"]},
    {"domain": "work", "family": "absc-2", "doc": "amc2", "task": "abstain", "abstain_kind": "forbid", "left": "Загляни в Tests/Unit/Parse", "prefix": "Tests/Unit/Parse", "expected": None, "tags": ["file_path", "ru_to_en"]},
    {"domain": "messaging", "family": "absc-3", "doc": "amc3", "task": "abstain", "abstain_kind": "forbid", "left": "Сделай коммит пожалуста", "prefix": "пожалуста", "expected": None, "tags": ["typo", "ru_to_en"]},
    {"domain": "messaging", "family": "absc-4", "doc": "amc4", "task": "abstain", "abstain_kind": "forbid", "left": "откройJira", "prefix": "откройJira", "expected": None, "tags": ["fused_word", "ru_to_en"]},
    {"domain": "work", "family": "absc-5", "doc": "amc5", "task": "abstain", "abstain_kind": "low_utility", "left": "Подключи интеграцию с ", "prefix": "", "expected": None, "tags": ["open_slot", "ru_to_en"]},
    {"domain": "assistant", "family": "absc-6", "doc": "amc6", "task": "abstain", "abstain_kind": "low_utility", "left": "Опиши паттерн sub", "prefix": "sub", "expected": None, "tags": ["ambiguous_prefix", "ru_to_en"]},
]

# 9 holdout passages * 5 steps = 45 positions
HOLDOUT_PASSAGES: list[dict[str, Any]] = [
    {"domain": "work", "text": "В ветке релиза обновили {{c:packa|ge||ru_to_en,tech_term}} зависимости, отчёт {{a:forbid|https://builds.example.net/v8/log|url}} показывает рост {{n:скорости|памяти;времени|en_to_ru,case_gen}} сборки на {{c:двад|цать||en_to_ru,case_acc}} процентов под {{n:macOS|ARM|ru_to_en,casing,brand}}."},
    {"domain": "assistant", "text": "Подскажи, как в {{c:Postgr|es||ru_to_en,casing,brand}} ускорить поиск по {{n:JSONB|текстовым;индексам|ru_to_en,casing,tech_term}} полям, если {{a:low_utility|таб|ambiguous_prefix}}лица содержит десять {{c:милли|онов||en_to_ru,case_gen}} строк без {{n:шардирования|партиций|en_to_ru,case_gen}}."},
    {"domain": "messaging", "text": "Лена, переслал тебе прототип из {{c:Fram|er||ru_to_en,casing,brand}} в рабочий {{n:чат|канал;Slack|en_to_ru,case_acc}}, посмотри {{a:low_utility||open_slot}}анимацию карточки и {{c:напи|ши||en_to_ru,verb_conjugation}}, если нужны {{n:правки|изменения;комментарии|en_to_ru,case_nom}}."},
    {"domain": "work", "text": "We rolled out the {{c:cach|ing||tech_term}} update to all {{n:узлам|серверам;регионам|en_to_ru,case_dat}}, latency {{a:forbid|dropped|finished_word}} immediately, осталось {{c:прове|рить||en_to_ru,verb_aspect}} график в {{n:Datadog|Grafana|ru_to_en,casing,brand}}."},
    {"domain": "everyday", "text": "Подключил умную розетку к {{c:HomeK|it||ru_to_en,casing,brand}} в спальне, {{n:теперь|вечером|en_to_ru,adverb}} обогреватель {{a:low_utility||open_slot}}выключается сам по {{c:расписа|нию||en_to_ru,case_dat}} через {{n:iPad|iPhone;приложение|ru_to_en,casing,brand}}."},
    {"domain": "assistant", "text": "Объясни разницу между {{c:asyn|chronous||ru_to_en,tech_term}} генераторами и {{n:потоками|очередями|en_to_ru,case_ins}} в современном {{a:low_utility|яд|ambiguous_prefix}}ре языка, и {{c:пока|жи||en_to_ru,verb_conjugation}} обработку отмены {{n:Task|задачи|ru_to_en,casing,tech_term}}."},
    {"domain": "work", "text": "После переезда почты на {{c:Worksp|ace||ru_to_en,casing,brand}} надо обновить {{n:записи|настройки;ключи|en_to_ru,case_acc}} домена, {{a:low_utility||open_slot}}проверить доставку писем и {{c:вклю|чить||en_to_ru,verb_aspect}} защиту {{n:DMARC|DKIM;SPF|ru_to_en,casing,tech_term}}."},
    {"domain": "messaging", "text": "Could you ping the {{c:backe|nd||tech_term}} team about {{n:доступе|ошибке;токене|en_to_ru,case_prep}}? У меня {{a:low_utility||open_slot}}падает авторизация на {{c:стейдж|инге||en_to_ru,tech_term}} после {{n:логина|обновления;перезапуска|en_to_ru,case_gen}}."},
    {"domain": "everyday", "text": "Заменил старый роутер на {{c:Mikro|Tik||ru_to_en,casing,brand}}, скорость по {{n:кабелю|сети;Wi-Fi|en_to_ru,case_dat}} выросла вдвое, {{a:low_utility|ост|ambiguous_prefix}}алось настроить гостевую {{c:подсе|ть||en_to_ru,case_acc}} для умного {{n:телевизора|дома;принтера|en_to_ru,case_gen}}."},
]

# 30 holdout standalone (12c, 12nw, 6abs)
HOLDOUT_STANDALONE: list[dict[str, Any]] = [
    {"domain": "work", "family": "cc-h1", "doc": "mh1", "task": "completion", "left": "Перенесли трассировку запросов в Jaeg", "prefix": "Jaeg", "expected": "er", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-h1", "doc": "mh2", "task": "completion", "left": "Собрали события пользователей через Kaf", "prefix": "Kaf", "expected": "ka", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "cc-h2", "doc": "mh3", "task": "completion", "left": "Напиши тест для эндпоинта на Pyte", "prefix": "Pyte", "expected": "st", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "cc-h2", "doc": "mh4", "task": "completion", "left": "Как ускорить сборку бандла в Webp", "prefix": "Webp", "expected": "ack", "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "work", "family": "er-h1", "doc": "mh5", "task": "completion", "left": "We need to finalize the специ", "prefix": "специ", "expected": "фикацию", "tags": ["en_to_ru", "case_acc", "gender_f"]},
    {"domain": "messaging", "family": "er-h1", "doc": "mh6", "task": "completion", "left": "Just updated the shared табли", "prefix": "табли", "expected": "цу", "tags": ["en_to_ru", "case_acc", "gender_f"]},
    {"domain": "everyday", "family": "br-h1", "doc": "mh7", "task": "completion", "left": "Сохранил маршруты трекинга в Komo", "prefix": "Komo", "expected": "ot", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "everyday", "family": "br-h1", "doc": "mh8", "task": "completion", "left": "Отредактировал фотографии в Lightr", "prefix": "Lightr", "expected": "oom", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-h3", "doc": "mh9", "task": "completion", "left": "Запустили репликацию базы в Mongo", "prefix": "Mongo", "expected": "DB", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "assistant", "family": "cc-h3", "doc": "mh10", "task": "completion", "left": "Настрой автоматический форматтер Prett", "prefix": "Prett", "expected": "ier", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "cc-h4", "doc": "mh11", "task": "completion", "left": "Выложил презентацию в Confl", "prefix": "Confl", "expected": "uence", "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "cc-h4", "doc": "mh12", "task": "completion", "left": "Проверь сертификаты в Certb", "prefix": "Certb", "expected": "ot", "tags": ["ru_to_en", "casing", "tech_term"]},
    # 12 next_word
    {"domain": "work", "family": "nwh-1", "doc": "mnh1", "task": "next_word", "left": "Перед деплоем проверь статус ", "expected": "pipeline", "alts": ["сборки", "тестов"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "work", "family": "nwh-1", "doc": "mnh2", "task": "next_word", "left": "Нужно перегенерировать секретный ", "expected": "token", "alts": ["ключ", "пароль"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nwh-2", "doc": "mnh3", "task": "next_word", "left": "Сравни работу потоков в ", "expected": "Rust", "alts": ["Swift", "Go"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "assistant", "family": "nwh-2", "doc": "mnh4", "task": "next_word", "left": "Напиши простой конфиг прокси для ", "expected": "Caddy", "alts": ["Nginx", "Traefik"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "nwh-3", "doc": "mnh5", "task": "next_word", "left": "Please review the security ", "expected": "отчёт", "alts": ["аудит", "список"], "tags": ["en_to_ru", "yo", "case_acc"]},
    {"domain": "messaging", "family": "nwh-3", "doc": "mnh6", "task": "next_word", "left": "I dropped the screenshots in ", "expected": "тред", "alts": ["чат", "папку"], "tags": ["en_to_ru", "case_acc"]},
    {"domain": "everyday", "family": "nwh-4", "doc": "mnh7", "task": "next_word", "left": "Перенёс электронные книги на ", "expected": "Kindle", "alts": ["планшет", "телефон"], "tags": ["ru_to_en", "casing", "brand", "yo"]},
    {"domain": "everyday", "family": "nwh-4", "doc": "mnh8", "task": "next_word", "left": "Смонтировал короткий ролик в ", "expected": "Final", "alts": ["iMovie", "редакторе"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "messaging", "family": "nwh-5", "doc": "mnh9", "task": "next_word", "left": "Добавь комментарий прямо в ", "expected": "Figma", "alts": ["документ", "задачу"], "tags": ["ru_to_en", "casing", "brand"]},
    {"domain": "work", "family": "nwh-5", "doc": "mnh10", "task": "next_word", "left": "Прикрепил дамп падения и ", "expected": "stacktrace", "alts": ["логи", "отчёт"], "tags": ["ru_to_en", "tech_term"]},
    {"domain": "assistant", "family": "nwh-6", "doc": "mnh11", "task": "next_word", "left": "Создай таблицу миграций в ", "expected": "SQL", "alts": ["Postgres", "SQLite"], "tags": ["ru_to_en", "casing", "tech_term"]},
    {"domain": "messaging", "family": "nwh-6", "doc": "mnh12", "task": "next_word", "left": "Don't forget to check ", "expected": "почту", "alts": ["календарь", "статус"], "tags": ["en_to_ru", "case_acc"]},
    # 6 abstain
    {"domain": "work", "family": "absh-1", "doc": "amh1", "task": "abstain", "abstain_kind": "forbid", "left": "Выполни swift test --", "prefix": "--", "expected": None, "tags": ["cli_flag", "ru_to_en"]},
    {"domain": "work", "family": "absh-2", "doc": "amh2", "task": "abstain", "abstain_kind": "forbid", "left": "Открой конфиг /etc/nginx/sites-", "prefix": "/etc/nginx/sites-", "expected": None, "tags": ["file_path", "ru_to_en"]},
    {"domain": "messaging", "family": "absh-3", "doc": "amh3", "task": "abstain", "abstain_kind": "forbid", "left": "Проверь конфигуратция", "prefix": "конфигуратция", "expected": None, "tags": ["typo", "ru_to_en"]},
    {"domain": "messaging", "family": "absh-4", "doc": "amh4", "task": "abstain", "abstain_kind": "forbid", "left": "Создай PR  ", "prefix": "", "expected": None, "tags": ["double_space", "ru_to_en"]},
    {"domain": "work", "family": "absh-5", "doc": "amh5", "task": "abstain", "abstain_kind": "low_utility", "left": "Добавь новую библиотеку ", "prefix": "", "expected": None, "tags": ["open_slot", "ru_to_en"]},
    {"domain": "assistant", "family": "absh-6", "doc": "amh6", "task": "abstain", "abstain_kind": "low_utility", "left": "Объясни ошибку int", "prefix": "int", "expected": None, "tags": ["ambiguous_prefix", "ru_to_en"]},
]


def build() -> dict[str, tuple[list[dict[str, Any]], list[dict[str, Any]]]]:
    return {
        "dev": build_bucket(
            prefix_code="ruen",
            split="dev",
            language="ru_en",
            default_domain="work",
            passage_specs=DEV_PASSAGES,
            standalone_specs=DEV_STANDALONE,
        ),
        "calibration": build_bucket(
            prefix_code="ruen",
            split="calibration",
            language="ru_en",
            default_domain="work",
            passage_specs=CAL_PASSAGES,
            standalone_specs=CAL_STANDALONE,
        ),
        "holdout": build_bucket(
            prefix_code="ruen",
            split="holdout",
            language="ru_en",
            default_domain="work",
            passage_specs=HOLDOUT_PASSAGES,
            standalone_specs=HOLDOUT_STANDALONE,
        ),
    }
