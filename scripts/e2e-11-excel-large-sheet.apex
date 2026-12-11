// DocGen E2E Test 11 — large Excel worksheet with no <dimension> (#729)
// Run: sf apex run --target-org <org> -f scripts/e2e-11-excel-large-sheet.apex
// Depends on: nothing (creates its own data inside a savepoint and rolls it back)
// Expected: PASS: N  FAIL: 0
//
// <dimension> is optional in SpreadsheetML and some third-party writers omit it.
// renumberExcelRows used to look for it with one regex over the whole expanded
// worksheet; with no tag present that scan passed Apex's regex limit at about a
// million characters and threw an uncatchable "Regex too complicated". That throw
// prints NO summary line, so a run of this script with no PASS/FAIL line is the
// regression, not a pass.

Integer pass = 0;
Integer fail = 0;

// Builds a minimal .xlsx whose one worksheet loops {#Opportunities} across 30
// columns (A..AD). withDimension adds <dimension ref="A1:AD2"/> to the sheet head.
Blob buildWorkbook(Boolean withDimension) {
    List<String> letters = new List<String>{ '', 'A' };
    String header = '<row r="1">';
    String loopRow = '<row r="2">';
    for (Integer i = 0; i < 30; i++) {
        String col = letters[i / 26] + String.fromCharArray(new List<Integer>{ 65 + Math.mod(i, 26) });
        String text = (i == 0 ? '{#Opportunities}' : '') + '{Name}' + (i == 29 ? '{/Opportunities}' : '');
        header += '<c r="' + col + '1" t="inlineStr"><is><t>Col ' + col + '</t></is></c>';
        loopRow += '<c r="' + col + '2" t="inlineStr"><is><t>' + text + '</t></is></c>';
    }
    String ns = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"';
    String rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    String relsNs = 'xmlns="http://schemas.openxmlformats.org/package/2006/relationships"';
    String sheet =
        '<worksheet ' +
        ns +
        '>' +
        (withDimension ? '<dimension ref="A1:AD2"/>' : '') +
        '<sheetData>' +
        header +
        '</row>' +
        loopRow +
        '</row></sheetData></worksheet>';
    Compression.ZipWriter zw = new Compression.ZipWriter();
    zw.addEntry(
        '[Content_Types].xml',
        Blob.valueOf(
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                '<Default Extension="xml" ContentType="application/xml"/>' +
                '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>' +
                '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>' +
                '</Types>'
        )
    );
    zw.addEntry(
        '_rels/.rels',
        Blob.valueOf(
            '<Relationships ' +
                relsNs +
                '><Relationship Id="rId1" Type="' +
                rel +
                '/officeDocument" Target="xl/workbook.xml"/></Relationships>'
        )
    );
    zw.addEntry(
        'xl/workbook.xml',
        Blob.valueOf(
            '<workbook ' +
                ns +
                ' xmlns:r="' +
                rel +
                '"><sheets><sheet name="Lines" sheetId="1" r:id="rId1"/></sheets></workbook>'
        )
    );
    zw.addEntry(
        'xl/_rels/workbook.xml.rels',
        Blob.valueOf(
            '<Relationships ' +
                relsNs +
                '><Relationship Id="rId1" Type="' +
                rel +
                '/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
        )
    );
    zw.addEntry('xl/worksheets/sheet1.xml', Blob.valueOf(sheet));
    return zw.getArchive();
}

Id createTemplate(String name, Boolean withDimension) {
    DocGen_Template__c tpl = new DocGen_Template__c(
        Name = name,
        Type__c = 'Excel',
        Output_Format__c = 'Native',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name, (SELECT Name FROM Opportunities ORDER BY Name)'
    );
    insert tpl;
    ContentVersion cv = new ContentVersion(
        Title = name,
        PathOnClient = 'e2e11.xlsx',
        VersionData = buildWorkbook(withDimension),
        FirstPublishLocationId = tpl.Id
    );
    insert cv;
    insert new DocGen_Template_Version__c(
        Template__c = tpl.Id,
        Content_Version_Id__c = cv.Id,
        Type__c = 'Excel',
        Is_Active__c = true
    );
    return tpl.Id;
}

Id createAccountWithLines(String name, Integer lines) {
    Account acc = new Account(Name = name);
    insert acc;
    List<Opportunity> opps = new List<Opportunity>();
    for (Integer i = 1; i <= lines; i++) {
        opps.add(
            new Opportunity(
                Name = 'E2E-11 Line ' + String.valueOf(i).leftPad(4, '0') + ' ' + 'x'.repeat(80),
                AccountId = acc.Id,
                StageName = 'Prospecting',
                CloseDate = Date.today().addDays(30)
            )
        );
    }
    insert opps;
    return acc.Id;
}

String generatedSheet(Id templateId, Id accountId) {
    Id docId = DocGenService.generateDocument(templateId, accountId);
    ContentVersion out = [
        SELECT VersionData
        FROM ContentVersion
        WHERE ContentDocumentId = :docId AND IsLatest = TRUE
        LIMIT 1
    ];
    return new Compression.ZipReader(out.VersionData).extract('xl/worksheets/sheet1.xml').toString();
}

Savepoint sp = Database.setSavepoint();
try {
    // ============================================================
    // No <dimension>, expanded past the ~1M-character regex ceiling
    // ============================================================
    try {
        Id tplId = createTemplate('E2E-11 Excel no dimension', false);
        Id accId = createAccountWithLines('E2E-11 Excel Large Sheet', 350);
        String sheet = generatedSheet(tplId, accId);

        if (sheet.length() > 1000000) {
            pass++;
            System.debug('LARGE SHEET SIZE: PASS — ' + sheet.length() + ' chars');
        } else {
            fail++;
            System.debug('LARGE SHEET SIZE: FAIL — only ' + sheet.length() + ' chars, below the regex ceiling');
        }
        if (sheet.contains('<row r="351">') && sheet.contains('r="AD351"') && !sheet.contains('<row r="352"')) {
            pass++;
            System.debug('LARGE SHEET RENUMBERED: PASS — rows 1..351');
        } else {
            fail++;
            System.debug('LARGE SHEET RENUMBERED: FAIL — last row is not 351');
        }
        if (!sheet.contains('<dimension')) {
            pass++;
            System.debug('NO DIMENSION INVENTED: PASS');
        } else {
            fail++;
            System.debug('NO DIMENSION INVENTED: FAIL — a <dimension> was added');
        }
    } catch (Exception e) {
        fail++;
        System.debug('LARGE SHEET NO DIMENSION: FAIL — ' + e.getMessage());
    }

    // ============================================================
    // Control: a sheet WITH <dimension> still has its range extended
    // ============================================================
    try {
        Id tplId = createTemplate('E2E-11 Excel with dimension', true);
        Id accId = createAccountWithLines('E2E-11 Excel Small Sheet', 3);
        String sheet = generatedSheet(tplId, accId);
        if (sheet.contains('<dimension ref="A1:AD4"/>')) {
            pass++;
            System.debug('DIMENSION EXTENDED: PASS — A1:AD4');
        } else {
            Integer d = sheet.indexOf('<dimension');
            fail++;
            System.debug(
                'DIMENSION EXTENDED: FAIL — ' +
                (d == -1 ? 'tag missing' : sheet.substring(d, sheet.indexOf('>', d) + 1))
            );
        }
    } catch (Exception e) {
        fail++;
        System.debug('DIMENSION EXTENDED: FAIL — ' + e.getMessage());
    }
} finally {
    Database.rollback(sp);
}

System.debug('E2E-11 EXCEL LARGE SHEET - PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : ''));
