/** #778 — run the signing page's real "build the document of a Flow-sent request" code.
 * Run: node scripts/qa/flow-record-pdfs-check.mjs
 * DocGenSendRecordPdfsFlowActionTest covers the server (Flow inputs, who may build the
 * document, field positions). This check covers what only the browser does: reading page
 * sizes, combining files in order with vendored pdf-lib, refusing files that cannot be
 * signed, and the page glue that calls the server and reloads.
 */
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const PDFLib = require('../../force-app/main/default/staticresources/pdflib/pdf-lib.min.js');
globalThis.atob ??= (s) => Buffer.from(s, 'base64').toString('binary');
globalThis.btoa ??= (s) => Buffer.from(s, 'binary').toString('base64');
const Assembly = require('../../force-app/main/default/staticresources/DocGenSignatureAssembly.js');

async function pdf(pages, options = {}) {
    const doc = await PDFLib.PDFDocument.create();
    for (let i = 0; i < pages; i++) {
        const page = doc.addPage(options.size || [612, 792]);
        if (options.rotate) page.setRotation(PDFLib.degrees(options.rotate));
        if (options.crop) page.setCropBox(...options.crop);
        if (options.label) page.drawText(options.label + ' ' + (i + 1), { x: 50, y: 50, size: 12 });
    }
    if (options.signed) doc.context.register(doc.context.obj({ Type: 'Sig', ByteRange: [0, 10, 20, 30] }));
    return doc.save();
}
const file = async (title, pages, options) => ({
    title,
    base64: Buffer.from(await pdf(pages, options)).toString('base64')
});
async function rejects(files, pattern, label) {
    await assert.rejects(() => Assembly.assemble(PDFLib, files), pattern, label);
}

// One file: used exactly as it is, so the browser uploads nothing; geometry per page.
const single = await Assembly.assemble(PDFLib, [await file('Master Agreement', 2, { crop: [20, 30, 400, 500] })]);
assert.equal(single.base64, null, 'One file is not re-saved: the server copies the pinned version');
assert.deepEqual(single.layout.files, [{ pageStart: 1, pageEnd: 2 }]);
assert.deepEqual(single.layout.pages[1], { x: 20, y: 30, width: 400, height: 500, rotation: 0 });

// Several files: combined in the given order, with each file's page range.
const files = [
    await file('Master Agreement', 1, { label: 'MASTER' }),
    await file('Schedule A', 2, { size: [842, 595], rotate: 90, label: 'SCHEDULE' }),
    await file('Price List', 1, { size: [595, 842], label: 'PRICES' })
];
const combined = await Assembly.assemble(PDFLib, files);
assert.ok(combined.base64.startsWith('JVBERi0'), 'The combined file is a PDF (the server checks this prefix)');
assert.deepEqual(combined.layout.files, [
    { pageStart: 1, pageEnd: 1 },
    { pageStart: 2, pageEnd: 3 },
    { pageStart: 4, pageEnd: 4 }
]);
assert.deepEqual(
    combined.layout.pages.map((p) => [p.width, p.height, p.rotation]),
    [
        [612, 792, 0],
        [842, 595, 90],
        [842, 595, 90],
        [595, 842, 0]
    ],
    'Page sizes and rotation survive the combine, in order'
);
const merged = await PDFLib.PDFDocument.load(Buffer.from(combined.base64, 'base64'));
assert.equal(merged.getPageCount(), 4);

// Files that cannot be signed are refused by name, before anything is uploaded.
await rejects([await file('Signed Copy', 1, { signed: true })], /"Signed Copy" already has a digital signature/);
await rejects(
    [{ title: 'Broken', base64: Buffer.from('%PDF-1.4 nothing here').toString('base64') }],
    /"Broken" is encrypted or cannot be opened/
);
await rejects([await file('Long A', 30), await file('Long B', 21)], /at most 50 pages/, 'Total pages are capped');
await rejects([], /no documents/);
assert.equal(Assembly.MAX_PDF_BYTES, 2097152, 'Same 2 MB cap as the server');
assert.equal(Assembly.MAX_PAGES, 50, 'Same page cap as the server');

// The page glue: extract the real functions from DocGenSignaturePdf.page.
const page = readFileSync(
    new URL('../../force-app/main/default/pages/DocGenSignaturePdf.page', import.meta.url),
    'utf8'
).replace(/\r\n/g, '\n');
function extract(name) {
    const match = new RegExp('\\n\\s*function ' + name + '\\(').exec(page);
    assert.ok(match, 'Find ' + name + ' in DocGenSignaturePdf.page');
    const open = page.indexOf('{', match.index);
    let depth = 0;
    for (let i = open; i < page.length; i++) {
        if (page[i] === '{') depth++;
        else if (page[i] === '}' && --depth === 0) return page.slice(match.index + 1, i + 1);
    }
    throw new Error('Unbalanced ' + name);
}
assert.match(page, /\$Resource\.DocGenSignatureAssembly/, 'The page loads the assembly script');
const glue = extract('flowCall') + '\n' + extract('prepareFlowDocument');

function runGlue(server) {
    const calls = { remote: [], states: [], errors: [], reloads: 0 };
    const Visualforce = {
        remoting: {
            Manager: {
                invokeAction(action, ...rest) {
                    const callback = rest[rest.length - 2];
                    const args = rest.slice(0, rest.length - 2);
                    calls.remote.push({ action: action.replace(/^.*\./, '').replace('}', ''), args });
                    Promise.resolve()
                        .then(() => server(calls.remote[calls.remote.length - 1]))
                        .then(
                            (result) => callback(result, { status: true }),
                            (err) => callback(null, { status: false, message: err.message })
                        );
                }
            }
        }
    };
    const window = { location: { reload: () => calls.reloads++ } };
    // showState('loading') shows the brand bar once the signer is known; the page must hide it.
    calls.header = { style: { display: 'flex' } };
    const document = { getElementById: (id) => (id === 'brand-header' ? calls.header : null) };
    const run = new Function(
        'Visualforce',
        'window',
        'document',
        'token',
        'PDFLib',
        'DocGenSignatureAssembly',
        'calls',
        `function showState(s) { calls.states.push(s); }
         function showError(m) { calls.errors.push(m); }
         ${glue}
         prepareFlowDocument();`
    );
    run(Visualforce, window, document, 'a'.repeat(64), PDFLib, Assembly, calls);
    return calls;
}
const settle = () => new Promise((resolve) => setTimeout(resolve, 300));

let saved;
const happy = runGlue(({ action, args }) => {
    if (action === 'getFlowAssemblyPlan') return { ready: false, fileCount: 2 };
    if (action === 'getFlowAssemblySource') return files[args[1]];
    if (action === 'saveFlowAssembly') {
        saved = args;
        return { ready: true };
    }
    throw new Error('Unexpected ' + action);
});
await settle();
assert.deepEqual(happy.errors, [], 'No error on the happy path');
assert.equal(happy.header.style.display, 'none', 'The loading screen shows the spinner only, like a normal request');
assert.deepEqual(
    happy.remote.map((c) => c.action + (c.action === 'getFlowAssemblySource' ? ':' + c.args[1] : '')),
    ['getFlowAssemblyPlan', 'getFlowAssemblySource:0', 'getFlowAssemblySource:1', 'saveFlowAssembly'],
    'Reads each pinned file in order, then saves once'
);
assert.equal(saved[0], 'a'.repeat(64), 'Every call carries the signer token');
assert.ok(saved[1].startsWith('JVBERi0'), 'Two files: the combined PDF is uploaded');
assert.deepEqual(JSON.parse(saved[2]).files, [
    { pageStart: 1, pageEnd: 1 },
    { pageStart: 2, pageEnd: 3 }
]);
assert.equal(happy.reloads, 1, 'Reloads into the ordinary prepared-PDF page');
assert.equal(happy.states[0], 'loading');

const done = runGlue(({ action }) => {
    if (action === 'getFlowAssemblyPlan') return { ready: true };
    throw new Error('Nothing else should run: ' + action);
});
await settle();
assert.equal(done.reloads, 1, 'Already built in another tab: just reload');
assert.equal(done.remote.length, 1);

const refused = runGlue(({ action }) => {
    if (action === 'getFlowAssemblyPlan') return { ready: false, fileCount: 1 };
    if (action === 'getFlowAssemblySource') return files[0];
    return { error: "This document cannot be prepared for signing: field 2 from the sender's Flow is placed wrongly." };
});
await settle();
assert.equal(refused.reloads, 0, 'No reload when the server refuses');
assert.match(refused.errors[0], /field 2 from the sender's Flow/, 'The server reason is shown to the signer');

const offline = runGlue(() => {
    throw new Error('network');
});
await settle();
assert.match(offline.errors[0], /could not prepare this document/i, 'A failed call shows a plain message');

console.log('flow-record-pdfs-check: all assertions passed');
