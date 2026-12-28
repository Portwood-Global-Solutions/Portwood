// #779 — deep zoom on large sheets in the signing viewer, in real Chrome with real PDF.js.
//
//   node scripts/qa/signing-large-sheet-zoom-check.mjs
//
// Builds a combined document (A4 + A1 + rotated A1) and checks, on a DPR-2 laptop and a
// DPR-3 phone, that zooming into an A1 sheet:
//   - draws the visible part at full device sharpness in a detail canvas,
//   - lines that detail up exactly with the page (also on a rotated sheet),
//   - keeps memory within the budget and drops the page canvas back to its base render,
//   - follows a pan, and releases the detail on Fit width,
//   - never moves a signing field (hitToPdfRect is unchanged),
// and that Fit page fits the whole sheet, while an A4-only document keeps today's controls.
// Run with dependencies installed and Google Chrome available.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright';

const repo = new URL('../../', import.meta.url);
const source = (path) => new URL('force-app/main/default/' + path, repo);
const require = createRequire(import.meta.url);
const { PDFDocument, rgb, degrees } = require(fileURLToPath(source('staticresources/pdflib/pdf-lib.min.js')));

const A1 = [1684, 2384];
const MARK = { x: 800, yBottom: 1200, w: 40, h: 40 }; // a solid red square on each A1 sheet

async function combined() {
    const doc = await PDFDocument.create();
    const a4 = doc.addPage([595, 842]);
    a4.drawText('Signature: @@SIG-0@@', { x: 120, y: 600, size: 14 });
    for (const rotate of [0, 90]) {
        const sheet = doc.addPage(A1);
        // A drawing's worth of fine detail: a dense grid and 2 pt notes.
        for (let x = 0; x <= A1[0]; x += 20) {
            sheet.drawLine({ start: { x, y: 0 }, end: { x, y: A1[1] }, thickness: 0.3, color: rgb(0.6, 0.6, 0.6) });
        }
        for (let y = 0; y <= A1[1]; y += 20) {
            sheet.drawLine({ start: { x: 0, y }, end: { x: A1[0], y }, thickness: 0.3, color: rgb(0.6, 0.6, 0.6) });
        }
        for (let y = 100; y < A1[1]; y += 200) {
            sheet.drawText('DIM 12.5 mm  NOTE: TORQUE 25 Nm  ' + y, { x: 60, y, size: 2 });
        }
        sheet.drawRectangle({ ...{ x: MARK.x, y: MARK.yBottom, width: MARK.w, height: MARK.h }, color: rgb(1, 0, 0) });
        sheet.drawText('Approved: @@SIG-1@@', { x: 1200, y: 120, size: 14 });
        if (rotate) sheet.setRotation(degrees(rotate));
    }
    return Buffer.from(await doc.save()).toString('base64');
}

async function a4Only() {
    const doc = await PDFDocument.create();
    doc.addPage([595, 842]).drawText('Signature: @@SIG-0@@', { x: 120, y: 600, size: 14 });
    return Buffer.from(await doc.save()).toString('base64');
}

const raw = await readFile(source('pages/DocGenSignaturePdf.page'), 'utf8');
const start = raw.indexOf('var DocGenPdfViewer = (function');
const viewer = raw
    .slice(start, raw.indexOf('</script>', start))
    .replaceAll(/\{!URLFOR\(\$Resource\.pdfjs4, '([^']+)'\)\}/g, '/$1');
const css = raw.slice(raw.indexOf('<style>'), raw.indexOf('</style>') + '</style>'.length);
const markup = raw
    .slice(raw.indexOf('<div id="state-pdf"'), raw.indexOf('<!-- STATE: Processing -->'))
    .replace(' style="display: none"', '');
const pdf = await combined();
const smallPdf = await a4Only();

async function open(browser, device) {
    const page = await browser.newPage(device);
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
                markup +
                '<script>' +
                viewer +
                '</script>'
        });
    });
    await page.goto('http://signing.test/');
    return page;
}

// In the page: render, place chips on the A1 marks and signing anchors, report field rects.
const setUp = async (page, base64) =>
    page.evaluate(async (b64) => {
        const container = document.querySelector('#pdf-viewer-container');
        await DocGenPdfViewer.render(b64, container);
        window.qa = { marks: {} };
        for (const pdfPage of [2, 3]) {
            const hit = DocGenPdfViewer.coordinateHit({
                pdfRect: { x: 800, yBottom: 1200, w: 40, h: 40 },
                pdfPage,
                tagText: 'mark'
            });
            const chip = DocGenPdfViewer.addChip(hit, '');
            chip.style.opacity = '0'; // a locator only; the detail canvas pixels are what is checked
            chip.id = 'mark-' + pdfPage;
            window.qa.marks[pdfPage] = hit;
        }
        return DocGenPdfViewer.locateAnchors(['@@SIG-0@@', '@@SIG-1@@']).map((h) => DocGenPdfViewer.hitToPdfRect(h));
    }, base64);

const fields = (page) =>
    page.evaluate(() =>
        DocGenPdfViewer.locateAnchors(['@@SIG-0@@', '@@SIG-1@@']).map((h) => DocGenPdfViewer.hitToPdfRect(h))
    );

const canvasPixels = (page) =>
    page.evaluate(() =>
        [...document.querySelectorAll('#pdf-viewer-container canvas')].reduce((n, c) => n + c.width * c.height, 0)
    );

// Zoom with the keyboard until the level stops rising; returns the final percentage.
async function zoomAllTheWay(page) {
    await page.locator('#pdf-viewer-container').focus();
    let last = '';
    for (let i = 0; i < 30; i++) {
        await page.keyboard.press('+');
        const level = await page.locator('#pdf-zoom-level').textContent();
        if (level === last) break;
        last = level;
    }
    return last;
}

// Wait until the sheet's detail canvas covers the mark, then read the pixel at its centre.
async function detailAtMark(page, pdfPage) {
    await page.locator('#mark-' + pdfPage).evaluate((el) => el.scrollIntoView({ block: 'center', inline: 'center' }));
    await page.waitForFunction(
        (n) => {
            const wrap = document.querySelector('#mark-' + n).parentNode;
            const detail = wrap.querySelector('canvas.dg-page-detail');
            if (!detail) return false;
            const hit = window.qa.marks[n];
            const x = parseFloat(detail.style.left);
            const y = parseFloat(detail.style.top);
            const cx = hit.box.x + hit.box.w / 2;
            const cy = hit.box.y + hit.box.h / 2;
            return (
                cx > x && cy > y && cx < x + parseFloat(detail.style.width) && cy < y + parseFloat(detail.style.height)
            );
        },
        pdfPage,
        { timeout: 20000 }
    );
    await page.waitForTimeout(1500); // let an in-flight render for this view land
    return page.evaluate((n) => {
        const wrap = document.querySelector('#mark-' + n).parentNode;
        const detail = wrap.querySelector('canvas.dg-page-detail');
        const base = wrap.querySelector('canvas:not(.dg-page-detail)');
        const hit = window.qa.marks[n];
        const ratio = detail.width / parseFloat(detail.style.width);
        const px = Math.floor((hit.box.x + hit.box.w / 2 - parseFloat(detail.style.left)) * ratio);
        const py = Math.floor((hit.box.y + hit.box.h / 2 - parseFloat(detail.style.top)) * ratio);
        const [r, g, b] = detail.getContext('2d').getImageData(px, py, 1, 1).data;
        const shown = detail.getBoundingClientRect();
        return {
            rgb: [r, g, b],
            // backing pixels per physical screen pixel (1 = fully sharp)
            sharpness: detail.width / (shown.width * window.devicePixelRatio),
            detailPixels: [...document.querySelectorAll('canvas.dg-page-detail')].reduce(
                (s, c) => s + c.width * c.height,
                0
            ),
            baseWidth: base.width,
            visibleInside: (() => {
                const v = document.querySelector('#pdf-viewer-container').getBoundingClientRect();
                const top = Math.max(v.top, shown.top - 1);
                const bottom = Math.min(v.bottom, wrap.getBoundingClientRect().bottom);
                return shown.top <= top + 1 && shown.bottom >= bottom - 1;
            })()
        };
    }, pdfPage);
}

const browser = await chromium.launch({ channel: 'chrome' });
try {
    for (const device of [
        { name: 'laptop', viewport: { width: 1000, height: 800 }, deviceScaleFactor: 2, budget: 16777216 },
        {
            name: 'phone',
            viewport: { width: 390, height: 740 },
            deviceScaleFactor: 3,
            isMobile: true,
            hasTouch: true,
            budget: 8388608
        }
    ]) {
        const { name, budget, ...options } = device;
        const page = await open(browser, options);
        const before = await setUp(page, pdf);
        const fitPage = page.locator('#pdf-zoom-page');
        assert(await fitPage.isVisible(), `${name}: Fit page shows for a document with a large sheet`);

        // Base render of the A1 sheet, before any zoom.
        const baseWidth = await page.evaluate(
            () => document.querySelector('#mark-2').parentNode.querySelector('canvas').width
        );
        const pixelsAtFit = await canvasPixels(page);

        await page.locator('#mark-2').evaluate((el) => el.scrollIntoView({ block: 'center' }));
        const level = await zoomAllTheWay(page);
        assert.equal(level, '1000%', `${name}: an A1 sheet zooms to 10x (got ${level})`);

        const flat = await detailAtMark(page, 2);
        assert.deepEqual(
            flat.rgb.slice(0, 3),
            [255, 0, 0],
            `${name}: the detail lines up with the page (red mark found)`
        );
        assert(flat.sharpness >= 0.95, `${name}: drawn at full device sharpness (${flat.sharpness.toFixed(2)})`);
        assert(
            flat.detailPixels <= budget,
            `${name}: detail within the ${budget / 1048576} MP budget (${(flat.detailPixels / 1e6).toFixed(1)} MP)`
        );
        assert(flat.baseWidth <= baseWidth * 1.2, `${name}: the page canvas stays at its base render while zoomed`);
        assert(flat.visibleInside, `${name}: the detail covers what is on screen`);
        const pixelsZoomed = await canvasPixels(page);
        assert(pixelsZoomed <= pixelsAtFit + budget, `${name}: total canvas memory stays bounded while zoomed`);
        console.log(
            `  ok  ${name}: 10x on A1 — sharpness ${flat.sharpness.toFixed(2)}, detail ${(flat.detailPixels / 1e6).toFixed(1)} MP, ` +
                `all canvases ${(pixelsAtFit / 1e6).toFixed(1)} → ${(pixelsZoomed / 1e6).toFixed(1)} MP`
        );
        assert.deepEqual(await fields(page), before, `${name}: signing fields are unchanged at 10x`);

        // Pan to the rotated sheet's mark: the detail follows and still lines up.
        const turned = await detailAtMark(page, 3);
        assert.deepEqual(turned.rgb.slice(0, 3), [255, 0, 0], `${name}: a rotated sheet lines up too`);
        assert(turned.detailPixels <= budget, `${name}: still within budget after the pan`);
        const sheetTwoDetail = await page.evaluate(
            () => !!document.querySelector('#mark-2').parentNode.querySelector('canvas.dg-page-detail')
        );
        assert(!sheetTwoDetail, `${name}: the sheet that left the view released its detail`);

        // Fit width releases all detail and restores the base render.
        await page.getByRole('button', { name: 'Fit width' }).click();
        await page.waitForFunction(() => !document.querySelector('canvas.dg-page-detail'), null, { timeout: 10000 });
        assert.equal(await page.locator('#pdf-zoom-level').textContent(), '100%');
        assert.deepEqual(await fields(page), before, `${name}: signing fields are unchanged after Fit width`);

        // Fit page shows the whole sheet the viewer is on.
        await page.locator('#mark-2').evaluate((el) => el.scrollIntoView({ block: 'center' }));
        await page.waitForTimeout(600); // the controls follow the page in view once scrolling settles
        // On a narrow phone the sheet can already fit at fit width; then Fit page has nothing to do.
        const fitsAlready = await fitPage.isDisabled();
        if (fitsAlready) {
            await page.locator('#mark-2').evaluate((el) => el.parentNode.scrollIntoView({ block: 'start' }));
        } else {
            await fitPage.click();
        }
        const fits = await page.evaluate(() => {
            const v = document.querySelector('#pdf-viewer-container').getBoundingClientRect();
            const w = document.querySelector('#mark-2').parentNode.getBoundingClientRect();
            return w.height <= v.height && w.top >= v.top - 1 && w.bottom <= v.bottom + 1;
        });
        assert(fits, `${name}: Fit page shows the whole A1 sheet`);
        assert(await page.locator('#pdf-zoom-out').isDisabled(), `${name}: zoom out stops at Fit page`);
        console.log(`  ok  ${name}: ${fitsAlready ? 'sheet already fits at fit width' : 'Fit page used'}`);
        if (!fitsAlready) await page.getByRole('button', { name: 'Fit width' }).click();
        assert.equal(await page.locator('#pdf-zoom-level').textContent(), '100%');

        // An ordinary A4 document keeps today's controls and limit.
        await setUp(page, smallPdf).catch(() => {}); // no A1 marks in this one
        await page.waitForFunction(() => DocGenPdfViewer.isReady());
        assert(!(await fitPage.isVisible()), `${name}: no Fit page button for an A4-only document`);
        assert.equal(await zoomAllTheWay(page), '500%', `${name}: A4 still stops at 5x`);
        await page.close();
        console.log(`  ok  ${name}`);
    }
    console.log(
        'Large-sheet deep zoom: sharpness, alignment, rotation, memory, pan, fields, Fit page and A4 controls passed.'
    );
} finally {
    await browser.close();
}
