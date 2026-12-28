/**
 * Signing page — device-resolution page canvases (#413).
 *
 *   node scripts/qa/signing-page-dpr-check.mjs
 *
 * The guided signing viewer used to size each page canvas in CSS pixels, so on any
 * HiDPI screen (every phone) the PDF was drawn at a fraction of the screen's
 * resolution and upscaled — soft text, and pinch-zoom only magnified the blur. Pages
 * are now backed at devicePixelRatio, bounded by per-canvas and whole-document pixel
 * caps so a long document can't exhaust a phone's canvas memory, and pinch/browser zoom
 * re-renders the pages in view at the zoomed resolution.
 *
 * Unlike a mirrored copy, this lifts backingRatio(), zoomedRatio() and their constants out
 * of DocGenSignaturePdf.page, so the check can't drift from the shipped code. It also
 * asserts the invariant that keeps sign-spots in place: anchor lookup and
 * hitToPdfRect read the CSS-pixel viewport stored per page, never the canvas size.
 */
import { readFileSync } from 'node:fs';

const PAGE = new URL('../../force-app/main/default/pages/DocGenSignaturePdf.page', import.meta.url);
const src = readFileSync(PAGE, 'utf8');

let fail = 0;
const ok = (c, m) => {
    console.log((c ? '  ok  ' : ' FAIL ') + m);
    if (!c) fail++;
};

// ── lift the implementation out of the page ─────────────────────────────────
function extractFunction(name) {
    const start = src.indexOf('function ' + name + '(');
    if (start < 0) return null;
    let depth = 0;
    for (let i = src.indexOf('{', start); i < src.length; i++) {
        if (src[i] === '{') depth++;
        else if (src[i] === '}' && --depth === 0) return src.slice(start, i + 1);
    }
    return null;
}
const constant = (name) => (src.match(new RegExp('var ' + name + ' = ([0-9.]+);')) || [])[1];

const fnSrc = extractFunction('backingRatio');
const consts = ['MAX_DEVICE_RATIO', 'MAX_CANVAS_PIXELS', 'DOC_PIXEL_BUDGET'].map((n) => [n, constant(n)]);
ok(!!fnSrc, 'backingRatio() found in DocGenSignaturePdf.page');
ok(
    consts.every(([, v]) => v !== undefined),
    'MAX_DEVICE_RATIO / MAX_CANVAS_PIXELS / DOC_PIXEL_BUDGET found'
);
if (!fnSrc || consts.some(([, v]) => v === undefined)) {
    console.log(`\n${fail} FAILED`);
    process.exit(1);
}
const [MAX_RATIO, MAX_PX, BUDGET] = consts.map(([, v]) => Number(v));
const build = new Function(
    'window',
    consts.map(([n, v]) => `var ${n} = ${v};`).join('\n') + '\n' + fnSrc + '\nreturn backingRatio;'
);
const ratioAt = (dpr, cssW, cssH, numPages = 1) =>
    build({ devicePixelRatio: dpr })({ width: cssW, height: cssH }, numPages);

// ── behaviour ────────────────────────────────────────────────────────────────
// A letter page fitted to a 375px phone viewer (what the real page draws: 320 x 414).
const PHONE = [320, 414];
ok(ratioAt(1, ...PHONE) === 1, 'DPR 1 → backed 1:1 (desktop unchanged)');
ok(ratioAt(2, ...PHONE) === 2, 'DPR 2 → backed 2:1 (was 1:1 — the #413 blur)');
ok(ratioAt(3, ...PHONE) === 3, 'DPR 3 → backed 3:1');
ok(ratioAt(4, ...PHONE) === MAX_RATIO, `DPR 4 → clamped to ${MAX_RATIO}`);
ok(ratioAt(0.75, ...PHONE) === 1, 'DPR below 1 (zoomed-out desktop) → never below 1');
ok(ratioAt(undefined, ...PHONE) === 1, 'no devicePixelRatio → 1');

// Per-canvas cap: a huge page must not exceed MAX_CANVAS_PIXELS (iOS rejects larger).
const big = [3000, 2000];
const rBig = ratioAt(3, ...big);
ok(
    big[0] * big[1] * rBig * rBig <= MAX_PX + 1,
    `a 3000x2000 page at DPR 3 stays within ${MAX_PX} px (ratio ${rBig.toFixed(2)})`
);
ok(rBig >= 1, '…and never drops below 1');
ok(ratioAt(3, 5000, 5000) === 1, 'a page already over the cap at 1:1 renders 1:1 (no worse than before)');

// Document budget: every page canvas stays live, so the total must stay bounded.
for (const pages of [1, 10, 50, 200]) {
    const r = ratioAt(3, ...PHONE, pages);
    const total = PHONE[0] * PHONE[1] * r * r * pages;
    ok(
        total <= Math.max(BUDGET, PHONE[0] * PHONE[1] * pages) + pages,
        `${pages}-page document at DPR 3: ${(total / 1e6).toFixed(1)} MP ≤ budget (ratio ${r.toFixed(2)})`
    );
}

// ── the invariants that keep sign-spots and stamps where they were ───────────
const render = extractFunction('renderOnePage') || '';
ok(
    /canvas\.width\s*=\s*Math\.floor\(renderViewport\.width\)/.test(render),
    'canvas backing store sized from the device-resolution viewport'
);
ok(/canvas\.style\.width\s*=\s*viewport\.width/.test(render), 'canvas displayed at the CSS-pixel viewport size');
ok(/viewport:\s*renderViewport/.test(render), 'PDF.js renders with the device-resolution viewport');
ok(
    /var entry = \{[\s\S]*?viewport:\s*viewport,[\s\S]*?pages\.push\(entry\)/.test(render),
    'pages[] keeps the CSS-pixel viewport (anchors + hitToPdfRect read it)'
);
ok(!/canvas\.(width|height)/.test(extractFunction('itemDeviceBox') || ''), 'anchor boxes never read canvas dimensions');
ok(
    /hitToPdfRect: function[\s\S]*?var vp = pages\[i\]\.viewport;/.test(src),
    'hitToPdfRect maps stamps through the stored CSS-pixel viewport'
);

// ── zoom: re-render the pages in view at the zoomed resolution ────────────────
const zoomSrc = extractFunction('zoomedRatio');
ok(!!zoomSrc, 'zoomedRatio() found in DocGenSignaturePdf.page');
if (zoomSrc) {
    const zoomedRatio = new Function(`var MAX_DEVICE_RATIO = ${MAX_RATIO};\n${zoomSrc}\nreturn zoomedRatio;`)();
    const A3 = { width: 320, height: 226 }; // an A3 landscape sheet fitted to a phone
    const base = 2.625; // Pixel 10 devicePixelRatio
    ok(zoomedRatio(A3, base, 2.625, 1, MAX_PX) === base, 'no pinch-zoom → stays at the base render (no churn)');
    ok(
        Math.abs(zoomedRatio(A3, base, 2.625, 5, MAX_PX) - 13.125) < 1e-9,
        'Pixel 10 pinched to 5× → 13.1 px per CSS px (sharp)'
    );
    const capped = zoomedRatio(A3, base, 3, 20, MAX_PX);
    ok(
        A3.width * A3.height * capped * capped <= MAX_PX + 1,
        `extreme zoom is held to MAX_CANVAS_PIXELS (ratio ${capped.toFixed(1)})`
    );
    ok(zoomedRatio(A3, 3, 3, 0.5, MAX_PX) === 3, 'zoom below 1 never renders below the base');
    ok(
        zoomedRatio({ width: 5000, height: 5000 }, 1, 3, 5, MAX_PX) === 1,
        'a page already over the cap stays at its base'
    );
    ok(zoomedRatio(A3, base, 2.625, 5, MAX_PX / 4) < 13.125, 'several pages in view share the zoom budget');
}
ok(
    /window\.visualViewport\.addEventListener\('resize', scheduleRefresh\)/.test(src),
    'listens for pinch-zoom (visualViewport resize)'
);
ok(
    /window\.visualViewport\.addEventListener\('scroll', scheduleRefresh\)/.test(src),
    'listens for panning while zoomed'
);
ok(
    /window\.addEventListener\('resize', function \(\) \{[\s\S]*?scheduleRefresh\(\)/.test(src),
    'listens for browser zoom (devicePixelRatio change)'
);
ok(
    /window\.addEventListener\('scroll', scheduleRefresh/.test(src) &&
        /containerEl\.addEventListener\('scroll', scheduleRefresh/.test(src),
    'listens for document scroll (phones) and viewer scroll (desktop)'
);
const rerender = extractFunction('rerenderPage') || '';
ok(/next\.style\.width = entry\.viewport\.width/.test(rerender), 'zoom re-render keeps the CSS-pixel display size');
ok(/replaceChild\(next, entry\.canvas\)/.test(rerender), 'zoom re-render swaps the canvas in place (chips stay put)');
ok(
    /visible\.indexOf\(entry\) >= 0/.test(extractFunction('refreshResolution') || ''),
    'only pages in view are sharpened; the rest keep or drop back to base'
);

// ── zoomed scroll: don't depend on the browser delivering scroll events ───────
// On a Pixel, pinch-zoom then scrolling to the next page left it soft until a
// re-zoom — the events alone don't cover a zoomed pan/fling. A watcher polls the
// view while zoomed and refreshes once it has settled.
const watch = extractFunction('watchWhileZoomed') || '';
ok(!!watch, 'watchWhileZoomed() found in DocGenSignaturePdf.page');
ok(/pinchZoom\(\) <= 1/.test(watch) && /setInterval\(/.test(watch), 'watcher only runs while pinch-zoomed');
ok(/clearInterval\(zoomWatch\)/.test(watch), 'watcher stops when the signer zooms back out');
ok(
    /key !== lastViewKey/.test(watch) && /Date\.now\(\) - lastMovedAt >= ZOOM_SETTLE_MS/.test(watch),
    'watcher refreshes only once the view has stopped moving'
);
ok(/key !== refreshedViewKey/.test(watch), 'watcher refreshes once per settled view, not every tick');
ok(/watchWhileZoomed\(\)/.test(extractFunction('scheduleRefresh') || ''), 'any zoom/scroll event arms the watcher');
ok(
    /scrollY/.test(extractFunction('viewKey') || '') && /offsetTop/.test(extractFunction('viewKey') || ''),
    'view position covers document scroll and the pinch viewport'
);

// ── #779: deep zoom draws only the visible part of large sheets ──────────────
const deepNames = ['detailRatio', 'needsDetail', 'detailPlan', 'detailCovers', 'maxZoomForSize'];
const deepSrc = deepNames.map(extractFunction);
const deepConsts = [
    'ZOOM_MIN_CHANGE',
    'MAX_DOCUMENT_ZOOM',
    'DETAIL_MARGIN',
    'DETAIL_PIXEL_BUDGET',
    'DETAIL_PHONE_BUDGET',
    'DETAIL_MAX_SIDE',
    'A4_AREA',
    'LARGE_SHEET_AREA',
    'DEEP_ZOOM_MAX'
].map((n) => [n, n === 'DETAIL_PIXEL_BUDGET' ? 'MAX_CANVAS_PIXELS' : constant(n)]);
ok(
    deepSrc.every(Boolean),
    'detailRatio / needsDetail / detailPlan / detailCovers / maxZoomForSize found in DocGenSignaturePdf.page'
);
ok(
    deepConsts.every(([, v]) => v !== undefined) && /var DETAIL_PIXEL_BUDGET = MAX_CANVAS_PIXELS;/.test(src),
    'deep-zoom constants found'
);
if (deepSrc.every(Boolean) && deepConsts.every(([, v]) => v !== undefined)) {
    const deep = new Function(
        [
            `var MAX_DEVICE_RATIO = ${MAX_RATIO};`,
            `var MAX_CANVAS_PIXELS = ${MAX_PX};`,
            ...deepConsts.map(([n, v]) => `var ${n} = ${v};`),
            ...deepSrc,
            `return { ${deepNames.join(', ')} };`
        ].join('\n')
    )();
    const PHONE_BUDGET = Number(constant('DETAIL_PHONE_BUDGET'));
    const MAX_SIDE = Number(constant('DETAIL_MAX_SIDE'));
    // An A1 sheet (1684 x 2384 pt) fitted to a 900px laptop viewer, and to a 390px phone.
    const A1_LAPTOP = { width: 872, height: 1234 };
    const A1_PHONE = { width: 362, height: 512 };
    const allowance = 2 * MAX_PX; // one page in view

    ok(!deep.needsDetail(A1_LAPTOP, 2, 1, allowance), 'A1 at fit width on a DPR-2 laptop: whole page, as today');
    ok(deep.needsDetail(A1_LAPTOP, 2, 5, allowance), 'A1 at 5x on a DPR-2 laptop: too big for one canvas → detail');
    ok(
        !deep.needsDetail({ width: 362, height: 469 }, 3, 2, allowance),
        'A4 at 2x on a DPR-3 phone: whole page, as today'
    );

    // Laptop, 10x on A1: the visible 870 x 650 css px is 87 x 65 page units.
    const view = { x: 400, y: 600, w: 87, h: 65 };
    const want = deep.detailRatio(2, 10);
    ok(want === 20, 'detail resolution = device ratio x zoom (DPR 2 at 10x → 20)');
    const plan = deep.detailPlan(A1_LAPTOP, view, want, 1.8, MAX_PX);
    ok(!!plan && plan.ratio === want, 'laptop at 10x: drawn at full sharpness');
    ok(
        plan.w * plan.h * plan.ratio ** 2 <= MAX_PX + 1,
        `…within the detail budget (${((plan.w * plan.h * plan.ratio ** 2) / 1e6).toFixed(1)} MP)`
    );
    ok(
        plan.x <= view.x &&
            plan.y <= view.y &&
            plan.x + plan.w >= view.x + view.w &&
            plan.y + plan.h >= view.y + view.h,
        '…covering the whole visible part'
    );
    ok(plan.w > view.w && plan.h > view.h, '…plus a margin, so small pans stay sharp');
    ok(
        plan.x >= 0 &&
            plan.y >= 0 &&
            plan.x + plan.w <= A1_LAPTOP.width + 1e-9 &&
            plan.y + plan.h <= A1_LAPTOP.height + 1e-9,
        '…never past the page edges'
    );

    // Phone, 10x on A1 at DPR 3: the margin is dropped before sharpness is.
    const phoneView = { x: 100, y: 200, w: 36, h: 70 };
    const phonePlan = deep.detailPlan(A1_PHONE, phoneView, deep.detailRatio(3, 10), 1.5, PHONE_BUDGET);
    ok(
        !!phonePlan && phonePlan.w * phonePlan.h * phonePlan.ratio ** 2 <= PHONE_BUDGET + 1,
        `phone at 10x stays within ${PHONE_BUDGET / 1048576} MP`
    );
    ok(phonePlan.ratio >= 25, `…and stays sharp (ratio ${phonePlan.ratio.toFixed(1)} of 30)`);

    const huge = deep.detailPlan(A1_LAPTOP, { x: 0, y: 0, w: 872, h: 1234 }, 20, 1, MAX_PX);
    ok(
        huge.w * huge.h * huge.ratio ** 2 <= MAX_PX + 1,
        'a view too large for the budget lowers the resolution instead'
    );
    ok(Math.max(huge.w, huge.h) * huge.ratio <= MAX_SIDE + 1e-6, `…and no side passes ${MAX_SIDE} px`);
    ok(deep.detailPlan(A1_LAPTOP, view, 2, 2, MAX_PX) === null, 'no detail when the base render is already as sharp');
    ok(deep.detailPlan(A1_LAPTOP, null, 20, 1, MAX_PX) === null, 'no detail when the page is out of view');

    ok(deep.detailCovers(plan, view, plan.ratio), 'a refresh with the same view keeps the drawn detail');
    ok(deep.detailCovers(plan, { ...view, x: view.x + 10 }, plan.ratio), 'a pan inside the margin keeps it');
    ok(!deep.detailCovers(plan, { ...view, x: view.x + 200 }, plan.ratio), 'a pan past the margin redraws');
    ok(!deep.detailCovers(plan, view, plan.ratio * 1.5), 'a zoom change redraws');

    ok(deep.maxZoomForSize(612, 792) === 5 && deep.maxZoomForSize(595, 842) === 5, 'Letter and A4 keep the 5x limit');
    ok(Math.abs(deep.maxZoomForSize(842, 1191) - 7.07) < 0.01, 'A3 zooms to about 7x');
    ok(deep.maxZoomForSize(1684, 2384) === 10 && deep.maxZoomForSize(2384, 3370) === 10, 'A1 and A0 zoom to 10x');
}
const refreshSrc = extractFunction('refreshResolution') || '';
ok(
    /needsDetail\(/.test(refreshSrc) && /if \(plan\) \{\s*target = base;/.test(refreshSrc),
    'while detail is drawn, the page canvas drops back to its base render (less memory than one giant canvas)'
);
ok(/updateDetail\(entry, null\)/.test(refreshSrc), 'pages that leave the view release their detail canvas');
const detailRender = extractFunction('renderDetail') || '';
ok(
    /transform: \[1, 0, 0, 1, -plan\.x \* plan\.ratio, -plan\.y \* plan\.ratio\]/.test(detailRender),
    'detail renders only its region through a PDF.js transform'
);
ok(/previous\.task\.cancel\(\)/.test(detailRender), 'a newer view cancels the detail render still in flight');
ok(
    /insertBefore\(next, entry\.canvas\.nextSibling\)/.test(detailRender),
    'detail sits over the page canvas and under the chips'
);
ok(/dropDetail\(p\)/.test(src), 'a new document releases every detail canvas');

console.log(fail ? `\n${fail} FAILED` : '\ndevice-resolution rendering OK');
process.exit(fail ? 1 : 0);
