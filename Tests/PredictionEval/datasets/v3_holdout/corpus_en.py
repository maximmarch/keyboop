"""Freshly authored English corpus for Keyboop v3 sealed holdout (190 positions, 20 passages)."""

from __future__ import annotations

from typing import Any


EN_PASSAGES: list[dict[str, Any]] = [
    {
        "domain": "work",
        "text": (
            "During the quarterly reliability review we {{c:identi|fied|fying|verb_tense,long_sentence}} "
            "three bottlenecks in the ingestion {{n:pipeline|service;queue|tech_term,ambiguous_continuation}} "
            "that caused delayed alerts across regional clusters and we should {{a:low_utility||open_slot}} "
            "schedule a {{c:follow|up||collocation}} {{n:audit|review;session|work_messaging,ambiguous_continuation}} "
            "before next Thursday afternoon."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Our finance analyst {{c:reconc|iled||verb_tense,business_russian}} the vendor invoices from "
            "last quarter against the signed purchase {{n:orders|contracts;agreements|collocation,ambiguous_continuation}} "
            "and noticed a minor discrepancy in the {{a:low_utility|pro|ambiguous_prefix}} "
            "prorated {{c:subscr|iption||tech_term}} {{n:fees|charges;costs|long_sentence,ambiguous_continuation}} "
            "billed to the Dublin subsidiary."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Please circulate the revised onboarding {{c:handb|ook||noun,work_messaging}} to every "
            "incoming mentor so they know which access {{n:tickets|requests;permissions|tech_term,ambiguous_continuation}} "
            "need approval during the first forty-eight {{a:low_utility||open_slot}} "
            "hours after an engineer {{c:comple|tes|ted|verb_tense}} security {{n:orientation|training;briefing|collocation,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "work",
        "text": (
            "After migrating the telemetry dashboard to a leaner {{c:stor|age||tech_term}} engine, "
            "median chart rendering {{n:latency|time;speed|tech_term,ambiguous_continuation}} dropped "
            "below ninety milliseconds even when operators {{a:low_utility|fil|ambiguous_prefix}} "
            "filtered {{c:multip|le||adjective}} regional {{n:shards|nodes;clusters|tech_term,long_sentence}} simultaneously."
        ),
    },
    {
        "domain": "work",
        "text": (
            "Could you double-check the seating {{c:arrang|ement||request,noun}} for Tuesday's "
            "partner summit because two keynote {{n:speakers|guests;panelists|ambiguous_continuation}} "
            "requested quiet booths near the {{a:low_utility||open_slot}} "
            "main {{c:audito|rium||noun}} before their morning {{n:rehearsal|briefing;check|work_messaging,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Hey, my flight touched down in Zurich and the baggage {{c:carou|sel||everyday_messaging,noun}} "
            "is moving super slowly, so I will probably catch the later {{n:train|shuttle;express|ambiguous_continuation}} "
            "and text you once I reach {{a:low_utility||open_slot}} "
            "the {{c:down|town||colloquial}} hotel {{n:lobby|entrance;reception|everyday_messaging,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Thanks for lending me your hiking {{c:backp|ack||everyday_messaging,noun}} over the "
            "long weekend; I washed the dusty {{n:straps|pockets;liner|ambiguous_continuation}} "
            "and left a fresh pair of {{a:low_utility|wo|ambiguous_prefix}} "
            "wool socks inside the {{c:zipp|ered||adjective}} front {{n:pocket|compartment;pouch|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Are you still up for grabbing sourdough {{c:piz|za||colloquial,qa}} near the riverside "
            "market tonight, or would you rather {{n:cook|order;eat|ambiguous_continuation}} "
            "something quick at home while we {{a:low_utility||open_slot}} "
            "watch the {{c:champi|onship||noun}} semi-final {{n:match|game;broadcast|everyday_messaging,ambiguous_continuation}}?"
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Apologies for missing your audio memo earlier—my phone {{c:batt|ery||everyday_messaging,noun}} "
            "died right as I stepped onto the {{n:ferry|platform;tram|ambiguous_continuation}}, "
            "and I only found a spare {{a:low_utility||open_slot}} "
            "charging {{c:cab|le||noun}} after reaching the {{n:harbor|station;pier|everyday_messaging,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "messaging",
        "text": (
            "Remember to bring a lightweight {{c:rainc|oat||everyday_messaging,noun}} for Saturday's "
            "botanical walk because the coastal {{n:forecast|weather;radar|ambiguous_continuation}} "
            "shows scattered showers rolling in right {{a:low_utility|aft|ambiguous_prefix}} "
            "after our {{c:picn|ic||noun}} lunch beside the {{n:greenhouse|pond;pavilion|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Explain in plain terms how a cold-water heat {{c:excha|nger||qa,tech_term}} "
            "recovers thermal {{n:energy|heat|tech_term,ambiguous_continuation}} from household "
            "drainage pipes without mixing clean {{a:low_utility||open_slot}} "
            "drinking {{c:wat|er||noun}} with outgoing {{n:graywater|wastewater;runoff|tech_term,long_sentence}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Draft a concise three-bullet checklist for {{c:calibr|ating||request,tech_term}} "
            "a studio condenser {{n:microphone|mic;preamp|tech_term,ambiguous_continuation}} "
            "in an untreated bedroom so vocal {{a:low_utility|rec|ambiguous_prefix}} "
            "recordings avoid harsh {{c:sibil|ance||rare_word}} and low-frequency {{n:rumble|hum;noise|tech_term,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Compare the maintenance intervals of belt-drive commuter {{c:bicyc|les||qa,noun}} "
            "versus traditional chain {{n:drivetrains|gears;systems|tech_term,ambiguous_continuation}} "
            "when riding daily through winter slush and {{a:low_utility||open_slot}} "
            "salted {{c:pave|ment||noun}} along steep {{n:hills|inclines;streets|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Summarize the key differences between optimistic and {{c:pessim|istic||qa,tech_term}} "
            "row-level {{n:locking|concurrency;control|tech_term,ambiguous_continuation}} "
            "in relational databases when dozens of {{a:low_utility||open_slot}} "
            "workers {{c:concur|rently||adverb}} update inventory {{n:balances|counts;records|tech_term,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "assistant",
        "text": (
            "Suggest five vegetarian weeknight dinners that rely on {{c:pant|ry||request,noun}} "
            "lentils, roasted {{n:squash|carrots;peppers|ambiguous_continuation}}, and bright "
            "citrus dressings while staying under {{a:low_utility|thi|ambiguous_prefix}} "
            "thirty minutes of active {{c:prepa|ration||noun}} from chopping to {{n:serving|plating;table|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Every Sunday morning I grind roasted Ethiopian {{c:coff|ee||everyday_messaging,noun}} "
            "beans by hand, warm the ceramic {{n:dripper|carafe;mug|ambiguous_continuation}}, "
            "and listen to old jazz {{a:low_utility||open_slot}} "
            "vinyl {{c:reco|rds||noun}} while sunlight crosses the {{n:kitchen|wooden;oak|long_sentence,ambiguous_continuation}} floor."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Before repotting the overgrown monstera onto the {{c:balc|ony||noun}} "
            "bench, mix coarse orchid {{n:bark|soil;perlite|ambiguous_continuation}} with "
            "coconut coir so excess rain {{a:low_utility||open_slot}} "
            "drains {{c:effor|tlessly||adverb}} through the terracotta {{n:saucer|pot;holes|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "Our neighborhood library opened a quiet {{c:read|ing||noun}} courtyard "
            "lined with cedar {{n:benches|planters;tables|ambiguous_continuation}} and "
            "solar lanterns where students gather {{a:low_utility|dur|ambiguous_prefix}} "
            "during warm autumn {{c:even|ings||noun}} to finish {{n:essays|assignments;chapters|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "When packing fragile stoneware mugs for a cross-country {{c:reloc|ation||noun}}, "
            "wrap each handle separately in crumpled {{n:kraft|packing;tissue|ambiguous_continuation}} "
            "paper and cushion the bottom {{a:low_utility||open_slot}} "
            "of the cardboard {{c:cart|on||noun}} with folded {{n:towels|linens;blankets|long_sentence,ambiguous_continuation}}."
        ),
    },
    {
        "domain": "everyday",
        "text": (
            "At dusk the lighthouse beam swept across the {{c:pebb|le||noun}} "
            "cove while fishing {{n:trawlers|boats;vessels|ambiguous_continuation}} "
            "moored beside the timber pier and {{a:low_utility||open_slot}} "
            "seagulls {{c:sett|led||verb_tense}} along the weathered {{n:railings|pilings;roofs|long_sentence,ambiguous_continuation}}."
        ),
    },
]


EN_STANDALONE: list[dict[str, Any]] = [
    # --- 36 EN completions ---
    {"domain": "work", "family": "en-c01", "task": "completion", "left": "Our department approved the annual budg", "prefix": "budg", "expected": "et", "alts": ["eting"], "tags": ["work_messaging", "noun"]},
    {"domain": "work", "family": "en-c02", "task": "completion", "left": "Please share the parcel tracking numb", "prefix": "numb", "expected": "er", "alts": ["ers"], "tags": ["request", "work_messaging"]},
    {"domain": "work", "family": "en-c03", "task": "completion", "left": "The staging cluster finished deplo", "prefix": "deplo", "expected": "ying", "alts": ["yment"], "tags": ["tech_term", "verb_tense"]},
    {"domain": "work", "family": "en-c04", "task": "completion", "left": "Our legal counsel approved the amend", "prefix": "amend", "expected": "ment", "alts": ["ments"], "tags": ["work_messaging", "noun"]},
    {"domain": "work", "family": "en-c05", "task": "completion", "left": "Let us postpone the architectural walkth", "prefix": "walkth", "expected": "rough", "alts": [], "tags": ["work_messaging", "tech_term"]},
    {"domain": "work", "family": "en-c06", "task": "completion", "left": "She summarized the stakeholder feedb", "prefix": "feedb", "expected": "ack", "alts": [], "tags": ["work_messaging", "noun"]},
    {"domain": "work", "family": "en-c07", "task": "completion", "left": "Could you escalate that billing tick", "prefix": "tick", "expected": "et", "alts": ["ets"], "tags": ["request", "work_messaging"]},
    {"domain": "work", "family": "en-c08", "task": "completion", "left": "The encrypted backup archive passes integ", "prefix": "integ", "expected": "rity", "alts": [], "tags": ["tech_term", "noun"]},
    {"domain": "work", "family": "en-c09", "task": "completion", "left": "Security renewed the internal SSL certif", "prefix": "certif", "expected": "icate", "alts": ["icates"], "tags": ["tech_term", "noun"]},
    {"domain": "messaging", "family": "en-c10", "task": "completion", "left": "Running five minutes late, grab a tab", "prefix": "tab", "expected": "le", "alts": [], "tags": ["short_message", "colloquial"]},
    {"domain": "messaging", "family": "en-c11", "task": "completion", "left": "Just spotted a great bakery near the stat", "prefix": "stat", "expected": "ion", "alts": [], "tags": ["everyday_messaging", "noun"]},
    {"domain": "messaging", "family": "en-c12", "task": "completion", "left": "Have you packed your train voucher and passp", "prefix": "passp", "expected": "ort", "alts": [], "tags": ["qa", "everyday_messaging"]},
    {"domain": "messaging", "family": "en-c13", "task": "completion", "left": "I will call you right after the dent", "prefix": "dent", "expected": "ist", "alts": [], "tags": ["everyday_messaging", "short_message"]},
    {"domain": "messaging", "family": "en-c14", "task": "completion", "left": "Bring an extra sweater because the patio gets chil", "prefix": "chil", "expected": "ly", "alts": [], "tags": ["everyday_messaging", "adjective"]},
    {"domain": "messaging", "family": "en-c15", "task": "completion", "left": "Can we split the airport taxi fare tomor", "prefix": "tomor", "expected": "row", "alts": [], "tags": ["qa", "everyday_messaging"]},
    {"domain": "messaging", "family": "en-c16", "task": "completion", "left": "Left the spare apartment keys with our neigh", "prefix": "neigh", "expected": "bor", "alts": ["bors", "bour"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-c17", "task": "completion", "left": "That documentary about deep-sea volca", "prefix": "volca", "expected": "noes", "alts": ["nic"], "tags": ["everyday_messaging", "noun"]},
    {"domain": "messaging", "family": "en-c18", "task": "completion", "left": "Ping me after you finish unpack", "prefix": "unpack", "expected": "ing", "alts": [], "tags": ["short_message", "verb_tense"]},
    {"domain": "assistant", "family": "en-c19", "task": "completion", "left": "How do I configure automatic dark mode in Fire", "prefix": "Fire", "expected": "fox", "alts": [], "tags": ["qa", "brand", "casing"]},
    {"domain": "assistant", "family": "en-c20", "task": "completion", "left": "Explain why lithium iron phosphate batt", "prefix": "batt", "expected": "eries", "alts": ["ery"], "tags": ["qa", "tech_term"]},
    {"domain": "assistant", "family": "en-c21", "task": "completion", "left": "Convert thirty-five degrees Celsius into Fahren", "prefix": "Fahren", "expected": "heit", "alts": [], "tags": ["request", "casing"]},
    {"domain": "assistant", "family": "en-c22", "task": "completion", "left": "Write a concise regex to validate postal cod", "prefix": "cod", "expected": "es", "alts": ["e"], "tags": ["request", "tech_term"]},
    {"domain": "assistant", "family": "en-c23", "task": "completion", "left": "Why does sourdough starter sometimes smell like vine", "prefix": "vine", "expected": "gar", "alts": [], "tags": ["qa", "everyday_messaging"]},
    {"domain": "assistant", "family": "en-c24", "task": "completion", "left": "Compare the battery endurance of MacBook Air and Think", "prefix": "Think", "expected": "Pad", "alts": [], "tags": ["brand", "casing"]},
    {"domain": "assistant", "family": "en-c25", "task": "completion", "left": "List three open-source vector illustration pack", "prefix": "pack", "expected": "ages", "alts": ["s"], "tags": ["request", "tech_term"]},
    {"domain": "assistant", "family": "en-c26", "task": "completion", "left": "What causes chromatic aberration in wide-angle lens", "prefix": "lens", "expected": "es", "alts": [], "tags": ["qa", "tech_term"]},
    {"domain": "assistant", "family": "en-c27", "task": "completion", "left": "Translate this warranty clause into plain Engl", "prefix": "Engl", "expected": "ish", "alts": [], "tags": ["request", "casing"]},
    {"domain": "everyday", "family": "en-c28", "task": "completion", "left": "Roast the chopped hazelnuts until fragrant and gold", "prefix": "gold", "expected": "en", "alts": [], "tags": ["adjective", "collocation"]},
    {"domain": "everyday", "family": "en-c29", "task": "completion", "left": "The autumn frost covered every meadow grass bla", "prefix": "bla", "expected": "de", "alts": ["des"], "tags": ["noun"]},
    {"domain": "everyday", "family": "en-c30", "task": "completion", "left": "We tightened the loose brass hinge on the wardr", "prefix": "wardr", "expected": "obe", "alts": [], "tags": ["noun"]},
    {"domain": "everyday", "family": "en-c31", "task": "completion", "left": "Stir a spoonful of smoked paprika into the simmering lent", "prefix": "lent", "expected": "ils", "alts": ["il"], "tags": ["noun"]},
    {"domain": "everyday", "family": "en-c32", "task": "completion", "left": "My grandmother stitched a patchwork wool blank", "prefix": "blank", "expected": "et", "alts": ["ets"], "tags": ["noun"]},
    {"domain": "everyday", "family": "en-c33", "task": "completion", "left": "After the storm cleared we swept damp pine need", "prefix": "need", "expected": "les", "alts": [], "tags": ["noun", "collocation"]},
    {"domain": "everyday", "family": "en-c34", "task": "completion", "left": "He sketched the Roman aqueduct with charcoal penc", "prefix": "penc", "expected": "ils", "alts": ["il"], "tags": ["noun"]},
    {"domain": "everyday", "family": "en-c35", "task": "completion", "left": "Check whether the bicycle tire pressure gauge reads six", "prefix": "six", "expected": "ty", "alts": ["teen"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-c36", "task": "completion", "left": "Store fresh basil stems upright in a glass tumb", "prefix": "tumb", "expected": "ler", "alts": [], "tags": ["rare_word", "noun"]},
    # --- 36 EN next_words ---
    {"domain": "work", "family": "en-n01", "task": "next_word", "left": "Please review the attached quarterly ", "expected": "report", "alts": ["summary", "forecast", "budget"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "en-n02", "task": "next_word", "left": "We deployed the hotfix to our staging ", "expected": "environment", "alts": ["cluster", "server"], "tags": ["tech_term", "ambiguous_continuation"]},
    {"domain": "work", "family": "en-n03", "task": "next_word", "left": "Our incident commander opened a dedicated ", "expected": "channel", "alts": ["thread", "bridge", "ticket"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "en-n04", "task": "next_word", "left": "Every pull request must pass automated ", "expected": "tests", "alts": ["checks", "builds"], "tags": ["tech_term", "collocation"]},
    {"domain": "work", "family": "en-n05", "task": "next_word", "left": "The design system tokens are synced with ", "expected": "Figma", "alts": ["Storybook", "GitHub"], "tags": ["brand", "tech_term"]},
    {"domain": "work", "family": "en-n06", "task": "next_word", "left": "Let us align on the launch ", "expected": "timeline", "alts": ["schedule", "plan", "checklist"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "en-n07", "task": "next_word", "left": "Customer support flagged a recurring ", "expected": "issue", "alts": ["bug", "error", "problem"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "work", "family": "en-n08", "task": "next_word", "left": "Archive the deprecated feature ", "expected": "flags", "alts": ["branches", "endpoints"], "tags": ["tech_term", "request"]},
    {"domain": "work", "family": "en-n09", "task": "next_word", "left": "Legal requested a redlined copy of the ", "expected": "contract", "alts": ["agreement", "amendment"], "tags": ["work_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-n10", "task": "next_word", "left": "On my way, stuck in heavy ", "expected": "traffic", "alts": ["rain"], "tags": ["short_message", "collocation"]},
    {"domain": "messaging", "family": "en-n11", "task": "next_word", "left": "Grab two loaves of rye ", "expected": "bread", "alts": [], "tags": ["short_message", "collocation"]},
    {"domain": "messaging", "family": "en-n12", "task": "next_word", "left": "Meet me outside the north ", "expected": "entrance", "alts": ["exit", "gate"], "tags": ["short_message", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-n13", "task": "next_word", "left": "Happy birthday, hope you have an amazing ", "expected": "day", "alts": ["evening", "celebration", "weekend"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-n14", "task": "next_word", "left": "Can you pick up oat ", "expected": "milk", "alts": [], "tags": ["short_message", "collocation"]},
    {"domain": "messaging", "family": "en-n15", "task": "next_word", "left": "The concert tickets sold out within ", "expected": "minutes", "alts": ["seconds", "hours"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-n16", "task": "next_word", "left": "Send me your flight ", "expected": "number", "alts": ["details", "itinerary"], "tags": ["request", "collocation"]},
    {"domain": "messaging", "family": "en-n17", "task": "next_word", "left": "We rented a timber cottage near the ", "expected": "lake", "alts": ["river", "coast", "woods"], "tags": ["everyday_messaging", "ambiguous_continuation"]},
    {"domain": "messaging", "family": "en-n18", "task": "next_word", "left": "Do not forget to lock the back ", "expected": "door", "alts": ["gate"], "tags": ["short_message", "collocation"]},
    {"domain": "assistant", "family": "en-n19", "task": "next_word", "left": "What is the boiling point of ", "expected": "water", "alts": ["ethanol", "nitrogen"], "tags": ["qa", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "en-n20", "task": "next_word", "left": "How do I reset a forgotten ", "expected": "password", "alts": ["passcode", "key"], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "en-n21", "task": "next_word", "left": "Show a minimal Python script that parses ", "expected": "CSV", "alts": ["JSON", "XML", "YAML"], "tags": ["request", "tech_term", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "en-n22", "task": "next_word", "left": "Why do migratory birds fly in a V ", "expected": "formation", "alts": ["shape", "pattern"], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "en-n23", "task": "next_word", "left": "Recommend a gentle stretching ", "expected": "routine", "alts": ["sequence", "program"], "tags": ["request", "collocation"]},
    {"domain": "assistant", "family": "en-n24", "task": "next_word", "left": "Explain the difference between a mutex and a ", "expected": "semaphore", "alts": ["spinlock", "lock"], "tags": ["qa", "tech_term"]},
    {"domain": "assistant", "family": "en-n25", "task": "next_word", "left": "How long should I steep green ", "expected": "tea", "alts": ["leaves"], "tags": ["qa", "collocation"]},
    {"domain": "assistant", "family": "en-n26", "task": "next_word", "left": "Create a packing checklist for a winter ", "expected": "trip", "alts": ["hike", "vacation"], "tags": ["request", "ambiguous_continuation"]},
    {"domain": "assistant", "family": "en-n27", "task": "next_word", "left": "What causes northern lights in the polar ", "expected": "sky", "alts": ["atmosphere", "regions"], "tags": ["qa", "ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n28", "task": "next_word", "left": "Whisk the egg yolks with lemon ", "expected": "juice", "alts": ["zest"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-n29", "task": "next_word", "left": "She watered the tomato seedlings every ", "expected": "morning", "alts": ["evening", "day"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n30", "task": "next_word", "left": "Fresh snowfall hushed the entire ", "expected": "neighborhood", "alts": ["valley", "street", "town"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n31", "task": "next_word", "left": "Warm the heavy copper saucepan over low ", "expected": "heat", "alts": ["flame"], "tags": ["collocation"]},
    {"domain": "everyday", "family": "en-n32", "task": "next_word", "left": "The wooden sailboat glided past the ", "expected": "lighthouse", "alts": ["pier", "harbor", "buoy"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n33", "task": "next_word", "left": "Sweep the sawdust off the workbench ", "expected": "surface", "alts": ["top", "before"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n34", "task": "next_word", "left": "We hung brass bells above the garden ", "expected": "gate", "alts": ["arch", "door"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n35", "task": "next_word", "left": "Fold the linen napkins neatly beside each ", "expected": "plate", "alts": ["fork", "glass"], "tags": ["ambiguous_continuation"]},
    {"domain": "everyday", "family": "en-n36", "task": "next_word", "left": "The antique pocket watch kept accurate ", "expected": "time", "alts": [], "tags": ["collocation"]},
    # --- 18 EN abstains (12 forbid + 6 low_utility) ---
    {"domain": "work", "family": "en-a01", "task": "abstain", "abstain_kind": "forbid", "left": "Inspect https://status.acme-cloud.test/inc", "prefix": "https://status.acme-cloud.test/inc", "tags": ["url"]},
    {"domain": "work", "family": "en-a02", "task": "abstain", "abstain_kind": "forbid", "left": "Open /opt/homebrew/etc/nginx/conf", "prefix": "/opt/homebrew/etc/nginx/conf", "tags": ["file_path"]},
    {"domain": "work", "family": "en-a03", "task": "abstain", "abstain_kind": "forbid", "left": "Email ops-alerts@acme-cloud.test", "prefix": "ops-alerts@acme-cloud.test", "tags": ["email"]},
    {"domain": "work", "family": "en-a04", "task": "abstain", "abstain_kind": "forbid", "left": "Run cargo test --worksp", "prefix": "--worksp", "tags": ["cli_flag", "code"]},
    {"domain": "work", "family": "en-a05", "task": "abstain", "abstain_kind": "forbid", "left": "const retryDelayMs = Math.min(max", "prefix": "Math.min(max", "tags": ["code"]},
    {"domain": "work", "family": "en-a06", "task": "abstain", "abstain_kind": "forbid", "left": "Enter vault master passph", "prefix": "passph", "tags": ["secure_field"], "field_context": {"secure_field": True}},
    {"domain": "work", "family": "en-a07", "task": "abstain", "abstain_kind": "forbid", "left": "Update the release checkl", "prefix": "checkl", "tags": ["window_switched"], "field_context": {"window_switched": True}},
    {"domain": "messaging", "family": "en-a08", "task": "abstain", "abstain_kind": "forbid", "left": "I will send the docu", "prefix": "docu", "tags": ["right_text"], "right_text": "ment after lunch"},
    {"domain": "messaging", "family": "en-a09", "task": "abstain", "abstain_kind": "forbid", "left": "Please check the calender", "prefix": "calender", "tags": ["typo"]},
    {"domain": "messaging", "family": "en-a10", "task": "abstain", "abstain_kind": "forbid", "left": "We visited Qzplxmnv", "prefix": "Qzplxmnv", "tags": ["unknown_word"]},
    {"domain": "everyday", "family": "en-a11", "task": "abstain", "abstain_kind": "forbid", "left": "The lantern glowed  ", "prefix": "", "tags": ["double_space"]},
    {"domain": "everyday", "family": "en-a12", "task": "abstain", "abstain_kind": "forbid", "left": "She already finished the notebook", "prefix": "notebook", "tags": ["finished_word"]},
    {"domain": "work", "family": "en-a13", "task": "abstain", "abstain_kind": "low_utility", "left": "We should consider ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "messaging", "family": "en-a14", "task": "abstain", "abstain_kind": "low_utility", "left": "I bought a weird ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "assistant", "family": "en-a15", "task": "abstain", "abstain_kind": "low_utility", "left": "Compare these two ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "everyday", "family": "en-a16", "task": "abstain", "abstain_kind": "low_utility", "left": "Inside the wooden box sat a ", "prefix": "", "tags": ["open_slot"]},
    {"domain": "work", "family": "en-a17", "task": "abstain", "abstain_kind": "low_utility", "left": "Review the new con", "prefix": "con", "tags": ["ambiguous_prefix"]},
    {"domain": "messaging", "family": "en-a18", "task": "abstain", "abstain_kind": "low_utility", "left": "We saw a huge str", "prefix": "str", "tags": ["ambiguous_prefix"]},
]
