#!/usr/bin/env python3
"""Делает встроенный снимок S&P 500 для приложения (первый запуск без сети).

Берёт GET /api/v1/snapshot?index=sp500; если на сервере такого адреса нет — собирает из
/api/v1/market-hierarchy и /api/v1/performance. Кладёт JSON в
SP500Heatmap/SP500Heatmap/Resources/snapshot_sp500.json (формат: BundledSnapshot в Offline/DiskCache.swift).

Запуск:  python3 tools/make_bundled_snapshot.py [--base https://check.udak.eu/sp500] [--out путь]
Перед выпуском версии запускать заново, чтобы снимок был свежим.
"""
import argparse
import datetime
import json
import sys
import urllib.error
import urllib.request

DEFAULT_BASE = "https://check.udak.eu/sp500"
DEFAULT_OUT = "SP500Heatmap/SP500Heatmap/Resources/snapshot_sp500.json"


def get(url: str, timeout: int = 60):
    req = urllib.request.Request(url, headers={"User-Agent": "sp500-snapshot-tool"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def build(base: str) -> dict:
    base = base.rstrip("/")
    try:
        snap = get(f"{base}/api/v1/snapshot?index=sp500")
        if isinstance(snap, dict) and snap.get("hierarchy") and snap.get("performance"):
            return snap
    except (urllib.error.URLError, ValueError, TimeoutError):
        pass
    hierarchy = get(f"{base}/api/v1/market-hierarchy")
    performance = get(f"{base}/api/v1/performance")
    as_of = None
    try:
        as_of = get(f"{base}/health").get("history_through")
    except (urllib.error.URLError, ValueError, TimeoutError):
        pass
    return {"hierarchy": hierarchy, "performance": performance, "as_of": as_of}


def validate(snap: dict) -> None:
    h, p = snap.get("hierarchy"), snap.get("performance")
    if not isinstance(h, list) or not h:
        sys.exit("пустая иерархия")
    tickers = [c["ticker"] for s in h for sub in s["subsectors"] for c in sub["companies"]]
    if len(tickers) < 400:
        sys.exit(f"слишком мало компаний: {len(tickers)}")
    if not isinstance(p, dict) or not p:
        sys.exit("пустые доходности")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default=DEFAULT_BASE)
    ap.add_argument("--out", default=DEFAULT_OUT)
    args = ap.parse_args()
    snap = build(args.base)
    validate(snap)
    # Живые цены и описания в снимок не нужны: только то, что рисует карту.
    for s in snap["hierarchy"]:
        for sub in s["subsectors"]:
            for c in sub["companies"]:
                c.pop("description", None)
                c.pop("currentPrice", None)
                c.pop("changePercent", None)
    snap["generated_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    if not snap.get("as_of"):
        snap["as_of"] = snap["generated_at"][:10]
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(snap, f, ensure_ascii=False, separators=(",", ":"))
    n = sum(len(sub["companies"]) for s in snap["hierarchy"] for sub in s["subsectors"])
    print(f"{args.out}: {n} компаний, as_of={snap['as_of']}")


if __name__ == "__main__":
    main()
