/**
 * async-save — does Save & Download hand each caller the PDF ITS job saved?
 *
 * WHY THIS SUITE EXISTS (#664)
 * ----------------------------
 * Save & Download (docGenRunner) and Download Sample (docGenAdmin) queue
 * DocGenPdfSaveQueueable through DocGenController.generatePdfAsync, then poll
 * getPdfSampleGenerationStatus for the saved file. That lookup used to return
 * "the newest PDF on the record", so two generations on one record at once (two
 * tabs, two users, a Flow) both downloaded whichever finished last. Both files
 * were saved correctly, so nothing looked wrong: silent wrong output.
 *
 * The scripts/e2e-*.apex set cannot cover this. The behaviour only exists AFTER
 * two queueables have finished, and one anonymous Apex transaction cannot wait
 * for its own async work. So this suite runs in three transactions with the
 * waiting done here, in Node:
 *
 *   PA   fixtures + two generatePdfAsync calls back to back on ONE record
 *   PAW  poll AsyncApexJob until both jobs finish (looped from Node)
 *   PAC  ask getPdfSampleGenerationStatus for each job, exactly as each
 *        browser tab would, and print what it resolved to
 *   PAX  cleanup, always
 *
 * Every phase ends with `PHASE_DONE=<id>`: no sentinel means the transaction
 * died (a LimitException prints nothing), which is reported as a failure.
 */
import { runAnonymous, debugMap } from '../lib/sf.mjs';
import { check, suiteResult, suiteSkipped, SEVERITY } from '../lib/report.mjs';

const B = SEVERITY.BLOCKER;
const MI = SEVERITY.MINOR;

/** How long to wait for the two queueables. Small PDFs finish in seconds. */
const JOB_DEADLINE_MS = 180000;
const POLL_EVERY_MS = 5000;

/** Run one phase; never throws. A missing sentinel comes back as ok:false. */
async function phase(org, id, src) {
    let log = '';
    let cliErr = '';
    try {
        log = await runAnonymous(org, src, { timeout: 300000 });
    } catch (e) {
        cliErr = String(e.stderr || e.message || '').slice(0, 300);
    }
    const map = debugMap(log);
    if (map.PHASE_DONE === id) return { ok: true, map, error: '' };
    const m =
        /System\.[A-Za-z]+Exception[^\n]*/.exec(log) || /Compile error[^\n]*/i.exec(log) || /error:[^\n]*/i.exec(log);
    return { ok: false, map, error: m ? m[0].trim().slice(0, 260) : cliErr || 'no PHASE_DONE sentinel' };
}

export async function run({ org }) {
    // One token per run: every record is findable for cleanup, and two
    // concurrent runs cannot see each other's files.
    const PFX = `QAAS${Date.now().toString().slice(-9)}`;
    const SERVICE = `${PFX}-service`;
    const DISPATCH = `${PFX}-dispatch`;
    const checks = [];
    let setupOk = false;

    try {
        /* PA — two templates that differ only in title, one record, two jobs
         * enqueued back to back: what two browser tabs do. */
        const pa = await phase(
            org,
            'PA',
            `
String PFX = '${PFX}';
Account acct = new Account(Name = PFX + ' Async');
insert acct;

Map<String, Id> tmplByTitle = new Map<String, Id>();
for (String title : new List<String>{ '${SERVICE}', '${DISPATCH}' }) {
    DocGen_Template__c t = new DocGen_Template__c(
        Name = PFX + ' ' + title, Base_Object_API__c = 'Account', Type__c = 'HTML',
        Output_Format__c = 'PDF', Query_Config__c = 'Name', Document_Title_Format__c = title);
    insert t;
    ContentVersion body = new ContentVersion(
        Title = PFX + ' body ' + title, PathOnClient = 'b.html', FirstPublishLocationId = t.Id,
        VersionData = Blob.valueOf('<html><body><h1>' + title + '</h1><p>{Name}</p></body></html>'));
    insert body;
    insert new DocGen_Template_Version__c(Template__c = t.Id, Content_Version_Id__c = body.Id, Is_Active__c = true);
    tmplByTitle.put(title, t.Id);
}

Id jobService = DocGenController.generatePdfAsync(tmplByTitle.get('${SERVICE}'), acct.Id);
Id jobDispatch = DocGenController.generatePdfAsync(tmplByTitle.get('${DISPATCH}'), acct.Id);
System.debug('AS_ACCT=' + acct.Id);
System.debug('AS_JOB_SERVICE=' + jobService);
System.debug('AS_JOB_DISPATCH=' + jobDispatch);
System.debug('PHASE_DONE=PA');
`
        );
        if (!pa.ok) {
            return suiteSkipped('async-save', 'Async Save & Download', `fixture setup failed: ${pa.error}`);
        }
        setupOk = true;
        const ACCT = pa.map.AS_ACCT;
        const JOB_S = pa.map.AS_JOB_SERVICE;
        const JOB_D = pa.map.AS_JOB_DISPATCH;

        /* PAW — wait for both queueables. Polled in Apex, not `sf data query`,
         * so the suite behaves the same in a namespaced org. */
        let wait = { ok: false, map: {}, error: 'not polled' };
        const deadline = Date.now() + JOB_DEADLINE_MS;
        while (Date.now() < deadline) {
            wait = await phase(
                org,
                'PAW',
                `
Integer done = 0;
String states = '';
for (AsyncApexJob j : [SELECT Id, Status FROM AsyncApexJob WHERE Id IN ('${JOB_S}', '${JOB_D}')]) {
    states += j.Status + ' ';
    if (j.Status == 'Completed' || j.Status == 'Failed' || j.Status == 'Aborted') { done++; }
}
System.debug('AS_DONE=' + done);
System.debug('AS_STATES=' + states.trim());
System.debug('PHASE_DONE=PAW');
`
            );
            if (!wait.ok || wait.map.AS_DONE === '2') break;
            await new Promise((r) => setTimeout(r, POLL_EVERY_MS));
        }
        const bothDone = wait.ok && wait.map.AS_DONE === '2' && !/Failed|Aborted/.test(wait.map.AS_STATES || '');
        checks.push(
            check(
                'Async Save & Download: both queued jobs complete',
                bothDone,
                wait.ok
                    ? `job states: ${wait.map.AS_STATES || 'none found'}`
                    : `could not read the jobs: ${wait.error}`,
                B
            )
        );
        if (!bothDone) {
            return suiteResult('async-save', 'Async Save & Download', checks);
        }

        /* PAC — resolve each job the way the runner does, then compare. */
        const pac = await phase(
            org,
            'PAC',
            `
Id acctId = '${ACCT}';
Map<String, Object> s = DocGenController.getPdfSampleGenerationStatus('${JOB_S}', acctId, null);
Map<String, Object> d = DocGenController.getPdfSampleGenerationStatus('${JOB_D}', acctId, null);
System.debug('AS_S_TITLE=' + s.get('title'));
System.debug('AS_S_CV=' + s.get('contentVersionId'));
System.debug('AS_D_TITLE=' + d.get('title'));
System.debug('AS_D_CV=' + d.get('contentVersionId'));
System.debug('AS_FILES=' + [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :acctId]);
for (ContentVersion cv : [SELECT Title, ReasonForChange FROM ContentVersion WHERE FirstPublishLocationId = :acctId]) {
    System.debug((cv.Title == '${SERVICE}' ? 'AS_S_REASON=' : 'AS_D_REASON=') + cv.ReasonForChange);
}
System.debug('PHASE_DONE=PAC');
`
        );
        if (!pac.ok) {
            checks.push(check('Async Save & Download: status lookup runs', false, `phase died: ${pac.error}`, B));
            return suiteResult('async-save', 'Async Save & Download', checks);
        }
        const m = pac.map;
        checks.push(
            check(
                'Each Save & Download gets the PDF its own job saved (#664)',
                m.AS_S_TITLE === SERVICE && m.AS_D_TITLE === DISPATCH,
                `service job → "${m.AS_S_TITLE}" (expected "${SERVICE}"), dispatch job → "${m.AS_D_TITLE}" (expected "${DISPATCH}")`,
                B
            )
        );
        checks.push(
            check(
                'Two jobs never resolve to the same saved version',
                Boolean(m.AS_S_CV) && m.AS_S_CV !== 'null' && m.AS_S_CV !== m.AS_D_CV,
                `service cv=${m.AS_S_CV}, dispatch cv=${m.AS_D_CV}`,
                B
            )
        );
        checks.push(
            check(
                'Both generated documents are saved to the record',
                m.AS_FILES === '2',
                `${m.AS_FILES} files linked to the record, expected 2`,
                B
            )
        );
        // The link the lookup matches on. Printed as 18 characters on both
        // sides: a 15/18 mismatch here is the bug that made the first draft of
        // the fix find nothing at all.
        checks.push(
            check(
                'Each saved version is labelled with its own job',
                String(m.AS_S_REASON || '').includes(JOB_S) && String(m.AS_D_REASON || '').includes(JOB_D),
                `service: "${m.AS_S_REASON}", dispatch: "${m.AS_D_REASON}"`,
                MI
            )
        );
    } catch (e) {
        checks.push(
            check(
                'async-save suite ran to completion',
                false,
                `unexpected harness error: ${String(e.message).slice(0, 240)}`,
                B
            )
        );
    } finally {
        /* PAX — cleanup, always. Files first: deleting a template or an
         * Account only removes the link, not the ContentDocument. */
        if (setupOk) {
            const pax = await phase(
                org,
                'PAX',
                `
String lk = '${PFX}%';
Set<Id> cdIds = new Set<Id>();
for (ContentVersion cv : [SELECT ContentDocumentId FROM ContentVersion WHERE Title LIKE :lk]) { cdIds.add(cv.ContentDocumentId); }
if (!cdIds.isEmpty()) { delete [SELECT Id FROM ContentDocument WHERE Id IN :cdIds]; }
delete [SELECT Id FROM DocGen_Template__c WHERE Name LIKE :lk];
delete [SELECT Id FROM Account WHERE Name LIKE :lk];
System.debug('AS_CLEANED=' + cdIds.size());
System.debug('PHASE_DONE=PAX');
`
            );
            checks.push(
                check(
                    'Suite fixtures cleaned up',
                    pax.ok,
                    pax.ok
                        ? `removed ${pax.map.AS_CLEANED} files plus the suite's templates and Account`
                        : `cleanup died: ${pax.error}. Records prefixed ${PFX} are still in the org.`,
                    MI
                )
            );
        }
    }

    return suiteResult('async-save', 'Async Save & Download', checks);
}
