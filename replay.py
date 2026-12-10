"""«Повтор рынка»: кадры накопленной доходности индекса за период + события (крупные дневные движения).

Чистая логика над готовыми рядами (без глобальных кэшей server.py); данные приносит server.py.
Ряд — список {"date": "YYYY-MM-DD", "close": float} по возрастанию даты.
"""
import os
import sqlite3
from bisect import bisect_right
from datetime import date, datetime, timedelta

MAX_FRAMES = 260
EVENT_TOP_CAP_RANK = 100       # «крупные» компании — первые 100 по капитализации в индексе
EVENT_PCT_LARGE = 7.0
EVENT_PCT_OTHER = 12.0
EVENTS_PER_FRAME = 3
EVENT_DROP_SUSPECT = 75.0      # падение сильнее — почти наверняка неучтённый сплит/спин-офф в данных, событием не считаем
MAX_GAP_DAYS = 5               # дневное движение считаем, только если соседние закрытия не дальше 5 дней

FIXED_PRESETS = [
    ("covid2020", "2020-02-19", "2020-08-18"),
    ("rates2022", "2022-01-03", "2022-10-14"),
    ("ai2023", "2023-01-03", "2023-07-31"),
]


def _d(s):
    return datetime.strptime(s, "%Y-%m-%d").date()


def grid_dates(series_by_ticker, start, end, step):
    """Даты кадров: объединение дат всех рядов в [start, end]; step=week — последняя дата каждой недели."""
    seen = set()
    for series in series_by_ticker.values():
        for p in series:
            d = p["date"]
            if start <= d <= end:
                seen.add(d)
    dates = sorted(seen)
    if step == "week":
        last = {}
        for d in dates:
            iso = _d(d).isocalendar()
            last[(iso[0], iso[1])] = d
        dates = sorted(last.values())
    return dates


def effective_step(series_by_ticker, start, end, step, force_week=False):
    """(шаг, даты кадров): больше MAX_FRAMES кадров — неделя; и если недель больше MAX_FRAMES — равномерное прореживание."""
    step = "week" if (force_week or step == "week") else "day"
    dates = grid_dates(series_by_ticker, start, end, step)
    if step == "day" and len(dates) > MAX_FRAMES:
        step = "week"
        dates = grid_dates(series_by_ticker, start, end, step)
    if len(dates) > MAX_FRAMES:
        n = len(dates)
        pick = sorted({round(i * (n - 1) / (MAX_FRAMES - 1)) for i in range(MAX_FRAMES)})
        dates = [dates[i] for i in pick]
    return step, dates


def build_frames(order, series_by_ticker, dates):
    """order — тикеры в нужном порядке. Возвращает (тикеры без пустых рядов, frames[кадр][тикер]).
    Значение — накопленный % от закрытия на первую дату (последнее закрытие не позже даты); тикер, которого на первую
    дату ещё нет, начинается с его первого закрытия в периоде, а до того — null."""
    tickers, cols = [], []
    for t in order:
        series = series_by_ticker.get(t)
        if not series:
            continue
        ds = [p["date"] for p in series]
        i0 = bisect_right(ds, dates[0]) - 1
        if i0 < 0:
            i0 = bisect_right(ds, dates[0])  # первое закрытие после первой даты
            if i0 >= len(ds) or ds[i0] > dates[-1]:
                continue
        base = series[i0]["close"]
        col = []
        for d in dates:
            i = bisect_right(ds, d) - 1
            if i < 0 or not base or base <= 0 or i < i0:
                col.append(None)
            else:
                col.append(round((series[i]["close"] / base - 1) * 100, 2))
        tickers.append(t)
        cols.append(col)
    frames = [[col[k] for col in cols] for k in range(len(dates))]
    return tickers, frames


def candidate_moves(series_by_ticker, start, end, big_tickers):
    """Крупные дневные движения в (start, end]: [(date, ticker, pct)]."""
    out = []
    for t, series in series_by_ticker.items():
        thr = EVENT_PCT_LARGE if t in big_tickers else EVENT_PCT_OTHER
        prev = None
        for p in series:
            if prev is not None and start < p["date"] <= end and prev["close"] > 0 \
                    and (_d(p["date"]) - _d(prev["date"])).days <= MAX_GAP_DAYS:
                pct = (p["close"] / prev["close"] - 1) * 100
                if abs(pct) >= thr and pct > -EVENT_DROP_SUSPECT:
                    out.append((p["date"], t, round(pct, 2)))
            prev = p
    return out


def pick_events(moves, dates):
    """По кадрам: не больше EVENTS_PER_FRAME сильнейших движений на кадр. Каждому событию — номер кадра ('frame')."""
    by_frame = {}
    for d, t, pct in moves:
        k = bisect_right(dates, d)  # первый кадр с датой >= d
        k = k - 1 if k > 0 and dates[k - 1] == d else k
        if k >= len(dates):
            continue
        by_frame.setdefault(k, []).append((d, t, pct))
    out = []
    for k in sorted(by_frame):
        for d, t, pct in sorted(by_frame[k], key=lambda m: -abs(m[2]))[:EVENTS_PER_FRAME]:
            out.append({"date": d, "ticker": t, "pct": pct, "frame": k})
    out.sort(key=lambda e: (e["date"], -abs(e["pct"])))
    return out


def attach_reasons(events, series_by_ticker, earnings, ex_dividends, news_for):
    """Причина движения: отчётность (в день движения или накануне торгов), иначе ex-dividend (спецдивиденд),
    иначе заголовок новости (news_for(ticker) -> [{"title","published"}]), иначе kind "move" без заголовка.
    earnings: {ticker: {даты}}, ex_dividends: {ticker: дата}."""
    for e in events:
        t, day = e["ticker"], e["date"]
        series = series_by_ticker.get(t) or []
        ds = [p["date"] for p in series]
        i = bisect_right(ds, day) - 1
        prev_day = ds[i - 1] if i >= 1 else None
        e["kind"], e["title"] = "move", ""
        ed = earnings.get(t) or set()
        if day in ed or (prev_day and prev_day in ed):
            e["kind"], e["title"] = "earnings", "Earnings"
            continue
        if ex_dividends.get(t) == day:
            e["kind"], e["title"] = "dividend", "Ex-dividend"
            continue
        lo = prev_day or (_d(day) - timedelta(days=1)).isoformat()
        best = None
        for n in news_for(t) or []:
            pub = (n.get("published") or "")[:10]
            if pub and lo <= pub <= day and n.get("title"):
                if best is None or pub > best[0]:
                    best = (pub, n["title"])
        if best:
            e["kind"], e["title"] = "news", best[1]
    return events


def read_weekly(db_path, tickers, start, end):
    """Недельные закрытия из history_long.db: {ticker: [{"date","close"}]} в [start, end]. Нет базы/таблицы — {}."""
    if not db_path or not os.path.exists(db_path):
        return {}
    conn = sqlite3.connect(db_path, timeout=30)
    out = {}
    try:
        tickers = list(tickers)
        for i in range(0, len(tickers), 500):
            part = tickers[i:i + 500]
            cur = conn.execute("SELECT ticker, date, close FROM weekly_closes WHERE date >= ? AND date <= ? AND ticker IN "
                               f"({','.join('?' * len(part))}) ORDER BY ticker, date", [start, end] + part)
            for t, d, c in cur:
                out.setdefault(t, []).append({"date": d, "close": c})
    except sqlite3.Error:
        return {}
    finally:
        conn.close()
    return out


def merge_weekly_daily(weekly, daily, start, end):
    """Недельный ряд до первого дневного закрытия + дневной ряд после него, всё внутри [start, end]."""
    out = {}
    for t in set(weekly) | set(daily):
        d_rows = [p for p in daily.get(t, []) if start <= p["date"] <= end]
        first_daily = d_rows[0]["date"] if d_rows else None
        w_rows = [p for p in weekly.get(t, []) if start <= p["date"] <= end and (first_daily is None or p["date"] < first_daily)]
        rows = w_rows + d_rows
        if rows:
            out[t] = rows
    return out


def long_floor(db_path):
    """Самая ранняя дата в history_long.db (None, если базы нет)."""
    if not db_path or not os.path.exists(db_path):
        return None
    conn = sqlite3.connect(db_path, timeout=30)
    try:
        return conn.execute("SELECT MIN(date) FROM weekly_closes").fetchone()[0]
    except sqlite3.Error:
        return None
    finally:
        conn.close()


def build_presets(earliest, latest):
    """Готовые периоды; earliest/latest — самая ранняя и самая поздняя даты данных (строки). Только то, что покрыто данными:
    начало периода не раньше самых ранних данных (с запасом 7 дней на выходные), конец не позже последней даты."""
    if not earliest or not latest:
        return []
    last = _d(latest)
    cands = list(FIXED_PRESETS)
    cands += [("lastweek", (last - timedelta(days=7)).isoformat(), latest),
              ("lastmonth", (last - timedelta(days=30)).isoformat(), latest),
              ("ytd", f"{last.year}-01-01", latest),
              ("lastyear", (last - timedelta(days=365)).isoformat(), latest)]
    out = []
    for pid, f, t in cands:
        if _d(earliest) <= _d(f) + timedelta(days=7) and t <= latest and f < t:
            out.append({"id": pid, "from": f, "to": t})
    return out
