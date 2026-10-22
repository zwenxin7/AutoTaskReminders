// Run with Node. Tests use only the fictional data in the design prototype.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const html = fs.readFileSync(path.join(__dirname, 'prototype.html'), 'utf8');
const script = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)][0][1];
new Function(script);
const names = ['deadlinePressureHours', 'effective', 'rankScore'];
const helpers = script.split('\n').filter(line =>
  line.startsWith('const tasks=') || names.some(name => line.startsWith(`function ${name}(`))
).join('\n');
const context = {};
vm.createContext(context);
vm.runInContext(helpers + `
  globalThis.order = tasks.slice().sort((a,b) => rankScore(b)-rankScore(a)).map(t => t.id);
  globalThis.fallback = rankScore({priority:'High', dueHours:72, urgency:0});
  globalThis.floor = effective({dueHours:2, urgency:0});
`, context);
// A very important task due tomorrow must outrank a small-impact task due today.
assert.deepEqual(Array.from(context.order), ['feedback', 'research', 'proposal', 'sprint']);
assert.equal(context.fallback, 67);
assert.equal(context.floor, .95);
assert.ok(!script.includes('setup()+sidePreview()'), 'Hidden old panels must not alter timer state');
console.log('PASS: JavaScript syntax, recommendation order, fallback, urgency floor, single setup panel.');
