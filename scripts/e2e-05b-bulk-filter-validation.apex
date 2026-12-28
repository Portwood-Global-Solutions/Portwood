// DocGen E2E Test 05b — bulk filters Salesforce cannot run fail at submit (#811)
// Run: sf apex run --target-org <org> -f scripts/e2e-05b-bulk-filter-validation.apex
// Standalone. Everything it creates rolls back, and no bulk job is started.
// Expected: PASS: N  FAIL: 0
//
// A filter on a field that does not exist used to be accepted: the Flow action
// returned success and a Job ID, then DocGenBatch.start() failed with "No such
// column" and the job stayed Queued. Submit now runs the filter once first.

Savepoint sp = Database.setSavepoint();
Integer pass = 0;
Integer fail = 0;
String bad = 'Not_A_Real_Field__c = \'x\'';

DocGen_Template__c html = new DocGen_Template__c(
    Name = 'E2E 811 HTML',
    Type__c = 'HTML',
    Output_Format__c = 'PDF',
    Base_Object_API__c = 'Account',
    Query_Config__c = 'Name',
    Is_Active__c = true
);
DocGen_Template__c excel = new DocGen_Template__c(
    Name = 'E2E 811 Excel',
    Type__c = 'Excel',
    Output_Format__c = 'Native',
    Base_Object_API__c = 'Account',
    Query_Config__c = 'Name',
    Is_Active__c = true
);
DocGen_Template__c filtered = new DocGen_Template__c(
    Name = 'E2E 811 Bad Record Filter',
    Type__c = 'HTML',
    Output_Format__c = 'PDF',
    Base_Object_API__c = 'Account',
    Query_Config__c = 'Name',
    Is_Active__c = true,
    Record_Filter__c = 'Not_A_Real_Field__c = 1'
);
insert new List<DocGen_Template__c>{ html, excel, filtered };
Set<Id> templateIds = new Set<Id>{ html.Id, excel.Id, filtered.Id };

// ===== 1-3. The Flow action rejects an unknown field in every output mode =====
List<String> modes = new List<String>{ 'Combined PDF', 'Individual Files', 'Merge in Browser' };
for (String mode : modes) {
    try {
        DocGenBulkFlowAction.Request r = new DocGenBulkFlowAction.Request();
        r.templateId = html.Id;
        r.queryCondition = bad;
        if (mode == 'Individual Files') {
            r.combinedPdfOnly = false;
        }
        if (mode == 'Merge in Browser') {
            r.browserMerge = true;
        }
        DocGenBulkFlowAction.Response res = DocGenBulkFlowAction.generateBulkDocuments(
            new List<DocGenBulkFlowAction.Request>{ r }
        )[0];
        if (
            res.success == false &&
            res.jobId == null &&
            res.errorMessage != null &&
            res.errorMessage.contains('Not_A_Real_Field__c')
        ) {
            pass++;
            System.debug('FLOW UNKNOWN FIELD (' + mode + '): PASS');
        } else {
            fail++;
            System.debug(
                'FLOW UNKNOWN FIELD (' + mode + '): FAIL — ' + res.success + ' ' + res.jobId + ' ' + res.errorMessage
            );
        }
    } catch (Exception e) {
        fail++;
        System.debug('FLOW UNKNOWN FIELD (' + mode + '): FAIL — threw ' + e.getMessage());
    }
}

// ===== 4. A template Record Filter the batch cannot run fails at submit =====
String recordFilterError;
try {
    DocGenBulkController.submitJobInternal(filtered.Id, 'Name LIKE \'E2E%\'', null, false, 1, false);
} catch (DocGenException e) {
    recordFilterError = e.getMessage();
}
if (recordFilterError != null && recordFilterError.contains('Not_A_Real_Field__c')) {
    pass++;
    System.debug('TEMPLATE RECORD FILTER: PASS');
} else {
    fail++;
    System.debug('TEMPLATE RECORD FILTER: FAIL — ' + recordFilterError);
}

// ===== 5. A value of the wrong type fails at submit =====
String typeError;
try {
    DocGenBulkController.submitJobInternal(html.Id, 'AnnualRevenue = \'abc\'', null, false, 1, false);
} catch (DocGenException e) {
    typeError = e.getMessage();
}
if (typeError != null && typeError.contains('AnnualRevenue')) {
    pass++;
    System.debug('WRONG VALUE TYPE: PASS');
} else {
    fail++;
    System.debug('WRONG VALUE TYPE: FAIL — ' + typeError);
}

// ===== 6. Filters SOQL accepts are not refused =====
// The token allowlist in validateWhereClauseFields rejects the first five.
List<String> valid = new List<String>{
    'CALENDAR_YEAR(CreatedDate) = ' + Date.today().year(),
    'CreatedDate = THIS_FISCAL_YEAR',
    'CreatedDate < N_DAYS_AGO:1',
    'AnnualRevenue > 1000.5',
    'NumberOfEmployees > -1',
    'Owner.IsActive = true',
    'Id IN (SELECT AccountId FROM Contact WHERE LastName != null)'
};
List<String> refused = new List<String>();
for (String f : valid) {
    try {
        DocGenBulkCondition.assertRunnable('Account', DocGenBulkCondition.combineRouted('Account', f, null));
    } catch (Exception e) {
        refused.add(f + ' (' + e.getMessage() + ')');
    }
}
if (refused.isEmpty()) {
    pass++;
    System.debug('VALID FILTERS ACCEPTED: PASS — ' + valid.size() + ' filters');
} else {
    fail++;
    System.debug('VALID FILTERS ACCEPTED: FAIL — ' + refused);
}

// ===== 7. Merge rules still apply after sharing one Type__c read =====
String mergeError;
try {
    DocGenBulkController.submitJobInternal(excel.Id, 'Name LIKE \'E2E%\'', null, true, 1, true);
} catch (DocGenException e) {
    mergeError = e.getMessage();
}
if (mergeError != null && mergeError.contains('Excel templates cannot be combined')) {
    pass++;
    System.debug('EXCEL COMBINED PDF REJECTED: PASS');
} else {
    fail++;
    System.debug('EXCEL COMBINED PDF REJECTED: FAIL — ' + mergeError);
}

// ===== 8. None of the rejected submits created a job =====
Integer jobs = [SELECT COUNT() FROM DocGen_Job__c WHERE Template__c IN :templateIds];
if (jobs == 0) {
    pass++;
    System.debug('NO JOBS CREATED: PASS');
} else {
    fail++;
    System.debug('NO JOBS CREATED: FAIL — ' + jobs + ' job(s)');
}

// ===== 9. The check steps aside when the SOQL budget is nearly spent =====
// Must run last: it spends the transaction's queries. 10 is SOQL_RESERVE in
// DocGenBulkCondition; the check must then use no query and reject nothing.
try {
    while (Limits.getLimitQueries() - Limits.getQueries() > 10) {
        Integer spend = [SELECT COUNT() FROM DocGen_Template__c WHERE Id = :html.Id];
    }
    Integer before = Limits.getQueries();
    DocGenBulkCondition.assertRunnable('Account', bad);
    if (Limits.getQueries() == before) {
        pass++;
        System.debug('LOW SOQL BUDGET SKIPS CHECK: PASS');
    } else {
        fail++;
        System.debug('LOW SOQL BUDGET SKIPS CHECK: FAIL — the check ran a query');
    }
} catch (Exception e) {
    fail++;
    System.debug('LOW SOQL BUDGET SKIPS CHECK: FAIL — threw ' + e.getMessage());
}

Database.rollback(sp);
System.debug('========================================');
System.debug(
    'E2E-05B BULK FILTER VALIDATION — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
