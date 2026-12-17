/**
 * docGenGiantSlides — a large list continues onto more slides.
 *
 *   node scripts/qa/giant-slides-check.mjs
 *
 * One slide table holding every record of a large list opens as a BLANK slide:
 * PowerPoint stops drawing the slide somewhere between 950 and 1,000 rows. The
 * file is valid and every row is in it, so checks on the XML alone passed while
 * users saw nothing (#733). This asserts that records are spread over slides that
 * can hold them, in order, none lost or repeated, in a package PowerPoint accepts.
 */

import { readFileSync } from 'node:fs';

const src = readFileSync(
    new URL('../../force-app/main/default/lwc/docGenRunner/docGenGiantSlides.js', import.meta.url),
    'utf8'
);
const { spreadRowsAcrossSlides } = await import('data:text/javascript;base64,' + Buffer.from(src).toString('base64'));

let fail = 0;
const ok = (c, m) => {
    console.log((c ? '  ok  ' : ' FAIL ') + m);
    if (!c) fail++;
};

const PH = '<!--DOCGEN_GIANT_LOOP_PLACEHOLDER-->';
const SLIDE = 'ppt/slides/slide1.xml';
const REL = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const cell = (t) =>
    `<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:rPr sz="1200"/><a:t>${t}</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>`;
const row = (...cells) => `<a:tr h="274320">${cells.map(cell).join('')}</a:tr>`;
const shape = (y, text) =>
    `<p:sp><p:spPr><a:xfrm><a:off x="0" y="${y}"/><a:ext cx="9000000" cy="300000"/></a:xfrm></p:spPr>` +
    `<p:txBody><a:bodyPr/><a:p><a:r><a:rPr sz="1400"/><a:t>${text}</a:t></a:r></a:p></p:txBody></p:sp>`;
const slide = (body) => `<p:sld><p:cSld><p:spTree>${body}</p:spTree></p:cSld></p:sld>`;
const table = (total = '') =>
    `<p:graphicFrame><p:xfrm><a:off x="0" y="1463040"/><a:ext cx="8000000" cy="900000"/></p:xfrm><a:graphic>` +
    `<a:graphicData><a:tbl><a:tblGrid><a:gridCol w="4000000"/><a:gridCol w="4000000"/></a:tblGrid>` +
    `${row('HEADING', 'Amount')}${PH}${total}</a:tbl></a:graphicData></a:graphic></p:graphicFrame>`;
const deck = (slideXml) => ({
    '[Content_Types].xml': '<Types><Override PartName="/ppt/slides/slide1.xml" ContentType="x"/></Types>',
    'ppt/presentation.xml':
        '<p:presentation><p:sldIdLst><p:sldId id="256" r:id="rId2"/><p:sldId id="300" r:id="rId9"/></p:sldIdLst>' +
        '<p:sldSz cx="12192000" cy="6858000"/><p14:sectionLst><p14:section><p14:sldIdLst><p14:sldId id="256"/>' +
        '<p14:sldId id="300"/></p14:sldIdLst></p14:section></p14:sectionLst></p:presentation>',
    'ppt/_rels/presentation.xml.rels':
        `<Relationships><Relationship Id="rId2" Type="${REL}/slide" Target="slides/slide1.xml"/>` +
        `<Relationship Id="rId9" Type="${REL}/slide" Target="slides/slide4.xml"/></Relationships>`,
    [SLIDE]: slideXml,
    'ppt/slides/slide4.xml': slide(shape(0, 'Closing slide')),
    'ppt/slides/_rels/slide1.xml.rels':
        `<Relationships><Relationship Id="rId1" Type="${REL}/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>` +
        `<Relationship Id="rId3" Type="${REL}/notesSlide" Target="../notesSlides/notesSlide1.xml"/></Relationships>`
});
/** Slides in the order PowerPoint shows them. */
const inOrder = (parts) => {
    const target = {};
    for (const m of parts['ppt/_rels/presentation.xml.rels'].matchAll(/ Id="(\w+)"[^>]*Target="([^"]+)"/g)) {
        target[m[1]] = 'ppt/' + m[2];
    }
    return [...parts['ppt/presentation.xml'].matchAll(/<p:sldId [^>]*r:id="(\w+)"/g)].map((m) => target[m[1]]);
};
const names = (n) => Array.from({ length: n }, (_, i) => `Deal ${String(i + 1).padStart(5, '0')}`);
const found = (parts) => inOrder(parts).flatMap((p) => parts[p].match(/Deal \d{5}/g) || []);

// --- a table of 1,800 records -------------------------------------------------
{
    const parts = deck(slide(shape(200000, 'Medium Customer') + table(row('TOTAL', '99'))));
    const wanted = names(1800);
    const count = spreadRowsAcrossSlides(
        parts,
        SLIDE,
        PH,
        wanted.map((n) => row(n, '$1'))
    );
    const order = inOrder(parts);
    const copies = order.slice(0, count);
    ok(count > 50 && order.length === count + 1, `1,800 rows spread over ${count} slides`);
    ok(JSON.stringify(found(parts)) === JSON.stringify(wanted), 'every record once, in order');
    ok(
        copies.every((p) => (parts[p].match(/<a:tr /g) || []).length * 274320 + 1463040 <= 6858000),
        'no table is taller than its slide'
    );
    ok(
        copies.every((p) => parts[p].includes('HEADING') && parts[p].includes('Medium Customer')),
        'title and heading row on each'
    );
    ok(
        copies.filter((p) => parts[p].includes('TOTAL')).join() === copies[count - 1],
        'the total is on the last one only'
    );
    ok(order[count] === 'ppt/slides/slide4.xml', 'the slide after the loop stays last');
    ok(parts[SLIDE].includes('Deal 00001') && !Object.values(parts).some((x) => x.includes(PH)), 'no placeholder left');
    ok(parts['ppt/slides/slide4.xml'].includes('Closing slide'), 'no existing slide overwritten');
    const ids = [...parts['ppt/presentation.xml'].matchAll(/<p:sldId id="(\d+)"/g)].map((m) => m[1]);
    const section = [...parts['ppt/presentation.xml'].matchAll(/<p14:sldId id="(\d+)"/g)].map((m) => m[1]);
    ok(new Set(ids).size === order.length, 'slide ids are unique');
    ok(section.join() === ids.join(), 'the section lists the same slides in the same order');
    ok(
        copies.every((p) => parts['[Content_Types].xml'].includes(`"/${p}"`)),
        'each slide has a content type'
    );
    const rels = copies.map((p) => parts[p.replace('slides/', 'slides/_rels/') + '.rels']);
    ok(
        rels.every((r) => r && r.includes('slideLayout')),
        'each copy keeps its layout'
    );
    ok(rels.filter((r) => r.includes('notesSlide')).length === 1, 'speaker notes stay with the original only');
}

// --- wrapping, footers, total -------------------------------------------------
{
    const short = deck(slide(table()));
    const long = deck(slide(table()));
    const footer = deck(slide(table() + shape(5500000, 'Confidential')));
    const rows = names(200);
    const a = spreadRowsAcrossSlides(
        short,
        SLIDE,
        PH,
        rows.map((n) => row(n, '1'))
    );
    const b = spreadRowsAcrossSlides(
        long,
        SLIDE,
        PH,
        rows.map((n) => row(n + ' renewal and expansion'.repeat(8), '1'))
    );
    const c = spreadRowsAcrossSlides(
        footer,
        SLIDE,
        PH,
        rows.map((n) => row(n, '1'))
    );
    ok(b > a * 2, `rows that wrap take more slides (${a} → ${b})`);
    ok(c > a, `a footer is kept clear (${a} → ${c})`);
    ok(found(long).length === 200 && found(footer).length === 200, 'no record lost either way');
    for (let n = 1; n <= 40; n++) {
        const p = deck(slide(table(row('TOTAL', '9'))));
        const count = spreadRowsAcrossSlides(
            p,
            SLIDE,
            PH,
            names(n).map((x) => row(x, '1'))
        );
        const last = p[inOrder(p)[count - 1]];
        if (
            found(p).length !== n ||
            !/Deal/.test(last) ||
            (last.match(/<a:tr /g) || []).length * 274320 + 1463040 > 6858000
        ) {
            ok(false, `${n} rows and a total`);
        }
    }
    ok(true, '1 to 40 rows with a total: checked');
}

// --- a chart and an embedded object on the loop's slide ---------------------------
{
    const parts = deck(slide(table()));
    const rels = 'ppt/slides/_rels/slide1.xml.rels';
    parts[rels] = parts[rels].replace(
        '</Relationships>',
        `<Relationship Id="rId5" Type="${REL}/chart" Target="../charts/chart1.xml"/>` +
            `<Relationship Id="rId6" Type="${REL}/image" Target="../media/logo.png"/>` +
            `<Relationship Id="rId7" Type="${REL}/oleObject" Target="../embeddings/oleObject1.bin"/></Relationships>`
    );
    parts['ppt/charts/chart1.xml'] =
        '<c:chartSpace><c:externalData r:id="rId1"><c:autoUpdate val="0"/></c:externalData></c:chartSpace>';
    parts['ppt/charts/_rels/chart1.xml.rels'] =
        `<Relationships><Relationship Id="rId1" Type="${REL}/package" Target="../embeddings/Book1.xlsx"/></Relationships>`;
    parts['[Content_Types].xml'] = parts['[Content_Types].xml'].replace(
        '</Types>',
        '<Override PartName="/ppt/charts/chart1.xml" ContentType="chart"/></Types>'
    );
    const binaries = {
        'ppt/embeddings/Book1.xlsx': 'AAAA',
        'ppt/embeddings/oleObject1.bin': 'BBBB',
        'ppt/media/logo.png': 'CCCC'
    };
    const count = spreadRowsAcrossSlides(
        parts,
        SLIDE,
        PH,
        names(60).map((n) => row(n, '1')),
        binaries
    );
    const all = inOrder(parts)
        .slice(0, count)
        .map((p) => parts[p.replace('slides/', 'slides/_rels/') + '.rels']);
    const charts = all.map((r) => /Target="[^"]*?(charts\/[^"]+)"/.exec(r)[1]);
    ok(count > 2 && new Set(charts).size === count, 'no two slides share a chart (PowerPoint refuses such a file)');
    ok(
        charts.every((c) => parts[`ppt/${c}`] && parts['[Content_Types].xml'].includes(`/ppt/${c}"`)),
        'each chart exists and has a type'
    );
    ok(
        parts['ppt/charts/chart1.xml'].includes('externalData') &&
            charts.slice(1).every((c) => !parts[`ppt/${c}`].includes('externalData')),
        'only the original chart carries its workbook'
    );
    ok(
        Object.keys(binaries).filter((k) => k.includes('oleObject')).length === count,
        'each slide has its own embedded object'
    );
    ok(
        all.every((r) => r.includes('media/logo.png')),
        'pictures are shared'
    );
}

// --- a loop inside a text box ---------------------------------------------------
{
    const inline = deck(slide(shape(1000000, 'Deals: ' + PH)));
    const wanted = names(1800);
    const count = spreadRowsAcrossSlides(
        inline,
        SLIDE,
        PH,
        wanted.map((n) => n + ', ')
    );
    ok(
        count > 1 && JSON.stringify(found(inline)) === JSON.stringify(wanted),
        `text box spread over ${count} slides, in order`
    );
    const one = deck(slide(table()));
    ok(spreadRowsAcrossSlides(one, SLIDE, PH, [row('Deal 00001 $& cost', '1')]) === 1, 'one record stays on one slide');
    ok(one[SLIDE].includes('$& cost'), '"$" in data is kept as typed');
}

console.log(fail ? `\n${fail} FAILED` : '\nall passed');
process.exit(fail ? 1 : 0);
