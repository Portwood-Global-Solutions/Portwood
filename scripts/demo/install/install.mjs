#!/usr/bin/env node
// ============================================================================
// Portwood DocGen DEMO — Template installer
//   1. Reads install/manifest.json, skipping entries whose body file is not
//      in this checkout (the uncommitted Word/PowerPoint builds, #637)
//   2. Uploads each template body file as a ContentVersion (REST)
//   3. Creates namespaced DocGen_Template__c + active DocGen_Template_Version__c
//      (DML insert — works in a subscriber org; no global save method needed)
//
// Usage: node scripts/demo/install/install.mjs <orgAlias> [--only=key1,key2]
//
// This tooling lives under scripts/demo/ (internal), while the template BODIES
// it uploads live under "DEMO TEMPLATES/" (the shareable example library). The
// manifest's `file` paths are relative to that library — "html/financial/...",
// "docx/out/..." — so the two roots are resolved separately below.
// ============================================================================
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';

const run = promisify(execFile);
const HERE = path.dirname(fileURLToPath(import.meta.url)); // scripts/demo/install
const REPO_ROOT = path.resolve(HERE, '..', '..', '..');
// Template bodies, NOT the tooling. Kept apart on purpose: the library is
// published, this installer is not.
const DEMO_ROOT = path.join(REPO_ROOT, 'DEMO TEMPLATES');
const ORG = process.argv[2] && !process.argv[2].startsWith('--') ? process.argv[2] : null;
const onlyArg = process.argv.find((a) => a.startsWith('--only='));
const ONLY = onlyArg ? onlyArg.split('=')[1].split(',') : null;
// A second manifest can drive the same installer against the same body library.
// The SDocs-replacement demo (scripts/demo/sdocs/) ships its own so it can be
// installed on its own, without dragging in the 31-template catalog — and
// without forking this file. Relative paths resolve from the repo root.
const manifestArg = process.argv.find((a) => a.startsWith('--manifest='));
const MANIFEST = manifestArg
    ? path.resolve(REPO_ROOT, manifestArg.split('=').slice(1).join('='))
    : path.join(HERE, 'manifest.json');

const MIME = {
    '.html': 'text/html',
    '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    '.pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    '.xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
};

async function orgInfo(alias) {
    const { stdout } = await run('sf', ['org', 'display', '--target-org', alias, '--json'], { maxBuffer: 1e8 });
    const r = JSON.parse(stdout).result;
    // sf 2.9x REDACTS accessToken in `org display` — the field comes back as the
    // literal "[REDACTED] Use 'sf org auth show-access-token' to view", which then
    // goes out as the bearer token and every upload fails with a 401
    // INVALID_AUTH_HEADER that reads like an expired org rather than a CLI change.
    // The dedicated command is now the only way to get it.
    if (!r.accessToken || /REDACTED|show-access-token/.test(r.accessToken)) {
        const { stdout: tok } = await run('sf', ['org', 'auth', 'show-access-token', '--target-org', alias, '--json'], {
            maxBuffer: 1e8
        });
        r.accessToken = JSON.parse(tok).result.accessToken;
    }
    // namespace is null in a --no-namespace scratch org, where the objects are
    // source-deployed under bare API names. See the note on `ns` in main().
    return { token: r.accessToken, url: r.instanceUrl, namespace: r.namespace || '' };
}

async function uploadCv(org, filePath, title) {
    const ext = path.extname(filePath).toLowerCase();
    const meta = JSON.stringify({ Title: title, PathOnClient: path.basename(filePath) });
    const { stdout } = await run(
        'curl',
        [
            '-sS',
            '--fail-with-body',
            `${org.url}/services/data/v60.0/sobjects/ContentVersion`,
            '-H',
            `Authorization: Bearer ${org.token}`,
            '-F',
            `entity_content=${meta};type=application/json`,
            '-F',
            `VersionData=@${filePath};type=${MIME[ext] || 'application/octet-stream'}`
        ],
        { maxBuffer: 1e8 }
    );
    const id = JSON.parse(stdout).id;
    if (!id) throw new Error('No CV id returned: ' + stdout.slice(0, 300));
    return id;
}

function apexLiteral(s) {
    // Embed a JSON string inside an Apex single-quoted string literal.
    return s.replace(/\\/g, '\\\\').replace(/'/g, "\\'");
}

/**
 * Asks the ORG which prefix its DocGen_Template__c actually carries.
 *
 * `sf org display` reports the org's OWN namespace, which is the wrong question.
 * A subscriber org with the managed package INSTALLED has no namespace of its own,
 * so that field comes back empty and the installer generated bare
 * `DocGen_Template__c` references — which compile-fail with "Invalid type" against
 * an org where the object is really `portwoodglobal__DocGen_Template__c`.
 *
 * The two cases are genuinely different orgs, and neither is inferable from org
 * metadata: a --no-namespace scratch org (source-deployed, bare names) and a real
 * install (namespaced). So probe for the object instead of predicting it.
 */
async function detectNamespace(org) {
    for (const ns of ['portwoodglobal__', '']) {
        const { stdout } = await run('curl', [
            '-sS',
            '-o',
            '/dev/null',
            '-w',
            '%{http_code}',
            `${org.url}/services/data/v60.0/sobjects/${ns}DocGen_Template__c/describe`,
            '-H',
            `Authorization: Bearer ${org.token}`
        ]);
        if (stdout.trim() === '200') {
            return ns;
        }
    }
    return null;
}

async function main() {
    // No default org. The old default was one specific sandbox, so running this
    // with no argument silently targeted somebody else's org.
    if (!ORG) {
        console.error(
            'usage: node scripts/demo/install/install.mjs <orgAlias> [--only=key1,key2] [--manifest=path/to/manifest.json]'
        );
        process.exit(1);
    }
    const manifest = JSON.parse(await fs.readFile(MANIFEST, 'utf8'));
    let templates = manifest.templates;
    if (ONLY) templates = templates.filter((t) => ONLY.includes(t.key));

    // SKIP TEMPLATES WHOSE BODY IS NOT IN THIS CHECKOUT (#637).
    //
    // The 8 Word/PowerPoint entries point at docx/out/ and pptx/out/, which are
    // only produced by builders that were never committed: the published
    // library is HTML only. One missing file used to throw out of uploadCv on
    // the second manifest entry, so a full install created 0 templates and
    // left the bodies already uploaded behind in the org. Check every path
    // before contacting the org at all. A maintainer who does have the
    // builders still gets the whole catalog. Covered offline by
    // scripts/qa/demo-install-missing-body-check.mjs.
    const missing = [];
    const present = [];
    for (const t of templates) {
        try {
            await fs.access(path.join(DEMO_ROOT, t.file));
            present.push(t);
        } catch {
            missing.push(t);
        }
    }
    if (missing.length) {
        console.log(`Skipping ${missing.length} template(s) whose body file is not in this checkout:`);
        missing.forEach((t) => console.log(`   ${t.key} (${t.file})`));
        if (!present.length) {
            console.error(
                `\nERROR: none of the requested templates has a body file in this checkout. ` +
                    `The Word and PowerPoint examples need the docx/pptx builders, which are not ` +
                    `in the repo; the HTML examples under "DEMO TEMPLATES/html/" install as they are.`
            );
            process.exit(1);
        }
    }
    templates = present;

    const org = await orgInfo(ORG);
    // DETECTED, not read from the manifest. The manifest hardcodes
    // "portwoodglobal__" because it was written for a sandbox with the managed
    // package installed. Pointed at a --no-namespace scratch org — where the
    // objects are source-deployed under BARE names — every generated Apex
    // statement then references portwoodglobal__DocGen_Template__c, which does
    // not exist there. The installer reported "Creating template records ..." and
    // created ZERO, with the per-template errors scrolling past in a log nobody
    // reads. The org itself is the authority on its own namespace.
    let ns;
    if (process.env.DOCGEN_DEMO_NS !== undefined) {
        ns = process.env.DOCGEN_DEMO_NS;
    } else {
        ns = await detectNamespace(org);
        if (ns === null) {
            console.error(
                `\nERROR: ${ORG} has no DocGen_Template__c under either "portwoodglobal__" or the ` +
                    `default namespace. Portwood is not installed (or not deployed) in this org. ` +
                    `Install the package or deploy force-app first, then re-run.`
            );
            process.exit(1);
        }
    }
    console.log(`Installing ${templates.length} template(s) into ${ORG} (ns=${ns || '<none>'})`);

    // Upload bodies, collect specs with cvId
    const specs = [];
    for (const t of templates) {
        const fp = path.join(DEMO_ROOT, t.file);
        process.stdout.write(`  uploading ${t.key} (${path.basename(t.file)}) ... `);
        const cvId = await uploadCv(org, fp, `DEMO ${t.name} body`);
        console.log(cvId);
        specs.push({
            key: t.key,
            name: t.name,
            type: t.type,
            output: t.output || (t.type === 'HTML' ? 'PDF' : 'Native'),
            baseObject: t.baseObject,
            category: t.category || 'DocGen Demo',
            titleFormat: t.titleFormat || t.name + ' - {Name}',
            description: t.description || '',
            pageSize: t.pageSize || 'Letter',
            orientation: t.orientation || 'Portrait',
            headerHtml: t.headerHtml || '',
            footerHtml: t.footerHtml || '',
            customMargins: t.customMargins || '',
            testRecordSoql: t.testRecordSoql || '',
            queryConfig: typeof t.queryConfig === 'string' ? t.queryConfig : JSON.stringify(t.queryConfig || ''),
            cvId
        });
    }

    // Anonymous Apex has a 20,000-char limit, so create templates in small batches.
    const BATCH = 4;
    let totalCreated = 0;
    console.log('Creating template records via Apex (batched) ...');
    for (let i = 0; i < specs.length; i += BATCH) {
        const chunk = specs.slice(i, i + BATCH);
        const specsB64 = Buffer.from(JSON.stringify(chunk), 'utf8').toString('base64');
        const apex = buildApex(ns, specsB64);
        const tmp = path.join(os.tmpdir(), `docgen-demo-install-${Date.now()}-${i}.apex`);
        await fs.writeFile(tmp, apex);
        const { stdout } = await run('sf', ['apex', 'run', '--target-org', ORG, '-f', tmp], { maxBuffer: 1e8 });
        // USER_DEBUG required. Without it the CLI's echo of the Apex SOURCE — which
        // contains the literal System.debug('DEMO-INSTALL CREATED ...') — is counted
        // as a result, and the installer reports "Created 39/31".
        stdout
            .split('\n')
            .filter((l) => /USER_DEBUG/.test(l) && /DEMO-INSTALL (CREATED|ERROR)/.test(l))
            .forEach((l) => {
                const m = l.replace(/.*USER_DEBUG\|\[\d+\]\|DEBUG\|/, '');
                if (/CREATED/.test(m)) totalCreated++;
                console.log('   ' + m);
            });
        await fs.unlink(tmp).catch(() => {});
    }
    const skippedNote = missing.length ? ` ${missing.length} skipped (body file not in this checkout).` : '';
    console.log(`Done. Created ${totalCreated}/${specs.length} templates.${skippedNote}`);
    // Exit non-zero when nothing landed. "Done. Created 0/31." followed by exit 0
    // is how a demo org came out with a full data set and no templates at all,
    // and the calling script cheerfully printed "ready to demo".
    if (totalCreated === 0 && specs.length > 0) {
        console.error(
            `\nERROR: no templates were created. The most likely cause is a namespace ` +
                `mismatch — this org reports namespace "${org.namespace || '<none>'}", so the ` +
                `generated Apex used prefix "${ns || '<none>'}". Override with DOCGEN_DEMO_NS.`
        );
        process.exit(1);
    }
}

function buildApex(ns, specsB64) {
    return `// AUTO-GENERATED by install.mjs — do not edit.
String specsJson = EncodingUtil.base64Decode('${specsB64}').toString();
List<Object> specs = (List<Object>) JSON.deserializeUntyped(specsJson);
Integer created = 0, skipped = 0;
for (Object o : specs) {
  try {
    Map<String, Object> s = (Map<String, Object>) o;
    String key = (String) s.get('key');
    String name = (String) s.get('name');
    System.debug('DEMO-INSTALL ROW ' + key + ' type=[' + s.get('type') + '] output=[' + s.get('output') + '] size=[' + s.get('pageSize') + '] orient=[' + s.get('orientation') + ']');
    Id testId = null;
    String soql = (String) s.get('testRecordSoql');
    if (soql != null && soql.trim() != '') {
        try {
            List<SObject> recs = Database.query(soql);
            if (!recs.isEmpty()) testId = recs[0].Id;
        } catch (Exception e) {
            System.debug('DEMO-INSTALL WARN ' + key + ' test-record query failed: ' + e.getMessage());
        }
    }
    // Replace existing demo template with same name (idempotent re-install)
    List<${ns}DocGen_Template__c> existing = [SELECT Id FROM ${ns}DocGen_Template__c WHERE Name = :name];
    if (!existing.isEmpty()) {
        List<${ns}DocGen_Template_Version__c> oldVers = [SELECT Id, ${ns}Content_Version_Id__c FROM ${ns}DocGen_Template_Version__c WHERE ${ns}Template__c IN :existing];
        Set<Id> oldCvIds = new Set<Id>();
        for (${ns}DocGen_Template_Version__c v : oldVers) { if (v.${ns}Content_Version_Id__c != null) oldCvIds.add((Id) v.${ns}Content_Version_Id__c); }
        if (!oldCvIds.isEmpty()) {
            Set<Id> oldDocIds = new Set<Id>();
            for (ContentVersion cv : [SELECT ContentDocumentId FROM ContentVersion WHERE Id IN :oldCvIds]) oldDocIds.add(cv.ContentDocumentId);
            if (!oldDocIds.isEmpty()) { try { delete [SELECT Id FROM ContentDocument WHERE Id IN :oldDocIds]; } catch (Exception ig) {} }
        }
        if (!oldVers.isEmpty()) delete oldVers;
        delete existing;
    }
    ${ns}DocGen_Template__c tpl = new ${ns}DocGen_Template__c(
        Name = name,
        ${ns}Type__c = (String) s.get('type'),
        ${ns}Output_Format__c = (String) s.get('output'),
        ${ns}Base_Object_API__c = (String) s.get('baseObject'),
        ${ns}Query_Config__c = (String) s.get('queryConfig'),
        ${ns}Document_Title_Format__c = (String) s.get('titleFormat'),
        ${ns}Description__c = (String) s.get('description'),
        ${ns}Category__c = (String) s.get('category'),
        ${ns}Page_Size__c = (String) s.get('pageSize'),
        ${ns}Page_Orientation__c = (String) s.get('orientation'),
        ${ns}Is_Active__c = true
    );
    if (testId != null) tpl.${ns}Test_Record_Id__c = String.valueOf(testId);
    String hh = (String) s.get('headerHtml');
    String fh = (String) s.get('footerHtml');
    if (hh != null && hh != '') tpl.${ns}Header_Html__c = hh;
    if (fh != null && fh != '') tpl.${ns}Footer_Html__c = fh;
    String cm = (String) s.get('customMargins');
    if (cm != null && cm != '') tpl.${ns}Custom_Margins__c = cm;
    insert tpl;

    ${ns}DocGen_Template_Version__c ver = new ${ns}DocGen_Template_Version__c(
        ${ns}Template__c = tpl.Id,
        ${ns}Is_Active__c = true,
        ${ns}Content_Version_Id__c = (String) s.get('cvId'),
        ${ns}Query_Config__c = (String) s.get('queryConfig'),
        ${ns}Output_Format__c = (String) s.get('output'),
        ${ns}Base_Object_API__c = (String) s.get('baseObject'),
        ${ns}Document_Title_Format__c = (String) s.get('titleFormat'),
        ${ns}Description__c = (String) s.get('description'),
        ${ns}Category__c = (String) s.get('category'),
        ${ns}Page_Size__c = (String) s.get('pageSize'),
        ${ns}Page_Orientation__c = (String) s.get('orientation')
    );
    if (hh != null && hh != '') ver.${ns}Header_Html__c = hh;
    if (fh != null && fh != '') ver.${ns}Footer_Html__c = fh;
    if (cm != null && cm != '') ver.${ns}Custom_Margins__c = cm;
    // ALWAYS set the version type, INCLUDING HTML.
    //
    // This previously said "restricted picklist (Word / PowerPoint only); leave
    // blank for HTML" and skipped it. Both halves were wrong. The picklist does
    // have an HTML value, and — the part that actually bit — Word is marked
    // default=true on the field, so leaving it blank does not leave it blank:
    // the platform stamps Word.
    //
    // DocGenController then does template.Type__c = version.Type__c, so every
    // HTML template in the demo org was typed as Word. It still GENERATED
    // correctly (generation reads the template's own type), which is why this
    // survived a check that only looked at output — but the editor reads the
    // VERSION type, tried to open an HTML body as a DOCX archive, and showed
    // nothing. Every HTML demo template opened blank.
    String tp = (String) s.get('type');
    if (tp != null && tp != '') ver.${ns}Type__c = tp;
    insert ver;

    // THE DESIGNER READS A DIFFERENT FILE.
    //
    // Generation resolves the body through the version's Content_Version_Id__c,
    // which is what the upload above sets — so these templates render perfectly.
    // The visual Designer does not use that at all: getHtmlTemplateBody looks up
    // a ContentVersion whose TITLE starts 'docgen_html_body_<templateId>', which
    // is what saveHtmlTemplateBody writes when a person saves in the UI.
    //
    // The installer's own title ("DEMO <name> body") matches nothing, so every
    // HTML demo template opened to an empty canvas reading "Start typing your
    // document here" — with a correct toolbar, a bound test record, and a body
    // that was demonstrably fine, because it produced a 70KB PDF on demand.
    //
    // The title cannot be set at upload time: it needs the template Id, and the
    // template does not exist until after the body has been uploaded. So a
    // second ContentVersion is written here, carrying the same bytes under the
    // name the Designer looks for.
    // Canvas is HTML-backed — DocGenService.isHtmlBacked treats the two the same,
    // and the Canvas designer reads the body through the SAME
    // 'docgen_html_body_<templateId>' lookup. Without Canvas here, an installed
    // canvas template generates a correct PDF and then opens onto a blank artboard,
    // which is the exact failure this block was written to fix for HTML.
    String bodyType = (String) s.get('type');
    if (bodyType == 'HTML' || bodyType == 'Canvas') {
        ContentVersion src = [SELECT VersionData FROM ContentVersion WHERE Id = :(Id) s.get('cvId') LIMIT 1];
        insert new ContentVersion(
            Title = 'docgen_html_body_' + tpl.Id + '_' + Datetime.now().getTime(),
            PathOnClient = 'body.html',
            VersionData = src.VersionData,
            FirstPublishLocationId = tpl.Id
        );
    }
    created++;
    System.debug('DEMO-INSTALL CREATED ' + key + ' -> tpl=' + tpl.Id + ' ver=' + ver.Id + ' test=' + testId);
  } catch (Exception e) {
    skipped++;
    System.debug('DEMO-INSTALL ERROR ' + e.getMessage());
  }
}
System.debug('DEMO-INSTALL DONE created=' + created + ' skipped=' + skipped);
`;
}

main().catch((e) => {
    console.error(e);
    process.exit(1);
});
