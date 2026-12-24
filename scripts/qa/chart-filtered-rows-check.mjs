/**
 * Browser chart sweep vs. a filtered relationship (#656).
 *
 *   node scripts/qa/chart-filtered-rows-check.mjs
 *
 * prepareChartsClientSide pages EVERY child of the record through getChildRecordPage,
 * which has no idea what the template filtered. When the template's Query Config puts
 * a WHERE on the relationship (or the tag has where=/groupBy=), the counts it built
 * covered every contact while the loop beside the chart showed only the matches, and
 * the server preferred those supplied counts over its own correct ones.
 *
 * The server now marks such tags rowsFiltered. This check drives the real module with
 * stubbed Apex calls and proves a flagged tag hands the whole deck back to the Apex
 * path (null) WITHOUT sweeping, while an unflagged deck still sweeps as before.
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

// Swap the three Apex imports for stubs this harness controls.
const src = readFileSync(
    new URL('../../force-app/main/default/lwc/docGenChartJs/docGenChartJs.js', import.meta.url),
    'utf8'
).replace(
    /^import\s+(\w+)\s+from\s+'@salesforce\/apex\/[^']+';$/gm,
    'const $1 = (...args) => globalThis.__apex.$1(...args);'
);
const tmp = join(tmpdir(), `cjs.filtered.${process.pid}.mjs`);
writeFileSync(tmp, src);
const m = await import(pathToFileURL(tmp).href + '?v=' + Date.now());

let fail = 0;
const ok = (c, msg) => {
    console.log((c ? '  ok  ' : ' FAIL ') + msg);
    if (!c) fail++;
};

const ROWS = [
    { Id: '003A', Department: 'Parts' },
    { Id: '003B', Department: 'Service' }
];

function stubApex(tags) {
    const calls = { pages: 0 };
    globalThis.__apex = {
        getChartTagsForTemplate: async () => tags,
        getChildRecordPage: async () => {
            calls.pages++;
            return { records: ROWS, lastId: '003B', hasMore: false };
        },
        uploadChartImage: async () => null
    };
    return calls;
}

const bucketTag = (extra) => ({
    kind: 'bucket',
    signature: 'sig-bucket',
    relName: 'Contacts',
    fieldApi: 'Department',
    style: 'bucket',
    childObject: 'Contact',
    lookupField: 'AccountId',
    options: {},
    rowsFiltered: false,
    ...extra
});

const run = () => m.prepareChartsClientSide({ templateId: 'a0F', recordId: '001', ChartCtor: null });

// --- isRowsFiltered: the decision itself -------------------------------------------
ok(typeof m.isRowsFiltered === 'function', 'isRowsFiltered is exported');
if (typeof m.isRowsFiltered === 'function') {
    ok(m.isRowsFiltered(bucketTag({ rowsFiltered: true })) === true, 'server flag rowsFiltered=true is honoured');
    ok(m.isRowsFiltered(bucketTag()) === false, 'an unfiltered tag is not flagged');
    ok(
        m.isRowsFiltered(bucketTag({ options: { where: "Title = 'Pilot'" } })) === true,
        'where= modifier is caught even without the server flag'
    );
    ok(
        m.isRowsFiltered(bucketTag({ options: { groupBy: 'Title' } })) === true,
        'groupBy= modifier (mixed case key) is caught'
    );
    ok(m.isRowsFiltered(bucketTag({ options: { where: '  ' } })) === false, 'a blank where= is not a filter');
    ok(m.isRowsFiltered(bucketTag({ options: { colors: '#fff' } })) === false, 'other modifiers are not filters');
    ok(m.isRowsFiltered(null) === false, 'null tag is safe');
}

// --- prepareChartsClientSide: filtered deck goes to the Apex path -----------------
{
    const calls = stubApex([bucketTag({ rowsFiltered: true })]);
    const res = await run();
    ok(res === null, 'template-filtered relationship → null (Apex chart path)');
    ok(calls.pages === 0, 'no unfiltered sweep runs for it');
}
{
    const calls = stubApex([bucketTag({ options: { where: "Title = 'Pilot'" } })]);
    const res = await run();
    ok(res === null && calls.pages === 0, 'where= tag → null, no sweep');
}
{
    // One filtered tag spoils the deck: the merge would otherwise mix supplied and
    // server counts for the same relationship.
    const calls = stubApex([bucketTag(), bucketTag({ signature: 'sig-2', rowsFiltered: true })]);
    const res = await run();
    ok(res === null && calls.pages === 0, 'mixed deck with one filtered tag → null, no sweep');
}

// --- Unfiltered deck: unchanged behaviour -----------------------------------------
{
    const calls = stubApex([bucketTag()]);
    const res = await run();
    ok(res !== null && calls.pages === 1, 'unfiltered deck still sweeps in the browser');
    const buckets = res && res.bucketMap ? JSON.parse(res.bucketMap['sig-bucket'] || '[]') : [];
    ok(
        buckets.length === 2 && buckets.every((b) => b.count === 1),
        'unfiltered deck supplies counts for every child, as before'
    );
}

console.log(fail ? `\n${fail} check(s) FAILED` : '\nAll filtered-rows checks passed.');
process.exit(fail ? 1 : 0);
