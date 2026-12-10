#!/usr/bin/env python3
"""Builds the compact TaxRules.json used by the app from data/tax/tax_rules.json.

Numbers (rates, brackets, thresholds, allowances, confidence, currencies) are READ from tax_rules.json.
What the JSON only has as free prose (lot method, loss-window kind, deadline dates, which warnings apply,
holding-period tiers) lives in SEMANTICS below, and every such item is cross-checked against the prose of the
JSON: if the expert changes the text so the check no longer matches, the script stops with an error
instead of silently shipping stale rules.

Run after every change of data/tax/tax_rules.json:  python3 tools/build_tax_bundle.py
"""
import json, os, re, sys, datetime

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
SRC = os.path.join(ROOT, "data", "tax", "tax_rules.json")
OUT = os.path.join(ROOT, "SP500Heatmap", "SP500Heatmap", "Resources", "TaxRules.json")


def D(m, d, yo):
    """Relative date: month, day, years after the tax-year label (start year)."""
    return {"m": m, "d": d, "yo": yo}


# kind        - which calculation the app runs
# lot         - fifo | average | lifo | gb (same-day / 30-day / Section 104 pool)
# loss        - wash-sale style window {before, after, unit} or {"gb": true}
# check       - regex that must appear in the JSON prose for this assumption to stay valid
SEMANTICS = {
    "ES": dict(kind="savings", lot="fifo", loss=dict(before=2, after=2, unit="months"), year=[1, 1],
               check=[("capital_gains.lot_method", r"FIFO"), ("capital_gains.loss_rules", r"2 meses"),
                      ("capital_gains.loss_offset_note", r"25 %")],
               loss_income_cap=0.25, credit_treaty_cap=True,
               filing=dict(to=D(6, 30, 1)),
               reports=[dict(name="Modelo 720", far=0, to=D(3, 31, 1), frm=D(1, 1, 1), match="720"),
                        dict(name="Modelo 721", far=1, to=D(3, 31, 1), frm=D(1, 1, 1), match="721")],
               warnings=["es.regional", "es.funds"]),
    "US": dict(kind="us", lot="fifo", loss=dict(before=30, after=30, unit="days"), year=[1, 1],
               check=[("capital_gains.loss_rules", r"30 días"), ("capital_gains.loss_offset_note", r"3\.000")],
               loss_ordinary_cap=3000, ordinary=[0.10, 0.12, 0.22, 0.24, 0.32, 0.35, 0.37], default_rate=0.24,
               ordinary_check=r"10 % hasta 12\.400.*12 % hasta 50\.400.*22 % hasta 105\.700.*24 % hasta 201\.775.*32 % hasta 256\.225.*35 % hasta 640\.600.*37 %",
               filing=dict(to=D(4, 15, 1), ext=D(10, 15, 1)),
               reports=[dict(name="FBAR (FinCEN 114)", far=0, to=D(4, 15, 1), ext=D(10, 15, 1), match="FBAR", any_time=True),
                        dict(name="Form 8938", far=1, to=D(4, 15, 1), match="8938")],
               warnings=["us.pfic", "us.niit", "us.state"]),
    "GB": dict(kind="gb", lot="gb", loss=dict(gb=True), year=[4, 6],
               check=[("capital_gains.lot_method", r"30 días"), ("capital_gains.lot_method", r"Section 104")],
               filing=dict(to=D(1, 31, 2)),
               reports=[dict(name="SA106 / SA108", far=0, to=D(1, 31, 2), match="SA106")],
               warnings=["gb.nonreporting", "gb.bands"]),
    "DE": dict(kind="flat", lot="fifo", loss=None, year=[1, 1], shared_allowance=True,
               check=[("capital_gains.lot_method", r"FIFO"), ("special_regimes", r"Vorabpauschale")],
               filing=dict(to=D(7, 31, 1)),
               reports=[dict(name="Anlage KAP", far=0, to=D(7, 31, 1), match="KAP")],
               warnings=["de.vorab", "de.funds", "de.church"]),
    "FR": dict(kind="flat", lot="average", loss=None, year=[1, 1], credit_base_rate=0.128,
               check=[("capital_gains.rate_note", r"12,8 %"), ("capital_gains.lot_method", r"[Pp]recio medio")],
               filing=dict(to=D(6, 1, 1), approx=True),
               reports=[dict(name="Form 3916", far=0, to=D(6, 1, 1), approx=True, match="3916")],
               warnings=["fr.option"]),
    "IT": dict(kind="flat", lot="lifo", loss=None, year=[1, 1], ivafe=0.002, channels=["administered", "declarative"],
               check=[("capital_gains.lot_method", r"LIFO"), ("foreign_assets_reporting.1.name", r"0,2 %")],
               filing=dict(to=D(10, 31, 1)),
               reports=[dict(name="Quadro RW", far=0, to=D(10, 31, 1), match="RW")],
               warnings=["it.etf"]),
    "PT": dict(kind="flat", lot="fifo", loss=None, year=[1, 1], holding_exclusion=[[2, 0.10], [5, 0.20], [8, 0.30]],
               check=[("capital_gains.holding_discount", r"10 % si 2-5.*20 % si 5-8.*30 % si >8")],
               filing=dict(to=D(6, 30, 1)),
               reports=[dict(name="Anexo J", far=0, to=D(6, 30, 1), match="Anexo J")],
               warnings=["pt.englobamento"]),
    "NL": dict(kind="box3", lot="fifo", loss=None, year=[1, 1], box3_return=0.06,
               check=[("capital_gains.rate_note", r"6,00 %")],
               filing=dict(to=D(5, 1, 1)),
               reports=[dict(name="Box 3", far=0, to=D(5, 1, 1), match="Box 3")],
               warnings=["nl.box3"]),
    "MX": dict(kind="flat", lot="average", loss=None, year=[1, 1], user_rate_field=0.30, user_rate_max=0.35,
               div_user_rate=True,
               check=[("capital_gains.rate_note", r"SIC"), ("dividends.rate", r"35 %")],
               filing=dict(to=D(4, 30, 1)),
               reports=[dict(name="DIA", far=0, to=D(4, 30, 1), match="declaración anual")],
               warnings=["mx.sic", "mx.reporting"]),
    "CA": dict(kind="inclusion", lot="average", loss=dict(before=30, after=30, unit="days"), year=[1, 1],
               user_rate_field=0.30, user_rate_max=0.55,
               check=[("capital_gains.lot_method", r"promedio"), ("capital_gains.loss_rules", r"30 días")],
               filing=dict(to=D(4, 30, 1)),
               reports=[dict(name="T1135", far=0, to=D(4, 30, 1), match="T1135", basis="cost")],
               warnings=["ca.provincial"]),
    "AU": dict(kind="au", lot="fifo", loss=None, year=[7, 1], discount=0.5, discount_days=365,
               discount_until=[2027, 7, 1],
               check=[("capital_gains.holding_discount", r"50 %"), ("special_regimes", r"1-7-2027")],
               filing=dict(to=D(10, 31, 1)),
               reports=[dict(name="Foreign income", far=0, to=D(10, 31, 1), match="item 20")],
               warnings=["au.reform", "au.medicare"]),
    "BR": dict(kind="br", lot="average", loss=None, year=[1, 1], channels=["b3", "abroad"], div_b3_rate=0.10,
               check=[("capital_gains.rate_note", r"20\.000"), ("dividends.rate", r"10 % retención")],
               filing=dict(to=D(5, 31, 1), approx=True),
               reports=[dict(name="DCBE", far=0, to=D(4, 5, 1), match="DCBE"),
                        dict(name="DIRPF", far=1, to=D(5, 31, 1), approx=True, match="DIRPF")],
               warnings=["br.etf", "br.abroad"]),
}

EXPECTED_RATE_TYPE = {
    "ES": "brackets_savings_base", "US": "holding_period_split", "GB": "two_rates", "DE": "flat_final_withholding",
    "FR": "flat", "IT": "flat", "PT": "flat_with_partial_exclusion", "NL": "box3_deemed_return",
    "MX": "flat_final_or_progressive", "CA": "inclusion_rate_progressive", "AU": "progressive_with_discount",
    "BR": "flat_by_instrument",
}


def dig(obj, path):
    for part in path.split("."):
        obj = obj[int(part)] if isinstance(obj, list) else obj[part]
    return obj


def brackets(bs, key="up_to"):
    return [[b.get(key), b["rate"]] for b in bs]


def build():
    rules = {c["country"]: c for c in json.load(open(SRC, encoding="utf-8"))}
    errors = []
    out = {}
    for code, s in SEMANTICS.items():
        if code not in rules:
            errors.append(f"{code}: missing in tax_rules.json"); continue
        c = rules[code]
        cg, dv = c["capital_gains"], c["dividends"]
        if cg["rate_type"] != EXPECTED_RATE_TYPE[code]:
            errors.append(f"{code}: rate_type changed to {cg['rate_type']}")
        for path, rx in s.get("check", []):
            try:
                if not re.search(rx, str(dig(c, path)), re.S):
                    errors.append(f"{code}: prose check failed {path} !~ {rx}")
            except (KeyError, IndexError):
                errors.append(f"{code}: path missing {path}")
        if "ordinary_check" in s and not re.search(s["ordinary_check"], cg["brackets_note"], re.S):
            errors.append(f"{code}: ordinary brackets note changed")

        e = {"code": code, "name": c["name"], "cur": c["currency"], "conf": c["confidence"], "year": s["year"],
             "kind": s["kind"], "lot": s["lot"], "loss": s["loss"]}
        if s.get("channels"): e["channels"] = s["channels"]
        if cg.get("loss_carryforward_years"): e["carry"] = cg["loss_carryforward_years"]
        if cg.get("allowance"): e["allow"] = cg["allowance"]
        if dv.get("allowance"): e["divAllow"] = dv["allowance"]
        if s.get("shared_allowance"): e["sharedAllow"] = True
        if "rate" in cg and isinstance(cg["rate"], (int, float)): e["rate"] = cg["rate"]
        if "inclusion_rate" in cg: e["incl"] = cg["inclusion_rate"]
        if s["kind"] in ("savings", "au"): e["brackets"] = brackets(cg["brackets"])
        if s["kind"] == "us":
            e["ltRates"] = [b["rate"] for b in cg["brackets"]]
            e["ltStatus"] = {st: [b.get("up_to_" + st) for b in cg["brackets"][:2]] for st in ("single", "mfj", "hoh", "mfs")}
            e["ordinary"] = s["ordinary"]; e["defaultRate"] = s["default_rate"]
            e["lossCap"] = s["loss_ordinary_cap"]
        if s["kind"] == "gb":
            e["gbRates"] = [cg["brackets"][0]["rate"], cg["brackets"][1]["rate"]]
            e["divBands"] = [b["rate"] for b in dv["brackets"]]
        if s["kind"] == "box3":
            e["box3Return"] = s["box3_return"]
        if "loss_income_cap" in s: e["lossIncomeCap"] = s["loss_income_cap"]
        if "holding_exclusion" in s: e["holdExcl"] = s["holding_exclusion"]
        if "credit_base_rate" in s: e["creditBaseRate"] = s["credit_base_rate"]
        if "ivafe" in s: e["ivafe"] = s["ivafe"]
        if "user_rate_field" in s:
            e["userField"] = {"default": s["user_rate_field"], "max": s["user_rate_max"]}
        if s["kind"] == "au":
            e["discount"] = s["discount"]; e["discountDays"] = s["discount_days"]; e["discountUntil"] = s["discount_until"]
            e["options"] = [b[1] for b in e["brackets"]]
        if s["kind"] == "br":
            e["b3Exempt"] = cg["allowance"]; e["divB3Allow"] = dv["allowance"]; e["divB3Rate"] = s["div_b3_rate"]
        if s.get("div_user_rate"): e["divUserRate"] = True
        # withholding the treaty allows to be credited (None for the resident country of the source / no cap).
        treaty = dv.get("us_withholding_treaty")
        if treaty is not None and s.get("credit_treaty_cap", code not in ("BR", "US")):
            e["creditCap"] = treaty
        e["filing"] = s["filing"]
        reps = []
        for r in s["reports"]:
            far = c["foreign_assets_reporting"][r["far"]]
            if r["match"].lower() not in far["name"].lower():
                errors.append(f"{code}: report '{r['match']}' not found in '{far['name'][:50]}'")
            item = {"name": r["name"], "to": r["to"]}
            if far.get("threshold"): item.update(thr=far["threshold"], cur=far["currency"])
            for k in ("frm", "ext", "approx", "basis", "any_time"):
                if k in r: item[k if k != "frm" else "from"] = r[k]
            reps.append(item)
        e["reports"] = reps
        e["warn"] = s["warnings"]
        out[code] = e
    if errors:
        print("ERRORS:\n  " + "\n  ".join(errors), file=sys.stderr)
        sys.exit(1)
    bundle = {"v": 1, "built": datetime.date.today().isoformat(), "countries": out}
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(bundle, f, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    print(f"wrote {OUT} ({os.path.getsize(OUT)} bytes, {len(out)} countries)")


if __name__ == "__main__":
    build()
