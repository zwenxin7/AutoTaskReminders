// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1240, height: 900 } });
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    await page.clock.install();
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const text = id => page.locator('#' + id).innerText();
    const see = id => page.locator('#' + id).isVisible();
    const check = async (name, fn) => {
      try { await page.mouse.move(2, 2); await page.click('#mode-new'); await page.click('#scene-regular'); await fn(); passed++; }
      catch (e) { e.message = name + ': ' + e.message; throw e; }
    };

    await check('Later schedules the time shown, then the confirmation closes', async () => {
      assert.equal(await text('later'), 'Later · 4:15 PM');
      await page.click('#later');
      assert.equal(await text('toast-time'), 'Planned for today, 4:15–5:00 PM');
      assert.equal(await see('popup'), false);
      assert.match(await text('facts'), /Other reminders\s+Continue as usual/);
      await page.mouse.move(2, 2); await page.clock.runFor(8100);
      assert.equal(await see('toast'), false);
      assert.equal(await text('jump'), 'Skip to 4:15 PM');
    });
    await check('The confirmation stays while hovered', async () => {
      await page.click('#later'); await page.hover('#toast'); await page.clock.runFor(20000);
      assert.equal(await see('toast'), true);
    });
    await check('The task returns on time and Start uses the block length', async () => {
      await page.click('#later'); await page.click('#jump');
      assert.equal(await text('plan-line'), 'Planned · 4:15–5:00 PM · 45 min');
      await page.click('#start'); assert.equal(await text('companion'), '45:00');
    });
    await check('A missed session offers a new time', async () => {
      await page.click('#later'); await page.click('#jump'); await page.click('#miss');
      assert.equal(await text('plan-line'), 'Missed · 4:15–5:00 PM');
      assert.equal(await text('later'), 'Later · 6:15 PM');
      await page.click('#later'); await page.click('#undo');
      assert.equal(await text('plan-line'), 'Missed · 4:15–5:00 PM');
    });
    await check('Undo keeps edits and restores the original session after Change', async () => {
      await page.click('#scene-planned');
      await page.locator('#progress').fill('60');
      await page.click('#later'); await page.click('#change');
      await page.click('#toast-picker [data-i="0"]');
      assert.equal(await text('toast-time'), 'Moved to today, 6:15–6:45 PM');
      await page.click('#undo');
      assert.equal(await text('plan-line'), 'Planned · 2:30–3:00 PM · 30 min');
      assert.equal(await text('percent'), '60%');
    });
    await check('A missed planned session waits for the meeting to end', async () => {
      await page.click('#scene-planned'); await page.click('#miss');
      assert.match(await text('clock'), /4:05 PM/);
      assert.equal(await text('plan-line'), 'Missed · 2:30–3:00 PM');
    });
    await check('Longer tasks and new meetings move the suggestion', async () => {
      await page.hover('#duration-wheel'); assert.equal(await page.inputValue('#duration'), '45');
      await page.mouse.wheel(0, -100);
      await page.waitForFunction(() => document.querySelector('#later').textContent === 'Later · 6:15 PM');
      await page.click('#reset'); await page.click('#busy');
      assert.equal(await text('later'), 'Later · 6:15 PM');
    });
    await check('Other times includes free slots, a custom time and a short reminder', async () => {
      await page.click('#more');
      assert.deepEqual(await page.locator('#pop [data-i] span:first-child').allInnerTexts(), ['Today, 6:15–7:00 PM', 'Tomorrow, 8:00–8:45 AM'], 'Other times must not repeat the Later button');
      await page.fill('#pick-time', '3:15 PM');
      assert.match(await text('pick-hint'), /Overlaps Team sync/);
      assert.equal(await page.isEnabled('#pick-save'), true);
      await page.fill('#pick-time', '1:00 PM'); assert.equal(await page.isEnabled('#pick-save'), false);
      await page.fill('#pick-time', '25:99'); assert.equal(await page.isEnabled('#pick-save'), false);
      await page.fill('#pick-time', '4:07 PM'); await page.press('#pick-time', 'Enter');
      assert.equal(await text('toast-time'), 'Planned for today, 4:07–4:52 PM');
      await page.click('#undo'); await page.click('#more'); await page.click('#soon-save');
      assert.match(await text('away'), /2:55 PM/);
      assert.match(await text('facts'), /Other reminders\s+Continue as usual/);
      await page.click('#jump'); assert.equal(await see('popup'), true);
    });
    await check('A short reminder cannot outlast the current session', async () => {
      await page.click('#scene-planned'); await page.click('#more');
      await page.fill('#soon-min', '20'); await page.click('#soon-save');
      assert.match(await text('soon-hint'), /ends at 3:00 PM/);
    });
    await check('Steps, partial time and no time', async () => {
      await page.click('#scene-step'); assert.match(await text('facts'), /for this step/);
      assert.equal(await text('start'), 'Start step');
      await page.click('#scene-tight');
      assert.equal(await text('later'), 'Later · 45 min at 4:15 PM');
      assert.match(await text('message'), /Only 45 of 90 minutes/);
      await page.click('#scene-none'); assert.equal(await text('later'), 'Later…');
      assert.match(await text('message'), /No free time before 3:30 PM/);
      await page.click('#later'); assert.equal(await see('pop'), true);
      assert.equal(await see('toast'), false);
    });
    await check('A failed save moves nothing', async () => {
      await page.check('#fail'); await page.click('#later');
      assert.equal(await see('popup'), true); assert.match(await text('message'), /Nothing moved/);
      await page.uncheck('#fail'); await page.click('#later'); await page.check('#fail');
      await page.click('#change'); await page.click('#toast-picker [data-i="0"]');
      assert.match(await text('pick-hint'), /still at 4:15 PM/);
      assert.equal(await text('toast-time'), 'Planned for today, 4:15–5:00 PM');
    });
    await check('Keyboard works from start to finish', async () => {
      await page.focus('#more'); await page.keyboard.press('Enter'); assert.equal(await see('pop'), true);
      await page.keyboard.press('Escape'); assert.equal(await see('pop'), false);
      assert.equal(await page.evaluate(() => document.activeElement.id), 'more');
      await page.focus('#later'); await page.keyboard.press('Enter');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'toast');
      await page.keyboard.press('Tab'); await page.keyboard.press('Enter');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'later');
    });
    await check('The current version keeps Snooze and Replan', async () => {
      await page.click('#mode-old'); assert.equal(await see('later'), false);
      assert.equal(await see('replan'), false); await page.click('#snooze');
      assert.match(await text('facts'), /Regular reminders pause too/);
      await page.click('#scene-planned'); await page.click('#replan');
      assert.match(await text('away'), /Calendar window opens/);
    });

    for (const scheme of ['light', 'dark']) for (const width of [1240, 800, 640, 390]) {
      await page.emulateMedia({ colorScheme: scheme }); await page.setViewportSize({ width, height: 900 });
      await page.click('#mode-new');
      for (const scene of ['regular', 'planned', 'step', 'tight', 'none']) {
        await page.click('#scene-' + scene);
        const label = `${scheme} ${width} ${scene}`;
        const fits = async part => {
          const bad = await page.evaluate(() => {
            const out = []; const w = document.documentElement.clientWidth;
            if (document.documentElement.scrollWidth > w) out.push('page scrolls sideways');
            const desk = document.querySelector('.desk').getBoundingClientRect();
            for (const el of document.querySelectorAll('.popup,.pop,.toast,.popup button,.toast button,.toast select')) {
              const r = el.getBoundingClientRect(); if (!r.width) continue;
              if (r.left < desk.left - 1 || r.right > desk.right + 1 || r.top < desk.top - 1 || r.bottom > desk.bottom + 1) out.push((el.id || el.className || el.textContent) + ' leaves the desktop');
              if (el.tagName === 'BUTTON' && el.scrollWidth > el.clientWidth + 1) out.push((el.id || el.textContent) + ' is clipped');
            }
            return out;
          });
          assert.deepEqual(bad, [], `${label} ${part}`);
        };
        await fits('popup');
        if (process.env.SHOTS && ['regular', 'tight'].includes(scene)) await page.screenshot({ path: `${process.env.SHOTS}/${scheme}-${width}-${scene}.png`, fullPage: width < 900 });
        await page.click(scene === 'none' ? '#later' : '#more'); await fits('other times');
        assert.ok(await page.evaluate(() => document.querySelector('.pop').getBoundingClientRect().top >= document.querySelector('.foot').getBoundingClientRect().top), label + ': the menu covers the reminder');
        if (process.env.SHOTS && scene === 'regular') await page.screenshot({ path: `${process.env.SHOTS}/${scheme}-${width}-menu.png`, fullPage: width < 900 });
        await page.keyboard.press('Escape');
        if (scene !== 'none') {
          await page.click('#later'); await page.evaluate(() => Promise.all(document.querySelector('#toast').getAnimations().map(a => a.finished))); await fits('confirmation');
          if (process.env.SHOTS && scene === 'regular') await page.screenshot({ path: `${process.env.SHOTS}/${scheme}-${width}-toast.png`, fullPage: width < 900 });
          await page.click('#change'); await fits('change');
        }
        passed++;
      }
    }
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} checks passed. No page errors or network requests.`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e.message); process.exit(1); });
