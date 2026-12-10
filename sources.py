"""
Выключатели источников данных (10.12.2026): любой источник можно выключить за минуту,
источник должен убираться за минуту, без правки кода).

  DISABLED_SOURCES=yahoo,finnhub   — в /opt/sp500/sp500.env, затем systemctl restart sp500-api.

Имена: yahoo (yfinance: закрытия, длинные ряды, фундаментал, отчётность, свечи, новости, ETF),
finnhub (живые цены США), coinlore (крипта), alternative (индекс страха и жадности).
Выключенный источник бросает SourceDisabled — вызывающий код уже ловит ошибки и отдаёт кэш
или «нет данных».
"""
import os

NAMES = ("yahoo", "finnhub", "coinlore", "alternative")


class SourceDisabled(RuntimeError):
    pass


def disabled():
    return {s.strip().lower() for s in os.getenv("DISABLED_SOURCES", "").split(",") if s.strip()}


def enabled(name):
    return name not in disabled()


def require(name):
    if not enabled(name):
        raise SourceDisabled(f"источник {name} выключен (DISABLED_SOURCES)")
