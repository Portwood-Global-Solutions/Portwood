/**
 * Run with node scripts/qa/designer-photo-block-check.mjs.
 * Tests the current Images panel, not the old unused raw-image insertion path.
 * This is an offline authoring check; Salesforce PDF output needs an org.
 */
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { JSDOM } from 'jsdom';

const lwc = new URL('../../force-app/main/default/lwc/', import.meta.url);
const source = await readFile(new URL('docGenAdmin/docGenAdmin.js', lwc), 'utf8');
const template = await readFile(new URL('docGenAdmin/docGenAdmin.html', lwc), 'utf8');
const extract = (start, end) => {
    const a = source.indexOf(start);
    const b = source.indexOf(end, a);
    assert.ok(a >= 0 && b > a);
    return source.slice(a, b);
};
const Admin = new Function(
    'ShowToastEvent',
    'return class Admin {\n' +
        extract('    get filteredAssets()', '    // --- Notion-style slash-command menu ---') +
        extract('    async handleCopyEditTag(event)', '    // Split a string on commas') +
        '\n}'
)(
    class {
        constructor(detail) {
            this.detail = detail;
        }
    }
);
const editor = new Admin();
const input = [
    { id: '1', name: 'Site photo', assetKey: 'site-photo', mergeTag: '{%asset:site-photo:500x}' },
    { id: '2', name: 'Logo', assetKey: 'company-logo', mergeTag: '{%asset:company-logo:160x}' },
    { id: '3', name: 'Unscaled photo', assetKey: 'unscaled', mergeTag: '{%asset:unscaled}' }
];
editor.wizardAssets = input.map(Object.freeze);
assert.equal(editor.hasFilteredAssets, true);
assert.equal(editor.filteredAssets.length, 3);
const [photo, logo, unscaled] = editor.filteredAssets;
assert.equal(photo.photoBlock, '<div style="page-break-inside: avoid">{%asset:site-photo:500x}</div>');
assert.equal(photo.photoBlockLabel, 'Copy photo block for Site photo');
assert.equal(photo.mergeTag, input[0].mergeTag);
assert.equal(logo.mergeTag, input[1].mergeTag);
assert.equal(unscaled.photoBlock, '<div style="page-break-inside: avoid">{%asset:unscaled}</div>');
assert.equal(input[0].photoBlock, undefined, 'Original asset state is not mutated');

editor.panelSearch = 'SITE-PHOTO';
assert.deepEqual(
    editor.filteredAssets.map((row) => row.id),
    ['1']
);
editor.panelSearch = 'absent';
assert.equal(editor.hasFilteredAssets, false);
editor.panelSearch = '';

const dom = new JSDOM(template);
const findAssetTemplate = (root) => {
    for (const candidate of root.querySelectorAll('template')) {
        if (candidate.getAttribute('for:each') === '{filteredAssets}') return candidate;
        const nested = findAssetTemplate(candidate.content);
        if (nested) return nested;
    }
    return null;
};
const assetTemplate = findAssetTemplate(dom.window.document);
assert.ok(assetTemplate, 'Images panel template exists');
const nested = assetTemplate.content;
const card = nested.querySelector('.dg-image-thumb');
const button = nested.querySelector('button[data-tag="{asset.photoBlock}"]');
assert.equal(card.getAttribute('data-snippet'), '{asset.mergeTag}');
assert.equal(card.getAttribute('onclick'), '{handleInsertTagSnippet}');
assert.equal(card.getAttribute('onmousedown'), '{handleChipDragMouseDown}');
assert.equal(button.getAttribute('onclick'), '{handleCopyEditTag}');
assert.equal(button.getAttribute('aria-label'), '{asset.photoBlockLabel}');
assert.equal(button.parentElement, card.parentElement, 'Copy action must be outside the drag/click target');

let copied = [];
let toasts = [];
editor._copyToClipboard = async (text) => copied.push(text);
editor.dispatchEvent = (event) => toasts.push(event.detail);
await editor.handleCopyEditTag({ currentTarget: { dataset: { tag: photo.photoBlock } } });
assert.deepEqual(copied, [photo.photoBlock]);
assert.equal(toasts.at(-1).variant, 'success');
editor._copyToClipboard = async () => {
    throw new Error('clipboard denied');
};
await editor.handleCopyEditTag({ currentTarget: { dataset: { tag: photo.photoBlock } } });
assert.equal(toasts.at(-1).variant, 'error');

const moduleUrl = (code) => 'data:text/javascript;base64,' + Buffer.from(code).toString('base64');
const utilities = moduleUrl(await readFile(new URL('docGenUtils/docGenUtils.js', lwc), 'utf8'));
const authoring = moduleUrl(
    (await readFile(new URL('docGenAuthoringKit/docGenAuthoringKit.js', lwc), 'utf8')).replace(
        "'c/docGenUtils'",
        JSON.stringify(utilities)
    )
);
const { scopeHtmlForInlinePreview } = await import(authoring);
const existing = '<p>Inline ' + logo.mergeTag + '</p><table><tr><td>' + logo.mergeTag + '</td></tr></table>';
const markup =
    existing +
    '<p>Photo 1</p>' +
    photo.photoBlock +
    '<p>Photo 2</p>' +
    photo.photoBlock +
    '<p>Photo 3</p>' +
    unscaled.photoBlock +
    '<p>END OF DOCUMENT</p>';
const host = dom.window.document.createElement('div');
host.innerHTML = scopeHtmlForInlinePreview(markup);
const page = host.querySelector('.dg-pv');
const block = page.querySelector('div[style="page-break-inside: avoid"]');
assert.equal(block.textContent, photo.mergeTag);
assert.equal(block.nextElementSibling.textContent, 'Photo 2');
assert.equal(page.lastElementChild.textContent, 'END OF DOCUMENT');
assert.equal(page.querySelector('p').textContent, 'Inline ' + logo.mergeTag);
assert.equal(page.querySelector('td').textContent, logo.mergeTag);
assert.equal(page.querySelectorAll('div[style="page-break-inside: avoid"]').length, 3);
console.log(
    'Designer photo block: filtered asset, separate copy control, clipboard, source and preview checks passed.'
);
