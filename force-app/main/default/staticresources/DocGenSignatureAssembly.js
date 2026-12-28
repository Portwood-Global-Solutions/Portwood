/*
 * #778 — builds the signing document of a PDF request sent from Flow, in the first signer's
 * browser. Used by DocGenSignaturePdf.page; tested by scripts/qa/flow-record-pdfs-check.mjs.
 *
 * Input: the request's pinned files, in order, as { title, base64 }.
 * Output: { base64, layout } where layout = { pages: [{x,y,width,height,rotation}], files:
 * [{pageStart,pageEnd}] }. One file is used exactly as it is (base64 is null: the server keeps
 * its own copy); several are combined with pdf-lib, the same way the record-page sender does.
 * The server checks every field against layout before anything is saved.
 */
(function (root) {
    'use strict';
    var MAX_PDF_BYTES = 2097152;
    var MAX_PAGES = 50;

    function base64ToBytes(base64) {
        var text = atob(base64);
        var bytes = new Uint8Array(text.length);
        for (var i = 0; i < text.length; i++) bytes[i] = text.charCodeAt(i);
        return bytes;
    }

    function bytesToBase64(bytes) {
        var text = '';
        for (var i = 0; i < bytes.length; i += 8192) {
            text += String.fromCharCode.apply(null, bytes.subarray(i, i + 8192));
        }
        return btoa(text);
    }

    function hasDigitalSignature(PDFLib, doc) {
        return doc.context.enumerateIndirectObjects().some(function (entry) {
            return entry[1] instanceof PDFLib.PDFDict && entry[1].has(PDFLib.PDFName.of('ByteRange'));
        });
    }

    function geometry(doc) {
        return doc.getPages().map(function (page) {
            var box = page.getCropBox();
            return {
                x: box.x,
                y: box.y,
                width: box.width,
                height: box.height,
                rotation: ((page.getRotation().angle % 360) + 360) % 360
            };
        });
    }

    async function open(PDFLib, file) {
        var doc;
        var name = '"' + (file.title || 'Document') + '"';
        try {
            doc = await PDFLib.PDFDocument.load(base64ToBytes(file.base64));
            doc.getPageCount();
        } catch (_err) {
            throw new Error(name + ' is encrypted or cannot be opened. Ask the sender for an unlocked copy.');
        }
        if (hasDigitalSignature(PDFLib, doc)) {
            throw new Error(name + ' already has a digital signature. Ask the sender for an unsigned copy.');
        }
        if (!doc.getPageCount()) throw new Error(name + ' has no pages. Ask the sender to check the file.');
        return doc;
    }

    async function assemble(PDFLib, files) {
        if (!files || !files.length) throw new Error('This request has no documents.');
        var docs = [];
        var ranges = [];
        var next = 1;
        for (var i = 0; i < files.length; i++) {
            var doc = await open(PDFLib, files[i]);
            var count = doc.getPageCount();
            if (next - 1 + count > MAX_PAGES) {
                throw new Error('The document can have at most ' + MAX_PAGES + ' pages.');
            }
            docs.push(doc);
            ranges.push({ pageStart: next, pageEnd: next + count - 1 });
            next += count;
        }
        if (docs.length === 1) {
            return { base64: null, layout: { pages: geometry(docs[0]), files: ranges } };
        }
        var merged = await PDFLib.PDFDocument.create();
        for (var j = 0; j < docs.length; j++) {
            var copied = await merged.copyPages(docs[j], docs[j].getPageIndices());
            copied.forEach(function (page) {
                merged.addPage(page);
            });
        }
        var bytes = await merged.save();
        if (bytes.length > MAX_PDF_BYTES) throw new Error('The combined document is larger than 2 MB.');
        var check = await PDFLib.PDFDocument.load(bytes);
        return { base64: bytesToBase64(bytes), layout: { pages: geometry(check), files: ranges } };
    }

    var api = { assemble: assemble, MAX_PDF_BYTES: MAX_PDF_BYTES, MAX_PAGES: MAX_PAGES };
    root.DocGenSignatureAssembly = api;
    if (typeof module !== 'undefined' && module.exports) module.exports = api;
})(typeof window !== 'undefined' ? window : globalThis);
