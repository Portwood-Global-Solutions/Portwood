/**
 * The scripts/e2e-*.apex suite, run in order and PARSED rather than eyeballed.
 *
 * These scripts print `PASS: n  FAIL: n  ALL TESTS PASSED`. Two failure modes
 * matter and only one is obvious:
 *
 *  1. A non-zero FAIL count — the script ran and something was wrong.
 *  2. NO SUMMARY LINE AT ALL — the script hit a governor limit and died. A
 *     thrown LimitException prints nothing, so a run that emits no `PASS:` is
 *     not a pass; it is the worst kind of failure, the silent one. This is why
 *     e2e-03b exists as a separate file from e2e-03.
 *
 * Order matters: 02 creates the data 03..06b depend on, 08 tears it down.
 */
import { runAnonymousFile } from '../lib/sf.mjs';
import { check, suiteResult, SEVERITY } from '../lib/report.mjs';
import { existsSync } from 'node:fs';

/** The release-checklist sequence, in the order the checklist runs them. */
export const E2E_SEQUENCE = [
    ['e2e-01-permissions.apex', 'Permissions', SEVERITY.BLOCKER],
    ['e2e-02-template-crud.apex', 'Template CRUD', SEVERITY.BLOCKER],
    ['e2e-03-generate-pdf.apex', 'PDF generation', SEVERITY.BLOCKER],
    ['e2e-03b-page-setup.apex', 'Page setup', SEVERITY.MAJOR],
    ['e2e-03d-html-output.apex', 'HTML output', SEVERITY.MAJOR],
    ['e2e-04-generate-docx.apex', 'DOCX generation', SEVERITY.BLOCKER],
    ['e2e-05-generate-bulk.apex', 'Bulk generation', SEVERITY.MAJOR],
    ['e2e-06-signatures.apex', 'Signatures', SEVERITY.BLOCKER],
    ['e2e-06b-signature-lifecycle.apex', 'Signature lifecycle', SEVERITY.MAJOR],
    // 06c is the redemption half — 06/06b stop at "the email goes out".
    // BLOCKER, not MAJOR: this is the only script that proves a real template
    // renders to a real signed document that reaches the record.
    ['e2e-06c-signing.apex', 'Signature redemption', SEVERITY.BLOCKER],
    // 06d is the PIN gate and the decline path. e2e-06 proved a PIN is STAMPED;
    // nothing proved it is ever CHECKED, or that guessing is capped.
    ['e2e-06d-pin-and-decline.apex', 'PIN gate + decline', SEVERITY.BLOCKER],
    // 06e (#601) — signer inputs on a multi-signer request: each signer is served
    // only their own inputs, mapped fields pre-fill, answers never overwrite each
    // other, and writeback runs with more than one signer. Standalone.
    ['e2e-06e-signer-inputs.apex', 'Signer inputs', SEVERITY.BLOCKER],
    // 06g (#777) — several record PDFs combined into one signing document: only files on
    // the record, contiguous page ranges, the recorded source list and the certificate lines.
    // Standalone; rolls back.
    ['e2e-06g-combined-record-pdfs.apex', 'Combined record PDFs', SEVERITY.MAJOR],
    ['e2e-06h-flow-record-pdfs.apex', 'Flow-sent record PDFs', SEVERITY.MAJOR],
    ['e2e-07-syntax1.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-07-syntax2.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-07-syntax3.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-07-syntax4.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    // syntax5/6 were missing from this array even though CLAUDE.md's checklist
    // listed them — npm run qa silently never ran them. Fixed alongside #439.
    ['e2e-07-syntax5.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-07-syntax6.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-07-syntax7.apex', 'Merge-tag syntax', SEVERITY.BLOCKER],
    ['e2e-09-images.apex', 'Images', SEVERITY.MAJOR],
    ['e2e-10-custom-fonts.apex', 'Custom fonts', SEVERITY.BLOCKER],
    // #728: Excel renumbering through a real generation, and naming a record in a
    // bulk chunk Salesforce stopped. Standalone; rolls back.
    ['e2e-11-excel-bulk-limits.apex', 'Excel bulk limits', SEVERITY.MAJOR],
    // 11 is standalone and rolls back its own data. On a regression (#729) it
    // prints no summary line at all, which parseE2E reports as a failure.
    ['e2e-11-excel-large-sheet.apex', 'Excel large sheet', SEVERITY.MAJOR],
    // 12 is standalone and rolls back its own data (#730).
    ['e2e-12-nested-list-scout.apex', 'Nested list size check', SEVERITY.MAJOR],
    ['e2e-08-cleanup.apex', 'Cleanup', SEVERITY.MINOR]
];

export function parseE2E(log) {
    // ONLY the lines the script actually PRINTED.
    //
    // `sf apex run` echoes the Apex SOURCE back before the output, and these
    // scripts contain their own summary strings as literals — including the
    // abort line 'E2E-06B ... PASS: 0  FAIL: 1  ABORTED (run e2e-02 first)'.
    // Scanning the whole log matched that echo instead of the real result, so
    // three scripts that pass perfectly were reported as BLOCKERS claiming they
    // had aborted for missing seed data. The evidence even quoted the abort
    // message, which made it thoroughly convincing.
    const printed = String(log || '')
        .split('\n')
        .filter((l) => /USER_DEBUG/.test(l))
        .join('\n');
    const scan = printed || String(log || '');
    const m = /PASS:\s*(\d+)\s+FAIL:\s*(\d+)/i.exec(scan);
    if (!m) {
        // Pull whatever the org said went wrong — a governor limit or a compile
        // error, both of which print instead of the summary.
        const err =
            /(System\.LimitException[^\n]*)/.exec(log || '') ||
            /(Compile error[^\n]*)/i.exec(log || '') ||
            /(FATAL_ERROR[^\n]*)/.exec(log || '');
        return {
            ran: false,
            pass: 0,
            fail: 0,
            why: err ? err[1].slice(0, 220) : 'no PASS/FAIL summary line was printed'
        };
    }
    return { ran: true, pass: Number(m[1]), fail: Number(m[2]), why: '' };
}

export async function run({ org, only }) {
    const checks = [];
    for (const [file, area, severity] of E2E_SEQUENCE) {
        if (only && !file.includes(only)) continue;
        const path = `scripts/${file}`;
        if (!existsSync(path)) {
            checks.push(check(`${file} exists`, false, 'script missing from scripts/', SEVERITY.MAJOR));
            continue;
        }
        let log = '';
        try {
            log = await runAnonymousFile(org, path, { timeout: 900000 });
        } catch (e) {
            checks.push(check(`${area}: ${file}`, false, `CLI failed: ${String(e.message).slice(0, 200)}`, severity));
            continue;
        }
        const r = parseE2E(log);
        if (!r.ran) {
            checks.push(
                check(
                    `${area}: ${file}`,
                    false,
                    // Spelled out because a missing summary reads like nothing happened.
                    `NO SUMMARY PRINTED — the script did not finish. ${r.why}`,
                    severity
                )
            );
            continue;
        }
        checks.push(
            check(
                `${area}: ${file}`,
                r.fail === 0,
                r.fail === 0 ? `${r.pass} assertions` : `${r.fail} of ${r.pass + r.fail} assertions failed`,
                severity
            )
        );
    }
    return suiteResult('apex-e2e', 'Apex end-to-end', checks);
}
