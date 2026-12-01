// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 900, height: 1000 } });
    page.setDefaultTimeout(4000);
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const item = id => page.locator(`.time [data-item="${id}"]`);
    const label = id => item(id).getAttribute('aria-label');
    const act = name => page.click(`#timer [data-act=${name}]`);
    const skip = n => page.click(`[data-skip="${n}"]`);
    const scene = name => page.click(`[data-scene=${name}]`);
    const box = id => item(id).evaluate(e => [parseFloat(e.style.top), parseFloat(e.style.height)]);
    const sheet = () => page.locator('.sheet').innerText();
    const test = async (name, f) => { await f(); passed++; console.log('ok', name); };
    const near = (a, b) => assert.ok(Math.abs(a - b) < .6, `${a} is not ${b}`);
    const y = (h, m = 0) => (h + m / 60) * 56;

    await test('start, pause and finish: one block at the real times', async () => {
      assert.match(await label('ps9:0'), /^Scheduled task: .*12:30 – 2:00 PM/);
      await item('ps9:0').click(); await page.click('[data-act=start-item]');
      await skip(15);
      assert.match(await label('ps9:0'), /^In progress: .*since 12:42 PM/);
      assert.ok(await page.evaluate(() => +getComputedStyle(document.querySelector('.item.live')).zIndex > +getComputedStyle(document.querySelector('.nowline')).zIndex));
      near((await box('ps9:0'))[0], y(12, 42)); near(await page.locator('.sofar').evaluate(e => parseFloat(e.style.height)), 14);
      await act('pause'); await skip(5); assert.match(await label('ps9:0'), /^Paused: .*12:42 – 12:57 PM/);
      await act('pause'); await skip(30); await act('complete');
      assert.match(await label('ps9:0'), /^Done: .*12:42 – 1:32 PM/);
      const [top, height] = await box('ps9:0'); near(top, y(12, 42)); near(height, y(0, 50) - 2);
      assert.equal(await item('ps9:1').count(), 0);
      assert.match(await item('ps9:0').innerText(), /Done · 12:42 – 1:32 PM/);
      assert.match(await page.locator('.sum').innerText(), /2 done · 1h 28m focus/);
      await item('ps9:0').click();
      assert.match(await sheet(), /45 min/); assert.match(await sheet(), /12:30 – 2:00 PM/);
      assert.equal(await page.locator('.sheet [data-act=start-item]').count(), 0);
      await page.keyboard.press('Escape'); assert.equal(await page.locator('.sheet').isVisible(), false);
      assert.equal(await page.evaluate(() => document.activeElement.dataset.item), 'ps9:0');
    });
    await test('a finished deadline stays, with a check', async () => {
      assert.match(await page.locator('.allday [data-item="ps9:due"]').getAttribute('aria-label'), /^Deadline, done/);
      assert.equal(await page.locator('.allday [data-item="ps9:due"] .check').count(), 1);
      assert.equal(await page.locator('.allday [data-item="reading:due"] .check').count(), 0);
    });
    await test('reopening removes the check but keeps the time', async () => {
      await act('reopen'); assert.match(await label('ps9:0'), /^Worked: .*12:42 – 1:32 PM/);
      assert.match(await page.locator('.sum').innerText(), /1 done · 1h 28m focus/);
    });
    await test('work that runs past its planned end keeps growing', async () => {
      await scene('start'); await act('start'); await skip(60); await skip(30);
      near((await box('ps9:0'))[1], 1.5 * 56 - 2);
    });
    await test('ending a session keeps the time without a check', async () => {
      await act('end'); assert.match(await label('ps9:0'), /^Worked/); assert.equal(await item('ps9:0').locator('.check').count(), 0);
    });
    await test('a task finished right after it starts keeps its start time', async () => {
      await scene('start'); await act('start'); await act('complete'); assert.match(await label('ps9:0'), /^Done: .*12:42 – 12:42 PM/);
    });
    await test('finishing long after work ends marks the finish separately', async () => {
      await scene('start'); await act('start'); await skip(30); await act('pause'); await skip(60); await act('complete');
      assert.match(await label('ps9:0'), /^Worked: .*12:42 – 1:12 PM/); assert.match(await label('ps9:fin'), /^Done: .*2:12 PM/);
      assert.equal(await page.locator('[data-item^="ps9"].item .check').count(), 1);
    });
    await test('a long break makes two blocks and one check', async () => {
      await scene('pause'); assert.match(await label('ps9:0'), /^Worked/); assert.match(await label('ps9:1'), /^Done/);
      const fill = id => item(id).evaluate(e => getComputedStyle(e).backgroundColor);
      assert.equal(await fill('ps9:0'), await fill('ps9:1')); assert.notEqual(await fill('ps9:0'), await fill('stats'));
      await item('ps9:0').click(); assert.match(await sheet(), /12:30 – 1:05 PM[\s\S]*2:30 – 3:20 PM[\s\S]*1h 25m/);
    });
    await test('no timer: no made-up time, and the start can be added', async () => {
      await scene('untimed'); near((await box('ps9:fin'))[1], 26); assert.equal(await item('ps9:0').count(), 0);
      const focus = await page.locator('.sum').innerText();
      await item('ps9:fin').click(); assert.match(await sheet(), /Not recorded/);
      await page.click('[data-act=add]'); assert.match(await sheet(), /12:30 PM/);
      await page.hover('#wheel'); await page.mouse.wheel(0, -10); await page.waitForFunction(() => document.querySelector('#wheel output').textContent === '12:35 PM');
      assert.equal(await item('ps9:fin').count(), 1);
      await page.click('[data-act=save]'); assert.match(await label('ps9:0'), /^Done: .*12:35 – 1:50 PM/);
      assert.equal(await page.locator('.sum').innerText(), focus);
    });
    await test('work over a class: both are readable, and only the task has a check', async () => {
      await scene('class'); assert.equal(await item('ethics').locator('.check').count(), 0);
      const a = await item('ps9:0').boundingBox(), b = await item('ethics').boundingBox();
      assert.ok(Math.min(a.x + a.width, b.x + b.width) <= Math.max(a.x, b.x) + 1);
    });
    await test('several finished at once share one block that lists them all', async () => {
      await scene('many'); const g = page.locator('.item.group'); assert.match(await g.innerText(), /4 tasks done/);
      await g.click(); assert.equal(await page.locator('.sheet .pick').count(), 4);
      await page.locator('.sheet .pick').first().click(); assert.match(await sheet(), /Done[\s\S]*Finished/);
    });
    await test('other days keep their finished work', async () => {
      await scene('day'); await page.click('[aria-label="Previous day"]'); assert.match(await label('y1:0'), /^Done/);
      assert.match(await page.locator('.sum').innerText(), /2 done · 1h 57m focus/);
      assert.equal(await page.locator('.nowline').isVisible(), false);
      await page.click('[aria-label="Next day"]'); await page.click('[aria-label="Next day"]');
      assert.match(await label('t1:0'), /^Scheduled/); assert.equal(await page.locator('.sum').count(), 0);
      assert.equal(await page.locator('[aria-label="Next day"]').isDisabled(), true);
    });
    await test('App today hides finished tasks', async () => {
      await scene('day'); await page.click('[data-mode=old]'); assert.equal(await item('ps9:0').count(), 0); await page.click('[data-mode=new]');
    });
    await test('layout and contrast at every width, in light and dark', async () => {
      for (const colorScheme of ['light', 'dark']) for (const width of [900, 390]) for (const w of [248, 284, 360]) for (const s of ['day', 'class', 'untimed', 'many', 'pause']) {
        await page.emulateMedia({ colorScheme }); await page.setViewportSize({ width, height: 1000 });
        await scene(s); await page.click(`[data-w="${w}"]`); await page.waitForTimeout(380);
        const bad = await page.evaluate(() => {
          const out = [], c = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
          const rgb = v => { c.clearRect(0, 0, 1, 1); c.fillStyle = v; c.fillRect(0, 0, 1, 1); return [...c.getImageData(0, 0, 1, 1).data]; };
          const lum = v => rgb(v).slice(0, 3).map(x => (x /= 255) <= .04045 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4).reduce((n, x, i) => n + x * [.2126, .7152, .0722][i], 0);
          const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((m, n) => n - m); return (x + .05) / (y + .05); };
          if (document.documentElement.scrollWidth > innerWidth) out.push('page overflow');
          const sum = document.querySelector('.sum'), next = document.querySelector('.nav button').getBoundingClientRect();
          if (sum && sum.lastChild) { const r = document.createRange(); r.selectNodeContents(sum); if (r.getBoundingClientRect().right > next.left) out.push('summary overlaps buttons'); }
          for (const e of document.querySelectorAll('.item')) {
            const bg = getComputedStyle(e).backgroundColor;
            for (const t of e.querySelectorAll('.ell,.s,.short')) { const r = ratio(getComputedStyle(t).color, bg); if (r < 4.5) out.push(`${e.title}: ${t.className} text ${r.toFixed(2)}`); }
            for (const k of e.querySelectorAll('.check')) { const r = ratio(getComputedStyle(k).backgroundColor, bg); if (r < 3) out.push(`${e.title}: check ${r.toFixed(2)}`);
              const m = ratio(getComputedStyle(k).color, getComputedStyle(k).backgroundColor); if (m < 3) out.push(`${e.title}: check mark ${m.toFixed(2)}`); }
            if (e.offsetHeight > 30 && e.querySelector('.t').offsetTop > 6) out.push(`${e.title}: text isn't at the top`);
            const s = e.querySelector('.s'); if (s && !e.matches('.group') && (s.scrollWidth > s.clientWidth || s.getBoundingClientRect().bottom > e.getBoundingClientRect().bottom)) out.push(`${e.title}: time is cut off`);
            const name = e.querySelector('.ell'); if (name.clientWidth < 34) out.push(`${e.title}: name is ${name.clientWidth}px wide`);
          }
          return out;
        });
        assert.deepEqual([...new Set(bad)], [], `${colorScheme} ${width} ${w} ${s}`);
        if (process.env.SHOTS && width === 900) { await page.evaluate(() => document.querySelector('.scroll').scrollTop = 500); await page.screenshot({ path: `${process.env.SHOTS}/${s}-${w}-${colorScheme}.png` }); }
      }
    });
    await test('no script errors or network requests', async () => { assert.deepEqual(errors, []); assert.deepEqual(requests, []); });
    console.log(`${passed} checks passed`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
