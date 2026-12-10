"""
Бэкфилл дневных цен закрытия за 1 год для всех тикеров S&P 500 через yfinance.
Сохраняет в SQLite (history.db), таблица daily_closes(ticker, date, close).

Запуск: python3 fetch_history.py
"""
import csv
import sqlite3
import sys
import time
from datetime import datetime
from zoneinfo import ZoneInfo

import yfinance as yf

import volumes

DB_PATH = "history.db"
CSV_PATH = "SP500_with_market_cap.csv"
CHUNK_SIZE = 80
MARKET_TZ = ZoneInfo("America/New_York")


def unfinished_session_date(now=None):
    """Дата сегодняшней сессии (YYYY-MM-DD по Нью-Йорку), если она ещё не закончилась, иначе None.

    GitHub запускает плановые проходы с опозданием до 8 часов, и проход может попасть
    на время торгов. Тогда Yahoo отдаёт за сегодня текущую цену, а не закрытие
    (11.11.2026: проход 17:42 UTC записал AAPL 354.33 как «закрытие» 11.11).
    Такую строку в базу писать нельзя. Закрытие считаем готовым с 16:30 по Нью-Йорку."""
    now = now or datetime.now(MARKET_TZ)
    if now.weekday() >= 5:
        return None
    if (now.hour, now.minute) >= (16, 30):
        return None
    return now.strftime("%Y-%m-%d")


def load_tickers():
    tickers = []
    with open(CSV_PATH, "r", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        for row in reader:
            ticker = row["Symbol"].strip()
            if ticker:
                tickers.append(ticker)
    return tickers


def init_db(conn):
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS daily_closes (
            ticker TEXT NOT NULL,
            date TEXT NOT NULL,
            close REAL NOT NULL,
            PRIMARY KEY (ticker, date)
        )
        """
    )
    conn.commit()


def chunked(seq, size):
    for i in range(0, len(seq), size):
        yield seq[i : i + size]


def main():
    import sources
    sources.require("yahoo")
    tickers = load_tickers()
    print(f"Тикеров к загрузке: {len(tickers)}")

    conn = sqlite3.connect(DB_PATH, timeout=30)
    init_db(conn)

    skip_date = unfinished_session_date()
    if skip_date:
        removed = conn.execute("DELETE FROM daily_closes WHERE date = ?", (skip_date,)).rowcount
        conn.commit()
        print(f"Сессия {skip_date} ещё идёт: её цены не пишем (удалено прежних строк: {removed})")

    ok_count = 0
    failed = []

    for chunk in chunked(tickers, CHUNK_SIZE):
        print(f"Загружаю чанк из {len(chunk)} тикеров: {chunk[0]}..{chunk[-1]}")
        # Yahoo пишет классы акций через дефис (BRK-B), а в CSV и в базе они через точку (BRK.B)
        yahoo_symbols = [ticker.replace(".", "-") for ticker in chunk]
        try:
            data = yf.download(
                yahoo_symbols,
                period="1y",
                interval="1d",
                group_by="ticker",
                auto_adjust=True,
                progress=False,
                threads=True,
            )
        except Exception as e:
            print(f"  Ошибка загрузки чанка: {e}")
            failed.extend(chunk)
            continue

        rows = []
        vol_series = {}
        for ticker, yahoo_symbol in zip(chunk, yahoo_symbols):
            try:
                if len(chunk) == 1:
                    series = data["Close"]
                else:
                    series = data[yahoo_symbol]["Close"]
                series = series.dropna()
                if series.empty:
                    failed.append(ticker)
                    continue
                for date, close in series.items():
                    day = date.strftime("%Y-%m-%d")
                    if day == skip_date:
                        continue
                    rows.append((ticker, day, float(close)))
                ok_count += 1
                vs = volumes.extract_volumes(data, yahoo_symbol, single=len(chunk) == 1)
                if not vs.empty:
                    vol_series[ticker] = vs
            except Exception:
                failed.append(ticker)

        conn.executemany(
            "INSERT OR REPLACE INTO daily_closes (ticker, date, close) VALUES (?, ?, ?)",
            rows,
        )
        conn.commit()
        try:  # объёмы — дополнительные данные: их сбой не должен ломать проход по ценам
            volumes.save_series(volumes.path_next_to(DB_PATH), vol_series,
                                {t: {skip_date} for t in vol_series} if skip_date else None)
        except Exception as e:
            print(f"  Объёмы не записаны: {e}")
        time.sleep(0.5)

    print(f"\n✅ Успешно загружено тикеров: {ok_count}")
    if failed:
        print(f"⚠️ Не удалось загрузить ({len(failed)}): {', '.join(failed)}")

    cur = conn.execute("SELECT COUNT(DISTINCT ticker), COUNT(*) FROM daily_closes")
    tickers_n, rows_n = cur.fetchone()
    print(f"В базе: {tickers_n} тикеров, {rows_n} строк")
    conn.close()


if __name__ == "__main__":
    sys.exit(main())
