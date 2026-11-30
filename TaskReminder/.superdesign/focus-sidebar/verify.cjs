// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1240, height: 1240 } });
    page.setDefaultTimeout(4000);
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    await page.clock.install();
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const text = sel => page.locator(sel).first().innerText();
    const count = sel => page.locator(sel).count();
    const saved = () => page.evaluate(() => JSON.parse(localStorage.getItem('taskreminder-focus-sidebar-v1')).s);
    const isOpen = () => page.locator('#edge').evaluate(e => e.classList.contains('open'));
    const clicks = async () => +(await text('#clicks')), reminders = async () => +(await text('#log h2')).match(/\d+$/)[0];
    const skip = () => page.click('[data-act=skip]');
    const button = name => page.getByRole('button', { name, exact: true });
    const inEdge = name => page.locator('#edge').getByRole('button', { name, exact: true });
    const TODAY = '.day.today', day = n => page.locator(`.day[data-day="${n}"]`);
    const row = (id, place = 'day:1') => page.locator(`#edge [data-row="${id}"][data-place="${place}"]`);
    const rest = async () => { await page.mouse.move(1235, 5); };
    const hoverOpen = async () => { await page.locator('#handle').hover({ position: { x: 4, y: 44 } }); await page.clock.runFor(200); await page.waitForTimeout(260); };
    const centre = async loc => { const b = await loc.boundingBox(); return [b.x + b.width / 2, b.y + b.height / 2]; };
    // Drag with real pointer movement. Stops can include a tab to wait over.
    const drag = async (from, ...stops) => {
      const b = await from.boundingBox(); await page.mouse.move(b.x + 45, b.y + b.height / 2); await page.mouse.down();
      for (const stop of stops) {
        const [x, y] = Array.isArray(stop) ? stop : stop.hold ? await centre(stop.hold) : await centre(typeof stop === 'function' ? stop() : stop);
        await page.mouse.move(x - 3, y - 3, { steps: 4 }); await page.mouse.move(x, y, { steps: 2 });
        if (stop.hold) await page.clock.runFor(500);
      }
      await page.mouse.up(); await page.clock.runFor(10);
    };
    const timeSpot = minute => async () => { const b = await page.locator('#timeline').boundingBox(); return [b.x + 80, b.y + (minute - 480) / 780 * b.height]; };
    const check = async (name, scene, fn, pin = true) => {
      try {
        await rest();
        if (await page.locator('#pinned').isChecked()) await page.locator('#pinned').click();
        await page.click(`[data-act=scene][data-v=${scene}]`);
        if (pin) await page.locator('#pinned').click();
        await page.clock.runFor(300); await page.waitForTimeout(260); await fn(); passed++; // Wait for the opening animation.
      } catch (e) { e.message = name + ': ' + e.message; throw e; }
    };

    /* Opening without clicking */
    await check('Pointing opens and leaving closes, without clicks', 'day', async () => {
      assert.equal(await isOpen(), false);
      await page.locator('#handle').hover({ position: { x: 4, y: 44 } }); await page.clock.runFor(100); assert.equal(await isOpen(), false);
      await page.clock.runFor(100); assert.equal(await isOpen(), true); assert.equal(await clicks(), 0);
      await page.locator('.head').hover({ position: { x: 200, y: 20 } }); await page.clock.runFor(3000); assert.equal(await isOpen(), true);
      await rest(); await page.clock.runFor(300); assert.equal(await isOpen(), true); await page.clock.runFor(120); assert.equal(await isOpen(), false);
    }, false);
    await check('Brushing past the edge does not open it', 'day', async () => {
      await page.locator('#handle').hover({ position: { x: 4, y: 44 } }); await page.clock.runFor(90); await rest(); await page.clock.runFor(1000);
      assert.equal(await isOpen(), false);
    }, false);
    await check('The morning view opens once, closes by itself and keeps typing in the other app', 'day', async () => {
      await page.click('#notes'); await page.evaluate(() => { document.querySelector('[data-act=morning]').click(); });
      assert.equal(await isOpen(), true); assert.equal(await page.evaluate(() => document.activeElement.id), 'notes');
      await page.keyboard.type('abc'); assert.match(await page.inputValue('#notes'), /abc/);
      await page.clock.runFor(8100); assert.equal(await isOpen(), false);
      await skip(); await page.clock.runFor(500); assert.equal(await isOpen(), false, 'It must not reopen the same day'); assert.equal(await clicks(), 0);
    }, false);
    await check('Using the sidebar keeps typing in the other app', 'day', async () => {
      await page.click('#notes'); await hoverOpen();
      await row('labor').hover(); await row('labor').locator('.pill').click(); await page.keyboard.type('1');
      await row('question').locator('.round').click(); await page.keyboard.type('2');
      await row('labor').locator('.title').click(); assert.equal(await count('.sheet'), 1); await page.keyboard.type('3');
      assert.match(await page.inputValue('#notes'), /1[\s\S]*2[\s\S]*3|123/);
      await page.keyboard.press('Escape'); assert.equal(await count('.sheet'), 0); assert.equal(await page.evaluate(() => document.activeElement.id), 'notes');
      await page.locator('#handle').dispatchEvent('mousedown'); assert.equal(await page.evaluate(() => document.activeElement.id), 'notes');
    }, false);
    await check('It stays open while editing, then closes when you click elsewhere', 'day', async () => {
      await hoverOpen(); await row('labor').locator('.title').click(); await rest(); await page.clock.runFor(2000); assert.equal(await isOpen(), true);
      await page.mouse.click(900, 900); assert.equal(await isOpen(), false);
      await hoverOpen(); await page.click('#find'); await rest(); await page.clock.runFor(2000); assert.equal(await isOpen(), true);
      await page.keyboard.press('Escape'); await page.clock.runFor(500); assert.equal(await isOpen(), false);
    }, false);

    /* Planning through use */
    await check('Today is ready with no clicks, and nothing is saved as a choice', 'morning', async () => {
      const rows = (await page.locator(`${TODAY} .row`).evaluateAll(els => els.map(e => e.dataset.row)));
      assert.deepEqual(rows, ['question', 'resume', 'labor', 'books', 'reflection', 'econ']);
      assert.equal(await count(`${TODAY} .suggested`), 5); assert.match(await text('#total'), /2h 40m of your usual 3h/);
      const state = await saved(); assert.deepEqual(state.days[1], []); assert.deepEqual(state.weeks[0], ['proposal']); assert.equal(await clicks(), 0);
      assert.equal(await page.locator('#edge').getByText(/Use this plan|Save plan|Plan your day/).count(), 0);
    });
    await check('With no choices at all, reminders stay limited and the session appears', 'morning', async () => {
      for (const [time, what] of [['10:00 AM', /Suggested for today/], ['2:00 PM', /Planned 2:00 PM/], ['3:00 PM', /Suggested for today/]]) {
        await skip(); while (!(await text('#clock')).includes(time)) await skip();
        assert.match(await text('#popup'), what);
        if (time === '2:00 PM') await page.locator('#popup').getByRole('checkbox').click(); else await button('Not now').click();
        assert.equal(await count('#popup'), 0);
      }
      assert.equal(await reminders(), 3); assert.match(await text('[data-act=skip]'), /Tomorrow 8:00 AM/);
      assert.deepEqual((await saved()).days[1], [], 'Dismissed suggestions do not become choices');
    });
    await check('Start, finish and schedule each make a suggestion part of the plan without moving it', 'morning', async () => {
      const order = () => page.locator(`${TODAY} .row`).evaluateAll(els => els.filter(e => e.dataset.row).map(e => e.dataset.row)), before = await order();
      await row('books').hover(); await row('books').locator('.pill').click();
      assert.deepEqual(await order(), before); assert.match(await row('books').innerText(), /✓ 9 AM/); assert.deepEqual((await saved()).days[1], ['books']);
      await page.click('#now [data-act=start]');
      assert.deepEqual(await order(), before); assert.deepEqual((await saved()).days[1], ['question', 'books']);
      await row('labor').locator('.round').click(); const state = await saved();
      assert.deepEqual(state.days[1], ['question', 'labor', 'books']); assert.equal(state.tasks.labor.doneAt, state.now);
      assert.equal(await clicks(), 3); assert.equal(await count(`${TODAY} .suggested`), 2);
    });
    await check('Acting on an unfinished weekly priority keeps it this week', 'morning', async () => {
      assert.equal(await row('resume', 'week:0').evaluate(e => e.classList.contains('suggested')), true);
      await row('resume').locator('[data-act=start]').click();
      assert.deepEqual((await saved()).weeks[0], ['proposal', 'resume']); assert.equal(await row('resume', 'week:0').evaluate(e => e.classList.contains('suggested')), false);
    });
    await check('× leaves a task out of Today, and Undo restores it', 'morning', async () => {
      const before = await page.locator(`${TODAY} .row`).evaluateAll(els => els.map(e => e.dataset.row));
      await row('labor').hover(); await row('labor').locator('[data-act=leave]').click();
      assert.equal(await row('labor').count(), 0); assert.match(await text('#total'), /2h 5m/); assert.equal(await count('#popup'), 0);
      await page.locator('#foot').getByText('Undo').click();
      assert.deepEqual(await page.locator(`${TODAY} .row`).evaluateAll(els => els.map(e => e.dataset.row)), before);
      await row('books').hover(); await row('books').locator('[data-act=leave]').click();
      assert.match(await row('books', 'due').innerText(), /2d late/, 'Late work stays visible');
      await row('books', 'due').hover(); await row('books', 'due').locator('[data-act=to-today]').click(); assert.deepEqual((await saved()).days[1], ['books']);
    });
    await check('A full day adds no optional suggestions and can be cleared by dragging', 'full', async () => {
      assert.equal(await count(`${TODAY} .suggested`), 0); assert.match(await text('#total'), /5h 10m/); assert.equal(await page.locator('#total').evaluate(e => e.classList.contains('warn')), true);
      assert.equal(await row('books', 'due').count(), 1);
      await drag(row('slides'), day(3)); assert.match(await text('#total'), /3h 40m/); assert.deepEqual((await saved()).days[3], ['slides']);
      assert.equal(await day(3).locator('[data-row=slides]').count(), 1);
    });
    await check('A task already scheduled for another day is not suggested today', 'sunday', async () => {
      assert.equal(await row('gre', 'day:6').count(), 0, 'A session next week counts too');
      await page.click('[data-act=scene][data-v=morning]');
      assert.equal(await row('gre').count(), 0); assert.match(await row('gre', 'week:0').innerText(), /✓ Thu 4 PM/);
    });

    /* Dragging */
    await check('Dragging moves tasks between days, and warns after a deadline', 'morning', async () => {
      await drag(row('labor'), day(2)); let state = await saved();
      assert.deepEqual(state.days[2], ['labor']); assert.equal(await row('labor').count(), 0); assert.match(await text('#foot'), /Planned for Wednesday/);
      await drag(row('labor', 'day:2'), page.locator(TODAY)); state = await saved();
      assert.deepEqual(state.days[2], []); assert.deepEqual(state.days[1], ['labor']);
      await drag(row('reflection'), day(2)); assert.match(await text('#foot'), /after its deadline/); assert.equal((await saved()).tasks.reflection.day, 1, 'The deadline does not change');
    });
    await check('Dragging inside Today changes what comes first', 'day', async () => {
      assert.equal(await text('#now-title'), 'Choose a research question');
      await drag(row('labor'), row('question')); assert.equal(await text('#now-title'), 'Read one paper on labor markets'); assert.deepEqual((await saved()).days[1], ['labor', 'question']);
      await page.locator('#foot').getByText('Undo').click(); assert.equal(await text('#now-title'), 'Choose a research question');
    });
    await check('Dragging a weekly priority to a day plans its next step and keeps the priority', 'morning', async () => {
      await drag(row('proposal', 'week:0'), day(3)); const state = await saved();
      assert.deepEqual(state.days[3], ['question']); assert.deepEqual(state.weeks[0], ['proposal']); assert.equal(state.tasks.proposal.day, 43);
    });
    await check('Dragging to This Week takes a task out of Today', 'morning', async () => {
      await drag(row('labor'), page.locator('#week')); const state = await saved();
      assert.deepEqual(state.weeks[0], ['proposal', 'labor']); assert.equal(await row('labor').count(), 0);
    });
    await check('Holding over Next opens it for dropping', 'morning', async () => {
      await drag(row('labor'), { hold: page.locator('[data-act=week-tab][data-v="1"]') }, () => page.locator('#week-list'));
      assert.deepEqual((await saved()).weeks[7], ['labor']); assert.match(await text('#week-list'), /Read one paper/);
    });
    await check('One drag onto Calendar sets an exact time', 'morning', async () => {
      const spot = {};
      const b = await row('labor').boundingBox(); await page.mouse.move(b.x + 45, b.y + 14); await page.mouse.down();
      const [tx, ty] = await centre(page.locator('[data-act=tab][data-v=calendar]')); await page.mouse.move(tx - 4, ty, { steps: 5 }); await page.mouse.move(tx, ty); await page.clock.runFor(500);
      assert.equal(await count('#timeline'), 1); const [x, y] = await timeSpot(17 * 60 + 4)(); await page.mouse.move(x, y - 20, { steps: 4 }); await page.mouse.move(x, y, { steps: 2 });
      assert.match(await text('#preview'), /5:00 PM Read one paper/); await page.mouse.up(); await page.clock.runFor(10);
      const block = (await saved()).blocks.find(x => x.task === 'labor'); assert.equal(block.start, 1440 + 17 * 60); assert.equal(block.len, 45); assert.equal(await clicks(), 1);
      // Move the same session without adding another.
      const slot = await page.locator('.slot', { hasText: 'Read one paper' }).boundingBox(); await page.mouse.move(slot.x + 30, slot.y + 8); await page.mouse.down();
      const [x2, y2] = await timeSpot(15 * 60 + 2)(); await page.mouse.move(x2, y2 - 10, { steps: 5 }); await page.mouse.move(x2, y2 + 8);
      assert.match(await text('#preview'), /3:00 PM Read one paper/, 'The session keeps its place under the pointer'); await page.mouse.up(); await page.clock.runFor(10);
      const all = (await saved()).blocks.filter(x => x.task === 'labor'); assert.equal(all.length, 1); assert.equal(all[0].start, 1440 + 15 * 60);
      assert.equal(await count('.sheet'), 0, 'Dropping must not also click');
    });
    await check('Dragging past an edge does not scroll, but holding there does', 'day', async () => {
      const b = await row('labor').boundingBox(), list = await page.locator('#days').boundingBox(), top = () => page.locator('#days').evaluate(e => e.scrollTop), before = await top();
      await page.mouse.move(b.x + 45, b.y + 14); await page.mouse.down();
      await page.mouse.move(list.x + 120, list.y + list.height - 8, { steps: 8 }); await page.clock.runFor(200); assert.equal(await top(), before);
      await page.mouse.move(list.x + 120, list.y + list.height - 90); await page.clock.runFor(1000); assert.equal(await top(), before);
      await page.mouse.move(list.x + 120, list.y + list.height - 8); await page.clock.runFor(900); assert.ok(await top() > before + 40);
      const moved = await top(); await page.mouse.up(); await page.clock.runFor(500); assert.ok(Math.abs(await top() - moved) < 2, 'Scrolling stops on drop');
    });
    await check('Cancelled and invalid drags change nothing', 'day', async () => {
      const before = await saved(), b = await row('labor').boundingBox();
      await page.mouse.move(b.x + 45, b.y + 14); await page.mouse.down(); const [x, y] = await centre(day(2)); await page.mouse.move(x, y, { steps: 5 });
      assert.equal(await count('.ghost'), 1); await page.keyboard.press('Escape'); assert.equal(await count('.ghost'), 0); await page.mouse.up();
      await drag(row('labor'), day(0)); await drag(row('labor'), page.locator('#notes'));
      const after = await saved(); assert.deepEqual([after.days, after.weeks, after.blocks], [before.days, before.weeks, before.blocks]); assert.equal(await count('.over'), 0);
    });
    await check('The sidebar stays open while dragging outside it', 'day', async () => {
      await hoverOpen(); const b = await row('labor').boundingBox(); await page.mouse.move(b.x + 45, b.y + 14); await page.mouse.down();
      await page.mouse.move(900, 900, { steps: 5 }); await page.clock.runFor(2000); assert.equal(await isOpen(), true);
      await page.mouse.up(); await page.clock.runFor(500); assert.equal(await isOpen(), false);
    }, false);

    /* Scheduling, matching the approved edge panel */
    await check('One click schedules, double-clicking does it once, and Change moves the same session', 'day', async () => {
      const height = (await row('labor').boundingBox()).y; await row('labor').hover(); assert.match(await row('labor').locator('.pill').innerText(), /^\+ /);
      assert.equal((await row('labor').boundingBox()).y, height, 'Rows do not move');
      await row('labor').locator('.pill').dblclick(); assert.equal((await saved()).blocks.filter(b => b.task === 'labor').length, 1); assert.equal(await count('.sheet'), 0);
      await page.locator('#foot').getByText('Change').click(); assert.match(await text('.sheet'), /Move /);
      await page.locator('.sheet [data-act=plan]').nth(1).click(); assert.equal((await saved()).blocks.filter(b => b.task === 'labor').length, 1);
      await row('labor').locator('.time').click(); await page.locator('.sheet [data-act=unplan]').click(); assert.equal((await saved()).blocks.filter(b => b.task === 'labor').length, 0);
      assert.equal(await row('labor').count(), 1, 'Removing the session keeps the task in Today');
    });
    await check('A time names its day unless it is on that row’s day', 'morning', async () => {
      assert.match(await page.locator(`${TODAY} [data-row=econ]`).innerText(), /✓ 2 PM/);
      assert.match(await day(4).locator('[data-row=econ]').innerText(), /due 5 PM\s*✓ Tue(?! 2 PM)/);
      assert.match(await day(3).locator('[data-row=gre]').innerText(), /✓ 4 PM/);
    });
    await check('Custom times are checked, and another session is a separate choice', 'day', async () => {
      await row('labor').locator('.title').click(); await page.fill('[data-custom=time]', '08:30'); await page.click('[data-act=plan-custom]'); assert.match(await text('#time-error'), /hasn’t passed/);
      await page.fill('[data-custom=time]', '18:00'); await page.click('[data-act=plan-custom]'); assert.equal((await saved()).blocks.find(b => b.task === 'labor').start, 1440 + 1080);
      await row('labor').locator('.time').click(); await page.click('[data-act=add-time]'); await page.fill('[data-custom=time]', '19:30'); await page.click('[data-act=plan-custom]');
      assert.equal((await saved()).blocks.filter(b => b.task === 'labor').length, 2);
    });

    /* Everything else in the sidebar */
    await check('Task details cover days, weeks, deadlines, progress and steps', 'day', async () => {
      await row('labor').locator('.title').click();
      await page.click('[data-act=set-tomorrow]'); await page.click('[data-act=set-next]');
      let state = await saved(); assert.deepEqual(state.days[2], ['labor']); assert.deepEqual(state.weeks[7], ['labor']); assert.ok(state.days[1].includes('labor'), 'Each choice is independent');
      await page.locator('[data-field=day]').focus(); await page.keyboard.press('ArrowUp'); await page.locator('[data-field=dur]').focus(); await page.keyboard.press('ArrowUp');
      assert.equal((await saved()).tasks.labor.dur, 35, 'Edits wait for Done'); await page.keyboard.press('Escape'); assert.equal((await saved()).tasks.labor.day, null);
      await row('labor').locator('.title').click(); await page.hover('[data-field=dur]'); assert.equal(await text('[data-field=dur]'), '35 min'); await page.mouse.wheel(0, -40);
      await page.waitForFunction(() => document.querySelector('[data-field=dur]').textContent === '40 min');
      await page.locator('[data-progress]').fill('50'); await page.click('[data-act=done-sheet]'); state = await saved(); assert.equal(state.tasks.labor.dur, 40); assert.equal(state.tasks.labor.progress, 50);
      await row('proposal', 'week:0').locator('.title').click(); assert.equal(await count('.steps label'), 3); await page.locator('.steps label').first().click();
      assert.equal((await saved()).tasks.question.done, true); assert.match(await text('.sheet'), /1\/3 steps/);
    });
    await check('A priority’s next step can be added to Today in one click', 'full', async () => {
      await page.click('[data-act=scene][data-v=day]'); await row('question').locator('.round').click();
      await row('proposal', 'week:0').hover(); await inEdge('Add Find three relevant papers to Today').click();
      const state = await saved(); assert.ok(state.days[1].includes('papers')); assert.deepEqual(state.weeks[0], ['proposal']); assert.equal(state.tasks.proposal.day, 43);
    });
    await check('Pointing shows other tasks; typing finds, adds and creates tasks', 'day', async () => {
      assert.equal(await page.locator('#results').isVisible(), false);
      await page.hover('#find'); await page.clock.runFor(200); assert.equal(await page.locator('#results').isVisible(), true); assert.equal(await clicks(), 0);
      const n = +(await text('#others')).match(/\d+/)[0]; assert.equal(await count('#results .row'), n); assert.ok(n > 0);
      await page.click('#find'); await page.keyboard.type('outline'); assert.equal(await count('#results [data-row=outline]'), 1);
      await row('outline', 'other').locator('.title').click(); assert.equal(await count('.sheet'), 1, 'A result opens its details'); assert.equal((await saved()).tasks.outline.done, false);
      await page.click('[data-act=cancel-sheet]'); await page.click('#find');
      await page.keyboard.press('Enter'); assert.ok((await saved()).days[1].includes('outline')); assert.equal(await page.evaluate(() => document.activeElement.id), 'find');
      await page.keyboard.type('给教授写邮件 <b>'); await page.keyboard.press('Enter');
      const state = await saved(), id = state.days[1].at(-1); assert.equal(state.tasks[id].title, '给教授写邮件 <b>'); assert.equal(await count('.title b'), 0);
    });
    await check('Every unfinished task can be reached from the sidebar', 'morning', async () => {
      for (const scene of ['morning', 'day', 'full', 'sunday']) {
        await page.click(`[data-act=scene][data-v=${scene}]`); await rest();
        const visible = new Set(await page.locator('#edge [data-row]').evaluateAll(els => els.map(e => e.dataset.row)));
        await page.hover('#find'); await page.clock.runFor(200);
        for (const id of await page.locator('#results [data-row]').evaluateAll(els => els.map(e => e.dataset.row))) visible.add(id);
        const tasks = Object.values((await saved()).tasks).filter(t => !t.done && !t.parent);
        for (const t of tasks) assert.ok(visible.has(t.id) || t.steps.some(x => visible.has(x)), `${scene}: ${t.id}`);
        await rest(); await page.clock.runFor(500);
      }
    });
    await check('The timer, progress and +time controls stay in the sidebar', 'morning', async () => {
      await page.click('#now [data-act=start]'); assert.equal(await text('#now [data-clock]'), '30:00'); assert.equal(await text('#companion [data-clock]'), '30:00');
      await page.clock.runFor(61000); assert.equal(await text('#now [data-clock]'), '28:59');
      await page.click('[data-act=pause]'); await page.clock.runFor(5000); assert.equal(await text('#now [data-clock]'), '28:59');
      await page.click('[data-act=stop]'); await page.locator('[data-end]').fill('100'); await page.click('[data-act=finish]'); assert.equal((await saved()).tasks.question.done, true);
    });

    /* Days */
    await check('Today is centered, and unfinished tasks are never hidden', 'day', async () => {
      const offset = () => page.evaluate(() => { const a = document.querySelector('#days').getBoundingClientRect(), b = document.querySelector('.today').getBoundingClientRect(); return { a: a.top + a.height / 2 - (b.top + b.height / 2), fits: b.top >= a.top - 1 && b.bottom <= a.bottom + 1 }; });
      let o = await offset(); assert.ok(Math.abs(o.a) < 2 && o.fits);
      const heights = await page.locator('.day:not(.today)').evaluateAll(els => els.map(e => Math.round(e.getBoundingClientRect().height))); assert.equal(new Set(heights).size, 1); assert.ok(heights[0] >= 57);
      for (let i = 0; i < 12; i++) { await page.click('#find'); await page.keyboard.type('Extra ' + i); await page.keyboard.press('Enter'); }
      await page.keyboard.press('Escape'); const shown = await count(`${TODAY} .row:not(.done)`); assert.ok(shown >= 14);
    });
    await check('Pointing at a crowded day shows everything until the sidebar closes', 'morning', async () => {
      for (const id of ['books', 'resume', 'labor']) await drag(row(id), day(2));
      const before = await day(2).locator('.row').count(); assert.ok(before < 3);
      await rest(); await day(2).hover(); await page.clock.runFor(300); await day(3).hover(); await page.clock.runFor(600); assert.equal(await day(2).locator('.row').count(), before, 'Moving away cancels it');
      await day(2).hover(); await page.clock.runFor(400); assert.equal(await day(2).locator('.row').count(), before); await page.clock.runFor(200);
      assert.equal(await day(2).locator('.row').count(), 3); await rest(); await page.clock.runFor(500); assert.equal(await day(2).locator('.row').count(), 3);
    });
    await check('Past days show finished work, which can be reopened', 'day', async () => {
      assert.match(await day(0).innerText(), /Submit lab notes[\s\S]*Book a study room/); assert.equal(await day(0).locator('[data-act=start]').count(), 0);
      await day(0).locator('.round').first().click(); assert.equal((await saved()).tasks.lab.done, false);
    });
    await check('Calendar is one hover-free click away and shows unscheduled tasks', 'day', async () => {
      await page.click('[data-act=tab][data-v=calendar]'); assert.match(await text('#timeline'), /2 PM Review ECON 400/); assert.match(await text('#week'), /Drag to a time[\s\S]*Choose a research question/);
      await drag(page.locator('#week [data-row=question]'), await timeSpot(16 * 60 + 3)()); assert.equal((await saved()).blocks.find(b => b.task === 'question').start, 1440 + 960);
      await inEdge('Next day').click(); assert.match(await text('#cal-title'), /Wed, Dec 2/);
      await page.locator('.slot.event').first().waitFor();
    });

    /* New days and weeks */
    await check('Ignored suggestions do not pile up, and unfinished choices come back as suggestions', 'day', async () => {
      await page.click('[data-act=morning]'); const state = await saved();
      assert.deepEqual(state.days[2] || [], []); assert.ok(state.suggested.includes('labor') && state.suggested.includes('question'));
      assert.ok(+(await text('#total')).match(/^(\d)h/)[1] < 3 || /^3h of/.test(await text('#total')), 'Suggestions fit');
      await page.click('[data-act=morning]'); assert.match(await text('#total'), /of your usual 3h/); assert.equal(await page.locator('#total').evaluate(e => e.classList.contains('warn')), false);
    });
    await check('Tasks dragged to tomorrow become part of tomorrow’s plan', 'morning', async () => {
      await drag(row('labor'), day(2)); await page.click('[data-act=morning]');
      assert.equal(await row('labor', 'day:2').evaluate(e => e.classList.contains('suggested')), false);
    });
    await check('A missed session returns the next morning', 'morning', async () => {
      await page.click('[data-act=morning]'); assert.ok((await saved()).order.includes('econ')); assert.equal((await saved()).why.econ, 'Missed session');
    });
    await check('Next week needs no planning step, but every priority can still be changed', 'sunday', async () => {
      await page.click('[data-act=week-tab][data-v="1"]');
      assert.deepEqual(await page.locator('#week-list .row').evaluateAll(els => els.map(e => e.dataset.row)), ['gre', 'proposal', 'resume']);
      assert.equal(await count('#week-list .suggested'), 2); assert.equal((await saved()).weeks[7], undefined);
      assert.equal(await row('gre', 'week:7').locator('[data-act=leave]').count(), 0, 'Long-term goals come from their own plan');
      await row('resume', 'week:7').hover(); await row('resume', 'week:7').locator('[data-act=leave]').click();
      await page.click('#find'); await page.keyboard.type('presentation'); await rest(); await drag(page.locator('#results [data-row=slides]'), page.locator('#week-list'));
      assert.deepEqual((await saved()).weeks[7], ['slides']);
      await page.click('[data-act=monday]'); assert.deepEqual(await page.locator('#week-list .row').evaluateAll(els => els.map(e => e.dataset.row)), ['slides', 'gre', 'proposal']);
      const order = (await saved()).order; assert.ok(order.includes('slides') || order.includes('papers')); assert.equal(await count('#popup'), 0);
    });
    await check('Reopening keeps the plan and pauses the timer', 'morning', async () => {
      await page.click('#now [data-act=start]'); await page.clock.runFor(60000); await page.click('[data-act=reopen]'); await page.waitForLoadState();
      await page.locator('#pinned').click(); assert.equal(await text('#now [data-act=pause]'), 'Resume'); assert.equal(await text('#now [data-clock]'), '29:00'); assert.deepEqual((await saved()).days[1], ['question']);
    });

    /* Reminders */
    await check('Changing the plan or finishing work does not bring up another task', 'morning', async () => {
      await skip(); assert.match(await text('#popup'), /Suggested for today/); await button('Not now').click();
      await row('labor').hover(); await row('labor').locator('[data-act=leave]').click(); assert.equal(await count('#popup'), 0);
      await page.click('#now [data-act=start]'); await page.clock.runFor(6 * 60000); await page.click('[data-act=stop]'); await page.click('[data-act=finish]');
      assert.equal(await count('#popup'), 0); assert.equal(await reminders(), 1);
    });
    await check('Without Availability, only the planned session appears', 'morning', async () => {
      await page.locator('#availability').click(); await skip(); assert.match(await text('#popup'), /Planned 2:00 PM/); assert.equal(await reminders(), 1);
    });
    await check('Choosing Later on a suggestion schedules it and saves the choice', 'morning', async () => {
      await skip(); await page.click('#popup [data-act=later]'); const state = await saved();
      assert.deepEqual(state.days[1], ['question']); assert.equal(state.blocks.filter(b => b.task === 'question').length, 1); assert.equal(state.tasks.proposal.laters, 1);
      await page.locator('#foot').getByText('Undo').click(); assert.deepEqual((await saved()).days[1], []); assert.equal(await text('#popup-title'), 'Choose a research question');
    });
    await check('The fourth Later asks why, and Not today keeps the weekly priority', 'putoff', async () => {
      await page.click('#popup [data-act=later]'); assert.match(await text('#ask'), /put this off 3 times[\s\S]*procrastinating/); assert.equal(await page.locator('[data-act=confirm-later]').isDisabled(), true);
      await page.keyboard.type('Need data'); assert.equal(await page.locator('[data-act=confirm-later]').isDisabled(), false);
      await page.click('[data-act=not-today]'); const state = await saved();
      assert.ok(!state.days[1].includes('question')); assert.deepEqual(state.weeks[0], ['proposal']); assert.equal(state.tasks.proposal.laters, 3); assert.equal(await count('#popup'), 0); assert.equal(await row('question').count(), 0);
    });

    /* Keyboard */
    await check('Every action works from the keyboard', 'day', async () => {
      const press = async (loc, key = 'Enter') => { await loc.focus(); await page.keyboard.press(key); };
      await press(page.locator('#handle')); assert.equal(await isOpen(), true); assert.equal(await page.evaluate(() => document.activeElement.id), 'now-title');
      await row('labor').locator('.round').focus(); await page.keyboard.press('Tab'); await page.keyboard.press('Tab');
      assert.equal(await page.evaluate(() => document.activeElement.className), 'pill tool'); assert.equal(await row('labor').locator('.pill').evaluate(e => getComputedStyle(e).opacity), '1');
      await page.keyboard.press('Enter'); assert.match(await row('labor').innerText(), /✓/); assert.equal(await page.evaluate(() => document.querySelector('#edge').contains(document.activeElement)), true);
      await press(row('labor').locator('.title')); assert.equal(await page.evaluate(() => document.activeElement.id), 'sheet-title');
      await press(page.locator('[data-act=first]')); assert.equal((await saved()).order[0], 'labor');
      await press(page.locator('[data-act=set-tomorrow]')); await press(page.locator('[data-act=set-week]')); const state = await saved(); assert.deepEqual(state.days[2], ['labor']); assert.ok(state.weeks[0].includes('labor'));
      await page.keyboard.press('Escape'); assert.equal(await count('.sheet'), 0); assert.equal(await page.evaluate(() => document.activeElement.className), 'title');
      await page.keyboard.press('Escape'); assert.equal(await isOpen(), false); assert.equal(await page.evaluate(() => document.activeElement.id), 'handle');
    }, false);

    /* Layout */
    const inspect = async name => {
      const info = await page.evaluate(() => {
        const rgb = c => (c.match(/[\d.]+/g) || []).map(Number), lum = c => { const [r, g, b] = c.map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
        const texts = [...document.querySelectorAll('body *')].filter(e => e.checkVisibility() && !['SCRIPT', 'STYLE', 'OPTION'].includes(e.tagName) && [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim()));
        const low = texts.map(e => { let p = e, bg; while (p && !bg) { const c = rgb(getComputedStyle(p).backgroundColor); if (getComputedStyle(p).backgroundColor.startsWith('rgb') && (c.length === 3 || c[3] === 1)) bg = c; p = p.parentElement; }
          const [a, b] = [lum(rgb(getComputedStyle(e).color).slice(0, 3)), lum((bg || [255, 255, 255]).slice(0, 3))].sort((x, y) => y - x); return [e.textContent.trim().slice(0, 30), +((a + .05) / (b + .05)).toFixed(2)]; }).filter(x => x[1] < 4.5);
        const edge = document.querySelector('#edge');
        return { wide: document.documentElement.scrollWidth > innerWidth, small: texts.filter(e => parseFloat(getComputedStyle(e).fontSize) < 11).map(e => e.textContent.trim().slice(0, 30)), low,
          circles: [...edge.querySelectorAll('.round')].filter(e => e.offsetWidth !== 15 || e.offsetHeight !== 15).length,
          edgeWide: edge.scrollWidth > edge.clientWidth + 1, primary: edge.querySelectorAll('.btn.primary').length,
          rows: [...edge.querySelectorAll('.row')].filter(e => e.scrollWidth > e.clientWidth + 1).map(e => e.innerText) };
      });
      const names = await page.locator('#edge .row .title').evaluateAll(els => els.filter(e => e.offsetWidth < 48 && e.scrollWidth > e.offsetWidth).map(e => e.textContent));
      assert.deepEqual(names, [], 'Task names are too short: ' + name);
      assert.deepEqual(info.low, [], 'Low contrast: ' + name); assert.deepEqual(info.small, [], 'Text under 11 px: ' + name); assert.equal(info.wide, false, 'Scrolls sideways: ' + name);
      assert.equal(info.circles, 0, 'Completion circles changed size: ' + name); assert.equal(info.edgeWide, false, 'Sidebar too wide: ' + name); assert.deepEqual(info.rows, [], 'Row overflow: ' + name); assert.ok(info.primary <= 1, 'Too many highlighted buttons: ' + name);
      if (process.env.SHOTS) await page.screenshot({ path: path.join(process.env.SHOTS, name + '.png'), fullPage: true });
    };
    await rest(); if (!(await page.locator('#pinned').isChecked())) await page.locator('#pinned').click();
    for (const colorScheme of ['light', 'dark']) for (const [width, panel] of [[1240, 320], [1240, 360], [1240, 248], [820, 320], [390, 320]]) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' }); await page.setViewportSize({ width, height: 1240 });
      await page.evaluate(w => { document.getElementById('edge').style.width = `min(${w}px, calc(100% - 16px))`; }, panel);
      const tag = `${width}-${panel}-${colorScheme}`;
      for (const scene of ['morning', 'day', 'full', 'putoff', 'sunday']) {
        await page.click(`[data-act=scene][data-v=${scene}]`); await rest(); await page.clock.runFor(700); await inspect(`${scene}-${tag}`);
        if (scene === 'morning') {
          await row('labor').hover(); await inspect(`hover-${tag}`); await rest();
          await row('labor').locator('.title').click(); await inspect(`details-${tag}`); await page.keyboard.press('Escape');
          await page.hover('#find'); await page.clock.runFor(200); await inspect(`others-${tag}`); await rest();
          await page.click('[data-act=tab][data-v=calendar]'); await inspect(`calendar-${tag}`); await page.click('[data-act=tab][data-v=plan]');
          await page.click('#now [data-act=start]'); await inspect(`timer-${tag}`); await page.click('[data-act=stop]'); await inspect(`progress-${tag}`);
        }
        if (scene === 'putoff') { await page.click('#popup [data-act=later]'); await inspect(`question-${tag}`); }
        if (scene === 'sunday') { await page.click('[data-act=week-tab][data-v="1"]'); await inspect(`next-${tag}`); }
      }
    }
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} flows passed; layouts checked at 3 window sizes and 3 sidebar widths in light and dark`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
