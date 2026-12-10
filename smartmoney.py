"""Умные деньги: сделки инсайдеров (SEC EDGAR, форма 4), раскрытия Конгресса (необязательно) и 13F-гуру.

Источники и правила:
  * Инсайдеры — дневные индексы EDGAR (https://www.sec.gov/Archives/edgar/daily-index/YYYY/QTRn/form.YYYYMMDD.idx)
    и полный текст каждой формы 4 (в нём XML ownershipDocument). Берём только открытый рынок:
    код P (покупка) и S (продажа) в таблице неопционных сделок. Продажи, помеченные как план 10b5-1
    или идущие вместе с исполнением опциона (коды M/X/C), считаем «слабыми».
    Правила SEC: User-Agent с названием приложения и контактом, не больше 10 запросов в секунду (держим ≤ 8).
    Квартальные «Insider Transactions Data Sets» публикуются с большим опозданием (на 10.12.2026 нет 2026q2 и q3),
    поэтому для свежих 90 дней годятся только дневные индексы.
    Чтобы не качать ~1000 форм в день, берём лишь те, где эмитент (CIK) — компания из наших индексов
    (сопоставление CIK -> тикер: https://www.sec.gov/files/company_tickers.json).
  * Конгресс — машиночитаемого надёжного бесплатного источника нет (House Clerk отдаёт только PDF, сайт Senate eFD
    закрыт для автоматических клиентов), поэтому по умолчанию пусто. Необязательная лента: переменная окружения
    CONGRESS_FEED_URL — JSON-массив [{"ticker","date","who","role","type":"buy|sell","shares","value_usd","url"}].
  * Гуру — data/guru_holdings.json (tools/sync_udak_gurus.py).

Хранилище — SQLite (smartmoney.db), в памяти ничего большого: запросы агрегируют средствами SQL.
"""
import gzip
import hashlib
import json
import math
import os
import re
import sqlite3
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from datetime import date, datetime, timedelta, timezone

USER_AGENT = os.getenv("SEC_USER_AGENT", "SP500Heatmap-WorldMarkets hello@udak.eu")
SEC_MIN_INTERVAL = 0.125  # 8 запросов/с при лимите SEC 10/с
COMPANY_TICKERS_URL = "https://www.sec.gov/files/company_tickers.json"
DAILY_INDEX_URL = "https://www.sec.gov/Archives/edgar/daily-index/{y}/QTR{q}/form.{ymd}.idx"
FILING_URL = "https://www.sec.gov/Archives/edgar/data/{path}"
KEEP_DAYS = 130  # столько храним в базе (окно запросов — до 90)
VALID_DAYS = (30, 90)

# вес источников в итоговой оценке (сумма 1.0): покупки инсайдеров сильнее всего
W_INSIDER, W_CONGRESS, W_GURU = 0.6, 0.2, 0.2
WEAK_SELL_FACTOR = 0.25  # продажи по 10b5-1 / в связке с опционами считаем вчетверо слабее

_last_request = {"t": 0.0}


# ------------------------------------------------------------------ база

def connect(path):
    conn = sqlite3.connect(path, timeout=30)
    try:
        conn.execute("PRAGMA journal_mode=WAL")
    except sqlite3.OperationalError:
        pass
    conn.executescript("""
        CREATE TABLE IF NOT EXISTS insider_tx (
            accession TEXT NOT NULL, idx INTEGER NOT NULL, ticker TEXT NOT NULL, tx_date TEXT NOT NULL,
            filed TEXT, who TEXT, role TEXT, type TEXT NOT NULL, shares REAL, price REAL, value_usd REAL,
            weak INTEGER NOT NULL DEFAULT 0, url TEXT, PRIMARY KEY (accession, idx));
        CREATE INDEX IF NOT EXISTS insider_tx_ticker ON insider_tx (ticker, tx_date);
        CREATE TABLE IF NOT EXISTS filings (accession TEXT PRIMARY KEY, filed TEXT);
        CREATE TABLE IF NOT EXISTS congress_tx (
            id TEXT PRIMARY KEY, ticker TEXT NOT NULL, tx_date TEXT NOT NULL, who TEXT, role TEXT, type TEXT NOT NULL,
            shares REAL, value_usd REAL, url TEXT);
        CREATE INDEX IF NOT EXISTS congress_tx_ticker ON congress_tx (ticker, tx_date);
        CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT);
    """)
    return conn


def get_meta(conn, key, default=None):
    row = conn.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
    return row[0] if row else default


def set_meta(conn, key, value):
    conn.execute("INSERT OR REPLACE INTO meta VALUES (?,?)", (key, str(value)))


# ------------------------------------------------------------------ сеть (SEC)

def sec_get(url, timeout=30, retries=3, sleep=time.sleep):
    """(код, тело). Не чаще 8 запросов/с; 429/5xx — повтор с паузой; прочие ошибки — (код, b'')."""
    for attempt in range(retries):
        wait = SEC_MIN_INTERVAL - (time.monotonic() - _last_request["t"])
        if wait > 0:
            sleep(wait)
        _last_request["t"] = time.monotonic()
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept-Encoding": "gzip, deflate"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                body = r.read()
                if r.headers.get("Content-Encoding") == "gzip":
                    body = gzip.decompress(body)
                return r.status, body
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503, 504) and attempt < retries - 1:
                sleep(2 ** (attempt + 1))
                continue
            return e.code, b""
        except (urllib.error.URLError, TimeoutError, OSError):
            if attempt < retries - 1:
                sleep(2 ** (attempt + 1))
                continue
            return 0, b""
    return 0, b""


# ------------------------------------------------------------------ разбор EDGAR

INDEX_LINE = re.compile(r"^(\S+)\s+(.*?)\s+(\d+)\s+(\d{8})\s+(edgar/data/\d+/(\d{10}-\d{2}-\d{6})\.txt)\s*$")


def parse_daily_index(text):
    """Строки формы 4 дневного индекса -> [{"cik": int, "filed": "YYYY-MM-DD", "accession", "path"}].
    Одна форма стоит в индексе под эмитентом и под каждым владельцем — дубликаты по accession убираем в вызывающем."""
    out = []
    for line in text.splitlines():
        m = INDEX_LINE.match(line)
        if not m or m.group(1) != "4":
            continue
        d = m.group(4)
        out.append({"cik": int(m.group(3)), "filed": f"{d[:4]}-{d[4:6]}-{d[6:]}", "accession": m.group(6),
                    "path": m.group(5)[len("edgar/data/"):]})
    return out


def norm_ticker(sym):
    return (sym or "").strip().upper().replace("-", ".").replace(" ", "")


def load_cik_map(known, fetch=sec_get):
    """{cik(int): [наши тикеры]} из company_tickers.json; known — множество наших тикеров (None — все)."""
    status, body = fetch(COMPANY_TICKERS_URL)
    if status != 200 or not body:
        return {}
    out = {}
    for rec in json.loads(body).values():
        t = norm_ticker(rec.get("ticker"))
        if t and (known is None or t in known):
            out.setdefault(int(rec["cik_str"]), []).append(t)
    return out


def _text(node, path):
    el = node.find(path)
    return (el.text or "").strip() if el is not None and el.text else ""


def _num(s):
    try:
        v = float(s)
    except (TypeError, ValueError):
        return None
    return v if math.isfinite(v) else None


def person_name(raw, natural):
    """В форме 4 имя записано «ФАМИЛИЯ ИМЯ ОТЧЕСТВО»: для людей переставляем, для фондов оставляем."""
    parts = (raw or "").split()
    if natural and len(parts) >= 2:
        parts = parts[1:] + parts[:1]
    return " ".join(p.capitalize() if p.isupper() or p.islower() else p for p in parts)


def parse_form4(body, accession, path, filed):
    """Полный текст формы 4 (байты) -> список сделок P/S: [{ticker, tx_date, who, role, type, shares, price,
    value_usd, weak, url, idx}]. Нет ownershipDocument или битый XML — пусто."""
    text = body.decode("utf-8", errors="replace") if isinstance(body, bytes) else body
    m = re.search(r"<ownershipDocument>.*?</ownershipDocument>", text, re.S)
    if not m:
        return []
    try:
        root = ET.fromstring(m.group(0))
    except ET.ParseError:
        return []
    if _text(root, "documentType") not in ("4", "4/A"):
        return []
    symbol = norm_ticker(_text(root, "issuer/issuerTradingSymbol"))
    owners, roles = [], []
    for ro in root.findall("reportingOwner"):
        rel = ro.find("reportingOwnerRelationship")
        flag = lambda tag: rel is not None and _text(rel, tag).lower() in ("1", "true")  # noqa: E731
        natural = flag("isDirector") or flag("isOfficer")
        owners.append(person_name(_text(ro, "reportingOwnerId/rptOwnerName"), natural))
        parts = []
        if flag("isOfficer"):
            parts.append(_text(rel, "officerTitle") or "Officer")
        if flag("isDirector"):
            parts.append("Director")
        if flag("isTenPercentOwner"):
            parts.append("10% owner")
        if not parts and rel is not None:
            parts.append(_text(rel, "otherText") or "Other")
        roles.append(", ".join(parts))
    who = "; ".join(o for o in owners if o)[:120]
    role = roles[0] if roles else ""
    weak_doc = _text(root, "aff10b5One").lower() in ("1", "true")
    foot = " ".join((f.text or "") for f in root.iter("footnote")).lower()
    if "10b5-1" in foot or "10b5‑1" in foot:
        weak_doc = True
    exercise = any(_text(t, "transactionCoding/transactionCode") in ("M", "X", "C")
                   for t in root.findall("derivativeTable/derivativeTransaction"))
    cik_dir = path.split("/")[0]
    url = f"https://www.sec.gov/Archives/edgar/data/{cik_dir}/{accession.replace('-', '')}/{accession}-index.htm"
    out = []
    for i, tr in enumerate(root.findall("nonDerivativeTable/nonDerivativeTransaction")):
        code = _text(tr, "transactionCoding/transactionCode")
        if code not in ("P", "S"):
            continue
        shares = _num(_text(tr, "transactionAmounts/transactionShares/value"))
        price = _num(_text(tr, "transactionAmounts/transactionPricePerShare/value"))
        tx_date = _text(tr, "transactionDate/value")[:10]
        if not shares or shares <= 0 or not re.match(r"^\d{4}-\d{2}-\d{2}$", tx_date):
            continue
        value = round(shares * price, 2) if price else None
        out.append({"idx": i, "ticker": symbol, "tx_date": tx_date, "filed": filed, "who": who, "role": role,
                    "type": "buy" if code == "P" else "sell", "shares": shares, "price": price, "value_usd": value,
                    "weak": 1 if code == "S" and (weak_doc or exercise) else 0, "url": url})
    return out


# ------------------------------------------------------------------ обновление

def _weekdays(start, end):
    d = start
    while d <= end:
        if d.weekday() < 5:
            yield d
        d += timedelta(days=1)


def refresh_insiders(db_path, known, days=90, today=None, fetch=sec_get, log=print, max_seconds=None):
    """Докачивает формы 4 за последние `days` дней (только дни и формы, которых ещё нет в базе).
    today — дата по Нью-Йорку. Возвращает {"days": обработано дней, "filings": новых форм, "trades": сделок}."""
    today = today or date.today()
    started = time.monotonic()
    stats = {"days": 0, "filings": 0, "trades": 0}
    cik_map = load_cik_map(known, fetch)
    if not cik_map:
        log("⚠️ smartmoney: company_tickers.json не получен — пропускаем")
        return stats
    conn = connect(db_path)
    try:
        for day in _weekdays(today - timedelta(days=days), today):
            ymd = day.strftime("%Y%m%d")
            if get_meta(conn, f"day:{ymd}"):
                continue
            if max_seconds and time.monotonic() - started > max_seconds:
                break
            q = (day.month - 1) // 3 + 1
            status, body = fetch(DAILY_INDEX_URL.format(y=day.year, q=q, ymd=ymd))
            if status != 200:
                # праздник или индекс ещё не опубликован: свежие дни повторим позже, старые считаем пустыми
                if status in (403, 404) and day < today - timedelta(days=3):
                    with conn:
                        set_meta(conn, f"day:{ymd}", "empty")
                continue
            todo = {}
            for rec in parse_daily_index(body.decode("utf-8", errors="replace")):
                if rec["cik"] in cik_map and rec["accession"] not in todo:
                    todo[rec["accession"]] = rec
            for acc, rec in todo.items():
                if conn.execute("SELECT 1 FROM filings WHERE accession=?", (acc,)).fetchone():
                    continue
                st, fbody = fetch(FILING_URL.format(path=rec["path"]))
                if st != 200:
                    continue  # не помечаем: попробуем при следующем проходе
                trades = parse_form4(fbody, acc, rec["path"], rec["filed"])
                allowed = cik_map[rec["cik"]]
                with conn:
                    for t in trades:
                        t["ticker"] = t["ticker"] if t["ticker"] in allowed or (known and t["ticker"] in known) \
                            else allowed[0]
                        conn.execute("INSERT OR REPLACE INTO insider_tx (accession,idx,ticker,tx_date,filed,who,role,"
                                     "type,shares,price,value_usd,weak,url) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                                     (acc, t["idx"], t["ticker"], t["tx_date"], t["filed"], t["who"], t["role"],
                                      t["type"], t["shares"], t["price"], t["value_usd"], t["weak"], t["url"]))
                    conn.execute("INSERT OR IGNORE INTO filings VALUES (?,?)", (acc, rec["filed"]))
                stats["filings"] += 1
                stats["trades"] += len(trades)
            if day < today:  # индекс прошедшего дня полный
                with conn:
                    set_meta(conn, f"day:{ymd}", "done")
            stats["days"] += 1
        cutoff = (today - timedelta(days=KEEP_DAYS)).isoformat()
        with conn:
            conn.execute("DELETE FROM insider_tx WHERE tx_date < ?", (cutoff,))
            conn.execute("DELETE FROM filings WHERE filed < ?", (cutoff,))
            conn.execute("DELETE FROM meta WHERE key LIKE 'day:%' AND key < ?",
                         ("day:" + (today - timedelta(days=KEEP_DAYS)).strftime("%Y%m%d"),))
            set_meta(conn, "insiders_refreshed", datetime.now(timezone.utc).strftime("%Y-%m-%d"))
    finally:
        conn.close()
    return stats


def refresh_congress(db_path, url=None, fetch=None, log=print):
    """Необязательная лента Конгресса (CONGRESS_FEED_URL). Нет адреса — ничего не делаем, возвращаем None."""
    url = url if url is not None else os.getenv("CONGRESS_FEED_URL", "").strip()
    if not url:
        return None
    fetch = fetch or (lambda u: _plain_get(u))
    status, body = fetch(url)
    if status != 200:
        log(f"⚠️ smartmoney: лента Конгресса недоступна ({status})")
        return 0
    try:
        items = json.loads(body)
    except ValueError:
        return 0
    rows = []
    for it in items if isinstance(items, list) else []:
        if not isinstance(it, dict) or it.get("type") not in ("buy", "sell"):
            continue
        t, d = norm_ticker(it.get("ticker")), str(it.get("date") or "")[:10]
        if not t or not re.match(r"^\d{4}-\d{2}-\d{2}$", d):
            continue
        key = hashlib.sha1(f"{t}|{d}|{it.get('who')}|{it.get('type')}|{it.get('value_usd')}".encode()).hexdigest()[:20]
        rows.append((key, t, d, str(it.get("who") or "")[:120], str(it.get("role") or "")[:60], it["type"],
                     _num(it.get("shares")), _num(it.get("value_usd")), str(it.get("url") or "")))
    conn = connect(db_path)
    try:
        with conn:
            conn.executemany("INSERT OR REPLACE INTO congress_tx VALUES (?,?,?,?,?,?,?,?,?)", rows)
            conn.execute("DELETE FROM congress_tx WHERE tx_date < ?",
                         ((date.today() - timedelta(days=KEEP_DAYS)).isoformat(),))
            set_meta(conn, "congress_refreshed", datetime.now(timezone.utc).strftime("%Y-%m-%d"))
    finally:
        conn.close()
    return len(rows)


def _plain_get(url, timeout=30):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read()
    except (urllib.error.URLError, TimeoutError, OSError):
        return 0, b""


# ------------------------------------------------------------------ гуру

def load_gurus(path):
    """ticker -> {"holders": n, "added": n, "reduced": n, "list": [{"name","changeQ","reportDate"}]}"""
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    out = {}
    for g in data.get("gurus", []):
        for ticker, h in (g.get("holdings") or {}).items():
            e = out.setdefault(norm_ticker(ticker), {"holders": 0, "added": 0, "reduced": 0, "list": []})
            e["holders"] += 1
            ch = h.get("changeQ")
            e["added"] += ch in ("add", "new")
            e["reduced"] += ch == "reduce"
            e["list"].append({"name": g.get("name") or g.get("key"), "changeQ": ch, "reportDate": g.get("reportDate"),
                              "weightPct": h.get("weightPct")})
    return out


# ------------------------------------------------------------------ оценка

def insider_component(buy_usd, buyers, sell_strong_usd, sell_weak_usd):
    """-0.5 .. 1: покупки насыщаются около 300 тыс. USD (несколько покупателей усиливают до x2), продажи тянут вниз
    не сильнее чем на 0.5 (их причины чаще налоговые и плановые); слабые продажи весят вчетверо меньше."""
    buy = math.tanh(buy_usd / 300_000.0) * min(2.0, 1 + 0.25 * max(0, buyers - 1))
    sell = 0.5 * math.tanh((sell_strong_usd + WEAK_SELL_FACTOR * sell_weak_usd) / 20_000_000.0)
    return max(-0.5, min(1.0, buy - sell))


def compute_score(stats):
    """Итог −1..1 = 0.6·инсайдеры + 0.2·Конгресс + 0.2·гуру. Нет данных источника — его вклад 0 (оценка не растягивается)."""
    if "_sell_strong" in stats or "_sell_weak" in stats:
        strong, weak = stats.get("_sell_strong", 0.0), stats.get("_sell_weak", 0.0)
    else:  # нет разбивки — все продажи считаем обычными
        strong, weak = stats["insider_sell_usd"], 0.0
    ins = insider_component(stats["insider_buy_usd"], stats["insider_buyers"], strong, weak)
    cong = math.tanh((stats["congress_buys"] - stats["congress_sells"]) / 3.0)
    guru = math.tanh((stats["guru_added"] - stats["guru_reduced"]) / 2.0)
    return round(max(-1.0, min(1.0, W_INSIDER * ins + W_CONGRESS * cong + W_GURU * guru)), 3)


def empty_stats():
    return {"insider_buy_usd": 0, "insider_sell_usd": 0, "insider_buyers": 0, "insider_sellers": 0,
            "congress_buys": 0, "congress_sells": 0, "guru_holders": 0, "guru_added": 0, "guru_reduced": 0,
            "score": 0.0}


def _chunks(seq, n=500):
    seq = list(seq)
    for i in range(0, len(seq), n):
        yield seq[i:i + n]


def build_summary(db_path, tickers, days, gurus, today=None):
    """{ticker: статистика} только для тикеров с хоть какой-то активностью. today — дата отсчёта окна."""
    today = today or date.today()
    cutoff = (today - timedelta(days=days)).isoformat()
    tickers = list(dict.fromkeys(norm_ticker(t) for t in tickers))
    acc = {}
    if os.path.exists(db_path):
        conn = connect(db_path)
        try:
            for part in _chunks(tickers):
                ph = ",".join("?" * len(part))
                for t, typ, n_who, usd, strong, weak in conn.execute(
                        "SELECT ticker, type, COUNT(DISTINCT who), COALESCE(SUM(value_usd),0), "
                        "COALESCE(SUM(CASE WHEN weak=0 THEN value_usd END),0), "
                        "COALESCE(SUM(CASE WHEN weak=1 THEN value_usd END),0) FROM insider_tx "
                        f"WHERE tx_date >= ? AND ticker IN ({ph}) GROUP BY ticker, type", [cutoff] + part):
                    s = acc.setdefault(t, empty_stats())
                    if typ == "buy":
                        s["insider_buy_usd"], s["insider_buyers"] = round(usd), n_who
                    else:
                        s["insider_sell_usd"], s["insider_sellers"] = round(usd), n_who
                        s["_sell_strong"], s["_sell_weak"] = strong, weak
                for t, typ, n in conn.execute(
                        "SELECT ticker, type, COUNT(*) FROM congress_tx "
                        f"WHERE tx_date >= ? AND ticker IN ({ph}) GROUP BY ticker, type", [cutoff] + part):
                    s = acc.setdefault(t, empty_stats())
                    s["congress_buys" if typ == "buy" else "congress_sells"] = n
        finally:
            conn.close()
    for t in tickers:
        g = gurus.get(t)
        if g:
            s = acc.setdefault(t, empty_stats())
            s["guru_holders"], s["guru_added"], s["guru_reduced"] = g["holders"], g["added"], g["reduced"]
    out = {}
    for t, s in acc.items():
        s["score"] = compute_score(s)
        out[t] = {k: v for k, v in s.items() if not k.startswith("_")}
    return out


def build_transactions(db_path, ticker, days, gurus, today=None, limit=200):
    """Сделки одного тикера (инсайдеры, Конгресс, гуру), новые сверху."""
    today = today or date.today()
    cutoff = (today - timedelta(days=days)).isoformat()
    t = norm_ticker(ticker)
    rows = []
    if os.path.exists(db_path):
        conn = connect(db_path)
        try:
            for d, who, role, typ, sh, val, url in conn.execute(
                    "SELECT tx_date, who, role, type, shares, value_usd, url FROM insider_tx "
                    "WHERE ticker=? AND tx_date>=? ORDER BY tx_date DESC LIMIT ?", (t, cutoff, limit)):
                rows.append({"date": d, "who": who, "role": role, "source": "insider", "type": typ,
                             "shares": sh, "value_usd": val, "url": url})
            for d, who, role, typ, sh, val, url in conn.execute(
                    "SELECT tx_date, who, role, type, shares, value_usd, url FROM congress_tx "
                    "WHERE ticker=? AND tx_date>=? ORDER BY tx_date DESC LIMIT ?", (t, cutoff, limit)):
                rows.append({"date": d, "who": who, "role": role, "source": "congress", "type": typ,
                             "shares": sh, "value_usd": val, "url": url})
        finally:
            conn.close()
    g = gurus.get(t)
    for h in (g["list"] if g else []):
        if h["changeQ"] in ("add", "new", "reduce"):
            rows.append({"date": h["reportDate"], "who": h["name"], "role": "13F", "source": "guru",
                         "type": "sell" if h["changeQ"] == "reduce" else "buy", "shares": None, "value_usd": None,
                         "url": ""})
    rows.sort(key=lambda r: r["date"] or "", reverse=True)
    return rows[:limit]


def insider_buys(db_path, tickers, since_filed):
    """{ticker: {"date": последняя дата покупки, "usd": сумма, "buyers": число людей}} по формам, поданным с since_filed."""
    if not os.path.exists(db_path):
        return {}
    tickers = list(dict.fromkeys(norm_ticker(t) for t in tickers))
    out = {}
    conn = connect(db_path)
    try:
        for part in _chunks(tickers):
            ph = ",".join("?" * len(part))
            for t, d, usd, n in conn.execute(
                    "SELECT ticker, MAX(tx_date), COALESCE(SUM(value_usd),0), COUNT(DISTINCT who) FROM insider_tx "
                    f"WHERE type='buy' AND filed >= ? AND ticker IN ({ph}) GROUP BY ticker", [since_filed] + part):
                out[t] = {"date": d, "usd": round(usd), "buyers": n}
    finally:
        conn.close()
    return out


def last_refresh(db_path):
    if not os.path.exists(db_path):
        return None
    conn = connect(db_path)
    try:
        return get_meta(conn, "insiders_refreshed")
    finally:
        conn.close()
