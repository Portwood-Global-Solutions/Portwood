// DocGen E2E Test 11 — Excel row renumbering and bulk failure logging (#728)
// Run: sf apex run --target-org <org> -f scripts/e2e-11-excel-bulk-limits.apex
// Standalone. Everything it creates rolls back.
// Expected: PASS: N  FAIL: 0
//
// The #728 memory checks only switch on in a Batch Apex job with the 25 MB heap,
// which anonymous Apex can't reach; they are covered by DocGenMiscTests and by
// real bulk runs. This script covers what a synchronous run can: the reworked
// renumber pass through the public generateDocument API, and the record-naming
// path for a chunk Salesforce stops (DocGenBatchFailureLog and DocGenBatch.finish).

Savepoint sp = Database.setSavepoint();
Integer pass = 0;
Integer fail = 0;

// ===== 1. Renumbering through a real Excel generation =====
// Frozen panes and the dimension sit before <sheetData>; the merge sits after it.
// Renumbering now rewrites both in place before joining the sheet (#728).
try {
    Account acc = new Account(Name = 'E2E 728 Excel');
    insert acc;
    insert new List<Contact>{
        new Contact(AccountId = acc.Id, FirstName = 'Ann', LastName = 'Adams'),
        new Contact(AccountId = acc.Id, FirstName = 'Bob', LastName = 'Brown'),
        new Contact(AccountId = acc.Id, FirstName = 'Cy', LastName = 'Clark')
    };
    String ns = 'http://schemas.openxmlformats.org/';
    String xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
    Compression.ZipWriter zw = new Compression.ZipWriter();
    zw.addEntry(
        '[Content_Types].xml',
        Blob.valueOf(
            xmlHead +
                '<Types xmlns="' +
                ns +
                'package/2006/content-types"><Default Extension="rels" ' +
                'ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                '<Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ' +
                'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>' +
                '<Override PartName="/xl/worksheets/sheet1.xml" ' +
                'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>'
        )
    );
    zw.addEntry(
        '_rels/.rels',
        Blob.valueOf(
            xmlHead +
                '<Relationships xmlns="' +
                ns +
                'package/2006/relationships"><Relationship Id="rId1" Type="' +
                ns +
                'officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'
        )
    );
    zw.addEntry(
        'xl/_rels/workbook.xml.rels',
        Blob.valueOf(
            xmlHead +
                '<Relationships xmlns="' +
                ns +
                'package/2006/relationships"><Relationship Id="rId1" Type="' +
                ns +
                'officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
        )
    );
    zw.addEntry(
        'xl/workbook.xml',
        Blob.valueOf(
            xmlHead +
                '<workbook xmlns="' +
                ns +
                'spreadsheetml/2006/main" xmlns:r="' +
                ns +
                'officeDocument/2006/relationships"><sheets><sheet name="Contacts" sheetId="1" r:id="rId1"/>' +
                '</sheets></workbook>'
        )
    );
    zw.addEntry(
        'xl/worksheets/sheet1.xml',
        Blob.valueOf(
            xmlHead +
                '<worksheet xmlns="' +
                ns +
                'spreadsheetml/2006/main"><dimension ref="A1:B5"/>' +
                '<sheetViews><sheetView workbookViewId="0">' +
                '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>' +
                '<selection pane="bottomLeft" activeCell="A5" sqref="A5"/></sheetView></sheetViews><sheetData>' +
                '<row r="1"><c r="A1" t="inlineStr"><is><t>{Name}</t></is></c></row>' +
                '<row r="2"><c r="A2" t="inlineStr"><is><t>{#Contacts}{FirstName}</t></is></c>' +
                '<c r="B2" t="inlineStr"><is><t>{LastName}{/Contacts}</t></is></c></row>' +
                '<row r="5"><c r="A5" t="inlineStr"><is><t>End</t></is></c></row>' +
                '</sheetData><mergeCells count="1"><mergeCell ref="A5:B5"/></mergeCells></worksheet>'
        )
    );
    String qc = 'Name, (SELECT FirstName, LastName FROM Contacts ORDER BY LastName)';
    DocGen_Template__c tpl = new DocGen_Template__c(
        Name = 'E2E 728 Excel',
        Base_Object_API__c = 'Account',
        Type__c = 'Excel',
        Output_Format__c = 'Native',
        Query_Config__c = qc
    );
    insert tpl;
    ContentVersion src = new ContentVersion(
        Title = 'E2E 728 Excel',
        PathOnClient = 'e2e728.xlsx',
        VersionData = zw.getArchive(),
        FirstPublishLocationId = tpl.Id
    );
    insert src;
    insert new DocGen_Template_Version__c(
        Template__c = tpl.Id,
        Is_Active__c = true,
        Type__c = 'Excel',
        Base_Object_API__c = 'Account',
        Query_Config__c = qc,
        Content_Version_Id__c = src.Id
    );

    Id docId = DocGenService.generateDocument(tpl.Id, acc.Id);
    ContentVersion out = [
        SELECT PathOnClient, VersionData
        FROM ContentVersion
        WHERE ContentDocumentId = :docId AND IsLatest = TRUE
        LIMIT 1
    ];
    String sheet = new Compression.ZipReader(out.VersionData).extract('xl/worksheets/sheet1.xml').toString();

    if (out.PathOnClient.endsWith('.xlsx') && sheet.countMatches('<row ') == 5) {
        pass++;
        System.debug('EXCEL ROWS: PASS — header, 3 contacts, footer');
    } else {
        fail++;
        System.debug('EXCEL ROWS: FAIL — ' + out.PathOnClient + ' ' + sheet);
    }
    if (
        sheet.contains('<row r="4"><c r="A4" t="inlineStr"><is><t>Cy</t>') &&
        sheet.contains('<row r="7"><c r="A7" t="inlineStr"><is><t>End</t>') &&
        sheet.countMatches('<row r="2"') == 1
    ) {
        pass++;
        System.debug('EXCEL RENUMBER: PASS — clones numbered 2-4, footer moved to row 7');
    } else {
        fail++;
        System.debug('EXCEL RENUMBER: FAIL — ' + sheet);
    }
    // Head (before <sheetData>): dimension and saved selection follow the rows.
    if (sheet.contains('<dimension ref="A1:B7"/>') && sheet.contains('activeCell="A7" sqref="A7"')) {
        pass++;
        System.debug('EXCEL HEAD REMAP: PASS — dimension and selection follow the rows');
    } else {
        fail++;
        System.debug('EXCEL HEAD REMAP: FAIL — ' + sheet);
    }
    // Tail (after </sheetData>): the merge below the loop moves with its row.
    if (
        sheet.contains('<mergeCell ref="A7:B7"/>') &&
        sheet.countMatches('<sheetData>') == 1 &&
        sheet.countMatches('</sheetData>') == 1 &&
        !sheet.contains('{')
    ) {
        pass++;
        System.debug('EXCEL TAIL REMAP: PASS — merge moved, sheet kept whole, no leftover tags');
    } else {
        fail++;
        System.debug('EXCEL TAIL REMAP: FAIL — ' + sheet);
    }
} catch (Exception e) {
    fail++;
    System.debug('EXCEL GENERATION: FAIL — ' + e.getMessage() + ' ' + e.getStackTraceString());
}

// ===== 2. Naming a record in a chunk Salesforce stopped =====
// A heap LimitException rolls back the chunk, so only the BatchApexErrorEvent can
// name its records. The event's fields are read-only; JSON builds one as delivered.
try {
    Account stopped = new Account(Name = 'E2E 728 Stopped');
    insert stopped;
    DocGen_Template__c jobTpl = new DocGen_Template__c(
        Name = 'E2E 728 Job',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name'
    );
    insert jobTpl;
    String apexJobId = String.valueOf(Id.valueOf('707000000000001'));
    String summary = '1 Salesforce batch chunk(s) failed. First error: Apex heap size too large: 30040639';
    // DocGenBatch.start() stores the Apex job Id; the event handler finds the job by it.
    DocGen_Job__c job = new DocGen_Job__c(
        Template__c = jobTpl.Id,
        Status__c = 'Processing',
        Batch_Apex_Job_Id__c = apexJobId,
        Error_Log__c = summary
    );
    insert job;
    BatchApexErrorEvent evt = (BatchApexErrorEvent) JSON.deserialize(
        JSON.serialize(
            new Map<String, Object>{
                'AsyncApexJobId' => apexJobId,
                'JobScope' => String.valueOf(stopped.Id),
                'ExceptionType' => 'System.LimitException',
                'Message' => 'Apex heap size too large: 30040639',
                'Phase' => 'EXECUTE'
            }
        ),
        BatchApexErrorEvent.class
    );
    String expected =
        String.valueOf(stopped.Id) +
        DocGenBatchFailureLog.MARKER +
        'System.LimitException: Apex heap size too large: 30040639';

    // Delivered twice, as a platform retry would: logged once.
    DocGenBatchFailureLog.record(new List<BatchApexErrorEvent>{ evt });
    DocGenBatchFailureLog.record(new List<BatchApexErrorEvent>{ evt });
    String log = [SELECT Error_Log__c FROM DocGen_Job__c WHERE Id = :job.Id].Error_Log__c;
    if (log != null && log.startsWith(summary) && log.countMatches(expected) == 1) {
        pass++;
        System.debug('STOPPED CHUNK LOGGED: PASS — record named once, summary kept');
    } else {
        fail++;
        System.debug('STOPPED CHUNK LOGGED: FAIL — ' + log);
    }

    // The batch's own final write replaces the whole log; it must keep that line.
    new DocGenBatch(job.Id).finish(null);
    DocGen_Job__c done = [SELECT Status__c, Error_Log__c FROM DocGen_Job__c WHERE Id = :job.Id];
    if (
        done.Error_Log__c != null &&
        done.Error_Log__c.contains(expected) &&
        done.Status__c == 'Completed with Errors'
    ) {
        pass++;
        System.debug('FINISH KEEPS STOPPED CHUNK: PASS — line kept, job ' + done.Status__c);
    } else {
        fail++;
        System.debug('FINISH KEEPS STOPPED CHUNK: FAIL — ' + done.Status__c + ' ' + done.Error_Log__c);
    }
} catch (Exception e) {
    fail++;
    System.debug('STOPPED CHUNK: FAIL — ' + e.getMessage() + ' ' + e.getStackTraceString());
}

Database.rollback(sp);
System.debug('========================================');
System.debug(
    'E2E-11 EXCEL BULK LIMITS — PASS: ' +
        pass +
        '  FAIL: ' +
        fail +
        (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
System.debug('========================================');
