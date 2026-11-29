// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1240, height: 1000 } });
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    await page.clock.install();
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const text = sel => page.locator(sel).innerText();
    const see = sel => page.locator(sel).isVisible();
    const pop = act => page.click(`#popup [data-act=${act}]`);
    const now = act => page.click(`#now [data-act=${act}]`);
    const agree = async title => {
      assert.equal(await text('#dash-title'), title);
      if (await page.locator('#popup-title').count()) assert.equal(await text('#popup-title'), title);
    };
    const check = async (name, scene, fn) => {
      try { await page.mouse.move(2, 2); await page.click('#mode-new'); await page.click('#scene-' + scene); await fn(); passed++; }
      catch (e) { e.message = name + ': ' + e.message; throw e; }
    };

    await check('Each situation shows the same task on both screens', 'busy', async () => {
      const first = { busy: 'Finish lab report', late: 'Finish lab report', planned: 'Statistics practice',
        steps: 'Read submission requirements', quiet: 'Finish lab report', unset: 'Finish lab report' };
      for (const [scene, title] of Object.entries(first)) {
        await page.click('#scene-' + scene); await agree(title);
        assert.equal(await see('#popup'), !['quiet', 'unset'].includes(scene), scene);
        assert.equal(await page.locator('#now .primary').count(), 1);
        assert.equal(await page.locator('#next .row').count(), 3);
      }
    });
    await check('The reminder shows the task and actions, and hides editing', 'busy', async () => {
      assert.equal(await text('#popup-meta'), 'Due today, 6:00 PM · 45 min · 30% done');
      assert.deepEqual(await page.locator('#popup .acts button').evaluateAll(els => els.map(e => e.getAttribute('aria-label') || e.innerText.trim())),
        ['Edit', 'Shuffle', 'Later · 4:15 PM', 'More times', 'Start']);
      assert.equal(await page.locator('#popup .editor').count(), 0);
    });
    await check('Later moves both screens to the next task, and Undo restores both', 'busy', async () => {
      await pop('later');
      assert.match(await text('#toast'), /Planned for 4:15 PM/);
      assert.equal(await see('#popup'), false);
      assert.notEqual(await text('#dash-title'), 'Finish lab report');
      assert.match(await text('#later-today'), /Finish lab report[\s\S]*Planned 4:15 PM/);
      await page.click('#undo'); await agree('Finish lab report');
      assert.equal(await see('#popup'), true); assert.equal(await page.locator('#later-today').count(), 0);
    });
    await check('A postponed task returns at its planned time', 'busy', async () => {
      await now('later'); await page.click('[data-act=skip]');
      await agree('Finish lab report'); assert.match(await text('#popup-meta'), /Planned 4:15 PM–5:00 PM/);
      await pop('start'); assert.equal(await text('#companion [data-timer]'), '45:00');
    });
    await check('Planned times do not overlap', 'busy', async () => {
      await now('later');
      const second = await text('#dash-title');
      await page.click('#no-popup [data-act=show]'); await agree(second);
      assert.doesNotMatch(await text('#popup [data-act=later]'), / 4:\d\d PM/);
    });
    await check('In 15 min brings the task back, even in quiet hours', 'quiet', async () => {
      await now('menu'); await now('snooze');
      assert.notEqual(await text('#dash-title'), 'Finish lab report');
      await page.click('[data-act=skip]');
      await agree('Finish lab report'); assert.equal(await see('#popup'), true);
      assert.match(await text('#clock'), /3:15/);
    });
    await check('Opening another task keeps unsaved edits and marks them', 'busy', async () => {
      const row = n => page.locator('#next .rows > div').nth(n), duration = row(0).locator('[data-field=dur]');
      await row(0).locator('[data-act=edit]').click();
      const before = await duration.innerText();
      await duration.press('ArrowUp');
      const edited = await duration.innerText(); assert.notEqual(edited, before);
      await row(1).locator('[data-act=edit]').click();
      assert.match(await row(0).innerText(), /Unsaved/); assert.equal(await page.locator('#next .editor').count(), 1);
      await row(0).locator('[data-act=edit]').click();
      assert.equal(await duration.innerText(), edited);
      await row(0).locator('[data-act=cancel]').click();
      assert.doesNotMatch(await row(0).innerText(), /Unsaved/);
    });
    await check('Shuffle changes the task on both screens', 'busy', async () => {
      await pop('shuffle');
      const other = await text('#popup-title');
      assert.notEqual(other, 'Finish lab report'); await agree(other);
      assert.match(await text('#next'), /Finish lab report/);
    });
    await check('Edits stay drafts across screens until Save', 'busy', async () => {
      await pop('edit');
      await page.locator('#popup [data-field=dur]').press('ArrowUp');
      assert.equal(await page.locator('#popup [data-field=dur]').evaluate(el => el === document.activeElement), true);
      assert.match(await text('#dash-meta'), /50 min/);
      await pop('cancel'); assert.match(await text('#dash-meta'), /45 min/);
      await pop('edit'); await page.locator('#popup [data-field=progress]').fill('60');
      await page.locator('#popup [data-field=progress]').dispatchEvent('change');
      await pop('save');
      assert.match(await text('#popup-meta'), /60% done/); assert.match(await text('#dash-meta'), /60% done/);
    });
    await check('Scrolling over a value changes it; pointing at it does not', 'busy', async () => {
      await pop('edit'); await page.hover('#popup [data-field=dur]');
      assert.equal(await text('#popup [data-field=dur]'), '45 min');
      const before = await page.evaluate(() => scrollY);
      await page.mouse.wheel(0, -40); await page.waitForFunction(() => document.querySelector('#popup [data-field=dur]').textContent === '50 min');
      assert.equal(await page.evaluate(() => scrollY), before);
    });
    await check('Later and Start save open edits, and Undo keeps them', 'busy', async () => {
      await pop('edit'); await page.locator('#popup [data-field=dur]').press('ArrowUp');
      await pop('later'); await page.click('#undo');
      assert.match(await text('#popup-meta'), /50 min/);
      await pop('edit'); await page.locator('#popup [data-field=dur]').press('ArrowUp');
      await pop('start'); assert.equal(await text('#now [data-timer]'), '55:00');
    });
    await check('Priority edits change the ranking only after Save', 'late', async () => {
      await page.click('#now [data-act=edit]');
      await page.click('#now .map [data-i="0.25"][data-u="0.2"]');
      await agree('Finish lab report');
      await now('save'); await agree('Finish lab report');
      await pop('later'); await page.click('#no-popup [data-act=show]');
      assert.notEqual(await text('#popup-title'), 'Finish lab report'); await agree(await text('#popup-title'));
    });
    await check('The timer matches on both screens, and progress is asked for at the end', 'busy', async () => {
      await now('start');
      assert.equal(await text('#now-label'), 'Working on');
      assert.equal(await see('#popup'), false);
      await page.clock.runFor(61000);
      assert.equal(await text('#now [data-timer]'), '43:59');
      assert.equal(await text('#companion [data-timer]'), '43:59');
      await now('pause'); await page.clock.runFor(5000); assert.equal(await text('#now [data-timer]'), '43:59');
      await now('stop');
      await page.locator('#now [data-end]').fill('70'); await page.locator('#now [data-end]').dispatchEvent('change');
      await now('finish');
      assert.match(await text('#dash-meta'), /70% done/); assert.match(await text('.foot'), /1h 21m/);
    });
    await check('Finishing during a session can be undone with the timer paused', 'busy', async () => {
      await now('start'); await page.clock.runFor(60000); await now('done');
      assert.notEqual(await text('#dash-title'), 'Finish lab report'); assert.match(await text('.foot'), /1h 21m/);
      await page.click('#undo');
      await agree('Finish lab report'); assert.equal(await text('#now [data-timer]'), '44:00');
      assert.equal(await text('#now [data-act=pause]'), 'Resume'); assert.match(await text('.foot'), /1h 20m/);
    });
    await check('Starting another task keeps the time already worked', 'busy', async () => {
      await now('start'); await page.clock.runFor(120000);
      await page.click('#next [data-act=start] >> nth=0');
      assert.match(await text('.foot'), /1h 22m/); await agree(await text('#dash-title'));
      assert.equal(await page.locator('[data-timer]').count(), 2);
    });
    await check('Finishing a step shows the next one, and Undo returns to it', 'steps', async () => {
      assert.match(await text('#popup .kicker'), /Submit research proposal · Step 1 of 3/);
      assert.match(await text('#popup-meta'), /Big task due today, 7:00 PM/);
      await pop('done'); assert.equal(await text('#dash-title'), 'Draft the outline');
      await page.click('#undo'); await agree('Read submission requirements');
      for (let i = 0; i < 3; i++) await now('done');
      assert.equal(await text('#dash-title'), 'Submit research proposal');
    });
    await check('Planned sessions use their full length and do not show Shuffle', 'planned', async () => {
      assert.equal(await page.locator('#popup [data-act=shuffle]').count(), 0);
      await pop('start'); assert.equal(await text('#now [data-timer]'), '60:00');
    });
    await check('Quiet hours keep the next task visible and end on time', 'quiet', async () => {
      assert.match(await text('#status'), /Reminders resume at 4:00 PM/);
      await page.click('#no-popup [data-act=skip]');
      assert.equal(await see('#popup'), true); await agree(await text('#dash-title')); assert.equal(await text('#status'), '');
    });
    await check('With no reminder times, only planned reminders appear', 'unset', async () => {
      assert.match(await text('#status'), /Regular reminders won’t appear until you choose times/);
      await page.click('#status button'); assert.equal(await page.locator('#undo').count(), 0);
      await now('later'); await page.click('[data-act=skip]');
      await agree('Finish lab report'); assert.equal(await see('#popup'), true);
    });
    await check('Every task appears once, and late tasks are always counted', 'late', async () => {
      assert.match(await text('#all-toggle'), /All tasks · 9 · 4 late/);
      await page.click('#all-toggle');
      for (const by of ['list', 'due']) {
        await page.click(`[data-act=by][data-v=${by}]`);
        const names = await page.locator('.row .name').allInnerTexts();
        assert.equal(names.length, 8); assert.equal(new Set([...names, await text('#dash-title')]).size, 9);
      }
    });
    await check('Finishing the last task shows the all-done screen', 'clear', async () => {
      assert.equal(await see('#caught'), true); assert.equal(await see('#popup'), false);
      await page.click('#scene-busy');
      for (let i = 0; i < 9; i++) await now('done');
      assert.equal(await see('#caught'), true);
      await page.click('#undo'); assert.equal(await see('#now'), true);
    });
    await check('A removed button moves focus to the title, not another action', 'busy', async () => {
      await page.focus('#popup [data-act=start]'); await page.keyboard.press('Enter');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'popup-title');
      await page.keyboard.press('Enter'); assert.equal(await text('#now [data-act=pause]'), 'Pause');
      await page.click('#scene-busy'); await pop('menu'); await page.keyboard.press('Escape');
      assert.equal(await page.locator('#popup-menu').count(), 0);
    });
    await check('The message stays while you point at it, then closes', 'busy', async () => {
      await pop('later'); await page.hover('#toast'); await page.clock.runFor(20000); assert.equal(await see('#toast'), true);
      await page.mouse.move(2, 2); await page.clock.runFor(8100); assert.equal(await see('#toast'), false);
    });
    await check('The current app uses the same tasks, and Start needs an open row', 'late', async () => {
      await page.click('#mode-old');
      assert.equal(await text('#popup-title'), 'Finish lab report');
      assert.match(await text('#dashboard'), /Overdue · 4/);
      assert.equal(await page.locator('#dashboard [data-act=start]').count(), 0);
      await page.click('#dashboard [data-v="listlab"]');
      assert.equal(await page.locator('#dashboard [data-act=start]').count(), 1);
    });

    const why = '[data-why]', lab = 'Finish lab report';
    await check('The first three Laters save normally, and the fourth asks why', 'busy', async () => {
      await pop('later'); await page.click('[data-act=skip]');
      for (let i = 0; i < 2; i++) {
        await agree(lab); assert.doesNotMatch(await text('#popup-meta'), /Put off/);
        await pop('menu'); await pop('snooze'); assert.equal(await page.locator(why).count(), 0);
        await page.click('[data-act=skip]');
      }
      assert.match(await text('#popup-meta'), /Put off 3 times/);
      await pop('menu'); await pop('snooze');
      assert.match(await text('#popup-ask'), /put this off 3 times[\s\S]*procrastinating\?/);
    });
    await check('Later needs a reason, then shows it next time as plain text', 'putoff', async () => {
      const reason = '<b>不知道</b> which data & chart to use';
      await pop('later');
      assert.equal(await see('#popup'), true); assert.equal(await page.locator('#later-today').count(), 0);
      assert.equal((await text('#popup')).match(/3 times/g).length, 1, 'Show the count once');
      assert.match(await text('#popup-ask'), /To choose Later, write one sentence/);
      const confirm = page.locator('#popup [data-act=confirm]');
      assert.equal(await confirm.isDisabled(), true);
      await page.fill(why, '   '); assert.equal(await confirm.isDisabled(), true);
      await page.fill(why, reason); assert.equal(await confirm.innerText(), 'Later · 4:15 PM');
      await confirm.click(); assert.match(await text('#toast'), /Planned for 4:15 PM/);
      await page.click('[data-act=skip]');
      for (const area of ['#popup', '#now']) assert.equal(await text(area + ' .reason'), 'Last time: ' + reason);
      assert.match(await text('#popup-meta'), /Put off 4 times/);
      assert.equal(await page.locator('.reason b').count(), 0);
    });
    await check('Back and Escape keep the text without counting another Later', 'putoff', async () => {
      await page.focus('#popup [data-act=later]'); await page.keyboard.press('Enter');
      assert.equal(await page.evaluate(() => document.activeElement.matches('[data-why]')), true);
      await page.keyboard.type('Too tired'); await page.keyboard.press('Escape');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'popup-title');
      assert.match(await text('#popup-meta'), /Put off 3 times/);
      await now('later'); assert.equal(await page.inputValue('#now ' + why), 'Too tired');
      await now('back'); assert.equal(await page.locator(why).count(), 0);
      assert.match(await text('#dash-meta'), /Put off 3 times/);
    });
    await check('Undo takes back the Later and keeps the reason as a draft', 'putoff', async () => {
      await pop('later'); await page.fill(why, 'Waiting for data'); await pop('confirm');
      await page.click('#undo'); await agree(lab);
      assert.match(await text('#popup-meta'), /Put off 3 times/); assert.equal(await page.locator('.reason').count(), 0);
      await pop('later'); assert.equal(await page.inputValue(why), 'Waiting for data');
    });
    await check('A short delay from the Dashboard also asks', 'putoff', async () => {
      await now('menu'); await now('snooze');
      assert.equal(await page.locator('#popup-ask').count(), 0);
      await page.fill('#now ' + why, 'In class'); await now('confirm');
      assert.match(await text('#toast'), /Back at 3:15 PM/);
      await page.click('[data-act=skip]'); assert.match(await text('#popup-meta'), /Put off 4 times/);
    });
    await check('Cancel after Back keeps the original values, and confirming Later saves edits', 'putoff', async () => {
      await pop('edit'); await page.locator('#popup [data-field=dur]').press('ArrowUp');
      await pop('later'); await pop('back'); await pop('cancel');
      assert.match(await text('#popup-meta'), /45 min/);
      await pop('edit'); await page.locator('#popup [data-field=dur]').press('ArrowUp');
      await pop('later'); await page.fill(why, 'Busy'); await pop('confirm'); await page.click('#undo');
      assert.match(await text('#popup-meta'), /50 min/);
    });
    await check('Five minutes of work resets the count and can continue', 'putoff', async () => {
      await pop('later'); await pop('start');
      assert.equal(await text('#now [data-timer]'), '5:00');
      await page.clock.runFor(301000); assert.equal(await text('#now [data-act=more]'), 'Keep going · 40 min');
      await now('more'); assert.equal(await text('#now [data-timer]'), '40:00');
      await now('stop'); await now('finish');
      assert.doesNotMatch(await text('#dash-meta'), /Put off/); assert.match(await text('.foot'), /1h 25m/);
      await now('later'); assert.equal(await page.locator(why).count(), 0);
    });
    await check('Less than five minutes does not reset the count', 'putoff', async () => {
      await pop('start'); await page.clock.runFor(240000); await now('stop'); await now('finish');
      assert.match(await text('#dash-meta'), /Put off 3 times/);
    });
    await check('More progress resets the count, but Shuffle does not change it', 'putoff', async () => {
      await pop('shuffle'); assert.notEqual(await text('#popup-title'), lab);
      await page.click('#scene-putoff'); await pop('edit');
      await page.locator('#popup [data-field=progress]').fill('50');
      await page.locator('#popup [data-field=progress]').dispatchEvent('change');
      await pop('later'); assert.equal(await page.locator(why).count(), 0);
      await page.click('#undo'); assert.match(await text('#popup-meta'), /50% done/);
      assert.doesNotMatch(await text('#popup-meta'), /Put off/);
    });
    await check('Undoing Done restores the count', 'putoff', async () => {
      await now('done'); await page.click('#undo');
      assert.match(await text('#dash-meta'), /Put off 3 times/);
    });
    await check('Switching to another task closes the question and keeps its text', 'putoff', async () => {
      await pop('later'); await page.fill(why, 'Need help');
      await page.click('#next [data-act=start] >> nth=0');
      assert.equal(await page.locator(why).count(), 0);
      await now('done'); await now('later');
      assert.equal(await page.inputValue(why), 'Need help');
    });
    await check('The current app never asks', 'putoff', async () => {
      await page.click('#mode-old'); await pop('later');
      assert.equal(await page.locator(why).count(), 0); assert.match(await text('#toast'), /Planned/);
    });

    // Every situation, including long titles and open editors, in light and dark.
    const scenes = await page.locator('[data-act=scene]').evaluateAll(els => els.map(e => e.dataset.v));
    for (const colorScheme of ['light', 'dark']) for (const width of [1240, 800, 390]) {
      await page.emulateMedia({ colorScheme }); await page.setViewportSize({ width, height: 1000 });
      for (const mode of ['new', 'old']) for (const scene of scenes) {
        await page.click('#mode-' + mode); await page.click('#scene-' + scene);
        const fits = async label => assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
          `${label} scrolls sideways: ${mode} ${scene} ${width}`);
        await fits('Page');
        const shot = async name => { if (process.env.SHOTS) await page.screenshot({ path: path.join(process.env.SHOTS, `${mode}-${name}-${width}-${colorScheme}.png`), fullPage: true }); };
        await shot(scene);
        if (mode === 'new' && scene === 'putoff') {
          await pop('later'); await fits('Question');
          assert.deepEqual(await page.locator('#popup .primary').allInnerTexts(), ['Start for 5 min']);
          await shot('putoff-question');
          await page.fill(why, 'W'.repeat(300)); await pop('confirm');
          await page.click('[data-act=skip]'); await fits('Long reason');
          assert.ok(await page.locator('#popup .reason').evaluate(e => e.clientHeight <= 40 && e.title.length === 300), 'Long reasons use at most two lines'); await shot('putoff-next-time');
          await page.click('#scene-putoff');
        }
        if (mode === 'new' && scene !== 'clear') {
          await page.click('#all-toggle'); await fits('All tasks');
          if (await see('#popup')) await pop('edit'); else await now('edit');
          await fits('Editor');
          for (const area of ['#popup', '#now']) if (await see(area))
            assert.deepEqual(await page.locator(`${area} .primary`).allInnerTexts(), [scene === 'steps' ? 'Start step' : 'Start'], 'Start must be the only highlighted action');
          const small = await page.evaluate(() => [...document.querySelectorAll('.desk *')].filter(e => e.childNodes.length && [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim()) && parseFloat(getComputedStyle(e).fontSize) < 12).length);
          assert.equal(small, 0, 'Text smaller than 12 px');
          if (scene === 'late') await shot('late-open');
        }
      }
      // Text contrast, measured against the nearest solid background.
      for (const scene of ['late', 'putoff']) {
      await page.click('#mode-new'); await page.click('#scene-' + scene);
      if (scene === 'putoff') { await pop('later'); await page.fill(why, 'A reason'); }
      const low = await page.evaluate(() => {
        const rgb = c => (c.match(/[\d.]+/g) || []).map(Number), lum = c => { const [r, g, b] = c.map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
        return [...document.querySelectorAll('.desk *')].filter(e => [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim())).map(e => {
          let p = e, bg; while (p && !bg) { const c = rgb(getComputedStyle(p).backgroundColor); if (c[3] === undefined || c[3] === 1) bg = c; p = p.parentElement; }
          const [a, b] = [lum(rgb(getComputedStyle(e).color).slice(0, 3)), lum(bg)].sort((x, y) => y - x);
          return [e.textContent.trim().slice(0, 30), +((a + .05) / (b + .05)).toFixed(2)];
        }).filter(x => x[1] < 4.5);
      });
      assert.deepEqual(low, [], `Low contrast: ${scene} ${colorScheme} ${width}`);
      }
    }
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} flows passed; all situations checked at 3 widths in light and dark`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
