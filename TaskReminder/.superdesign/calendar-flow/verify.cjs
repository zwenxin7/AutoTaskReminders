const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require('/Users/zhangwenxin/.npm/_npx/e41f203b7505f1fb/node_modules/playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1440, height: 940 }, deviceScaleFactor: 1.5 });
    const errors = [];
    page.on('pageerror', e => errors.push(String(e)));
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    const state = () => page.evaluate(() => prototypeState());
    const scroll = n => page.locator('#grid-scroll').evaluate((e, n) => { e.scrollTop = n; }, n);
    const center = r => ({ x: r.x + r.width / 2, y: r.y + r.height / 2 });
    async function start(source, day, minute) {
      const r = await page.locator(source).boundingBox();
      const lane = await page.locator(`.lane[data-date="${day}"]`).boundingBox();
      const p = center(r);
      await page.mouse.move(p.x, p.y);
      await page.mouse.down();
      const x = lane.x + lane.width / 2, y = lane.y + minute / 60 * 64;
      await page.mouse.move(x, y, { steps: 10 });
      return { x, y };
    }
    assert.equal(await page.locator('.lane').count(), 7);
    assert.equal((await page.locator('#sidebar').boundingBox()).width, 302);
    assert.ok((await page.locator('#new-button').boundingBox()).width <= 30);
    assert.ok((await page.locator('#allday').boundingBox()).height <= 30);
    await page.screenshot({ path: path.join(__dirname, 'overview.png') });
    // Fresh pointer reproduction: preview cannot mutate the saved plan.
    await scroll(8 * 64);
    const before = await state();
    await start('[data-source="goodfire"]', '2026-11-05', 14 * 60 + 7);
    assert.equal((await state()).blocks.length, before.blocks.length);
    assert.match(await page.locator('#drag-tag').textContent(), /Thu.*2:00 PM/);
    await page.screenshot({ path: path.join(__dirname, 'drag-preview.png') });
    await page.mouse.up();
    let current = await state();
    assert.equal(current.blocks.length, before.blocks.length + 1);
    const added = current.blocks.at(-1);
    assert.equal(added.date, '2026-11-05'); assert.equal(added.start, 840);
    assert.deepEqual(current.blocks.find(b => b.id === 'p1'), before.blocks.find(b => b.id === 'p1'));
    assert.match(await page.locator('[data-planned="goodfire"]').textContent(), /60 min planned · 2 sessions/);
    assert.equal(current.tasks.find(t => t.id === 'goodfire').due, '2026-11-02');
    // A second pointer gesture follows continuously and commits only on release.
    let r = await page.locator(`[data-block="${added.id}"]`).boundingBox();
    const dest = await page.locator('.lane[data-date="2026-11-06"]').boundingBox();
    await page.mouse.move(r.x + 20, r.y + 14); await page.mouse.down();
    await page.mouse.move(dest.x + 25, r.y + 14 + 32, { steps: 8 });
    assert.equal((await state()).blocks.find(b => b.id === added.id).date, '2026-11-05');
    await page.mouse.up();
    assert.equal((await state()).blocks.find(b => b.id === added.id).date, '2026-11-06');
    assert.equal((await state()).blocks.find(b => b.id === added.id).start, 870);
    // Resize the same session, cancel another drag, and undo only the resize.
    r = await page.locator(`[data-block="${added.id}"] .resize.bottom`).boundingBox();
    await page.mouse.move(r.x + r.width / 2, r.y + r.height / 2); await page.mouse.down();
    await page.mouse.move(r.x + r.width / 2, r.y + r.height / 2 + 32, { steps: 8 }); await page.mouse.up();
    assert.equal((await state()).blocks.find(b => b.id === added.id).duration, 60);
    const saved = JSON.stringify((await state()).blocks);
    await start(`[data-block="${added.id}"]`, '2026-11-07', 15 * 60);
    await page.keyboard.press('Escape'); await page.mouse.up();
    assert.equal(JSON.stringify((await state()).blocks), saved);
    await page.locator('#undo').click();
    assert.equal((await state()).blocks.find(b => b.id === added.id).duration, 30);
    // Edge autoscroll, then cancel without creating another session.
    r = await page.locator('[data-source="goodfire"]').boundingBox();
    const viewport = await page.locator('#grid-scroll').boundingBox();
    const scrollBefore = await page.locator('#grid-scroll').evaluate(e => e.scrollTop);
    await page.mouse.move(r.x + 30, r.y + 18); await page.mouse.down();
    await page.mouse.move(viewport.x + 200, viewport.y + viewport.height - 8, { steps: 8 });
    await page.waitForTimeout(350);
    assert.ok(await page.locator('#grid-scroll').evaluate(e => e.scrollTop) > scrollBefore);
    await page.keyboard.press('Escape'); await page.mouse.up(); await scroll(8 * 64);
    // Week changes drive the one range control; search remains global.
    await page.locator('#next').click();
    assert.match(await page.locator('#range-button').textContent(), /Nov 9–15/);
    await page.locator('#search').fill('goodfire');
    assert.equal(await page.locator('[data-source="goodfire"]').count(), 1);
    await page.locator('#search').fill('transfer');
    assert.equal(await page.locator('[data-source="transfer"]').count(), 1);
    await page.locator('#search').fill(''); await page.locator('#today').click();
    await page.locator('#range-button').click(); await page.locator('#custom-range-button').click();
    await page.locator('#cutoff').fill('2026-11-20'); await page.locator('#apply-range').click();
    assert.equal(await page.locator('[data-source="transfer"]').count(), 1);
    await page.locator('#range-button').click(); await page.locator('[data-range="week"]').click();
    // Keep item 1's existing 300 ms hover selection in the demo's 3/5-day menu.
    await page.locator('#range-button').click(); await page.locator('[data-range="3"]').hover();
    await page.waitForTimeout(350); assert.equal((await state()).range, '3');
    await page.locator('[data-range="week"]').click();
    // Exact editing is available from the task row and keyboard, with wheel adjustment.
    await page.locator('[data-schedule="goodfire"]').click();
    assert.equal(await page.locator('#editor').isVisible(), true);
    await page.locator('#edit-date').fill('2026-11-05'); await page.locator('#edit-time').fill('16:00');
    await page.locator('#edit-duration').hover(); await page.mouse.wheel(0, 30);
    assert.equal(await page.locator('#edit-duration').inputValue(), '45');
    await page.locator('#edit-form button[type="submit"]').click();
    const exact = (await state()).blocks.at(-1);
    assert.equal(exact.start, 960); assert.equal(exact.duration, 45);
    await scroll(12 * 64);
    await page.locator(`[data-block="${exact.id}"]`).focus(); await page.keyboard.press('Enter');
    assert.equal(await page.locator('#edit-time').inputValue(), '16:00');
    await page.locator('#edit-time').fill('23:45'); await page.locator('#edit-duration').fill('45');
    await page.locator('#edit-form button[type="submit"]').click();
    assert.match(await page.locator('#edit-error').textContent(), /within one day/);
    await page.locator('#cancel').click();
    // Single-click anywhere in availability still opens editing, including its lower body.
    await scroll(8 * 64);
    const av = page.locator('[data-availability="a2"]'); r = await av.boundingBox();
    await page.mouse.click(r.x + 30, r.y + r.height - 20);
    assert.equal(await page.locator('#editor').isVisible(), true);
    assert.equal(await page.locator('#edit-title').textContent(), 'Automatic reminder time');
    await page.locator('#cancel').click();
    await page.locator('#day-view').click(); assert.equal(await page.locator('.lane').count(), 1);
    await page.locator('#week-view').click(); assert.equal(await page.locator('.lane').count(), 7);
    // Event deletion, all-day overflow and proposal confirmation remain reachable.
    await scroll(8 * 64); await page.locator('[data-event="e5"]').dblclick();
    await page.locator('#remove').click(); assert.ok(!(await state()).events.some(e => e.id === 'e5'));
    await page.locator('#undo').click();
    await page.locator('.allday-more').click(); assert.match(await page.locator('#status').textContent(), /Reading due/);
    await page.locator('.sidefoot summary').click(); await page.locator('#suggest').click();
    const count = (await state()).blocks.length; assert.equal((await state()).blocks.length, count);
    await page.locator('#suggest-cancel').click(); assert.equal((await state()).blocks.length, count);
    await page.locator('#suggest').click(); await page.locator('#suggest-apply').click();
    assert.equal((await state()).blocks.length, count + 2); await page.locator('#undo').click();
    await page.locator('.sidefoot summary').click();
    await page.locator('#theme').click(); await page.screenshot({ path: '/tmp/taskreminder-calendar-light.png' });
    await page.locator('#theme').click();
    for (const width of [1320, 1100, 900]) {
      await page.setViewportSize({ width, height: 820 });
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
      assert.ok((await page.locator('#new-button').boundingBox()).width <= 30);
    }
    await page.screenshot({ path: '/tmp/taskreminder-calendar-narrow.png' });
    await page.setViewportSize({ width: 1440, height: 940 });
    await page.reload(); await page.screenshot({ path: path.join(__dirname, 'overview.png') });
    assert.deepEqual(errors, []);
    console.log('PASS: real pointer preview/drop, independent sessions, cross-day move, resize, Escape, Undo, edge autoscroll, week-following range, global search, custom cutoff, unchanged hover filtering, exact editing/wheel, bounds, availability body click, Day/Week, event deletion, all-day overflow, suggestion confirmation, light/dark, 900–1440px, no JS errors.');
  } finally { await browser.close(); }
})().catch(e => { console.error(e); process.exit(1); });
