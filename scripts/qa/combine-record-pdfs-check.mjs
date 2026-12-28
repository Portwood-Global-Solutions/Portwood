/** #777 — run the Prepare PDF page's real "Combine several PDFs" code with vendored pdf-lib.
 * Run: node scripts/qa/combine-record-pdfs-check.mjs
 * Apex tests (DocGenCombinedRecordPdfTest) cover the server side: record links, limits and the
 * saved source list. This check covers what only the browser does: merge order, page ranges,
 * page geometry, and refusing signed, empty or over-long PDFs before anything is uploaded.
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const PDFLib = require('../../force-app/main/default/staticresources/pdflib/pdf-lib.min.js');
const source = readFileSync(
    new URL('../../force-app/main/default/staticresources/DocGenSignaturePrepare.js', import.meta.url),
    'utf8'
).replace(/\r\n/g, '\n');

/** Returns the source of a top-level helper inside the page's IIFE, braces balanced. */
function extract(name) {
    const match = new RegExp('\\n    (async )?function ' + name + '\\(').exec(source);
    assert.ok(match, 'Find ' + name + ' in DocGenSignaturePrepare.js');
    const open = source.indexOf('{', match.index);
    let depth = 0;
    for (let i = open; i < source.length; i++) {
        if (source[i] === '{') depth++;
        else if (source[i] === '}' && --depth === 0) return source.slice(match.index + 1, i + 1);
    }
    throw new Error('Unbalanced ' + name);
}
const helpers = [
    'bytesToBase64',
    'base64ToBytes',
    'hasDigitalSignature',
    'validatePdf',
    'fileById',
    'combinedBytes',
    'combineSelected'
]
    .map(extract)
    .join('\n');

function harness(files, combined) {
    const calls = { rpc: [], applied: null, errors: [], busy: [] };
    const context = { files: files.map((f) => ({ Id: f.id, Title: f.title, ContentSize: f.bytes.length })) };
    const state = { combine: files.map((f) => f.id), draftId: null, dirty: false };
    const env = { recordId: '001000000000001AAA' };
    const rpc = async (action, args) => {
        calls.rpc.push({ action, args });
        if (action === 'recordPdf') {
            const file = files.find((f) => f.id === args[1]);
            return { id: file.id, title: file.title, base64: Buffer.from(file.bytes).toString('base64') };
        }
        if (action === 'combine') return combined(args);
        throw new Error('Unexpected ' + action);
    };
    const run = new Function(
        'PDFLib',
        'context',
        'state',
        'env',
        'rpc',
        'calls',
        'btoa',
        'atob',
        `var MAX_PDF_BYTES = 2097152, busy = false;
         function clearError() {}
         function error(err) { calls.errors.push(err.message); }
         function setBusy(value, message) { busy = value; calls.busy.push(message || ''); }
         async function persistDraft() { calls.persisted = true; }
         async function applyDocument(result) { calls.applied = result; }
         function changed() {}
         function renderControls() {}
         function notify() {}
         ${helpers}
         return combineSelected();`
    );
    return {
        calls,
        state,
        go: () =>
            run(
                PDFLib,
                context,
                state,
                env,
                rpc,
                calls,
                (s) => Buffer.from(s, 'binary').toString('base64'),
                (s) => Buffer.from(s, 'base64').toString('binary')
            )
    };
}

async function pdf(pages, options = {}) {
    const doc = await PDFLib.PDFDocument.create();
    for (let i = 0; i < pages; i++) {
        const page = doc.addPage(options.size || [612, 792]);
        if (options.rotate) page.setRotation(PDFLib.degrees(options.rotate));
        if (options.crop) page.setCropBox(...options.crop);
    }
    if (options.signed) {
        doc.context.register(doc.context.obj({ Type: 'Sig', ByteRange: [0, 10, 20, 30] }));
    }
    return doc.save();
}

// Happy path: three files, the chosen order, page ranges and geometry preserved.
const files = [
    { id: '068000000000001AAA', title: 'Master Agreement', bytes: await pdf(1) },
    { id: '068000000000002AAA', title: 'Schedule A', bytes: await pdf(2, { size: [595, 842], rotate: 90 }) },
    { id: '068000000000003AAA', title: 'Price List', bytes: await pdf(1, { crop: [20, 30, 400, 500] }) }
];
let upload;
const ok = harness(files, (args) => {
    upload = args;
    return { draftId: 'a00000000000001AAA', revision: 0, documentId: '068000000000009AAA', title: args[2] };
});
await ok.go();
assert.deepEqual(ok.calls.errors, [], 'Combining valid PDFs reports no error');
assert.deepEqual(
    ok.calls.rpc.filter((c) => c.action === 'recordPdf').map((c) => c.args[1]),
    files.map((f) => f.id),
    'Read each file in the chosen order'
);
assert.equal(upload[0], '001000000000001AAA', 'Combine against the open record');
assert.deepEqual(
    JSON.parse(upload[1]),
    [
        { id: files[0].id, pageStart: 1, pageEnd: 1 },
        { id: files[1].id, pageStart: 2, pageEnd: 3 },
        { id: files[2].id, pageStart: 4, pageEnd: 4 }
    ],
    'Send each file with its page range in the combined PDF'
);
assert.equal(upload[2], 'Master Agreement and 2 others', 'Default title names the first file');
const merged = await PDFLib.PDFDocument.load(Buffer.from(upload[3], 'base64'));
assert.equal(merged.getPageCount(), 4, 'Every page is copied');
assert.equal(merged.getPage(1).getRotation().angle, 90, 'Page rotation is kept');
assert.equal(merged.getPage(1).getWidth(), 595, 'Page size is kept');
const crop = merged.getPage(3).getCropBox();
assert.deepEqual([crop.x, crop.y, crop.width, crop.height], [20, 30, 400, 500], 'Crop box is kept');
assert.ok(ok.calls.applied, 'The new draft opens in the field editor');
assert.deepEqual(ok.state.combine, [], 'The selection clears once the draft opens');

// Reordering changes the combined document and the ranges with it.
const reordered = harness([files[2], files[0]], (args) => {
    upload = args;
    return {};
});
await reordered.go();
assert.deepEqual(
    JSON.parse(upload[1]).map((s) => s.id),
    [files[2].id, files[0].id],
    'Order follows the selection'
);
assert.equal(upload[2], 'Price List and 1 other');

// Refusals happen before anything is uploaded.
async function refuses(list, message, label) {
    const h = harness(list, () => assert.fail('Nothing may be uploaded: ' + label));
    await h.go();
    assert.equal(h.calls.errors.length, 1, label);
    assert.match(h.calls.errors[0], message, label);
    assert.ok(!h.calls.rpc.some((c) => c.action === 'combine'), label);
}
await refuses(
    [files[0], { id: '068000000000004AAA', title: 'Signed NDA', bytes: await pdf(1, { signed: true }) }],
    /"Signed NDA" already has a digital signature/,
    'Refuse a digitally signed source'
);
await refuses(
    [files[0], { id: '068000000000005AAA', title: 'Broken', bytes: new TextEncoder().encode('%PDF-1.7 not really') }],
    /"Broken" is encrypted or cannot be opened/,
    'Refuse a source that cannot be opened'
);
await refuses(
    [
        { id: '068000000000006AAA', title: 'Long 1', bytes: await pdf(30) },
        { id: '068000000000007AAA', title: 'Long 2', bytes: await pdf(21) }
    ],
    /at most 50 pages/,
    'Refuse more than 50 combined pages'
);
// Sizes come from the record's file list (getContext), so this runs before any download.
const oversized = harness(
    [
        { id: '068000000000008AAA', title: 'Big 1', bytes: new Uint8Array(1200000) },
        { id: '068000000000010AAA', title: 'Big 2', bytes: new Uint8Array(1000000) }
    ],
    () => assert.fail('Nothing may be uploaded: size')
);
await oversized.go();
assert.match(oversized.calls.errors[0], /more than 2 MB/, 'Refuse files totalling more than 2 MB');
assert.ok(!oversized.calls.rpc.length, 'The size check runs before any file is read');

// One file is not a combination; the single-file button handles it.
const single = harness([files[0]], () => assert.fail('Nothing may be uploaded: single'));
await single.go();
assert.equal(single.calls.rpc.length, 0, 'Combining needs at least two files');

console.log('PASS: combine record PDFs merges in order, records page ranges, keeps geometry and refuses bad sources.');
