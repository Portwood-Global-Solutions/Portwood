// DocGen E2E Test 05b — Post-generation field updates (#705)
// Run: sf apex run --target-org <org> -f scripts/e2e-05b-post-generation.apex
// Depends on: e2e-02 (Account 'E2E Test Corp', Template 'E2E Test Template')
// Expected: PASS: N  FAIL: 0
// Split from e2e-05: each generateDocument costs ~10 SOQL, and e2e-05 already
// sits close to the 100-SOQL anonymous-transaction limit.

Integer pass = 0;
Integer fail = 0;

Id acctId;
Id tmplId;
List<Account> accts = [SELECT Id FROM Account WHERE Name = 'E2E Test Corp' LIMIT 1];
List<DocGen_Template__c> tmpls = [
    SELECT Id, Post_Generation_Updates__c
    FROM DocGen_Template__c
    WHERE Name = 'E2E Test Template'
    LIMIT 1
];
if (accts.isEmpty() || tmpls.isEmpty()) {
    System.debug('E2E-05B POST-GENERATION — PASS: 0  FAIL: 1  ABORTED (run e2e-02 first)');
    return;
}
acctId = accts[0].Id;
DocGen_Template__c pgT = tmpls[0];
tmplId = pgT.Id;
String pgPrior = pgT.Post_Generation_Updates__c;
String stamp = 'E2E705-' + Datetime.now().getTime();

// ===== Save-time validation names the bad field =====
try {
    DocGenPostGenerationUpdates.validateConfig('Account', '[{"field":"No_Such_Field__c","value":"x"}]');
    fail++;
    System.debug('POST-GEN SAVE VALIDATION: FAIL — bad field accepted');
} catch (DocGenException e) {
    if (e.getMessage().contains('No_Such_Field__c')) {
        pass++;
        System.debug('POST-GEN SAVE VALIDATION: PASS');
    } else {
        fail++;
        System.debug('POST-GEN SAVE VALIDATION: FAIL — ' + e.getMessage());
    }
}

try {
    pgT.Post_Generation_Updates__c = '[{"field":"Description","value":"' + stamp + '"}]';
    update pgT;
    Contact pgC = [SELECT Id FROM Contact WHERE AccountId = :acctId LIMIT 1];

    // ===== Bulk: a mixed chunk updates only the record that generated =====
    // The E2E account renders; a Contact fails on this Account template
    // ("Record data not found"), so it must be left untouched.
    DocGen_Job__c pgJ = new DocGen_Job__c(Template__c = tmplId, Status__c = 'Processing');
    insert pgJ;
    DocGenBatch pgB = new DocGenBatch(pgJ.Id);
    pgB.execute(null, new List<SObject>{ new Account(Id = acctId), pgC });
    String accD = [SELECT Description FROM Account WHERE Id = :acctId].Description;
    String conD = [SELECT Description FROM Contact WHERE Id = :pgC.Id].Description;
    if (pgB.successCount == 1 && pgB.failCount == 1 && accD == stamp && conD != stamp) {
        pass++;
        System.debug('POST-GEN BULK MIXED RUN: PASS');
    } else {
        fail++;
        System.debug(
            'POST-GEN BULK MIXED RUN: FAIL — ok=' + pgB.successCount + ' fail=' + pgB.failCount + ' acc=' + accD
        );
    }

    // ===== Bulk: the per-job switch turns the updates off =====
    pgT.Post_Generation_Updates__c = '[{"field":"Description","value":"' + stamp + '-off"}]';
    update pgT;
    DocGen_Job__c offJ = new DocGen_Job__c(
        Template__c = tmplId,
        Status__c = 'Processing',
        Skip_Post_Generation_Updates__c = true
    );
    insert offJ;
    new DocGenBatch(offJ.Id).execute(null, new List<SObject>{ new Account(Id = acctId) });
    if ([SELECT Description FROM Account WHERE Id = :acctId].Description == stamp) {
        pass++;
        System.debug('POST-GEN BULK SWITCHED OFF: PASS');
    } else {
        fail++;
        System.debug('POST-GEN BULK SWITCHED OFF: FAIL — record was updated');
    }

    // ===== Flow: Save to Record runs the updates; the switch skips them =====
    pgT.Post_Generation_Updates__c = '[{"field":"Description","value":"{!DOCUMENT_ID}"}]';
    update pgT;
    DocGenFlowAction.Request fr = new DocGenFlowAction.Request();
    fr.templateId = tmplId;
    fr.recordId = acctId;
    fr.saveToRecord = true;
    DocGenFlowAction.Response fres = DocGenFlowAction.generateDocument(new List<DocGenFlowAction.Request>{ fr })[0];
    String flowD = [SELECT Description FROM Account WHERE Id = :acctId].Description;
    if (fres.success == true && fres.errorMessage == null && flowD == String.valueOf(fres.contentDocumentId)) {
        pass++;
        System.debug('POST-GEN FLOW SAVE TO RECORD: PASS');
    } else {
        fail++;
        System.debug('POST-GEN FLOW SAVE TO RECORD: FAIL — ' + fres.errorMessage + ' desc=' + flowD);
    }

    // ===== A failed update keeps the document a success =====
    pgT.Post_Generation_Updates__c = '[{"field":"Gone_Field__c","value":"x"}]';
    update pgT;
    fr.applyPostGenerationUpdates = null;
    DocGenFlowAction.Response bad = DocGenFlowAction.generateDocument(new List<DocGenFlowAction.Request>{ fr })[0];
    if (
        bad.success == true &&
        bad.contentDocumentId != null &&
        bad.errorMessage != null &&
        bad.errorMessage.startsWith(DocGenPostGenerationUpdates.FAILURE_PREFIX)
    ) {
        pass++;
        System.debug('POST-GEN FAILED UPDATE NOT A FAILED DOC: PASS');
    } else {
        fail++;
        System.debug('POST-GEN FAILED UPDATE NOT A FAILED DOC: FAIL — ' + bad.success + ' ' + bad.errorMessage);
    }
} catch (Exception e) {
    fail++;
    System.debug('POST-GEN: FAIL — ' + e.getMessage() + ' at line ' + e.getLineNumber());
}
pgT.Post_Generation_Updates__c = pgPrior;
update pgT;

System.debug('Queries used: ' + Limits.getQueries() + ' / ' + Limits.getLimitQueries());
System.debug('========================================');
System.debug(
    'E2E-05B POST-GENERATION — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  SOME TESTS FAILED')
);
System.debug('========================================');
