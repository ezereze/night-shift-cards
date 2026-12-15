"""The bot's trade log, as server/export.ps1 sends it, turned into closed trades numbered in the order they closed.

Pairing follows the bot's own day recap: each exit goes with the last entry on the same market and account,
the exit row carries the whole trade's P&L (partials included), and a trade belongs to the trading day that
starts at 18:00 ET the evening before. Money is kept in Decimal so totals come out to the cent.
"""
import csv
import datetime as dt
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from typing import Optional


@dataclass
class Trade:
    n: int
    day: dt.date
    entry_et: Optional[dt.datetime]
    exit_et: dt.datetime
    market: str
    side: str
    contracts: Optional[int]
    risk: Optional[Decimal]
    pnl: Decimal
    score: Optional[int]
    best_r: Optional[Decimal]
    acct: str

    @property
    def r(self) -> Optional[Decimal]:
        return self.pnl / self.risk if self.risk else None


def _dec(s) -> Optional[Decimal]:
    s = (s or '').strip()
    if not s:
        return None
    try:
        return Decimal(s)
    except InvalidOperation:
        return None


def _int(s) -> Optional[int]:
    d = _dec(s)
    return int(d) if d is not None and d == d.to_integral_value() else None


def _time(s) -> Optional[dt.datetime]:
    try:
        return dt.datetime.strptime((s or '').strip(), '%Y-%m-%d %H:%M:%S')
    except ValueError:
        return None


def trading_day(t: dt.datetime) -> dt.date:
    return t.date() + dt.timedelta(days=1) if t.hour >= 18 else t.date()


def load(path, unexited=None, extra=None, scalp=None) -> list:
    """Closed trades in closing order. If `unexited` is a list, entries that never got an exit (replaced by a later
    entry on the same market, or still open at the end of the log) are added to it as (trading_day, market, time).
    `extra` is an optional corrections file with the same columns: rows the bot never logged (an exit made outside
    the bot, taken from the broker's fills). It is merged into the log by time.
    `scalp` is the second bot's trade log; its closed trades are merged in and all are numbered together."""
    with open(path, newline='', encoding='utf-8-sig') as fh:
        rows = list(csv.DictReader(fh))
    if extra:
        with open(extra, newline='', encoding='utf-8-sig') as fh:
            rows += [r for r in csv.DictReader(fh) if (r.get('time_et') or '').strip()]
        rows.sort(key=lambda r: (r.get('time_et') or '').strip())      # stable: same-second rows keep their order
    open_trades, out = {}, []

    def note(e):
        t = _time(e.get('time_et'))
        if unexited is not None and t is not None:
            unexited.append((trading_day(t), (e.get('market') or '').strip(), t))

    for r in rows:
        ev = (r.get('event') or '').strip()
        key = ((r.get('market') or '').strip(), (r.get('acct') or '').strip())
        if ev == 'entry':
            if key in open_trades:
                note(open_trades[key])
            open_trades[key] = r
            continue
        if ev != 'exit':
            continue
        t = _time(r.get('time_et'))
        if t is None:
            continue
        e = open_trades.pop(key, None)
        src = e if e is not None else r
        out.append(Trade(
            n=len(out) + 1,
            day=trading_day(t),
            entry_et=_time(e.get('time_et')) if e is not None else None,
            exit_et=t,
            market=key[0],
            side=(src.get('side') or '').strip() or 'long',
            contracts=_int(e.get('contracts')) if e is not None else None,
            risk=_dec(e.get('risk_usd')) if e is not None else None,
            pnl=_dec(r.get('pnl_usd')) or Decimal('0'),
            score=_int(e.get('score')) if e is not None else None,
            best_r=_dec(r.get('best_r')),
            acct=key[1],
        ))
    for e in open_trades.values():
        note(e)
    if scalp:
        out = merge(out, load_scalp(scalp, unexited))
    return out


def load_scalp(path, unexited=None) -> list:
    """The second bot's closed trades (its log has an entry line and an exit line per trade, paired by id).
    Practice-account rows (acct SIM) are left out. It logs no setup score."""
    with open(path, newline='', encoding='utf-8-sig') as fh:
        rows = list(csv.DictReader(fh))
    entries, out = {}, []
    for r in rows:
        if (r.get('acct') or '').strip() == 'SIM':
            continue
        ev = (r.get('event') or '').strip()
        tid = (r.get('id') or '').strip()
        if ev == 'entry':
            entries[tid] = r
            continue
        if ev != 'exit':
            continue
        t = _time(r.get('exit_time')) or _time(r.get('time_et'))
        pnl = _dec(r.get('pnl_usd'))
        if t is None or pnl is None:
            continue
        e = entries.pop(tid, None)
        src = e if e is not None else r
        rm = _dec(r.get('r_multiple'))
        out.append(Trade(
            n=0, day=trading_day(t),
            entry_et=_time(src.get('time_et')) if e is not None else None,
            exit_et=t,
            market=(r.get('market') or '').strip(),
            side=(src.get('side') or '').strip() or 'long',
            contracts=_int(src.get('qty')),
            risk=abs(pnl / rm) if rm else None,
            pnl=pnl, score=None, best_r=None,
            acct=(r.get('acct') or '').strip(),
        ))
    if unexited is not None:
        for e in entries.values():
            t = _time(e.get('time_et'))
            if t is not None:
                unexited.append((trading_day(t), (e.get('market') or '').strip(), t))
    return out


def merge(a, b) -> list:
    """Both bots' trades as one list, numbered in the order they closed."""
    out = sorted(a + b, key=lambda t: t.exit_et)          # stable: same-second trades keep the first log's order
    for i, t in enumerate(out):
        t.n = i + 1
    return out
