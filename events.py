"""События для оповещений и календаря бумаг: отчётность, отсечка и выплата дивидендов, 52-недельные максимумы и минимумы,
покупки инсайдеров. Чистая логика: данные (фундаментал, ряды, покупки) приносит вызывающий."""
from datetime import date, timedelta

WINDOW_52W = 252          # торговых дней в «52 неделях»
MIN_HISTORY_52W = 120     # меньше закрытий для вывода «52-недельный» не считаем
MAX_DAYS = 90
MAX_TICKERS = 200


def range52(series, today_iso):
    """(максимум, минимум) закрытий последних 252 завершённых сессий (даты строго до today_iso); мало данных — None."""
    closes = [p["close"] for p in series if p["date"] < today_iso][-WINDOW_52W:]
    if len(closes) < MIN_HISTORY_52W:
        return None
    return max(closes), min(closes)


def extremes(series, since_iso):
    """Самые свежие закрытия, обновившие 52-недельный максимум/минимум, с даты since_iso:
    {"high52": (date, close) | None, "low52": ...}. Окно сравнения — до 252 предыдущих закрытий."""
    out = {"high52": None, "low52": None}
    closes = [p["close"] for p in series]
    for i, p in enumerate(series):
        if p["date"] < since_iso:
            continue
        window = closes[max(0, i - WINDOW_52W):i]
        if len(window) < MIN_HISTORY_52W:
            continue
        if p["close"] > max(window):
            out["high52"] = (p["date"], p["close"])
        if p["close"] < min(window):
            out["low52"] = (p["date"], p["close"])
    return out


def _d(s):
    try:
        return date.fromisoformat(s) if s else None
    except ValueError:
        return None


def build_events(tickers, days, today, fundamentals, series_of, insider):
    """tickers: список; today: date; fundamentals: {ticker: строка fundamentals.db}; series_of(ticker) -> ряд;
    insider: {ticker: {"date","usd","buyers"}} (покупки, поданные за последние `days` дней).
    Возвращает [{"ticker","date","kind","detail"}] по дате, затем тикеру и типу.
    Календарные (earnings, ex_dividend, dividend_pay) — в окне [today, today+days]; high52/low52 — самое свежее
    обновление экстремума за последние `days` дней; insider_buy — последняя покупка за `days` дней."""
    end = today + timedelta(days=days)
    since = (today - timedelta(days=days)).isoformat()
    out = []
    for t in tickers:
        f = fundamentals.get(t) or {}
        for key, kind in (("earnings_date", "earnings"), ("ex_dividend_date", "ex_dividend"),
                          ("dividend_date", "dividend_pay")):
            d = _d(f.get(key))
            if d and today <= d <= end:
                detail = ""
                if kind != "earnings" and f.get("dividend_rate") is not None:
                    detail = "annual dividend %g" % f["dividend_rate"]
                out.append({"ticker": t, "date": d.isoformat(), "kind": kind, "detail": detail})
        series = series_of(t)
        if series:
            ex = extremes(series, since)
            for kind in ("high52", "low52"):
                if ex[kind]:
                    out.append({"ticker": t, "date": ex[kind][0], "kind": kind, "detail": "close %.2f" % ex[kind][1]})
        b = insider.get(t)
        if b:
            out.append({"ticker": t, "date": b["date"], "kind": "insider_buy",
                        "detail": "buyers %d, about %d USD" % (b["buyers"], b["usd"])})
    out.sort(key=lambda e: (e["date"], e["ticker"], e["kind"]))
    return out
