/** #780 — run the signing page's real drawing-mark code with vendored pdf-lib.
 * Run: node scripts/qa/signer-markup-check.mjs
 * Apex tests (DocGenSignerMarkupTest) cover the server side: switches, JSON checks, the
 * saved marks, the decline markup file and the certificate line. This check covers what
 * only the browser does: the markup JSON it sends, and the marks it draws into the PDF —
 * every tool, in PDF points, on upright and rotated pages, under the signatures.
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { inflateSync } from 'node:zlib';

const require = createRequire(import.meta.url);
const PDFLib = require('../../force-app/main/default/staticresources/pdflib/pdf-lib.min.js');
const page = readFileSync(
    new URL('../../force-app/main/default/pages/DocGenSignaturePdf.page', import.meta.url),
    'utf8'
).replace(/\r\n/g, '\n');

const moduleStart = page.indexOf('var DocGenMarkup = (function () {');
assert.ok(moduleStart > 0, 'Find the DocGenMarkup module in DocGenSignaturePdf.page');
const moduleSource = page.slice(moduleStart);

/** Returns the source of a helper inside the DocGenMarkup module, braces balanced. */
function extract(name) {
    const at = moduleSource.indexOf('function ' + name + '(');
    assert.ok(at >= 0, 'Find ' + name + ' in the DocGenMarkup module');
    const open = moduleSource.indexOf('{', at);
    let depth = 0;
    for (let i = open; i < moduleSource.length; i++) {
        if (moduleSource[i] === '{') depth++;
        else if (moduleSource[i] === '}' && --depth === 0) return moduleSource.slice(at, i + 1);
    }
    throw new Error('Unbalanced ' + name);
}
const constants = moduleSource.slice(moduleSource.indexOf('var STAMP_LABELS'), moduleSource.indexOf('var SVG_NS'));
const names = [
    'markupRgb',
    'markupRound',
    'markupPageScale',
    'markupAxes',
    'markupSafeText',
    'markupArrowHead',
    'markupStampFrame',
    'markupDocument',
    'drawMarksOnPdf'
];
const M = new Function(
    'PDFLib',
    constants + names.map(extract).join('\n') + '\nreturn {' + names.join(',') + ', MAX_MARKS, STAMP_LABELS };'
)(PDFLib);

let passed = 0;
async function check(label, fn) {
    await fn();
    passed++;
    console.log('  ok  ' + label);
}

/** Every content stream of a page, inflated, as one string. */
function pageContent(doc, index) {
    const node = doc.getPages()[index].node;
    const contents = node.Contents();
    const refs = contents instanceof PDFLib.PDFArray ? contents.asArray() : [node.get(PDFLib.PDFName.of('Contents'))];
    return refs
        .map((ref) => {
            const stream = doc.context.lookup(ref);
            const bytes = stream.getContents();
            const filter = stream.dict.get(PDFLib.PDFName.of('Filter'));
            return Buffer.from(filter ? inflateSync(bytes) : bytes).toString('latin1');
        })
        .join('\n');
}

async function blankDoc(sizes) {
    const doc = await PDFLib.PDFDocument.create();
    sizes.forEach(([w, h, rotate]) => {
        const p = doc.addPage([w, h]);
        if (rotate) p.setRotation(PDFLib.degrees(rotate));
    });
    return PDFLib.PDFDocument.load(await doc.save());
}

const A4 = [0, 0, 595, 842];
const allTools = [
    { t: 'pen', p: 1, c: 'red', w: 2, pts: [100, 100, 120, 130, 140, 110] },
    { t: 'box', p: 1, c: 'blue', w: 2, pts: [200, 200, 300, 260] },
    { t: 'circle', p: 1, c: 'green', w: 2, pts: [320, 200, 420, 260] },
    { t: 'arrow', p: 1, c: 'black', w: 2, pts: [100, 400, 250, 400] },
    { t: 'line', p: 1, c: 'red', w: 4, pts: [100, 450, 250, 500] },
    { t: 'highlight', p: 1, c: 'red', w: 2, pts: [100, 600, 400, 620] },
    { t: 'text', p: 1, c: 'blue', fs: 12, r: 0, pts: [100, 700], s: 'Check clause 4\nSecond line' },
    { t: 'stamp', p: 1, c: 'green', fs: 16, r: 0, pts: [350, 700], s: 'Approved' }
];

await check('axes follow the page rotation as the signer sees it', () => {
    assert.deepEqual(M.markupAxes(0), { ux: 1, uy: 0, vx: -0, vy: 1 });
    assert.deepEqual(M.markupAxes(90), { ux: 0, uy: 1, vx: -1, vy: 0 });
    assert.deepEqual(M.markupAxes(180), { ux: -1, uy: 0, vx: -0, vy: -1 });
    assert.deepEqual(M.markupAxes(270), { ux: 0, uy: -1, vx: 1, vy: 0 });
    assert.deepEqual(M.markupAxes(-90), M.markupAxes(270));
});

await check('notes keep only text the standard PDF fonts can draw, 500 characters at most', () => {
    assert.equal(M.markupSafeText('Café 4\r\nnext'), 'Café 4\nnext');
    assert.equal(M.markupSafeText('Price ₹500 ✓'), 'Price ?500 ?');
    assert.equal(M.markupSafeText('x'.repeat(600)).length, 500);
    assert.equal(M.markupSafeText(null), '');
});

await check('larger sheets get proportionally larger strokes and text', () => {
    assert.equal(M.markupPageScale(A4), 1);
    assert.equal(M.markupPageScale([0, 0, 100, 100]), 1, 'never smaller than A4');
    const a1 = M.markupPageScale([0, 0, 1684, 2384]);
    assert.ok(a1 > 2.8 && a1 < 2.9, 'A1 is about 2.83x A4, got ' + a1);
});

await check('arrow head points at the end of the line', () => {
    const head = M.markupArrowHead(0, 0, 100, 0, 2);
    assert.deepEqual(head.slice(0, 2), [100, 0]);
    assert.ok(head[2] < 100 && head[4] < 100, 'both corners behind the tip');
    assert.equal(head[3], -head[5], 'corners mirror about the line');
    const tiny = M.markupArrowHead(0, 0, 5, 0, 10);
    assert.ok(100 - tiny[2] > 0 && 5 - tiny[2] <= 3, 'head never longer than 60% of a short line');
});

await check('stamp frame wraps the label on upright and rotated pages', () => {
    const up = M.markupStampFrame(100, 100, 60, 10, 0);
    assert.ok(up.x < 100 && up.y < 100, 'frame starts left of and below the baseline');
    assert.ok(up.y + up.height > 100 + 10 * 0.72, 'frame top clears the capitals');
    assert.ok(up.x + up.width > 160, 'frame right clears the label');
    const turned = M.markupStampFrame(100, 100, 60, 10, 90);
    // On a /Rotate 90 page, "down" as seen is user-space +x and "left" is -y.
    assert.ok(turned.x > 100 && turned.y < 100, 'corner moves with the rotation');
});

await check('markup JSON carries the marks and the box of each page they are on', () => {
    assert.equal(M.markupDocument([], { 1: A4 }), '');
    const json = JSON.parse(M.markupDocument(allTools, { 1: A4, 2: A4 }));
    assert.equal(json.v, 1);
    assert.deepEqual(Object.keys(json.pages), ['1'], 'only pages with marks');
    assert.deepEqual(json.pages['1'], A4);
    assert.equal(json.marks.length, allTools.length);
    // The keys DocGenSignerMarkup.readMark checks, and nothing else.
    json.marks.forEach((mark) => {
        const keys = Object.keys(mark).sort().join(',');
        const expected = mark.t === 'text' || mark.t === 'stamp' ? 'c,fs,p,pts,r,s,t' : 'c,p,pts,t,w';
        assert.equal(keys, expected, mark.t + ' keys');
    });
    assert.ok(M.STAMP_LABELS.includes('Approved with changes'));
    assert.equal(M.MAX_MARKS, 500, 'matches DocGenSignerMarkup.MAX_MARKS');
});

await check('every tool draws into the PDF in PDF points', async () => {
    const doc = await blankDoc([[595, 842]]);
    const fonts = await Promise.all([
        doc.embedFont(PDFLib.StandardFonts.Helvetica),
        doc.embedFont(PDFLib.StandardFonts.HelveticaBold)
    ]);
    assert.equal(M.drawMarksOnPdf(doc, allTools, fonts[0], fonts[1]), allTools.length);
    const saved = await PDFLib.PDFDocument.load(await doc.save());
    const content = pageContent(saved, 0);
    assert.match(content, /100 -100 m|100 100 m/, 'pen starts at its first point');
    assert.match(content, /1 0 0 1 200 200 cm[\s\S]*?100 60 l/, 'box at its corner and size');
    assert.match(
        content,
        /\/GS-\d+ gs[\s\S]*?1 0 0 1 100 600 cm[\s\S]*?300 20 l/,
        'highlight see-through, at its corner'
    );
    assert.match(content, /1 0 0 1 320 230 m|320 230 m/, 'circle from its left edge, mid-height');
    assert.match(content, /100 400 m/, 'arrow starts at its first point');
    assert.match(content, /1 0 0 1 100 700 Tm/, 'note first line at its baseline');
    assert.match(content, /1 0 0 1 100 685\.6 Tm/, 'note second line 1.2 lines lower');
    assert.match(content, /1 0 0 1 350 700 Tm/, 'stamp label at its baseline');
    assert.match(content, /1 0 0 1 343\.6 690\.08 cm/, 'stamp frame around the label');
    assert.match(content, /0\.86 0\.15 0\.15 RG/, 'red stroke');
    assert.match(content, /0\.15 0\.39 0\.92 rg/, 'blue text fill');
});

await check('on a /Rotate 90 page, text and stamps are drawn turned with the page', async () => {
    const doc = await blankDoc([[595, 842, 90]]);
    const fonts = await Promise.all([
        doc.embedFont(PDFLib.StandardFonts.Helvetica),
        doc.embedFont(PDFLib.StandardFonts.HelveticaBold)
    ]);
    const marks = [
        { t: 'text', p: 1, c: 'black', fs: 10, r: 90, pts: [200, 300], s: 'one\ntwo' },
        { t: 'stamp', p: 1, c: 'red', fs: 10, r: 90, pts: [300, 300], s: 'Revise' }
    ];
    M.drawMarksOnPdf(doc, marks, fonts[0], fonts[1]);
    const content = pageContent(await PDFLib.PDFDocument.load(await doc.save()), 0);
    assert.match(content, /\S+ 1 -1 \S+ 200 300 Tm/, 'note turned 90 degrees at its anchor');
    // Seen on screen, the next line is lower; in user space that is +x on this page.
    assert.match(content, /\S+ 1 -1 \S+ 212 300 Tm/, 'second line one line "down" as the signer sees it');
    assert.match(content, /\S+ 1 -1 \S+ 300 300 Tm/, 'stamp label turned with the page');
});

await check('marks on pages that are not in the PDF are skipped, not thrown', async () => {
    const doc = await blankDoc([[595, 842]]);
    const fonts = [await doc.embedFont('Helvetica'), await doc.embedFont('Helvetica-Bold')];
    const drawn = M.drawMarksOnPdf(
        doc,
        [
            { t: 'box', p: 3, c: 'red', w: 1, pts: [1, 1, 5, 5] },
            { t: 'circle', p: 1, c: 'red', w: 1, pts: [10, 10, 10, 40] }
        ],
        fonts[0],
        fonts[1]
    );
    assert.equal(drawn, 0, 'missing page and a zero-width circle draw nothing');
});

await check('marks go in before the signatures, so signatures sit on top', () => {
    const composite = page.slice(page.indexOf('function compositeAndFinalize('));
    const marksAt = composite.indexOf('DocGenMarkup.drawOnPdf(doc, helv, helvBold)');
    const spotsAt = composite.indexOf('guided.spots.forEach(function (spot) {');
    assert.ok(marksAt > 0 && spotsAt > marksAt, 'drawOnPdf runs before the signature loop');
    assert.ok(
        composite.indexOf('saveMarkupBeforeSigning()') < composite.indexOf('getCertificateData'),
        'marks are saved before the certificate data is read'
    );
});

await check('drawing never turns on without the server flag, and only on guided signing', () => {
    const enableAt = page.indexOf('DocGenMarkup.enable();');
    const guard = page.lastIndexOf('if (', enableAt);
    assert.match(page.slice(guard, enableAt), /signerData\.allowDrawing === true/);
    assert.ok(page.lastIndexOf('guided = { spots: spots };', enableAt) > 0, 'after guided signing is set up');
    assert.equal(page.split('DocGenMarkup.enable();').length - 1, 1, 'one place turns it on');
});

console.log('\nPASS: ' + passed + '  FAIL: 0');
