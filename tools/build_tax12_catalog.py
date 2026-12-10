#!/usr/bin/env python3
"""Builds SP500Heatmap/SP500Heatmap/Tax12.xcstrings (table "Tax12") from tax12_en.py + tax12_translations.json
({lang: {key: text}}). Checks: every key has all 41 languages and the same format specifiers as English.
Also checks that every tax./warn./note. key used in the Swift sources exists in the catalog."""
import json, os, re, sys, glob
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from tax12_en import EN
OUT = os.path.join(HERE, "..", "SP500Heatmap", "SP500Heatmap", "Tax12.xcstrings")
LANGS = "ar bg bn ca cs da de el en es et fi fr he hi hr hu id it ja ko lt lv ms nb nl pl pt-BR pt-PT ro ru sk sl sr-Latn sv th tr uk vi zh-Hans zh-Hant".split()
tr = json.load(open(os.path.join(HERE, "tax12_translations.json"), encoding="utf-8")) if os.path.exists(os.path.join(HERE, "tax12_translations.json")) else {}
tr["en"] = EN
spec = lambda s: sorted(re.findall(r"%%|%lld|%@", s))
problems = []
strings = {}
for key, en in EN.items():
    loc = {}
    for lang in LANGS:
        v = tr.get(lang, {}).get(key)
        if v is None:
            problems.append(f"missing {lang}: {key}"); continue
        if spec(v) != spec(en):
            problems.append(f"specifiers {lang}: {key}: {spec(v)} vs {spec(en)}")
        loc[lang] = {"stringUnit": {"state": "translated", "value": v}}
    strings[key] = {"extractionState": "manual", "localizations": loc}
# keys used in Swift
used = set()
for f in glob.glob(os.path.join(HERE, "..", "SP500Heatmap", "SP500Heatmap", "**", "*.swift"), recursive=True):
    txt = open(f, encoding="utf-8").read()
    used |= set(re.findall(r'"((?:tax|warn|note)\.[A-Za-z0-9.]+(?: %@)?)"', txt))
    used |= set(re.findall(r'Text\(tax: "(tax\.settings\.for) \\\(', txt))
used.discard('note.text')
used = {("tax.settings.for %@" if k == "tax.settings.for" else k) for k in used}
for k in sorted(used - set(EN)): problems.append(f"used in Swift but not in catalog: {k}")
if "--strict" in sys.argv and problems:
    print("\n".join(problems[:60])); print(len(problems), "problems"); sys.exit(1)
json.dump({"sourceLanguage": "en", "strings": strings, "version": "1.1"}, open(OUT, "w", encoding="utf-8"), ensure_ascii=False, indent=2, sort_keys=True)
print("wrote", OUT, len(strings), "keys;", len(problems), "problems")
for p in problems[:20]: print(" ", p)
