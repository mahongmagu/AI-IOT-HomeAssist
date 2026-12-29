const fs = require('fs');
const a = fs.readFileSync('devices.json', 'utf8');
const b = fs.readFileSync('devices.json.20261129', 'utf8');
console.log('current length:', a.length, 'parses-without-last-char:', (() => {
  try { JSON.parse(a.slice(0, -1)); return true; } catch (e) { return e.message; }
})());
console.log('backup parses:', (() => {
  try { JSON.parse(b); return true; } catch (e) { return e.message; }
})());

const stripUpdated = s => s.replace(/"lastUpdated": "[^"]*"/g, '"lastUpdated": "<TS>"');
const a2 = stripUpdated(a.slice(0, -1));
const b2 = stripUpdated(b);

if (a2 === b2) {
  console.log('After removing trailing } and normalizing lastUpdated: IDENTICAL to backup');
} else {
  let i = 0;
  while (i < Math.min(a2.length, b2.length) && a2[i] === b2[i]) i++;
  console.log('first diff at char', i);
  console.log('A context:', JSON.stringify(a2.slice(Math.max(0, i - 80), i + 80)));
  console.log('B context:', JSON.stringify(b2.slice(Math.max(0, i - 80), i + 80)));
}

console.log('current last 8 chars:', JSON.stringify(a.slice(-8)));
console.log('backup last 8 chars:', JSON.stringify(b.slice(-8)));