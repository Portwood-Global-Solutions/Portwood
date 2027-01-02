// Standalone shared-content + Time/time-zone (#530) regressions. All demo data rolls back.
// sf apex run --target-org <scratch-alias> -f scripts/e2e-07-syntax7.apex
Savepoint sp = Database.setSavepoint();
Integer pass = 0, fail = 0;
// A field before a loop opener in one table row is outside the loop: every repeated row
// keeps it. Runs first, while the merge is still in its default Word context.
try {
    String rowXml = '<w:tbl><w:tr><w:tc><w:t>{Name}</w:t></w:tc><w:tc><w:t>{#Contacts}{LastName}{/Contacts}</w:t></w:tc></w:tr></w:tbl>';
    Map<String, Object> rowData = new Map<String, Object>{
        'Name' => 'A much longer account name',
        'Contacts' => new List<Object>{
            new Map<String, Object>{ 'LastName' => 'Ng' },
            new Map<String, Object>{ 'LastName' => 'Okafor' }
        }
    };
    String rows = DocGenService.processXmlForTest(rowXml, rowData);
    System.assertEquals(2, rows.countMatches('<w:tr>'), rows);
    System.assertEquals(2, rows.countMatches('<w:t>A much longer account name</w:t>'), rows);
    System.assert(rows.contains('<w:t>Ng</w:t>') && rows.contains('<w:t>Okafor</w:t>') && rows.endsWith('</w:tbl>'));
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('FIELD BEFORE ROW LOOP FAIL: ' + e.getMessage());
}
try {
    String key = 'e2e-snippet-' + String.valueOf(DateTime.now().getTime());
    Map<String, Object> asset = DocGenSnippetController.saveSnippet(
        null,
        'E2E shared clause',
        key,
        'QA',
        '<p style="page-break-inside:avoid">Terms for {Name}</p>',
        null,
        true
    );
    String tag = (String) asset.get('mergeTag');
    String expanded = DocGenService.extractHtmlBodyContent('<html><body>' + tag + '</body></html>');
    String result = DocGenService.processXmlForTest(expanded, new Map<String, Object>{ 'Name' => 'Example customer' });
    System.assertEquals('<p style="page-break-inside:avoid">Terms for Example customer</p>', result);
    pass++;
    // The giant HTML assembler uses this same extractor BEFORE its parent/aggregate scan.
    String giant = DocGenService.extractHtmlBodyContent(
        '<body><h2>Giant document</h2>' +
            tag +
            '<table><tr>{#Contacts}<td>{LastName}</td>{/Contacts}</tr></table></body>'
    );
    System.assert(giant.contains('Terms for {Name}') && !giant.contains('{%snippet:'));
    System.assert(DocGenService.extractLoopBody(giant, 'Contacts').get('innerXml').contains('{LastName}'));
    pass++;
    Map<String, Object> updated = DocGenSnippetController.saveSnippet(
        (Id) asset.get('id'),
        'E2E shared clause',
        key,
        'QA',
        '<p>Updated terms for {Name}</p>',
        (String) asset.get('currentVersionId'),
        true
    );
    System.assertEquals('<p>Updated terms for {Name}</p>', DocGenSnippetService.expand(tag));
    System.assertEquals('2', updated.get('versionNumber'));
    System.assert(
        ((String) DocGenSnippetController.getSnippet((Id) asset.get('id'), (Id) asset.get('versionId')).get('html'))
            .contains('Terms for')
    );
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('SNIPPETS FAIL: ' + e.getMessage() + ' ' + e.getStackTraceString());
}
// #768 — a nested snippet expanding to ~1M characters becomes Word paragraphs. Before the fix the
// paragraph regexes threw the uncatchable "Regex too complicated", so this script printed no summary.
try {
    String para = '<p>' + 'The Insured shall maintain liability coverage as scheduled. '.repeat(7) + '</p>';
    Integer perClause = 245000 / para.length();
    String sfx = String.valueOf(DateTime.now().getTime());
    DocGenSnippetController.saveSnippet(
        null,
        'E2E 768 clause',
        'e2e-768-c-' + sfx,
        'QA',
        para.repeat(perClause),
        null,
        true
    );
    Map<String, Object> bundle = DocGenSnippetController.saveSnippet(
        null,
        'E2E 768 bundle',
        'e2e-768-b-' + sfx,
        'QA',
        '<h2>Terms</h2>' + ('{%snippet:e2e-768-c-' + sfx + '}').repeat(4),
        null,
        true
    );
    String bigTag = (String) bundle.get('mergeTag');
    DocGenSnippetService.clearCache();
    System.assert(DocGenSnippetService.expand(bigTag).length() > 950000, 'fixture must reach the old regex limit');
    String word = DocGenService.processXmlForTest(
        '<w:p><w:r><w:t>' + bigTag + '</w:t></w:r></w:p>',
        new Map<String, Object>()
    );
    System.assertEquals(perClause * 4, word.countMatches('</w:p><w:p>'), 'one Word paragraph per clause paragraph');
    System.assert(word.contains('Terms') && word.contains('The Insured shall maintain'), 'text converted');
    System.assert(
        !word.contains('{%snippet:') && !word.contains('<p>') && !word.contains('__PARA__'),
        'nothing leaked'
    );
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('LARGE SNIPPET (#768) FAIL: ' + e.getMessage() + ' ' + e.getStackTraceString());
}
// #530 — Time-field formatting and :tz= time-zone selection (processXml + giant parent path).
try {
    DateTime evt = DateTime.newInstanceGmt(2026, 12, 15, 14, 30, 0);
    Map<String, Object> d = new Map<String, Object>{
        'T' => Time.newInstance(14, 30, 0, 0),
        'E' => evt,
        'Z' => 'Asia/Kolkata',
        'Bad' => 'America/NewYork'
    };
    System.assertEquals('2:30 PM|14:30', DocGenService.processXmlForTest('{T:h:mm a}|{T:HH:mm}', d));
    System.assert(!DocGenService.processXmlForTest('{T}', d).contains('000Z'), 'bare Time must not print raw');
    System.assertEquals(
        '9:30 AM EST|8:00 PM IST|9:30 AM EST',
        DocGenService.processXmlForTest(
            '{E:h:mm a z:tz=America/New_York}|{E:h:mm a z:tz=@Z}|{E:h:mm a z:tz=@Bad|America/New_York}',
            d
        )
    );
    Boolean threw = false;
    try {
        DocGenService.processXmlForTest('{E:h:mm a:tz=@Bad}', d);
    } catch (Exception tzErr) {
        threw = tzErr.getMessage().contains('unknown time zone');
    }
    System.assert(threw, 'an unknown zone must fail, never print GMT');
    pass++;

    Account a = new Account(Name = 'E2E 530 TZ');
    insert a;
    DocGen_Template__c t = new DocGen_Template__c(
        Name = 'E2E 530 TZ',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name'
    );
    insert t;
    Account r = [SELECT CreatedDate FROM Account WHERE Id = :a.Id];
    String giant = new DocGenGiantQueryAssembler(null, t.Id, a.Id, 'Contacts')
        .resolveParentMergeTags('{CreatedDate:yyyy-MM-dd HH:mm z:tz=Asia/Kolkata}');
    System.assertEquals(r.CreatedDate.format('yyyy-MM-dd HH:mm z', 'Asia/Kolkata'), giant);
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('TIME/TZ (#530) FAIL: ' + e.getMessage() + ' ' + e.getStackTraceString());
}
// #683 — page counters: any letter case, {PageTotal} alias, styled bands and the body.
try {
    String pn = '<span class="docgen-page-number"></span>', tp = '<span class="docgen-total-pages"></span>';
    String merged = DocGenService.processXmlForTest(
        'Page {pagenumber} of {pagetotal}',
        new Map<String, Object>{ 'Name' => 'X' }
    );
    System.assertEquals('Page {pagenumber} of {pagetotal}', merged, 'tokens must survive the merge');
    String out = DocGenService.wrapHtmlForPdf(
        '<p>Body {PageNumber}</p>',
        '',
        '<div style="text-align:right"><img src="/x.png" width="40" height="20"/> {PAGENUMBER}</div>',
        '<div>' + merged + '</div>'
    );
    System.assert(out.contains('Page ' + pn + ' of ' + tp), 'lowercase + alias in footer');
    System.assert(out.contains('<img src="/x.png"') && out.contains('text-align:right'), 'header keeps markup');
    System.assert(out.contains('<p>Body ' + pn + '</p>'), 'body counter');
    System.assert(!out.containsIgnoreCase('{pagenumber}') && !out.contains('content: "'), 'nothing raw/flattened');
    pass++;
    // Giant-query parent path must leave the tokens for wrapHtmlForPdf.
    Account a = new Account(Name = 'E2E 683');
    insert a;
    DocGen_Template__c t = new DocGen_Template__c(
        Name = 'E2E 683',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name'
    );
    insert t;
    System.assertEquals(
        'E2E 683 {pagenumber}/{PageTotal}',
        new DocGenGiantQueryAssembler(null, t.Id, a.Id, 'Contacts')
            .resolveParentMergeTags('{Name} {pagenumber}/{PageTotal}')
    );
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('PAGE COUNTERS (#683) FAIL: ' + e.getMessage() + ' ' + e.getStackTraceString());
}

// #707 — Flow Additional Merge Data ({Input.X} parent + {~Tag}{Input.X}{/Tag} loop + giant parent)
try {
    Account acc707 = new Account(Name = 'E2E 707 Corp', Industry = 'Energy');
    insert acc707;
    insert new Contact(FirstName = 'Liam', LastName = 'Patel', AccountId = acc707.Id);

    DocGen_Template__c tpl707 = new DocGen_Template__c(
        Name = 'E2E 707 Template',
        Type__c = 'HTML',
        Output_Format__c = 'PDF',
        Base_Object_API__c = 'Account',
        Query_Config__c = 'Name, Industry, (SELECT LastName FROM Contacts)',
        Document_Title_Format__c = '{Name}-{Input.DocLabel}'
    );
    insert tpl707;
    DocGenController.saveHtmlTemplateBody(
        tpl707.Id,
        'e2e707.html',
        '<html><body><h1>{Input.DocHeading}</h1><p>{Name}|{Industry}</p>' +
        '<ul>{#Contacts}<li>{LastName}:{~Root}{Input.DocLabel}{/Root}</li>{/Contacts}</ul></body></html>'
    );

    String extra707 = '{"DocHeading":"Board Brief","DocLabel":"Q4"}';
    DocGenFlowAction.Request req707 = new DocGenFlowAction.Request();
    req707.templateId = tpl707.Id;
    req707.recordId = acc707.Id;
    req707.saveToRecord = false;
    req707.additionalDataJson = extra707;
    List<DocGenFlowAction.Response> res707 = DocGenFlowAction.generateDocument(
        new List<DocGenFlowAction.Request>{ req707 }
    );
    System.assertEquals(true, res707[0].success, 'Flow #707 failed: ' + res707[0].errorMessage);
    ContentVersion cv707 = [SELECT Title FROM ContentVersion WHERE Id = :res707[0].contentVersionId LIMIT 1];
    System.assertEquals('E2E 707 Corp-Q4', cv707.Title);
    pass++;

    DocGenService.supplementalDataOverride = DocGenService.parseAdditionalDataJson(extra707);
    String html707 = DocGenService.generateHtmlForRecord(tpl707.Id, acc707.Id, null);
    System.assert(html707.contains('<h1>Board Brief</h1>'));
    System.assert(html707.contains('E2E 707 Corp|Energy'));
    System.assert(html707.contains('<li>Patel:Q4</li>'));
    pass++;

    DocGenService.supplementalDataOverride = DocGenService.parseAdditionalDataJson(extra707);
    String giant707 = new DocGenGiantQueryAssembler(null, tpl707.Id, acc707.Id, 'Contacts')
        .resolveParentMergeTags('<p>{Name} - {Input.DocHeading}</p>');
    DocGenService.supplementalDataOverride = null;
    System.assertEquals('<p>E2E 707 Corp - Board Brief</p>', giant707);
    pass++;
} catch (Exception e) {
    DocGenService.supplementalDataOverride = null;
    fail++;
    System.debug('FLOW ADDITIONAL DATA (#707) FAIL: ' + e.getMessage() + ' ' + e.getStackTraceString());
}
// #645 — {#IF} equality with a quoted text value is exact: case and leading zeros count.
try {
    String rules645 = '{#IF Site = \'Depot-A\'}M{:else}D{/IF}{#IF No = \'0012\'}M{:else}D{/IF}{#IF Site != \'Depot-A\'}N{:else}E{/IF}';
    System.assertEquals(
        'MME',
        DocGenService.processXmlForTest(rules645, new Map<String, Object>{ 'Site' => 'Depot-A', 'No' => '0012' })
    );
    System.assertEquals(
        'DDN',
        DocGenService.processXmlForTest(rules645, new Map<String, Object>{ 'Site' => 'depot-a', 'No' => '12' })
    );
    System.assertEquals(
        'YY',
        DocGenService.processXmlForTest(
            '{#IF Amt = \'1000\'}Y{/IF}{#IF On = TRUE}Y{/IF}',
            new Map<String, Object>{ 'Amt' => 1000.00, 'On' => true }
        )
    );
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('IF QUOTED TEXT EXACT (#645) FAIL: ' + e.getMessage());
}
// #646: a field name on the right of an {#IF} comparison is read as that field's value.
try {
    String cmp646 =
        '{#IF Amount > ExpectedRevenue}GT{:else}notGT{/IF}|{#IF Amount = ExpectedRevenue}EQ{:else}notEQ{/IF}|' +
        '{#IF Amount >= Threshold}GE{:else}notGE{/IF}|{#IF StageName = Prospecting}LIT{:else}notLIT{/IF}';
    System.assertEquals(
        'GT|notEQ|GE|LIT',
        DocGenService.processXmlForTest(
            cmp646,
            new Map<String, Object>{
                'Amount' => 1032.87,
                'ExpectedRevenue' => 774.6525,
                'Threshold' => 11,
                'StageName' => 'Prospecting'
            }
        )
    );
    System.assertEquals(
        'notGT|EQ|GE|notLIT',
        DocGenService.processXmlForTest(
            cmp646,
            new Map<String, Object>{
                'Amount' => 27500,
                'ExpectedRevenue' => 27500.00,
                'Threshold' => 11,
                'StageName' => 'Closed Won'
            }
        )
    );
    pass++;
} catch (Exception e) {
    fail++;
    System.debug('IF FIELD OPERAND (#646) FAIL: ' + e.getMessage());
}
Database.rollback(sp);
System.debug(
    'E2E-07-SYNTAX7 — PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : '  FAILURES DETECTED')
);
