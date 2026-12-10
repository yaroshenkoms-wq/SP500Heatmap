"""Выключатели источников и сборка history.db на сервере по расписанию."""
from datetime import datetime
from zoneinfo import ZoneInfo

import pytest

import crypto_live
import fetch_world
import server
import sources

UTC = ZoneInfo("UTC")


def ts(s):
    return datetime.fromisoformat(s).replace(tzinfo=UTC).timestamp()


class TestSwitches:
    def test_disabled_raises(self, monkeypatch):
        monkeypatch.setenv("DISABLED_SOURCES", "Yahoo, coinlore")
        assert not sources.enabled("yahoo") and not sources.enabled("coinlore") and sources.enabled("finnhub")
        with pytest.raises(sources.SourceDisabled):
            fetch_world.default_download(["AAPL"])
        with pytest.raises(sources.SourceDisabled):
            crypto_live._get("https://api.coinlore.net/api/tickers/")

    def test_alternative_separate(self, monkeypatch):
        monkeypatch.setenv("DISABLED_SOURCES", "alternative")
        with pytest.raises(sources.SourceDisabled):
            crypto_live._get("https://api.alternative.me/fng/?limit=2")

    def test_empty_means_all_on(self, monkeypatch):
        monkeypatch.delenv("DISABLED_SOURCES", raising=False)
        assert all(sources.enabled(n) for n in sources.NAMES)

    def test_local_history_respects_switch(self, monkeypatch):
        monkeypatch.setenv("DISABLED_SOURCES", "yahoo")
        with pytest.raises(sources.SourceDisabled):
            server.run_local_history()


class TestHistorySlots:
    def test_no_file_or_old_file(self):
        now = datetime(2026, 12, 10, 12, 0, tzinfo=UTC)  # четверг
        assert server.history_slot_due(now, None)
        assert server.history_slot_due(now, ts("2026-12-05T12:00:00"))

    def test_evening_slot_weekday(self):
        now = datetime(2026, 12, 10, 22, 5, tzinfo=UTC)  # чт 22:05
        assert server.history_slot_due(now, ts("2026-12-10T10:30:00"))
        assert not server.history_slot_due(now, ts("2026-12-10T22:01:00"))

    def test_morning_slot_and_quiet_hours(self):
        assert server.history_slot_due(datetime(2026, 12, 11, 10, 1, tzinfo=UTC), ts("2026-12-10T22:30:00"))
        assert not server.history_slot_due(datetime(2026, 12, 11, 9, 0, tzinfo=UTC), ts("2026-12-10T22:30:00"))

    def test_weekend(self):
        # воскресенье: слотов нет; суббота: только утренний
        assert not server.history_slot_due(datetime(2026, 12, 13, 23, 0, tzinfo=UTC), ts("2026-12-12T10:30:00"))
        assert not server.history_slot_due(datetime(2026, 12, 12, 23, 0, tzinfo=UTC), ts("2026-12-12T10:30:00"))
