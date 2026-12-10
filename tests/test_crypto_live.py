"""Живая крипта (CoinLore) и индекс страха и жадности (alternative.me) — без сети."""
import json

import pytest
from fastapi.testclient import TestClient

import crypto_live
import fetch_assets
import server
from test_extras import env, mk  # noqa: F401  (фикстура env)

CL = [
    {"id": "90", "symbol": "BTC", "name": "Bitcoin", "nameid": "bitcoin", "price_usd": "47000", "market_cap_usd": "940000000000",
     "percent_change_24h": "-5", "percent_change_7d": "-16"},
    {"id": "80", "symbol": "ETH", "name": "Ethereum", "nameid": "ethereum", "price_usd": "1460", "market_cap_usd": "179000000000",
     "percent_change_24h": "-1.6", "percent_change_7d": "-8"},
    {"id": "518", "symbol": "USDT", "name": "Tether", "nameid": "tether", "price_usd": "1.00", "market_cap_usd": "174000000000",
     "percent_change_24h": "0.37", "percent_change_7d": "0.44"},
    {"id": "999", "symbol": "DHN", "name": "Dohrnii", "nameid": "dohrnii", "price_usd": "533", "market_cap_usd": "9000000000",
     "percent_change_24h": "-0.6", "percent_change_7d": "0.5"},
    {"id": "33536", "symbol": "MATIC", "name": "Polygon", "nameid": "matic-network", "price_usd": "0.37", "market_cap_usd": "820000000",
     "percent_change_24h": "0.00", "percent_change_7d": "0.00"},
    {"id": "48563", "symbol": "UNI", "name": "Uniswap", "nameid": "uniswap", "price_usd": "3.8", "market_cap_usd": "2400000000",
     "percent_change_24h": "-0.9", "percent_change_7d": "-15"},
    {"id": "7", "symbol": "UNI", "name": "Uni scam", "nameid": "uni-scam", "price_usd": "0.001", "market_cap_usd": "1000",
     "percent_change_24h": "1", "percent_change_7d": "1"},
]


class TestMapping:
    def test_to_markets_and_rows(self):
        rows = fetch_assets.build_crypto_rows(crypto_live.to_markets(CL), top_n=50)
        syms = [r["Symbol"] for r in rows]
        assert "USDT-USD" not in syms and "DHN-USD" not in syms and "MATIC-USD" not in syms
        assert syms[:2] == ["BTC-USD", "ETH-USD"]
        assert "UNI7083-USD" in syms  # символ -> тикер Yahoo
        by = {r["Symbol"]: r for r in rows}
        assert by["BTC-USD"]["SourceId"] == "90" and by["BTC-USD"]["Sector"] == "Layer 1"

    def test_csv_keeps_source_id(self, tmp_path):
        p = tmp_path / "c.csv"
        fetch_assets.write_csv(p, fetch_assets.build_crypto_rows(crypto_live.to_markets(CL)), fetch_assets.CRYPTO_COLUMNS)
        assert "SourceId" in p.read_text().splitlines()[0]

    def test_match_by_id_then_symbol(self):
        rows = [{"ticker": "BTC-USD", "source_id": "90"}, {"ticker": "UNI7083-USD"}, {"ticker": "ETH-USD", "source_id": "nope"}]
        m = crypto_live.match(rows, CL)
        assert m["BTC-USD"]["id"] == "90"
        assert m["UNI7083-USD"]["id"] == "48563"  # крупнейшая из одноимённых
        assert "ETH-USD" not in m  # id указан, но не найден — по символу не угадываем


class TestApplyLive:
    def test_replace_today_append_new_day_skip_jump(self):
        cache = {"A": [{"date": "2026-12-09", "close": 100.0}, {"date": "2026-12-10", "close": 101.0}],
                 "B": [{"date": "2026-12-09", "close": 10.0}],
                 "C": [{"date": "2026-12-09", "close": 10.0}]}
        old_a = cache["A"]
        n = crypto_live.apply_live(cache, {"A": 103.0, "B": 11.0, "C": 50.0, "Z": 1.0}, today="2026-12-10")
        assert n == 2
        assert cache["A"][-1] == {"date": "2026-12-10", "close": 103.0} and len(cache["A"]) == 2
        assert old_a[-1]["close"] == 101.0  # старый список не тронут
        assert cache["B"][-1] == {"date": "2026-12-10", "close": 11.0}
        assert cache["C"][-1]["close"] == 10.0  # скачок x5 — чужая монета


class TestServer:
    def test_live_pass_updates_series_caps_and_performance(self, env, monkeypatch):  # noqa: F811
        (env / "indices" / "crypto50.csv").write_text(
            "Symbol,Security,Sector,Subsector,MarketCap,Currency,SourceId\nBTC-USD,Bitcoin,Layer 1,Layer 1,1200000000000,USD,90\n")
        server._index_rows_cache.clear()
        last = server.world_history_cache["BTC-USD"][-1]["close"]
        price = last * 1.1

        def getter(url):
            assert "id=90" in url
            return [dict(CL[0], price_usd=str(price), market_cap_usd="1300000000000")]
        monkeypatch.setattr(crypto_live.time, "sleep", lambda s: None)
        assert server.crypto_live_pass(getter) == 1
        assert server.world_history_cache["BTC-USD"][-1]["close"] == pytest.approx(price)
        hier = server.build_world_hierarchy(server.find_index("crypto50"))
        assert hier[0]["subsectors"][0]["companies"][0]["marketCap"] == 1.3e12
        server.crypto_live_caps.clear()

    def test_fear_greed_endpoint(self, env, monkeypatch):  # noqa: F811
        payload = {"data": [{"value": "34", "value_classification": "Fear", "timestamp": "1796860800"},
                            {"value": "40", "value_classification": "Fear", "timestamp": "1796774400"}]}
        monkeypatch.setattr(crypto_live, "_get", lambda url, timeout=20: payload)
        server._fng_cache.update(at=0.0, data=None)
        r = TestClient(server.app).get("/api/v1/crypto/feargreed")
        assert r.status_code == 200
        assert r.json() == {"value": 34, "classification": "Fear", "previous": 40, "updated": 1796860800,
                            "source": "alternative.me"}
        server._fng_cache.update(at=0.0, data=None)

    def test_fear_greed_unavailable(self, env, monkeypatch):  # noqa: F811
        def boom(url, timeout=20):
            raise OSError("down")
        monkeypatch.setattr(crypto_live, "_get", boom)
        server._fng_cache.update(at=0.0, data=None)
        assert TestClient(server.app).get("/api/v1/crypto/feargreed").status_code == 503
