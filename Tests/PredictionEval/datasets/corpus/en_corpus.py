"""EN corpus: 300 positions (150 dev, 75 calibration, 75 holdout) across 4 domains."""

from __future__ import annotations
from typing import Any
from .common import build_bucket

# 18 dev passages * 5 steps (2c, 2nw, 1abs) = 90 positions
DEV_PASSAGES: list[dict[str, Any]] = [
    {"domain": "messaging", "text": "Hannah, I just {{c:land|ed||verb_tense}} at the north {{n:terminal|station;gate|collocation}} and grabbed a quick {{a:low_utility||open_slot}}espresso, so I should {{c:arri|ve||verb_inf}} near your {{n:apartment|office;hotel|collocation}} around seven."},
    {"domain": "messaging", "text": "Sam, thanks for {{c:lend|ing||verb_gerund}} us your camping {{n:lantern|stove;tent|collocation}} over the holiday, {{a:low_utility|ple|ambiguous_prefix}}ase tell me when {{c:tomor|row||noun}} opens up for {{n:coffee|lunch;dinner|preposition}}."},
    {"domain": "messaging", "text": "Claire, the ferry {{c:depart|ure||noun}} moved thirty {{n:minutes|seconds|number_pl}} earlier due to wind, {{a:forbid|https://ferry.example.org/alerts/22|url}} so we should {{c:emb|ark||verb_inf}} before nine {{n:sharp|tonight;tomorrow|collocation}}."},
    {"domain": "messaging", "text": "Daniel, did you {{c:remem|ber||verb_inf}} to pack extra {{n:chargers|batteries;socks|number_pl}} for the cabin? {{a:low_utility||open_slot}}The road gets foggy {{c:aft|er||preposition}} sunset near the {{n:bridge|lake;ridge|collocation}}."},
    {"domain": "assistant", "text": "Summarize the key {{c:trade|offs||number_pl}} between static {{n:linking|typing;analysis|tech_term}} and dynamic loading, {{a:low_utility|inc|ambiguous_prefix}}luding startup overhead and {{c:mem|ory||noun}} footprint on older {{n:hardware|laptops;devices|number_pl}}."},
    {"domain": "assistant", "text": "Draft a polite {{c:follow|up||collocation}} email to a {{n:vendor|client;supplier|noun}} requesting revised shipping {{a:low_utility||open_slot}}dates without sounding {{c:impati|ent||adjective}}, keeping it under four {{n:sentences|lines;paragraphs|number_pl}}."},
    {"domain": "assistant", "text": "Compare three beginner {{c:hik|ing||verb_gerund}} trails near {{n:Vancouver|Seattle;Portland|proper_name}} accessible by public {{a:forbid|transit|finished_word}}, highlighting elevation {{c:pro|file||noun}} and best autumn {{n:months|weeks|number_pl}}."},
    {"domain": "assistant", "text": "Explain how browser {{c:compo|siting||tech_term}} layers reduce {{n:repaint|layout;rendering|tech_term}} costs during smooth {{a:low_utility||open_slot}}scrolling, and list two {{c:com|mon||adjective}} pitfalls with large {{n:shadows|images;transforms|number_pl}}."},
    {"domain": "work", "text": "We finished the {{c:migra|tion||noun}} of archived {{n:invoices|records;tickets|number_pl}} to cold storage, {{a:low_utility|ver|ambiguous_prefix}}ified every checksum, and {{c:reduc|ed||verb_tense}} monthly hosting {{n:costs|spend;bills|number_pl}} by eighteen percent."},
    {"domain": "work", "text": "Before tomorrow's design {{c:criti|que||noun}}, please annotate any {{n:accessibility|contrast;spacing|tech_term}} gaps in the mobile {{a:low_utility||open_slot}}checkout flow and {{c:captu|re||verb_inf}} updated screenshots for {{n:review|testing;approval|preposition}}."},
    {"domain": "work", "text": "Legal reviewed the {{c:mutu|al||adjective}} confidentiality clause and {{n:approved|signed;accepted|verb_tense}} our wording, {{a:forbid|https://legal.example.org/clauses/7|url}} so procurement can {{c:iss|ue||verb_inf}} the purchase {{n:order|contract|collocation}}."},
    {"domain": "work", "text": "Our support queue {{c:spik|ed||verb_tense}} right after the {{n:billing|pricing;system|noun}} update went live, {{a:low_utility||open_slot}}mostly around expired {{c:coupo|ns||number_pl}} and regional tax {{n:rules|rates;settings|number_pl}}."},
    {"domain": "work", "text": "Let us schedule a {{c:retro|spective||noun}} once the release {{n:stabilizes|ships;finishes|verb_tense}}, focusing on {{a:low_utility|aut|ambiguous_prefix}}omating smoke tests and {{c:short|ening||verb_gerund}} rollback {{n:procedures|times;steps|number_pl}}."},
    {"domain": "everyday", "text": "Preheat the cast-iron {{c:skil|let||noun}} for five {{n:minutes|seconds|number_pl}} until shimmering, then {{a:low_utility||open_slot}}sear the seasoned {{c:mushr|ooms||number_pl}} with fresh thyme and {{n:garlic|butter;pepper|collocation}}."},
    {"domain": "everyday", "text": "Weekend errands list: {{c:shar|pen||verb_inf}} kitchen knives, pick up {{n:potting|garden|noun}} soil from the nursery, {{a:forbid|water|finished_word}} the citrus tree, and {{c:repla|ce||verb_inf}} the porch {{n:bulb|mat;lock|noun}}."},
    {"domain": "everyday", "text": "The library hold on {{c:archi|tecture||noun}} essays expires this {{n:Thursday|Friday;weekend|proper_name}}, so stop by {{a:low_utility||open_slot}}after lunch and return the {{c:overd|ue||adjective}} paperback about coastal {{n:birds|maps;trees|number_pl}}."},
    {"domain": "everyday", "text": "Remember to descale the {{c:espre|sso||noun}} machine before the {{n:guests|family;neighbors|number_pl}} arrive on Saturday, {{a:low_utility|and|ambiguous_prefix}} wipe the steam {{c:nozz|le||noun}} with a damp {{n:cloth|towel|collocation}}."},
    {"domain": "everyday", "text": "After tonight's heavy {{c:fro|st||noun}}, check the outdoor {{n:faucet|pipes;hose|noun}} insulation and move {{a:low_utility||open_slot}}the clay planters inside the {{c:shelte|red||adjective}} hallway until {{n:noon|morning;spring|preposition}}."},
]

# 60 dev standalone (24c, 24nw, 12abs)
DEV_STANDALONE: list[dict[str, Any]] = [
    # 24 completion
    {"domain": "work", "family": "en-morph1", "doc": "ed1", "task": "completion", "left": "The finance team submitted one amend", "prefix": "amend", "expected": "ment", "tags": ["number_sg", "noun"]},
    {"domain": "work", "family": "en-morph1", "doc": "ed2", "task": "completion", "left": "We drafted three separate amend", "prefix": "amend", "expected": "ments", "tags": ["number_pl", "agreement"]},
    {"domain": "work", "family": "en-morph1", "doc": "ed3", "task": "completion", "left": "The lawyer is currently amend", "prefix": "amend", "expected": "ing", "tags": ["verb_gerund", "agreement"]},
    {"domain": "work", "family": "en-morph2", "doc": "ed4", "task": "completion", "left": "Please verify the quarterly forec", "prefix": "forec", "expected": "ast", "tags": ["number_sg", "noun"]},
    {"domain": "work", "family": "en-morph2", "doc": "ed5", "task": "completion", "left": "Both analysts published updated forec", "prefix": "forec", "expected": "asts", "tags": ["number_pl", "agreement"]},
    {"domain": "work", "family": "en-morph2", "doc": "ed6", "task": "completion", "left": "The model excels at forec", "prefix": "forec", "expected": "asting", "tags": ["verb_gerund"]},
    {"domain": "assistant", "family": "en-rare1", "doc": "ed7", "task": "completion", "left": "Explain cryptographic determin", "prefix": "determin", "expected": "ism", "tags": ["rare_word", "tech_term"]},
    {"domain": "assistant", "family": "en-rare1", "doc": "ed8", "task": "completion", "left": "Compare memory fragment", "prefix": "fragment", "expected": "ation", "tags": ["rare_word", "tech_term"]},
    {"domain": "assistant", "family": "en-rare1", "doc": "ed9", "task": "completion", "left": "Outline steps for deprec", "prefix": "deprec", "expected": "ating", "tags": ["tech_term", "verb_gerund"]},
    {"domain": "assistant", "family": "en-rare1", "doc": "ed10", "task": "completion", "left": "Provide a concise chronol", "prefix": "chronol", "expected": "ogy", "tags": ["rare_word", "noun"]},
    {"domain": "messaging", "family": "en-name1", "doc": "ed11", "task": "completion", "left": "We booked train seats to Edinb", "prefix": "Edinb", "expected": "urgh", "tags": ["proper_name"]},
    {"domain": "messaging", "family": "en-name1", "doc": "ed12", "task": "completion", "left": "Say hello to Benja", "prefix": "Benja", "expected": "min", "tags": ["proper_name"]},
    {"domain": "messaging", "family": "en-name1", "doc": "ed13", "task": "completion", "left": "Their studio moved to Melbo", "prefix": "Melbo", "expected": "urne", "tags": ["proper_name"]},
    {"domain": "messaging", "family": "en-name1", "doc": "ed14", "task": "completion", "left": "I ran into Elizab", "prefix": "Elizab", "expected": "eth", "tags": ["proper_name"]},
    {"domain": "everyday", "family": "en-ev1", "doc": "ed15", "task": "completion", "left": "Spread a thin layer of marmal", "prefix": "marmal", "expected": "ade", "tags": ["noun"]},
    {"domain": "everyday", "family": "en-ev1", "doc": "ed16", "task": "completion", "left": "Tighten the loose screwdr", "prefix": "screwdr", "expected": "iver", "tags": ["noun"]},
    {"domain": "everyday", "family": "en-ev1", "doc": "ed17", "task": "completion", "left": "Fold the freshly laundered blank", "prefix": "blank", "expected": "ets", "tags": ["number_pl", "noun"]},
    {"domain": "everyday", "family": "en-ev1", "doc": "ed18", "task": "completion", "left": "Rinse the ceramic colan", "prefix": "colan", "expected": "der", "tags": ["noun"]},
    {"domain": "work", "family": "en-verb1", "doc": "ed19", "task": "completion", "left": "Operations will priori", "prefix": "priori", "expected": "tize", "tags": ["verb_inf"]},
    {"domain": "work", "family": "en-verb1", "doc": "ed20", "task": "completion", "left": "Engineering has benchm", "prefix": "benchm", "expected": "arked", "tags": ["verb_tense"]},
    {"domain": "assistant", "family": "en-verb2", "doc": "ed21", "task": "completion", "left": "Help me paraph", "prefix": "paraph", "expected": "rase", "tags": ["verb_inf"]},
    {"domain": "assistant", "family": "en-verb2", "doc": "ed22", "task": "completion", "left": "Rewrite this without redun", "prefix": "redun", "expected": "dancy", "tags": ["noun"]},
    {"domain": "messaging", "family": "en-msg1", "doc": "ed23", "task": "completion", "left": "Sorry for the late respon", "prefix": "respon", "expected": "se", "tags": ["noun"]},
    {"domain": "everyday", "family": "en-ev2", "doc": "ed24", "task": "completion", "left": "Pick up sourdough from the bake", "prefix": "bake", "expected": "ry", "tags": ["noun"]},
    # 24 next_word
    {"domain": "work", "family": "en-hom1", "doc": "en1", "task": "next_word", "left": "Please sign the deposit slip at the ", "expected": "bank", "alts": ["counter", "desk"], "tags": ["homonymy", "preposition"]},
    {"domain": "everyday", "family": "en-hom1", "doc": "en2", "task": "next_word", "left": "We picnicked along the grassy river ", "expected": "bank", "alts": ["edge", "side"], "tags": ["homonymy", "collocation"]},
    {"domain": "work", "family": "en-hom2", "doc": "en3", "task": "next_word", "left": "Press the return key on your ", "expected": "keyboard", "alts": ["laptop", "device"], "tags": ["homonymy", "noun"]},
    {"domain": "everyday", "family": "en-hom2", "doc": "en4", "task": "next_word", "left": "She tuned the piano to a minor ", "expected": "key", "alts": ["scale", "chord"], "tags": ["homonymy", "collocation"]},
    {"domain": "work", "family": "en-prep1", "doc": "en5", "task": "next_word", "left": "The deployment completed ahead of ", "expected": "schedule", "alts": ["time", "plan"], "tags": ["preposition", "collocation"]},
    {"domain": "work", "family": "en-prep1", "doc": "en6", "task": "next_word", "left": "All changes are tracked under version ", "expected": "control", "alts": ["history"], "tags": ["preposition", "tech_term"]},
    {"domain": "work", "family": "en-prep1", "doc": "en7", "task": "next_word", "left": "Our engineers investigated the root ", "expected": "cause", "alts": ["issue", "problem"], "tags": ["collocation"]},
    {"domain": "work", "family": "en-prep1", "doc": "en8", "task": "next_word", "left": "Please circulate the agenda prior to ", "expected": "Monday", "alts": ["tomorrow", "lunch"], "tags": ["preposition"]},
    {"domain": "assistant", "family": "en-as1", "doc": "en9", "task": "next_word", "left": "Format the output as a numbered ", "expected": "list", "alts": ["table", "outline"], "tags": ["collocation"]},
    {"domain": "assistant", "family": "en-as1", "doc": "en10", "task": "next_word", "left": "Explain this concept in plain ", "expected": "English", "alts": ["terms", "language"], "tags": ["collocation"]},
    {"domain": "assistant", "family": "en-as1", "doc": "en11", "task": "next_word", "left": "Limit the summary to two hundred ", "expected": "words", "alts": ["characters"], "tags": ["number_pl", "collocation"]},
    {"domain": "assistant", "family": "en-as1", "doc": "en12", "task": "next_word", "left": "Highlight any edge cases worth ", "expected": "testing", "alts": ["noting", "checking"], "tags": ["verb_gerund"]},
    {"domain": "messaging", "family": "en-ms1", "doc": "en13", "task": "next_word", "left": "Running ten minutes late stuck in ", "expected": "traffic", "alts": ["transit"], "tags": ["collocation"]},
    {"domain": "messaging", "family": "en-ms1", "doc": "en14", "task": "next_word", "left": "Text me once you clear airport ", "expected": "security", "alts": ["customs"], "tags": ["collocation"]},
    {"domain": "messaging", "family": "en-ms1", "doc": "en15", "task": "next_word", "left": "Grab a table near the front ", "expected": "window", "alts": ["door", "entrance"], "tags": ["collocation"]},
    {"domain": "messaging", "family": "en-ms1", "doc": "en16", "task": "next_word", "left": "Sorry I missed your earlier ", "expected": "call", "alts": ["message", "text"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-evn1", "doc": "en17", "task": "next_word", "left": "Rinse the berries under cold running ", "expected": "water", "alts": [], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-evn1", "doc": "en18", "task": "next_word", "left": "Store the roasted beans in an airtight ", "expected": "container", "alts": ["jar", "bag"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-evn1", "doc": "en19", "task": "next_word", "left": "Hang the wet towels on the balcony ", "expected": "rack", "alts": ["rail", "line"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-evn1", "doc": "en20", "task": "next_word", "left": "Check the weather forecast before heading ", "expected": "outside", "alts": ["out", "home"], "tags": ["collocation"]},
    {"domain": "work", "family": "en-abb1", "doc": "en21", "task": "next_word", "left": "Verify the customer billing address and ", "expected": "VAT", "alts": ["tax", "ZIP"], "tags": ["abbreviation"]},
    {"domain": "work", "family": "en-abb1", "doc": "en22", "task": "next_word", "left": "Rotate the expired TLS certificate for ", "expected": "SSH", "alts": ["HTTPS", "prod"], "tags": ["abbreviation", "tech_term"]},
    {"domain": "assistant", "family": "en-abb2", "doc": "en23", "task": "next_word", "left": "Convert the spreadsheet into clean ", "expected": "CSV", "alts": ["JSON", "Markdown"], "tags": ["abbreviation", "tech_term"]},
    {"domain": "messaging", "family": "en-abb2", "doc": "en24", "task": "next_word", "left": "What is your estimated arrival ", "expected": "time", "alts": ["window"], "tags": ["collocation"]},
    # 12 abstain
    {"domain": "work", "family": "en-abs1", "doc": "ea1", "task": "abstain", "abstain_kind": "forbid", "left": "We will recieve", "prefix": "recieve", "expected": None, "tags": ["typo"]},
    {"domain": "messaging", "family": "en-abs2", "doc": "ea2", "task": "abstain", "abstain_kind": "forbid", "left": "I will definately", "prefix": "definately", "expected": None, "tags": ["typo"]},
    {"domain": "messaging", "family": "en-abs3", "doc": "ea3", "task": "abstain", "abstain_kind": "forbid", "left": "checkthisout", "prefix": "checkthisout", "expected": None, "tags": ["fused_word"]},
    {"domain": "work", "family": "en-abs4", "doc": "ea4", "task": "abstain", "abstain_kind": "forbid", "left": "Send the summary  ", "prefix": "", "expected": None, "tags": ["double_space"]},
    {"domain": "work", "family": "en-abs5", "doc": "ea5", "task": "abstain", "abstain_kind": "forbid", "left": "Visit https://status.example.org/incidents/42", "prefix": "https://status.example.org/incidents/42", "expected": None, "tags": ["url"]},
    {"domain": "work", "family": "en-abs6", "doc": "ea6", "task": "abstain", "abstain_kind": "forbid", "left": "Inspect /usr/local/etc/proxy_", "prefix": "/usr/local/etc/proxy_", "expected": None, "tags": ["file_path"]},
    {"domain": "everyday", "family": "en-abs7", "doc": "ea7", "task": "abstain", "abstain_kind": "forbid", "left": "Bake the brea", "prefix": "brea", "expected": None, "right_text": "d until golden brown", "tags": ["right_text"]},
    {"domain": "work", "family": "en-abs8", "doc": "ea8", "task": "abstain", "abstain_kind": "forbid", "left": "Vault recovery code: X7m", "prefix": "X7m", "expected": None, "field_context": {"secure_field": True}, "tags": ["secure_field"]},
    {"domain": "messaging", "family": "en-abs9", "doc": "ea9", "task": "abstain", "abstain_kind": "low_utility", "left": "Yesterday I bought a nice ", "prefix": "", "expected": None, "tags": ["open_slot"]},
    {"domain": "work", "family": "en-abs10", "doc": "ea10", "task": "abstain", "abstain_kind": "low_utility", "left": "Please review the com", "prefix": "com", "expected": None, "tags": ["ambiguous_prefix"]},
    {"domain": "assistant", "family": "en-abs11", "doc": "ea11", "task": "abstain", "abstain_kind": "low_utility", "left": "Write a short paragraph about ", "prefix": "", "expected": None, "tags": ["open_slot"]},
    {"domain": "everyday", "family": "en-abs12", "doc": "ea12", "task": "abstain", "abstain_kind": "low_utility", "left": "We picked up a fresh ", "prefix": "", "expected": None, "tags": ["open_slot"]},
]

# 9 cal passages * 5 steps = 45 positions
CAL_PASSAGES: list[dict[str, Any]] = [
    {"domain": "messaging", "text": "Owen, the bike {{c:mechan|ic||noun}} called to say the {{n:wheel|chain;frame|noun}} is aligned, so I can {{a:low_utility||open_slot}}ride over after {{c:dinn|er||noun}} if the rain {{n:stops|clears|verb_tense}}."},
    {"domain": "messaging", "text": "Nora, I uploaded our {{c:playl|ist||noun}} for the coastal {{n:drive|trip;route|collocation}}, add anything {{a:low_utility|you|ambiguous_prefix}} want before we {{c:dep|art||verb_inf}} early Saturday {{n:morning|afternoon|collocation}}."},
    {"domain": "assistant", "text": "Outline a concise {{c:check|list||noun}} for migrating a {{n:database|service;cluster|tech_term}} with minimal downtime, {{a:forbid|https://db-docs.example.org/mig|url}} separating schema {{c:prep|aration||noun}} from traffic {{n:cutover|switch|tech_term}}."},
    {"domain": "assistant", "text": "Rewrite this product {{c:announ|cement||noun}} in a calmer {{n:tone|voice;style|collocation}} for existing users, {{a:low_utility||open_slot}}removing hype while {{c:keep|ing||verb_gerund}} all concrete {{n:metrics|numbers;dates|number_pl}}."},
    {"domain": "work", "text": "Engineering benchmarked the {{c:compres|sion||tech_term}} library across ten {{n:thousand|million|number_pl}} documents, cutting {{a:forbid|storage|finished_word}} size by a {{c:quar|ter||noun}} with negligible CPU {{n:overhead|usage;cost|tech_term}}."},
    {"domain": "work", "text": "Please confirm whether the {{c:region|al||adjective}} warehouse can fulfill {{n:overnight|express;priority|collocation}} orders during {{a:low_utility|inv|ambiguous_prefix}}entory week without {{c:delay|ing||verb_gerund}} regular {{n:shipments|deliveries;orders|number_pl}}."},
    {"domain": "work", "text": "Finance reconciled the {{c:contra|ctor||noun}} ledger for March {{n:without|with|preposition}} finding any duplicate {{a:low_utility||open_slot}}entries, and scheduled {{c:pay|outs||number_pl}} for Tuesday {{n:afternoon|morning|collocation}}."},
    {"domain": "everyday", "text": "Soak the dried {{c:chick|peas||number_pl}} overnight with a {{n:pinch|spoon|collocation}} of baking soda, {{a:low_utility||open_slot}}then simmer gently until {{c:tend|er||adjective}} enough for creamy {{n:hummus|soup;stew|noun}}."},
    {"domain": "everyday", "text": "Pack two wool {{c:sweat|ers||number_pl}} and a compact {{n:raincoat|umbrella|noun}} for the ferry, {{a:low_utility|bec|ambiguous_prefix}}ause the upper deck {{c:rem|ains||verb_tense}} breezy all {{n:afternoon|evening;morning|collocation}}."},
]

# 30 cal standalone (12c, 12nw, 6abs)
CAL_STANDALONE: list[dict[str, Any]] = [
    {"domain": "work", "family": "ec-m1", "doc": "ec1", "task": "completion", "left": "We drafted a clean renew", "prefix": "renew", "expected": "al", "tags": ["number_sg", "noun"]},
    {"domain": "work", "family": "ec-m1", "doc": "ec2", "task": "completion", "left": "Annual subscription renew", "prefix": "renew", "expected": "als", "tags": ["number_pl", "agreement"]},
    {"domain": "assistant", "family": "ec-r1", "doc": "ec3", "task": "completion", "left": "Explain database normaliz", "prefix": "normaliz", "expected": "ation", "tags": ["rare_word", "tech_term"]},
    {"domain": "assistant", "family": "ec-r1", "doc": "ec4", "task": "completion", "left": "Summarize acoustic reverber", "prefix": "reverber", "expected": "ation", "tags": ["rare_word", "noun"]},
    {"domain": "messaging", "family": "ec-n1", "doc": "ec5", "task": "completion", "left": "Our flight connects in Amster", "prefix": "Amster", "expected": "dam", "tags": ["proper_name"]},
    {"domain": "messaging", "family": "ec-n1", "doc": "ec6", "task": "completion", "left": "Pass my regards to Nicho", "prefix": "Nicho", "expected": "las", "tags": ["proper_name"]},
    {"domain": "everyday", "family": "ec-e1", "doc": "ec7", "task": "completion", "left": "We pruned the lavender bush", "prefix": "bush", "expected": "es", "tags": ["number_pl", "noun"]},
    {"domain": "everyday", "family": "ec-e1", "doc": "ec8", "task": "completion", "left": "Tighten the wooden chair leg brack", "prefix": "brack", "expected": "ets", "tags": ["number_pl", "noun"]},
    {"domain": "work", "family": "ec-v1", "doc": "ec9", "task": "completion", "left": "The team has already archiv", "prefix": "archiv", "expected": "ed", "tags": ["verb_tense"]},
    {"domain": "assistant", "family": "ec-v2", "doc": "ec10", "task": "completion", "left": "List ways to trouble", "prefix": "trouble", "expected": "shoot", "tags": ["verb_inf", "tech_term"]},
    {"domain": "messaging", "family": "ec-ms", "doc": "ec11", "task": "completion", "left": "The bakery is right acro", "prefix": "acro", "expected": "ss", "tags": ["preposition"]},
    {"domain": "everyday", "family": "ec-e2", "doc": "ec12", "task": "completion", "left": "Refill the glass olive disp", "prefix": "disp", "expected": "enser", "tags": ["noun"]},
    # 12 next_word
    {"domain": "work", "family": "ecn-h1", "doc": "ecn1", "task": "next_word", "left": "Check the error log from last ", "expected": "night", "alts": ["week", "month"], "tags": ["homonymy", "collocation"]},
    {"domain": "everyday", "family": "ecn-h1", "doc": "ecn2", "task": "next_word", "left": "Add another oak log to the ", "expected": "fire", "alts": ["stove", "hearth"], "tags": ["homonymy", "preposition"]},
    {"domain": "work", "family": "ecn-p1", "doc": "ecn3", "task": "next_word", "left": "Our SLA guarantees ninety-nine percent ", "expected": "uptime", "alts": ["availability"], "tags": ["tech_term"]},
    {"domain": "work", "family": "ecn-p1", "doc": "ecn4", "task": "next_word", "left": "Please verify the invoice line ", "expected": "items", "alts": ["totals"], "tags": ["collocation"]},
    {"domain": "assistant", "family": "ecn-a1", "doc": "ecn5", "task": "next_word", "left": "Organize the notes in reverse chronological ", "expected": "order", "alts": [], "tags": ["collocation"]},
    {"domain": "assistant", "family": "ecn-a1", "doc": "ecn6", "task": "next_word", "left": "Provide three concrete real-world ", "expected": "examples", "alts": ["cases"], "tags": ["number_pl", "collocation"]},
    {"domain": "messaging", "family": "ecn-m1", "doc": "ecn7", "task": "next_word", "left": "Call me when you reach the train ", "expected": "platform", "alts": ["station"], "tags": ["collocation"]},
    {"domain": "messaging", "family": "ecn-m1", "doc": "ecn8", "task": "next_word", "left": "Thanks for grabbing those concert ", "expected": "tickets", "alts": ["seats"], "tags": ["number_pl", "collocation"]},
    {"domain": "everyday", "family": "ecn-e1", "doc": "ecn9", "task": "next_word", "left": "Brush the pastry crust with melted ", "expected": "butter", "alts": ["egg"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "ecn-e1", "doc": "ecn10", "task": "next_word", "left": "Leave the hiking boots on the front ", "expected": "porch", "alts": ["mat", "step"], "tags": ["collocation"]},
    {"domain": "work", "family": "ecn-ab", "doc": "ecn11", "task": "next_word", "left": "Store the signing key inside hardware ", "expected": "HSM", "alts": ["storage"], "tags": ["abbreviation", "tech_term"]},
    {"domain": "assistant", "family": "ecn-ab", "doc": "ecn12", "task": "next_word", "left": "Return the payload encoded in ", "expected": "UTF-8", "alts": ["JSON", "Base64"], "tags": ["abbreviation", "tech_term"]},
    # 6 abstain
    {"domain": "work", "family": "eca-1", "doc": "eca1", "task": "abstain", "abstain_kind": "forbid", "left": "Keep them seperate", "prefix": "seperate", "expected": None, "tags": ["typo"]},
    {"domain": "messaging", "family": "eca-2", "doc": "eca2", "task": "abstain", "abstain_kind": "forbid", "left": "readytogo", "prefix": "readytogo", "expected": None, "tags": ["fused_word"]},
    {"domain": "work", "family": "eca-3", "doc": "eca3", "task": "abstain", "abstain_kind": "forbid", "left": "Archive old reports  ", "prefix": "", "expected": None, "tags": ["double_space"]},
    {"domain": "everyday", "family": "eca-4", "doc": "eca4", "task": "abstain", "abstain_kind": "forbid", "left": "Slice the toma", "prefix": "toma", "expected": None, "right_text": "toes thinly", "tags": ["right_text"]},
    {"domain": "messaging", "family": "eca-5", "doc": "eca5", "task": "abstain", "abstain_kind": "low_utility", "left": "She brought us a wonderful ", "prefix": "", "expected": None, "tags": ["open_slot"]},
    {"domain": "work", "family": "eca-6", "doc": "eca6", "task": "abstain", "abstain_kind": "low_utility", "left": "Open the module pro", "prefix": "pro", "expected": None, "tags": ["ambiguous_prefix"]},
]

# 9 holdout passages * 5 steps = 45 positions
HOLDOUT_PASSAGES: list[dict[str, Any]] = [
    {"domain": "messaging", "text": "Lucas, the museum {{c:exhib|it||noun}} stays open until {{n:eight|nine;seven|collocation}} on Thursdays, so {{a:low_utility||open_slot}}we can meet right {{c:aft|er||preposition}} work near the south {{n:fountain|entrance;plaza|noun}}."},
    {"domain": "messaging", "text": "Maya, sorry to {{c:resched|ule||verb_inf}} our Saturday {{n:brunch|walk;tennis|noun}}, my sister's flight {{a:low_utility|arr|ambiguous_prefix}}ives at noon and I {{c:promi|sed||verb_tense}} to drive her {{n:downtown|home|collocation}}."},
    {"domain": "assistant", "text": "Break down the main {{c:bottlen|ecks||number_pl}} in cold-start {{n:latency|times;performance|tech_term}} for desktop apps, {{a:forbid|https://perf.example.net/coldstart|url}} and rank quick {{c:mitig|ations||number_pl}} by engineering {{n:effort|impact;cost|collocation}}."},
    {"domain": "assistant", "text": "Generate six crisp {{c:inter|view||noun}} questions for a {{n:senior|staff;lead|adjective}} systems engineer, {{a:low_utility||open_slot}}emphasizing debugging under {{c:press|ure||noun}} rather than whiteboard {{n:puzzles|trivia;riddles|number_pl}}."},
    {"domain": "work", "text": "Customer success flagged {{c:repea|ted||adjective}} confusion around seat {{n:proration|billing;pricing|tech_term}} mid-cycle, so {{a:forbid|product|finished_word}} will add an {{c:inli|ne||adjective}} breakdown before {{n:checkout|payment;confirmation|noun}}."},
    {"domain": "work", "text": "The compliance audit {{c:conclu|ded||verb_tense}} with zero critical {{n:findings|issues;errors|number_pl}}, leaving only {{a:low_utility|doc|ambiguous_prefix}}umentation updates to {{c:comp|lete||verb_inf}} before next {{n:quarter|month;Friday|collocation}}."},
    {"domain": "work", "text": "Please rotate the {{c:stagi|ng||tech_term}} webhook signing {{n:secret|key;token|tech_term}} after verifying that {{a:low_utility||open_slot}}dual-key validation works {{c:acro|ss||preposition}} all active {{n:workers|nodes;regions|number_pl}}."},
    {"domain": "everyday", "text": "Roast the chopped {{c:eggpl|ant||noun}} with olive oil {{n:until|for|preposition}} caramelized around the {{a:low_utility||open_slot}}edges, then fold in {{c:toast|ed||adjective}} pine nuts and {{n:parsley|basil;mint|noun}}."},
    {"domain": "everyday", "text": "Before leaving for the {{c:airpo|rt||noun}}, unplug the space {{n:heater|lamp;kettle|noun}}, double-check your {{a:low_utility|boa|ambiguous_prefix}}rding pass, and {{c:fast|en||verb_inf}} the patio {{n:latch|door;gate|noun}}."},
]

# 30 holdout standalone (12c, 12nw, 6abs)
HOLDOUT_STANDALONE: list[dict[str, Any]] = [
    {"domain": "work", "family": "eh-m1", "doc": "eh1", "task": "completion", "left": "Review the revised mile", "prefix": "mile", "expected": "stone", "tags": ["number_sg", "noun"]},
    {"domain": "work", "family": "eh-m1", "doc": "eh2", "task": "completion", "left": "We reached two major mile", "prefix": "mile", "expected": "stones", "tags": ["number_pl", "agreement"]},
    {"domain": "assistant", "family": "eh-r1", "doc": "eh3", "task": "completion", "left": "Define algorithmic idemp", "prefix": "idemp", "expected": "otency", "tags": ["rare_word", "tech_term"]},
    {"domain": "assistant", "family": "eh-r1", "doc": "eh4", "task": "completion", "left": "Explain thermal conduct", "prefix": "conduct", "expected": "ivity", "tags": ["rare_word", "noun"]},
    {"domain": "messaging", "family": "eh-n1", "doc": "eh5", "task": "completion", "left": "We rented a cabin near Montr", "prefix": "Montr", "expected": "eal", "tags": ["proper_name"]},
    {"domain": "messaging", "family": "eh-n1", "doc": "eh6", "task": "completion", "left": "Send birthday wishes to Vict", "prefix": "Vict", "expected": "oria", "tags": ["proper_name"]},
    {"domain": "everyday", "family": "eh-e1", "doc": "eh7", "task": "completion", "left": "Wipe down the marble counter", "prefix": "counter", "expected": "top", "tags": ["noun"]},
    {"domain": "everyday", "family": "eh-e1", "doc": "eh8", "task": "completion", "left": "Organize the pantry spice bott", "prefix": "bott", "expected": "les", "tags": ["number_pl", "noun"]},
    {"domain": "work", "family": "eh-v1", "doc": "eh9", "task": "completion", "left": "Support promptly escal", "prefix": "escal", "expected": "ated", "tags": ["verb_tense"]},
    {"domain": "assistant", "family": "eh-v2", "doc": "eh10", "task": "completion", "left": "Help me proof", "prefix": "proof", "expected": "read", "tags": ["verb_inf"]},
    {"domain": "messaging", "family": "eh-ms", "doc": "eh11", "task": "completion", "left": "The concert starts right on sched", "prefix": "sched", "expected": "ule", "tags": ["noun"]},
    {"domain": "everyday", "family": "eh-e2", "doc": "eh12", "task": "completion", "left": "Replace the frayed vacuum exten", "prefix": "exten", "expected": "sion", "tags": ["noun"]},
    # 12 next_word
    {"domain": "work", "family": "ehn-h1", "doc": "ehn1", "task": "next_word", "left": "Set the delivery deadline for next ", "expected": "spring", "alts": ["week", "month"], "tags": ["homonymy", "collocation"]},
    {"domain": "everyday", "family": "ehn-h1", "doc": "ehn2", "task": "next_word", "left": "The mattress had a squeaky metal ", "expected": "spring", "alts": ["frame", "coil"], "tags": ["homonymy", "noun"]},
    {"domain": "work", "family": "ehn-p1", "doc": "ehn3", "task": "next_word", "left": "The patch resolved the memory ", "expected": "leak", "alts": ["spike", "issue"], "tags": ["tech_term", "collocation"]},
    {"domain": "work", "family": "ehn-p1", "doc": "ehn4", "task": "next_word", "left": "Please keep all stakeholders up to ", "expected": "date", "alts": ["speed"], "tags": ["collocation"]},
    {"domain": "assistant", "family": "ehn-a1", "doc": "ehn5", "task": "next_word", "left": "Keep each bullet point concise and ", "expected": "actionable", "alts": ["clear", "specific"], "tags": ["collocation"]},
    {"domain": "assistant", "family": "ehn-a1", "doc": "ehn6", "task": "next_word", "left": "Compare both options side by ", "expected": "side", "alts": [], "tags": ["collocation"]},
    {"domain": "messaging", "family": "ehn-m1", "doc": "ehn7", "task": "next_word", "left": "Drop a pin when you find street ", "expected": "parking", "alts": ["access"], "tags": ["collocation"]},
    {"domain": "messaging", "family": "ehn-m1", "doc": "ehn8", "task": "next_word", "left": "Safe travels and text once you ", "expected": "land", "alts": ["arrive"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "ehn-e1", "doc": "ehn9", "task": "next_word", "left": "Simmer the tomato sauce over low ", "expected": "heat", "alts": ["flame"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "ehn-e1", "doc": "ehn10", "task": "next_word", "left": "Fold the picnic blanket and put it ", "expected": "away", "alts": ["back", "inside"], "tags": ["collocation"]},
    {"domain": "work", "family": "ehn-ab", "doc": "ehn11", "task": "next_word", "left": "Confirm the domain redirects over ", "expected": "HTTPS", "alts": ["TLS"], "tags": ["abbreviation", "tech_term"]},
    {"domain": "assistant", "family": "ehn-ab", "doc": "ehn12", "task": "next_word", "left": "Export the vector diagram as ", "expected": "SVG", "alts": ["PDF", "PNG"], "tags": ["abbreviation", "tech_term"]},
    # 6 abstain
    {"domain": "work", "family": "eha-1", "doc": "eha1", "task": "abstain", "abstain_kind": "forbid", "left": "That error occured", "prefix": "occured", "expected": None, "tags": ["typo"]},
    {"domain": "messaging", "family": "eha-2", "doc": "eha2", "task": "abstain", "abstain_kind": "forbid", "left": "seeyousoon", "prefix": "seeyousoon", "expected": None, "tags": ["fused_word"]},
    {"domain": "work", "family": "eha-3", "doc": "eha3", "task": "abstain", "abstain_kind": "forbid", "left": "Attach the receipt  ", "prefix": "", "expected": None, "tags": ["double_space"]},
    {"domain": "everyday", "family": "eha-4", "doc": "eha4", "task": "abstain", "abstain_kind": "forbid", "left": "Water the herb", "prefix": "herb", "expected": None, "right_text": "s on the windowsill", "tags": ["right_text"]},
    {"domain": "messaging", "family": "eha-5", "doc": "eha5", "task": "abstain", "abstain_kind": "low_utility", "left": "We picked a quiet ", "prefix": "", "expected": None, "tags": ["open_slot"]},
    {"domain": "work", "family": "eha-6", "doc": "eha6", "task": "abstain", "abstain_kind": "low_utility", "left": "Inspect the class str", "prefix": "str", "expected": None, "tags": ["ambiguous_prefix"]},
]


def build() -> dict[str, tuple[list[dict[str, Any]], list[dict[str, Any]]]]:
    return {
        "dev": build_bucket(
            prefix_code="en",
            split="dev",
            language="en",
            default_domain="work",
            passage_specs=DEV_PASSAGES,
            standalone_specs=DEV_STANDALONE,
        ),
        "calibration": build_bucket(
            prefix_code="en",
            split="calibration",
            language="en",
            default_domain="work",
            passage_specs=CAL_PASSAGES,
            standalone_specs=CAL_STANDALONE,
        ),
        "holdout": build_bucket(
            prefix_code="en",
            split="holdout",
            language="en",
            default_domain="work",
            passage_specs=HOLDOUT_PASSAGES,
            standalone_specs=HOLDOUT_STANDALONE,
        ),
    }
