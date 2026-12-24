/**
 * Demo setup — a template whose body file is not in the checkout is skipped,
 * not fatal.
 *
 *   node scripts/qa/demo-install-missing-body-check.mjs
 *
 * Issue #637. scripts/demo/setup-demo.sh ran two Word/PowerPoint builders that
 * were never committed, and scripts/demo/install/manifest.json lists 8
 * .docx/.pptx bodies that only those builders produce. Under set -e the setup
 * stopped at the builder step; run by hand, install.mjs threw on the first
 * missing body (the second manifest entry) and created 0 templates.
 *
 * Offline: no org, no network. The installer checks body files before it
 * contacts the org, so every case below either exits on that check or gets
 * past it, which is what is asserted. Fixture manifests keep this independent
 * of which Office bodies a particular checkout happens to have.
 */
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const INSTALLER = path.join(ROOT, 'scripts', 'demo', 'install', 'install.mjs');
const SETUP = path.join(ROOT, 'scripts', 'demo', 'setup-demo.sh');
const DEMO_ROOT = path.join(ROOT, 'DEMO TEMPLATES');
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'demo-install-check-'));
// An alias no org will ever have. If the installer gets as far as asking for
// it, the body-file check has already passed.
const NO_ORG = '__demo_install_check_no_such_org__';

let pass = 0;
let fail = 0;
function check(label, ok, detail = '') {
    if (ok) {
        pass++;
        console.log(`  PASS  ${label}`);
    } else {
        fail++;
        console.log(`  FAIL  ${label}${detail ? `\n        ${detail}` : ''}`);
    }
}

function writeManifest(name, templates) {
    const file = path.join(TMP, `${name}.json`);
    fs.writeFileSync(file, JSON.stringify({ namespace: '', templates }));
    return file;
}

function runInstaller(manifestFile) {
    const r = spawnSync(process.execPath, [INSTALLER, NO_ORG, `--manifest=${manifestFile}`], {
        encoding: 'utf8',
        timeout: 60000,
        env: { ...process.env, DOCGEN_DEMO_NS: '' }
    });
    return { code: r.status, out: (r.stdout || '') + (r.stderr || '') };
}

const PRESENT = { key: 'here', name: 'Here', type: 'HTML', file: 'html/financial/account-statement.html' };
const GONE_DOCX = { key: 'gone-docx', name: 'Gone', type: 'Word', file: 'docx/out/__demo-check-missing__.docx' };
const GONE_PPTX = {
    key: 'gone-pptx',
    name: 'Gone too',
    type: 'PowerPoint',
    file: 'pptx/out/__demo-check-missing__.pptx'
};

try {
    console.log('Manifest: every HTML body ships with the repo');
    const manifest = JSON.parse(fs.readFileSync(path.join(ROOT, 'scripts/demo/install/manifest.json'), 'utf8'));
    const absent = manifest.templates.filter((t) => !fs.existsSync(path.join(DEMO_ROOT, t.file)));
    const absentHtml = absent.filter((t) => !/^(docx|pptx)\/out\//.test(t.file));
    check(
        'only builder output (docx/out, pptx/out) may be absent',
        absentHtml.length === 0,
        absentHtml.map((t) => `${t.key}: ${t.file}`).join(', ')
    );
    check('the fixture body exists', fs.existsSync(path.join(DEMO_ROOT, PRESENT.file)));

    console.log('Installer: nothing requested is available');
    let r = runInstaller(writeManifest('all-missing', [GONE_DOCX, GONE_PPTX]));
    check('exits 1', r.code === 1, `exit ${r.code}`);
    check(
        'lists both skipped templates',
        /Skipping 2 template\(s\)/.test(r.out) && /gone-docx/.test(r.out) && /gone-pptx/.test(r.out),
        r.out
    );
    check('says why, instead of a curl error', /none of the requested templates has a body file/.test(r.out), r.out);
    check('never reaches the upload', !/uploading|curl/.test(r.out), r.out);

    console.log('Installer: some requested templates are available');
    r = runInstaller(writeManifest('mixed', [GONE_DOCX, PRESENT]));
    check(
        'lists only the missing one as skipped',
        /Skipping 1 template\(s\)/.test(r.out) && /gone-docx/.test(r.out) && !/\bhere \(/.test(r.out),
        r.out
    );
    check('carries on to the org with the rest', !/none of the requested templates/.test(r.out), r.out);

    console.log('Installer: every requested template is available');
    r = runInstaller(writeManifest('all-present', [PRESENT]));
    check('skips nothing', !/Skipping/.test(r.out), r.out);

    console.log('setup-demo.sh: builder step under set -euo pipefail');
    const lines = fs.readFileSync(SETUP, 'utf8').split(/\r?\n/);
    const start = lines.findIndex((l) => l.startsWith('say "Building Word'));
    const end = lines.findIndex((l, i) => i > start && l === 'done');
    check('builder step found', start > 0 && end > start);
    const step = path.join(TMP, 'step.sh');
    fs.writeFileSync(step, lines.slice(start, end + 1).join('\n') + '\n');
    const harness = (extra) =>
        `set -euo pipefail; say() { echo "==> $1"; }; ${extra} ROOT="$2"; DEMO="$ROOT/DEMO TEMPLATES"; source "$1"; echo REACHED_INSTALLER`;
    const runStep = (fakeRoot, extra = '') =>
        spawnSync('bash', ['-c', harness(extra), '_', step.replace(/\\/g, '/'), fakeRoot.replace(/\\/g, '/')], {
            encoding: 'utf8',
            timeout: 30000
        });

    const bare = path.join(TMP, 'bare');
    fs.mkdirSync(path.join(bare, 'DEMO TEMPLATES'), { recursive: true });
    let s = runStep(bare);
    if (s.error) {
        console.log(`  SKIP  bash not available (${s.error.code}); builder-step checks not run`);
    } else {
        check(
            'builders missing: setup carries on to the installer',
            s.status === 0 && /REACHED_INSTALLER/.test(s.stdout),
            s.stdout + s.stderr
        );
        check(
            'builders missing: says each one is not in the checkout',
            (s.stdout.match(/is not in this checkout/g) || []).length === 2,
            s.stdout
        );

        const full = path.join(TMP, 'full');
        for (const b of ['docx/build_docx.py', 'pptx/build_pptx.py']) {
            fs.mkdirSync(path.dirname(path.join(full, 'DEMO TEMPLATES', b)), { recursive: true });
            fs.writeFileSync(path.join(full, 'DEMO TEMPLATES', b), '');
        }
        s = runStep(full, 'python3() { echo "ran ${1##*/}" >&2; };');
        check(
            'builders present: both run',
            /ran build_docx\.py/.test(s.stderr) && /ran build_pptx\.py/.test(s.stderr),
            s.stderr
        );
        check(
            'builders present: setup carries on to the installer',
            s.status === 0 && /REACHED_INSTALLER/.test(s.stdout),
            s.stdout + s.stderr
        );
    }
} finally {
    fs.rmSync(TMP, { recursive: true, force: true });
}

console.log(`\nPASS: ${pass}  FAIL: ${fail}`);
process.exit(fail ? 1 : 0);
