/**
 * Canvas import — a wrapper around the document is opened, so its table gets a box.
 *
 *   node scripts/qa/canvas-import-wrapper-check.mjs
 *
 * Issue #495. htmlToCanvas() turns each TOP-LEVEL block into a box, grouping runs of
 * prose and giving tables their own box. Most real documents wrap everything in one
 * element (<div class="invoice">…</div>), so the top level held a single node and the
 * whole document, table included, became one box nobody could take apart.
 *
 * Runs the real importer under jsdom. Grouping prose into one box is unchanged and
 * deliberate (see the "Consecutive flow blocks are grouped into ONE box" comment in
 * canvasModel.js): this only asserts what happens to wrappers.
 */
import { readFileSync, writeFileSync, rmSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

let JSDOM;
try {
    ({ JSDOM } = await import('jsdom'));
} catch {
    console.log('jsdom is not installed, so the importer cannot be exercised headlessly (npm install).');
    process.exit(0);
}
const dom = new JSDOM('<!doctype html><html><body></body></html>');
global.document = dom.window.document;
global.window = dom.window;

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const MODEL = path.join(ROOT, 'force-app', 'main', 'default', 'lwc', 'docGenCanvas', 'canvasModel.js');
const copy = path.join(os.tmpdir(), `dg-model-wrapper-${process.pid}.mjs`);
writeFileSync(copy, readFileSync(MODEL, 'utf8'));
const { htmlToCanvas } = await import(pathToFileURL(copy).href);
rmSync(copy, { force: true });

let fail = 0;
const ok = (c, m, detail) => {
    console.log((c ? '  ok  ' : ' FAIL ') + m + (!c && detail ? `\n        ${detail}` : ''));
    if (!c) fail++;
};

const CONTENT = `
  <h1>Invoice {Name}</h1>
  <p>Account number: {AccountNumber}</p>
  <p>Dear {Owner.Name}, your industry is <b>{Industry}</b>.</p>
  <table>
    <tr><th>Opportunity</th><th>Amount</th></tr>
    <tr><td>{#Opportunities}{Name}</td><td>{Amount:currency}{/Opportunities}</td></tr>
  </table>
  <p>Total: {SUM:Opportunities.Amount:currency}</p>
  <h2>Terms</h2>
  <p>Payment due in 30 days.</p>`;
const TABLE = /<table/;
const tags = (s) => (s.match(/\{[^{}]+\}/g) || []).sort().join(' ');
const SOURCE_TAGS = tags(CONTENT);

function importBody(body) {
    const { doc, report } = htmlToCanvas(
        `<html><head><style>table{width:100%}</style></head><body>${body}</body></html>`
    );
    const boxes = doc.artboards[0].boxes;
    return { boxes, html: boxes.map((b) => b.html), report };
}
const shape = (r) => r.html.map((h) => (TABLE.test(h) ? 'table' : 'text')).join(' | ');

console.log('\nthe reported case: everything inside one <div>');
const plain = importBody(CONTENT);
const wrapped = importBody(`<div class="invoice">${CONTENT}</div>`);
ok(shape(plain) === 'text | table | text', 'unwrapped baseline: text | table | text', shape(plain));
ok(shape(wrapped) === 'text | table | text', 'wrapped: the table gets its own box', shape(wrapped));
ok(wrapped.html.join('') === plain.html.join(''), 'an unstyled wrapper adds no markup: same boxes as unwrapped');
ok(tags(wrapped.html.join('')) === SOURCE_TAGS, 'every merge tag survives');
ok(
    wrapped.report.notes.some((n) => /wrapper around the content was opened/.test(n)),
    'the import report says the wrapper was opened'
);

console.log('\ntwo nested wrappers');
{
    const r = importBody(`<div class="page"><div class="content">${CONTENT}</div></div>`);
    ok(shape(r) === 'text | table | text', 'both open: text | table | text', shape(r));
}

console.log('\na <section> wrapper (a tag the sanitizer unwraps)');
{
    const r = importBody(`<section style="font-size: 10pt">${CONTENT}</section>`);
    ok(shape(r) === 'text | table | text', 'opened: text | table | text', shape(r));
    ok(r.html.join('') === plain.html.join(''), 'adds no markup, as the section carried none before');
}

console.log('\na styled wrapper carries its style to every part');
{
    const style = 'font-size: 10pt; color: #333333; margin: 20px 0; padding: 12px 0; height: 900px';
    const r = importBody(`<div style="${style}">${CONTENT}</div>`);
    ok(shape(r) === 'text | table | text', 'opened: text | table | text', shape(r));
    ok(
        r.html.every((h) => {
            const open = h.slice(0, h.indexOf('>') + 1);
            return /^<div style="/.test(open) && /font-size: 10pt/.test(open) && /color: #333333/.test(open);
        }),
        'font and colour on each part'
    );
    ok(
        r.html.every((h) => !/height: 900px/.test(h)),
        'the fixed height is not copied (it would clip each part)'
    );
    const [first, middle, last] = r.html.map((h) => h.slice(0, h.indexOf('>') + 1));
    ok(!/margin-top: 0/.test(first) && /margin-bottom: 0/.test(first), 'first part keeps the top spacing only', first);
    ok(/margin-top: 0/.test(middle) && /margin-bottom: 0/.test(middle), 'middle part keeps neither', middle);
    ok(/margin-top: 0/.test(last) && !/margin-bottom: 0/.test(last), 'last part keeps the bottom spacing only', last);
    ok(tags(r.html.join('')) === SOURCE_TAGS, 'every merge tag survives');
}

console.log('\nunchanged: cases that must import exactly as before');
{
    const framed = importBody(`<div style="border: 1px solid #000000">${CONTENT}</div>`);
    ok(framed.boxes.length === 1, 'a wrapper with a border stays one box (its frame surrounds everything)');
    ok(
        framed.report.notes.some((n) => /border or background was kept as one box/.test(n)),
        'and the report says why'
    );
    const filled = importBody(`<div style="background-color: #eeeeee">${CONTENT}</div>`);
    ok(filled.boxes.length === 1, 'a wrapper with a background stays one box');
    const noBorder = importBody(`<div style="border: none">${CONTENT}</div>`);
    ok(noBorder.boxes.length === 3, '"border: none" is not a frame: opened');
    const onlyTable = importBody(`<div class="scroll">${CONTENT.match(/<table>[\s\S]*<\/table>/)[0]}</div>`);
    ok(onlyTable.boxes.length === 1, 'a wrapper around just a table stays one box');
    const noTable = importBody(`<div class="letter">${CONTENT.replace(/<table>[\s\S]*<\/table>/, '')}</div>`);
    ok(noTable.boxes.length === 1, 'a wrapper with no table: prose stays grouped in one box');
    const pinned = importBody(`<div style="position: absolute; left: 1in; top: 1in">${CONTENT}</div>`);
    ok(pinned.boxes.length === 1 && pinned.boxes[0].mode === 'pinned', 'a positioned wrapper stays one pinned box');
}

console.log(fail ? `\n${fail} FAILED` : '\nALL PASSED');
process.exit(fail ? 1 : 0);
