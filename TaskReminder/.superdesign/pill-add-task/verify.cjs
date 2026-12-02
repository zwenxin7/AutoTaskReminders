// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 }, colorScheme: 'light' });
    page.setDefaultTimeout(4000);
    const errors = [], requests = [], url = 'file://' + path.join(__dirname, 'prototype.html');
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    const test = async (name, f) => { await page.goto(url); await f(); passed++; console.log('ok', name); };
    const value = k => page.locator(`[data-field=${k}] .value span:first-child`).innerText();
    const tap = async (x, y) => { const b = await page.locator('#map').boundingBox(); await page.mouse.click(b.x + b.width * x, b.y + b.height * (1 - y)); };
    const scroll = async (k, dy) => { await page.hover(`[data-field=${k}]`, { force: true }); await page.mouse.wheel(0, dy); await page.waitForTimeout(60); };
    const added = () => page.locator('#added').innerText();
    const shown = s => page.locator(s).isVisible();

    await test('the pill keeps its size, and both buttons stay put as the timer grows', async () => {
      const w = s => page.locator(s).evaluate(e => e.getBoundingClientRect().width);
      assert.equal(await w('#before'), await w('#after'));
      assert.equal(await w('#pill'), await w('#after'));
      assert.doesNotMatch(await page.locator('#pill').innerText(), /Dashboard/);
      const xs = async () => [(await page.locator('#dash').boundingBox()).x, (await page.locator('#plus').boundingBox()).x];
      const first = await xs(); assert.ok(first[0] < first[1]);
      await page.click('#plus'); assert.equal(await page.locator('.body').evaluate(e => getComputedStyle(e).gridTemplateColumns.split(' ').length), 2); await page.keyboard.press('Escape');
      for (const s of ['strip', 'many', 'none']) { await page.click(`[data-scene=${s}]`); assert.deepEqual(await xs(), first); }
    });
    await test('quick add: click +, type, Return', async () => {
      await page.click('#plus');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'title');
      assert.ok(await page.isDisabled('#go'));
      await page.keyboard.type('Email advisor'); await page.keyboard.press('Enter'); await page.keyboard.press('Enter');
      await page.waitForSelector('#toast:visible');
      assert.ok(!await shown('#add'));
      assert.match(await added(), /Email advisor\s+Personal · No due date · Rate in 1 hour/);
      assert.equal(await page.locator('#added li').count(), 1);
    });
    await test('a blank name is never added', async () => {
      await page.click('#plus'); await page.keyboard.type('   '); await page.keyboard.press('Enter'); await page.waitForTimeout(450);
      assert.match(await added(), /Nothing yet/); assert.ok(await shown('#add'));
    });
    await test('the due date follows urgency until it is changed', async () => {
      await page.click('#plus');
      for (const [u, d] of [[.95, 'Today'], [.7, 'Tomorrow'], [.45, 'Fri, Dec 4'], [.1, 'Tue, Dec 8']]) { await tap(.8, u); assert.equal(await value('due'), d); }
      assert.equal(await page.locator('#state').innerText(), 'Very important, can wait');
      await scroll('due', 30); assert.equal(await value('due'), 'Wed, Dec 9');
      await tap(.8, .95); assert.equal(await value('due'), 'Wed, Dec 9');
      for (let i = 0; i < 12; i++) await scroll('due', -30);
      assert.equal(await value('due'), 'Today');
    });
    await test('values change by scrolling, buttons, arrow keys and typing, but not hovering', async () => {
      await page.click('#plus');
      await page.hover('[data-field=minutes] .value'); assert.ok(!await shown('.drum'));
      await page.waitForTimeout(400); assert.equal(await value('minutes'), '30 min');
      assert.deepEqual(await page.locator('[data-field=minutes] .drum div').allInnerTexts(), ['20 min', '25 min', '30 min', '35 min', '40 min']);
      await page.mouse.wheel(0, 52); await page.waitForTimeout(60); assert.equal(await value('minutes'), '40 min');
      assert.equal(await page.locator('[data-field=minutes] .drum div').nth(2).innerText(), '40 min');
      await page.mouse.move(5, 5); await page.waitForTimeout(250); assert.ok(!await shown('.drum'));
      await page.hover('[data-field=difficulty] .value'); await page.waitForTimeout(400);
      for (let i = 0; i < 8; i++) await page.mouse.wheel(0, 26);
      await page.waitForTimeout(60); assert.equal(await value('difficulty'), '10 / 10');
      assert.deepEqual(await page.locator('[data-field=difficulty] .drum div').allInnerTexts(), ['8 / 10', '9 / 10', '10 / 10', '', '']);
      await page.focus('[data-field=difficulty] .value'); await page.keyboard.press('ArrowDown'); assert.equal(await value('difficulty'), '9 / 10');
      await page.mouse.move(5, 5); await page.waitForTimeout(250); assert.ok(!await shown('.drum'));
      const type = async (k, t) => { await page.click(`[data-field=${k}] .value`); await page.fill(`[data-field=${k}] input`, t); await page.keyboard.press('Enter'); };
      await type('minutes', '90'); assert.equal(await value('minutes'), '1h 30m');
      await type('minutes', '7'); assert.ok(await shown('.wheel.bad input')); await page.keyboard.press('Escape');
      assert.equal(await value('minutes'), '1h 30m');
      await type('due', '2026-12-15'); assert.equal(await value('due'), 'Tue, Dec 15');
      await type('due', '2026-11-01'); await page.click('.title'); assert.equal(await value('due'), 'Tue, Dec 15');
      assert.match(await added(), /Nothing yet/);
      await page.click('[data-field=minutes] .value'); await page.keyboard.press('Escape');
      assert.ok(await shown('#add'));
    });
    await test('the map works with arrow keys and dragging, and Escape cancels a drag', async () => {
      await page.click('#plus'); await page.focus('#map'); await page.keyboard.press('ArrowUp');
      assert.equal(await page.locator('#state').innerText(), 'Meaningful value, needs progress soon');
      const b = await page.locator('#map').boundingBox();
      await page.mouse.move(b.x + 20, b.y + 80); await page.mouse.down(); await page.mouse.move(b.x + 170, b.y + 5);
      assert.equal(await value('due'), 'Today');
      await page.keyboard.press('Escape'); await page.mouse.up();
      assert.equal(await value('due'), 'Fri, Dec 4'); assert.ok(await shown('#add'));
    });
    await test('closing keeps the draft and Clear removes it', async () => {
      await page.click('#plus'); assert.ok(!await shown('#clear'));
      await page.keyboard.type('Half a thought'); await tap(.8, .7);
      for (const close of [() => page.keyboard.press('Escape'), () => page.click('.doc', { position: { x: 20, y: 60 } }), () => page.click('#plus')]) {
        await close(); assert.ok(!await shown('#add')); assert.ok(await shown('#plus .dot'));
        await page.click('#plus'); assert.equal(await page.inputValue('#title'), 'Half a thought'); assert.equal(await value('due'), 'Tomorrow');
      }
      await page.click('#dash'); assert.match(await page.locator('.doc').innerText(), /Dashboard/); assert.ok(await shown('#plus .dot'));
      await page.click('#plus'); await page.click('#clear'); assert.equal(await page.inputValue('#title'), ''); assert.equal(await value('due'), 'None');
      await page.keyboard.press('Escape'); assert.ok(!await shown('#plus .dot'));
    });
    await test('Undo brings the details back, but never replaces a newer draft', async () => {
      await page.click('#plus'); await page.keyboard.type('Book dentist'); await page.selectOption('#list', 'School'); await tap(.5, .7);
      await page.click('#go'); await page.waitForSelector('#toast:visible');
      assert.match(await added(), /School · Due Tomorrow · Rated/);
      await page.click('#undo'); assert.match(await added(), /Nothing yet/);
      assert.equal(await page.inputValue('#title'), 'Book dentist'); assert.equal(await page.inputValue('#list'), 'School'); assert.equal(await value('due'), 'Tomorrow');
      await page.click('#go'); await page.waitForSelector('#toast:visible');
      await page.evaluate(() => { draft.title = 'Newer'; undo(); });
      assert.match(await added(), /Nothing yet/); assert.equal(await page.evaluate(() => draft.title), 'Newer');
    });
    await test('a failed save keeps everything and can be tried again', async () => {
      await page.click('#fail'); await page.click('#plus'); await page.keyboard.type('Pay rent'); await page.keyboard.press('Enter');
      await page.waitForSelector('.state.bad'); assert.equal(await page.inputValue('#title'), 'Pay rent');
      assert.equal(await page.locator('#go').innerText(), 'Try again');
      await page.click('#go'); await page.waitForSelector('#toast:visible'); assert.equal(await page.locator('#added li').count(), 1);
    });
    await test('opening the timer closes the window and keeps the draft', async () => {
      await page.click('#plus'); await page.keyboard.type('Call home'); await page.click('[data-ring]');
      assert.ok(!await shown('#add')); assert.ok(await shown('.strip')); assert.ok(await shown('#plus .dot'));
      await page.click('#plus'); assert.ok(await shown('#add')); assert.ok(await shown('.strip'));
      await page.click('[data-pause]'); assert.ok(await page.evaluate(() => paused)); assert.equal(await page.inputValue('#title'), 'Call home');
    });
    await test('layout, cut-off text and contrast', async () => {
      for (const theme of ['light', 'dark']) for (const [width, height] of [[1000, 800], [390, 900], [360, 900]]) {
        await page.setViewportSize({ width, height }); await page.goto(url);
        if (theme === 'dark') await page.click('#theme');
        for (const state of ['ring', 'strip', 'many', 'none', 'open', 'rated', 'long', 'error', 'toast']) {
          if (['ring', 'strip', 'many', 'none'].includes(state)) await page.click(`[data-scene=${state}]`);
          if (state === 'open') { await page.click('[data-scene=ring]'); await page.click('#plus'); }
          if (state === 'rated') { await page.fill('#title', 'Finish ethics essay outline'); await tap(.8, .7); }
          if (state === 'long') await page.evaluate(() => { draft.due = 22; draft.minutes = 475; draft.difficulty = 10; render(); });
          if (state === 'error') { await page.click('#fail'); await page.click('#go'); await page.waitForSelector('.state.bad'); }
          if (state === 'toast') { await page.click('#go'); await page.waitForSelector('#toast:visible'); }
          if (state === 'long') { await page.hover('[data-field=minutes] .value'); await page.waitForTimeout(400); }
          await page.waitForTimeout(200);
          const bad = await page.evaluate(() => {
            const out = [], vis = e => e.getClientRects().length && getComputedStyle(e).opacity !== '0';
            if (document.documentElement.scrollWidth > innerWidth) out.push('page scrolls sideways');
            const desk = document.querySelector('.desk').getBoundingClientRect();
            for (const e of document.querySelectorAll('.dock, .add, .pill > *, .wheel, .drum, .foot > *, .toast, .toast > *')) {
              if (!vis(e) || e.closest('.compare')) continue; const r = e.getBoundingClientRect();
              if (r.left < desk.left - 1 || r.right > desk.right + 1 || r.top < desk.top - 1 || r.bottom > desk.bottom + 1) out.push('outside desk ' + (e.id || e.className));
            }
            for (const f of document.querySelectorAll('.field')) if (vis(f) && !f.querySelector('.drum') && f.scrollWidth > f.clientWidth) out.push('field cut off ' + f.innerText);
            for (const d of document.querySelectorAll('.drum div')) if (d.scrollWidth > d.clientWidth) out.push('wheel row cut off ' + d.textContent);
            for (const e of document.querySelectorAll('.state, .foot, .wheel .value')) if (vis(e) && e.scrollWidth > e.clientWidth) out.push('cut off ' + e.className);
            const rgb = c => (c.match(/[\d.]+/g) || []).map(Number);
            const lum = c => rgb(c).slice(0, 3).map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4).reduce((a, v, i) => a + v * [.2126, .7152, .0722][i], 0);
            const bg = e => { for (; e; e = e.parentElement) { const c = getComputedStyle(e).backgroundColor, v = rgb(c); if (v.length === 3 || v[3] > .5) return c; } return 'rgb(255,255,255)'; };
            for (const e of document.querySelectorAll('.page *')) {
              if (!vis(e) || e.disabled || !(e.matches('.title') || [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim()))) continue;
              const a = lum(getComputedStyle(e).color), b = lum(bg(e)), ratio = (Math.max(a, b) + .05) / (Math.min(a, b) + .05);
              if (ratio < 4.5) out.push(`contrast ${ratio.toFixed(2)} ${e.className || e.tagName} ${e.textContent.slice(0, 20)}`);
            }
            return out;
          });
          assert.deepEqual(bad, [], `${theme} ${width} ${state}`);
          if (process.env.SHOTS) await page.screenshot({ path: path.join(process.env.SHOTS, `${theme}-${width}-${state}.png`) });
        }
      }
    });
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} checks passed`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
