// #780 — signer drawing tools in real Chrome with real PDF.js and pdf-lib.
//
//   node scripts/qa/signer-markup-browser-check.mjs
//
// Loads the signing page's viewer and drawing module on an A4 page plus a /Rotate 90 A1
// sheet and checks, with real mouse input, that:
//   - nothing changes until drawing is turned on (no layer, no button, page clicks work),
//   - a box drawn on screen is stored in PDF points where it was drawn, on both pages,
//   - zooming moves the drawing with the page,
//   - text notes and stamps are placed where tapped, undo / redo / clear behave,
//   - "Done drawing" gives the page back (layers stop taking the pointer),
//   - the markup JSON and the markup PDF come out right (same pages, marks drawn).
// Run with dependencies installed and Google Chrome available.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const repo = new URL('../../', import.meta.url);
const source = (path) => new URL('force-app/main/default/' + path, repo);
const require = createRequire(import.meta.url);
const { PDFDocument, degrees } = require(fileURLToPath(source('staticresources/pdflib/pdf-lib.min.js')));

async function documentBase64() {
    const doc = await PDFDocument.create();
    doc.addPage([595, 842]).drawText('Signature: @@SIG-0@@', { x: 120, y: 600, size: 14 });
    doc.addPage([1684, 2384]).setRotation(degrees(90));
    return Buffer.from(await doc.save()).toString('base64');
}

const raw = (await readFile(source('pages/DocGenSignaturePdf.page'), 'utf8')).replace(/\r\n/g, '\n');
const viewerStart = raw.indexOf('var DocGenPdfViewer = (function');
const viewer = raw
    .slice(viewerStart, raw.indexOf('</script>', viewerStart))
    .replaceAll(/\{!URLFOR\(\$Resource\.pdfjs4, '([^']+)'\)\}/g, '/$1');
const markupStart = raw.indexOf('var DocGenMarkup = (function');
const markupModule = raw.slice(markupStart, raw.indexOf('</script>', markupStart));
const css = raw.slice(raw.indexOf('<style>'), raw.indexOf('</style>') + '</style>'.length);
const statePdf = raw
    .slice(raw.indexOf('<div id="state-pdf"'), raw.indexOf('<!-- STATE: Processing -->'))
    .replace(' style="display: none"', '');
const dialogAt = raw.lastIndexOf('<div', raw.indexOf('id="markup-text-dialog"'));
const textDialog = raw.slice(dialogAt, raw.indexOf('<!-- ===== SIGNING MODAL'));
const pdfLib = await readFile(source('staticresources/pdflib/pdf-lib.min.js'), 'utf8');
const base64 = await documentBase64();

const browser = await chromium.launch({ channel: 'chrome' });
let passed = 0;
const ok = (label) => {
    passed++;
    console.log('  ok  ' + label);
};

try {
    const page = await browser.newPage({ viewport: { width: 1280, height: 900 }, deviceScaleFactor: 2 });
    page.on('pageerror', (err) => {
        throw err;
    });
    page.on('dialog', (d) => d.dismiss());
    await page.route('http://signing.test/**', async (route) => {
        const path = new URL(route.request().url()).pathname;
        if (path.endsWith('.js')) {
            return route.fulfill({
                contentType: 'text/javascript',
                body: await readFile(source('staticresources/pdfjs4' + path))
            });
        }
        return route.fulfill({
            contentType: 'text/html',
            body:
                '<!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">' +
                css +
                statePdf +
                textDialog +
                '<script>' +
                pdfLib +
                '</script><script>' +
                viewer +
                '</script><script>' +
                markupModule +
                '</script>'
        });
    });
    await page.goto('http://signing.test/');
    await page.evaluate(async (b64) => {
        await DocGenPdfViewer.render(b64, document.querySelector('#pdf-viewer-container'));
    }, base64);

    // ---- Off until enabled ----
    assert.equal(await page.locator('svg.dg-markup-layer').count(), 0);
    assert.equal(await page.locator('#btn-markup').isVisible(), false);
    assert.equal(await page.locator('#markup-toolbar').isVisible(), false);
    ok('nothing changes until drawing is turned on');

    await page.evaluate(() => DocGenMarkup.enable());
    assert.equal(await page.locator('svg.dg-markup-layer').count(), 2, 'one layer per page');
    assert.equal(await page.locator('#btn-markup').isVisible(), true);
    const idle = await page.evaluate(
        () => getComputedStyle(document.querySelector('svg.dg-markup-layer')).pointerEvents
    );
    assert.equal(idle, 'none', 'layer ignores the pointer until a tool is chosen');
    ok('enabling adds a layer per page and the Mark up button');

    // Client point for a PDF point, through the same viewport the page uses.
    const clientFor = (pageNum, x, y) =>
        page.evaluate(
            ([n, px, py]) => {
                const p = DocGenPdfViewer.markupPages().find((e) => e.pageNum === n);
                const v = p.viewport.convertToViewportPoint(px, py);
                const r = p.wrapEl.getBoundingClientRect();
                return [r.left + (v[0] * r.width) / p.viewport.width, r.top + (v[1] * r.height) / p.viewport.height];
            },
            [pageNum, x, y]
        );
    const scrollTo = (pageNum, x, y) =>
        page.evaluate(
            ([n, px, py]) => {
                const p = DocGenPdfViewer.markupPages().find((e) => e.pageNum === n);
                const v = p.viewport.convertToViewportPoint(px, py);
                const r = p.wrapEl.getBoundingClientRect();
                const c = document.querySelector('#pdf-viewer-container');
                const cr = c.getBoundingClientRect();
                c.scrollTop += r.top + (v[1] * r.height) / p.viewport.height - (cr.top + cr.height / 2);
                c.scrollLeft += r.left + (v[0] * r.width) / p.viewport.width - (cr.left + cr.width / 2);
            },
            [pageNum, x, y]
        );
    async function drag(pageNum, from, to) {
        await scrollTo(pageNum, (from[0] + to[0]) / 2, (from[1] + to[1]) / 2);
        const a = await clientFor(pageNum, from[0], from[1]);
        const b = await clientFor(pageNum, to[0], to[1]);
        await page.mouse.move(a[0], a[1]);
        await page.mouse.down();
        await page.mouse.move((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, { steps: 4 });
        await page.mouse.move(b[0], b[1], { steps: 4 });
        await page.mouse.up();
    }
    const marks = () => page.evaluate(() => JSON.parse(DocGenMarkup.toJson() || '{"marks":[]}').marks);
    const near = (a, b, tol, label) => assert.ok(Math.abs(a - b) <= tol, `${label}: ${a} vs ${b}`);

    // ---- Drawing in PDF points ----
    await page.click('#btn-markup');
    assert.equal(await page.locator('#markup-toolbar').isVisible(), true);
    await page.click('#markup-toolbar [data-tool="box"]');
    await drag(1, [100, 500], [300, 400]);
    let list = await marks();
    assert.equal(list.length, 1);
    assert.equal(list[0].t, 'box');
    assert.equal(list[0].p, 1);
    [100, 500, 300, 400].forEach((v, i) => near(list[0].pts[i], v, 2, 'A4 box point ' + i));
    ok('a box drawn on an A4 page is stored in PDF points where it was drawn');

    await drag(2, [400, 800], [700, 1100]);
    list = await marks();
    assert.equal(list[1].p, 2);
    [400, 800, 700, 1100].forEach((v, i) => near(list[1].pts[i], v, 4, 'rotated A1 box point ' + i));
    ok('on a /Rotate 90 A1 sheet too');

    // ---- Zoom keeps the drawing on the page ----
    const rectOf = () =>
        page.evaluate(() => {
            const r = document.querySelectorAll('svg.dg-markup-layer')[0].querySelector('rect').getBoundingClientRect();
            return [r.left, r.top, r.width, r.height];
        });
    await page.locator('#pdf-viewer-container').focus();
    await page.keyboard.press('+');
    await page.keyboard.press('+');
    await page.waitForTimeout(400);
    const zoomed = await rectOf();
    const corner = await clientFor(1, 100, 500);
    near(zoomed[0], corner[0], 2, 'zoomed box left');
    near(zoomed[1], corner[1], 2, 'zoomed box top');
    ok('zooming moves the drawing with the page');
    await page.click('#pdf-zoom-fit');
    await page.waitForTimeout(300);

    // ---- Text and stamps ----
    await page.click('#markup-toolbar [data-tool="text"]');
    await scrollTo(1, 150, 300);
    let at = await clientFor(1, 150, 300);
    await page.mouse.click(at[0], at[1]);
    assert.equal(await page.locator('#markup-text-dialog').isVisible(), true);
    await page.fill('#markup-text-input', 'Check clause 4 ₹');
    await page.click('#markup-text-add');
    list = await marks();
    const note = list[2];
    assert.equal(note.t, 'text');
    assert.equal(note.s, 'Check clause 4 ?', 'characters the PDF cannot show become ?');
    near(note.pts[0], 150, 2, 'note x');
    assert.ok(note.pts[1] < 300 && note.pts[1] > 280, 'baseline one line below the tap: ' + note.pts[1]);
    ok('a note is placed where tapped, as plain text the PDF can show');

    await page.click('#markup-toolbar [data-tool="stamp"]');
    assert.equal(await page.locator('#markup-stamp').isVisible(), true);
    await page.selectOption('#markup-stamp', 'Approved with changes');
    at = await clientFor(1, 350, 250);
    await page.mouse.click(at[0], at[1]);
    list = await marks();
    assert.equal(list[3].t, 'stamp');
    assert.equal(list[3].s, 'Approved with changes');
    ok('stamps use the chosen label');

    // ---- Undo, redo, clear ----
    await page.click('#markup-undo');
    assert.equal((await marks()).length, 3);
    await page.click('#markup-redo');
    assert.equal((await marks()).length, 4);
    await page.click('#markup-clear');
    assert.equal((await marks()).length, 0);
    assert.equal(await page.locator('#markup-redo').isDisabled(), true);
    await page.click('#markup-undo');
    assert.equal((await marks()).length, 4, 'clear can be undone');
    assert.equal(await page.locator('#btn-markup').textContent(), 'Mark up (4)');
    ok('undo, redo and clear mine work');

    // ---- A tap is not a shape ----
    await page.click('#markup-toolbar [data-tool="circle"]');
    at = await clientFor(1, 400, 600);
    await scrollTo(1, 400, 600);
    at = await clientFor(1, 400, 600);
    await page.mouse.click(at[0], at[1]);
    assert.equal((await marks()).length, 4, 'a tap with a shape tool adds nothing');
    ok('a stray tap adds no empty shape');

    // ---- Done drawing ----
    await page.click('#markup-done');
    assert.equal(await page.locator('#markup-toolbar').isVisible(), false);
    const after = await page.evaluate(() =>
        [...document.querySelectorAll('svg.dg-markup-layer')].map((s) => getComputedStyle(s).pointerEvents)
    );
    assert.deepEqual(after, ['none', 'none']);
    assert.equal((await page.locator('svg.dg-markup-layer rect').count()) >= 2, true, 'marks stay visible');
    ok('Done drawing gives the page back and keeps the marks visible');

    // ---- JSON and PDF out ----
    const json = JSON.parse(await page.evaluate(() => DocGenMarkup.toJson()));
    assert.deepEqual(Object.keys(json.pages).sort(), ['1', '2']);
    assert.deepEqual(json.pages['1'], [0, 0, 595, 842]);
    assert.deepEqual(json.pages['2'], [0, 0, 1684, 2384]);
    const outB64 = await page.evaluate(async (b64) => {
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
        const out = await DocGenMarkup.buildMarkupPdf(bytes);
        let s = '';
        for (let i = 0; i < out.length; i++) s += String.fromCharCode(out[i]);
        return btoa(s);
    }, base64);
    const out = await PDFDocument.load(Buffer.from(outB64, 'base64'));
    assert.equal(out.getPageCount(), 2);
    assert.equal(out.getPage(1).getRotation().angle, 90, 'rotation kept');
    assert.ok(Buffer.from(outB64, 'base64').length > Buffer.from(base64, 'base64').length, 'marks were added');
    assert.match(await page.evaluate(() => DocGenMarkup.declineNote()), /4 drawing marks \(pages 1, 2\)/);
    ok('markup JSON and the markup PDF come out right');
} finally {
    await browser.close();
}
console.log('\nPASS: ' + passed + '  FAIL: 0');
