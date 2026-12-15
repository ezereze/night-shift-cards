"""Trade chart cards: one 1080x1350 PNG per trade, drawn from the bot's saved 1-minute candles and logged fills.

Usage: python charts.py --data trades.csv --extra corrections.csv --candles candles/ --out charts/ --from 69 --to 125
Draws only prices, times, size, score and the result. Nothing else (the acct column is never drawn).
"""
import argparse, csv, glob, os, sys, datetime as dt
from decimal import Decimal

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import trades as tr
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib import font_manager as fm
from matplotlib.patches import Rectangle

BG, GREEN, RED, GREY, TXT = '#12141C', '#3EE08A', '#FF5A5F', '#8A90A2', '#F2F4F8'
NAMES = {'MNQ': 'Nasdaq', 'MES': 'S&P 500', 'MCL': 'Crude oil', 'MGC': 'Gold', 'SIL': 'Silver'}
PV = {'MNQ': 2, 'MES': 5, 'MCL': 100, 'MGC': 10, 'SIL': 1000}     # dollars per 1.00 of price, per contract
DEC = {'MNQ': 2, 'MES': 2, 'MCL': 2, 'MGC': 1, 'SIL': 3}
FD = '/usr/share/fonts/truetype/google-fonts/'
for f in ('Poppins-Bold', 'Poppins-SemiBold', 'Poppins-Medium', 'Poppins-Regular'):
    if os.path.exists(FD + f + '.ttf'):
        fm.fontManager.addfont(FD + f + '.ttf')
FAM = 'Poppins' if any(x.name == 'Poppins' for x in fm.fontManager.ttflist) else 'DejaVu Sans'
plt.rcParams['font.family'] = FAM


def result_text(p):
    p = Decimal(p)
    if p > 0: return '+$%.2f' % p
    if p < 0: return '−$%.2f' % abs(p)
    return '$0.00'


def read_rows(*paths):
    rows = []
    for p in paths:
        if p:
            with open(p, newline='', encoding='utf-8-sig') as fh:
                rows += [r for r in csv.DictReader(fh) if (r.get('time_et') or '').strip()]
    return rows


def load_bars(cdir, market, date):
    """{contract: {start_datetime: [o,h,l,c]}} entries for one ET date (all contract files)."""
    out = {}
    for f in sorted(glob.glob(os.path.join(cdir, '*', 'bars_%s_*_%s.csv' % (market, date.strftime('%Y%m%d'))))):
        con = os.path.basename(f).split('_')[2]
        d = out.setdefault(con, {})
        with open(f, newline='') as fh:
            for r in csv.DictReader(fh):
                d[dt.datetime.strptime(r['start_et'], '%Y-%m-%d %H:%M')] = [float(r['open']), float(r['high']), float(r['low']), float(r['close'])]
    return out


def candles_for(cdir, t, entry_px):
    """Pick the contract file set and the single price offset that puts the entry inside its entry-minute candle."""
    e0 = t.entry_et.replace(second=0, microsecond=0)
    start, end = e0 - dt.timedelta(minutes=20), t.exit_et + dt.timedelta(minutes=10)
    days = sorted({start.date(), end.date()})
    per = [load_bars(cdir, t.market, d) for d in days]
    cons = sorted(set().union(*[set(p) for p in per]))
    best = None
    for c in cons:
        bars = {}
        for p in per: bars.update(p.get(c, {}))
        b = bars.get(e0)
        if not b: continue
        off = 0.0 if b[2] - 1e-9 <= entry_px <= b[1] + 1e-9 else entry_px - b[3]
        key = (abs(off), abs(entry_px - b[3]))
        if best is None or key < best[0]: best = (key, c, bars, round(off, 6))
    if best is None: return None
    _, c, bars, off = best
    rows = [(k, [v + off for v in bars[k]]) for k in sorted(bars) if start <= k <= end]
    return c, off, rows, start, end


def aggregate(rows, n=5):
    out = {}
    for k, b in rows:
        kk = k.replace(minute=k.minute - k.minute % n)
        if kk not in out: out[kk] = list(b)
        else:
            o = out[kk]; o[1] = max(o[1], b[1]); o[2] = min(o[2], b[2]); o[3] = b[3]
    return sorted(out.items())


def fmt(px, m): return ('%.' + str(DEC[m]) + 'f') % px


FILLS = []


def load_fills(cdir):
    out = []
    for f in sorted(glob.glob(os.path.join(cdir, 'fills_*.csv'))):
        with open(f, newline='') as fh:
            for r in csv.DictReader(fh):
                out.append((dt.datetime.strptime(r['time_et'].strip(), '%Y-%m-%d %H:%M:%S'), r['contract'].split()[0], int(r['qty']), float(r['price']), r['role'].strip()))
    return out


def exit_fills(t):
    """Real exit fills (stop/target/partial/exit) for this trade, merged by time and price: [(time, price, qty)]."""
    agg = {}
    for ft, mk, q, p, role in FILLS:
        if mk == t.market and role in ('stop', 'target', 'partial', 'exit') and t.entry_et <= ft <= t.exit_et + dt.timedelta(seconds=5):
            agg[(ft, p)] = agg.get((ft, p), 0) + q
    return sorted((k[0], k[1], q) for k, q in agg.items())


def draw(t, ent, cinfo, path):
    con, off, rows, wstart, wend = cinfo
    m = t.market
    entry, stop, target = float(ent['entry']), float(ent['stop']), float(ent['target'])
    sgn = 1 if t.side == 'long' else -1
    exit_px = entry + sgn * float(t.pnl) / (t.contracts * PV[m])
    xb = dict(rows).get(t.exit_et.replace(second=0))
    fl = exit_fills(t)
    if fl: case = 1
    elif xb and xb[2] - 1e-9 <= exit_px <= xb[1] + 1e-9: case = 2
    else: case = 3
    step = 1
    if len(rows) > 180:
        rows, step = aggregate(rows), 5
    t0 = wstart
    X = lambda d: (d - t0).total_seconds() / 60.0
    ex_in, ex_out = X(t.entry_et), X(t.exit_et)
    fig = plt.figure(figsize=(10.8, 13.5), dpi=100, facecolor=BG)
    ax = fig.add_axes([0.035, 0.075, 0.855, 0.70], facecolor=BG)
    lo = min(b[2] for _, b in rows); hi = max(b[1] for _, b in rows)
    lo, hi = min(lo, stop, entry, exit_px), max(hi, stop, entry, exit_px)
    span = hi - lo
    full_lo, full_hi = min(lo, target), max(hi, target)
    if (full_hi - full_lo) <= 2.4 * span: lo, hi = full_lo, full_hi
    pad = (hi - lo) * 0.07
    lo, hi = lo - pad, hi + pad
    ax.set_ylim(lo, hi)
    xmax = X(wend) + step
    ax.set_xlim(-1.5, xmax)
    # position boxes
    x1 = ex_out if ex_out > ex_in + 0.2 else ex_in + 0.2
    def box(p, col):
        a, b = sorted((max(min(p, hi), lo), entry))
        ax.add_patch(Rectangle((ex_in, a), x1 - ex_in, b - a, facecolor=col, alpha=0.20, edgecolor=col, lw=1.2, zorder=1))
    box(stop, RED); box(target, GREEN)
    # candles
    w = step * 0.72
    mn = (hi - lo) * 0.004
    for k, (o, h, l, c) in rows:
        x = X(k) + step / 2.0
        col = GREEN if c >= o else RED
        ax.plot([x, x], [l, h], color=col, lw=2.6, solid_capstyle='butt', zorder=3)
        ax.add_patch(Rectangle((x - w / 2, min(o, c) - (mn / 2 if abs(c - o) < mn else 0)), w, max(abs(c - o), mn), facecolor=col, edgecolor=col, lw=0.8, zorder=4))
    # stop / target lines
    for p, col, lab in ((stop, RED, 'Stop'), (target, GREEN, 'Target')):
        inside = lo <= p <= hi
        yy = min(max(p, lo + pad * .5), hi - pad * .5)
        if inside:
            ax.axhline(p, color=col, ls=(0, (5, 4)), lw=2, zorder=2)
        arrow = '' if inside else (' ↑' if p > hi else ' ↓')
        va = 'bottom' if (p > entry) else 'top'
        ax.text(-1.2, yy, '%s %s%s' % (lab, fmt(p, m), arrow), color=col, fontsize=17, fontweight='bold', va=va, ha='left', zorder=7,
                bbox=dict(facecolor=BG, edgecolor='none', alpha=0.92, pad=2))
    # entry line (thin) and markers
    ax.axhline(entry, color='#C9CEDC', lw=1, ls=(0, (1, 3)), zorder=2)
    up = 'long' == t.side
    ax.plot([ex_in], [entry], marker='^' if up else 'v', ms=22, color='#FFFFFF', mec=BG, mew=2, zorder=8)
    YC = '#FFD25A'
    omark = 'v' if up else '^'
    if case == 1:
        tot = float(sum(q for _, _, q in fl))
        for (ft, fp, q) in fl:
            ax.plot([X(ft)], [fp], marker=omark, ms=12 + 10 * q / tot, color=YC, mec=BG, mew=1.5, zorder=8)
        lt, lp, _ = fl[-1]
        olab = (X(lt), lp)
    elif case == 2:
        ax.plot([ex_out], [exit_px], marker=omark, ms=22, color=YC, mec=BG, mew=2, zorder=8)
        olab = (ex_out, exit_px)
    else:
        xm = X(t.exit_et.replace(second=0)) + 0.5
        ax.axvline(xm, color=YC, ls=(0, (5, 4)), lw=2.2, zorder=6)
        olab = None
        ax.text(xm, hi - (hi - lo) * 0.015, 'OUT %s' % t.exit_et.strftime('%H:%M'), color=YC, fontsize=22, fontweight='bold', va='top', ha='center', zorder=9,
                bbox=dict(boxstyle='round,pad=0.25', facecolor=BG, edgecolor=YC, lw=1.5))
    lab = dict(fontsize=22, fontweight='bold', zorder=9, va='center')
    dy = (hi - lo) * 0.045
    ax.annotate('IN', (ex_in, entry), xytext=(-24, -34 if up else 34), textcoords='offset points', color='#FFFFFF', ha='center',
                bbox=dict(boxstyle='round,pad=0.25', facecolor=BG, edgecolor='#FFFFFF', lw=1.5), **lab)
    if olab:
        ax.annotate('OUT', olab, xytext=(26, 34 if up else -34), textcoords='offset points', color=YC, ha='center',
                    bbox=dict(boxstyle='round,pad=0.25', facecolor=BG, edgecolor=YC, lw=1.5), **lab)
    # axes styling
    ax.yaxis.tick_right()
    ax.tick_params(axis='y', colors=TXT, labelsize=17, length=0, pad=8)
    ax.yaxis.set_major_formatter(matplotlib.ticker.FormatStrFormatter('%.' + str(DEC[m]) + 'f'))
    ax.yaxis.set_major_locator(matplotlib.ticker.MaxNLocator(7))
    ax.grid(axis='y', color='#262A38', lw=1)
    total = (wend - wstart).total_seconds() / 60
    st = next(s for s in (1, 2, 5, 10, 15, 30, 60, 120, 240) if total / s <= 7)
    first = wstart.replace(second=0) + dt.timedelta(minutes=(-(wstart.hour * 60 + wstart.minute)) % st)
    ticks = [first + dt.timedelta(minutes=st * i) for i in range(int(total / st) + 1) if first + dt.timedelta(minutes=st * i) <= wend]
    ax.set_xticks([X(d) for d in ticks])
    ax.set_xticklabels([d.strftime('%H:%M') for d in ticks])
    ax.tick_params(axis='x', colors=TXT, labelsize=17, length=0, pad=10)
    for s in ax.spines.values(): s.set_visible(False)
    ax.grid(axis='x', color='#1D202C', lw=1)
    # header
    d = t.entry_et
    fig.text(0.05, 0.955, '#%02d  %s %s %s  x%d' % (t.n, m, NAMES[m], t.side.upper(), t.contracts), color=TXT, fontsize=26, fontweight='bold', va='center', ha='left')
    sub = '%s  ·  %s ET' % (d.strftime('%b %d, %Y').replace(' 0', ' '), d.strftime('%H:%M'))
    if t.score is not None: sub += '  ·  Score %d' % t.score
    fig.text(0.05, 0.915, sub, color=GREY, fontsize=19, fontweight='medium', va='center', ha='left')
    rt = result_text(t.pnl)
    rc = GREEN if t.pnl > 0 else RED if t.pnl < 0 else GREY
    fig.text(0.95, 0.865, rt, color=rc, fontsize=54, fontweight='bold', va='center', ha='right', gid='result')
    fig.text(0.95, 0.822, 'before fees', color=GREY, fontsize=17, va='center', ha='right')
    fig.text(0.5, 0.025, '1-minute candles and trade log from the bot' if step == 1 else '5-minute candles built from the 1-minute candles and trade log from the bot',
             color=GREY, fontsize=15, va='center', ha='center')
    fig.savefig(path, facecolor=BG)
    plt.close(fig)
    return rt, case, rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--data', required=True); ap.add_argument('--extra'); ap.add_argument('--candles', required=True)
    ap.add_argument('--out', required=True); ap.add_argument('--from', dest='a', type=int, default=1); ap.add_argument('--to', dest='b', type=int, default=10 ** 6)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    T = tr.load(a.data, None, a.extra)
    rows = read_rows(a.data, a.extra)
    ents = {}
    for r in rows:
        if r['event'].strip() == 'entry': ents[(r['time_et'].strip(), r['market'].strip())] = r
    exits = {}
    for r in rows:
        if r['event'].strip() == 'exit': exits[(r['time_et'].strip(), r['market'].strip())] = r
    problems, offs, cases = [], [], {}
    FILLS[:] = load_fills(a.candles)
    for t in T:
        if not (a.a <= t.n <= a.b): continue
        if t.entry_et is None: problems.append((t.n, 'no entry row')); continue
        ent = ents.get((t.entry_et.strftime('%Y-%m-%d %H:%M:%S'), t.market))
        if ent is None: problems.append((t.n, 'entry row not found')); continue
        c = candles_for(a.candles, t, float(ent['entry']))
        if c is None: problems.append((t.n, 'missing candles at entry')); continue
        con, off, rws, ws, we = c
        path = os.path.join(a.out, 't%03d.png' % t.n)
        rt, case, drawn = draw(t, ent, c, path)
        cases.setdefault(case, []).append(t.n)
        offs.append((t.n, t.market, con, off))
        # checks (on 1-minute candles, after offset)
        bm = dict(rws)
        e0, x0 = t.entry_et.replace(second=0), t.exit_et.replace(second=0)
        ep = float(ent['entry'])
        b = bm.get(e0); ok_e = b is not None and b[2] - 1e-9 <= ep <= b[1] + 1e-9
        ep_off = ep
        bx = bm.get(x0)
        raw = exits.get((t.exit_et.strftime('%Y-%m-%d %H:%M:%S'), t.market))
        ok_r = raw is not None and rt.replace('−', '-').replace('$', '') .lstrip('+') == ('%.2f' % Decimal(raw['pnl_usd'])).replace('-0.00', '0.00') or (raw is not None and Decimal(rt.replace('−', '-').replace('$', '')) == Decimal(raw['pnl_usd']))
        miss = int((we - ws).total_seconds() / 60) + 1 - len(rws)
        if not ok_e: problems.append((t.n, 'entry %.3f outside entry candle' % ep_off))
        if not ok_r: problems.append((t.n, 'result mismatch'))
        if miss > 0 or bx is None: problems.append((t.n, '%d window minutes without candles%s' % (miss, '' if bx else ' (exit minute missing)')))
    print('cards:', len(offs))
    print('nonzero offsets:', [(n, m, c, o) for n, m, c, o in offs if o])
    print('zero offset count:', sum(1 for x in offs if not x[3]))
    print('contracts used:', sorted({(m, c) for _, m, c, _ in offs}))
    print('exit cases:', cases)
    print('problems:'); [print('  #%d %s' % p) for p in problems]


if __name__ == '__main__':
    main()
