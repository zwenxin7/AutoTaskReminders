// Usage: PLAYWRIGHT=/path/to/playwright [CHANNEL=chrome] [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true, channel: process.env.CHANNEL });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1240, height: 1040 } });
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    const url = 'file://' + path.join(__dirname, 'prototype.html');
    const text = s => page.locator(s).innerText();
    const isOpen = () => page.locator('#edge').evaluate(e => e.classList.contains('open'));
    const row = id => `[data-row="${id}"]`;
    const open = async () => { await page.hover('#handle'); await page.waitForFunction(() => document.querySelector('#edge').classList.contains('open')); await page.waitForTimeout(250); };
    const plan = async id => { await page.hover(row(id) + ' .name'); await page.click(row(id) + ' .pill'); await page.waitForSelector(row(id) + ' .planned'); };
    const check = async (name, fn) => {
      try { await page.mouse.move(1200, 5); await page.goto(url); await fn(); passed++; console.log('ok  ' + name); }
      catch (e) { e.message = name + ': ' + e.message; throw e; }
    };

    await check('Hover opens the panel; leaving closes it', async () => {
      await open(); await page.mouse.move(900, 600); await page.waitForTimeout(700); assert.equal(await isOpen(), false);
    });
    await check('One click plans the time shown, with Today fully visible', async () => {
      await open(); await page.hover(row('lin') + ' .name');
      assert.equal(await text(row('lin') + ' .pill'), '+ 4:15 PM');
      await plan('lin');
      assert.equal(await text(row('lin') + ' .planned'), '✓ 4:15 PM');
      assert.equal(await text('#clicks'), '1'); assert.equal(await text('#old-clicks'), '4');
      assert.equal(await isOpen(), true);
      for (const id of ['lin', 'books', 'form', 'proposal', 'notes']) assert.equal(await page.locator(row(id)).isVisible(), true);
    });
    await check('The row being planned stays still, and no time is used twice', async () => {
      await open();
      for (const id of ['lin', 'books', 'notes', 'lab']) {
        await page.hover(row(id) + ' .name');
        const y = (await page.locator(row(id)).boundingBox()).y;
        await plan(id); await page.waitForTimeout(700); // Longer than the hover delay and animation.
        assert.equal((await page.locator(row(id)).boundingBox()).y, y, id);
      }
      const s = await page.evaluate(() => st.sessions.map(x => [x.s, x.e]).sort((a, b) => a[0] - b[0]));
      for (let i = 1; i < s.length; i++) assert.ok(s[i][0] >= s[i - 1][1] + 5, JSON.stringify(s));
      assert.equal(await text('#clicks'), '4');
    });
    await check('A double-click plans once and does not open Change', async () => {
      await open(); await page.hover(row('lin') + ' .name');
      const b = await page.locator(row('lin') + ' .pill').boundingBox();
      await page.mouse.dblclick(b.x + b.width / 2, b.y + b.height / 2, { delay: 110 }); await page.waitForTimeout(400);
      assert.equal(await page.locator('#sheet').isVisible(), false);
      assert.equal(await page.evaluate(() => st.added.length), 1);
    });
    await check('Undo removes a new session', async () => {
      await open(); await plan('lin'); await page.click('#undo');
      assert.equal(await page.locator(row('lin') + ' .planned').count(), 0);
      assert.equal(await text('#old-clicks'), '0');
    });
    await check('Change moves the same session, and Undo moves it back', async () => {
      await open(); await plan('lin'); await page.click('#change');
      await page.mouse.move(900, 600); await page.waitForTimeout(700); assert.equal(await isOpen(), true, 'stays open while choosing');
      await page.click('#sheet [data-slot="0"]'); await page.waitForSelector('#sheet', { state: 'hidden' });
      assert.match(await text('#foot'), /^✓ Moved to/);
      assert.equal(await page.evaluate(() => st.sessions.filter(x => x.task === 'lin').length), 1);
      await page.click('#undo'); assert.equal(await text(row('lin') + ' .planned'), '✓ 4:15 PM');
    });
    await check('A planned task can be moved, repeated or removed', async () => {
      await open(); await page.click(row('read') + ' .planned');
      assert.match(await text('#sheet'), /Planned today, 5:15–6:00 PM/);
      await page.click('#again'); await page.waitForSelector('#sheet', { state: 'hidden' });
      assert.equal(await page.evaluate(() => st.sessions.filter(x => x.task === 'read').length), 2);
      await page.click(row('read') + ' .planned'); await page.click('#remove');
      assert.match(await text('#foot'), /^✓ Removed/);
      assert.equal(await page.evaluate(() => st.sessions.filter(x => x.task === 'read').length), 1);
      await page.click('#undo'); assert.equal(await page.evaluate(() => st.sessions.filter(x => x.task === 'read').length), 2);
    });
    await check('Partial, missing and later times are labelled', async () => {
      await open(); await page.hover(row('proposal') + ' .name');
      assert.equal(await text(row('proposal') + ' .pill'), '+ 45 min · 4:15 PM');
      await page.hover(row('form') + ' .name'); assert.equal(await text(row('form') + ' .pill'), 'Choose time…');
      await page.click(row('form') + ' .pill'); assert.match(await text('#sheet'), /No free time before the deadline/);
      await page.fill('#pick-time', '3:15 PM'); assert.match(await text('#pick-hint'), /Overlaps Team sync.*Ends after the deadline/);
      await page.fill('#pick-time', '1:00 PM'); assert.equal(await page.locator('#pick-use').isDisabled(), true);
      await page.fill('#pick-time', 'abc'); assert.equal(await page.locator('#pick-use').isDisabled(), true);
      await page.fill('#pick-time', '3:15 PM'); await page.click('#pick-use');
      assert.equal(await text(row('form') + ' .planned'), '✓ 3:15 PM');
      assert.match(await text(row('form')), /due 3/i);
    });
    await check('Scrolling adjusts a custom time in both directions', async () => {
      await open(); await page.hover(row('form') + ' .name'); await page.click(row('form') + ' .pill');
      const start = await page.inputValue('#pick-time'); await page.hover('#pick-time');
      await page.mouse.wheel(0, 100); await page.waitForTimeout(60); const up = await page.inputValue('#pick-time');
      await page.mouse.wheel(0, -100); await page.waitForTimeout(60);
      assert.notEqual(up, start); assert.equal(await page.inputValue('#pick-time'), start);
    });
    await check('A planned step shows on its big task', async () => {
      await open(); await plan('step'); assert.equal(await text(row('econ') + ' .planned'), await text(row('step') + ' .planned'));
    });
    await check('Hovering shows every task due that day and it stays open', async () => {
      await open(); assert.equal(await page.locator(row('battery')).count(), 0);
      await page.hover(row('lab') + ' .name'); await page.waitForSelector(row('battery'));
      await page.waitForTimeout(400); await plan('battery');
      const y = (await page.locator(row('club')).boundingBox()).y;
      await page.hover(row('club') + ' .name'); await page.waitForTimeout(700);
      assert.equal((await page.locator(row('club')).boundingBox()).y, y);
    });
    await check('Other tasks opens on hover and can be planned', async () => {
      await open(); await page.hover('#othertoggle'); await page.waitForSelector(row('trip'));
      await plan('trip'); assert.equal(await page.locator(row('trip')).isVisible(), true);
      assert.equal(await text('#clicks'), '1');
    });
    await check('A taken time saves nothing and offers a new time', async () => {
      await page.click('[data-case=taken]'); await open(); await page.hover(row('lin') + ' .name');
      await page.click(row('lin') + ' .pill'); await page.waitForTimeout(400);
      assert.match(await text('#foot'), /just taken/); assert.equal(await page.evaluate(() => st.added.length), 0);
      assert.notEqual(await text(row('lin') + ' .pill'), '+ 4:15 PM');
      await plan('lin'); assert.equal(await page.evaluate(() => st.added.length), 1);
    });
    await check('An unavailable calendar suggests nothing but allows a custom time', async () => {
      await page.click('[data-case=offline]'); await open(); await page.hover(row('lin') + ' .name');
      assert.equal(await text(row('lin') + ' .pill'), 'Choose time…');
      await page.click(row('lin') + ' .pill'); assert.equal(await page.locator('#sheet [data-slot]').count(), 0);
      await page.click('#pick-use'); assert.equal(await page.locator(row('lin') + ' .planned').count(), 1);
    });
    await check('A failed save changes nothing, in the list or after Change', async () => {
      await page.click('[data-case=fail]'); await open(); await page.hover(row('lin') + ' .name');
      await page.click(row('lin') + ' .pill'); await page.waitForTimeout(400);
      assert.match(await text('#foot'), /Couldn't save/); assert.equal(await page.evaluate(() => st.sessions.length), 1);
      await page.click(row('read') + ' .planned'); await page.click('#remove');
      assert.match(await text('#sheet'), /Couldn't save/); assert.equal(await page.evaluate(() => st.sessions.length), 1);
    });
    await check('The keyboard can open, plan, change and close', async () => {
      await page.focus('#handle'); await page.keyboard.press('Enter'); await page.waitForTimeout(300);
      assert.equal(await isOpen(), true);
      for (let i = 0; i < 40; i++) {
        if (await page.evaluate(() => document.activeElement.dataset.plan === 'lin')) break;
        await page.keyboard.press('Tab');
      }
      assert.equal(await page.evaluate(() => document.activeElement.dataset.plan), 'lin');
      assert.ok((await page.locator(row('lin') + ' .pill').evaluate(e => getComputedStyle(e).opacity)) === '1');
      await page.keyboard.press('Enter'); await page.waitForSelector(row('lin') + ' .planned'); await page.waitForTimeout(100);
      assert.equal(await page.evaluate(() => document.activeElement.className), 'planned');
      await page.keyboard.press('Enter'); assert.equal(await page.locator('#sheet').isVisible(), true);
      await page.keyboard.press('Escape'); assert.equal(await page.locator('#sheet').isVisible(), false);
      await page.keyboard.press('Escape'); assert.equal(await isOpen(), false);
      assert.equal(await page.evaluate(() => document.activeElement.id), 'handle');
    });
    await check('The current app view has no planning controls', async () => {
      await page.click('[data-mode=old]'); await open();
      assert.equal(await page.locator('.pill, .planned').count(), 0); assert.equal(await page.locator('#other').isVisible(), false);
    });
    await check('Start closes the panel, and the Calendar tab shows new sessions', async () => {
      await open(); await plan('lin'); await page.click('[data-tab=calendar]');
      assert.match(await text('#cal'), /Email Professor Lin/);
      await page.click('[data-tab=deadlines]'); await page.hover(row('lab') + ' .name'); await page.click('[data-start=lab]');
      assert.equal(await isOpen(), false); assert.match(await text('#companion'), /45:00 · Finish lab report/);
    });

    for (const scheme of ['light', 'dark']) for (const width of [1240, 800, 390]) {
      await page.emulateMedia({ colorScheme: scheme }); await page.setViewportSize({ width, height: 1040 });
      await page.goto(url); await page.check('#keep'); await page.waitForTimeout(350);
      assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `page fits at ${width}`);
      const shot = n => process.env.SHOTS && page.screenshot({ path: path.join(process.env.SHOTS, `${n}-${scheme}-${width}.png`), fullPage: width < 1240 });
      await plan('lin'); await page.hover(row('proposal') + ' .name');
      const spill = await page.evaluate(() => [...document.querySelectorAll('.row')].filter(r => r.scrollWidth > r.clientWidth + 1).map(r => r.innerText));
      assert.deepEqual(spill, []);
      const foot = await page.locator('#foot').evaluate(e => e.scrollWidth <= e.clientWidth && e.scrollHeight <= e.clientHeight);
      assert.ok(foot, 'footer fits'); await shot('planned');
      await page.click('#change'); await page.waitForTimeout(150); await shot('change');
      assert.ok(await page.locator('#sheet').evaluate(e => e.scrollWidth <= e.clientWidth), 'sheet fits');
      passed++;
    }
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} checks passed. No page errors or network requests.`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e.message); process.exit(1); });
