"""Ручное обновление «умных денег»: формы 4 SEC (и лента Конгресса, если задана CONGRESS_FEED_URL) -> smartmoney.db.

Запуск: python3 tools/fetch_smartmoney.py [--days 90] [--db smartmoney.db] [--max-minutes 0]
Первый проход за 90 дней — около получаса (≤ 8 запросов/с к SEC); повторный докачивает только новые дни.
"""
import argparse
import os
import sys

BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, BASE)

import smartmoney  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=90)
    ap.add_argument("--db", default=os.getenv("SMARTMONEY_DB_PATH", os.path.join(BASE, "smartmoney.db")))
    ap.add_argument("--max-minutes", type=float, default=0, help="0 — без ограничения")
    args = ap.parse_args(argv)
    import server
    known = {smartmoney.norm_ticker(t) for t in server.all_fundamental_symbols()}
    res = smartmoney.refresh_insiders(args.db, known, days=min(max(args.days, 1), 120),
                                      max_seconds=args.max_minutes * 60 or None)
    print(f"insiders: {res}")
    cong = smartmoney.refresh_congress(args.db)
    print("congress:", "лента не задана (CONGRESS_FEED_URL) — пусто" if cong is None else f"{cong} записей")


if __name__ == "__main__":
    main()
