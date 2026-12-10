"""
Живая крипта: CoinLore (https://www.coinlore.com/cryptocurrency-data-api) — бесплатно, без ключа,
разрешено «for personal and commercial use»; просят подпись «Data provided by CoinLore» со ссылкой
(стоит в приложении рядом с данными). Не чаще 1 запроса в секунду — мы берём раз в минуту.

  * fetch_tickers()        — топ монет одним запросом (/api/tickers/?start=0&limit=100);
  * fetch_by_ids(ids)      — наши 50 монет по id CoinLore (/api/ticker/?id=..);
  * to_markets(coins)      — ответ CoinLore -> словари в форме CoinGecko /coins/markets (их ест fetch_assets);
  * match(rows, coins)     — тикер нашей карты (BTC-USD) -> монета CoinLore: по SourceId из CSV, иначе по символу;
  * apply_live(cache, ...) — цена дня в ряд закрытий (сегодня по UTC: заменить последнюю свечу или дописать).

Индекс страха и жадности — alternative.me (https://alternative.me/crypto/api/): бесплатно, в том числе
для коммерческих проектов, подпись «Data: alternative.me» со ссылкой рядом с показателем.
"""
import json
import re
import time
import urllib.request
from datetime import datetime, timezone

TICKERS_URL = "https://api.coinlore.net/api/tickers/?start={start}&limit={limit}"
TICKER_URL = "https://api.coinlore.net/api/ticker/?id={ids}"
FNG_URL = "https://api.alternative.me/fng/?limit=2"
UA = {"User-Agent": "sp500heatmap-server", "Accept": "application/json"}


def _get(url, timeout=20):
    import sources
    sources.require("alternative" if "alternative.me" in url else "coinlore")
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def fetch_tickers(limit=100, getter=None):
    getter = getter or _get
    data = getter(TICKERS_URL.format(start=0, limit=limit))
    return data.get("data") or []


def fetch_by_ids(ids, getter=None):
    getter = getter or _get
    ids = [str(i) for i in ids if str(i).strip()]
    out = []
    for k in range(0, len(ids), 50):
        part = getter(TICKER_URL.format(ids=",".join(ids[k:k + 50])))
        out.extend(part if isinstance(part, list) else [])
        if k + 50 < len(ids):
            time.sleep(1.1)
    return out


def _f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def to_markets(coins):
    """CoinLore -> поля CoinGecko, которые использует fetch_assets (id, symbol, name, current_price, market_cap, 7d)."""
    out = []
    for c in coins:
        out.append({
            "id": c.get("nameid") or "",
            "source_id": str(c.get("id") or ""),
            "symbol": (c.get("symbol") or "").lower(),
            "name": c.get("name") or "",
            "current_price": _f(c.get("price_usd")),
            "market_cap": _f(c.get("market_cap_usd")),
            "price_change_percentage_24h": _f(c.get("percent_change_24h")),
            "price_change_percentage_7d_in_currency": _f(c.get("percent_change_7d")),
        })
    return out


def base_symbol(ticker):
    """BTC-USD -> BTC; UNI7083-USD -> UNI."""
    s = ticker.upper()
    if s.endswith("-USD"):
        s = s[:-4]
    return re.sub(r"\d+$", "", s)


def match(rows, coins):
    """rows: [{"ticker", "source_id"?}], coins: ответ CoinLore. -> ticker -> coin.
    Сначала по SourceId (id CoinLore из CSV), иначе по символу — берём монету с наибольшей капитализацией."""
    by_id = {str(c.get("id")): c for c in coins}
    by_sym = {}
    for c in sorted(coins, key=lambda c: _f(c.get("market_cap_usd")) or 0):
        by_sym[(c.get("symbol") or "").upper()] = c  # крупнейшая перезапишет мелкую
    out = {}
    for r in rows:
        c = by_id.get(str(r.get("source_id") or "")) if r.get("source_id") else None
        if c is None and not r.get("source_id"):
            c = by_sym.get(base_symbol(r["ticker"]))
        if c is not None:
            out[r["ticker"]] = c
    return out


def apply_live(cache, quotes, today=None, max_jump=0.5):
    """cache: ticker -> [{"date","close"}] (по возрастанию). quotes: ticker -> цена.
    Сегодняшняя (UTC) свеча = живая цена: заменяет последнюю за сегодня или дописывается.
    Цена, которая отличается от последнего закрытия больше чем на max_jump (50 %), — вероятно чужая монета: пропуск.
    Ряд заменяется новым списком (старый мог быть отдан другому потоку). Возвращает число обновлённых тикеров."""
    today = today or datetime.now(timezone.utc).strftime("%Y-%m-%d")
    n = 0
    for t, price in quotes.items():
        s = cache.get(t)
        if not s or not price or price <= 0:
            continue
        last = s[-1]
        if last["close"] > 0 and abs(price / last["close"] - 1) > max_jump:
            continue
        point = {"date": today, "close": float(price)}
        if last["date"] == today:
            cache[t] = s[:-1] + [point]
        elif last["date"] < today:
            cache[t] = s + [point]
        else:
            continue
        n += 1
    return n


def fetch_fear_greed(getter=None):
    """-> {"value", "classification", "previous", "updated", "source"} или None."""
    getter = getter or _get
    data = (getter(FNG_URL) or {}).get("data") or []
    if not data:
        return None
    cur = data[0]
    prev = data[1] if len(data) > 1 else {}
    try:
        value = int(cur["value"])
    except (KeyError, TypeError, ValueError):
        return None
    return {"value": value, "classification": cur.get("value_classification") or "",
            "previous": int(prev["value"]) if str(prev.get("value", "")).isdigit() else None,
            "updated": int(cur.get("timestamp") or 0), "source": "alternative.me"}
