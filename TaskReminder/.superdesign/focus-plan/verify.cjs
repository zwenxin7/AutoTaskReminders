// Usage: PLAYWRIGHT=/path/to/playwright [SHOTS=/output/folder] node verify.cjs
const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  let passed = 0;
  try {
    const page = await browser.newPage({ viewport: { width: 1240, height: 1000 } });
    page.setDefaultTimeout(4000);
    const errors = [], requests = [];
    page.on('pageerror', e => errors.push(String(e)));
    page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
    await page.clock.install();
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const text = sel => page.locator(sel).first().innerText();
    const count = sel => page.locator(sel).count();
    const view = v => page.click(`.seg [data-act=period][data-v=${v}]`);
    const skip = () => page.click('[data-act=skip]');
    const button = name => page.getByRole('button', { name, exact: true });
    const row = id => page.locator(`#focus [data-row="${id}"]`);
    const pick = name => page.locator('#plan-list').getByRole('checkbox', { name: new RegExp('^' + name) });
    const saved = () => page.evaluate(() => JSON.parse(localStorage.getItem('taskreminder-focus-plan-v2')).s);
    const reminders = async () => +(await text('#log h2')).match(/\d+$/)[0];
    const deadlineText = () => text('.board');
    const check = async (name, scene, fn) => {
      try {
        await page.locator('dialog').evaluate(d => d.close());
        await page.mouse.move(2, 2); await page.click(`[data-act=scene][data-v=${scene}]`); await fn(); passed++;
      } catch (e) { e.message = name + ': ' + e.message; throw e; }
    };

    /* Focus */
    await check('Research proposal: weekly priority to step, timer, separate session and next step', 'day', async () => {
      // Start without either selection, then choose the weekly priority.
      await view('today'); await button('Remove Choose a research question from Today').click(); await view('week');
      await button('Remove Write research proposal from This Week').click();
      await button('Add task to This Week').click(); await page.fill('[data-search]', 'proposal');
      await page.locator('.pick', { hasText: 'Write research proposal' }).first().click();
      assert.match(await row('proposal').innerText(), /Due Jan 12[\s\S]*0\/3 steps[\s\S]*Choose a research question/);
      await button('Add Choose a research question to Today').click();
      assert.match(await row('proposal').innerText(), /In Today/);
      await view('today');
      assert.match(await row('question').innerText(), /Choose a research question\s+Write research proposal · 30 min/); assert.doesNotMatch(await row('question').innerText(), /[Dd]ue/);
      await button('Start Choose a research question').click();
      assert.equal(await text('#now-title'), 'Choose a research question'); assert.equal(await text('#now [data-clock]'), '30:00');
      await page.clock.runFor(60000); assert.equal(await text('#now [data-clock]'), '29:00');
      await button('Schedule Choose a research question').click();
      await page.fill('[name=start]', '18:00'); await page.fill('[name=len]', '25'); await page.keyboard.press('Enter');
      assert.match(await text('#timeline'), /6:00 PM · Choose a research question/);
      assert.equal(await count('#now [data-clock]'), 1, 'Scheduling must not stop the timer');
      await page.click('[data-act=page][data-v=dashboard]');
      await view('today'); assert.match(await row('question').innerText(), /Planned 6:00 PM/);
      await row('question').getByRole('checkbox').click();
      assert.equal(await count('#now [data-clock]'), 0);
      await view('week');
      const proposal = await row('proposal').innerText();
      assert.match(proposal, /Due Jan 12/); assert.match(proposal, /1\/3 steps/); assert.match(proposal, /Next step · 45 min\s+Find three relevant papers/);
      assert.equal(await count('#focus [data-row=proposal] .planned'), 0, 'The next step must not be added to Today automatically');
      await page.click('[data-act=page][data-v=calendar]'); assert.match(await text('#timeline'), /6:00 PM · Choose a research question · done/);
    });
    await check('Any task or step can be added to either period in one click', 'day', async () => {
      assert.equal(await page.getAttribute('.seg [data-act=period][data-v=week]', 'aria-pressed'), 'true');
      await button('Show steps for Write research proposal').click();
      await button('Add Draft the outline to Focus').click(); await page.locator('dialog').getByText('Add to This Week').click();
      assert.match(await text('#week-list'), /Draft the outline/);
      await button('Add Prepare for the GRE to Focus').first().click(); await page.locator('dialog').getByText('Add to Today').click();
      await view('today'); assert.match(await text('#today-list'), /Prepare for the GRE/);
      await button('Add task to Today').click(); await page.fill('[data-search]', 'proposal');
      assert.equal(await count('.results .pick'), 4, 'Search finds the task and its steps');
      assert.equal(await page.locator('.results .pick', { hasText: 'Choose a research question' }).isDisabled(), true);
    });
    await check('Focus, deadlines and sessions stay independent', 'day', async () => {
      const before = await text('#deadlines');
      await view('today'); await button('Schedule Choose a research question').click(); await page.keyboard.press('Enter');
      await page.click('[data-act=page][data-v=dashboard]'); await view('today');
      await button('Remove Choose a research question from Today').click();
      assert.match(await text('#today-list .session'), /Choose a research question/, 'Removing from Focus keeps the session');
      assert.equal(await text('#deadlines'), before); assert.match(await deadlineText(), /Due Jan 12/);
      await page.click('[data-act=undo]'); assert.equal(await row('question').count(), 1);
      await page.click('[data-act=page][data-v=calendar]');
      await page.locator('.slot', { hasText: 'Choose a research question' }).click(); await page.click('[data-act=remove-block]');
      await page.click('[data-act=page][data-v=dashboard]'); await view('today');
      assert.match(await text('#today-list'), /Choose a research question/, 'Removing the session keeps it in Today');
    });
    await check('Steps must be finished before the big task, and can be reopened', 'day', async () => {
      const proposal = page.locator('.board').getByLabel('Complete Write research proposal');
      assert.equal(await proposal.isDisabled(), true);
      await button('Show steps for Write research proposal').click();
      for (const name of ['Choose a research question', 'Find three relevant papers', 'Draft the outline']) await page.locator('.board').getByLabel('Complete ' + name).click();
      assert.match(await row('proposal').innerText(), /3\/3 steps/);
      await proposal.click();
      await page.locator('.board').getByLabel('Reopen Draft the outline').click();
      assert.equal(await proposal.isDisabled(), true); assert.match(await row('proposal').innerText(), /2\/3 steps[\s\S]*Draft the outline/);
    });
    await check('Today stays on one line per task, with extra actions by mouse or keyboard', 'day', async () => {
      await view('today'); await page.mouse.move(2, 2);
      const acts = row('labor').locator('.acts'), opacity = () => acts.evaluate(e => getComputedStyle(e).opacity), before = await row('labor').boundingBox();
      assert.ok(before.height <= 42); assert.equal(await opacity(), '0');
      assert.equal(await row('labor').getByRole('button', { name: /^Start/ }).isVisible(), true);
      await row('labor').hover(); assert.equal(await opacity(), '1'); assert.deepEqual(await row('labor').boundingBox(), before, 'Nothing moves');
      await page.mouse.move(2, 2); assert.equal(await opacity(), '0');
      await row('labor').getByRole('checkbox').focus(); await page.keyboard.press('Tab');
      assert.equal(await page.evaluate(() => document.activeElement.textContent.trim()), 'Schedule'); assert.equal(await opacity(), '1');
      assert.match(await text('#today-list .session'), /Review ECON 400 practice set\s+2:00 PM · 30 min/);
    });
    await check('Moving a task to the top changes the first task', 'day', async () => {
      assert.equal(await text('#now-title'), 'Choose a research question');
      await view('today'); await button('Move Read one paper on labor markets to the top').click();
      assert.equal(await text('#now-title'), 'Read one paper on labor markets');
    });
    await check('Planned time counts a big task and its step once, and warns without blocking', 'full', async () => {
      assert.equal(await text('#total'), '5h 10m for today · You usually focus for 3h. Choose what can wait.');
      await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Choose a research question' }).click();
      assert.match(await text('#total'), /^5h 10m/);
      await button('Remove Prepare presentation slides and practice explaining the main result clearly from Today').click();
      assert.match(await text('#total'), /^3h 40m/);
    });

    /* Planning */
    await check('One click saves a suggested plan that fits', 'plan', async () => {
      assert.equal(await text('#planning-title'), 'Plan your day'); assert.equal(await text('#total'), '2h 10m of your usual 3h');
      const rows = (await page.locator('#plan-list .choice').allInnerTexts()).map(x => x.replace(/\s+/g, ' ').trim());
      assert.deepEqual(rows, ['Choose a research question Write research proposal · 30 min', 'Read one paper on labor markets Unfinished yesterday · 35 min',
        'Return library books 2 days late · 15 min', 'Submit COMP 110 reflection Due today, 11:59 PM · 20 min', 'Review ECON 400 practice set 2:00 PM · 30 min']);
      assert.equal(await count('#plan-list input:checked'), 4); assert.equal(await count('#plan-list button'), 0, 'Rows need no buttons');
      assert.deepEqual(await page.locator('#focus button').allInnerTexts(), ['Skip', 'Use this plan', '+ Add task', '1 more']);
      const height = (await page.locator('#focus').boundingBox()).height; assert.ok(height <= 330, `Planning is ${height} px tall`);
      assert.deepEqual((await saved()).days[1], [], 'Nothing is saved until confirmed');
      await page.click('[data-act=use-plan]');
      assert.deepEqual((await saved()).days[1], ['question', 'labor', 'books', 'reflection']);
      assert.deepEqual((await saved()).weeks[0], ['proposal'], 'Weekly priorities stay in place');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'now-title'); assert.equal(await text('#now-title'), 'Choose a research question');
      assert.match(await text('#total'), /^2h 10m for today/); assert.equal(await reminders(), 0);
    });
    await check('Clicking anywhere on a row changes the plan, and unselected tasks wait', 'plan', async () => {
      await page.locator('#plan-list .choice', { hasText: 'Read one paper' }).locator('.meta').click();
      await page.locator('#plan-list .choice', { hasText: 'Return library books' }).click();
      assert.equal(await pick('Read one paper').isChecked(), false); assert.equal(await text('#total'), '1h 20m of your usual 3h');
      await page.click('[data-act=use-plan]');
      assert.deepEqual((await saved()).days[1], ['question', 'reflection']); assert.equal(await count('[data-section=review]'), 0, 'Do not ask again today');
      assert.match(await text('#deadlines'), /Return library books/); assert.equal(await page.locator('.board .name.done').count(), 0, 'Unselecting does not finish or delete a task');
      await page.click('[data-act=morning]');
      assert.match(await text('#plan-list'), /Return library books\s+3 days late/, 'Late work returns tomorrow');
      assert.doesNotMatch(await text('#plan-list'), /Read one paper/, 'Unselected carryover does not keep returning');
    });
    await check('Extra tasks stay one click away, and chosen ones stay visible', 'plan', async () => {
      assert.doesNotMatch(await text('#plan-list'), /GRE/);
      await button('1 more').click(); assert.equal(await pick('Prepare for the GRE').isChecked(), false);
      await pick('Prepare for the GRE').click(); assert.equal(await text('#total'), '3h 10m of your usual 3h. Unselect what can wait.');
      await button('Show less').click(); assert.equal(await pick('Prepare for the GRE').isChecked(), true);
      await page.click('[data-act=use-plan]'); assert.ok((await saved()).days[1].includes('gre'), 'Going over the usual time is allowed');
    });
    await check('Adding from anywhere changes the draft first', 'plan', async () => {
      await button('+ Add task').click(); await page.locator('.pick', { hasText: 'Update résumé' }).click();
      assert.equal(await pick('Update résumé').isChecked(), true); assert.equal(await text('#total'), '2h 40m of your usual 3h');
      await button('Add Prepare for the GRE to Focus').click(); await page.locator('dialog').getByText('Add to Today').click();
      assert.equal(await pick('Prepare for the GRE').isChecked(), true);
      assert.deepEqual((await saved()).days[1], []);
      await button('Add Prepare presentation slides and practice explaining the main result clearly to Focus').first().click();
      await page.locator('dialog').getByText('Add to Tomorrow').click(); assert.deepEqual((await saved()).days[2], ['slides']);
      await page.click('[data-act=use-plan]'); assert.deepEqual((await saved()).days[1].sort(), ['books', 'gre', 'labor', 'question', 'reflection', 'resume']);
    });
    await check('Skip saves nothing, and unfinished tasks take one line', 'plan', async () => {
      await button('Skip').click(); assert.deepEqual((await saved()).days[1], []); assert.equal(await count('#planning-title'), 0);
      assert.equal(await text('#now-title'), 'Free until 2:00 PM');
      await view('today'); assert.match(await text('[data-section=review]'), /1 unfinished task from earlier/);
      await button('Review').click(); assert.equal(await pick('Read one paper').isChecked(), true);
    });
    await check('Undo reopens the plan with the same choices', 'plan', async () => {
      await pick('Return library books').click(); await page.click('[data-act=use-plan]'); await page.click('[data-act=undo]');
      assert.equal(await text('#planning-title'), 'Plan your day'); assert.equal(await pick('Return library books').isChecked(), false);
      assert.equal(await pick('Read one paper').isChecked(), true); assert.deepEqual((await saved()).days[1], []);
    });
    await check('Replanning keeps existing choices and finished tasks', 'day', async () => {
      await view('today'); await row('labor').getByRole('checkbox').click();
      await page.click('[data-act=morning]'); await button('Skip').click(); await view('today');
      await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Update résumé' }).click();
      await row('resume').getByRole('checkbox').click();
      await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Draft the outline' }).click();
      await button('Review').click(); assert.match(await text('#plan-list'), /Draft the outline\s+Already in Today/);
      await page.click('[data-act=use-plan]'); const ids = (await saved()).days[2];
      assert.ok(ids.includes('outline') && ids.includes('resume'));
    });
    await check('Starting a session keeps the plan being edited', 'plan', async () => {
      await skip();
      assert.match(await text('#popup'), /Planned 2:00 PM/); await pick('Return library books').click();
      await page.click('#popup [data-act=start]');
      assert.equal(await text('#now [data-clock]'), '30:00'); assert.equal(await pick('Return library books').isChecked(), false, 'Starting keeps the draft');
      assert.equal(await count('#focus .primary'), 1);
    });
    await check('Next week saves in one click and becomes This Week on Monday', 'week', async () => {
      await button('Plan next week').click();
      assert.equal(await text('#planning-title'), 'Plan next week'); assert.match(await text('#focus .plan-head'), /Dec 7 – Dec 13/); assert.equal(await count('#now'), 0);
      assert.match(await text('#plan-list'), /Write research proposal\s+Unfinished this week[\s\S]*Update résumé\s+Unfinished this week[\s\S]*Prepare for the GRE\s+Long-term goal/);
      assert.equal(await page.locator('#plan-list .fixed input').count(), 0, 'Long-term goals come from their own plan');
      await pick('Update résumé').click(); await button('+ Add task').click(); await page.locator('.pick', { hasText: 'Prepare presentation slides' }).click();
      assert.equal((await saved()).weeks[7], undefined);
      await button('Save').click(); assert.deepEqual((await saved()).weeks[7], ['proposal', 'slides']);
      assert.doesNotMatch(await text('#week-list'), /presentation slides/, 'This Week does not change');
      await button('Plan next week').click(); assert.match(await text('#plan-list'), /Write research proposal\s+Already chosen/); await button('Cancel').click();
      await page.click('[data-act=monday]');
      assert.equal(await text('#planning-title'), 'Plan your day', 'A planned week goes straight to today');
      assert.match(await text('#plan-list'), /Prepare presentation slides[^\n]*\s+Due tomorrow/); assert.match(await text('#plan-list'), /Find three relevant papers/);
      await page.click('[data-act=use-plan]'); await view('week');
      assert.match(await text('#week-list'), /Write research proposal[\s\S]*Prepare presentation slides[\s\S]*Prepare for the GRE/); assert.doesNotMatch(await text('#week-list'), /résumé/);
      assert.equal(await reminders(), 0);
    });
    await check('An unplanned week takes two clicks: Next, then Use this plan', 'week', async () => {
      await page.click('[data-act=monday]'); assert.equal(await text('#planning-title'), 'Plan this week');
      assert.equal(await count('#plan-list input:checked'), 2);
      await button('Next').click(); assert.deepEqual((await saved()).weeks[7], ['proposal', 'resume']); assert.equal(await text('#planning-title'), 'Plan your day');
      await button('Use this plan').click(); assert.ok((await saved()).days[7].includes('papers'));
      await page.click('[data-act=undo]'); assert.equal(await text('#planning-title'), 'Plan your day');
    });
    await check('Last week’s unfinished task can be reviewed without planning today', 'day', async () => {
      assert.match(await text('[data-section=review]'), /1 unfinished task from last week/);
      await button('Review').click(); assert.equal(await text('#planning-title'), 'Plan this week');
      await button('Save').click(); assert.equal(await count('#planning-title'), 0); assert.match(await text('#week-list'), /Update résumé/);
      assert.equal(await count('[data-section=review]'), 0);
    });
    await check('Closed planning stays closed that day, and Undo stays on screen', 'empty', async () => {
      assert.equal(await text('#now-title'), 'Free until 2:00 PM'); assert.equal(await count('#now .primary'), 0);
      assert.equal((await page.locator('#status').boundingBox()).height, 0);
      await button('Plan today').click(); await button('Skip').click(); await skip(); assert.equal(await count('#planning-title'), 0);
      await page.locator('#popup').getByRole('checkbox').click();
      const undo = await page.locator('[data-act=undo]').boundingBox(); assert.ok(undo.y >= 0 && undo.y + undo.height <= 1000);
    });
    await check('A busy day keeps due work visible but leaves optional work for later', 'full', async () => {
      await page.click('[data-act=morning]');
      const before = await text('#plan-list');
      assert.match(before, /COMP 110 reflection\s+Unfinished|COMP 110 reflection\s+1 day late/);
      assert.match(await text('#total'), /of your usual 3h$/, 'The suggestion fits');
      assert.match(await text('#focus .period'), /more/);
    });
    await check('Reopening keeps the plan, returns to This Week and pauses the timer', 'day', async () => {
      await view('today'); await button('Move Read one paper on labor markets to the top').click();
      await page.click('#now [data-act=start]'); await page.clock.runFor(61000);
      await page.click('[data-act=reopen]'); await page.waitForLoadState();
      assert.equal(await page.getAttribute('.seg [data-act=period][data-v=week]', 'aria-pressed'), 'true');
      assert.equal(await text('#now [data-act=pause]'), 'Resume'); assert.equal(await text('#now [data-clock]'), '33:59');
      await view('today'); assert.match(await text('#today-list > :first-child'), /Read one paper/);
    });

    /* Reminders */
    await check('A planned day gets one suggestion per period plus its session', 'day', async () => {
      await skip(); assert.equal(await text('#popup-title'), 'Choose a research question'); assert.match(await text('#popup'), /From Today/);
      await button('Not now').click(); assert.equal(await count('#popup'), 0, 'Not now must not bring up another task');
      await skip(); assert.match(await text('#popup'), /Planned 2:00 PM–2:30 PM/);
      assert.equal(await button('Not now').count(), 0);
      await page.click('#popup [data-act=start]'); await skip(); // Timer ends.
      await page.click('[data-act=stop]'); await page.locator('[data-end]').fill('100'); await page.click('[data-act=finish]');
      await skip(); assert.equal(await text('#popup-title'), 'Choose a research question');
      await button('Not now').click();
      assert.match(await text('[data-act=skip]'), /next morning/); assert.equal(await reminders(), 3);
      assert.doesNotMatch(await text('#log'), /library|slides|résumé|GRE/);
    });
    await check('Without Availability, only sessions appear', 'day', async () => {
      await page.locator('#availability').uncheck();
      await skip(); assert.match(await text('#popup'), /Planned 2:00 PM/); assert.equal(await reminders(), 1);
      await page.locator('#popup').getByRole('checkbox').click(); assert.match(await text('[data-act=skip]'), /next morning/);
    });
    await check('With no plan, only the session appears', 'empty', async () => {
      await skip(); assert.match(await text('#clock'), /2:00 PM/); assert.match(await text('#popup-title'), /ECON 400/);
      assert.equal(await reminders(), 1); await page.locator('#popup').getByRole('checkbox').click();
      assert.match(await text('[data-act=skip]'), /next morning/);
      await page.click('[data-act=morning]'); assert.equal(await text('#planning-title'), 'Plan your day');
    });
    await check('Changing the plan during Availability does not trigger a suggestion', 'putoff', async () => {
      await page.click('[data-act=not-now]');
      await page.click('[data-act=morning]'); await page.click('[data-act=skip-plan]');
      // Reach 10:15 AM while working, then stop.
      await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Update résumé' }).click();
      await page.clock.runFor(1000); assert.equal(await count('#popup'), 0);
      await skip(); assert.match(await text('#clock'), /10:00 AM/); assert.equal(await reminders(), 1);
      await page.click('[data-act=not-now]'); await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Find three relevant papers' }).click();
      assert.equal(await count('#popup'), 0); assert.equal(await reminders(), 1);
    });
    await check('Choosing the first task during Availability does not trigger a suggestion', 'empty', async () => {
      // Add a short delay-free session at 10 AM so time can reach the period with Today empty.
      await page.click('[data-act=page][data-v=calendar]'); await button('Set time for Choose a research question').click();
      await page.fill('[name=start]', '10:00'); await page.fill('[name=len]', '15'); await page.keyboard.press('Enter');
      await skip(); await page.locator('#popup').getByRole('checkbox').click();
      await page.click('[data-act=page][data-v=dashboard]'); await view('today');
      await button('Add task to Today').click(); await page.locator('.pick', { hasText: 'Update résumé' }).click();
      assert.equal(await count('#popup'), 0); assert.equal(await reminders(), 1);
    });
    await check('Finishing work that began before Availability does not trigger a suggestion', 'day', async () => {
      await page.click('#now [data-act=start]'); await skip(); // The 30-minute timer ends at 10 AM.
      assert.match(await text('#clock'), /10:00 AM/);
      await page.click('[data-act=stop]'); await page.click('[data-act=finish]');
      assert.equal(await count('#popup'), 0); assert.equal(await reminders(), 0);
    });
    await check('Starting early counts for the session', 'day', async () => {
      await view('today'); await button('Schedule Choose a research question').click();
      await page.fill('[name=start]', '09:45'); await page.fill('[name=len]', '15'); await page.keyboard.press('Enter');
      await page.click('[data-act=page][data-v=dashboard]'); await view('today');
      await button('Start Choose a research question').click();
      await skip(); assert.match(await text('#clock'), /9:45 AM/); await skip();
      await page.click('[data-act=page][data-v=calendar]');
      assert.doesNotMatch(await text('#timeline'), /Choose a research question · missed/); assert.match(await text('#timeline'), /Choose a research question · started/);
      assert.equal(await reminders(), 0);
    });
    await check('A session reminder appears during another timer and can take over', 'day', async () => {
      await page.click('#now [data-act=start]'); await page.clock.runFor(6 * 60000); await page.click('[data-act=pause]');
      while (!/2:00 PM/.test(await text('#clock'))) await skip();
      assert.match(await text('#popup'), /Planned 2:00 PM–2:30 PM · Still working on Choose a research question/);
      await page.click('#popup [data-act=start]'); assert.match(await text('#now-title'), /ECON 400/); assert.equal(await text('#now [data-clock]'), '30:00');
      assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('taskreminder-focus-plan-v2')).s.focused[1]), 6, 'Time worked on the first task is kept');
    });
    await check('A missed session asks once, after the calendar event', 'empty', async () => {
      await page.click('[data-act=page][data-v=calendar]');
      await page.locator('.slot', { hasText: 'ECON 400 practice' }).click(); await page.fill('[name=start]', '12:45'); await page.fill('[name=len]', '30'); await page.keyboard.press('Enter');
      await skip(); assert.match(await text('#popup'), /Planned 12:45 PM/);
      await skip(); assert.match(await text('#clock'), /1:15 PM/); assert.equal(await count('#popup'), 0, 'Wait until office hours end');
      await skip(); assert.match(await text('#clock'), /1:45 PM/); assert.match(await text('#popup'), /Missed 12:45 PM–1:15 PM/);
      await page.click('#popup [data-act=later]'); assert.equal(await count('#popup'), 0);
      assert.equal(await page.locator('.slot', { hasText: 'ECON 400 practice' }).count(), 1, 'Later moves the missed session');
      assert.equal(await reminders(), 2);
    });
    await check('A session missed after hours moves into morning planning without a popup', 'empty', async () => {
      await page.click('[data-act=morning]');
      assert.equal(await count('#popup'), 0); assert.match(await text('#plan-list'), /Review ECON 400 practice set\s+Missed session/);
    });
    await check('A short delay during a session returns before it ends', 'empty', async () => {
      await skip(); await page.click('#popup [data-act=menu]'); await button('In 15 min').click();
      assert.equal(await text('#now-title'), 'Nothing chosen for today');
      assert.equal(await count('#now [data-act=plan-today]'), 1);
      await skip(); assert.match(await text('#clock'), /2:15 PM/); assert.match(await text('#popup'), /Planned 2:00 PM–2:30 PM/);
      await page.click('#popup [data-act=menu]'); assert.equal(await button('In 15 min').count(), 0, 'The session would be over');
    });

    /* Later */
    await check('Later avoids a full day, keeps Focus and can be undone', 'full', async () => {
      await skip(); assert.match(await text('#full-note'), /Today is already full/);
      assert.match(await text('#popup [data-act=later]'), /Tomorrow 9:00 AM/);
      await page.click('#popup [data-act=later]');
      assert.match(await row('proposal').innerText(), /Planned Tomorrow 9:00 AM/); assert.equal(await text('#now-title'), 'Read one paper on labor markets');
      assert.equal(await count('#popup'), 0); assert.equal(await reminders(), 1);
      await page.click('[data-act=undo]'); assert.equal(await text('#popup-title'), 'Choose a research question');
      assert.doesNotMatch(await row('proposal').innerText(), /Planned/);
    });
    await check('When every day before the deadline is full, the user chooses', 'full', async () => {
      await button('Move Submit COMP 110 reflection to the top').click();
      await skip(); assert.equal(await text('#popup-title'), 'Submit COMP 110 reflection');
      assert.equal(await text('#popup [data-act=menu]'), 'Later…'); assert.equal(await count('#popup [data-act=later]'), 0);
      await page.click('#popup [data-act=menu]'); assert.match(await text('#later-menu'), /Every available day is full[\s\S]*\d:\d\d [AP]M/);
      assert.doesNotMatch(await text('#later-menu'), /Tomorrow/);
    });
    await check('The fourth Later needs a reason, which appears next time as plain text', 'putoff', async () => {
      assert.match(await text('#popup'), /Put off 3 times/);
      await page.click('#popup [data-act=later]');
      assert.match(await text('#ask'), /put this off 3 times[\s\S]*procrastinating, or is today too full\?/);
      assert.equal((await text('#popup')).match(/3 times/g).length, 1);
      assert.equal(await page.evaluate(() => document.activeElement.matches('[data-why]')), true);
      const confirm = page.locator('[data-act=confirm-later]'); assert.equal(await confirm.isDisabled(), true);
      await page.fill('[data-why]', '  '); assert.equal(await confirm.isDisabled(), true);
      const reason = '<b>不知道</b> which topic & data to use';
      await page.fill('[data-why]', reason); await confirm.click();
      while (!(await count('#popup'))) await skip();
      assert.equal(await text('#popup-title'), 'Choose a research question'); assert.match(await text('#popup'), /Put off 4 times/);
      assert.equal(await text('.reason'), 'Last time: ' + reason); assert.equal(await count('.reason b'), 0);
    });
    await check('Back, Escape and Undo keep the reason without counting a Later', 'putoff', async () => {
      await page.focus('#popup [data-act=later]'); await page.keyboard.press('Enter'); await page.keyboard.type('Need data'); await page.keyboard.press('Escape');
      assert.equal(await page.evaluate(() => document.activeElement.id), 'popup-title'); assert.match(await text('#popup'), /Put off 3 times/);
      await page.click('#popup [data-act=later]'); assert.equal(await page.inputValue('[data-why]'), 'Need data');
      await page.click('[data-act=confirm-later]'); await page.click('[data-act=undo]');
      assert.match(await text('#popup'), /Put off 3 times/);
      await page.click('#popup [data-act=later]'); assert.equal(await page.inputValue('[data-why]'), 'Need data');
    });
    await check('Not today needs no reason, keeps This Week and does not change the count', 'putoff', async () => {
      await page.click('#popup [data-act=later]'); await page.click('[data-act=not-today]');
      assert.equal(await count('#popup'), 0); assert.doesNotMatch(await text('#today-list'), /research question/);
      assert.equal(await reminders(), 1, 'No other task takes its place');
      await view('week'); assert.match(await row('proposal').innerText(), /Choose a research question/);
      await button('Add Choose a research question to Today').click(); await view('today');
      await button('Move Choose a research question to the top').click();
      while (!/3:00 PM/.test(await text('#clock'))) { if (await count('#popup')) await page.locator('#popup').getByRole('checkbox').click(); await skip(); }
      assert.match(await text('#popup'), /Put off 3 times/);
    });
    await check('Not today skips only the current session', 'putoff', async () => {
      await page.click('[data-act=not-now]'); await page.click('[data-act=page][data-v=calendar]');
      for (const time of ['10:15', '18:00']) {
        await button('Set time for Choose a research question').click(); await page.fill('[name=start]', time); await page.fill('[name=len]', '15'); await page.keyboard.press('Enter');
      }
      await skip(); assert.match(await text('#popup'), /Planned 10:15 AM/);
      await page.click('#popup [data-act=later]'); await page.click('[data-act=not-today]');
      assert.match(await text('#timeline'), /10:15 AM · Choose a research question · skipped/);
      assert.match(await text('#timeline'), /6:00 PM · Choose a research question(?! ·)/);
      await skip(); assert.doesNotMatch(await text('#log'), /Missed/);
    });
    await check('Five minutes of work resets the count, and a shorter session does not', 'putoff', async () => {
      await page.click('#popup [data-act=later]'); await page.click('#ask [data-act=start]');
      assert.equal(await text('#now [data-clock]'), '5:00'); await page.clock.runFor(120000);
      await page.click('[data-act=stop]'); await page.click('[data-act=finish]');
      await page.click('#now [data-act=start]'); await page.clock.runFor(240000); await page.click('[data-act=stop]'); await page.click('[data-act=finish]');
      assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('taskreminder-focus-plan-v2')).s.tasks.proposal.laters), 3);
      await page.click('[data-act=scene][data-v=putoff]'); await page.click('#popup [data-act=later]'); await page.click('#ask [data-act=start]');
      await page.clock.runFor(301000); assert.equal(await text('#now [data-act=more]'), 'Keep going · 25 min');
      await page.click('[data-act=more]'); assert.equal(await text('#now [data-clock]'), '25:00'); await page.click('[data-act=stop]');
      assert.equal(await page.evaluate(() => JSON.parse(localStorage.getItem('taskreminder-focus-plan-v2')).s.tasks.proposal.laters), 0);
    });

    /* Calendar, Undo and keyboard */
    await check('Dragging shows a preview and saves to the nearest 15 minutes', 'day', async () => {
      await page.click('[data-act=page][data-v=calendar]');
      await page.locator('#timeline').scrollIntoViewIfNeeded();
      const box = await page.locator('#timeline').boundingBox(), task = await page.locator('[data-drag=labor]').boundingBox();
      const y = box.y + (17 + 4 / 60 - 8) / 13 * box.height;
      await page.mouse.move(task.x + 20, task.y + 10); await page.mouse.down();
      await page.mouse.move(box.x + 80, y - 40, { steps: 4 }); await page.mouse.move(box.x + 80, y, { steps: 4 });
      assert.equal(await page.locator('#preview').isVisible(), true); assert.match(await text('#preview'), /5:00 PM · Read one paper/);
      await page.mouse.up();
      assert.match(await text('#timeline'), /5:00 PM · Read one paper on labor markets/);
      await page.click('[data-act=undo]'); assert.doesNotMatch(await text('#timeline'), /labor markets/);
    });
    await check('Calendar rejects past and late times, and can plan another day', 'day', async () => {
      await page.click('[data-act=page][data-v=calendar]'); await button('Set time for Choose a research question').click();
      for (const [time, error] of [['08:30', /hasn’t passed/], ['20:50', /between 8 AM and 9 PM/]]) {
        await page.fill('[name=start]', time); await page.keyboard.press('Enter'); assert.match(await text('#block-form .error'), error);
      }
      await page.keyboard.press('Escape'); assert.equal(await count('#block-form'), 0);
      await button('Next day').click(); await button('Set time for Choose a research question').click(); await page.keyboard.press('Enter');
      assert.match(await text('#cal-title'), /Wednesday/); assert.match(await text('#timeline'), /Choose a research question/);
    });
    await check('Scrolling over a time changes it without moving the page', 'day', async () => {
      await page.click('[data-act=page][data-v=calendar]'); await button('Set time for Choose a research question').click();
      await page.hover('[name=len]'); const y = await page.evaluate(() => scrollY), before = +await page.inputValue('[name=len]');
      await page.mouse.wheel(0, -40); await page.waitForFunction(v => +document.querySelector('[name=len]').value > v, before);
      assert.equal(await page.evaluate(() => scrollY), y);
    });
    await check('Undo during a session restores the plan and keeps the timer', 'day', async () => {
      await page.click('#now [data-act=start]'); await view('today'); await button('Remove Read one paper on labor markets from Today').click();
      await page.clock.runFor(30000); await page.click('[data-act=undo]');
      assert.match(await text('#today-list'), /labor markets/); assert.equal(await text('#now [data-clock]'), '29:30');
    });
    await check('The main flow works from the keyboard', 'day', async () => {
      const press = async (locator, key = 'Enter') => { await locator.focus(); await page.keyboard.press(key); };
      const returned = sel => page.waitForFunction(q => document.activeElement.matches(q), sel);
      const focused = sel => page.evaluate(q => document.activeElement.matches(q), sel);
      await press(button('Add task to This Week')); assert.equal(await focused('[data-search]'), true);
      await page.keyboard.type('résumé'); await page.keyboard.press('Tab'); await page.keyboard.press('Enter');
      await returned('[data-act=pick]'); assert.match(await text('#week-list'), /Update résumé/);
      await press(button('Add Update résumé to Today'));
      assert.equal(await page.evaluate(() => document.activeElement !== document.body), true);
      await press(page.locator('.seg [data-act=period][data-v=today]')); assert.match(await text('#today-list'), /Update résumé/);
      await press(row('resume').getByRole('checkbox'), 'Space'); assert.equal(await row('resume').getByRole('checkbox').isChecked(), true);
      await press(button('Start Read one paper on labor markets')); assert.equal(await text('#now-title'), 'Read one paper on labor markets');
      await page.keyboard.press('Enter'); assert.equal(await text('#now [data-act=pause]'), 'Pause', 'A second Enter must not trigger another action');
      await press(button('Add Return library books to Focus').first()); await page.keyboard.press('Escape'); await returned('[data-act=choose][data-id=books]');
      await press(button('Add task to Today')); await page.keyboard.press('Escape'); await returned('[data-act=pick]');
    });

    /* Layout: each situation and key screen, in light and dark */
    const scenes = await page.locator('[data-act=scene]').evaluateAll(els => els.map(e => e.dataset.v));
    for (const colorScheme of ['light', 'dark']) for (const width of [1240, 820, 390]) {
      await page.emulateMedia({ colorScheme }); await page.setViewportSize({ width, height: 1000 });
      const inspect = async name => {
        const info = await page.evaluate(() => {
          const rgb = c => (c.match(/[\d.]+/g) || []).map(Number), lum = c => { const [r, g, b] = c.map(v => (v /= 255) <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4); return .2126 * r + .7152 * g + .0722 * b; };
          const texts = [...document.querySelectorAll('body *')].filter(e => e.checkVisibility() && !['SCRIPT', 'STYLE', 'OPTION'].includes(e.tagName) && [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim()));
          const low = texts.map(e => { let p = e, bg; while (p && !bg) { const c = rgb(getComputedStyle(p).backgroundColor); if (c.length === 3 || c[3] === 1) bg = c; p = p.parentElement; }
            const [a, b] = [lum(rgb(getComputedStyle(e).color).slice(0, 3)), lum((bg || [255, 255, 255]).slice(0, 3))].sort((x, y) => y - x);
            return [e.textContent.trim().slice(0, 30), +((a + .05) / (b + .05)).toFixed(2)]; }).filter(x => x[1] < 4.5);
          return { wide: document.documentElement.scrollWidth > innerWidth, small: texts.filter(e => parseFloat(getComputedStyle(e).fontSize) < 12).map(e => e.textContent.trim().slice(0, 30)), low,
            main: [...document.querySelectorAll('.window .primary')].filter(e => e.checkVisibility()).length, popup: document.querySelectorAll('#popup .primary').length };
        });
        const where = `${name} ${width} ${colorScheme}`;
        assert.equal(info.wide, false, `Scrolls sideways: ${where}`); assert.deepEqual(info.small, [], `Text under 12 px: ${where}`);
        assert.deepEqual(info.low, [], `Low contrast: ${where}`); assert.ok(info.main <= 1 && info.popup <= 1, `Too many highlighted buttons: ${where}`);
        if (process.env.SHOTS) await page.screenshot({ path: path.join(process.env.SHOTS, `${name}-${width}-${colorScheme}.png`), fullPage: true });
      };
      for (const scene of scenes) {
        await page.click(`[data-act=scene][data-v=${scene}]`); await inspect(scene);
        if (scene === 'plan') { await button('1 more').click(); await pick('Prepare for the GRE').click(); await inspect('plan-more'); await page.click('[data-act=use-plan]'); await inspect('plan-used'); }
        if (scene === 'day') {
          await view('today'); await inspect('day-today'); await button('Show steps for Write research proposal').click(); await inspect('day-steps');
          await skip(); await inspect('day-reminder'); await page.click('#popup [data-act=start]'); await inspect('day-session'); await page.click('[data-act=stop]'); await inspect('day-progress');
          await page.click('[data-act=page][data-v=calendar]'); await button('Set time for Read one paper on labor markets').click(); await inspect('calendar');
        }
        if (scene === 'full') { await skip(); await page.click('#popup [data-act=menu]'); await inspect('full-later'); }
        if (scene === 'putoff') {
          await page.click('#popup [data-act=later]'); await inspect('putoff-question');
          await page.fill('[data-why]', 'W'.repeat(300)); await page.click('[data-act=confirm-later]');
          while (!(await count('#popup'))) await skip();
          await inspect('putoff-next-time'); assert.ok(await page.locator('.reason').evaluate(e => e.clientHeight <= 40));
        }
        if (scene === 'week') { await button('Plan next week').click(); await inspect('week-next'); await page.click('[data-act=monday]'); await inspect('week-monday'); }
      }
    }
    assert.deepEqual(errors, []); assert.deepEqual(requests, []);
    console.log(`${passed} flows passed; all situations and key screens checked at 3 widths in light and dark`);
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
