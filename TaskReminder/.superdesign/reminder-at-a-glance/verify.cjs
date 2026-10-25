const assert = require('node:assert/strict');
const path = require('node:path');
const { chromium } = require('/Users/zhangwenxin/.npm/_npx/e41f203b7505f1fb/node_modules/playwright');

(async () => {
  const browser = await chromium.launch({ headless: true });
  try {
    const page = await browser.newPage({ viewport: { width: 1000, height: 800 }, deviceScaleFactor: 2 });
    const errors = [];
    page.on('pageerror', error => errors.push(String(error)));
    await page.goto('file://' + path.join(__dirname, 'prototype.html'));
    for (const theme of ['light', 'dark']) {
      if ((await page.locator('body').getAttribute('class') === 'dark') !== (theme === 'dark')) await page.locator('#theme').click();
      for (const width of [1000, 640, 570]) {
        await page.setViewportSize({ width, height: 800 });
        for (const scene of ['standard', 'planned', 'steps', 'plannedSteps']) {
          await page.locator(`[data-scene="${scene}"]`).click();
          for (const stress of [false, true]) {
            if ((await page.locator('#stress').getAttribute('aria-pressed') === 'true') !== stress) await page.locator('#stress').click();
            await page.locator('#snooze-duration').fill('480');
            await page.locator('#snooze').click();
            const layout = await page.locator('.window').evaluate(window => {
              const box = window.getBoundingClientRect();
              const visible = el => el.getClientRects().length > 0;
              return {
                size: [box.width, box.height],
                overflow: [...window.querySelectorAll('button,input,.title,.note,.map,.feedback,.priority-summary,.label,.quadrant,.axes span,.status')].filter(visible).filter(el => {
                  const r = el.getBoundingClientRect();
                  return r.top < box.top || r.bottom > box.bottom || r.left < box.left || r.right > box.right;
                }).map(el => el.id || el.className),
                bodyOverlap: [...window.querySelectorAll('.left > *, .right > *')].filter(visible).some(el => el.getBoundingClientRect().bottom > window.querySelector('.feedback').getBoundingClientRect().top + 1),
                footerOverflow: window.querySelector('.footer').scrollWidth > window.querySelector('.footer').clientWidth + 1,
                scrollable: window.scrollHeight > window.clientHeight + 1
              };
            });
            assert.deepEqual(layout.overflow, [], `${width}/${scene}/${stress}: clipped ${JSON.stringify(layout)}`);
            assert.equal(layout.footerOverflow, false, `${width}/${scene}: footer overflow`);
            assert.equal(layout.bodyOverlap, false, `${width}/${scene}/${stress}: body overlaps feedback`);
            assert.equal(layout.scrollable, false, `${width}/${scene}/${stress}: window scrolls`);
          }
        }
      }
      if (theme === 'dark') await page.screenshot({ path: '/tmp/reminder-typography-narrow.png' });
    }
    await page.setViewportSize({ width: 1000, height: 800 });
    await page.locator('[data-scene="standard"]').click();
    await page.locator('#stress').click();
    const duration = page.locator('#duration');
    await duration.hover();
    assert.equal(await duration.inputValue(), '30', 'Hover must not edit the value');
    await page.mouse.wheel(0, -40);
    assert.equal(await duration.inputValue(), '35');
    await duration.fill('125');
    await duration.press('Enter');
    assert.equal(await duration.inputValue(), '125');
    await duration.fill('999');
    await duration.press('Enter');
    assert.equal(await duration.inputValue(), '480');
    await duration.fill('30');
    await page.locator('#plus').click();
    assert.equal(await page.locator('#percent').textContent(), '10%');
    await page.locator('#map').focus();
    await page.keyboard.press('ArrowLeft');
    assert.match(await page.locator('#map').getAttribute('aria-valuetext'), /Importance 65 percent/);
    await page.locator('#date-open').click();
    await page.locator('#exact-date').fill('2026-10-28');
    await page.locator('#date-save').click();
    assert.equal(await page.locator('#due-status').textContent(), 'Upcoming');
    await page.locator('#date-open').click();
    await page.locator('#exact-date').fill('2026-10-24');
    await page.locator('#date-save').click();
    await page.locator('[data-scene="planned"]').click();
    await page.locator('#snooze-duration').fill('60');
    await page.locator('#snooze').click();
    assert.match(await page.locator('#feedback').textContent(), /Choose a shorter duration/);
    await page.locator('[data-scene="steps"]').click();
    await page.locator('#steps-open').click();
    await page.locator('#step-choice').selectOption('Review incorrect answers');
    await page.locator('#step-save').click();
    assert.equal(await page.locator('#title').textContent(), 'Review incorrect answers');
    await page.reload();
    const compactSize = await page.locator('.window').evaluate(el => ({ width: el.offsetWidth, height: el.offsetHeight }));
    assert.equal(compactSize.width, 620);
    assert.ok(compactSize.height <= 340, 'Ordinary reminder must not reserve blank body space');
    assert.equal(await page.locator('#feedback').isVisible(), false, 'Empty feedback must not reserve space');
    await page.screenshot({ path: '/tmp/reminder-at-a-glance-light.png' });
    await page.locator('.window').screenshot({ path: '/tmp/reminder-at-a-glance-window.png' });
    await page.locator('#theme').click();
    await page.screenshot({ path: '/tmp/reminder-at-a-glance-dark.png' });
    await page.locator('[data-scene="planned"]').click();
    await page.locator('#stress').click();
    await page.locator('#snooze-duration').fill('60');
    await page.locator('#snooze').click();
    await page.screenshot({ path: '/tmp/reminder-at-a-glance-stress.png' });
    assert.deepEqual(errors, []);
    console.log(`Ordinary reminder: ${compactSize.width} × ${compactSize.height}px; empty feedback collapsed.`);
    console.log('PASS: 48 light/dark layout states; no clipping, scrolling, or footer overflow; hover, wheel, precise input, bounds, progress, priority keyboard, date editing, planned snooze error, step choice; light/dark screenshots.');
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exit(1); });
