#!/usr/bin/env python3
"""Build Keyboop's compact Russian morphology resource (morphology_ru_v1.json).

Supports three deterministic build modes producing the exact same v1 schema:
  1. --source pymorphy3       Reads pinned OpenCorpora rev 417150 via
                              pymorphy3-dicts-ru 2.4.417150.4580142 (same pin as
                              tools/build-completion-candidates.py).
  2. --source opencorpora-xml Reads a pinned OpenCorpora dict.opcorpora.xml
                              verifying revision="417150".
  3. --source local-lexicon   Offline deterministic fallback that induces
                              inflectional paradigms + exact closed-class grammar
                              from Keyboop's already-bundled OpenCorpora-417150-
                              filtered completion_dictionary_ru.json, words_ru.json,
                              and word_frequencies.json.

All modes emit Sources/Keyboop/Resources/morphology_ru_v1.json with version=1,
bit-packed 27-bit grammar tags, lemma table, and base-36 parse codes.
"""

from __future__ import annotations

import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import re
import sys
import unicodedata
import xml.etree.ElementTree as ET


RESOURCES = Path(__file__).resolve().parents[1] / "Sources/Keyboop/Resources"
DEFAULT_OUTPUT = RESOURCES / "morphology_ru_v1.json"
FORMAT_VERSION = 1
OPENCORPORA_REVISION = "417150"
RU_WORD_RE = re.compile(r"[а-яё]+")

# ---------------------------------------------------------------------------
# Bitfield layout (must match Sources/Keyboop/RussianMorphology.swift exactly)
# ---------------------------------------------------------------------------

POS_UNKNOWN = 0
POS_NOUN = 1
POS_ADJF = 2
POS_ADJS = 3
POS_VERB = 4
POS_INFN = 5
POS_PRTF = 6
POS_PRTS = 7
POS_GRND = 8
POS_NUMR = 9
POS_ADVB = 10
POS_NPRO = 11
POS_PRED = 12
POS_PREP = 13
POS_CONJ = 14
POS_PRCL = 15

CASE_NOMN = 1 << 0
CASE_GENT = 1 << 1
CASE_DATV = 1 << 2
CASE_ACCS = 1 << 3
CASE_ABLT = 1 << 4
CASE_LOCT = 1 << 5
CASE_ALL = CASE_NOMN | CASE_GENT | CASE_DATV | CASE_ACCS | CASE_ABLT | CASE_LOCT

NUM_SING = 1 << 0
NUM_PLUR = 1 << 1
NUM_BOTH = NUM_SING | NUM_PLUR

GEN_MASC = 1 << 0
GEN_FEMN = 1 << 1
GEN_NEUT = 1 << 2
GEN_ALL = GEN_MASC | GEN_FEMN | GEN_NEUT

ANIM_ANIM = 1 << 0
ANIM_INAN = 1 << 1
ANIM_BOTH = ANIM_ANIM | ANIM_INAN

TENSE_NONE = 0
TENSE_PAST = 1
TENSE_PRES = 2
TENSE_FUTR = 3

PERSON_NONE = 0
PERSON_1 = 1
PERSON_2 = 2
PERSON_3 = 3

MOOD_NONE = 0
MOOD_INDC = 1
MOOD_IMPR = 2

FLAG_PRONOMINAL = 1 << 0
FLAG_PROPER = 1 << 1
FLAG_GENITIVE_GOV = 1 << 2
FLAG_AUX = 1 << 3


def pack_tag(
    pos: int,
    cases: int = 0,
    number: int = 0,
    gender: int = 0,
    animacy: int = 0,
    tense: int = 0,
    person: int = 0,
    mood: int = 0,
    flags: int = 0,
) -> int:
    return (
        (pos & 0xF)
        | ((cases & 0x3F) << 4)
        | ((number & 0x3) << 10)
        | ((gender & 0x7) << 12)
        | ((animacy & 0x3) << 15)
        | ((tense & 0x3) << 17)
        | ((person & 0x3) << 19)
        | ((mood & 0x3) << 21)
        | ((flags & 0xF) << 23)
    )


def to_base36(value: int) -> str:
    alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
    if value == 0:
        return "0"
    digits = []
    while value > 0:
        value, rem = divmod(value, 36)
        digits.append(alphabet[rem])
    return "".join(reversed(digits))


# ---------------------------------------------------------------------------
# OpenCorpora tag mapping (shared by pymorphy3 and opencorpora-xml modes)
# ---------------------------------------------------------------------------

OC_POS_MAP = {
    "NOUN": POS_NOUN,
    "ADJF": POS_ADJF,
    "ADJS": POS_ADJS,
    "VERB": POS_VERB,
    "INFN": POS_INFN,
    "PRTF": POS_PRTF,
    "PRTS": POS_PRTS,
    "GRND": POS_GRND,
    "NUMR": POS_NUMR,
    "ADVB": POS_ADVB,
    "COMP": POS_ADVB,
    "NPRO": POS_NPRO,
    "PRED": POS_PRED,
    "PREP": POS_PREP,
    "CONJ": POS_CONJ,
    "PRCL": POS_PRCL,
    "INTJ": POS_PRCL,
}

OC_CASE_MAP = {
    "nomn": CASE_NOMN,
    "voct": CASE_NOMN,
    "gent": CASE_GENT,
    "gen1": CASE_GENT,
    "gen2": CASE_GENT,
    "datv": CASE_DATV,
    "accs": CASE_ACCS,
    "acc2": CASE_ACCS,
    "ablt": CASE_ABLT,
    "loct": CASE_LOCT,
    "loc1": CASE_LOCT,
    "loc2": CASE_LOCT,
}

PROPER_GRAMMEMES = {"Name", "Surn", "Patr", "Geox", "Orgn", "Trad"}
EXCLUDED_GRAMMEMES = {"Abbr", "Erro", "Arch"}

GENITIVE_GOVERNORS = {
    "нет", "много", "мало", "немного", "немало", "несколько",
    "сколько", "столько", "достаточно", "недостаточно",
    "большинство", "меньшинство", "множество", "полно",
    "нехватка", "отсутствие", "наличие",
}

# True minimal pairs where BOTH the е-spelling and ё-spelling are distinct standard Russian words.
YO_MINIMAL_PAIRS = {
    "все", "узнаем", "узнаете", "узнаешь", "узнает", "села", "небо",
    "мел", "ведро", "осел", "полет", "падеж", "совершенный",
    "совершенная", "совершенное", "совершенные", "передохнем",
    "передохнет", "передохнете", "передохнешь", "заем", "наем",
    "прием", "берет", "ведет", "летит", "несем", "везем",
}


def opencorpora_grammemes_to_tag(word: str, grammemes: set[str]) -> int | None:
    if not grammemes.isdisjoint(EXCLUDED_GRAMMEMES):
        return None
    pos = POS_UNKNOWN
    for g, code in OC_POS_MAP.items():
        if g in grammemes:
            pos = code
            break
    if pos == POS_UNKNOWN:
        return None

    cases = 0
    for g, bit in OC_CASE_MAP.items():
        if g in grammemes:
            cases |= bit

    number = 0
    if "sing" in grammemes:
        number |= NUM_SING
    if "plur" in grammemes:
        number |= NUM_PLUR

    gender = 0
    if "masc" in grammemes:
        gender |= GEN_MASC
    if "femn" in grammemes:
        gender |= GEN_FEMN
    if "neut" in grammemes:
        gender |= GEN_NEUT
    if "Ms-f" in grammemes:
        gender |= GEN_MASC | GEN_FEMN

    animacy = 0
    if "anim" in grammemes:
        animacy |= ANIM_ANIM
    if "inan" in grammemes:
        animacy |= ANIM_INAN

    tense = TENSE_NONE
    if "past" in grammemes:
        tense = TENSE_PAST
    elif "pres" in grammemes:
        tense = TENSE_PRES
    elif "futr" in grammemes:
        tense = TENSE_FUTR

    person = PERSON_NONE
    if "1per" in grammemes:
        person = PERSON_1
    elif "2per" in grammemes:
        person = PERSON_2
    elif "3per" in grammemes:
        person = PERSON_3

    mood = MOOD_NONE
    if "indc" in grammemes:
        mood = MOOD_INDC
    elif "impr" in grammemes:
        mood = MOOD_IMPR

    flags = 0
    if "Apro" in grammemes:
        flags |= FLAG_PRONOMINAL
    if not grammemes.isdisjoint(PROPER_GRAMMEMES):
        flags |= FLAG_PROPER
    if word in GENITIVE_GOVERNORS:
        flags |= FLAG_GENITIVE_GOV
    if "Impe" in grammemes or "Refl" in grammemes:
        flags |= FLAG_AUX

    return pack_tag(pos, cases, number, gender, animacy, tense, person, mood, flags)


# ---------------------------------------------------------------------------
# Resource loading helpers
# ---------------------------------------------------------------------------

def load_keyboop_russian_vocab(resources: Path) -> tuple[set[str], set[str], dict[str, int]]:
    words_ru = {
        unicodedata.normalize("NFC", w.lower())
        for w in json.loads((resources / "words_ru.json").read_text(encoding="utf-8"))
        if RU_WORD_RE.fullmatch(w.lower())
    }
    comp_raw = json.loads((resources / "completion_dictionary_ru.json").read_text(encoding="utf-8"))
    comp_freqs: dict[str, int] = {
        unicodedata.normalize("NFC", w.lower()): int(c)
        for w, c in comp_raw.get("frequencies", {}).items()
        if RU_WORD_RE.fullmatch(w.lower())
    }
    comp_words = {
        unicodedata.normalize("NFC", w.lower())
        for w in comp_raw.get("words", [])
        if RU_WORD_RE.fullmatch(w.lower())
    }
    base_freqs_raw = json.loads((resources / "word_frequencies.json").read_text(encoding="utf-8"))
    base_ru_freqs = {
        unicodedata.normalize("NFC", w.lower()): int(c)
        for w, c in base_freqs_raw.items()
        if RU_WORD_RE.fullmatch(w.lower())
    }
    full_vocab = words_ru | comp_words | set(comp_freqs.keys()) | set(base_ru_freqs.keys())
    target_vocab = comp_words | set(comp_freqs.keys()) | set(base_ru_freqs.keys())
    merged_freqs = dict(base_ru_freqs)
    for w, c in comp_freqs.items():
        merged_freqs[w] = max(merged_freqs.get(w, 0), c)
    return full_vocab, target_vocab, merged_freqs


# ---------------------------------------------------------------------------
# Mode 1: Direct extraction from pinned pymorphy3 (OpenCorpora rev 417150)
# ---------------------------------------------------------------------------

def build_from_pymorphy3(target_vocab: set[str]) -> tuple[dict[str, set[tuple[str, int]]], str]:
    from pymorphy3 import MorphAnalyzer

    morphology = MorphAnalyzer(lang="ru")
    rev = morphology.dictionary.meta.get("source_revision")
    if rev != OPENCORPORA_REVISION:
        raise ValueError(
            f"Expected OpenCorpora source revision {OPENCORPORA_REVISION} "
            f"(pymorphy3-dicts-ru 2.4.417150.4580142), got {rev!r}"
        )

    word_parses: dict[str, set[tuple[str, int]]] = defaultdict(set)
    # Include all closed-class words plus the ranked completion vocabulary.
    closed = set(build_closed_class_parses().keys())
    vocab = sorted(target_vocab | closed)
    for word in vocab:
        if not morphology.word_is_known(word, strict=True):
            continue
        for reading in morphology.parse(word):
            if not reading.is_known:
                continue
            tag = opencorpora_grammemes_to_tag(word, set(reading.tag.grammemes))
            if tag is None:
                continue
            lemma = unicodedata.normalize("NFC", reading.normal_form.lower())
            if RU_WORD_RE.fullmatch(lemma):
                word_parses[word].add((lemma, tag))
    return word_parses, "opencorpora-417150-pymorphy3"


# ---------------------------------------------------------------------------
# Mode 2: Direct extraction from pinned OpenCorpora dict.opcorpora.xml
# ---------------------------------------------------------------------------

def build_from_opencorpora_xml(xml_path: Path, target_vocab: set[str]) -> tuple[dict[str, set[tuple[str, int]]], str]:
    closed = set(build_closed_class_parses().keys())
    wanted = target_vocab | closed
    word_parses: dict[str, set[tuple[str, int]]] = defaultdict(set)
    revision_checked = False

    for event, elem in ET.iterparse(str(xml_path), events=("start", "end")):
        if event == "start" and elem.tag == "dictionary" and not revision_checked:
            rev = elem.attrib.get("revision")
            if rev != OPENCORPORA_REVISION:
                raise ValueError(f"Expected OpenCorpora XML revision {OPENCORPORA_REVISION}, got {rev!r}")
            revision_checked = True
        elif event == "end" and elem.tag == "lemma":
            l_elem = elem.find("l")
            if l_elem is not None:
                lemma_text = unicodedata.normalize("NFC", l_elem.attrib.get("t", "").lower())
                lemma_grams = {g.attrib["v"] for g in l_elem.findall("g") if "v" in g.attrib}
                if RU_WORD_RE.fullmatch(lemma_text):
                    for f_elem in elem.findall("f"):
                        form_text = unicodedata.normalize("NFC", f_elem.attrib.get("t", "").lower())
                        if form_text not in wanted:
                            continue
                        form_grams = lemma_grams | {g.attrib["v"] for g in f_elem.findall("g") if "v" in g.attrib}
                        tag = opencorpora_grammemes_to_tag(form_text, form_grams)
                        if tag is not None:
                            word_parses[form_text].add((lemma_text, tag))
            elem.clear()

    if not revision_checked:
        raise ValueError(f"Invalid OpenCorpora XML: missing <dictionary revision=\"{OPENCORPORA_REVISION}\">")
    return word_parses, "opencorpora-417150-xml"


# ---------------------------------------------------------------------------
# Mode 3: Offline deterministic builder (Closed-class + Paradigm Induction)
# ---------------------------------------------------------------------------

def add_forms(
    out: dict[str, set[tuple[str, int]]],
    lemma: str,
    forms: list[tuple[str, int]],
) -> None:
    for word, tag in forms:
        out[word].add((lemma, tag))


def build_closed_class_parses() -> dict[str, set[tuple[str, int]]]:
    """Exact Russian closed-class grammar + high-frequency irregular verbs & key homonyms."""
    out: dict[str, set[tuple[str, int]]] = defaultdict(set)

    # 1. Prepositions (PREP)
    prepositions = [
        "в", "во", "на", "о", "об", "обо", "с", "со", "к", "ко", "по", "за",
        "из", "изо", "от", "ото", "у", "для", "до", "без", "безо", "при",
        "про", "под", "подо", "над", "надо", "перед", "передо", "пред", "предо",
        "через", "после", "между", "меж", "среди", "около", "вокруг", "вместо",
        "кроме", "ради", "против", "благодаря", "вопреки", "согласно", "сквозь",
        "вдоль", "внутри", "вне", "мимо", "возле", "навстречу", "насчёт",
        "поверх", "помимо", "посреди", "посредине", "спустя", "свыше",
        "ввиду", "вследствие", "накануне", "посредством", "подобно",
        "напротив", "вблизи", "поперёк",
    ]
    for p in prepositions:
        flags = FLAG_GENITIVE_GOV if p in {"без", "безо"} else 0
        out[p].add((p, pack_tag(POS_PREP, flags=flags)))

    # 2. Genitive governors / predicatives / quantifiers
    pred_gen = ["нет", "нехватка", "отсутствие", "наличие"]
    for w in pred_gen:
        out[w].add((w, pack_tag(POS_PRED, flags=FLAG_GENITIVE_GOV)))
    quant_gen = [
        "много", "мало", "немного", "немало", "несколько", "сколько",
        "столько", "достаточно", "недостаточно", "полно",
    ]
    for w in quant_gen:
        out[w].add((w, pack_tag(POS_ADVB, flags=FLAG_GENITIVE_GOV)))
    noun_quant_gen = ["большинство", "меньшинство", "множество"]
    for w in noun_quant_gen:
        out[w].add((w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN, flags=FLAG_GENITIVE_GOV)))

    # Non-genitive predicatives
    for w in ["можно", "нельзя", "нужно", "надо", "важно", "жаль", "пора", "видно", "слышно", "понятно", "ясно"]:
        out[w].add((w, pack_tag(POS_PRED)))

    # 3. Personal & interrogative pronouns (NPRO)
    npro_defs = [
        ("я", [
            ("я", CASE_NOMN, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_1),
            ("меня", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_1),
            ("мне", CASE_DATV | CASE_LOCT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_1),
            ("мной", CASE_ABLT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_1),
            ("мною", CASE_ABLT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_1),
        ]),
        ("ты", [
            ("ты", CASE_NOMN, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_2),
            ("тебя", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_2),
            ("тебе", CASE_DATV | CASE_LOCT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_2),
            ("тобой", CASE_ABLT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_2),
            ("тобою", CASE_ABLT, NUM_SING, GEN_MASC | GEN_FEMN, PERSON_2),
        ]),
        ("он", [
            ("он", CASE_NOMN, NUM_SING, GEN_MASC, PERSON_3),
            ("его", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("него", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("ему", CASE_DATV, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("нему", CASE_DATV, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("им", CASE_ABLT, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("ним", CASE_ABLT, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
            ("нём", CASE_LOCT, NUM_SING, GEN_MASC | GEN_NEUT, PERSON_3),
        ]),
        ("она", [
            ("она", CASE_NOMN, NUM_SING, GEN_FEMN, PERSON_3),
            ("её", CASE_GENT | CASE_ACCS, NUM_SING, GEN_FEMN, PERSON_3),
            ("неё", CASE_GENT | CASE_ACCS, NUM_SING, GEN_FEMN, PERSON_3),
            ("ей", CASE_DATV | CASE_ABLT | CASE_LOCT, NUM_SING, GEN_FEMN, PERSON_3),
            ("ней", CASE_DATV | CASE_ABLT | CASE_LOCT, NUM_SING, GEN_FEMN, PERSON_3),
        ]),
        ("оно", [
            ("оно", CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, PERSON_3),
        ]),
        ("мы", [
            ("мы", CASE_NOMN, NUM_PLUR, 0, PERSON_1),
            ("нас", CASE_GENT | CASE_ACCS | CASE_LOCT, NUM_PLUR, 0, PERSON_1),
            ("нам", CASE_DATV, NUM_PLUR, 0, PERSON_1),
            ("нами", CASE_ABLT, NUM_PLUR, 0, PERSON_1),
        ]),
        ("вы", [
            ("вы", CASE_NOMN, NUM_PLUR, 0, PERSON_2),
            ("вас", CASE_GENT | CASE_ACCS | CASE_LOCT, NUM_PLUR, 0, PERSON_2),
            ("вам", CASE_DATV, NUM_PLUR, 0, PERSON_2),
            ("вами", CASE_ABLT, NUM_PLUR, 0, PERSON_2),
        ]),
        ("они", [
            ("они", CASE_NOMN, NUM_PLUR, 0, PERSON_3),
            ("их", CASE_GENT | CASE_ACCS | CASE_LOCT, NUM_PLUR, 0, PERSON_3),
            ("них", CASE_GENT | CASE_ACCS | CASE_LOCT, NUM_PLUR, 0, PERSON_3),
            ("им", CASE_DATV, NUM_PLUR, 0, PERSON_3),
            ("ним", CASE_DATV, NUM_PLUR, 0, PERSON_3),
            ("ими", CASE_ABLT, NUM_PLUR, 0, PERSON_3),
            ("ними", CASE_ABLT, NUM_PLUR, 0, PERSON_3),
        ]),
        ("кто", [
            ("кто", CASE_NOMN, NUM_SING, GEN_MASC, PERSON_3),
            ("кого", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC, PERSON_3),
            ("кому", CASE_DATV, NUM_SING, GEN_MASC, PERSON_3),
            ("кем", CASE_ABLT, NUM_SING, GEN_MASC, PERSON_3),
            ("ком", CASE_LOCT, NUM_SING, GEN_MASC, PERSON_3),
        ]),
        ("что", [
            ("что", CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, PERSON_3),
            ("чего", CASE_GENT, NUM_SING, GEN_NEUT, PERSON_3),
            ("чему", CASE_DATV, NUM_SING, GEN_NEUT, PERSON_3),
            ("чем", CASE_ABLT, NUM_SING, GEN_NEUT, PERSON_3),
            ("чём", CASE_LOCT, NUM_SING, GEN_NEUT, PERSON_3),
        ]),
        ("себя", [
            ("себя", CASE_GENT | CASE_ACCS, NUM_BOTH, 0, PERSON_NONE),
            ("себе", CASE_DATV | CASE_LOCT, NUM_BOTH, 0, PERSON_NONE),
            ("собой", CASE_ABLT, NUM_BOTH, 0, PERSON_NONE),
            ("собою", CASE_ABLT, NUM_BOTH, 0, PERSON_NONE),
        ]),
        ("никто", [
            ("никто", CASE_NOMN, NUM_SING, GEN_MASC, PERSON_3),
            ("никого", CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC, PERSON_3),
            ("никому", CASE_DATV, NUM_SING, GEN_MASC, PERSON_3),
            ("никем", CASE_ABLT, NUM_SING, GEN_MASC, PERSON_3),
            ("ником", CASE_LOCT, NUM_SING, GEN_MASC, PERSON_3),
        ]),
        ("ничто", [
            ("ничто", CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, PERSON_3),
            ("ничего", CASE_GENT, NUM_SING, GEN_NEUT, PERSON_3),
            ("ничему", CASE_DATV, NUM_SING, GEN_NEUT, PERSON_3),
            ("ничем", CASE_ABLT, NUM_SING, GEN_NEUT, PERSON_3),
            ("ничём", CASE_LOCT, NUM_SING, GEN_NEUT, PERSON_3),
        ]),
    ]
    for lemma, entries in npro_defs:
        for word, cases, num, gen, per in entries:
            out[word].add((lemma, pack_tag(POS_NPRO, cases, num, gen, person=per)))

    # 3b. Cardinal numerals (NUMR) so they are never misparsed as feminine nouns
    numr_defs = [
        ("два", [
            ("два", CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC | GEN_NEUT),
            ("две", CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN),
            ("двух", CASE_GENT | CASE_LOCT | CASE_ACCS, NUM_PLUR, 0),
            ("двум", CASE_DATV, NUM_PLUR, 0),
            ("двумя", CASE_ABLT, NUM_PLUR, 0),
        ]),
        ("оба", [
            ("оба", CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC | GEN_NEUT),
            ("обе", CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN),
            ("обоих", CASE_GENT | CASE_LOCT | CASE_ACCS, NUM_PLUR, GEN_MASC | GEN_NEUT),
            ("обеих", CASE_GENT | CASE_LOCT | CASE_ACCS, NUM_PLUR, GEN_FEMN),
            ("обоим", CASE_DATV, NUM_PLUR, GEN_MASC | GEN_NEUT),
            ("обеим", CASE_DATV, NUM_PLUR, GEN_FEMN),
            ("обоими", CASE_ABLT, NUM_PLUR, GEN_MASC | GEN_NEUT),
            ("обеими", CASE_ABLT, NUM_PLUR, GEN_FEMN),
        ]),
        ("три", [
            ("три", CASE_NOMN | CASE_ACCS, NUM_PLUR, 0),
            ("трёх", CASE_GENT | CASE_LOCT | CASE_ACCS, NUM_PLUR, 0),
            ("трём", CASE_DATV, NUM_PLUR, 0),
            ("тремя", CASE_ABLT, NUM_PLUR, 0),
        ]),
        ("четыре", [
            ("четыре", CASE_NOMN | CASE_ACCS, NUM_PLUR, 0),
            ("четырёх", CASE_GENT | CASE_LOCT | CASE_ACCS, NUM_PLUR, 0),
            ("четырём", CASE_DATV, NUM_PLUR, 0),
            ("четырьмя", CASE_ABLT, NUM_PLUR, 0),
        ]),
    ]
    for lemma, entries in numr_defs:
        for word, cases, num, gen in entries:
            out[word].add((lemma, pack_tag(POS_NUMR, cases, num, gen)))
    for lemma, stem in [
        ("пять", "пят"), ("шесть", "шест"), ("семь", "сем"), ("восемь", "восьм"),
        ("девять", "девят"), ("десять", "десят"), ("одиннадцать", "одиннадцат"),
        ("двенадцать", "двенадцат"), ("тринадцать", "тринадцат"), ("четырнадцать", "четырнадцат"),
        ("пятнадцать", "пятнадцат"), ("шестнадцать", "шестнадцат"), ("семнадцать", "семнадцат"),
        ("восемнадцать", "восемнадцат"), ("девятнадцать", "девятнадцат"),
        ("двадцать", "двадцат"), ("тридцать", "тридцат"),
    ]:
        add_forms(out, lemma, [
            (lemma, pack_tag(POS_NUMR, CASE_NOMN | CASE_ACCS, NUM_PLUR)),
            (stem + "и", pack_tag(POS_NUMR, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_PLUR)),
            (stem + "ью", pack_tag(POS_NUMR, CASE_ABLT, NUM_PLUR)),
        ])
    for lemma, obl in [("сорок", "сорока"), ("девяносто", "девяноста"), ("сто", "ста")]:
        add_forms(out, lemma, [
            (lemma, pack_tag(POS_NUMR, CASE_NOMN | CASE_ACCS, NUM_PLUR)),
            (obl, pack_tag(POS_NUMR, CASE_GENT | CASE_DATV | CASE_ABLT | CASE_LOCT, NUM_PLUR)),
        ])

    # 3c. High-frequency modal/predicative short adjectives (ADJS)
    for lemma, m, f, n, p in [
        ("должный", "должен", "должна", "должно", "должны"),
        ("готовый", "готов", "готова", "готово", "готовы"),
        ("нужный", "нужен", "нужна", "нужно", "нужны"),
        ("радый", "рад", "рада", "радо", "рады"),
        ("обязанный", "обязан", "обязана", "обязано", "обязаны"),
        ("способный", "способен", "способна", "способно", "способны"),
        ("согласный", "согласен", "согласна", "согласно", "согласны"),
        ("уверенный", "уверен", "уверена", "уверено", "уверены"),
        ("видный", "виден", "видна", "видно", "видны"),
    ]:
        add_forms(out, lemma, [
            (m, pack_tag(POS_ADJS, number=NUM_SING, gender=GEN_MASC)),
            (f, pack_tag(POS_ADJS, number=NUM_SING, gender=GEN_FEMN)),
            (n, pack_tag(POS_ADJS, number=NUM_SING, gender=GEN_NEUT)),
            (p, pack_tag(POS_ADJS, number=NUM_PLUR)),
        ])

    # 4. Pronominal adjectives (Apro: ваш, наш, мой, твой, свой, этот, тот, весь, сам, один, такой, какой, который, каждый, любой, другой, некоторый, самый, иной, всякий, никакой, чей)
    def add_apro(lemma: str, m_nom: str, f_nom: str, n_nom: str, p_nom: str,
                 mn_gen: str, mn_dat: str, mn_abl: str, mn_loc: str,
                 f_acc: str, f_obl: str, p_gen: str, p_dat: str, p_abl: str) -> None:
        fl = FLAG_PRONOMINAL
        forms = [
            (m_nom, pack_tag(POS_ADJF, CASE_NOMN, NUM_SING, GEN_MASC, flags=fl)),
            (m_nom, pack_tag(POS_ADJF, CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN, flags=fl)),
            (f_nom, pack_tag(POS_ADJF, CASE_NOMN, NUM_SING, GEN_FEMN, flags=fl)),
            (n_nom, pack_tag(POS_ADJF, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, flags=fl)),
            (p_nom, pack_tag(POS_ADJF, CASE_NOMN, NUM_PLUR, 0, flags=fl)),
            (p_nom, pack_tag(POS_ADJF, CASE_ACCS, NUM_PLUR, 0, ANIM_INAN, flags=fl)),
            (mn_gen, pack_tag(POS_ADJF, CASE_GENT, NUM_SING, GEN_MASC | GEN_NEUT, flags=fl)),
            (mn_gen, pack_tag(POS_ADJF, CASE_ACCS, NUM_SING, GEN_MASC, ANIM_ANIM, flags=fl)),
            (mn_dat, pack_tag(POS_ADJF, CASE_DATV, NUM_SING, GEN_MASC | GEN_NEUT, flags=fl)),
            (mn_abl, pack_tag(POS_ADJF, CASE_ABLT, NUM_SING, GEN_MASC | GEN_NEUT, flags=fl)),
            (mn_loc, pack_tag(POS_ADJF, CASE_LOCT, NUM_SING, GEN_MASC | GEN_NEUT, flags=fl)),
            (f_acc, pack_tag(POS_ADJF, CASE_ACCS, NUM_SING, GEN_FEMN, flags=fl)),
            (f_obl, pack_tag(POS_ADJF, CASE_GENT | CASE_DATV | CASE_ABLT | CASE_LOCT, NUM_SING, GEN_FEMN, flags=fl)),
            (p_gen, pack_tag(POS_ADJF, CASE_GENT | CASE_LOCT, NUM_PLUR, 0, flags=fl)),
            (p_gen, pack_tag(POS_ADJF, CASE_ACCS, NUM_PLUR, 0, ANIM_ANIM, flags=fl)),
            (p_dat, pack_tag(POS_ADJF, CASE_DATV, NUM_PLUR, 0, flags=fl)),
            (p_abl, pack_tag(POS_ADJF, CASE_ABLT, NUM_PLUR, 0, flags=fl)),
        ]
        add_forms(out, lemma, forms)

    add_apro("ваш", "ваш", "ваша", "ваше", "ваши", "вашего", "вашему", "вашим", "вашем", "вашу", "вашей", "ваших", "вашим", "вашими")
    add_apro("наш", "наш", "наша", "наше", "наши", "нашего", "нашему", "нашим", "нашем", "нашу", "нашей", "наших", "нашим", "нашими")
    add_apro("мой", "мой", "моя", "моё", "мои", "моего", "моему", "моим", "моём", "мою", "моей", "моих", "моим", "моими")
    add_apro("твой", "твой", "твоя", "твоё", "твои", "твоего", "твоему", "твоим", "твоём", "твою", "твоей", "твоих", "твоим", "твоими")
    add_apro("свой", "свой", "своя", "своё", "свои", "своего", "своему", "своим", "своём", "свою", "своей", "своих", "своим", "своими")
    add_apro("этот", "этот", "эта", "это", "эти", "этого", "этому", "этим", "этом", "эту", "этой", "этих", "этим", "этими")
    add_apro("тот", "тот", "та", "то", "те", "того", "тому", "тем", "том", "ту", "той", "тех", "тем", "теми")
    add_apro("весь", "весь", "вся", "всё", "все", "всего", "всему", "всем", "всём", "всю", "всей", "всех", "всем", "всеми")
    # Also "все" as plural nominal pronoun ("все пришли") and "всё" as neuter nominal pronoun ("всё прошло")
    out["все"].add(("весь", pack_tag(POS_NPRO, CASE_NOMN | CASE_ACCS, NUM_PLUR, 0, person=PERSON_3, flags=FLAG_PRONOMINAL)))
    out["всё"].add(("весь", pack_tag(POS_NPRO, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, person=PERSON_3, flags=FLAG_PRONOMINAL)))
    add_apro("один", "один", "одна", "одно", "одни", "одного", "одному", "одним", "одном", "одну", "одной", "одних", "одним", "одними")
    add_apro("сам", "сам", "сама", "само", "сами", "самого", "самому", "самим", "самом", "саму", "самой", "самих", "самим", "самими")
    add_apro("самый", "самый", "самая", "самое", "самые", "самого", "самому", "самым", "самом", "самую", "самой", "самых", "самым", "самыми")
    add_apro("такой", "такой", "такая", "такое", "такие", "такого", "такому", "таким", "таком", "такую", "такой", "таких", "таким", "такими")
    add_apro("какой", "какой", "какая", "какое", "какие", "какого", "какому", "каким", "каком", "какую", "какой", "каких", "каким", "какими")
    add_apro("никакой", "никакой", "никакая", "никакое", "никакие", "никакого", "никакому", "никаким", "никаком", "никакую", "никакой", "никаких", "никаким", "никакими")
    add_apro("каждый", "каждый", "каждая", "каждое", "каждые", "каждого", "каждому", "каждым", "каждом", "каждую", "каждой", "каждых", "каждым", "каждыми")
    add_apro("любой", "любой", "любая", "любое", "любые", "любого", "любому", "любым", "любом", "любую", "любой", "любых", "любым", "любыми")
    add_apro("другой", "другой", "другая", "другое", "другие", "другого", "другому", "другим", "другом", "другую", "другой", "других", "другим", "другими")
    add_apro("который", "который", "которая", "которое", "которые", "которого", "которому", "которым", "котором", "которую", "которой", "которых", "которым", "которыми")
    add_apro("некоторый", "некоторый", "некоторая", "некоторое", "некоторые", "некоторого", "некоторому", "некоторым", "некотором", "некоторую", "некоторой", "некоторых", "некоторым", "некоторыми")
    add_apro("всякий", "всякий", "всякая", "всякое", "всякие", "всякого", "всякому", "всяким", "всяком", "всякую", "всякой", "всяких", "всяким", "всякими")
    add_apro("иной", "иной", "иная", "иное", "иные", "иного", "иному", "иным", "ином", "иную", "иной", "иных", "иным", "иными")
    add_apro("чей", "чей", "чья", "чьё", "чьи", "чьего", "чьему", "чьим", "чьём", "чью", "чьей", "чьих", "чьим", "чьими")

    # 5. Conjunctions & particles & common adverbs
    for w in ["и", "а", "но", "или", "либо", "да", "что", "чтобы", "если", "когда", "пока", "хотя", "потому", "поэтому", "однако", "зато", "ведь", "словно", "будто", "чем", "как"]:
        out[w].add((w, pack_tag(POS_CONJ)))
    for w in ["не", "ни", "бы", "ли", "же", "вот", "вон", "даже", "лишь", "только", "именно", "уж", "ведь", "пусть", "пускай", "разве", "неужели"]:
        out[w].add((w, pack_tag(POS_PRCL)))
    for w in [
        "уже", "ещё", "всегда", "никогда", "часто", "редко", "быстро", "медленно",
        "тоже", "также", "сейчас", "теперь", "вчера", "сегодня", "завтра", "скоро",
        "давно", "очень", "просто", "почти", "совсем", "вместе", "снова", "опять",
        "тут", "там", "здесь", "хорошо", "плохо", "верно", "точно", "правильно",
        "более", "менее", "слишком", "сразу", "потом", "затем", "обычно", "иногда",
        "где", "куда", "откуда", "почему", "зачем", "тогда", "назад", "вперёд",
        "вниз", "внизу", "вверх", "вверху", "снаружи", "вообще", "конечно", "например",
        "наконец", "впервые", "раньше", "позже", "рано", "поздно", "больше", "меньше",
        "лучше", "хуже", "быстрее", "проще", "чаще", "ближе", "дальше", "выше", "ниже",
        "пожалуйста", "спасибо", "ладно", "возможно", "действительно", "обязательно",
        "случайно", "спокойно", "кратко", "наверняка", "вероятно", "особенно",
        "примерно", "приблизительно", "вдвоём", "втроём", "поровну", "никак", "нигде",
        "никуда", "отсюда", "оттуда", "сюда", "туда", "везде", "всюду", "домой", "дома",
        "вряд",
    ]:
        out[w].add((w, pack_tag(POS_ADVB)))

    # 6. Exact high-frequency irregular verbs & key homonyms (including стать/сталь, узнать/узнавать, прийти, печь, стекло, etc.)
    def add_verb(
        lemma: str,
        tense_np: int,
        np_forms: tuple[str, str, str, str, str, str] | None,
        past_forms: tuple[str, str, str, str] | None,
        impr: list[str] | None = None,
    ) -> None:
        out[lemma].add((lemma, pack_tag(POS_INFN)))
        if np_forms:
            p1s, p2s, p3s, p1p, p2p, p3p = np_forms
            for w, num, per in [
                (p1s, NUM_SING, PERSON_1), (p2s, NUM_SING, PERSON_2), (p3s, NUM_SING, PERSON_3),
                (p1p, NUM_PLUR, PERSON_1), (p2p, NUM_PLUR, PERSON_2), (p3p, NUM_PLUR, PERSON_3),
            ]:
                if w:
                    out[w].add((lemma, pack_tag(POS_VERB, number=num, tense=tense_np, person=per, mood=MOOD_INDC)))
        if past_forms:
            pm, pf, pn, pp = past_forms
            for w, num, gen in [
                (pm, NUM_SING, GEN_MASC), (pf, NUM_SING, GEN_FEMN),
                (pn, NUM_SING, GEN_NEUT), (pp, NUM_PLUR, 0),
            ]:
                if w:
                    out[w].add((lemma, pack_tag(POS_VERB, number=num, gender=gen, tense=TENSE_PAST, mood=MOOD_INDC)))
        if impr:
            for idx, w in enumerate(impr):
                num = NUM_SING if idx == 0 else NUM_PLUR
                out[w].add((lemma, pack_tag(POS_VERB, number=num, mood=MOOD_IMPR)))

    # Key homonym: стать (VERB) vs сталь (NOUN femn)
    add_verb("стать", TENSE_FUTR, ("стану", "станешь", "станет", "станем", "станете", "станут"),
             ("стал", "стала", "стало", "стали"), ["стань", "станьте"])
    add_forms(out, "сталь", [
        ("сталь", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("стали", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("стали", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ("сталью", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("сталей", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ("сталям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ("сталями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ("сталях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
    ])

    # Key е/ё minimal pair: узнать (futr: узнаем) vs узнавать (pres: узнаём)
    add_verb("узнать", TENSE_FUTR, ("узнаю", "узнаешь", "узнает", "узнаем", "узнаете", "узнают"),
             ("узнал", "узнала", "узнало", "узнали"), ["узнай", "узнайте"])
    add_verb("узнавать", TENSE_PRES, ("узнаю", "узнаёшь", "узнаёт", "узнаём", "узнаёте", "узнают"),
             ("узнавал", "узнавала", "узнавало", "узнавали"), ["узнавай", "узнавайте"])

    # Key homonyms: печь (INFN + NOUN), стекло (VERB past neut + NOUN)
    add_verb("печь", TENSE_PRES, ("пеку", "печёшь", "печёт", "печём", "печёте", "пекут"),
             ("пёк", "пекла", "пекло", "пекли"), ["пеки", "пеките"])
    add_forms(out, "печь", [
        ("печь", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("печи", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("печи", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ("печью", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
        ("печей", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
    ])
    add_verb("стечь", TENSE_FUTR, ("стеку", "стечёшь", "стечёт", "стечём", "стечёте", "стекут"),
             ("стёк", "стекла", "стекло", "стекли"))
    add_forms(out, "стекло", [
        ("стекло", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ("стекла", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ("стеклу", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ("стеклом", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ("стекле", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ("стёкла", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
        ("стёкол", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
    ])

    # Core high-frequency irregular verbs
    add_verb("быть", TENSE_FUTR, ("буду", "будешь", "будет", "будем", "будете", "будут"),
             ("был", "была", "было", "были"), ["будь", "будьте"])
    out["есть"].add(("быть", pack_tag(POS_VERB, number=NUM_BOTH, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC)))
    add_verb("идти", TENSE_PRES, ("иду", "идёшь", "идёт", "идём", "идёте", "идут"),
             ("шёл", "шла", "шло", "шли"), ["иди", "идите"])
    add_verb("прийти", TENSE_FUTR, ("приду", "придёшь", "придёт", "придём", "придёте", "придут"),
             ("пришёл", "пришла", "пришло", "пришли"), ["приди", "придите"])
    add_verb("пойти", TENSE_FUTR, ("пойду", "пойдёшь", "пойдёт", "пойдём", "пойдёте", "пойдут"),
             ("пошёл", "пошла", "пошло", "пошли"), ["пойди", "пойдите"])
    add_verb("выйти", TENSE_FUTR, ("выйду", "выйдешь", "выйдет", "выйдем", "выйдете", "выйдут"),
             ("вышел", "вышла", "вышло", "вышли"), ["выйди", "выйдите"])
    add_verb("найти", TENSE_FUTR, ("найду", "найдёшь", "найдёт", "найдём", "найдёте", "найдут"),
             ("нашёл", "нашла", "нашло", "нашли"), ["найди", "найдите"])
    add_verb("пройти", TENSE_FUTR, ("пройду", "пройдёшь", "пройдёт", "пройдём", "пройдёте", "пройдут"),
             ("прошёл", "прошла", "прошло", "прошли"), ["пройди", "пройдите"])
    add_verb("перейти", TENSE_FUTR, ("перейду", "перейдёшь", "перейдёт", "перейдём", "перейдёте", "перейдут"),
             ("перешёл", "перешла", "перешло", "перешли"), ["перейди", "перейдите"])
    add_verb("уйти", TENSE_FUTR, ("уйду", "уйдёшь", "уйдёт", "уйдём", "уйдёте", "уйдут"),
             ("ушёл", "ушла", "ушло", "ушли"), ["уйди", "уйдите"])
    add_verb("мочь", TENSE_PRES, ("могу", "можешь", "может", "можем", "можете", "могут"),
             ("мог", "могла", "могло", "могли"))
    add_verb("помочь", TENSE_FUTR, ("помогу", "поможешь", "поможет", "поможем", "поможете", "помогут"),
             ("помог", "помогла", "помогло", "помогли"), ["помоги", "помогите"])
    add_verb("хотеть", TENSE_PRES, ("хочу", "хочешь", "хочет", "хотим", "хотите", "хотят"),
             ("хотел", "хотела", "хотело", "хотели"))
    add_verb("дать", TENSE_FUTR, ("дам", "дашь", "даст", "дадим", "дадите", "дадут"),
             ("дал", "дала", "дало", "дали"), ["дай", "дайте"])
    add_verb("давать", TENSE_PRES, ("даю", "даёшь", "даёт", "даём", "даёте", "дают"),
             ("давал", "давала", "давало", "давали"), ["давай", "давайте"])
    add_verb("казаться", TENSE_PRES, ("кажусь", "кажешься", "кажется", "кажемся", "кажетесь", "кажутся"),
             ("казался", "казалась", "казалось", "казались"))
    add_verb("создать", TENSE_FUTR, ("создам", "создашь", "создаст", "создадим", "создадите", "создадут"),
             ("создал", "создала", "создало", "создали"), ["создай", "создайте"])
    add_verb("передать", TENSE_FUTR, ("передам", "передашь", "передаст", "передадим", "передадите", "передадут"),
             ("передал", "передала", "передало", "передали"), ["передай", "передайте"])
    add_verb("взять", TENSE_FUTR, ("возьму", "возьмёшь", "возьмёт", "возьмём", "возьмёте", "возьмут"),
             ("взял", "взяла", "взяло", "взяли"), ["возьми", "возьмите"])
    add_verb("начать", TENSE_FUTR, ("начну", "начнёшь", "начнёт", "начнём", "начнёте", "начнут"),
             ("начал", "начала", "начало", "начали"), ["начни", "начните"])
    add_verb("понять", TENSE_FUTR, ("пойму", "поймёшь", "поймёт", "поймём", "поймёте", "поймут"),
             ("понял", "поняла", "поняло", "поняли"), ["пойми", "поймите"])
    add_verb("принять", TENSE_FUTR, ("приму", "примешь", "примет", "примем", "примете", "примут"),
             ("принял", "приняла", "приняло", "приняли"), ["прими", "примите"])
    add_verb("жить", TENSE_PRES, ("живу", "живёшь", "живёт", "живём", "живёте", "живут"),
             ("жил", "жила", "жило", "жили"), ["живи", "живите"])
    add_verb("писать", TENSE_PRES, ("пишу", "пишешь", "пишет", "пишем", "пишете", "пишут"),
             ("писал", "писала", "писало", "писали"), ["пиши", "пишите"])
    add_verb("написать", TENSE_FUTR, ("напишу", "напишешь", "напишет", "напишем", "напишете", "напишут"),
             ("написал", "написала", "написало", "написали"), ["напиши", "напишите"])
    add_verb("сказать", TENSE_FUTR, ("скажу", "скажешь", "скажет", "скажем", "скажете", "скажут"),
             ("сказал", "сказала", "сказало", "сказали"), ["скажи", "скажите"])
    add_verb("показать", TENSE_FUTR, ("покажу", "покажешь", "покажет", "покажем", "покажете", "покажут"),
             ("показал", "показала", "показало", "показали"), ["покажи", "покажите"])
    add_verb("ждать", TENSE_PRES, ("жду", "ждёшь", "ждёт", "ждём", "ждёте", "ждут"),
             ("ждал", "ждала", "ждало", "ждали"), ["жди", "ждите"])
    add_verb("вести", TENSE_PRES, ("веду", "ведёшь", "ведёт", "ведём", "ведёте", "ведут"),
             ("вёл", "вела", "вело", "вели"), ["веди", "ведите"])
    add_verb("провести", TENSE_FUTR, ("проведу", "проведёшь", "проведёт", "проведём", "проведёте", "проведут"),
             ("провёл", "провела", "провело", "провели"), ["проведи", "проведите"])
    add_verb("рассмотреть", TENSE_FUTR, ("рассмотрю", "рассмотришь", "рассмотрит", "рассмотрим", "рассмотрите", "рассмотрят"),
             ("рассмотрел", "рассмотрела", "рассмотрело", "рассмотрели"), ["рассмотри", "рассмотрите"])
    add_verb("видеть", TENSE_PRES, ("вижу", "видишь", "видит", "видим", "видите", "видят"),
             ("видел", "видела", "видело", "видели"))
    add_verb("смотреть", TENSE_PRES, ("смотрю", "смотришь", "смотрит", "смотрим", "смотрите", "смотрят"),
             ("смотрел", "смотрела", "смотрело", "смотрели"), ["смотри", "смотрите"])
    add_verb("ехать", TENSE_PRES, ("еду", "едешь", "едет", "едем", "едете", "едут"),
             ("ехал", "ехала", "ехало", "ехали"))
    add_verb("приехать", TENSE_FUTR, ("приеду", "приедешь", "приедет", "приедем", "приедете", "приедут"),
             ("приехал", "приехала", "приехало", "приехали"))

    # Irregular neuter -мя nouns
    for lemma, stem in [("время", "времен"), ("имя", "имен"), ("знамя", "знамен"), ("племя", "племен"), ("семя", "семен")]:
        add_forms(out, lemma, [
            (lemma, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ем", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "а", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
        ])
    out["времён"].add(("время", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)))
    out["имён"].add(("имя", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)))

    # Irregular plural nouns
    add_forms(out, "человек", [
        ("человек", pack_tag(POS_NOUN, CASE_NOMN, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("человека", pack_tag(POS_NOUN, CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("человеку", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("человеком", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("человеке", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("люди", pack_tag(POS_NOUN, CASE_NOMN, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("людей", pack_tag(POS_NOUN, CASE_GENT | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("людям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("людьми", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("людях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
    ])
    add_forms(out, "год", [
        ("год", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("года", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("года", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("году", pack_tag(POS_NOUN, CASE_DATV | CASE_LOCT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("годом", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("годе", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("годы", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("годов", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("лет", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("годам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("годами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("годах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
    ])
    add_forms(out, "день", [
        ("день", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("дня", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("дню", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("днём", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("дне", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("дни", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("дней", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("дням", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("днями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("днях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
    ])
    add_forms(out, "путь", [
        ("путь", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("пути", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("пути", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("путём", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_INAN)),
        ("путей", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("путям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("путями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ("путях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
    ])
    add_forms(out, "ребёнок", [
        ("ребёнок", pack_tag(POS_NOUN, CASE_NOMN, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("ребёнка", pack_tag(POS_NOUN, CASE_GENT | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("ребёнку", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("ребёнком", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("ребёнке", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, ANIM_ANIM)),
        ("дети", pack_tag(POS_NOUN, CASE_NOMN, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("детей", pack_tag(POS_NOUN, CASE_GENT | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("детям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("детьми", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
        ("детях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_ANIM)),
    ])
    add_forms(out, "деньги", [
        ("деньги", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, 0, ANIM_INAN)),
        ("денег", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, 0, ANIM_INAN)),
        ("деньгам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, 0, ANIM_INAN)),
        ("деньгами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, 0, ANIM_INAN)),
        ("деньгах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, 0, ANIM_INAN)),
    ])
    add_forms(out, "мать", [
        ("мать", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_ANIM)),
        ("матери", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_ANIM)),
        ("матери", pack_tag(POS_NOUN, CASE_NOMN, NUM_PLUR, GEN_FEMN, ANIM_ANIM)),
        ("матерью", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_ANIM)),
        ("матерей", pack_tag(POS_NOUN, CASE_GENT | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_ANIM)),
        ("матерям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_ANIM)),
        ("матерями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_ANIM)),
        ("матерях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_ANIM)),
    ])
    # High-frequency substantivized adjectives (retain NOUN parses alongside ADJF)
    add_forms(out, "данные", [
        ("данные", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, 0, ANIM_INAN)),
        ("данных", pack_tag(POS_NOUN, CASE_GENT | CASE_LOCT, NUM_PLUR, 0, ANIM_INAN)),
        ("данным", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, 0, ANIM_INAN)),
        ("данными", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, 0, ANIM_INAN)),
    ])
    for lemma, gen, dat, abl, loc in [
        ("будущее", "будущего", "будущему", "будущим", "будущем"),
        ("прошлое", "прошлого", "прошлому", "прошлым", "прошлом"),
        ("настоящее", "настоящего", "настоящему", "настоящим", "настоящем"),
    ]:
        add_forms(out, lemma, [
            (lemma, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (gen, pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (dat, pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (abl, pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (loc, pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
        ])

    return out


VELARS = set("гкх")
SIBILANTS = set("жшщч")
VOWELS = set("аеёиоуыэюя")
CONSONANTS = set("бвгджзйклмнпрстфхцчшщ")

# Truly animate Russian noun suffixes (avoiding -ант/-ент/-ник which include inanimate вариант/документ/учебник)
ANIMATE_SUFFIXES = (
    "тель", "чик", "щик", "ист", "лог", "янин", "анин", "овец", "евец",
)
ANIMATE_NOUNS = {
    "клиент", "человек", "друг", "брат", "отец", "сын", "муж", "врач", "учитель",
    "коллега", "менеджер", "инженер", "разработчик", "дизайнер", "автор", "редактор",
    "директор", "руководитель", "пользователь", "участник", "сотрудник", "партнёр",
    "специалист", "клиентка", "сотрудница", "женщина", "мужчина", "девушка", "парень",
    "мальчик", "девочка", "мать", "дочь", "сестра", "жена", "гость", "сосед", "босс",
    "лидер", "эксперт", "студент", "ученик", "мастер", "агент", "робот", "консультант",
    "ассистент", "оппонент", "президент", "резидент", "корреспондент", "конкурент",
}


# Top proper nouns present in OpenSubtitles frequency lists that OpenCorpora tags as Name/Surn/Geox.
# Tagged with FLAG_PROPER in offline mode so proper nouns remain neutral even when lowercased.
COMMON_PROPER_LEMMAS = {
    "москва", "россия", "петербург", "лондон", "париж", "берлин", "киев", "минск",
    "америка", "европа", "китай", "япония", "германия", "франция", "италия", "испания",
    "иванов", "петров", "сидоров", "смирнов", "кузнецов", "попов", "соколов", "лебедев",
    "александр", "александра", "максим", "дмитрий", "сергей", "алексей", "андрей",
    "михаил", "иван", "николай", "владимир", "павел", "евгений", "антон", "виктор",
    "анна", "елена", "мария", "наталья", "ольга", "татьяна", "екатерина", "ирина",
    "светлана", "юлия", "анастасия", "дарья", "виктория", "марина", "олег", "роман",
}
PATRONYMIC_SUFFIXES = ("ович", "евич", "овна", "евна", "ична")


def is_proper_lemma(lemma: str) -> bool:
    if lemma in COMMON_PROPER_LEMMAS:
        return True
    if lemma.endswith("а") and lemma[:-1] in COMMON_PROPER_LEMMAS:
        return True
    return len(lemma) >= 6 and lemma.endswith(PATRONYMIC_SUFFIXES)


def build_from_local_lexicon(
    full_vocab: set[str],
    target_vocab: set[str],
) -> tuple[dict[str, set[tuple[str, int]]], str]:
    """Deterministically induce Russian inflectional paradigms from bundled OpenCorpora-filtered vocabulary."""
    out = build_closed_class_parses()
    closed_words = set(out.keys())
    closed_lemmas = {lemma for plist in out.values() for lemma, _ in plist}

    # Build index of canonical yo-forms so we skip redundant non-minimal-pair е-duplicates.
    yo_to_canonical: dict[str, set[str]] = defaultdict(set)
    for w in full_vocab:
        if "ё" in w:
            yo_to_canonical[w.replace("ё", "е")].add(w)

    def should_skip_redundant_e(word: str) -> bool:
        return "ё" not in word and word in yo_to_canonical and word not in YO_MINIMAL_PAIRS

    def is_attested(word: str) -> bool:
        if word in full_vocab:
            return True
        if "ё" in word and word.replace("ё", "е") in full_vocab:
            return True
        return False

    wanted = target_vocab | closed_words

    def is_wanted(word: str) -> bool:
        if word in wanted:
            return True
        if "ё" in word and word.replace("ё", "е") in wanted:
            return True
        return False

    def emit_if_attested(lemma: str, pairs: list[tuple[str, int]], min_forms: int) -> bool:
        attested_words = {w for w, _ in pairs if is_attested(w)}
        if len(attested_words) < min_forms:
            return False
        if not any(is_wanted(w) for w in attested_words):
            return False
        proper_bit = (FLAG_PROPER << 23) if is_proper_lemma(lemma) else 0
        for w, tag in pairs:
            if is_attested(w) and not should_skip_redundant_e(w):
                out[w].add((lemma, tag | proper_bit))
        return True

    # ------------------------------------------------------------------
    # 1. ADJECTIVES & ADJECTIVAL PARTICIPLES (ADJF / PRTF)
    # ------------------------------------------------------------------
    adj_stems_seen: set[str] = set()
    # Process -ый and -ий lemmas before -ой so новый/важный/каждый claim their stem before fem oblique новой/важной/каждой.
    adj_candidates = [w for w in sorted(full_vocab) if len(w) >= 4 and w.endswith(("ый", "ий", "ой"))]
    adj_candidates.sort(key=lambda w: (0 if w.endswith("ый") else (1 if w.endswith("ий") else 2), w))

    for w in adj_candidates:
        if w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-2]
        if len(stem) < 2:
            continue
        if w.endswith("ой") and (is_attested(stem + "ый") or (is_attested(stem + "ий") and not is_attested(stem + "ое"))):
            continue
        if stem in adj_stems_seen and not (w.endswith("ой") and is_attested(stem + "ое") and not is_attested(stem + "ый")):
            continue

        last = stem[-1]
        if w.endswith(("ый", "ой")):
            kind = "hard"
        elif last in VELARS or last in SIBILANTS:
            kind = "velar_sib"
        else:
            kind = "soft"

        is_participle = stem.endswith(("ющ", "ущ", "ящ", "ащ", "вш"))
        pos = POS_PRTF if is_participle else POS_ADJF

        if kind == "hard":
            f_nom, n_nom, p_nom = stem + "ая", stem + "ое", stem + "ые"
            mn_gen, mn_dat, mn_abl, mn_loc = stem + "ого", stem + "ому", stem + "ым", stem + "ом"
            f_acc, f_obl = stem + "ую", stem + "ой"
            p_gen, p_dat, p_abl = stem + "ых", stem + "ым", stem + "ыми"
        elif kind == "velar_sib":
            if last in VELARS:
                f_nom, n_nom, p_nom = stem + "ая", stem + "ое", stem + "ие"
                mn_gen, mn_dat, mn_abl, mn_loc = stem + "ого", stem + "ому", stem + "им", stem + "ом"
                f_acc, f_obl = stem + "ую", stem + "ой"
                p_gen, p_dat, p_abl = stem + "их", stem + "им", stem + "ими"
            else:
                f_nom, n_nom, p_nom = stem + "ая", stem + "ее", stem + "ие"
                mn_gen, mn_dat, mn_abl, mn_loc = stem + "его", stem + "ему", stem + "им", stem + "ем"
                f_acc, f_obl = stem + "ую", stem + "ей"
                p_gen, p_dat, p_abl = stem + "их", stem + "им", stem + "ими"
        else:
            f_nom, n_nom, p_nom = stem + "яя", stem + "ее", stem + "ие"
            mn_gen, mn_dat, mn_abl, mn_loc = stem + "его", stem + "ему", stem + "им", stem + "ем"
            f_acc, f_obl = stem + "юю", stem + "ей"
            p_gen, p_dat, p_abl = stem + "их", stem + "им", stem + "ими"

        diag = [f_nom, n_nom, p_nom, mn_gen, mn_dat, mn_abl, mn_loc, f_acc, f_obl, p_gen, p_abl]
        if sum(1 for f in diag if is_attested(f)) < 2:
            continue

        adj_stems_seen.add(stem)
        pairs = [
            (w, pack_tag(pos, CASE_NOMN, NUM_SING, GEN_MASC)),
            (w, pack_tag(pos, CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN)),
            (f_nom, pack_tag(pos, CASE_NOMN, NUM_SING, GEN_FEMN)),
            (n_nom, pack_tag(pos, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT)),
            (p_nom, pack_tag(pos, CASE_NOMN, NUM_PLUR, 0)),
            (p_nom, pack_tag(pos, CASE_ACCS, NUM_PLUR, 0, ANIM_INAN)),
            (mn_gen, pack_tag(pos, CASE_GENT, NUM_SING, GEN_MASC | GEN_NEUT)),
            (mn_gen, pack_tag(pos, CASE_ACCS, NUM_SING, GEN_MASC, ANIM_ANIM)),
            (mn_dat, pack_tag(pos, CASE_DATV, NUM_SING, GEN_MASC | GEN_NEUT)),
            (mn_abl, pack_tag(pos, CASE_ABLT, NUM_SING, GEN_MASC | GEN_NEUT)),
            (mn_loc, pack_tag(pos, CASE_LOCT, NUM_SING, GEN_MASC | GEN_NEUT)),
            (f_acc, pack_tag(pos, CASE_ACCS, NUM_SING, GEN_FEMN)),
            (f_obl, pack_tag(pos, CASE_GENT | CASE_DATV | CASE_ABLT | CASE_LOCT, NUM_SING, GEN_FEMN)),
            (p_gen, pack_tag(pos, CASE_GENT | CASE_LOCT, NUM_PLUR, 0)),
            (p_gen, pack_tag(pos, CASE_ACCS, NUM_PLUR, 0, ANIM_ANIM)),
            (p_dat, pack_tag(pos, CASE_DATV, NUM_PLUR, 0)),
            (p_abl, pack_tag(pos, CASE_ABLT, NUM_PLUR, 0)),
        ]
        if w.endswith("ой") and last in (VELARS | SIBILANTS):
            pairs.extend([
                (stem + "ие", pack_tag(pos, CASE_NOMN, NUM_PLUR, 0)),
                (stem + "ие", pack_tag(pos, CASE_ACCS, NUM_PLUR, 0, ANIM_INAN)),
                (stem + "их", pack_tag(pos, CASE_GENT | CASE_LOCT, NUM_PLUR, 0)),
                (stem + "их", pack_tag(pos, CASE_ACCS, NUM_PLUR, 0, ANIM_ANIM)),
                (stem + "им", pack_tag(pos, CASE_ABLT, NUM_SING, GEN_MASC | GEN_NEUT)),
                (stem + "им", pack_tag(pos, CASE_DATV, NUM_PLUR, 0)),
                (stem + "ими", pack_tag(pos, CASE_ABLT, NUM_PLUR, 0)),
            ])
        if emit_if_attested(w, pairs, min_forms=3):
            # Productive -о adverb derived from qualitative/relational adjective (e.g. случайно, обязательно, конструктивно)
            adv_form = stem + "о"
            if (
                kind in ("hard", "velar_sib")
                and not is_participle
                and len(stem) >= 3
                and is_attested(adv_form)
                and not is_attested(stem + "ом")
                and not should_skip_redundant_e(adv_form)
                and adv_form not in closed_words
            ):
                out[adv_form].add((adv_form, pack_tag(POS_ADVB)))

    # ------------------------------------------------------------------
    # 2. NOUNS (All major Russian declension classes)
    # ------------------------------------------------------------------
    neuter_ie_stems: set[str] = set()

    # 2a. Neuter -ие nouns (предложение, решение, изменение, развитие, открытие, занятие, ...)
    for w in sorted(full_vocab):
        if len(w) < 4 or not w.endswith("ие") or w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-2]
        unique_nom_oblique = [stem + "ию", stem + "ием", stem + "иям", stem + "иями", stem + "иях"]
        if stem in adj_stems_seen and not any(is_attested(f) for f in unique_nom_oblique):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ия", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ия", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ию", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ием", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ии", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ий", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "иям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "иями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "иях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
        ]
        oblique = [stem + "ию", stem + "ием", stem + "ии", stem + "иям", stem + "иями", stem + "иях"]
        if any(is_attested(f) for f in oblique):
            if emit_if_attested(w, pairs, min_forms=3):
                neuter_ie_stems.add(stem)

    # 2a-bis. Neuter -ье nouns (воскресенье, здоровье, счастье, платье, печенье, побережье, ...)
    for w in sorted(full_vocab):
        if len(w) < 4 or not w.endswith("ье") or w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-2]
        if len(stem) < 2:
            continue
        if not (is_attested(stem + "ья") or is_attested(stem + "ьем") or is_attested(stem + "ью")):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS | CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ья", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ья", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ью", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ьем", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ьём", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ьев", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ий", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ьям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ьями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ьях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
        ]
        emit_if_attested(w, pairs, min_forms=2)

    # 2b. Feminine -ия nouns (история, версия, компания, функция, позиция, категория, ...)
    for w in sorted(full_vocab):
        if len(w) < 4 or not w.endswith("ия") or w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-2]
        if stem in neuter_ie_stems or (is_attested(stem + "ие") and is_attested(stem + "ием")):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ии", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ии", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ию", pack_tag(POS_NOUN, CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ией", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ий", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "иям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "иями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "иях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ]
        if is_attested(stem + "ии") and (is_attested(stem + "ию") or is_attested(stem + "ией")):
            emit_if_attested(w, pairs, min_forms=3)

    # 2c. Feminine -а nouns (задача, система, книга, работа, встреча, ёлка, проблема, программа, ...)
    for w in sorted(full_vocab):
        if len(w) < 3 or not w.endswith("а") or w in closed_words or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        if len(stem) < 2 or stem[-1] not in CONSONANTS or stem in closed_words:
            continue
        last = stem[-1]
        gen_sg = stem + ("и" if (last in VELARS or last in SIBILANTS) else "ы")
        abl_sg_primary = stem + ("ей" if (last in SIBILANTS or last == "ц") else "ой")
        abl_sg_alt = stem + "ой" if last in SIBILANTS else stem + "ей"
        dat_loc = stem + "е"
        acc_sg = stem + "у"

        # Confirm feminine -а noun without colliding with masculine genitives (проекта, документа):
        # Either uniquely feminine instrumental (-ой/-ей) + 2 other forms, OR >=2 of (gen_sg, dat_loc, acc_sg)
        # when stem does not show masculine markers (-ом/-ем/-ов). Note: bare `stem` is the fem genitive plural
        # (таблиц, дач, касс, задач), so it must NOT be treated as a masculine marker!
        has_fem_abl = is_attested(abl_sg_primary) or (last in SIBILANTS and is_attested(abl_sg_alt))
        confirm = sum(1 for f in (gen_sg, dat_loc, acc_sg) if is_attested(f))
        masc_ablt = stem + ("ем" if last in (SIBILANTS | {"ц"}) else "ом")
        is_masc_like = is_attested(masc_ablt) or is_attested(stem + "ов")
        if has_fem_abl:
            if confirm < 2:
                continue
        else:
            if is_masc_like or confirm < 2:
                continue

        anim = ANIM_ANIM if w in ANIMATE_NOUNS else ANIM_INAN
        plur_nom_case = CASE_NOMN if anim == ANIM_ANIM else (CASE_NOMN | CASE_ACCS)
        plur_gen_case = (CASE_GENT | CASE_ACCS) if anim == ANIM_ANIM else CASE_GENT

        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN, NUM_SING, GEN_FEMN, anim)),
            (gen_sg, pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_FEMN, anim)),
            (gen_sg, pack_tag(POS_NOUN, plur_nom_case, NUM_PLUR, GEN_FEMN, anim)),
            (dat_loc, pack_tag(POS_NOUN, CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, anim)),
            (acc_sg, pack_tag(POS_NOUN, CASE_ACCS, NUM_SING, GEN_FEMN, anim)),
            (abl_sg_primary, pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, anim)),
            (stem + "ам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, anim)),
            (stem + "ами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, anim)),
            (stem + "ах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, anim)),
        ]
        if is_attested(abl_sg_alt) and last in SIBILANTS:
            pairs.append((abl_sg_alt, pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, anim)))
        if is_attested(stem):
            pairs.append((stem, pack_tag(POS_NOUN, plur_gen_case, NUM_PLUR, GEN_FEMN, anim)))
        if len(stem) >= 3 and stem[-1] == "к" and stem[-2] in CONSONANTS:
            fl_char = "е" if stem[-2] in (SIBILANTS | {"ц", "й", "ь"}) else "о"
            fl_gen = stem[:-1] + fl_char + "к"
            if is_attested(fl_gen):
                pairs.append((fl_gen, pack_tag(POS_NOUN, plur_gen_case, NUM_PLUR, GEN_FEMN, anim)))
        emit_if_attested(w, pairs, min_forms=3)

    # 2d. Feminine soft -я nouns (неделя, идея, статья, ...)
    for w in sorted(full_vocab):
        if len(w) < 3 or not w.endswith("я") or w.endswith("ия") or w in closed_words or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        if len(stem) < 2 or stem in closed_words:
            continue
        if not (is_attested(stem + "ю") and is_attested(stem + "е") and (is_attested(stem + "ей") or is_attested(stem + "ёй"))):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "е", pack_tag(POS_NOUN, CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ю", pack_tag(POS_NOUN, CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ей", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ёй", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ]
        if is_attested(stem + "ь"):
            pairs.append((stem + "ь", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)))
        if is_attested(stem + "й") and stem[-1] in VOWELS:
            pairs.append((stem + "й", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)))
        emit_if_attested(w, pairs, min_forms=3)

    # 2e. Feminine 3rd-declension -ь nouns (связь, часть, область, корректность, деталь, модель, запись, ...)
    # Exclude closed words (e.g. numerals пять..тридцать, мать, etc.) so numerals are never misparsed as nouns.
    for w in sorted(full_vocab):
        if len(w) < 3 or not w.endswith("ь") or w in closed_lemmas or w in closed_words or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        is_ost_noun = len(w) >= 5 and w.endswith("ость")
        has_fem3_evidence = (
            is_attested(stem + "и")
            and (
                is_attested(stem + "ью")
                or (
                    not is_attested(stem + "я")
                    and not is_attested(stem + "ю")
                    and not is_attested(stem + "ем")
                    and any(is_attested(stem + suf) for suf in ("ей", "ям", "ями", "ях"))
                )
            )
        )
        if not is_ost_noun and not has_fem3_evidence:
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_GENT | CASE_DATV | CASE_LOCT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ью", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_FEMN, ANIM_INAN)),
            (stem + "ей", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
            (stem + "ах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_FEMN, ANIM_INAN)),
        ]
        if is_ost_noun:
            for form, tag in pairs:
                if is_attested(form) and not should_skip_redundant_e(form):
                    out[form].add((w, tag))
        else:
            emit_if_attested(w, pairs, min_forms=3)

    # 2f. Neuter hard -о nouns (слово, дело, начало, окно, письмо, место, право, правило, средство, качество, ...)
    for w in sorted(full_vocab):
        if len(w) < 4 or not w.endswith("о") or w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        if len(stem) < 2 or stem[-1] not in CONSONANTS:
            continue
        if not is_attested(stem + "ом"):
            continue
        if sum(1 for f in (stem + "а", stem + "у", stem + "е", stem + "ам", stem + "ами") if is_attested(f)) < 2:
            continue
        if stem in adj_stems_seen and not is_attested(stem + "у") and not is_attested(stem + "ам"):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "а", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "а", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "у", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ом", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "е", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
            (stem + "ам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            (stem + "ах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
        ]
        if is_attested(stem) and not is_attested(stem + "ов"):
            pairs.append((stem, pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)))
        emit_if_attested(w, pairs, min_forms=3)

    # 2g. Neuter soft -е nouns (поле, море, сердце, солнце, ...)
    for w in sorted(full_vocab):
        if len(w) < 4 or not w.endswith("е") or w.endswith(("ие", "ое", "ее", "ые")) or w in closed_words or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        if is_attested(stem + "я") and is_attested(stem + "ю") and is_attested(stem + "ем"):
            pairs = [
                (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS | CASE_LOCT, NUM_SING, GEN_NEUT, ANIM_INAN)),
                (stem + "я", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_NEUT, ANIM_INAN)),
                (stem + "я", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
                (stem + "ю", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_NEUT, ANIM_INAN)),
                (stem + "ем", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_NEUT, ANIM_INAN)),
                (stem + "ей", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
                (stem + "ям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
                (stem + "ями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
                (stem + "ях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_NEUT, ANIM_INAN)),
            ]
            emit_if_attested(w, pairs, min_forms=3)

    # 2h. Masculine hard consonant nouns (проект, документ, клиент, вопрос, вариант, запуск, отчёт, стол, участник, ...)
    for w in sorted(full_vocab):
        if len(w) < 2 or w[-1] not in CONSONANTS or w[-1] == "й" or w in closed_words or should_skip_redundant_e(w):
            continue
        if w in adj_stems_seen and not is_attested(w + "ов"):
            continue
        oblique_stems = [w]
        if len(w) >= 4 and w.endswith(("ок", "ек", "ёк")) and w[-3] in CONSONANTS:
            oblique_stems.append(w[:-2] + "к")
        elif len(w) >= 4 and w.endswith("ец") and w[-3] in CONSONANTS:
            oblique_stems.append(w[:-2] + "ц")

        for stem in oblique_stems:
            slast = stem[-1]
            ablt_list = [stem + "ем", stem + "ом"] if slast == "ц" else [stem + ("ем" if slast in SIBILANTS else "ом")]
            plur_nom = stem + ("и" if slast in (VELARS | SIBILANTS) else "ы")
            plur_gen_list = [stem + "ев", stem + "ов"] if slast == "ц" else [stem + ("ей" if slast in SIBILANTS else "ов")]
            # Require uniquely masculine instrumental (-ом/-ем) OR genitive plural (-ов/-ев) so fem plural genitives (задач, встреч) never trigger,
            # OR attested masc gen+loc (stem+а, stem+е) when NOT a fem -а noun (no -ой/-ей).
            has_masc_marker = any(is_attested(a) for a in ablt_list) or (
                slast not in SIBILANTS and any(is_attested(g) for g in plur_gen_list)
            )
            has_clean_gen_loc = (
                is_attested(stem + "а")
                and is_attested(stem + "е")
                and not is_attested(stem + "ой")
                and not is_attested(stem + "ей")
            )
            if not has_masc_marker and not has_clean_gen_loc:
                continue
            diag = [stem + "а", stem + "у", stem + "е", plur_nom] + ablt_list + plur_gen_list
            min_diag = 3 if has_masc_marker else 2
            if sum(1 for f in set(diag) if is_attested(f)) < min_diag:
                continue

            is_anim = w in ANIMATE_NOUNS or any(w.endswith(suf) for suf in ANIMATE_SUFFIXES)
            anim = ANIM_ANIM if is_anim else ANIM_INAN
            sg_nom_case = CASE_NOMN if is_anim else (CASE_NOMN | CASE_ACCS)
            sg_gen_case = (CASE_GENT | CASE_ACCS) if is_anim else CASE_GENT
            pl_nom_case = CASE_NOMN if is_anim else (CASE_NOMN | CASE_ACCS)
            pl_gen_case = (CASE_GENT | CASE_ACCS) if is_anim else CASE_GENT

            pairs = [
                (w, pack_tag(POS_NOUN, sg_nom_case, NUM_SING, GEN_MASC, anim)),
                (stem + "а", pack_tag(POS_NOUN, sg_gen_case, NUM_SING, GEN_MASC, anim)),
                (stem + "у", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, anim)),
                (stem + "е", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, anim)),
                (plur_nom, pack_tag(POS_NOUN, pl_nom_case, NUM_PLUR, GEN_MASC, anim)),
                (stem + "ам", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, anim)),
                (stem + "ами", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, anim)),
                (stem + "ах", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, anim)),
            ]
            for ablt in ablt_list:
                pairs.append((ablt, pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, anim)))
            for plur_gen in plur_gen_list:
                pairs.append((plur_gen, pack_tag(POS_NOUN, pl_gen_case, NUM_PLUR, GEN_MASC, anim)))
            if is_attested(stem + "а") and any(is_attested(g) for g in plur_gen_list) and not is_attested(plur_nom):
                pairs.append((stem + "а", pack_tag(POS_NOUN, pl_nom_case, NUM_PLUR, GEN_MASC, anim)))
            emit_if_attested(w, pairs, min_forms=3)
            break

    # 2i. Masculine soft -й nouns (случай, комментарий, сценарий, критерий, герой, музей, ...)
    for w in sorted(full_vocab):
        if len(w) < 3 or not w.endswith("й") or w in closed_words or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        if stem in adj_stems_seen:
            continue
        # Exclude neuter -ие plural genitives (предложений, решений, изменений) and verb imperatives (работай -> работать)
        if w.endswith("ий") and (w[:-2] in neuter_ie_stems or is_attested(w[:-2] + "ие")):
            continue
        if w.endswith("ай") and is_attested(w[:-1] + "ть"):
            continue
        is_ii = w.endswith("ий")
        loc_sg = stem + ("и" if is_ii else "е")
        diag = [stem + "я", stem + "ю", stem + "ем", loc_sg, stem + "и", stem + "ев"]
        if sum(1 for f in diag if is_attested(f)) < 3 or not is_attested(stem + "я") or not is_attested(stem + "ев"):
            continue
        pairs = [
            (w, pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_SING, GEN_MASC, ANIM_INAN)),
            (stem + "я", pack_tag(POS_NOUN, CASE_GENT, NUM_SING, GEN_MASC, ANIM_INAN)),
            (stem + "ю", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, ANIM_INAN)),
            (stem + "ем", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, ANIM_INAN)),
            (loc_sg, pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, ANIM_INAN)),
            (stem + "и", pack_tag(POS_NOUN, CASE_NOMN | CASE_ACCS, NUM_PLUR, GEN_MASC, ANIM_INAN)),
            (stem + "ев", pack_tag(POS_NOUN, CASE_GENT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
            (stem + "ям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, ANIM_INAN)),
            (stem + "ями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
            (stem + "ях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, ANIM_INAN)),
        ]
        emit_if_attested(w, pairs, min_forms=3)

    # 2j. Masculine soft -ь nouns (словарь, пользователь, руководитель, уровень, календарь, ...)
    for w in sorted(full_vocab):
        if len(w) < 3 or not w.endswith("ь") or w in closed_lemmas or should_skip_redundant_e(w):
            continue
        stem = w[:-1]
        stems = [stem]
        if w.endswith("ень") and len(w) >= 5:
            stems.append(w[:-3] + "н")
        for st in stems:
            if not (is_attested(st + "я") and is_attested(st + "ю")):
                continue
            if is_attested(st + "ью"):
                continue
            is_anim = w in ANIMATE_NOUNS or w.endswith(("тель", "арь"))
            anim = ANIM_ANIM if is_anim else ANIM_INAN
            sg_nom = CASE_NOMN if is_anim else (CASE_NOMN | CASE_ACCS)
            sg_gen = (CASE_GENT | CASE_ACCS) if is_anim else CASE_GENT
            pl_nom = CASE_NOMN if is_anim else (CASE_NOMN | CASE_ACCS)
            pl_gen = (CASE_GENT | CASE_ACCS) if is_anim else CASE_GENT
            pairs = [
                (w, pack_tag(POS_NOUN, sg_nom, NUM_SING, GEN_MASC, anim)),
                (st + "я", pack_tag(POS_NOUN, sg_gen, NUM_SING, GEN_MASC, anim)),
                (st + "ю", pack_tag(POS_NOUN, CASE_DATV, NUM_SING, GEN_MASC, anim)),
                (st + "ем", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, anim)),
                (st + "ём", pack_tag(POS_NOUN, CASE_ABLT, NUM_SING, GEN_MASC, anim)),
                (st + "е", pack_tag(POS_NOUN, CASE_LOCT, NUM_SING, GEN_MASC, anim)),
                (st + "и", pack_tag(POS_NOUN, pl_nom, NUM_PLUR, GEN_MASC, anim)),
                (st + "ей", pack_tag(POS_NOUN, pl_gen, NUM_PLUR, GEN_MASC, anim)),
                (st + "ям", pack_tag(POS_NOUN, CASE_DATV, NUM_PLUR, GEN_MASC, anim)),
                (st + "ями", pack_tag(POS_NOUN, CASE_ABLT, NUM_PLUR, GEN_MASC, anim)),
                (st + "ях", pack_tag(POS_NOUN, CASE_LOCT, NUM_PLUR, GEN_MASC, anim)),
            ]
            emit_if_attested(w, pairs, min_forms=3)
            break

    # ------------------------------------------------------------------
    # 3. VERBS (Productive Class I -ать/-ять/-овать/-евать & Class II -ить/-еть, + reflexive -ся)
    # ------------------------------------------------------------------
    for w in sorted(full_vocab):
        if len(w) < 4 or w in closed_lemmas or w in closed_words or should_skip_redundant_e(w):
            continue
        refl = False
        base = w
        if w.endswith("ться"):
            refl = True
            base = w[:-2]
        elif not w.endswith("ть"):
            continue
        if len(base) < 4:
            continue

        suf_v = "сь" if refl else ""
        suf_c = "ся" if refl else ""
        fl = FLAG_AUX if refl else 0

        stem_past = base[:-2]
        past_pairs = [
            (w, pack_tag(POS_INFN, flags=fl)),
            (stem_past + "л" + suf_c, pack_tag(POS_VERB, number=NUM_SING, gender=GEN_MASC, tense=TENSE_PAST, mood=MOOD_INDC, flags=fl)),
            (stem_past + "ла" + suf_v, pack_tag(POS_VERB, number=NUM_SING, gender=GEN_FEMN, tense=TENSE_PAST, mood=MOOD_INDC, flags=fl)),
            (stem_past + "ло" + suf_v, pack_tag(POS_VERB, number=NUM_SING, gender=GEN_NEUT, tense=TENSE_PAST, mood=MOOD_INDC, flags=fl)),
            (stem_past + "ли" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PAST, mood=MOOD_INDC, flags=fl)),
        ]

        np_pairs: list[tuple[str, int]] = []
        if base.endswith(("овать", "евать")) and len(base) >= 6:
            ost = base[:-5]
            v = "ю" if base.endswith("евать") and ost[-1] not in (SIBILANTS | {"ц"}) else "у"
            np_pairs = [
                (ost + v + "ю" + suf_v, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (ost + v + "ешь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (ost + v + "ет" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                (ost + v + "ем" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (ost + v + "ете" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (ost + v + "ют" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
            ]
        elif base.endswith(("ать", "ять", "еть")):
            st = base[:-2]
            np_pairs = [
                (st + "ю" + suf_v, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (st + "ешь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ет" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                (st + "ем" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (st + "ете" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ют" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                (st + "й" + suf_c, pack_tag(POS_VERB, number=NUM_SING, mood=MOOD_IMPR, flags=fl)),
                (st + "йте" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, mood=MOOD_IMPR, flags=fl)),
            ]
        elif base.endswith("ить"):
            st = base[:-3]
            if len(st) >= 2:
                last = st[-1]
                p3p = st + ("ат" if last in SIBILANTS else "ят") + suf_c
                p1s_forms = [st + ("у" if last in SIBILANTS else "ю") + suf_v]
                if last in "бвмпф":
                    p1s_forms.append(st + "лю" + suf_v)
                elif last == "д":
                    p1s_forms.append(st[:-1] + "жу" + suf_v)
                elif last == "т":
                    p1s_forms.append(st[:-1] + "чу" + suf_v)
                elif last == "с":
                    p1s_forms.append(st[:-1] + "шу" + suf_v)
                elif last == "з":
                    p1s_forms.append(st[:-1] + "жу" + suf_v)
                for f1 in p1s_forms:
                    np_pairs.append((f1, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)))
                np_pairs.extend([
                    (st + "ишь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                    (st + "ит" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                    (st + "им" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                    (st + "ите" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                    (p3p, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_PRES, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                    (st + "и" + suf_c, pack_tag(POS_VERB, number=NUM_SING, mood=MOOD_IMPR, flags=fl)),
                    (st + "ь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, mood=MOOD_IMPR, flags=fl)),
                    (st + "ьте" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, mood=MOOD_IMPR, flags=fl)),
                ])
        elif base.endswith("нуть") and len(base) >= 5:
            st = base[:-3]
            np_pairs = [
                (st + "у" + suf_v, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_FUTR, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (st + "ешь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_FUTR, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ёшь" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_FUTR, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ет" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_FUTR, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                (st + "ёт" + suf_c, pack_tag(POS_VERB, number=NUM_SING, tense=TENSE_FUTR, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
                (st + "ем" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_FUTR, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (st + "ём" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_FUTR, person=PERSON_1, mood=MOOD_INDC, flags=fl)),
                (st + "ете" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_FUTR, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ёте" + suf_v, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_FUTR, person=PERSON_2, mood=MOOD_INDC, flags=fl)),
                (st + "ут" + suf_c, pack_tag(POS_VERB, number=NUM_PLUR, tense=TENSE_FUTR, person=PERSON_3, mood=MOOD_INDC, flags=fl)),
            ]

        all_verb_pairs = past_pairs + np_pairs
        attested_non_infn = {form for form, _ in all_verb_pairs[1:] if is_attested(form)}
        if len(attested_non_infn) >= 2:
            emit_if_attested(w, all_verb_pairs, min_forms=3)

    return out, "local-paradigm-from-opencorpora-417150-vocab"


# ---------------------------------------------------------------------------
# Serialization to compact morphology_ru_v1.json
# ---------------------------------------------------------------------------

def merge_syncretic_cases(parses: set[tuple[str, int]]) -> list[tuple[str, int]]:
    """Merge parses that share identical (lemma, pos, number, gender, animacy, verb features, flags) by OR-ing case masks."""
    grouped: dict[tuple[str, int], int] = {}
    case_bits_mask = 0x3F << 4
    for lemma, tag in parses:
        key = (lemma, tag & ~case_bits_mask)
        grouped[key] = grouped.get(key, 0) | (tag & case_bits_mask)
    return sorted(((lemma, base | cases) for (lemma, base), cases in grouped.items()), key=lambda x: (x[0], x[1]))


def serialize_resource(
    word_parses: dict[str, set[tuple[str, int]]],
    source_name: str,
    max_words: int | None,
    freqs: dict[str, int],
) -> dict:
    # Filter to valid Russian words, optionally capping by frequency while always keeping closed-class words.
    closed_words = set(build_closed_class_parses().keys())
    items = [(w, merge_syncretic_cases(p)) for w, p in word_parses.items() if p and RU_WORD_RE.fullmatch(w)]

    if max_words is not None and len(items) > max_words:
        items.sort(key=lambda item: (item[0] in closed_words, freqs.get(item[0], 0), item[0]), reverse=True)
        items = items[:max_words]

    # Sort deterministically by wordform.
    items.sort(key=lambda item: item[0])

    # Build deterministic tag palette and lemma table.
    tag_set = sorted({tag for _, plist in items for _, tag in plist})
    tag_to_id = {tag: idx for idx, tag in enumerate(tag_set)}
    tag_bits = max(1, (len(tag_set) - 1).bit_length()) if tag_set else 1

    lemma_set = sorted({lemma for _, plist in items for lemma, _ in plist})
    lemma_to_id = {lemma: idx + 1 for idx, lemma in enumerate(lemma_set)}  # 1-based

    entry_lines: list[str] = []
    total_parses = 0
    for word, plist in items:
        codes = []
        for lemma, tag in plist:
            code = (lemma_to_id[lemma] << tag_bits) | tag_to_id[tag]
            codes.append(to_base36(code))
        total_parses += len(codes)
        entry_lines.append(f"{word}\t{','.join(codes)}")

    return {
        "version": FORMAT_VERSION,
        "source": source_name,
        "openCorporaRevision": OPENCORPORA_REVISION,
        "tagBits": tag_bits,
        "wordCount": len(items),
        "lemmaCount": len(lemma_set),
        "parseCount": total_parses,
        "tags": tag_set,
        "lemmas": "\n".join(lemma_set),
        "entries": "\n".join(entry_lines),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source",
        choices=["auto", "pymorphy3", "opencorpora-xml", "local-lexicon"],
        default="auto",
        help="Data source mode (default: auto, tries pymorphy3 then falls back to local-lexicon)",
    )
    parser.add_argument("--xml", type=Path, help="Path to pinned OpenCorpora rev 417150 dict.opcorpora.xml")
    parser.add_argument("--resources", type=Path, default=RESOURCES, help="Directory with Keyboop Resources JSON files")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT, help="Output path for morphology_ru_v1.json")
    parser.add_argument("--max-words", type=int, default=65000, help="Maximum wordforms to emit (default: 65000)")
    args = parser.parse_args()

    full_vocab, target_vocab, freqs = load_keyboop_russian_vocab(args.resources)

    mode = args.source
    if mode == "auto":
        try:
            import pymorphy3  # noqa: F401
            mode = "pymorphy3"
        except ImportError:
            mode = "local-lexicon"

    if mode == "pymorphy3":
        word_parses, source_name = build_from_pymorphy3(target_vocab)
    elif mode == "opencorpora-xml":
        if not args.xml:
            parser.error("--xml is required for --source opencorpora-xml")
        word_parses, source_name = build_from_opencorpora_xml(args.xml, target_vocab)
    else:
        word_parses, source_name = build_from_local_lexicon(full_vocab, target_vocab)

    payload = serialize_resource(word_parses, source_name, args.max_words, freqs)
    encoded = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(encoded)
    digest = hashlib.sha256(encoded).hexdigest()

    print(
        f"Built {args.output} ({len(encoded):,} bytes, sha256={digest[:16]}...)\n"
        f"  source={source_name} openCorporaRevision={OPENCORPORA_REVISION}\n"
        f"  words={payload['wordCount']:,} lemmas={payload['lemmaCount']:,} "
        f"parses={payload['parseCount']:,} uniqueTags={len(payload['tags'])}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
