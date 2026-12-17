"""Freshly authored Russian everyday corpus for Keyboop v3 sealed holdout (180 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


RU_EVERYDAY_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "everyday",
        "text": (
            "Ранним субботним утром я {{c:прогу|лялся||verb_tense,long_sentence}} вдоль тихой "
            "берёзовой {{n:рощи|аллеи;тропы|yo,case_gen,ambiguous_continuation}}, "
            "где на траве ещё блестела {{a:low_utility||open_slot}} "
            "серебристая {{c:капе|лька||noun,gender_f}} росы и пахло {{n:хвоей|землёй;лесом|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "После долгого ремонта на {{c:кух|не||case_prep,gender_f}} мы наконец расставили "
            "глиняную {{n:посуду|утварь;керамику|case_acc,ambiguous_continuation}} по открытым "
            "дубовым полкам и {{a:low_utility||open_slot}} "
            "повесили {{c:льня|ные||adjective,number_pl}} занавески цвета {{n:оливы|песка;льна|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Каждое воскресенье дедушка {{c:расто|пил||verb_tense}} бы старый самовар "
            "на веранде, достал {{n:баранки|пряники;сушки|number_pl,ambiguous_continuation}} "
            "и разлил ароматный {{a:low_utility|тра|ambiguous_prefix}} "
            "травяной {{c:наст|ой||case_acc,gender_m}} с сушёными листьями {{n:смородины|мяты;малины|yo,case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "На чердаке дачного дома {{c:нашл|ись||verb_tense}} старые деревянные "
            "лыжи, кожаный {{n:рюкзак|портфель;чемодан|case_nom,ambiguous_continuation}} "
            "и коробка чёрно-белых {{a:low_utility||open_slot}} "
            "открыток с {{c:вида|ми||yo,case_ins,number_pl}} приморских {{n:городов|курортов;бухт|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Перед началом дачного сезона {{c:нуж|но||adverb}} проверить садовый "
            "шланг, смазать {{n:петли|замки;ножницы|number_pl,ambiguous_continuation}} "
            "калитки и аккуратно {{a:low_utility||open_slot}} "
            "подрезать {{c:сух|ие||adjective,number_pl}} ветки на старых {{n:яблонях|кустах;деревьях|case_prep,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Вечером в библиотеке было {{c:удиви|тельно||adverb,long_sentence}} тихо, "
            "только за окном {{n:шумел|стучал;лил|verb_tense,ambiguous_continuation}} "
            "осенний ливень, а настольная {{a:low_utility|лам|ambiguous_prefix}} "
            "лампа {{c:осве|щала||verb_tense}} пожелтевшие страницы {{n:атласа|словаря;романа|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Для домашнего хлеба я {{c:смеш|ал||verb_tense}} пшеничную муку "
            "высшего сорта с {{n:ржаной|цельнозерновой|case_ins,gender_f}}, "
            "добавил щепотку морской {{a:low_utility||open_slot}} "
            "соли и {{c:оста|вил||verb_aspect}} тесто подниматься под {{n:полотенцем|крышкой;плёнкой|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "На набережной возле старого {{c:мая|ка||case_gen,gender_m}} рыбаки "
            "раскладывали сети, а {{n:чайки|птицы|number_pl,case_nom}} "
            "кружили над спокойной {{a:low_utility||open_slot}} "
            "гладью залива в {{c:луч|ах||case_prep,number_pl}} утреннего {{n:солнца|рассвета|case_gen,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "В этом году на подоконнике {{c:друж|но||adverb}} взошли ростки "
            "базилика, тимьяна и {{n:розмарина|петрушки;укропа|case_gen,ambiguous_continuation}}, "
            "так что к летним {{a:low_utility|блю|ambiguous_prefix}} "
            "блюдам всегда {{c:хват|ает||verb_conjugation}} свежей пряной {{n:зелени|травы;приправы|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Во время прогулки по {{c:бота|ническому||case_dat,adjective}} саду "
            "мы зашли в тёплую {{n:оранжерею|теплицу|yo,case_acc,gender_f}}, "
            "где вдоль каменных {{a:low_utility||open_slot}} "
            "дорожек {{c:цве|ли||verb_tense}} редкие тропические {{n:орхидеи|папоротники;пальмы|case_nom,number_pl,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "С наступлением сумерек в {{c:дере|вне||case_prep,gender_f}} зажглись "
            "окна изб, из {{n:труб|печей|case_gen,number_pl}} "
            "потянулся лёгкий дымок, {{a:low_utility||open_slot}} "
            "и воздух {{c:напо|лнился||yo,verb_tense}} запахом берёзовых {{n:дров|веток;поленьев|case_gen,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Перед длинной поездкой на {{c:авто|мобиле||case_prep,gender_m}} мы проверили "
            "давление в шинах, {{n:долили|залили;проверили|verb_aspect,ambiguous_continuation}} "
            "омывающую жидкость и {{a:low_utility|сло|ambiguous_prefix}} "
            "уложили {{c:дорож|ную||adjective,case_acc}} аптечку в нишу {{n:багажника|салона|case_gen,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "В книжной лавке на {{c:сосе|дней||case_prep,gender_f}} улице я нашёл "
            "букинистическое издание {{n:сказок|стихов;рассказов|yo,case_gen,ambiguous_continuation}} "
            "с тонкой гравюрой на {{a:low_utility||open_slot}} "
            "тканевом {{c:пере|плёте||yo,case_prep,rare_word}} и аккуратным {{n:экслибрисом|штампом;автографом|rare_word,case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "После снегопада дворники {{c:расч|истили||verb_tense}} узкие тропинки "
            "между подъездами, а {{n:дети|ребята;малыши|case_nom,number_pl,ambiguous_continuation}} "
            "уже успели слепить {{a:low_utility||open_slot}} "
            "огромного {{c:снего|вика||case_acc,gender_m}} с морковкой вместо {{n:носа|шапки|case_gen,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "На ремесленной ярмарке {{c:мест|ные||adjective,number_pl}} гончары "
            "показывали, как на {{n:круге|станке|case_prep,collocation}} "
            "рождается тонкостенный {{a:low_utility|кув|ambiguous_prefix}} "
            "кувшин, который потом {{c:обжи|гают||verb_conjugation}} в дровяной {{n:печи|мастерской|case_prep,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Утром я заметил, что {{c:ласт|очки||case_nom,number_pl}} снова свили "
            "аккуратное гнездо под {{n:козырьком|крышей;карнизом|case_ins,ambiguous_continuation}} "
            "балкона, поэтому старался {{a:low_utility||open_slot}} "
            "открывать {{c:ство|рку||case_acc,gender_f}} окна максимально {{n:тихо|осторожно;плавно|adverb,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Мы разобрали старый шкаф {{c:инст|рументов||case_gen,number_pl}} в гараже, "
            "рассортировали шурупы по {{n:банкам|ящикам;коробкам|case_dat,number_pl,ambiguous_continuation}} "
            "и повесили гаечные {{a:low_utility||open_slot}} "
            "ключи на {{c:магн|итную||adjective,case_acc,gender_f}} планку над {{n:верстаком|столом;полкой|case_ins,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "В середине августа ночи {{c:стан|овятся||verb_conjugation}} заметно прохладнее, "
            "а на чистом {{n:небе|небосклоне|case_prep,collocation}} "
            "за городом отчётливо {{a:low_utility|вид|ambiguous_prefix}} "
            "видны яркие {{c:вспы|шки||yo,number_pl}} падающих {{n:метеоров|звёзд|case_gen,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Чтобы шерстяной свитер не {{c:поте|рял||verb_aspect}} форму после "
            "бережной стирки, его {{n:сушат|раскладывают|verb_conjugation,ambiguous_continuation}} "
            "в горизонтальном положении {{a:low_utility||open_slot}} "
            "на махровом {{c:поло|тенце||case_prep,gender_n}} вдали от горячих {{n:батарей|приборов|case_gen,collocation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "В субботу мы отправились {{c:соби|рать||verb_inf}} лесную землянику "
            "на солнечных {{n:полянах|склонах;опушках|case_prep,number_pl,ambiguous_continuation}} "
            "за рекой и вернулись {{a:low_utility||open_slot}} "
            "домой с двумя {{c:полн|ыми||case_ins,number_pl}} плетёными {{n:корзинами|лукошками;вёдрами|yo,case_ins,ambiguous_continuation}}."
        ),
    },
]


RU_EVERYDAY_STANDALONE: list[dict[str, Any]] = [
    # --- 32 RU everyday completions ---
    {"domain": "everyday", "family": "re2-c01", "task": "completion", "left": "Утром на подоконнике распустился первый тюль", "prefix": "тюль", "expected": "пан", "alts": [], "tags": ["case_nom", "gender_m"]},
    {"domain": "everyday", "family": "re2-c02", "task": "completion", "left": "Я сварил ароматный бульон из сельдер", "prefix": "сельдер", "expected": "ея", "alts": [], "tags": ["case_gen", "noun"]},
    {"domain": "everyday", "family": "re2-c03", "task": "completion", "left": "Кошка свернулась клубком на шерстяном пле", "prefix": "пле", "expected": "де", "alts": [], "tags": ["case_prep", "gender_m"]},
    {"domain": "everyday", "family": "re2-c04", "task": "completion", "left": "Над озером стелился густой утренний тум", "prefix": "тум", "expected": "ан", "alts": [], "tags": ["case_nom", "gender_m"]},
    {"domain": "everyday", "family": "re2-c05", "task": "completion", "left": "Мы собрали целую корзину спелых абрик", "prefix": "абрик", "expected": "осов", "alts": [], "tags": ["case_gen", "number_pl"]},
    {"domain": "everyday", "family": "re2-c06", "task": "completion", "left": "В старом буфете звенели фарфоровые блюд", "prefix": "блюд", "expected": "ца", "alts": [], "tags": ["number_pl", "gender_n"]},
    {"domain": "everyday", "family": "re2-c07", "task": "completion", "left": "После дождя асфальт блестел в свете фона", "prefix": "фона", "expected": "рей", "alts": ["ря"], "tags": ["case_gen", "number_pl"]},
    {"domain": "everyday", "family": "re2-c08", "task": "completion", "left": "Над камином висели старинные настенные час", "prefix": "час", "expected": "ы", "alts": [], "tags": ["noun"]} if False else
    {"domain": "everyday", "family": "re2-c08", "task": "completion", "left": "Над камином висел потемневший бронзовый подсвеч", "prefix": "подсвеч", "expected": "ник", "alts": [], "tags": ["case_nom", "gender_m"]},
    {"domain": "everyday", "family": "re2-c09", "task": "completion", "left": "На балконе аккуратно сложены зимние чемод", "prefix": "чемод", "expected": "аны", "alts": [], "tags": ["number_pl", "case_nom"]},
    {"domain": "everyday", "family": "re2-c10", "task": "completion", "left": "Через открытую форточку доносился щебет вороб", "prefix": "вороб", "expected": "ьёв", "alts": ["ьев"], "tags": ["yo", "case_gen", "number_pl"]},
    {"domain": "everyday", "family": "re2-c11", "task": "completion", "left": "За столом пахло свежим чесноком и кинз", "prefix": "кинз", "expected": "ой", "alts": [], "tags": ["case_ins", "gender_f"]},
    {"domain": "everyday", "family": "re2-c12", "task": "completion", "left": "Мы заменили перегоревшую лампочку в люст", "prefix": "люст", "expected": "ре", "alts": [], "tags": ["case_prep", "gender_f"]},
    {"domain": "everyday", "family": "re2-c13", "task": "completion", "left": "На вешалке осталась только осенняя ветр", "prefix": "ветр", "expected": "овка", "alts": [], "tags": ["case_nom", "gender_f"]},
    {"domain": "everyday", "family": "re2-c14", "task": "completion", "left": "В термос налили крепкий чай с чабрец", "prefix": "чабрец", "expected": "ом", "alts": [], "tags": ["case_ins", "rare_word"]},
    {"domain": "everyday", "family": "re2-c15", "task": "completion", "left": "По узкой тропинке бежал ручеёк талой вод", "prefix": "вод", "expected": "ы", "alts": [], "tags": ["yo"]} if False else
    {"domain": "everyday", "family": "re2-c15", "task": "completion", "left": "Вдоль садовой дорожки зацвели кусты сире", "prefix": "сире", "expected": "ни", "alts": [], "tags": ["case_gen", "gender_f"]},
    {"domain": "everyday", "family": "re2-c16", "task": "completion", "left": "Я пришил оторвавшуюся пуговицу к воротн", "prefix": "воротн", "expected": "ику", "alts": [], "tags": ["case_dat", "gender_m"]},
    {"domain": "everyday", "family": "re2-c17", "task": "completion", "left": "После ужина дети сложили кубики в корз", "prefix": "корз", "expected": "ину", "alts": ["инку"], "tags": ["case_acc", "gender_f"]},
    {"domain": "everyday", "family": "re2-c18", "task": "completion", "left": "Из духовки потянулся тёплый аромат кори", "prefix": "кори", "expected": "цы", "alts": [], "tags": ["yo", "case_gen"]},
    {"domain": "everyday", "family": "re2-c19", "task": "completion", "left": "На подоконнике грелся полосатый котё", "prefix": "котё", "expected": "нок", "alts": [], "tags": ["yo", "case_nom", "gender_m"]},
    {"domain": "everyday", "family": "re2-c20", "task": "completion", "left": "Мы расстелили клетчатое покрывало на тра", "prefix": "тра", "expected": "ве", "alts": ["ву"], "tags": ["case_prep", "gender_f"]},
    {"domain": "everyday", "family": "re2-c21", "task": "completion", "left": "В аптечке закончился стерильный бинт и зел", "prefix": "зел", "expected": "ёнка", "alts": ["енка"], "tags": ["yo", "case_nom"]},
    {"domain": "everyday", "family": "re2-c22", "task": "completion", "left": "Около причала покачивалась деревянная лод", "prefix": "лод", "expected": "ка", "alts": ["очка"], "tags": ["case_nom", "gender_f"]},
    {"domain": "everyday", "family": "re2-c23", "task": "completion", "left": "Бабушка аккуратно перевязала стопку писем бечё", "prefix": "бечё", "expected": "вкой", "alts": [], "tags": ["yo", "rare_word", "case_ins"]},
    {"domain": "everyday", "family": "re2-c24", "task": "completion", "left": "Над крышей сарая кружила стайка голу", "prefix": "голу", "expected": "бей", "alts": [], "tags": ["case_gen", "number_pl"]},
    {"domain": "everyday", "family": "re2-c25", "task": "completion", "left": "Мы купили новую разделочную доску из бамб", "prefix": "бамб", "expected": "ука", "alts": [], "tags": ["case_gen", "gender_m"]},
    {"domain": "everyday", "family": "re2-c26", "task": "completion", "left": "В тёплый вечер на террасе зажгли гирля", "prefix": "гирля", "expected": "нду", "alts": ["нды"], "tags": ["yo", "case_acc"]},
    {"domain": "everyday", "family": "re2-c27", "task": "completion", "left": "За ночь на окнах появились морозные узо", "prefix": "узо", "expected": "ры", "alts": [], "tags": ["number_pl", "case_nom"]},
    {"domain": "everyday", "family": "re2-c28", "task": "completion", "left": "Мы наполнили кормушку семечками для сини", "prefix": "сини", "expected": "чек", "alts": ["ц"], "tags": ["case_gen", "number_pl"]},
    {"domain": "everyday", "family": "re2-c29", "task": "completion", "left": "Он бережно протёр очки мягкой салфет", "prefix": "салфет", "expected": "кой", "alts": [], "tags": ["yo", "case_ins"]},
    {"domain": "everyday", "family": "re2-c30", "task": "completion", "left": "В чугунной кастрюле медленно тушилось раг", "prefix": "раг", "expected": "у", "alts": [], "tags": ["noun"]} if False else
    {"domain": "everyday", "family": "re2-c30", "task": "completion", "left": "В чугунном казане медленно томилась бара", "prefix": "бара", "expected": "нина", "alts": [], "tags": ["case_nom", "gender_f"]},
    {"domain": "everyday", "family": "re2-c31", "task": "completion", "left": "На книжной полке рядом со словарём стоял глоб", "prefix": "глоб", "expected": "ус", "alts": [], "tags": ["yo", "case_nom", "gender_m"]},
    {"domain": "everyday", "family": "re2-c32", "task": "completion", "left": "К вечеру ветер стих и наступила тиши", "prefix": "тиши", "expected": "на", "alts": [], "tags": ["case_nom", "gender_f"]},
    # --- 32 RU everyday next_words ---
    {"domain": "everyday", "family": "re2-n01", "task": "next_word", "left": "В чайнике закипела свежая ", "expected": "вода", "alts": [], "tags": ["case_nom", "gender_f", "collocation"]},
    {"domain": "everyday", "family": "re2-n02", "task": "next_word", "left": "Осенью дорожки в парке усыпаны жёлтыми ", "expected": "листьями", "alts": ["иголками"], "tags": ["yo", "case_ins", "number_pl"]},
    {"domain": "everyday", "family": "re2-n03", "task": "next_word", "left": "Мы повесили свежее полотенце на ", "expected": "крючок", "alts": ["сушилку", "дверь"], "tags": ["case_acc", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n04", "task": "next_word", "left": "Утром на траве блестела холодная ", "expected": "роса", "alts": ["изморозь"], "tags": ["case_nom", "gender_f"]},
    {"domain": "everyday", "family": "re2-n05", "task": "next_word", "left": "В холодильнике остался кусочек твёрдого ", "expected": "сыра", "alts": ["масла"], "tags": ["yo", "case_gen", "gender_m"]},
    {"domain": "everyday", "family": "re2-n06", "task": "next_word", "left": "Над тихой рекой проплывало лёгкое ", "expected": "облако", "alts": ["облачко", "судно"], "tags": ["yo", "case_nom", "gender_n"]},
    {"domain": "everyday", "family": "re2-n07", "task": "next_word", "left": "Я наточил кухонный нож о точильный ", "expected": "камень", "alts": ["брусок"], "tags": ["collocation", "case_acc"]},
    {"domain": "everyday", "family": "re2-n08", "task": "next_word", "left": "После грозы воздух стал свежим и ", "expected": "чистым", "alts": ["прохладным", "влажным"], "tags": ["case_ins", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n09", "task": "next_word", "left": "Мы расстелили ковёр в центре ", "expected": "комнаты", "alts": ["гостиной", "зала", "спальни"], "tags": ["yo", "case_gen", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n10", "task": "next_word", "left": "На завтрак подали тёплые блины со ", "expected": "сметаной", "alts": ["сгущёнкой", "сливками"], "tags": ["yo", "case_ins", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n11", "task": "next_word", "left": "Старый дуб отбрасывал широкую ", "expected": "тень", "alts": [], "tags": ["collocation", "case_acc", "gender_f"]},
    {"domain": "everyday", "family": "re2-n12", "task": "next_word", "left": "В шкафу аккуратно висели выглаженные ", "expected": "рубашки", "alts": ["брюки", "костюмы", "платья"], "tags": ["number_pl", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n13", "task": "next_word", "left": "Я положил закладку между страницами ", "expected": "романа", "alts": ["книги", "дневника", "тетради"], "tags": ["case_gen", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n14", "task": "next_word", "left": "К вечеру на горизонте собрались тяжёлые ", "expected": "тучи", "alts": ["облака"], "tags": ["yo", "number_pl", "collocation"]},
    {"domain": "everyday", "family": "re2-n15", "task": "next_word", "left": "В керамической вазе стояли свежие ", "expected": "цветы", "alts": ["розы", "пионы", "тюльпаны"], "tags": ["number_pl", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n16", "task": "next_word", "left": "Мы почистили тротуар деревянной ", "expected": "лопатой", "alts": ["метлой", "щёткой"], "tags": ["case_ins", "gender_f", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n17", "task": "next_word", "left": "Из пекарни на углу тянулся запах свежего ", "expected": "хлеба", "alts": ["багета", "круассана", "кофе"], "tags": ["case_gen", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n18", "task": "next_word", "left": "Над столом тихо тикали настенные ", "expected": "часы", "alts": [], "tags": ["collocation", "number_pl"]},
    {"domain": "everyday", "family": "re2-n19", "task": "next_word", "left": "Весной садоводы белят стволы плодовых ", "expected": "деревьев", "alts": ["яблонь"], "tags": ["case_gen", "number_pl", "collocation"]},
    {"domain": "everyday", "family": "re2-n20", "task": "next_word", "left": "Мы поставили кастрюлю на медленный ", "expected": "огонь", "alts": [], "tags": ["collocation", "case_acc"]},
    {"domain": "everyday", "family": "re2-n21", "task": "next_word", "left": "В деревне по утрам громко поют ", "expected": "петухи", "alts": ["птицы", "соловьи"], "tags": ["verb_conjugation", "number_pl"]},
    {"domain": "everyday", "family": "re2-n22", "task": "next_word", "left": "Вдоль песчаного берега катились мелкие ", "expected": "волны", "alts": ["камешки"], "tags": ["number_pl", "case_nom"]},
    {"domain": "everyday", "family": "re2-n23", "task": "next_word", "left": "Он сложил дрова ровной поленницей под ", "expected": "навесом", "alts": ["крышей", "стеной"], "tags": ["case_ins", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n24", "task": "next_word", "left": "На полке в прихожей стояли резиновые ", "expected": "сапоги", "alts": ["тапочки", "ботинки"], "tags": ["number_pl", "collocation"]},
    {"domain": "everyday", "family": "re2-n25", "task": "next_word", "left": "Для салата мелко нарезали свежие ", "expected": "огурцы", "alts": ["помидоры", "травы", "листья"], "tags": ["number_pl", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n26", "task": "next_word", "left": "Собака радостно виляла пушистым ", "expected": "хвостом", "alts": [], "tags": ["collocation", "case_ins"]},
    {"domain": "everyday", "family": "re2-n27", "task": "next_word", "left": "Мы открыли ставни, чтобы впустить утренний ", "expected": "свет", "alts": ["воздух", "ветерок"], "tags": ["case_acc", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n28", "task": "next_word", "left": "Над костром в котелке закипала ароматная ", "expected": "уха", "alts": ["похлёбка", "каша"], "tags": ["case_nom", "gender_f", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n29", "task": "next_word", "left": "Зимой тропинку заметает глубоким ", "expected": "снегом", "alts": ["сугробом"], "tags": ["case_ins", "collocation"]},
    {"domain": "everyday", "family": "re2-n30", "task": "next_word", "left": "В старом саду созрели сладкие ", "expected": "груши", "alts": ["яблоки", "сливы", "вишни"], "tags": ["number_pl", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "re2-n31", "task": "next_word", "left": "Она заплела длинные волосы в тугую ", "expected": "косу", "alts": [], "tags": ["collocation", "case_acc", "gender_f"]},
    {"domain": "everyday", "family": "re2-n32", "task": "next_word", "left": "После долгого дня приятно вытянуть ", "expected": "ноги", "alts": ["спину"], "tags": ["collocation", "case_acc"]},
    # --- 16 RU everyday abstains (10 forbid + 6 low_utility) ---
    {"domain": "everyday", "family": "re2-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Рецепт сохранил на https://kitchen.example.org/pie", "prefix": "https://kitchen.example.org/pie", "tags": ["url"]},
    {"domain": "everyday", "family": "re2-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Фотки лежат в /Volumes/Archive/summer_", "prefix": "/Volumes/Archive/summer_", "tags": ["file_path"]},
    {"domain": "everyday", "family": "re2-a03", "task": "abstain", "abstain_kind": "forbid", "left": "Написал садоводу на garden@nursery.test", "prefix": "garden@nursery.test", "tags": ["email"]},
    {"domain": "everyday", "family": "re2-a04", "task": "abstain", "abstain_kind": "forbid", "left": "Купил в магазине кортошку", "prefix": "кортошку", "tags": ["typo"]},
    {"domain": "everyday", "family": "re2-a05", "task": "abstain", "abstain_kind": "forbid", "left": "В траве нашли странный шмырклюк", "prefix": "шмырклюк", "tags": ["unknown_word"]},
    {"domain": "everyday", "family": "re2-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Поставили набалкон", "prefix": "набалкон", "tags": ["fused_word"]},
    {"domain": "everyday", "family": "re2-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Свежий воздух  ", "prefix": "", "tags": ["double_space"]},
    {"domain": "everyday", "family": "re2-a08", "task": "abstain", "abstain_kind": "forbid", "left": "Поставил чайник на плиту", "prefix": "плиту", "tags": ["finished_word"]},
    {"domain": "everyday", "family": "re2-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Посадили ябл", "prefix": "ябл", "tags": ["right_text"], "right_text": "оню в саду"},
    {"domain": "everyday", "family": "re2-a10", "task": "abstain", "abstain_kind": "forbid", "left": "Указал пин-код от домоф", "prefix": "домоф", "tags": ["secure_field"], "field_context": {"secure_field": True}},
    {"domain": "everyday", "family": "re2-a11", "task": "abstain", "abstain_kind": "low_utility", "left": "На полке лежал какой-то ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "everyday", "family": "re2-a12", "task": "abstain", "abstain_kind": "low_utility", "left": "За окном послышался тихий ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "everyday", "family": "re2-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "В коробке мы обнаружили ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "everyday", "family": "re2-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "На столе стояла старая ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "everyday", "family": "re2-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Выбрали в магазине кра", "prefix": "кра", "tags": ["ambiguous_prefix"]},
    {"domain": "everyday", "family": "re2-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Положил в рюкзак све", "prefix": "све", "tags": ["ambiguous_prefix"]},
]
