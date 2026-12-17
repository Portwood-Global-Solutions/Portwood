// Run with: node scripts/qa/bulk-docx-download-browser-check.mjs
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateRawSync, inflateRawSync } from 'node:zlib';
import { chromium } from 'playwright';

const root = fileURLToPath(new URL('../..', import.meta.url));
const appDir = join(root, 'force-app/main/default/staticresources/DocGenBulkPdfDownloadApp');

// Minimal CRC-32 + ZIP builder/reader in pure Node for self-contained DOCX fixtures.
const crcTable = (() => {
    const t = new Uint32Array(256);
    for (let i = 0; i < 256; i++) {
        let c = i;
        for (let k = 0; k < 8; k++) c = (c & 1) !== 0 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
        t[i] = c >>> 0;
    }
    return t;
})();

function crc32(buf) {
    let c = 0xffffffff;
    for (let i = 0; i < buf.length; i++) c = crcTable[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
}

function buildZip(entries, { deflate = false } = {}) {
    const locals = [];
    const centrals = [];
    let offset = 0;
    for (const { name, data } of entries) {
        const nameBuf = Buffer.from(name, 'utf8');
        const raw = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8');
        const method = deflate ? 8 : 0;
        const payload = deflate ? deflateRawSync(raw) : raw;
        const crc = crc32(raw);

        const local = Buffer.alloc(30 + nameBuf.length);
        local.writeUInt32LE(0x04034b50, 0);
        local.writeUInt16LE(20, 4);
        local.writeUInt16LE(0, 6);
        local.writeUInt16LE(method, 8);
        local.writeUInt16LE(0, 10);
        local.writeUInt16LE(0, 12);
        local.writeUInt32LE(crc, 14);
        local.writeUInt32LE(payload.length, 18);
        local.writeUInt32LE(raw.length, 22);
        local.writeUInt16LE(nameBuf.length, 26);
        local.writeUInt16LE(0, 28);
        nameBuf.copy(local, 30);

        const central = Buffer.alloc(46 + nameBuf.length);
        central.writeUInt32LE(0x02014b50, 0);
        central.writeUInt16LE(20, 4);
        central.writeUInt16LE(20, 6);
        central.writeUInt16LE(0, 8);
        central.writeUInt16LE(method, 10);
        central.writeUInt16LE(0, 12);
        central.writeUInt16LE(0, 14);
        central.writeUInt32LE(crc, 16);
        central.writeUInt32LE(payload.length, 20);
        central.writeUInt32LE(raw.length, 24);
        central.writeUInt16LE(nameBuf.length, 28);
        central.writeUInt16LE(0, 30);
        central.writeUInt16LE(0, 32);
        central.writeUInt16LE(0, 34);
        central.writeUInt16LE(0, 36);
        central.writeUInt32LE(0, 38);
        central.writeUInt32LE(offset, 42);
        nameBuf.copy(central, 46);

        locals.push(local, payload);
        centrals.push(central);
        offset += local.length + payload.length;
    }
    const cd = Buffer.concat(centrals);
    const eocd = Buffer.alloc(22);
    eocd.writeUInt32LE(0x06054b50, 0);
    eocd.writeUInt16LE(0, 4);
    eocd.writeUInt16LE(0, 6);
    eocd.writeUInt16LE(entries.length, 8);
    eocd.writeUInt16LE(entries.length, 10);
    eocd.writeUInt32LE(cd.length, 12);
    eocd.writeUInt32LE(offset, 16);
    eocd.writeUInt16LE(0, 20);
    return Buffer.concat([...locals, cd, eocd]);
}

function readZip(buf) {
    let eocdOffset = -1;
    for (let i = buf.length - 22; i >= Math.max(0, buf.length - 65557); i--) {
        if (buf.readUInt32LE(i) === 0x06054b50) {
            eocdOffset = i;
            break;
        }
    }
    assert.ok(eocdOffset >= 0, 'Merged output must contain ZIP EOCD record.');
    const count = buf.readUInt16LE(eocdOffset + 10);
    const cdOffset = buf.readUInt32LE(eocdOffset + 16);
    const files = new Map();
    let ptr = cdOffset;
    for (let i = 0; i < count; i++) {
        assert.equal(buf.readUInt32LE(ptr), 0x02014b50);
        const method = buf.readUInt16LE(ptr + 10);
        const compSize = buf.readUInt32LE(ptr + 20);
        const nameLen = buf.readUInt16LE(ptr + 28);
        const extraLen = buf.readUInt16LE(ptr + 30);
        const commentLen = buf.readUInt16LE(ptr + 32);
        const localOffset = buf.readUInt32LE(ptr + 42);
        const name = buf.subarray(ptr + 46, ptr + 46 + nameLen).toString('utf8');
        ptr += 46 + nameLen + extraLen + commentLen;

        const lNameLen = buf.readUInt16LE(localOffset + 26);
        const lExtraLen = buf.readUInt16LE(localOffset + 28);
        const start = localOffset + 30 + lNameLen + lExtraLen;
        const compressed = buf.subarray(start, start + compSize);
        const data = method === 0 ? compressed : inflateRawSync(compressed);
        files.set(name, data);
    }
    return files;
}

function makeDocx({ donorText, sharedRelId, uniqueRelId, uniquePngBytes, sharedPngBytes, docPrId, deflate }) {
    const contentTypes =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
        '<Default Extension="xml" ContentType="application/xml"/>' +
        '<Default Extension="png" ContentType="image/png"/>' +
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>' +
        '</Types>';
    const rootRels =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>' +
        '</Relationships>';
    const docRels =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
        `<Relationship Id="${sharedRelId}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/logo.png"/>` +
        `<Relationship Id="${uniqueRelId}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/badge.png"/>` +
        '</Relationships>';
    const docXml =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ' +
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ' +
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">' +
        '<w:body>' +
        `<w:p><w:r><w:t>${donorText}</w:t></w:r></w:p>` +
        `<w:p><w:r><w:drawing><wp:inline><wp:docPr id="${docPrId}" name="Logo"/><a:blip xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" r:embed="${sharedRelId}"/></wp:inline></w:drawing></w:r></w:p>` +
        `<w:p><w:r><w:drawing><wp:inline><wp:docPr id="${docPrId + 1}" name="Badge"/><a:blip xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" r:embed="${uniqueRelId}"/></wp:inline></w:drawing></w:r></w:p>` +
        '<w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr>' +
        '</w:body></w:document>';

    return buildZip(
        [
            { name: '[Content_Types].xml', data: contentTypes },
            { name: '_rels/.rels', data: rootRels },
            { name: 'word/_rels/document.xml.rels', data: docRels },
            { name: 'word/media/logo.png', data: sharedPngBytes },
            { name: 'word/media/badge.png', data: uniquePngBytes },
            { name: 'word/document.xml', data: docXml }
        ],
        { deflate }
    );
}

const sharedPng = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x01, 0x02, 0x03]);
const badgeOnePng = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x11, 0x12, 0x13]);
const badgeTwoPng = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x21, 0x22, 0x23]);

const docxOne = makeDocx({
    donorText: 'Donor Alpha',
    sharedRelId: 'rId10',
    uniqueRelId: 'rId11',
    sharedPngBytes: sharedPng,
    uniquePngBytes: badgeOnePng,
    docPrId: 1,
    deflate: false
});
const docxTwo = makeDocx({
    donorText: 'Donor Beta',
    sharedRelId: 'rId10',
    uniqueRelId: 'rId12',
    sharedPngBytes: sharedPng,
    uniquePngBytes: badgeTwoPng,
    docPrId: 1,
    deflate: true
});

const md5 = (buf) => createHash('md5').update(buf).digest('hex');
const revisionKey = '0123456789abcdef0123456789abcdef';
const owner = '005000000000001AAA';
const jobId = 'a0B000000000001AAA';

const htmlShell = `<!doctype html>
<html>
<head><meta charset="utf-8"><title>Download combined PDF</title></head>
<body>
<div id="downloadPage"
     data-describe="DocGenBulkPdfDownloadController.describe"
     data-manifest="DocGenBulkPdfDownloadController.getManifestPage"
     data-sources="DocGenBulkPdfDownloadController.getSources"
     data-owner="${owner}"
     data-worker="/app/merge-worker.js"
     data-library="/unused-pdf-lib.js">
  <h1>Download combined PDF</h1>
  <p id="details"></p>
  <p id="status"></p>
  <progress id="progress" max="100" value="0"></progress>
  <button id="start" type="button">Start download</button>
  <button id="pause" type="button">Pause</button>
  <button id="download" type="button">Download</button>
  <button id="retry" type="button">Retry</button>
  <button id="newTab" type="button">Open in tab</button>
</div>
<script>
window.Visualforce = {
  remoting: {
    Manager: {
      invokeAction: async function(action, ...rest) {
        const callbackIndex = rest.findIndex((arg) => typeof arg === 'function');
        const callback = callbackIndex >= 0 ? rest[callbackIndex] : () => {};
        const params = callbackIndex >= 0 ? rest.slice(0, callbackIndex) : rest;
        const response = await fetch('/remoting', {
          method: 'POST',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action, params })
        });
        const payload = await response.json();
        callback(payload.result, payload.event);
      }
    }
  }
};
</script>
<script src="/app/download.js"></script>
</body>
</html>`;

const sourcesByOrdinal = {
    1: docxOne.toString('base64'),
    2: docxTwo.toString('base64')
};

const manifestEntries = [
    { ordinal: 1, versionId: '068000000000001AAA', bytes: docxOne.length, checksum: md5(docxOne) },
    { ordinal: 2, versionId: '068000000000002AAA', bytes: docxTwo.length, checksum: md5(docxTwo) }
];

const server = createServer(async (req, res) => {
    if (req.url === '/favicon.ico') {
        res.writeHead(204);
        res.end();
        return;
    }
    if (req.url.startsWith('/page')) {
        res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
        res.end(htmlShell);
        return;
    }
    if (req.url.startsWith('/app/')) {
        const name = req.url.slice('/app/'.length).split('?')[0];
        const content = await readFile(join(appDir, name));
        res.writeHead(200, { 'content-type': 'application/javascript; charset=utf-8' });
        res.end(content);
        return;
    }
    if (req.url === '/remoting' && req.method === 'POST') {
        const chunks = [];
        for await (const c of req) chunks.push(c);
        const { action, params } = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        let result;
        if (action.endsWith('.describe')) {
            result = {
                jobId,
                label: 'Donor Letters',
                filename: 'Donor_Letters.docx',
                outputFormat: 'Word',
                duplexPadding: false,
                status: 'Completed',
                ready: true,
                ownerId: owner,
                revisionKey,
                totalSources: 2,
                totalBytes: docxOne.length + docxTwo.length,
                completedCount: 2,
                successCount: 2,
                errorCount: 0,
                manifestPageSize: 10,
                sourceBatchLimit: 20,
                sourceByteBudget: 1048576
            };
        } else if (action.endsWith('.getManifestPage')) {
            result = { jobId, revisionKey, nextAfterOrdinal: 2, sources: manifestEntries, done: true };
        } else if (action.endsWith('.getSources')) {
            result = params[2].map((o) => sourcesByOrdinal[o]);
        } else {
            result = null;
        }
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ result, event: { status: true } }));
        return;
    }
    res.writeHead(404);
    res.end();
});

const tempDownloadDir = await mkdtemp(join(tmpdir(), 'portwood-docx-qa-'));
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const port = server.address().port;

const browser = await chromium.launch({ channel: 'chrome', headless: true });
try {
    const context = await browser.newContext({ acceptDownloads: true });
    const page = await context.newPage();
    page.on('pageerror', (err) => {
        console.error('Page error:', err);
    });
    page.on('console', (msg) => {
        if (msg.type() === 'error') console.error('Console error:', msg.text());
    });
    await page.goto(`http://127.0.0.1:${port}/page?jobId=${jobId}`);
    await page.locator('#start').click({ timeout: 10000 });
    await page.waitForFunction(
        () => {
            const p = document.getElementById('downloadPage');
            return p.dataset.stage === 'error' || !document.getElementById('download').hidden;
        },
        null,
        { timeout: 15000 }
    );
    const stage = await page.locator('#downloadPage').getAttribute('data-stage');
    if (stage === 'error') {
        throw new Error('Download page error: ' + (await page.locator('#status').textContent()));
    }

    assert.equal(await page.title(), 'Download combined Word document');
    assert.equal(await page.locator('h1').textContent(), 'Download combined Word document');
    assert.equal(await page.locator('#download').textContent(), 'Download Word (.docx)');

    const [download] = await Promise.all([page.waitForEvent('download'), page.locator('#download').click()]);
    assert.equal(download.suggestedFilename(), 'Donor_Letters.docx');
    const downloadedPath = join(tempDownloadDir, download.suggestedFilename());
    await download.saveAs(downloadedPath);

    const mergedBytes = await readFile(downloadedPath);
    const entries = readZip(mergedBytes);

    assert.ok(entries.has('[Content_Types].xml'));
    assert.ok(entries.has('_rels/.rels'));
    assert.ok(entries.has('word/document.xml'));
    assert.ok(entries.has('word/_rels/document.xml.rels'));

    const mergedDocXml = entries.get('word/document.xml').toString('utf8');
    const mergedRelsXml = entries.get('word/_rels/document.xml.rels').toString('utf8');
    const mergedTypesXml = entries.get('[Content_Types].xml').toString('utf8');

    assert.ok(mergedDocXml.includes('Donor Alpha'), 'Merged DOCX must contain first record.');
    assert.ok(mergedDocXml.includes('Donor Beta'), 'Merged DOCX must contain second record.');
    assert.ok(
        mergedDocXml.includes('<w:p><w:r><w:br w:type="page"/></w:r></w:p>'),
        'Merged DOCX must separate records with a Word page break.'
    );
    assert.ok(mergedDocXml.includes('<w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr>'));
    assert.ok(mergedTypesXml.includes('Extension="png"'), '[Content_Types].xml must include png default.');

    // Shared logo PNG must be deduplicated into 1 media entry; 2 distinct badges = 3 media files total.
    const mediaNames = [...entries.keys()].filter((k) => k.startsWith('word/media/'));
    assert.equal(mediaNames.length, 3, `Expected 3 deduplicated media files, got ${mediaNames.join(', ')}`);

    // Every r:embed in word/document.xml must exist in word/_rels/document.xml.rels and point to an entry in word/media/.
    const embeds = [...mergedDocXml.matchAll(/r:embed="(rId\d+)"/g)].map((m) => m[1]);
    assert.equal(embeds.length, 4, 'Expected 4 image references across the 2 records.');
    assert.equal(embeds[0], embeds[2], 'Shared identical PNG must reuse the deduplicated relationship ID.');
    for (const relId of embeds) {
        const relMatch = mergedRelsXml.match(new RegExp(`Id="${relId}"[^>]*Target="([^"]+)"`));
        assert.ok(relMatch, `Missing relationship ${relId} in word/_rels/document.xml.rels`);
        assert.ok(entries.has(`word/${relMatch[1]}`), `Missing media target word/${relMatch[1]} in merged ZIP`);
    }

    // wp:docPr IDs must be strictly unique across the merged document.
    const docPrIds = [...mergedDocXml.matchAll(/<wp:docPr\b[^>]*\bid="(\d+)"/g)].map((m) => m[1]);
    assert.equal(docPrIds.length, 4);
    assert.equal(new Set(docPrIds).size, 4, `Expected 4 unique wp:docPr IDs, got ${docPrIds.join(', ')}`);

    console.log('bulk-docx-download-browser-check passed.');
} finally {
    await browser.close();
    server.close();
    await rm(tempDownloadDir, { recursive: true, force: true });
}
