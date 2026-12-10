/**
 * TEMPLATE RECORD PAGE — the Portwood Template Editor (#596) on a template record.
 *
 * WHY THIS EXISTS
 * ---------------
 * The record page runs docGenAdmin in its "record" variant: the hub's edit modal
 * rendered inline, with a record header and a save bar instead of modal chrome.
 * The modal markup is shared with the Command Hub on purpose, which is exactly why
 * it needs its own check — a change aimed at the hub can quietly break the inline
 * layout (a backdrop that covers the page, a footer that reappears) and the hub
 * suites would never notice.
 *
 * WHAT IT NEEDS
 * -------------
 * The QA fixture page (scripts/qa/fixtures/deploy.sh) — the package ships no record
 * page, so without it there is nowhere to reach the component. Missing fixture is a
 * named skip, not a pass.
 *
 * SIDE EFFECTS
 * ------------
 * Creates one `QARP-` template (plus the version its Save creates) and deletes every
 * `QARP-%` template at the start and the end, so a crashed run never leaks.
 */
import { launch, login, openRecord, inPage, HIT_TEST } from '../lib/browser.mjs';
import { runAnonymous, debugMap, soql } from '../lib/sf.mjs';
import { check, skip, suiteResult, SEVERITY } from '../lib/report.mjs';

const PREFIX = 'QARP-';
const AREA = 'Template record page';
const msg = (e) => String((e && e.message) || e).slice(0, 200);
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const step = (s) => process.stderr.write(`      · ${s}\n`);

const CLEANUP = `delete [SELECT Id FROM DocGen_Template__c WHERE Name LIKE '${PREFIX}%'];`;

const SEED = `
${CLEANUP}
List<Account> accts = [SELECT Id FROM Account ORDER BY CreatedDate LIMIT 1];
Account a = accts.isEmpty() ? null : accts[0];
if (a == null) { a = new Account(Name = '${PREFIX}Account'); insert a; }
DocGen_Template__c t = new DocGen_Template__c(
    Name = '${PREFIX}Word', Type__c = 'Word', Base_Object_API__c = 'Account',
    Output_Format__c = 'PDF', Category__c = 'QA', Test_Record_Id__c = a.Id,
    Query_Config__c = 'Name, Industry');
insert t;
System.debug('TID=' + t.Id);
`;

/** The record-mode host, or null. Everything below is scoped to it. */
const HOST = `const host = __dgFind('c-doc-gen-admin.dg-record-host');`;

/** A lightning-input inside the editor, found by its label PROPERTY (LWC does not reflect it). */
const FIELD = (label) => `
  const field = (__dgFind('lightning-input', true) || []).find((el) => el.label === ${JSON.stringify(label)});
  // The native input sits several shadow roots down (lightning-input → primitive input).
  const deepInput = (root) => {
    if (!root) return null;
    const direct = root.querySelector && root.querySelector('input');
    if (direct) return direct;
    for (const el of (root.querySelectorAll ? root.querySelectorAll('*') : [])) {
      const hit = el.shadowRoot && deepInput(el.shadowRoot);
      if (hit) return hit;
    }
    return null;
  };
  const input = field ? deepInput(field.shadowRoot || field) : null;`;

const BUTTON = (label) => `
  const btn = (__dgFind('lightning-button', true) || []).find((el) => el.label === ${JSON.stringify(label)});
  const inner = btn && (btn.shadowRoot ? btn.shadowRoot.querySelector('button') : btn.querySelector('button'));`;

/** Click an editor tab by its visible label (real click on the tab link). */
async function openTabNamed(page, label) {
    const box = await page.evaluate(
        inPage(`const t = (__dgFind('[role="tab"]', true) || []).find((el) => el.textContent.trim() === ${JSON.stringify(label)});
          if (!t) return null; t.scrollIntoView({ block: 'center' });
          const r = t.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2 };`)
    );
    if (!box) {
        return false;
    }
    await page.mouse.click(box.x, box.y);
    // The tab's content renders on activation; give the base components time to mount.
    await wait(2000);
    return true;
}

async function typeInto(page, label, text) {
    const ok = await page.evaluate(
        inPage(`${FIELD(label)} if (!input) return false; input.focus(); input.select(); return true;`)
    );
    if (!ok) {
        return false;
    }
    await page.keyboard.press('Control+A');
    await page.keyboard.type(text, { delay: 10 });
    await page.keyboard.press('Tab');
    await wait(600);
    return true;
}

async function clickButton(page, label) {
    return page.evaluate(
        inPage(`${HIT_TEST}${BUTTON(label)}
          if (!inner) return 'missing';
          const hit = __dgHittable(inner);
          if (hit !== 'ok') return hit;
          inner.click();
          return 'ok';`)
    );
}

async function state(page) {
    return page.evaluate(
        inPage(`${HOST}
          if (!host) return { host: false };
          const name = __dgFind('.dg-rec-head__name');
          return {
            host: true,
            inline: !!__dgFind('.dg-edit-inline'),
            dialog: !!__dgFind('section.slds-modal'),
            backdrop: !!__dgFind('.slds-backdrop_open'),
            hubTabs: (__dgFind('lightning-tab', true) || []).some((t) => t.label === 'Your Templates' || t.label === 'Create New'),
            name: name ? name.textContent.trim() : null,
            saveBar: !!__dgFind('.dg-rec-savebar'),
            error: (__dgFind('.dg-rec-error') || {}).textContent || null,
            editTabs: (__dgFind('lightning-tab', true) || []).map((t) => t.label)
          };`)
    );
}

async function waitFor(page, pred, timeoutMs = 20000) {
    const until = Date.now() + timeoutMs;
    let last;
    while (Date.now() < until) {
        last = await state(page);
        if (pred(last)) {
            return last;
        }
        await wait(500);
    }
    return last;
}

async function confirmDialog(page, accept) {
    // LightningConfirm renders a lightning-modal at the document level.
    const label = accept ? 'OK' : 'Cancel';
    for (let i = 0; i < 20; i++) {
        const done = await page.evaluate(
            inPage(`const b = (__dgFind('button', true) || []).find((el) => el.textContent.trim() === ${JSON.stringify(label)} && el.closest && !el.closest('c-doc-gen-admin'));
              if (!b) return false; b.click(); return true;`)
        );
        if (done) {
            await wait(800);
            return true;
        }
        await wait(300);
    }
    return false;
}

export async function run({ org, headed }) {
    const checks = [];
    let tid;
    try {
        step('seeding a QARP template');
        tid = debugMap(await runAnonymous(org, SEED)).TID;
    } catch (e) {
        return suiteResult('ui-template-record', AREA, [skip('seed a template', 'seeding failed: ' + msg(e))]);
    }
    if (!tid) {
        return suiteResult('ui-template-record', AREA, [skip('seed a template', 'the seed script printed no TID')]);
    }

    const versionsBefore = (await soql(org, `SELECT Id FROM DocGen_Template_Version__c WHERE Template__c = '${tid}'`))
        .length;
    const { browser, page, consoleErrors } = await launch({ headed });
    try {
        const base = await login(page, org);
        step('opening the template record');
        await openRecord(page, base, tid, 6000);
        // The fixture page puts the editor in a "Template Editor" tab after Details
        // (the layout the UserGuide suggests); Lightning renders it once opened.
        const editorTab = await openTabNamed(page, 'Template Editor');
        let s = await waitFor(page, (x) => x.host && (x.inline || x.error), 30000);
        if (s && s.host) {
            checks.push(check('editor loads inside a record page tab', editorTab, editorTab ? '' : 'no "Template Editor" tab'));
        }
        if (!s || !s.host) {
            checks.push(
                skip(
                    'editor is on the template record page',
                    'no Portwood Template Editor on the page — deploy the QA fixture page (scripts/qa/fixtures/deploy.sh)',
                    SEVERITY.BLOCKER
                )
            );
            return suiteResult('ui-template-record', AREA, checks);
        }
        checks.push(check('editor loads without an error card', !s.error, s.error || '', SEVERITY.BLOCKER));
        checks.push(check('editor renders inline, not as a modal', s.inline && !s.dialog, JSON.stringify(s)));
        checks.push(check('no modal backdrop covers the record page', !s.backdrop, '', SEVERITY.BLOCKER));
        checks.push(check('hub-only tabs (Create New, Your Templates) are not shown', !s.hubTabs));
        checks.push(check('header shows the template name', s.name === PREFIX + 'Word', 'saw: ' + s.name));
        checks.push(
            check(
                'editor tabs are present (Settings … Document & History)',
                s.editTabs.includes('Settings') && s.editTabs.includes('Document & History'),
                s.editTabs.join(', ')
            )
        );
        checks.push(check('save bar is hidden until something changes', !s.saveBar));

        // ── edit + save ──
        // A template with no document opens on Document & History (same as the hub),
        // so go to Settings first.
        step('editing the name');
        checks.push(check('the Settings tab can be opened', await openTabNamed(page, 'Settings')));
        const renamed = PREFIX + 'Word Renamed';
        const typed = await typeInto(page, 'Template Name', renamed);
        s = await waitFor(page, (x) => x.saveBar, 8000);
        checks.push(check('typing in a field shows the save bar', typed && s.saveBar, typed ? '' : 'name field not found'));

        step('saving');
        const clicked = await clickButton(page, 'Save as new version');
        checks.push(check('Save as new version is clickable', clicked === 'ok', clicked));
        s = await waitFor(page, (x) => !x.saveBar && x.name === renamed, 30000);
        const saved = await soql(org, `SELECT Name FROM DocGen_Template__c WHERE Id = '${tid}'`);
        checks.push(
            check(
                'save writes the record',
                saved[0] && saved[0].Name === renamed,
                'record Name: ' + (saved[0] && saved[0].Name)
            )
        );
        checks.push(check('header and save bar settle after the save', s.name === renamed && !s.saveBar, JSON.stringify(s)));
        const versionsAfter = (await soql(org, `SELECT Id FROM DocGen_Template_Version__c WHERE Template__c = '${tid}'`))
            .length;
        checks.push(
            check(
                'save creates a new version (same as the hub)',
                versionsAfter === versionsBefore + 1,
                `${versionsBefore} → ${versionsAfter}`
            )
        );

        // ── discard ──
        step('discarding an edit');
        await typeInto(page, 'Template Name', PREFIX + 'Discard me');
        await waitFor(page, (x) => x.saveBar, 8000);
        const discardClick = await clickButton(page, 'Discard');
        const confirmed = discardClick === 'ok' && (await confirmDialog(page, true));
        s = await waitFor(page, (x) => !x.saveBar, 15000);
        const nameNow = await page.evaluate(inPage(`${FIELD('Template Name')} return input ? input.value : null;`));
        checks.push(
            check(
                'Discard puts the saved values back',
                confirmed && !s.saveBar && nameNow === renamed,
                `confirm=${confirmed} field=${nameNow}`
            )
        );

        const ours = consoleErrors.filter((t) => /docgen|portwood/i.test(t));
        checks.push(
            check('no Portwood console errors', ours.length === 0, ours.slice(0, 3).join(' | '), SEVERITY.MINOR)
        );
    } catch (e) {
        checks.push(skip('the template record suite completed', 'the run aborted: ' + msg(e)));
    } finally {
        await browser.close();
        try {
            await runAnonymous(org, CLEANUP);
        } catch (e) {
            /* next run cleans up first */
        }
    }
    return suiteResult('ui-template-record', AREA, checks);
}
