"""Версия 1.2: умные деньги, повтор рынка, события, снимок, новые правила push. Сеть везде подменена."""
import json
import os
import sqlite3
import sys
from datetime import date, datetime, timedelta, timezone

import pytest
from fastapi.testclient import TestClient

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import events
import fetch_fundamentals
import news
import push
import push_i18n
import replay
import server
import smartmoney


# ------------------------------------------------------------------ общие данные

def weekdays(start, n):
    d, out = start, []
    while len(out) < n:
        if d.weekday() < 5:
            out.append(d.isoformat())
        d += timedelta(days=1)
    return out


DATES = weekdays(date(2026, 10, 1), 50)       # 2026-10-01 .. 2026-12-09
TODAY = date.fromisoformat(DATES[-1])


def flat_series(price=100.0, jumps=None, n=len(DATES)):
    jumps = jumps or {}
    out, p = [], price
    for i, d in enumerate(DATES[-n:]):
        p *= 1 + jumps.get(d, 0.001) / 100 if d not in jumps else 1 + jumps[d] / 100
        out.append({"date": d, "close": round(p, 4)})
    return out


@pytest.fixture
def v12(tmp_path, monkeypatch):
    (tmp_path / "SP500_with_market_cap.csv").write_text(
        "Symbol,Security,GICS Sector,GICS Sub-Industry,Market Cap\n"
        "AAPL,Apple,Information Technology,Hardware,3T\n"
        "TSLA,Tesla,Consumer Discretionary,Autos,1T\n"
        "SMALL,Small Co,Health Care,Biotech,1B\n"
        "MSFT,Microsoft,Information Technology,Software,2T\n")
    monkeypatch.setattr(server, "BASE_DIR", str(tmp_path))
    monkeypatch.chdir(tmp_path)   # старый market-hierarchy читает CSV по относительному пути
    monkeypatch.setattr(server, "REGISTRY_PATH", str(tmp_path / "no_registry.json"))
    server._registry_cache.update(mtime=None, data=server.DEFAULT_REGISTRY)
    server._index_rows_cache.clear()
    for name, fname in (("FUNDAMENTALS_DB_PATH", "f.db"), ("SMARTMONEY_DB_PATH", "sm.db"), ("NEWS_DB_PATH", "n.db"),
                        ("LONG_DB_PATH", "long.db"), ("GURU_HOLDINGS_PATH", "gurus.json")):
        monkeypatch.setattr(server, name, str(tmp_path / fname))
    for cache in (server._smartmoney_cache, server._replay_cache, server._snapshot_cache):
        cache.clear()
    server._gurus_cache.update(mtime=None, data={})
    server._long_floor_cache.update(mtime=None, value=None)
    server.history_cache.clear()
    server.world_history_cache.clear()
    server.price_cache.clear()
    jump = DATES[30]
    server.history_cache.update({
        "AAPL": flat_series(100),
        "TSLA": flat_series(200, {jump: 10.0}),           # +10% >= 7% (крупная компания)
        "SMALL": flat_series(10, {DATES[31]: 13.0}),
        "MSFT": flat_series(300),
    })
    server._overview_cache["version"] += 1
    yield tmp_path
    server._registry_cache.update(mtime=None, data=server.DEFAULT_REGISTRY)
    server._index_rows_cache.clear()
    server.history_cache.clear()
    for cache in (server._smartmoney_cache, server._replay_cache, server._snapshot_cache):
        cache.clear()


@pytest.fixture
def client():
    return TestClient(server.app)


# ------------------------------------------------------------------ умные деньги: разбор EDGAR

def form4_xml(code="P", price="10.50", shares="1000", aff="false", derivative_code=None, symbol="AAPL",
              name="DOE JOHN A", officer="true", title="CEO"):
    deriv = ""
    if derivative_code:
        deriv = (f"<derivativeTable><derivativeTransaction><transactionDate><value>2026-12-02</value></transactionDate>"
                 f"<transactionCoding><transactionCode>{derivative_code}</transactionCode></transactionCoding>"
                 f"</derivativeTransaction></derivativeTable>")
    price_xml = f"<transactionPricePerShare><value>{price}</value></transactionPricePerShare>" if price else \
        "<transactionPricePerShare><footnoteId id=\"F1\"/></transactionPricePerShare>"
    return f"""<SEC-DOCUMENT>junk<XML><?xml version="1.0"?>
<ownershipDocument><documentType>4</documentType><periodOfReport>2026-12-02</periodOfReport>
<issuer><issuerCik>0000320193</issuerCik><issuerTradingSymbol>{symbol}</issuerTradingSymbol></issuer>
<reportingOwner><reportingOwnerId><rptOwnerName>{name}</rptOwnerName></reportingOwnerId>
<reportingOwnerRelationship><isDirector>true</isDirector><isOfficer>{officer}</isOfficer>
<isTenPercentOwner>false</isTenPercentOwner><officerTitle>{title}</officerTitle></reportingOwnerRelationship></reportingOwner>
<aff10b5One>{aff}</aff10b5One>{deriv}
<nonDerivativeTable>
<nonDerivativeTransaction><transactionDate><value>2026-12-02</value></transactionDate>
<transactionCoding><transactionCode>{code}</transactionCode></transactionCoding>
<transactionAmounts><transactionShares><value>{shares}</value></transactionShares>{price_xml}</transactionAmounts>
</nonDerivativeTransaction>
<nonDerivativeTransaction><transactionDate><value>2026-12-02</value></transactionDate>
<transactionCoding><transactionCode>A</transactionCode></transactionCoding>
<transactionAmounts><transactionShares><value>5</value></transactionShares></transactionAmounts>
</nonDerivativeTransaction></nonDerivativeTable>
<footnotes><footnote id="F1">text</footnote></footnotes>
</ownershipDocument></XML></SEC-DOCUMENT>""".encode()


class TestParseForm4:
    def test_open_market_buy(self):
        t = smartmoney.parse_form4(form4_xml(), "0001-26-000001", "320193/0001-26-000001.txt", "2026-12-03")
        assert len(t) == 1  # награда (код A) отброшена
        assert t[0]["type"] == "buy" and t[0]["value_usd"] == 10500.0 and t[0]["weak"] == 0
        assert t[0]["who"] == "John A Doe" and t[0]["role"] == "CEO, Director" and t[0]["ticker"] == "AAPL"
        assert t[0]["url"] == "https://www.sec.gov/Archives/edgar/data/320193/000126000001/0001-26-000001-index.htm"

    def test_sale_10b5_1_and_exercise_are_weak(self):
        a = smartmoney.parse_form4(form4_xml("S", aff="true"), "a", "1/a.txt", "2026-12-03")[0]
        b = smartmoney.parse_form4(form4_xml("S", derivative_code="M"), "b", "1/b.txt", "2026-12-03")[0]
        c = smartmoney.parse_form4(form4_xml("S"), "c", "1/c.txt", "2026-12-03")[0]
        assert (a["weak"], b["weak"], c["weak"]) == (1, 1, 0)

    def test_missing_price_and_garbage(self):
        t = smartmoney.parse_form4(form4_xml(price=None), "a", "1/a.txt", "2026-12-03")[0]
        assert t["value_usd"] is None
        assert smartmoney.parse_form4(b"no xml here", "a", "1/a.txt", "2026-12-03") == []
        assert smartmoney.parse_form4(b"<ownershipDocument><broken></ownershipDocument>", "a", "1/a.txt", "x") == []

    def test_parse_daily_index(self):
        text = ("Form Type   Company Name   CIK   Date Filed  File Name\n-----\n"
                "4                AES CORP        874761      20261204    edgar/data/874761/0001140361-26-046917.txt   \n"
                "4/A              X CORP          1           20261204    edgar/data/1/0000000001-26-000001.txt\n"
                "10-K             Y CORP          2           20261204    edgar/data/2/0000000002-26-000001.txt\n")
        recs = smartmoney.parse_daily_index(text)
        assert recs == [{"cik": 874761, "filed": "2026-12-04", "accession": "0001140361-26-046917",
                         "path": "874761/0001140361-26-046917.txt"}]


def fake_sec(day_iso="2026-12-04", filings=None):
    """Подмена sec_get: company_tickers, дневной индекс одного дня, тексты форм."""
    filings = filings or {"0000000001-26-000001": form4_xml("P")}
    ymd = day_iso.replace("-", "")
    calls = []

    def fetch(url):
        calls.append(url)
        if url == smartmoney.COMPANY_TICKERS_URL:
            return 200, json.dumps({"0": {"cik_str": 320193, "ticker": "AAPL", "title": "Apple"}}).encode()
        if f"form.{ymd}.idx" in url:
            lines = [f"4  APPLE INC  320193  {ymd}  edgar/data/320193/{a}.txt" for a in filings]
            lines += [f"4  DOE JOHN  999  {ymd}  edgar/data/999/{a}.txt" for a in filings]  # тот же accession у владельца
            lines += [f"4  OTHER CO  555  {ymd}  edgar/data/555/0000000009-26-000009.txt"]
            return 200, "\n".join(lines).encode()
        if "form." in url and ".idx" in url:
            return 404, b""
        for a, body in filings.items():
            if url.endswith(f"{a}.txt"):
                return 200, body
        return 404, b""
    fetch.calls = calls
    return fetch


class TestRefresh:
    def test_refresh_stores_only_known_issuers_once(self, tmp_path):
        db = str(tmp_path / "sm.db")
        fetch = fake_sec()
        res = smartmoney.refresh_insiders(db, {"AAPL"}, days=2, today=date(2026, 12, 5), fetch=fetch)
        assert res["filings"] == 1 and res["trades"] == 1
        filing_calls = [u for u in fetch.calls if u.endswith(".txt")]
        assert len(filing_calls) == 1 and "/320193/" in filing_calls[0]   # чужой эмитент не скачивался
        # повтор: день помечен готовым, формы не качаются заново
        fetch.calls.clear()
        res2 = smartmoney.refresh_insiders(db, {"AAPL"}, days=2, today=date(2026, 12, 5), fetch=fetch)
        assert res2["filings"] == 0 and not [u for u in fetch.calls if u.endswith(".txt")]
        conn = sqlite3.connect(db)
        assert conn.execute("SELECT ticker, type FROM insider_tx").fetchall() == [("AAPL", "buy")]

    def test_user_agent_and_rate_limit_constants(self):
        assert "hello@udak.eu" in smartmoney.USER_AGENT
        assert 1 / smartmoney.SEC_MIN_INTERVAL <= 10

    def test_unreachable_company_tickers_does_nothing(self, tmp_path):
        res = smartmoney.refresh_insiders(str(tmp_path / "x.db"), {"AAPL"}, days=2, today=date(2026, 12, 5),
                                          fetch=lambda u: (0, b""), log=lambda *a: None)
        assert res == {"days": 0, "filings": 0, "trades": 0}

    def test_congress_feed_optional(self, tmp_path, monkeypatch):
        db = str(tmp_path / "c.db")
        monkeypatch.delenv("CONGRESS_FEED_URL", raising=False)
        assert smartmoney.refresh_congress(db) is None
        feed = [{"ticker": "AAPL", "date": TODAY.isoformat(), "who": "Rep X", "role": "House", "type": "buy",
                 "value_usd": 15000, "url": "https://example.test/x"}, {"ticker": "", "type": "buy"}]
        n = smartmoney.refresh_congress(db, url="http://feed", fetch=lambda u: (200, json.dumps(feed).encode()))
        assert n == 1
        s = smartmoney.build_summary(db, ["AAPL"], 30, {}, today=TODAY)
        assert s["AAPL"]["congress_buys"] == 1 and s["AAPL"]["score"] > 0


class TestScore:
    def test_ranges_and_directions(self):
        base = smartmoney.empty_stats()
        assert smartmoney.compute_score(base) == 0.0
        buy = dict(base, insider_buy_usd=500_000, insider_buyers=3)
        sell = dict(base, insider_sell_usd=50_000_000, insider_sellers=3, _sell_strong=50_000_000)
        assert 0 < smartmoney.compute_score(buy) <= 1
        assert -1 <= smartmoney.compute_score(sell) < 0
        assert smartmoney.compute_score(buy) > abs(smartmoney.compute_score(sell))  # покупки весят больше продаж

    def test_weak_sales_count_less(self):
        strong = dict(smartmoney.empty_stats(), insider_sell_usd=10_000_000, _sell_strong=10_000_000)
        weak = dict(smartmoney.empty_stats(), insider_sell_usd=10_000_000, _sell_weak=10_000_000)
        assert smartmoney.compute_score(strong) < smartmoney.compute_score(weak) < 0

    def test_score_is_clamped(self):
        huge = dict(smartmoney.empty_stats(), insider_buy_usd=1e12, insider_buyers=50, congress_buys=99, guru_added=99)
        assert smartmoney.compute_score(huge) <= 1.0


def seed_insiders(db, today=TODAY):
    conn = smartmoney.connect(db)
    d = today.isoformat()
    old = (today - timedelta(days=60)).isoformat()
    rows = [("a1", 0, "AAPL", d, d, "Ann Buyer", "CEO", "buy", 1000, 100.0, 100000.0, 0, "u1"),
            ("a2", 0, "AAPL", d, d, "Bob Buyer", "CFO", "buy", 500, 100.0, 50000.0, 0, "u2"),
            ("a3", 0, "AAPL", d, d, "Cy Seller", "Director", "sell", 100, 100.0, 10000.0, 0, "u3"),
            ("a4", 0, "AAPL", d, d, "Cy Seller", "Director", "sell", 100, 100.0, 10000.0, 1, "u3"),
            ("a5", 0, "MSFT", old, old, "Old Timer", "CEO", "buy", 1, 1.0, 1.0, 0, "u5")]
    with conn:
        conn.executemany("INSERT INTO insider_tx (accession,idx,ticker,tx_date,filed,who,role,type,shares,price,value_usd,"
                         "weak,url) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)", rows)
    conn.close()


class TestSmartmoneyEndpoints:
    def write_gurus(self, path):
        path.write_text(json.dumps({"gurus": [
            {"key": "buffett", "name": "Warren B", "reportDate": "2026-09-30",
             "holdings": {"AAPL": {"weightPct": 20, "changeQ": "add"}, "MSFT": {"weightPct": 1, "changeQ": "reduce"}}},
            {"key": "x", "name": "Fund X", "reportDate": "2026-09-30", "holdings": {"AAPL": {"weightPct": 5, "changeQ": "hold"}}}]}))

    def test_summary_contract(self, v12, client):
        seed_insiders(server.SMARTMONEY_DB_PATH)
        self.write_gurus(v12 / "gurus.json")
        r = client.get("/api/v1/smartmoney?index=sp500&days=30")
        assert r.status_code == 200
        body = r.json()
        assert set(body) == {"as_of", "days", "items"} and body["days"] == 30
        aapl = body["items"]["AAPL"]
        assert set(aapl) == {"insider_buy_usd", "insider_sell_usd", "insider_buyers", "insider_sellers", "congress_buys",
                             "congress_sells", "guru_holders", "guru_added", "guru_reduced", "score"}
        assert aapl["insider_buy_usd"] == 150000 and aapl["insider_buyers"] == 2
        assert aapl["insider_sell_usd"] == 20000 and aapl["insider_sellers"] == 1
        assert aapl["guru_holders"] == 2 and aapl["guru_added"] == 1 and aapl["guru_reduced"] == 0
        assert 0 < aapl["score"] <= 1
        assert body["items"]["MSFT"]["insider_buy_usd"] == 0          # покупка 60 дней назад вне окна 30
        assert body["items"]["MSFT"]["guru_reduced"] == 1 and body["items"]["MSFT"]["score"] < 0
        assert "TSLA" not in body["items"]                            # без активности — нет в items
        d90 = client.get("/api/v1/smartmoney?days=90").json()["items"]
        assert d90["MSFT"]["insider_buy_usd"] == 1

    def test_validation(self, v12, client):
        assert client.get("/api/v1/smartmoney?days=7").status_code == 400
        assert client.get("/api/v1/smartmoney?index=nope").status_code == 404
        assert client.get("/api/v1/smartmoney/AAPL?days=45").status_code == 400

    def test_empty_when_no_database(self, v12, client):
        r = client.get("/api/v1/smartmoney").json()
        assert r["items"] == {} and r["days"] == 30

    def test_ticker_transactions(self, v12, client):
        seed_insiders(server.SMARTMONEY_DB_PATH)
        self.write_gurus(v12 / "gurus.json")
        body = client.get("/api/v1/smartmoney/aapl?days=90").json()
        assert body["ticker"] == "AAPL"
        tx = body["transactions"]
        assert {t["source"] for t in tx} == {"insider", "guru"}
        first = next(t for t in tx if t["source"] == "insider" and t["who"] == "Ann Buyer")
        assert set(first) == {"date", "who", "role", "source", "type", "shares", "value_usd", "url"}
        assert first["type"] == "buy" and first["value_usd"] == 100000.0 and first["url"] == "u1"
        guru = next(t for t in tx if t["source"] == "guru")
        assert guru["type"] == "buy" and guru["role"] == "13F" and guru["value_usd"] is None
        assert [t["date"] for t in tx] == sorted((t["date"] for t in tx), reverse=True)


# ------------------------------------------------------------------ повтор рынка

class TestReplayLogic:
    def series(self, *closes, start=0):
        return [{"date": DATES[start + i], "close": c} for i, c in enumerate(closes)]

    def test_frames_cumulative_percent(self):
        s = {"A": self.series(100, 110, 121), "B": self.series(50, 50, 25)}
        dates = replay.grid_dates(s, DATES[0], DATES[2], "day")
        tickers, frames = replay.build_frames(["A", "B", "C"], s, dates)
        assert tickers == ["A", "B"] and len(frames) == 3
        assert frames[0] == [0.0, 0.0] and frames[2] == [21.0, -50.0]

    def test_late_listing_starts_with_null(self):
        s = {"A": self.series(100, 110, 120), "N": self.series(10, 20, start=1)}
        dates = replay.grid_dates(s, DATES[0], DATES[2], "day")
        tickers, frames = replay.build_frames(["A", "N"], s, dates)
        assert frames[0][1] is None and frames[1][1] == 0.0 and frames[2][1] == 100.0

    def test_step_switches_to_week_over_260_frames(self):
        days = weekdays(date(2024, 1, 1), 400)
        s = {"A": [{"date": d, "close": 100 + i} for i, d in enumerate(days)]}
        step, dates = replay.effective_step(s, days[0], days[-1], "day")
        assert step == "week" and len(dates) <= replay.MAX_FRAMES
        step, dates = replay.effective_step(s, days[0], days[100], "day")
        assert step == "day" and len(dates) == 101
        step, dates = replay.effective_step(s, days[0], days[100], "week")
        assert step == "week" and len(dates) < 30

    def test_even_thinning_when_weeks_exceed_limit(self):
        days = weekdays(date(2015, 1, 1), 2500)
        s = {"A": [{"date": d, "close": 1.0} for d in days]}
        step, dates = replay.effective_step(s, days[0], days[-1], "day")
        assert step == "week" and len(dates) == replay.MAX_FRAMES and dates[-1] >= days[-6]

    def test_candidate_moves_thresholds_and_suspicious_drop(self):
        s = {"BIG": self.series(100, 107.5), "OTH": self.series(100, 108), "OTH2": self.series(100, 113),
             "SPIN": self.series(100, 10)}
        moves = replay.candidate_moves(s, DATES[0], DATES[1], {"BIG"})
        assert {m[1] for m in moves} == {"BIG", "OTH2"}   # 7.5% у крупной — событие, 8% у прочей — нет, -90% — мусор данных

    def test_pick_events_limits_per_frame_and_numbers_frames(self):
        moves = [(DATES[1], t, p) for t, p in (("A", 8), ("B", -20), ("C", 9), ("D", 30))] + [(DATES[2], "E", 8)]
        ev = replay.pick_events(moves, DATES[:3])
        assert [e["ticker"] for e in ev if e["date"] == DATES[1]] == ["D", "B", "C"]
        assert next(e for e in ev if e["ticker"] == "E")["frame"] == 2

    def test_weekly_frame_gets_all_week_events_up_to_three(self):
        dates = [DATES[0], DATES[5]]
        ev = replay.pick_events([(DATES[3], "A", 9), (DATES[4], "B", 10)], dates)
        assert [e["frame"] for e in ev] == [1, 1]

    def test_reasons_priority(self):
        s = {t: [{"date": DATES[0], "close": 1}, {"date": DATES[1], "close": 2}] for t in "ABCD"}
        evs = [{"date": DATES[1], "ticker": t, "pct": 9.0} for t in "ABCD"]
        out = replay.attach_reasons(
            evs, s, {"A": {DATES[0]}, "B": set()}, {"B": DATES[1]},
            lambda t: [{"title": "Big news", "published": DATES[1] + "T10:00:00Z"}] if t in "BC" else [])
        assert [(e["kind"], e["title"]) for e in out] == [
            ("earnings", "Earnings"), ("dividend", "Ex-dividend"), ("news", "Big news"), ("move", "")]

    def test_presets_only_when_covered(self):
        ids = lambda p: [x["id"] for x in p]  # noqa: E731
        short = replay.build_presets("2025-09-16", "2026-12-09")
        assert ids(short) == ["lastweek", "lastmonth", "ytd", "lastyear"]
        full = replay.build_presets("2015-01-02", "2026-12-09")
        assert ids(full)[:3] == ["covid2020", "rates2022", "ai2023"]
        assert next(p for p in full if p["id"] == "covid2020") == {"id": "covid2020", "from": "2020-02-19", "to": "2020-08-18"}
        assert replay.build_presets(None, "2026-12-09") == []


class TestReplayEndpoint:
    def test_contract_and_events(self, v12, client):
        r = client.get(f"/api/v1/replay?index=sp500&from={DATES[0]}&to={DATES[-1]}&step=day")
        assert r.status_code == 200
        b = r.json()
        assert {"index", "dates", "tickers", "frames", "sectors", "events"} <= set(b)
        assert b["index"] == "sp500" and b["step"] == "day" and len(b["dates"]) == len(DATES)
        assert b["tickers"] == ["AAPL", "MSFT", "TSLA", "SMALL"]           # по убыванию капитализации
        assert len(b["frames"]) == len(DATES) and all(len(f) == 4 for f in b["frames"])
        assert b["frames"][0] == [0.0, 0.0, 0.0, 0.0]
        assert b["sectors"]["AAPL"] == "Information Technology"
        kinds = {(e["ticker"], e["kind"]) for e in b["events"]}
        assert ("TSLA", "move") in kinds and ("SMALL", "move") in kinds   # обе в топ-100 индекса из четырёх бумаг
        for e in b["events"]:
            assert set(e) == {"date", "ticker", "pct", "kind", "frame", "title"}
            assert b["dates"][e["frame"]] >= e["date"]

    def test_event_reasons_from_calendar_and_news(self, v12, client):
        conn = sqlite3.connect(server.FUNDAMENTALS_DB_PATH)
        fetch_fundamentals.init_db(conn)
        conn.execute("INSERT INTO fundamentals (symbol, earnings_date, updated_at) VALUES ('TSLA', ?, 0)", (DATES[30],))
        conn.commit()
        conn.close()
        news.cache_put(server.NEWS_DB_PATH, "y:SMALL", [news.make_item("SMALL wins approval", "P", "http://x", DATES[31] + "T14:00:00Z", ["SMALL"], "en")])
        b = client.get(f"/api/v1/replay?from={DATES[0]}&to={DATES[-1]}").json()
        by = {e["ticker"]: e for e in b["events"]}
        assert by["TSLA"]["kind"] == "earnings"
        assert by["SMALL"]["kind"] == "news" and by["SMALL"]["title"] == "SMALL wins approval"

    def test_weekly_when_range_long(self, v12, client):
        for t in list(server.history_cache):
            server.history_cache[t] = [{"date": d, "close": 100.0 + i % 7} for i, d in enumerate(weekdays(date(2024, 10, 1), 550))]
        b = client.get("/api/v1/replay?from=2024-01-01&to=2026-12-09&step=day").json()
        assert b["step"] == "week" and len(b["dates"]) <= 260

    def test_older_than_daily_history_uses_long_db(self, v12, client):
        conn = sqlite3.connect(server.LONG_DB_PATH)
        conn.execute("CREATE TABLE weekly_closes (ticker TEXT, date TEXT, close REAL, PRIMARY KEY (ticker, date))")
        for i, d in enumerate(("2026-08-07", "2026-08-14", "2026-08-21", "2026-08-28")):
            conn.execute("INSERT INTO weekly_closes VALUES ('AAPL', ?, ?)", (d, 100 + i * 10))
        conn.commit()
        conn.close()
        b = client.get(f"/api/v1/replay?from=2026-08-01&to={DATES[10]}").json()
        assert b["step"] == "week" and b["dates"][0] == "2026-08-07"
        assert b["frames"][-1][b["tickers"].index("AAPL")] is not None
        assert client.get("/api/v1/replay/presets").json()[0]["id"] != "covid2020"

    def test_validation(self, v12, client):
        assert client.get("/api/v1/replay?index=nope").status_code == 404
        assert client.get("/api/v1/replay?from=bad&to=2026-12-01").status_code == 400
        assert client.get("/api/v1/replay?from=2026-12-01&to=2026-11-01").status_code == 400
        assert client.get("/api/v1/replay?step=hour").status_code == 400
        assert client.get("/api/v1/replay?from=2010-01-01&to=2010-02-01").status_code == 400  # данных нет

    def test_cached(self, v12, client, monkeypatch):
        url = f"/api/v1/replay?from={DATES[0]}&to={DATES[-1]}"
        first = client.get(url).json()
        monkeypatch.setattr(server, "build_replay", lambda *a: (_ for _ in ()).throw(AssertionError("не кэшировано")))
        assert client.get(url).json() == first

    def test_presets_endpoint(self, v12, client):
        p = client.get("/api/v1/replay/presets").json()
        assert [x["id"] for x in p] == ["lastweek", "lastmonth"]   # история в фикстуре начинается 2026-10-01
        assert all(set(x) == {"id", "from", "to"} and x["to"] == DATES[-1] for x in p)


# ------------------------------------------------------------------ события

class TestEvents:
    def test_extremes(self):
        s = [{"date": f"d{i:03d}", "close": 100.0 + (i % 3)} for i in range(200)]
        s.append({"date": "d200", "close": 150.0})
        s.append({"date": "d201", "close": 10.0})
        ex = events.extremes(s, "d190")
        assert ex["high52"][0] == "d200" and ex["low52"][0] == "d201"
        assert events.extremes(s[:50], "d000") == {"high52": None, "low52": None}   # мало истории

    def test_range52_excludes_today(self):
        s = [{"date": f"2026-01-{i:02d}", "close": float(i)} for i in range(1, 29)] * 1
        long = [{"date": f"d{i:03d}", "close": 10.0} for i in range(200)] + [{"date": "z", "close": 99.0}]
        assert events.range52(long, "z") == (10.0, 10.0)
        assert events.range52(s, "2026-02-01") is None

    def test_build_events_window_and_kinds(self):
        today = date(2026, 12, 10)
        fund = {"AAPL": {"earnings_date": "2026-12-15", "ex_dividend_date": "2026-12-11", "dividend_date": "2027-03-01",
                         "dividend_rate": 1.04},
                "MSFT": {"earnings_date": "2026-12-01"}}
        out = events.build_events(["AAPL", "MSFT"], 14, today, fund, lambda t: None,
                                  {"MSFT": {"date": "2026-12-08", "usd": 1_200_000, "buyers": 2}})
        assert [(e["ticker"], e["date"], e["kind"]) for e in out] == [
            ("MSFT", "2026-12-08", "insider_buy"), ("AAPL", "2026-12-11", "ex_dividend"), ("AAPL", "2026-12-15", "earnings")]
        assert out[1]["detail"] == "annual dividend 1.04" and out[2]["detail"] == ""

    def test_endpoint(self, v12, client):
        conn = sqlite3.connect(server.FUNDAMENTALS_DB_PATH)
        fetch_fundamentals.init_db(conn)
        d = (server.today_et() + timedelta(days=3)).isoformat()
        conn.execute("INSERT INTO fundamentals (symbol, earnings_date, updated_at) VALUES ('AAPL', ?, 0)", (d,))
        conn.commit()
        conn.close()
        seed_insiders(server.SMARTMONEY_DB_PATH, today=server.today_et())
        r = client.get("/api/v1/events?tickers=aapl,msft&days=14").json()
        assert {"ticker": "AAPL", "date": d, "kind": "earnings", "detail": ""} in r
        assert any(e["ticker"] == "AAPL" and e["kind"] == "insider_buy" for e in r)
        assert all(set(e) == {"ticker", "date", "kind", "detail"} for e in r)
        assert client.get("/api/v1/events").json() == []
        assert client.get("/api/v1/events?tickers=AAPL&days=0").status_code == 400
        assert client.get("/api/v1/events?tickers=AAPL&days=91").status_code == 400


# ------------------------------------------------------------------ снимок

class TestSnapshot:
    def test_snapshot_wraps_hierarchy_and_changes(self, v12, client):
        b = client.get("/api/v1/snapshot?index=sp500").json()
        assert set(b) == {"index", "name", "as_of", "live", "currency", "hierarchy", "changes"}
        assert b["index"] == "sp500" and b["as_of"] == DATES[-1] and b["live"] is True
        assert b["hierarchy"] == client.get("/api/v1/market-hierarchy").json()
        assert set(b["changes"]) == {"AAPL", "TSLA", "SMALL", "MSFT"}
        assert b["changes"]["AAPL"] == round(server.compute_return(server.history_cache["AAPL"], 1), 2)

    def test_live_price_wins_during_session(self, v12, client):
        server.price_cache["AAPL"] = {"price": 1, "change_percent": 2.5}
        assert client.get("/api/v1/snapshot").json()["changes"]["AAPL"] == 2.5

    def test_unknown_index(self, v12, client):
        assert client.get("/api/v1/snapshot?index=nope").status_code == 404


# ------------------------------------------------------------------ push: новые правила

def utc(y, m, d, h=0, mi=0):
    return datetime(y, m, d, h, mi, tzinfo=timezone.utc)


class Ctx:
    def __init__(self, fund=None, r52=None, insider=None):
        self.f, self.r, self.i = fund or {}, r52 or {}, insider or {}

    def fundamentals(self, t):
        return self.f.get(t)

    def range52(self, t):
        return self.r.get(t)

    def insider_buy(self, t):
        return self.i.get(t)

    def quote(self, t):
        return None

    def index(self, i, only=None):
        return None

    def news(self, t):
        return []


NOW = utc(2026, 12, 9, 15, 0)   # среда, 10:00 NY, 15:00 UTC


class TestPushRules:
    def test_clean_rules(self):
        ok = push.clean_rules([{"id": "e", "type": "earnings", "tickers": ["aapl", "MSFT", "aapl"]},
                               {"id": "h", "type": "high52", "ticker": "nvda"}])
        assert ok[0]["tickers"] == ["AAPL", "MSFT"] and ok[1]["tickers"] == ["NVDA"] and "ticker" not in ok[1]
        for bad in ([{"id": "x", "type": "earnings"}], [{"id": "x", "type": "insider_buy", "tickers": []}],
                    [{"id": "x", "type": "low52", "tickers": "AAPL"}],
                    [{"id": "x", "type": "ex_dividend", "tickers": ["T%d" % i for i in range(101)]}]):
            with pytest.raises(ValueError):
                push.clean_rules(bad)

    def test_earnings_day_before_only(self):
        r = push.clean_rules([{"id": "e", "type": "earnings", "tickers": ["AAPL", "MSFT"]}])[0]
        ctx = Ctx(fund={"AAPL": {"earnings_date": "2026-12-10"}, "MSFT": {"earnings_date": "2026-12-12"}})
        ev = push.evaluate_rule(r, ctx, NOW, "UTC")
        assert [(e["template"], e["params"]["ticker"], e["params"]["date"]) for e in ev] == [("earnings", "AAPL", "2026-12-10")]
        assert ev[0]["key"] == "e:earnings:AAPL:2026-12-10"
        assert push.evaluate_rule(r, ctx, utc(2026, 12, 9, 4), "UTC") == []     # ночью по времени устройства не шлём

    def test_ex_dividend(self):
        r = push.clean_rules([{"id": "d", "type": "ex_dividend", "tickers": ["KO"]}])[0]
        ev = push.evaluate_rule(r, Ctx(fund={"KO": {"ex_dividend_date": "2026-12-10"}}), NOW, "UTC")
        assert len(ev) == 1 and ev[0]["template"] == "ex_dividend"

    def test_high_low(self):
        h = push.clean_rules([{"id": "h", "type": "high52", "tickers": ["A", "B"]}])[0]
        lo = push.clean_rules([{"id": "l", "type": "low52", "tickers": ["A"]}])[0]
        ctx = Ctx(r52={"A": {"price": 101, "change_percent": 3.0, "high": 100, "low": 50},
                       "B": {"price": 99, "change_percent": 1.0, "high": 100, "low": 50}})
        assert [e["params"]["ticker"] for e in push.evaluate_rule(h, ctx, NOW)] == ["A"]
        assert push.evaluate_rule(lo, ctx, NOW) == []
        ctx.r["A"]["price"] = 49
        assert push.evaluate_rule(lo, ctx, NOW)[0]["template"] == "low52"

    def test_insider_buy(self):
        r = push.clean_rules([{"id": "i", "type": "insider_buy", "tickers": ["AAPL"]}])[0]
        ev = push.evaluate_rule(r, Ctx(insider={"AAPL": {"date": "2026-12-08", "usd": 1_250_000, "buyers": 2}}), NOW)
        assert ev[0]["params"]["amount"] == "$1.2M" and ev[0]["key"] == "i:insider_buy:AAPL:2026-12-08"

    def test_collect_events_gated_and_deduped(self, tmp_path):
        db = str(tmp_path / "p.db")
        push.register_device(db, "ab" * 16, tz="UTC")
        push.set_rules(db, "ab" * 16, [{"id": "e", "type": "earnings", "tickers": ["AAPL"]}])
        ctx = Ctx(fund={"AAPL": {"earnings_date": "2026-12-10"}})
        assert push.collect_events(db, ctx, NOW, include_news=False) == []      # медленные правила — раз в 5 циклов
        evs = push.collect_events(db, ctx, NOW)
        assert len(evs) == 1
        push.mark_fired(db, "ab" * 16, evs[0][1]["key"])
        assert push.collect_events(db, ctx, NOW) == []

    def test_payload_text_localized(self):
        ev = push.evaluate_rule({"id": "e", "type": "earnings", "tickers": ["AAPL"]},
                                Ctx(fund={"AAPL": {"earnings_date": "2026-12-10"}}), NOW)[0]
        es = push.build_alert_payload(ev, "es")["aps"]["alert"]
        assert es["title"] == "AAPL: resultados mañana" and "2026-12-10" in es["body"]


def test_new_push_templates_exist_in_every_language():
    new = ("earnings", "ex_dividend", "high52", "low52", "insider_buy")
    assert len(push_i18n.LANGS) == 41
    for lang in push_i18n.LANGS:
        for key in new:
            t, b = push_i18n.render(lang, key, ticker="AAPL", date="2026-12-10", amount="$1.2M", price="201", chg="+1.00%")
            assert t and b and "{" not in t + b, (lang, key)
        assert push_i18n.T[lang]["earnings"] != push_i18n.T["en"]["earnings"] or lang == "en"
