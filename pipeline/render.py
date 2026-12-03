"""Draw Story cards from story/story.html with a headless browser, and read back what was drawn."""
import json
import os
import pathlib

from playwright.sync_api import sync_playwright

PAGE = pathlib.Path(__file__).resolve().parent.parent / 'story' / 'story.html'
TEXT_IDS = ['tag', 'when', 'cont', 'tot', 'totk', 'stats', 'weekk', 'week', 'disc']

MEASURE = """(ids) => {
  const out = [];
  const add = (el, name) => {
    if (!el || getComputedStyle(el).display === 'none' || !el.textContent.trim()) return;
    const rg = document.createRange(); rg.selectNodeContents(el); const b = rg.getBoundingClientRect();
    out.push({name, text: el.textContent.trim().slice(0, 40), x0: b.left, y0: b.top, x1: b.right, y1: b.bottom});
  };
  ids.forEach(id => add(document.getElementById(id), id));
  const bun = document.getElementById('bun');
  if (bun && getComputedStyle(bun).display !== 'none' && bun.innerHTML) {
    const b = bun.getBoundingClientRect();
    out.push({name: 'bunny', text: '', x0: b.left, y0: b.top, x1: b.right, y1: b.bottom});
  }
  document.querySelectorAll('#list .row > div, #list .hdr > div').forEach((el, i) => add(el, 'cell' + i));
  return out;
}"""


def _chrome():
    for p in ('/usr/bin/google-chrome', '/opt/pw-browsers/chromium'):
        if os.path.exists(p):
            return p
    return None  # let Playwright use its own browser


def render(pages, outdir):
    outdir = pathlib.Path(outdir)
    outdir.mkdir(parents=True, exist_ok=True)
    results = []
    with sync_playwright() as p:
        kw = {'args': ['--allow-file-access-from-files']}
        if os.environ.get('NS_BROWSER') != 'bundled' and _chrome():   # NS_BROWSER=bundled: Playwright's own Chromium
            kw['executable_path'] = _chrome()
        browser = p.chromium.launch(**kw)
        for i, day in enumerate(pages, 1):
            pg = browser.new_page(viewport={'width': 1080, 'height': 1920})
            pg.add_init_script('window.DAY = ' + json.dumps(day, ensure_ascii=False) + ';')
            pg.goto(PAGE.as_uri())
            pg.wait_for_function('window.__DRAWN !== undefined', timeout=15000)
            pg.wait_for_timeout(150)
            fonts_ok = pg.evaluate("document.fonts.check('500 150px GM') && document.fonts.check('36px G')")
            drawn = pg.evaluate('window.__DRAWN')
            boxes = pg.evaluate(MEASURE, TEXT_IDS)
            path = outdir / f'card-{i}.jpg'
            tmp = outdir / f'.card-{i}.tmp.jpg'
            pg.screenshot(path=str(tmp), type='jpeg', quality=92)
            tmp.replace(path)
            pg.close()
            results.append({'path': str(path), 'fonts_ok': fonts_ok, 'drawn': drawn, 'boxes': boxes})
        browser.close()
    return results
