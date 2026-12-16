/**
 * Large-dataset (Giant Query) Excel and PowerPoint generation from the record
 * page: DocGenService.generateOfficePartsGiantQuery lifts the giant loop's row out
 * of the merge, leaves a placeholder, and returns the row for the browser to
 * render once per record (docGenRunner + docGenGiantOfficeRows.js).
 */
@IsTest
private class DocGenGiantOfficeTest {
    private static final String PLACEHOLDER = '<!--DOCGEN_GIANT_LOOP_PLACEHOLDER-->';
    private static final String SHEET = 'xl/worksheets/sheet1.xml';
    private static final String SLIDE = 'ppt/slides/slide1.xml';

    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    // ---------------------------------------------------------------------
    // Excel
    // ---------------------------------------------------------------------

    @IsTest
    static void excelLoopRowIsLiftedAndTheSheetMakesRoomForEveryRecord() {
        // Row 1: parent field. Row 2: the loop row with a per-row formula.
        // Row 3: a total and a merged label, which must land below all 5 records.
        String sharedStrings = sst(
            new List<String>{ '{Name}', '{#Contacts}{FirstName}', '{LastName}{/Contacts}', 'Total' }
        );
        String sheetXml =
            sheetOpen('A1:C3') +
            '<row r="1"><c r="A1" t="s"><v>0</v></c></row>' +
            '<row r="2" spans="1:3">' +
            '<c r="A2" t="s"><v>1</v></c>' +
            '<c r="B2" t="s"><v>2</v></c>' +
            '<c r="C2"><f>LEN(A2)+$C$1</f><v>3</v></c>' +
            '</row>' +
            '<row r="3"><c r="A3" t="s"><v>3</v></c><c r="C3"><f>SUM(C2:C2)</f><v>3</v></c></row>' +
            '</sheetData><mergeCells count="1"><mergeCell ref="A3:B3"/></mergeCells></worksheet>';
        DocGen_Template__c tpl = templateWithFile('Excel', 'Giant.xlsx', buildXlsx(sharedStrings, sheetXml));
        Account acc = TestDataFactory.getTestAccount();

        Test.startTest();
        Map<String, Object> parts = DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 5);
        Test.stopTest();

        System.assertEquals(SHEET, parts.get('giantEntryName'), 'The sheet holding the loop is named');
        System.assertEquals(PLACEHOLDER, parts.get('placeholder'), 'Placeholder token is returned');
        System.assertEquals(2, parts.get('giantStartRow'), 'First record lands where the loop row was');
        System.assertEquals(5, parts.get('giantRowCount'), 'Row count is echoed back');

        String outSheet = ((Map<String, String>) parts.get('allXmlParts')).get(SHEET);
        System.assertEquals(1, outSheet.countMatches(PLACEHOLDER), 'Exactly one placeholder: ' + outSheet);
        System.assert(outSheet.contains(acc.Name), 'Parent field merged in the shell: ' + outSheet);
        System.assert(!outSheet.contains('dgGiantStub'), 'Stand-in rows never reach the file: ' + outSheet);
        System.assert(!outSheet.contains('{#Contacts}'), 'Loop tags are gone from the shell: ' + outSheet);
        System.assert(outSheet.contains('<row r="7"'), 'Total row moved below rows 2..6: ' + outSheet);
        System.assert(outSheet.contains('SUM(C2:C6)'), 'Total grows over every record row: ' + outSheet);
        System.assert(outSheet.contains('<mergeCell ref="A7:B7"/>'), 'Merged cell follows its row: ' + outSheet);
        System.assert(outSheet.contains('<dimension ref="A1:C7"/>'), 'Dimension covers all rows: ' + outSheet);

        String body = (String) parts.get('giantLoopBodyXml');
        System.assert(body.startsWith('<row r="2"'), 'Body is the first output row: ' + body);
        System.assert(body.contains('<c r="A2" t="inlineStr"><is><t>{FirstName}</t></is></c>'), body);
        System.assert(body.contains('<t>{LastName}</t>'), 'Shared strings were inlined: ' + body);
        System.assert(body.contains('<f>LEN(A2)+$C$1</f>'), 'Own-row formula points at its row: ' + body);
        System.assert(!body.contains('<v>3</v>'), 'Stale cached formula result is dropped: ' + body);
        System.assert(!body.contains('{#') && !body.contains('{/'), 'No loop tags left in the body: ' + body);

        // What the browser assembles must be well-formed.
        String assembled = outSheet.replace(PLACEHOLDER, body);
        System.assertEquals(null, parseXmlError(assembled), 'Assembled sheet is well-formed: ' + assembled);
    }

    @IsTest
    static void excelLoopSharingItsRowWithAnotherLoopExplainsTheFix() {
        String sharedStrings = sst(
            new List<String>{ '{#Contacts}{FirstName}{/Contacts}', '{#Cases}{Subject}{/Cases}' }
        );
        String sheetXml =
            sheetOpen('A1:B1') +
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>' +
            '</sheetData></worksheet>';
        DocGen_Template__c tpl = templateWithFile('Excel', 'Shared.xlsx', buildXlsx(sharedStrings, sheetXml));
        Account acc = TestDataFactory.getTestAccount();

        Test.startTest();
        String message;
        try {
            DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 3000);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'A row the loop does not own cannot be chunked');
        System.assert(message.contains('same worksheet row'), 'Tells the author what to change: ' + message);
    }

    @IsTest
    static void excelRowCountBeyondTheSheetIsRefusedBeforeMerging() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        Account acc = TestDataFactory.getTestAccount();
        String message;
        try {
            DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 1048577);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        System.assert(message != null && message.contains('1048576'), 'Names the worksheet limit: ' + message);
    }

    @IsTest
    static void giantModeLeavesTheNextOrdinaryMergeUntouched() {
        // The giant statics are reset in a finally: an ordinary Excel merge right
        // after a failed giant call must expand its loop as usual.
        String sharedStrings = sst(new List<String>{ '{#Contacts}{FirstName}', '{LastName}{/Contacts}' });
        String sheetXml =
            sheetOpen('A1:B1') +
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c></row>' +
            '</sheetData></worksheet>';
        DocGen_Template__c tpl = templateWithFile('Excel', 'Plain.xlsx', buildXlsx(sharedStrings, sheetXml));
        Account acc = TestDataFactory.getTestAccount();
        try {
            DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'NotInTemplate', 10);
            System.assert(false, 'A relationship with no loop in the template must fail');
        } catch (DocGenException e) {
            System.assert(e.getMessage().contains('NotInTemplate'), e.getMessage());
        }

        Test.startTest();
        Map<String, Object> parts = DocGenService.generateDocumentParts(tpl.Id, acc.Id);
        Test.stopTest();

        String outSheet = ((Map<String, String>) parts.get('allXmlParts')).get(SHEET);
        System.assert(!outSheet.contains(PLACEHOLDER), 'No placeholder outside giant mode: ' + outSheet);
        System.assert(!outSheet.contains('{#Contacts}'), 'Loop expanded normally: ' + outSheet);
    }

    @IsTest
    static void giantRowsAreNotLoadedButTagsOutsideTheLoopStillResolve() {
        // The browser renders the loop rows, so the parts call must not read them.
        // Totals outside the loop still come out right, filter included: only the
        // 100 and 200 rows pass WHERE Amount > 50, so SUM is 300, not 310.
        Account acc = new Account(Name = 'Giant Totals Co');
        insert acc;
        insert new List<Opportunity>{ opp(acc.Id, 'Big', 100), opp(acc.Id, 'Bigger', 200), opp(acc.Id, 'Small', 10) };
        String sharedStrings = sst(
            new List<String>{
                'n={COUNT:Opportunities}',
                'sum={SUM:Opportunities.Amount}',
                'max={MAX:Opportunities.Amount}',
                'size={Opportunities.totalSize}',
                '{#Opportunities}{Name}',
                '{Amount}{/Opportunities}'
            }
        );
        String sheetXml =
            sheetOpen('A1:D2') +
            '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>' +
            '<c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c></row>' +
            '<row r="2"><c r="A2" t="s"><v>4</v></c><c r="B2" t="s"><v>5</v></c></row>' +
            '</sheetData></worksheet>';
        DocGen_Template__c tpl = templateWithFile('Excel', 'Totals.xlsx', buildXlsx(sharedStrings, sheetXml));
        tpl.Base_Object_API__c = 'Account';
        tpl.Query_Config__c = 'Name, (SELECT Name, Amount FROM Opportunities WHERE Amount > 50 ORDER BY Name)';
        Database.update(tpl, AccessLevel.SYSTEM_MODE);

        Test.startTest();
        Map<String, Object> parts = DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Opportunities', 2);
        Test.stopTest();

        String outSheet = ((Map<String, String>) parts.get('allXmlParts')).get(SHEET);
        System.assert(outSheet.contains('n=2'), 'COUNT comes from the browser-fetched row count: ' + outSheet);
        System.assert(outSheet.contains('sum=300'), 'SUM reads the column with the WHERE applied: ' + outSheet);
        System.assert(outSheet.contains('max=200'), 'MAX uses the same rows: ' + outSheet);
        System.assert(outSheet.contains('size=2'), 'totalSize is the row count: ' + outSheet);
        System.assertEquals(1, outSheet.countMatches(PLACEHOLDER), 'Loop still lifted: ' + outSheet);
        System.assert(!outSheet.contains('Bigger'), 'No record rows rendered server-side: ' + outSheet);
    }

    @IsTest
    static void retrieverLeavesOutOnlyTheDeferredRelationship() {
        Account acc = new Account(Name = 'Deferred Co');
        insert acc;
        insert new List<Opportunity>{ opp(acc.Id, 'One', 5), opp(acc.Id, 'Two', 7) };
        insert new Contact(LastName = 'Kept', AccountId = acc.Id);

        String v1 = 'SELECT Name, (SELECT Name FROM Opportunities), (SELECT LastName FROM Contacts) FROM Account';
        String v2 = JSON.serialize(
            new Map<String, Object>{
                'v' => 2,
                'baseFields' => new List<String>{ 'Name' },
                'children' => new List<Object>{
                    new Map<String, Object>{ 'rel' => 'Opportunities', 'fields' => new List<String>{ 'Name' } },
                    new Map<String, Object>{ 'rel' => 'Contacts', 'fields' => new List<String>{ 'LastName' } }
                }
            }
        );
        String v3 = JSON.serialize(
            new Map<String, Object>{
                'v' => 3,
                'nodes' => new List<Object>{
                    new Map<String, Object>{
                        'id' => 'root',
                        'object' => 'Account',
                        'fields' => new List<String>{ 'Name' }
                    },
                    new Map<String, Object>{
                        'id' => 'o',
                        'parentNode' => 'root',
                        'object' => 'Opportunity',
                        'lookupField' => 'AccountId',
                        'relationshipName' => 'Opportunities',
                        'alias' => 'Deals',
                        'fields' => new List<String>{ 'Name', 'Amount' }
                    },
                    new Map<String, Object>{
                        'id' => 'c',
                        'parentNode' => 'root',
                        'object' => 'Contact',
                        'lookupField' => 'AccountId',
                        'relationshipName' => 'Contacts',
                        'fields' => new List<String>{ 'LastName' }
                    }
                }
            }
        );

        Test.startTest();
        Map<String, Map<String, Object>> results = new Map<String, Map<String, Object>>();
        try {
            DocGenDataRetriever.deferChildRelationship('Opportunities', 2);
            results.put('v1', DocGenDataRetriever.getRecordData(acc.Id, 'Account', v1));
            DocGenDataRetriever.deferChildRelationship('Opportunities', 2);
            results.put('v2', DocGenDataRetriever.getRecordData(acc.Id, 'Account', v2));
            DocGenDataRetriever.deferChildRelationship('Deals', 2);
            results.put('v3', DocGenDataRetriever.getRecordData(acc.Id, 'Account', v3));
            List<Object> column = DocGenDataRetriever.loadDeferredChildColumn('Deals', 'Amount', null);
            System.assertEquals(2, column.size(), 'The column loader reads every deferred row');
        } finally {
            DocGenDataRetriever.clearDeferredChildRelationship();
        }
        Map<String, Object> ordinary = DocGenDataRetriever.getRecordData(acc.Id, 'Account', v1);
        Test.stopTest();

        for (String version : results.keySet()) {
            Map<String, Object> data = results.get(version);
            Object stand = version == 'v3' ? data.get('Deals') : data.get('Opportunities');
            System.assert(DocGenDataRetriever.isDeferredWrapper(stand), version + ' stands in a wrapper: ' + data);
            Map<String, Object> wrapper = (Map<String, Object>) stand;
            System.assertEquals(2, wrapper.get('totalSize'), version + ' keeps the row count');
            System.assertEquals(0, ((List<Object>) wrapper.get('records')).size(), version + ' loads no rows');
            Map<String, Object> contacts = (Map<String, Object>) data.get('Contacts');
            System.assertEquals(1, ((List<Object>) contacts.get('records')).size(), version + ' keeps other lists');
            System.assertEquals('Deferred Co', data.get('Name'), version + ' keeps parent fields');
        }
        Map<String, Object> loaded = (Map<String, Object>) ordinary.get('Opportunities');
        System.assert(!DocGenDataRetriever.isDeferredWrapper(loaded), 'Cleared: the next read loads normally');
        System.assertEquals(2, ((List<Object>) loaded.get('records')).size(), 'Rows loaded once cleared');
    }

    // ---------------------------------------------------------------------
    // PowerPoint
    // ---------------------------------------------------------------------

    @IsTest
    static void powerPointTableRowLoopIsLifted() {
        String rowExt =
            '<a:extLst><a:ext uri="{0D108BD9-81ED-4DB2-BD59-A6C34878D82A}">' +
            '<a16:rowId xmlns:a16="http://schemas.microsoft.com/office/drawing/2014/main" val="1"/>' +
            '</a:ext></a:extLst>';
        String table =
            '<a:tbl><a:tblGrid><a:gridCol w="100"/><a:gridCol w="100"/></a:tblGrid>' +
            '<a:tr h="10">' +
            cell('Name') +
            cell('Last') +
            '</a:tr>' +
            '<a:tr h="10">' +
            cell('{#Contacts}{FirstName}') +
            cell('{LastName}{/Contacts}') +
            rowExt +
            '</a:tr></a:tbl>';
        DocGen_Template__c tpl = templateWithFile(
            'PowerPoint',
            'Giant.pptx',
            buildPptx(
                slide(
                    '<p:graphicFrame><a:graphic><a:graphicData>' +
                        table +
                        '</a:graphicData></a:graphic></p:graphicFrame><p:sp><p:txBody><a:p><a:r><a:t>{Name}</a:t></a:r></a:p></p:txBody></p:sp>'
                )
            )
        );
        Account acc = TestDataFactory.getTestAccount();

        Test.startTest();
        Map<String, Object> parts = DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 4000);
        Test.stopTest();

        System.assertEquals(SLIDE, parts.get('giantEntryName'), 'The slide holding the loop is named');
        System.assertEquals(null, parts.get('giantStartRow'), 'Row numbers are an Excel concern only');
        String outSlide = ((Map<String, String>) parts.get('allXmlParts')).get(SLIDE);
        System.assertEquals(1, outSlide.countMatches(PLACEHOLDER), 'One placeholder: ' + outSlide);
        System.assert(outSlide.contains(acc.Name), 'Parent field merged in the shell: ' + outSlide);
        System.assert(outSlide.contains('<a:t>Name</a:t>'), 'Header row kept: ' + outSlide);

        String body = (String) parts.get('giantLoopBodyXml');
        System.assert(body.startsWith('<a:tr'), 'Body is the whole table row: ' + body);
        System.assert(body.contains('{FirstName}') && body.contains('{LastName}'), body);
        System.assert(!body.contains('{#Contacts}') && !body.contains('{/Contacts}'), body);
        System.assert(!body.contains('a16:rowId'), 'Per-row ids are dropped so clones stay valid: ' + body);
        System.assertEquals(
            null,
            parseXmlError(outSlide.replace(PLACEHOLDER, body + body)),
            'Two assembled rows are well-formed'
        );
    }

    @IsTest
    static void powerPointInlineLoopRepeatsTheSpanBetweenTheTags() {
        DocGen_Template__c tpl = templateWithFile(
            'PowerPoint',
            'Inline.pptx',
            buildPptx(
                slide(
                    '<p:sp><p:txBody><a:p><a:r><a:t>Team: {#Contacts}{FirstName}, {/Contacts}</a:t></a:r></a:p></p:txBody></p:sp>'
                )
            )
        );
        Account acc = TestDataFactory.getTestAccount();

        Test.startTest();
        Map<String, Object> parts = DocGenService.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 3000);
        Test.stopTest();

        System.assertEquals('{FirstName}, ', parts.get('giantLoopBodyXml'), 'Same span the sync path repeats');
        String outSlide = ((Map<String, String>) parts.get('allXmlParts')).get(SLIDE);
        System.assert(outSlide.contains('<a:t>Team: ' + PLACEHOLDER + '</a:t>'), outSlide);
    }

    // ---------------------------------------------------------------------
    // Controller
    // ---------------------------------------------------------------------

    @IsTest
    static void controllerSurfacesServiceErrors() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        Account acc = TestDataFactory.getTestAccount();
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenController.generateOfficePartsGiantQuery(tpl.Id, acc.Id, 'Contacts', 1048577);
        } catch (AuraHandledException e) {
            threw = e.getMessage().contains('1048576');
        }
        Test.stopTest();
        System.assert(threw, 'The service message reaches the runner');
    }

    // ---------------------------------------------------------------------
    // Fixtures
    // ---------------------------------------------------------------------

    private static DocGen_Template__c templateWithFile(String type, String fileName, Blob body) {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        tpl.Type__c = type;
        tpl.Output_Format__c = 'Native';
        tpl.Query_Config__c = 'Name';
        Database.update(tpl, AccessLevel.SYSTEM_MODE);
        ContentVersion cv = new ContentVersion(Title = fileName, PathOnClient = fileName, VersionData = body);
        insert cv;
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id].ContentDocumentId;
        insert new ContentDocumentLink(LinkedEntityId = tpl.Id, ContentDocumentId = docId, ShareType = 'V');
        return tpl;
    }

    private static Opportunity opp(Id accountId, String name, Decimal amount) {
        return new Opportunity(
            AccountId = accountId,
            Name = name,
            Amount = amount,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
    }

    private static String sst(List<String> values) {
        String xml =
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
            '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="' +
            values.size() +
            '" uniqueCount="' +
            values.size() +
            '">';
        for (String v : values) {
            xml += '<si><t>' + v + '</t></si>';
        }
        return xml + '</sst>';
    }

    private static String sheetOpen(String dimension) {
        return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">' +
            '<dimension ref="' +
            dimension +
            '"/><sheetData>';
    }

    private static Blob buildXlsx(String sharedStringsXml, String sheetXml) {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                    '<Default Extension="xml" ContentType="application/xml"/></Types>'
            )
        );
        zw.addEntry('_rels/.rels', Blob.valueOf(emptyRels()));
        zw.addEntry('xl/_rels/workbook.xml.rels', Blob.valueOf(emptyRels()));
        zw.addEntry('xl/sharedStrings.xml', Blob.valueOf(sharedStringsXml));
        zw.addEntry(SHEET, Blob.valueOf(sheetXml));
        return zw.getArchive();
    }

    private static Blob buildPptx(String slideXml) {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                    '<Default Extension="xml" ContentType="application/xml"/></Types>'
            )
        );
        zw.addEntry('_rels/.rels', Blob.valueOf(emptyRels()));
        zw.addEntry('ppt/_rels/presentation.xml.rels', Blob.valueOf(emptyRels()));
        zw.addEntry('ppt/slides/_rels/slide1.xml.rels', Blob.valueOf(emptyRels()));
        zw.addEntry(SLIDE, Blob.valueOf(slideXml));
        return zw.getArchive();
    }

    private static String emptyRels() {
        return '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>';
    }

    private static String slide(String spTreeContent) {
        return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
            '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" ' +
            'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">' +
            '<p:cSld><p:spTree>' +
            spTreeContent +
            '</p:spTree></p:cSld></p:sld>';
    }

    private static String cell(String text) {
        return '<a:tc><a:txBody><a:bodyPr/><a:p><a:r><a:t>' + text + '</a:t></a:r></a:p></a:txBody></a:tc>';
    }

    /** Returns the parser error message for malformed XML, or null when well-formed. */
    private static String parseXmlError(String xml) {
        try {
            XmlStreamReader r = new XmlStreamReader(xml);
            while (r.hasNext()) {
                r.next();
            }
            return null;
        } catch (Exception e) {
            return e.getMessage();
        }
    }
}
