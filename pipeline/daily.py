"""Build a trading day's Story card(s) from the trade log and check them before anything is posted.

usage: python3 pipeline/daily.py --data trades.csv --out OUTDIR [--day YYYY-MM-DD]
                                 [--after-close] [--posted-dir DIR] [--sync-file sync.txt]

Without --day it takes the trading day in progress in New York (after 18:00 ET that is tomorrow's).
--after-close  (the scheduled run) the day that closed at 17:00 ET today; before 17:05 ET it stops.
--posted-dir   stop if DIR/<day>-1.jpg exists (that day was already posted).
--sync-file    the server's heartbeat; on a scheduled run, older than 100 minutes means the export stopped.
exit 0  cards written (OUTDIR/card-1.jpg, ...), what to post in OUTDIR/post.json
exit 3  no closed trades that trading day: nothing to post
exit 4  too early (before 17:05 ET): nothing to post
exit 5  already posted
exit 2  a check failed: post nothing (reasons in OUTDIR/post.json and on stderr)
exit 6  the server's export looks stopped: post nothing
exit 7  the day has a trade with no exit in the log (closed outside the bot, or still open): post nothing
"""
import argparse
import datetime as dt
import json
import pathlib
import sys
from decimal import Decimal, ROUND_HALF_UP
from zoneinfo import ZoneInfo

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import trades as T  # noqa: E402
from render import render  # noqa: E402

ET = ZoneInfo('America/New_York')
WEEK1_MONDAY = dt.date(2026, 11, 9)          # the series' week 1 (week 3 was 23-27 Nov)
MAIN_ROWS, MORE_ROWS = 12, 16                 # rows on the first card, and on each card after it
SAFE = {'top': 236, 'bottom': 1530, 'left': 60, 'right': 1030}   # Story UI stays clear of these
DISCLAIMER = ('Not financial advice. Futures trading is risky and most traders lose money. '
              'Results are from a prop-firm evaluation account.')
MINUS = '−'


def money(d: Decimal) -> str:
    d = d.quantize(Decimal('0.01'), rounding=ROUND_HALF_UP)
    sign = '+' if d > 0 else (MINUS if d < 0 else '')
    return f'{sign}${abs(d):,.2f}'


def r_text(r) -> str:
    if r is None:
        return '–'
    r = r.quantize(Decimal('0.01'), rounding=ROUND_HALF_UP)
    sign = '+' if r > 0 else (MINUS if r < 0 else '')
    return f'{sign}{abs(r):.2f}R'


def sgn(d: Decimal) -> int:
    return 1 if d > 0 else (-1 if d < 0 else 0)


def week_number(day: dt.date) -> int:
    monday = day - dt.timedelta(days=day.weekday())
    return (monday - WEEK1_MONDAY).days // 7 + 1


def build(all_trades, day: dt.date, attempt=None, since=None):
    """With `since` (an eval attempt's start), only that attempt's trades count, and the running total is the
    attempt's so far instead of the week's."""
    pool = [t for t in all_trades if since is None or (t.entry_et or t.exit_et) >= since]
    today = [t for t in pool if t.day == day]
    if not today:
        return None
    wk = week_number(day)
    if since is not None:
        before = sum((t.pnl for t in pool if t.day < day), Decimal('0'))
        run_label = f'Attempt {attempt}'
    else:
        monday = day - dt.timedelta(days=day.weekday())
        before = sum((t.pnl for t in pool if monday <= t.day < day), Decimal('0'))
        run_label = f'Week {wk}'
    total = sum((t.pnl for t in today), Decimal('0'))
    week = before + total
    label = [f'Week {wk}', f'{day:%a} {day.day} {day:%b}']
    rows = [{'n': t.n, 'market': t.market, 'side': t.side, 'score': t.score,
             'r_text': r_text(t.r), 'pnl_text': money(t.pnl), 'sign': sgn(t.pnl)} for t in today]
    chunks = [rows[:MAIN_ROWS]] + [rows[i:i + MORE_ROWS] for i in range(MAIN_ROWS, len(rows), MORE_ROWS)]
    totals = {'day_text': money(total), 'day_sign': sgn(total), 'count': len(today),
              'won': sum(t.pnl > 0 for t in today), 'lost': sum(t.pnl < 0 for t in today),
              'even': sum(t.pnl == 0 for t in today), 'week_label': run_label,
              'week_text': money(week), 'week_sign': sgn(week)}
    pages = [{'mode': 'main' if i == 0 else 'more', 'label': label, 'page': i + 1, 'pages': len(chunks),
              'trades': c, 'totals': totals} for i, c in enumerate(chunks)]
    summary = (f'{day:%a} {day.day} {day:%b}: {len(today)} trade{"s" if len(today) != 1 else ""}, '
               f'{money(total)} before fees ({run_label.lower()} so far {money(week)}). '
               + (f'Trade #{today[0].n}.' if len(today) == 1 else f'Trades #{today[0].n}–#{today[-1].n}.'))
    return pages, summary, today


def check(pages, results):
    bad = []
    for page, res in zip(pages, results):
        tag = f'card {page["page"]}'
        if not res['fonts_ok']:
            bad.append(f'{tag}: fonts did not load')
        d = res['drawn']
        if d['disc'].strip() != DISCLAIMER:
            bad.append(f'{tag}: disclaimer text differs')
        want = [(f'#{r["n"]}', r['pnl_text'], r['r_text']) for r in page['trades']]
        got = [(x['n'], x['p'], x['r']) for x in d['rows']]
        if want != got:
            bad.append(f'{tag}: rows drawn {got} != {want}')
        if page['mode'] == 'main':
            if d['tot'] != page['totals']['day_text']:
                bad.append(f'{tag}: day total drawn {d["tot"]!r} != {page["totals"]["day_text"]!r}')
            if d['week'] != page['totals']['week_text']:
                bad.append(f'{tag}: week total drawn {d["week"]!r} != {page["totals"]["week_text"]!r}')
        named = {b['name']: b for b in res['boxes']}
        if 'bunny' in named:
            bun = named['bunny']
            for k in ('tot', 'when', 'totk'):
                t = named.get(k)
                if t and t['x1'] > bun['x0'] + 40 and t['y1'] > bun['y0'] + 30 and t['y0'] < bun['y1']:
                    bad.append(f'{tag}: "{t["text"]}" runs into the bunny')
        for b in res['boxes']:
            if b['name'] == 'bunny':
                continue
            if b['y0'] < SAFE['top'] or b['y1'] > SAFE['bottom'] or b['x0'] < SAFE['left'] or b['x1'] > SAFE['right']:
                bad.append(f'{tag}: "{b["text"]}" outside the safe area '
                           f'({b["x0"]:.0f},{b["y0"]:.0f})-({b["x1"]:.0f},{b["y1"]:.0f})')
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--data', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--day')
    ap.add_argument('--after-close', action='store_true')
    ap.add_argument('--posted-dir')
    ap.add_argument('--sync-file')
    ap.add_argument('--extra', help='corrections file (rows the bot never logged); ignored if missing')
    ap.add_argument('--scalp', help="the second bot's trade log; default: scalp_trades.csv next to --data, if there")
    ap.add_argument('--config', help='story.json: {"attempt": N, "since": "YYYY-MM-DD HH:MM:SS" (ET)}; '
                                     'only that attempt counts. Ignored if missing')
    a = ap.parse_args()
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    now = dt.datetime.now(ET)
    if a.day:
        day = dt.date.fromisoformat(a.day)
    elif a.after_close:
        if (now.hour, now.minute) < (17, 5):
            print(f'{now:%H:%M} ET: before the close, nothing to post yet')
            return 4
        day = now.date()        # the trading day that closed at 17:00 ET today, even if this run starts late
    else:
        day = T.trading_day(now.replace(tzinfo=None))
    if a.posted_dir and (pathlib.Path(a.posted_dir) / f'{day.isoformat()}-1.jpg').exists():
        print(f'{day}: already posted')
        return 5
    if a.sync_file and not a.day:
        try:
            beat = dt.datetime.fromisoformat(pathlib.Path(a.sync_file).read_text().strip().replace('Z', '+00:00'))
            age = (dt.datetime.now(dt.timezone.utc) - beat).total_seconds() / 60
        except (OSError, ValueError):
            age = None
        if age is None or age > 100:
            print('the server has not synced the trade log for '
                  + ('a while' if age is None else f'{age:.0f} minutes') + '; nothing posted', file=sys.stderr)
            return 6
    unexited = []
    extra = a.extra if a.extra and pathlib.Path(a.extra).exists() else None
    scalp = pathlib.Path(a.scalp) if a.scalp else pathlib.Path(a.data).with_name('scalp_trades.csv')
    all_trades = T.load(a.data, unexited, extra, str(scalp) if scalp.exists() else None)
    attempt = since = None
    if a.config and pathlib.Path(a.config).exists():
        cfg = json.loads(pathlib.Path(a.config).read_text())
        attempt = cfg.get('attempt')
        since = dt.datetime.strptime(cfg['since'], '%Y-%m-%d %H:%M:%S') if cfg.get('since') else None
    loose = sorted((m, t) for d, m, t in unexited if d == day and (since is None or t >= since))
    if loose:
        # a trade without a recorded exit (closed outside the bot, or still open): the day's numbers would be
        # incomplete, and a Story must never leave out a loss
        why = ', '.join(f'{m} entered {t:%H:%M} ET' for m, t in loose)
        (out / 'post.json').write_text(json.dumps({'day': day.isoformat(), 'post': False,
                                                   'why': f'trades with no exit in the log: {why}'}))
        print(f'{day}: not posting, the log has trades with no exit ({why}). Their results are needed first.',
              file=sys.stderr)
        return 7
    built = build(all_trades, day, attempt, since)
    if built is None:
        (out / 'post.json').write_text(json.dumps({'day': day.isoformat(), 'post': False, 'why': 'no closed trades'}))
        print(f'{day}: no closed trades, nothing to post')
        return 3
    pages, summary, today = built
    results = render(pages, out)
    bad = check(pages, results)
    post = {'day': day.isoformat(), 'post': not bad, 'cards': [r['path'] for r in results],
            'summary': summary, 'problems': bad}
    (out / 'post.json').write_text(json.dumps(post, ensure_ascii=False, indent=1))
    print(summary)
    if bad:
        print('CHECK FAILED, do not post:\n  ' + '\n  '.join(bad), file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
