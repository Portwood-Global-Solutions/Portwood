/**
 * Run with node scripts/qa/designer-table-loops-check.mjs.
 * Uses Chromium's HTML parser to exercise the Designer's preview/serialize path.
 */
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { chromium } from 'playwright';

const lwc = new URL('../../force-app/main/default/lwc/', import.meta.url);
const moduleUrl = (source) => 'data:text/javascript;base64,' + Buffer.from(source).toString('base64');
const utilities = moduleUrl(await readFile(new URL('docGenUtils/docGenUtils.js', lwc), 'utf8'));
const authoring = moduleUrl(
    (await readFile(new URL('docGenAuthoringKit/docGenAuthoringKit.js', lwc), 'utf8')).replace(
        "'c/docGenUtils'",
        JSON.stringify(utilities)
    )
);

const template =
    '<table><thead><tr>{#IF ShowPrice}<th>Price</th>{:else}<th>Hidden</th>{/IF}</tr></thead>' +
    '<tbody>{#Items}<tr title="Amount > 0"><td>{Name}</td><td>{Price}</td></tr>{/Items}</tbody></table>';
const browser = await chromium.launch({ channel: process.env.PORTWOOD_CHROME_CHANNEL || undefined });
try {
    const page = await browser.newPage();
    const result = await page.evaluate(
        async ({ authoring, template }) => {
            const { scopeHtmlForInlinePreview } = await import(authoring);
            const mount = () => document.createElement('div');
            const unprotected = mount();
            unprotected.innerHTML = template;
            const roundTrip = (source) => {
                const host = mount();
                host.innerHTML = scopeHtmlForInlinePreview(source);
                const saved = document.createElement('template');
                saved.innerHTML = host.querySelector('.dg-pv').innerHTML;
                const table = saved.content.querySelector('table');
                return table.outerHTML;
            };
            const first = roundTrip(template);
            return {
                fostered: unprotected.firstChild.nodeType === Node.TEXT_NODE,
                first,
                second: roundTrip(first)
            };
        },
        { authoring, template }
    );
    assert(result.fostered, 'Fixture reproduces the browser moving raw table controls ahead of the table');
    assert.match(
        result.first,
        /<tr><!--\{#IF ShowPrice\}--><th>Price<\/th><!--\{:else\}--><th>Hidden<\/th><!--\{\/IF\}--><\/tr>/
    );
    assert.match(
        result.first,
        /<tbody><!--\{#Items\}--><tr title="Amount &gt; 0"><td>\{Name\}<\/td><td>\{Price\}<\/td><\/tr><!--\{\/Items\}--><\/tbody>/
    );
    assert.equal(result.second, result.first, 'Saving and reopening preserves control boundaries exactly');

    // #481: the running header and footer bands are filled with innerHTML and read back as a
    // string (_mountChromeBands / _extractBandHtml in docGenAdmin), so they need the same
    // protection as the body canvas.
    const header =
        '<table><tr><th>Contacts on {Name}</th></tr>{#Contacts}<tr><td>{FirstName} {LastName}</td></tr>{/Contacts}</table>';
    const footer =
        "<table><tr><td>Page {PageNumber}</td>{#IF Industry = 'Transportation'}<td>Freight</td>{:else}<td>Other</td>{/IF}</tr></table>";
    const bands = await page.evaluate(
        async ({ authoring, header, footer }) => {
            const { chromeBandMarkup } = await import(authoring);
            const raw = document.createElement('div');
            raw.innerHTML = header;
            const roundTrip = (stored) => {
                const band = document.createElement('div');
                band.innerHTML = chromeBandMarkup(stored);
                const saved = document.createElement('template');
                saved.innerHTML = band.innerHTML;
                const out = document.createElement('div');
                out.appendChild(saved.content);
                return out.innerHTML.trim();
            };
            const headerFirst = roundTrip(header);
            const footerFirst = roundTrip(footer);
            return {
                fostered: raw.firstChild.nodeType === Node.TEXT_NODE,
                headerFirst,
                headerSecond: roundTrip(headerFirst),
                footerFirst,
                footerSecond: roundTrip(footerFirst),
                empty: chromeBandMarkup(''),
                missing: chromeBandMarkup(null),
                plain: chromeBandMarkup('<p>{Name} — Page {PageNumber} {#IF Paid}PAID{/IF}</p>')
            };
        },
        { authoring, header, footer }
    );
    assert(bands.fostered, 'Fixture reproduces the browser moving a raw header loop above its table');
    assert.equal(
        bands.headerFirst,
        '<table><tbody><tr><th>Contacts on {Name}</th></tr><!--{#Contacts}--><tr><td>{FirstName} {LastName}</td></tr><!--{/Contacts}--></tbody></table>',
        'A header loop between table rows stays between the rows'
    );
    assert.equal(
        bands.footerFirst,
        "<table><tbody><tr><td>Page {PageNumber}</td><!--{#IF Industry = 'Transportation'}--><td>Freight</td><!--{:else}--><td>Other</td><!--{/IF}--></tr></tbody></table>",
        'A footer condition between table cells stays between the cells'
    );
    assert.equal(bands.headerSecond, bands.headerFirst, 'Reopening the header changes nothing');
    assert.equal(bands.footerSecond, bands.footerFirst, 'Reopening the footer changes nothing');
    assert.equal(bands.empty, '<p><br/></p>', 'An empty band still gets a paragraph for the caret');
    assert.equal(bands.missing, '<p><br/></p>', 'A missing header or footer still gets a paragraph for the caret');
    assert.equal(
        bands.plain,
        '<p>{Name} — Page {PageNumber} {#IF Paid}PAID{/IF}</p>',
        'Tags outside a table are left exactly as written'
    );

    // The band write in the Designer must go through the helper tested above.
    const admin = await readFile(new URL('docGenAdmin/docGenAdmin.js', lwc), 'utf8');
    assert.match(
        admin,
        /band\.innerHTML = chromeBandMarkup\(stored\);/,
        '_mountChromeBands must fill the header and footer bands through chromeBandMarkup'
    );
    console.log('Designer table loop and conditional round-trip passed in Chromium (body, header and footer).');
} finally {
    await browser.close();
}
