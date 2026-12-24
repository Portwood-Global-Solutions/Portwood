/**
 * Edit modal — the Designer is offered only for a SAVED HTML or Canvas Type.
 *
 *   node scripts/qa/designer-unsaved-type-check.mjs
 *
 * Issue #820. Changing a Word template's Type to HTML and clicking Legacy
 * designer before saving showed "Could not load HTML body — BLOB is not a valid
 * UTF-8 string". The modal chose the designer from the unsaved Type in the form,
 * while the Designer loads the saved active version's body, still the .docx.
 *
 * Unlike a model of the logic, this runs the component's REAL members: the
 * getters, handleEditTypeChange and _loadBodyIntoEditor are cut out of
 * docGenAdmin.js and evaluated against a stand-in `this`. The HTML is checked
 * for the wiring, and the source for every place the saved Type is set.
 */
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const LWC = path.join(ROOT, 'force-app', 'main', 'default', 'lwc', 'docGenAdmin');
const JS = readFileSync(path.join(LWC, 'docGenAdmin.js'), 'utf8').replace(/\r\n/g, '\n');
const HTML = readFileSync(path.join(LWC, 'docGenAdmin.html'), 'utf8').replace(/\r\n/g, '\n');

let fail = 0;
const ok = (c, m, detail) => {
    console.log((c ? '  ok  ' : ' FAIL ') + m + (!c && detail ? `\n        ${detail}` : ''));
    if (!c) fail++;
};

/**
 * Source of a class member, from its signature to its matching closing brace.
 * The LAST definition wins, as it does in a JS class body (isCanvasTemplate is
 * declared twice).
 */
function member(signature) {
    const at = JS.lastIndexOf(`\n    ${signature} {`);
    if (at < 0) return null;
    let i = JS.indexOf('{', at + signature.length);
    const start = at + 1;
    let depth = 0;
    for (; i < JS.length; i++) {
        if (JS[i] === '{') depth++;
        else if (JS[i] === '}' && --depth === 0) return JS.slice(start, i + 1);
    }
    return null;
}

const SIGNATURES = [
    'get isEditTypeHtml()',
    'get isCanvasTemplate()',
    'get isEditTypeChangeUnsaved()',
    'get showModalLegacyDesignerButton()',
    'get showModalCanvasDesignerButton()',
    'get unsavedTypeDesignerHint()',
    'handleEditTypeChange(event)',
    'async _loadBodyIntoEditor()'
];

console.log('\nthe component members exist');
const sources = SIGNATURES.map((s) => [s, member(s)]);
sources.forEach(([s, src]) => ok(!!src, s));

let Component = null;
if (sources.every(([, src]) => src)) {
    // getVersionBody / getHtmlTemplateBody are the component's Apex imports.
    Component = new Function(
        'getVersionBody',
        'getHtmlTemplateBody',
        `return class {\n${sources.map(([, src]) => src).join('\n')}\n};`
    );
}

function editor({ saved, versions = [], getVersionBody, getHtmlTemplateBody } = {}) {
    const Cls = Component(getVersionBody || (async () => '<p>stored</p>'), getHtmlTemplateBody || (async () => null));
    const e = new Cls();
    // What openEditModal / _applyActiveVersionSettings leave behind.
    e.editTemplateId = 'a0F000000000001';
    e.editTemplateType = saved;
    e._savedTemplateType = saved;
    e.editTemplateOutputFormat = 'PDF';
    e._outputFormatForType = (type, current) => current;
    e.versions = versions;
    e._lastUploadedHtmlText = null;
    e.toasts = [];
    e.showToast = (title, message, variant) => e.toasts.push({ title, message, variant });
    e.synced = [];
    e._syncHtmlBodyEditorDom = (html) => e.synced.push(html);
    return e;
}
const pick = (e, type) => e.handleEditTypeChange({ detail: { value: type } });

if (Component) {
    console.log('\nthe reported case: saved Word, Type changed to HTML, not saved');
    {
        const e = editor({ saved: 'Word' });
        pick(e, 'HTML');
        ok(e.isEditTypeHtml, 'the HTML panel still shows (upload stays available)');
        ok(e.isEditTypeChangeUnsaved, 'the change is seen as unsaved');
        ok(!e.showModalLegacyDesignerButton, 'Legacy designer is NOT offered');
        ok(
            e.unsavedTypeDesignerHint ===
                'Save as New Version to switch this template to HTML, then open the Designer.',
            'the hint says to save first',
            e.unsavedTypeDesignerHint
        );
    }

    console.log('\nsaved Word, Type changed to Canvas, not saved');
    {
        const e = editor({ saved: 'Word' });
        pick(e, 'Canvas');
        ok(!e.showModalCanvasDesignerButton, 'Open Canvas Designer is NOT offered');
        ok(
            /to Canvas, then open the Canvas Designer\.$/.test(e.unsavedTypeDesignerHint),
            'the hint names the Canvas Designer'
        );
    }

    console.log('\nchanged and changed back');
    {
        const e = editor({ saved: 'Word' });
        pick(e, 'HTML');
        pick(e, 'Word');
        ok(!e.isEditTypeChangeUnsaved, 'no unsaved change is reported');
    }

    console.log('\nsaved HTML and saved Canvas templates are unaffected');
    {
        const html = editor({ saved: 'HTML' });
        ok(html.showModalLegacyDesignerButton, 'saved HTML: Legacy designer is offered');
        ok(!html.isEditTypeChangeUnsaved, 'saved HTML: nothing unsaved');
        const canvas = editor({ saved: 'Canvas' });
        ok(canvas.showModalCanvasDesignerButton, 'saved Canvas: Open Canvas Designer is offered');
    }

    console.log('\nafter Save as New Version the active version carries the new Type');
    {
        const e = editor({ saved: 'Word' });
        pick(e, 'HTML');
        e._savedTemplateType = 'HTML'; // what _applyActiveVersionSettings sets on reload
        ok(e.showModalLegacyDesignerButton, 'Legacy designer is offered again');
    }

    console.log('\nno template open');
    {
        const e = editor({ saved: 'Word' });
        e.editTemplateId = null;
        pick(e, 'HTML');
        ok(!e.isEditTypeChangeUnsaved, 'nothing is reported as unsaved');
    }

    console.log('\n_loadBodyIntoEditor: a body that is not text');
    {
        const e = editor({
            saved: 'HTML',
            versions: [{ Id: 'a0E000000000001', isActive: true }],
            getVersionBody: async () => {
                throw { body: { message: 'BLOB is not a valid UTF-8 string' } };
            }
        });
        await e._loadBodyIntoEditor();
        const t = e.toasts[0] || {};
        ok(e.toasts.length === 1 && t.variant === 'info', 'one info toast, not an error', JSON.stringify(e.toasts));
        ok(
            !/BLOB is not a valid UTF-8/.test(`${t.title} ${t.message}`),
            'the raw platform message is not shown',
            t.message
        );
        ok(/Word, Excel, PowerPoint or PDF/.test(t.message || ''), 'it says what the file is', t.message);
        ok(e.synced.length === 1 && e.synced[0] === '', 'the editor opens on a blank page');
    }

    console.log('\n_loadBodyIntoEditor: any other failure is still an error');
    {
        const e = editor({
            saved: 'HTML',
            versions: [{ Id: 'a0E000000000001', isActive: true }],
            getVersionBody: async () => {
                throw { body: { message: 'Insufficient access' } };
            }
        });
        await e._loadBodyIntoEditor();
        const t = e.toasts[0] || {};
        ok(
            t.variant === 'error' && t.title === 'Could not load HTML body',
            'error toast with the real message',
            JSON.stringify(t)
        );
    }

    console.log('\n_loadBodyIntoEditor: a real HTML body loads as before');
    {
        const e = editor({ saved: 'HTML', versions: [{ Id: 'a0E000000000001', isActive: true }] });
        await e._loadBodyIntoEditor();
        ok(e.toasts.length === 0 && e.synced[0] === '<p>stored</p>', 'body loaded, no toast');
    }
}

console.log('\nthe saved Type is set wherever the Type is loaded from Salesforce');
ok(
    /this\.editTemplateType = row\[F\.Type\];\s*this\._savedTemplateType = row\[F\.Type\];/.test(JS),
    'openEditModal: from the template row'
);
ok(
    /this\.editTemplateType = active\[F\.Type\];\s*this\._savedTemplateType = active\[F\.Type\];/.test(JS),
    '_applyActiveVersionSettings: from the active version'
);
const cleared = (JS.match(/this\.editTemplateType = null;/g) || []).length;
const savedCleared = (JS.match(/this\.editTemplateType = null;\s*this\._savedTemplateType = null;/g) || []).length;
ok(cleared > 0 && cleared === savedCleared, `cleared together (${savedCleared}/${cleared})`);

console.log('\nthe modal buttons are wired to the new getters');
/** True when `label` sits inside an open `<template lwc:if={getter}>`. */
function insideIf(label, getter) {
    const button = HTML.indexOf(`label="${label}"`);
    const open = HTML.lastIndexOf(`<template lwc:if={${getter}}>`, button);
    return button > 0 && open > 0 && !HTML.slice(open, button).includes('</template>');
}
ok(insideIf('Legacy designer', 'showModalLegacyDesignerButton'), 'Legacy designer');
ok(insideIf('Open Canvas Designer', 'showModalCanvasDesignerButton'), 'Open Canvas Designer');
ok((HTML.match(/\{unsavedTypeDesignerHint\}/g) || []).length === 2, 'the hint is shown in both panels');

console.log(fail ? `\n${fail} FAILED` : '\nALL PASSED');
process.exit(fail ? 1 : 0);
