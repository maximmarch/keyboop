"""Freshly authored Russian messaging corpus for Keyboop v3 sealed holdout (180 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


RU_MESSAGING_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "messaging",
        "text": (
            "Слушай, я уже {{c:подхо|жу||verb_conjugation,everyday_messaging,colloquial}} к южному "
            "выходу из {{n:метро|вокзала;парка|case_gen,ambiguous_continuation}}, "
            "так что минут через пять буду возле {{a:low_utility||open_slot}} "
            "той самой {{c:кофе|йни||case_gen,gender_f}} с зелёной {{n:вывеской|дверью;витриной|yo,case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Прости, что так поздно {{c:отвеч|аю||verb_conjugation,everyday_messaging}} на твоё "
            "голосовое {{n:сообщение|письмо|yo,case_acc,gender_n}}, "
            "просто весь вечер разбирал чемоданы {{a:low_utility||open_slot}} "
            "после долгого {{c:перел|ёта||yo,case_gen}} из {{n:Еревана|Тбилиси;Казани|proper_name,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Не забудь захватить тёплый {{c:терм|ос||everyday_messaging,case_acc,gender_m}} с чаем "
            "и запасные {{n:носки|перчатки;варежки|number_pl,ambiguous_continuation}}, "
            "потому что на смотровой площадке {{a:low_utility|сег|ambiguous_prefix}} "
            "сегодня дует {{c:прони|зывающий||adjective,long_sentence}} северный {{n:ветер|сквозняк|case_nom,gender_m}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Мы вчера с ребятами {{c:ходи|ли||verb_tense,colloquial}} на выставку "
            "современной {{n:керамики|живописи;графики|case_gen,gender_f,ambiguous_continuation}}, "
            "и там продавали чудесные {{a:low_utility||open_slot}} "
            "кружки {{c:ручн|ой||case_gen,adjective}} работы из светлой {{n:глины|эмали;порцелана|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Ты сможешь заехать за {{c:посыл|кой||request,case_ins,gender_f}} в пункт выдачи "
            "до закрытия {{n:магазина|отделения;склада|case_gen,ambiguous_continuation}}, "
            "а то у меня встреча {{a:low_utility||open_slot}} "
            "затянулась {{c:поч|ти||adverb,colloquial}} до девяти {{n:вечера|часов|case_gen,collocation}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Кстати, в субботу обещают {{c:солне|чную||adjective,case_acc,gender_f}} погоду "
            "без единого {{n:облака|дождя;облачка|case_gen,ambiguous_continuation}}, "
            "давай возьмём велосипеды и {{a:low_utility|про|ambiguous_prefix}} "
            "прокатимся {{c:вдо|ль||preposition,colloquial}} всей новой {{n:набережной|дорожки;аллеи|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Огромная просьба: не {{c:покуп|ай||request,verb_aspect}} ничего сладкого к чаю, "
            "я уже испёк {{n:пирог|кекс;шарлотку|yo,case_acc,ambiguous_continuation}} "
            "со свежей малиной и {{a:low_utility||open_slot}} "
            "взбил {{c:слив|очный||adjective,case_acc}} крем с {{n:ванилью|корицей;мятой|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Если освободишься пораньше, {{c:загля|ни||colloquial,verb_aspect}} к нам на огонёк, "
            "мы как раз достали {{n:настолку|карты;шахматы|colloquial,ambiguous_continuation}} "
            "и заказали пару горячих {{a:low_utility||open_slot}} "
            "хачапури {{c:пря|мо||adverb,colloquial}} из соседней {{n:пекарни|грузинской;кафешки|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Скажи, пожалуйста, у тебя {{c:сохра|нился||qa,verb_tense}} контакт того "
            "толкового {{n:мастера|сантехника;электрика|case_gen,ambiguous_continuation}}, "
            "который весной чинил тебе {{a:low_utility||open_slot}} "
            "посудомоечную {{c:маши|ну||case_acc,gender_f}} на старой {{n:квартире|кухне;даче|case_prep,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Только что вышел из {{c:киноте|атра||case_gen,everyday_messaging}}, фильм оказался "
            "гораздо {{n:глубже|интереснее;спокойнее|ambiguous_continuation}}, чем казалось по трейлеру, "
            "особенно впечатлила {{a:low_utility|игр|ambiguous_prefix}} "
            "операторская {{c:рабо|та||case_nom,gender_f}} и тихая {{n:музыка|озвучка;концовка|case_nom,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Представляешь, наш рыжий кот {{c:научи|лся||colloquial,verb_tense}} сам открывать "
            "дверцу {{n:шкафа|кладовки;балкона|case_gen,ambiguous_continuation}} лапой "
            "и теперь прячется там {{a:low_utility||open_slot}} "
            "всякий раз, когда слышит {{c:пылес|ос||case_acc,gender_m}} в соседней {{n:комнате|спальне;прихожей|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Напомни, во сколько завтра {{c:отпра|вляется||qa,verb_conjugation}} электричка "
            "до Светлогорска, чтобы я {{n:успел|смог;успела|verb_aspect,ambiguous_continuation}} "
            "заскочить в аптеку {{a:low_utility||open_slot}} "
            "и купить {{c:пласт|ырь||case_acc,gender_m}} перед нашей {{n:поездкой|прогулкой;встречей|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Я оставил ключи от {{c:почт|ового||case_gen,adjective}} ящика на верхней полке "
            "в прихожей рядом со {{n:связкой|стопкой;коробкой|case_ins,ambiguous_continuation}} "
            "старых квитанций, так что {{a:low_utility|спо|ambiguous_prefix}} "
            "можешь {{c:споко|йно||adverb}} забрать заказную {{n:открытку|газету;бандероль|case_acc,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Мы забронировали уютный столик у {{c:панор|амного||case_gen,adjective}} окна "
            "на семь часов {{n:вечера|ровно|case_gen,collocation}}, "
            "если вдруг опоздаешь минут {{a:low_utility||open_slot}} "
            "на десять, просто {{c:преду|преди||verb_aspect,request}} меня коротким {{n:сообщением|звонком|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Слушай, а ты уже {{c:перео|бул||colloquial,verb_tense}} машину на зимнюю "
            "резину, а то по {{n:ночам|утрам|case_dat,number_pl,ambiguous_continuation}} "
            "обещают первые заморозки {{a:low_utility||open_slot}} "
            "и скользкую {{c:кор|ку||case_acc,gender_f}} на загородных {{n:трассах|дорогах;мостах|case_prep,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Поздравляю тебя с успешной {{c:защи|той||case_ins,gender_f,everyday_messaging}} "
            "дипломного {{n:проекта|исследования;макета|case_gen,ambiguous_continuation}}! "
            "Ты столько сил вложил в эту {{a:low_utility||open_slot}} "
            "непростую {{c:рабо|ту||case_acc,gender_f}}, обязательно надо {{n:отметить|отпраздновать|verb_inf,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Забежал сегодня на фермерский {{c:рын|ок||case_acc,gender_m}} и взял "
            "два килограмма сладкой {{n:черешни|клубники;малины|case_gen,ambiguous_continuation}}, "
            "домашний творог и пучок {{a:low_utility|све|ambiguous_prefix}} "
            "ароматного {{c:базил|ика||case_gen,rare_word}} для вечернего {{n:салата|соуса;ужина|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "У меня телефон почти разрядился, {{c:оста|лось||verb_tense,short_message}} "
            "всего шесть {{n:процентов|минут|case_gen,number_pl}}, "
            "поэтому если пропаду со связи, {{a:low_utility||open_slot}} "
            "не {{c:переж|ивай||verb_aspect,colloquial}} — напишу сразу из {{n:дома|отеля;кафе|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Пришли, пожалуйста, пару удачных {{c:сним|ков||request,case_gen,number_pl}} "
            "с нашего осеннего {{n:похода|пикника;выезда|case_gen,ambiguous_continuation}}, "
            "хочу распечатать один кадр {{a:low_utility||open_slot}} "
            "в деревянной {{c:рам|ке||case_prep,gender_f}} для родительской {{n:гостиной|полки;стены|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Давай завтра созвонимся после {{c:обе|да||case_gen,everyday_messaging}} "
            "и окончательно решим, какие {{n:билеты|места;даты|number_pl,ambiguous_continuation}} "
            "брать на майские праздники, пока {{a:low_utility|цен|ambiguous_prefix}} "
            "тарифы {{c:авиа|компании||case_gen,long_sentence}} ещё не успели {{n:вырасти|подскочить;подорожать|verb_inf,ambiguous_continuation}}."
        ),
    },
]


RU_MESSAGING_STANDALONE: list[dict[str, Any]] = [
    # --- 32 RU messaging completions ---
    {"domain": "messaging", "family": "rm-c01", "task": "completion", "left": "Напиши, когда добер", "prefix": "добер", "expected": "ёшься", "alts": ["ешься"], "tags": ["short_message", "yo", "verb_conjugation"]},
    {"domain": "messaging", "family": "rm-c02", "task": "completion", "left": "Я уже выхожу из подъез", "prefix": "подъез", "expected": "да", "alts": [], "tags": ["short_message", "case_gen"]},
    {"domain": "messaging", "family": "rm-c03", "task": "completion", "left": "Купи по дороге свеж", "prefix": "свеж", "expected": "его", "alts": ["ий", "их"], "tags": ["request", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-c04", "task": "completion", "left": "Мы сегодня идём на конц", "prefix": "конц", "expected": "ерт", "alts": [], "tags": ["everyday_messaging", "yo"]},
    {"domain": "messaging", "family": "rm-c05", "task": "completion", "left": "Забыл зонтик в прихо", "prefix": "прихо", "expected": "жей", "alts": [], "tags": ["short_message", "case_prep"]},
    {"domain": "messaging", "family": "rm-c06", "task": "completion", "left": "Позвони мне, как освоб", "prefix": "освоб", "expected": "одишься", "alts": [], "tags": ["request", "verb_conjugation"]},
    {"domain": "messaging", "family": "rm-c07", "task": "completion", "left": "Отличная идея, давай созв", "prefix": "созв", "expected": "онимся", "alts": [], "tags": ["colloquial", "short_message"]},
    {"domain": "messaging", "family": "rm-c08", "task": "completion", "left": "Ты уже попробовал новый дес", "prefix": "дес", "expected": "ерт", "alts": [], "tags": ["qa", "everyday_messaging"]},
    {"domain": "messaging", "family": "rm-c09", "task": "completion", "left": "Встречаемся у главного вхо", "prefix": "вхо", "expected": "да", "alts": [], "tags": ["short_message", "case_gen"]},
    {"domain": "messaging", "family": "rm-c10", "task": "completion", "left": "Передай огромный привет родит", "prefix": "родит", "expected": "елям", "alts": [], "tags": ["everyday_messaging", "case_dat", "number_pl"]},
    {"domain": "messaging", "family": "rm-c11", "task": "completion", "left": "Сегодня в городе жуткие проб", "prefix": "проб", "expected": "ки", "alts": [], "tags": ["colloquial", "number_pl"]},
    {"domain": "messaging", "family": "rm-c12", "task": "completion", "left": "Захвати, пожалуйста, зарядное устр", "prefix": "устр", "expected": "ойство", "alts": [], "tags": ["request", "gender_n"]},
    {"domain": "messaging", "family": "rm-c13", "task": "completion", "left": "Во сколько открывается спорт", "prefix": "спорт", "expected": "зал", "alts": ["клуб"], "tags": ["qa", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-c14", "task": "completion", "left": "Спасибо, что выручил с переез", "prefix": "переез", "expected": "дом", "alts": [], "tags": ["everyday_messaging", "case_ins"]},
    {"domain": "messaging", "family": "rm-c15", "task": "completion", "left": "Забыл купить открытку и конв", "prefix": "конв", "expected": "ерт", "alts": ["ерты"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-c16", "task": "completion", "left": "Скинь, пожалуйста, расписа", "prefix": "расписа", "expected": "ние", "alts": [], "tags": ["request", "gender_n"]},
    {"domain": "messaging", "family": "rm-c17", "task": "completion", "left": "У Алексея Фёдоровича сегодня юби", "prefix": "юби", "expected": "лей", "alts": [], "tags": ["proper_name", "yo"]},
    {"domain": "messaging", "family": "rm-c18", "task": "completion", "left": "Задержался на кассе в суперм", "prefix": "суперм", "expected": "аркете", "alts": [], "tags": ["everyday_messaging", "case_prep"]},
    {"domain": "messaging", "family": "rm-c19", "task": "completion", "left": "Погода чудесная, пойдём прогу", "prefix": "прогу", "expected": "ляемся", "alts": ["ляться"], "tags": ["colloquial", "yo"]},
    {"domain": "messaging", "family": "rm-c20", "task": "completion", "left": "Ты не видела мои солнцезащитные очк", "prefix": "очк", "expected": "и", "alts": [], "tags": ["qa"]} if False else
    {"domain": "messaging", "family": "rm-c20", "task": "completion", "left": "Ты не видела мой кожаный блок", "prefix": "блок", "expected": "нот", "alts": [], "tags": ["qa", "case_acc", "gender_m"]},
    {"domain": "messaging", "family": "rm-c21", "task": "completion", "left": "Надеюсь, простуда быстро прой", "prefix": "прой", "expected": "дёт", "alts": ["дет"], "tags": ["everyday_messaging", "yo"]},
    {"domain": "messaging", "family": "rm-c22", "task": "completion", "left": "На ужин приготовила овощную запек", "prefix": "запек", "expected": "анку", "alts": [], "tags": ["everyday_messaging", "case_acc", "gender_f"]},
    {"domain": "messaging", "family": "rm-c23", "task": "completion", "left": "Забронировал нам билеты на паром в Хель", "prefix": "Хель", "expected": "синки", "alts": [], "tags": ["proper_name"]},
    {"domain": "messaging", "family": "rm-c24", "task": "completion", "left": "Опаздываю минут на пятнад", "prefix": "пятнад", "expected": "цать", "alts": [], "tags": ["short_message", "colloquial"]},
    {"domain": "messaging", "family": "rm-c25", "task": "completion", "left": "Можешь присмотреть за котом на выход", "prefix": "выход", "expected": "ных", "alts": ["ные"], "tags": ["request", "qa", "case_prep"]},
    {"domain": "messaging", "family": "rm-c26", "task": "completion", "left": "Заказал доставку продуктов из фермерск", "prefix": "фермерск", "expected": "ой", "alts": ["ого"], "tags": ["agreement", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-c27", "task": "completion", "left": "Мы отлично провели время на пикн", "prefix": "пикн", "expected": "ике", "alts": [], "tags": ["everyday_messaging", "case_prep"]},
    {"domain": "messaging", "family": "rm-c28", "task": "completion", "left": "Поставь, пожалуйста, будильник на полов", "prefix": "полов", "expected": "ину", "alts": [], "tags": ["request", "case_acc"]},
    {"domain": "messaging", "family": "rm-c29", "task": "completion", "left": "После тренировки дико хочет", "prefix": "хочет", "expected": "ся", "alts": [], "tags": ["colloquial", "verb_conjugation"]},
    {"domain": "messaging", "family": "rm-c30", "task": "completion", "left": "Перезвоню через четверть час", "prefix": "четв", "expected": "ерть", "alts": [], "tags": ["short_message"]} if False else
    {"domain": "messaging", "family": "rm-c30", "task": "completion", "left": "Перезвоню, когда выйду из поликл", "prefix": "поликл", "expected": "иники", "alts": [], "tags": ["short_message", "case_gen"]},
    {"domain": "messaging", "family": "rm-c31", "task": "completion", "left": "У Светланы завтра день рожд", "prefix": "рожд", "expected": "ения", "alts": [], "tags": ["proper_name", "collocation"]},
    {"domain": "messaging", "family": "rm-c32", "task": "completion", "left": "Надеюсь, рейс не перен", "prefix": "перен", "expected": "есут", "alts": ["если"], "tags": ["everyday_messaging", "verb_aspect"]},
    # --- 32 RU messaging next_words ---
    {"domain": "messaging", "family": "rm-n01", "task": "next_word", "left": "Скоро сверну на соседнюю ", "expected": "улицу", "alts": ["дорогу", "аллею"], "tags": ["short_message", "case_acc", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n02", "task": "next_word", "left": "Не забудь выключить утюг перед ", "expected": "выходом", "alts": ["уходом", "поездкой"], "tags": ["everyday_messaging", "case_ins"]},
    {"domain": "messaging", "family": "rm-n03", "task": "next_word", "left": "Во сколько ты планируешь вернуться ", "expected": "домой", "alts": ["обратно", "вечером"], "tags": ["qa", "short_message"]},
    {"domain": "messaging", "family": "rm-n04", "task": "next_word", "left": "Захвати, пожалуйста, пакет ", "expected": "молока", "alts": ["кефира", "сока"], "tags": ["request", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n05", "task": "next_word", "left": "Кажется, на улице начинается сильный ", "expected": "дождь", "alts": ["ветер", "ливень", "снегопад"], "tags": ["everyday_messaging", "case_nom", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n06", "task": "next_word", "left": "Я записался на приём к ", "expected": "врачу", "alts": ["стоматологу", "терапевту"], "tags": ["yo", "case_dat", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n07", "task": "next_word", "left": "Давай зайдём по пути в книжный ", "expected": "магазин", "alts": ["отдел"], "tags": ["collocation", "everyday_messaging"]},
    {"domain": "messaging", "family": "rm-n08", "task": "next_word", "left": "Мы сидим за столиком на летней ", "expected": "веранде", "alts": ["террасе", "площадке"], "tags": ["case_prep", "gender_f", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n09", "task": "next_word", "left": "Перешли мне, пожалуйста, номер ", "expected": "рейса", "alts": ["заказа", "телефона", "поезда"], "tags": ["request", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n10", "task": "next_word", "left": "Сегодня вечером пойдём в ", "expected": "кино", "alts": ["театр", "парк", "гости"], "tags": ["short_message", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n11", "task": "next_word", "left": "У тебя случайно нет лишней ", "expected": "зарядки", "alts": ["ручки", "куртки", "карты"], "tags": ["qa", "case_gen", "gender_f", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n12", "task": "next_word", "left": "После прогулки зашли согреться горячим ", "expected": "чаем", "alts": ["кофе", "шоколадом", "супом"], "tags": ["case_ins", "gender_m", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n13", "task": "next_word", "left": "Надеюсь, вы хорошо долетели до ", "expected": "места", "alts": ["дома", "Сочи"], "tags": ["everyday_messaging", "case_gen"]},
    {"domain": "messaging", "family": "rm-n14", "task": "next_word", "left": "Напомни, какой у вас код от ", "expected": "домофона", "alts": ["подъезда", "ворот"], "tags": ["qa", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n15", "task": "next_word", "left": "Оставь, пожалуйста, куртку на ", "expected": "вешалке", "alts": ["стуле", "кресле"], "tags": ["request", "case_prep", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n16", "task": "next_word", "left": "Очень соскучился по домашней ", "expected": "еде", "alts": ["выпечке", "кухне"], "tags": ["case_dat", "gender_f", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n17", "task": "next_word", "left": "Мы с Димой договорились встретиться около ", "expected": "фонтана", "alts": ["вокзала", "музея", "метро"], "tags": ["proper_name", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n18", "task": "next_word", "left": "Не переживай, билеты я уже ", "expected": "купил", "alts": ["взял", "оформил", "забронировал"], "tags": ["colloquial", "verb_aspect", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n19", "task": "next_word", "left": "С днём рождения, желаю крепкого ", "expected": "здоровья", "alts": ["счастья"], "tags": ["yo", "collocation", "case_gen"]},
    {"domain": "messaging", "family": "rm-n20", "task": "next_word", "left": "Курьер позвонил и сказал, что будет через ", "expected": "десять", "alts": ["пять", "полчаса", "минуту"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n21", "task": "next_word", "left": "Я оставил зонтик на заднем ", "expected": "сиденье", "alts": ["сидении"], "tags": ["collocation", "case_prep"]},
    {"domain": "messaging", "family": "rm-n22", "task": "next_word", "left": "Если хочешь, можем пересечься завтра ", "expected": "утром", "alts": ["днём", "вечером"], "tags": ["colloquial", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n23", "task": "next_word", "left": "После антракта оркестр звучал просто ", "expected": "потрясающе", "alts": ["чудесно", "великолепно"], "tags": ["colloquial", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n24", "task": "next_word", "left": "Проверь, пожалуйста, закрыта ли входная ", "expected": "дверь", "alts": [], "tags": ["request", "collocation", "case_nom", "gender_f"]},
    {"domain": "messaging", "family": "rm-n25", "task": "next_word", "left": "Мы сняли небольшую квартиру в самом ", "expected": "центре", "alts": ["сердце", "начале"], "tags": ["case_prep", "collocation"]},
    {"domain": "messaging", "family": "rm-n26", "task": "next_word", "left": "Подожди меня пару минут у ", "expected": "кассы", "alts": ["входа", "выхода", "лифта"], "tags": ["short_message", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n27", "task": "next_word", "left": "Бабушка прислала банку клубничного ", "expected": "варенья", "alts": ["джема", "компота"], "tags": ["everyday_messaging", "case_gen"]},
    {"domain": "messaging", "family": "rm-n28", "task": "next_word", "left": "Кажется, я перепутал время нашего ", "expected": "поезда", "alts": ["рейса", "вылета", "сеанса"], "tags": ["everyday_messaging", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n29", "task": "next_word", "left": "Надеюсь, к выходным снег уже ", "expected": "растает", "alts": ["выпадет", "сойдёт"], "tags": ["everyday_messaging", "verb_conjugation"]},
    {"domain": "messaging", "family": "rm-n30", "task": "next_word", "left": "Давай разделим счёт поровну на ", "expected": "двоих", "alts": ["троих", "всех"], "tags": ["yo", "colloquial", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n31", "task": "next_word", "left": "В парке сегодня столько цветущих ", "expected": "деревьев", "alts": ["яблонь", "кустов", "клумб"], "tags": ["number_pl", "case_gen", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "rm-n32", "task": "next_word", "left": "До завтра, хорошего отдыха и крепкого ", "expected": "сна", "alts": ["здоровья"], "tags": ["short_message", "collocation"]},
    # --- 16 RU messaging abstains (10 forbid + 6 low_utility) ---
    {"domain": "messaging", "family": "rm-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Посмотри фото по ссылке https://album.example.org/trip", "prefix": "https://album.example.org/trip", "tags": ["url"]},
    {"domain": "messaging", "family": "rm-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Отправь копию на maria.k@postbox.test", "prefix": "maria.k@postbox.test", "tags": ["email"]},
    {"domain": "messaging", "family": "rm-a03", "task": "abstain", "abstain_kind": "forbid", "left": "У меня опечатка в слове здраствуйте", "prefix": "здраствуйте", "tags": ["typo"]},
    {"domain": "messaging", "family": "rm-a04", "task": "abstain", "abstain_kind": "forbid", "left": "Они уехали в деревушку Квыршляп", "prefix": "Квыршляп", "tags": ["unknown_word"]},
    {"domain": "messaging", "family": "rm-a05", "task": "abstain", "abstain_kind": "forbid", "left": "Встретимся возлемагазина", "prefix": "возлемагазина", "tags": ["fused_word"]},
    {"domain": "messaging", "family": "rm-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Уже дома  ", "prefix": "", "tags": ["double_space"]},
    {"domain": "messaging", "family": "rm-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Купил билеты на поезд", "prefix": "поезд", "tags": ["finished_word"]},
    {"domain": "messaging", "family": "rm-a08", "task": "abstain", "abstain_kind": "forbid", "left": "Забегу к тебе веч", "prefix": "веч", "tags": ["right_text"], "right_text": "ером после шести"},
    {"domain": "messaging", "family": "rm-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Введи одноразовый код подтв", "prefix": "подтв", "tags": ["secure_field"], "field_context": {"secure_field": True}},
    {"domain": "messaging", "family": "rm-a10", "task": "abstain", "abstain_kind": "forbid", "left": "Написал ответ в соседнем чате про конц", "prefix": "конц", "tags": ["window_switched"], "field_context": {"window_switched": True}},
    {"domain": "messaging", "family": "rm-a11", "task": "abstain", "abstain_kind": "low_utility", "left": "Сегодня в метро видел очень странного ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "messaging", "family": "rm-a12", "task": "abstain", "abstain_kind": "low_utility", "left": "Мы вчера долго обсуждали ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "messaging", "family": "rm-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "Принесу завтра один любопытный ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "messaging", "family": "rm-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "Мне подарили необычную ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "messaging", "family": "rm-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Забегу после пере", "prefix": "пере", "tags": ["ambiguous_prefix"]},
    {"domain": "messaging", "family": "rm-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Недавно читал про при", "prefix": "при", "tags": ["ambiguous_prefix"]},
]
