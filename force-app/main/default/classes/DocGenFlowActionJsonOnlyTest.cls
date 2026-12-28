// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * #624 — Generate Document with JSON Data and no Record ID must keep the template's
 * own output: an Excel template saves a filled .xlsx (not an empty PDF), a Word
 * template a .docx or the PDF the override asks for, a PowerPoint template a .pptx.
 */
@IsTest
private class DocGenFlowActionJsonOnlyTest {
    private static final String JSON_DATA = '{"Name":"Atlas QA Customer","Phone":"555-0109"}';
    private static final String XML_HEAD = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
    private static final String PKG_RELS = 'http://schemas.openxmlformats.org/package/2006/relationships';
    private static final String DOC_RELS = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

    private static Blob docx() {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                XML_HEAD +
                    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                    '<Default Extension="xml" ContentType="application/xml"/>' +
                    '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>' +
                    '</Types>'
            )
        );
        zw.addEntry(
            '_rels/.rels',
            Blob.valueOf(
                XML_HEAD +
                    '<Relationships xmlns="' +
                    PKG_RELS +
                    '"><Relationship Id="rId1" Type="' +
                    DOC_RELS +
                    '/officeDocument" Target="word/document.xml"/></Relationships>'
            )
        );
        zw.addEntry(
            'word/_rels/document.xml.rels',
            Blob.valueOf(XML_HEAD + '<Relationships xmlns="' + PKG_RELS + '"></Relationships>')
        );
        zw.addEntry(
            'word/document.xml',
            Blob.valueOf(
                XML_HEAD +
                    '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>' +
                    '<w:p><w:r><w:t>Customer: {Name}</w:t></w:r></w:p><w:sectPr/></w:body></w:document>'
            )
        );
        return zw.getArchive();
    }

    private static Blob xlsx() {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                XML_HEAD +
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
                XML_HEAD +
                    '<Relationships xmlns="' +
                    PKG_RELS +
                    '"><Relationship Id="rId1" Type="' +
                    DOC_RELS +
                    '/officeDocument" Target="xl/workbook.xml"/></Relationships>'
            )
        );
        zw.addEntry(
            'xl/_rels/workbook.xml.rels',
            Blob.valueOf(
                XML_HEAD +
                    '<Relationships xmlns="' +
                    PKG_RELS +
                    '"><Relationship Id="rId1" Type="' +
                    DOC_RELS +
                    '/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
            )
        );
        zw.addEntry(
            'xl/workbook.xml',
            Blob.valueOf(
                XML_HEAD +
                    '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="' +
                    DOC_RELS +
                    '"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>'
            )
        );
        zw.addEntry(
            'xl/worksheets/sheet1.xml',
            Blob.valueOf(
                XML_HEAD +
                    '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>' +
                    '<row r="1"><c r="A1" t="inlineStr"><is><t>{Name}</t></is></c></row>' +
                    '</sheetData></worksheet>'
            )
        );
        return zw.getArchive();
    }

    private static Blob pptx() {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                XML_HEAD +
                    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                    '<Default Extension="xml" ContentType="application/xml"/></Types>'
            )
        );
        zw.addEntry('_rels/.rels', Blob.valueOf(XML_HEAD + '<Relationships xmlns="' + PKG_RELS + '"></Relationships>'));
        zw.addEntry(
            'ppt/slides/slide1.xml',
            Blob.valueOf(
                XML_HEAD +
                    '<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">' +
                    '<p:cSld><p:spTree><p:sp><p:txBody><a:p xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">' +
                    '<a:r><a:t>{Name}</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>'
            )
        );
        return zw.getArchive();
    }

    private static Id createTemplate(String type, String outputFormat, String fileName, Blob body) {
        DocGen_Template__c t = new DocGen_Template__c(
            Name = 'Issue624 ' + type,
            Type__c = type,
            Output_Format__c = outputFormat,
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name,Phone'
        );
        insert t;
        ContentVersion cv = new ContentVersion(
            Title = fileName,
            PathOnClient = fileName,
            VersionData = body,
            FirstPublishLocationId = t.Id
        );
        insert cv;
        insert new DocGen_Template_Version__c(
            Template__c = t.Id,
            Is_Active__c = true,
            Type__c = type,
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name,Phone',
            Content_Version_Id__c = cv.Id
        );
        return t.Id;
    }

    private static DocGenFlowAction.Response run(Id templateId, String outputFormatOverride) {
        DocGenFlowAction.Request req = new DocGenFlowAction.Request();
        req.templateId = templateId;
        req.jsonData = JSON_DATA;
        req.saveToRecord = false;
        req.outputFormatOverride = outputFormatOverride;
        return DocGenFlowAction.generateDocument(new List<DocGenFlowAction.Request>{ req })[0];
    }

    private static ContentVersion saved(DocGenFlowAction.Response res) {
        System.assertEquals(true, res.success, 'Error: ' + res.errorMessage);
        System.assertNotEquals(null, res.contentVersionId, 'Content Version ID is returned');
        ContentVersion cv = [
            SELECT PathOnClient, VersionData, ContentDocumentId
            FROM ContentVersion
            WHERE Id = :res.contentVersionId
        ];
        System.assertEquals(res.contentDocumentId, cv.ContentDocumentId, 'IDs belong to the same file');
        // Only the owning user's link: a JSON-only file is attached to no record.
        for (ContentDocumentLink link : [
            SELECT LinkedEntityId
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :cv.ContentDocumentId
        ]) {
            System.assertEquals(
                User.sObjectType,
                link.LinkedEntityId.getSObjectType(),
                'A JSON-only file is attached to no record, found ' + link.LinkedEntityId
            );
        }
        return cv;
    }

    private static String part(ContentVersion cv, String entry) {
        return new Compression.ZipReader(cv.VersionData).extract(entry).toString();
    }

    @IsTest
    static void excelJsonOnlySavesFilledWorkbook() {
        Id tpl = createTemplate('Excel', 'Native', 'book.xlsx', xlsx());
        Test.startTest();
        ContentVersion cv = saved(run(tpl, null));
        Test.stopTest();
        System.assert(cv.PathOnClient.endsWith('.xlsx'), 'Excel saves a workbook, got ' + cv.PathOnClient);
        System.assert(part(cv, 'xl/worksheets/sheet1.xml').contains('Atlas QA Customer'), 'The JSON value is merged');
    }

    @IsTest
    static void wordNativeJsonOnlySavesDocx() {
        Id tpl = createTemplate('Word', 'Native', 'letter.docx', docx());
        Test.startTest();
        ContentVersion cv = saved(run(tpl, null));
        Test.stopTest();
        System.assert(cv.PathOnClient.endsWith('.docx'), 'Native Word saves a .docx, got ' + cv.PathOnClient);
        System.assert(
            part(cv, 'word/document.xml').contains('Customer: Atlas QA Customer'),
            'The JSON value is merged'
        );
    }

    @IsTest
    static void wordOverridesAreHonouredWithoutARecord() {
        Id tpl = createTemplate('Word', 'PDF', 'letter.docx', docx());
        Test.startTest();
        ContentVersion asWord = saved(run(tpl, 'Word'));
        ContentVersion asPdf = saved(run(tpl, 'PDF'));
        Test.stopTest();
        System.assert(asWord.PathOnClient.endsWith('.docx'), 'Override Word gives a .docx, got ' + asWord.PathOnClient);
        System.assert(asPdf.PathOnClient.endsWith('.pdf'), 'Override PDF gives a PDF, got ' + asPdf.PathOnClient);
    }

    @IsTest
    static void powerPointJsonOnlySavesPptx() {
        Id tpl = createTemplate('PowerPoint', 'Native', 'deck.pptx', pptx());
        Test.startTest();
        ContentVersion cv = saved(run(tpl, null));
        Test.stopTest();
        System.assert(cv.PathOnClient.endsWith('.pptx'), 'PowerPoint saves a .pptx, got ' + cv.PathOnClient);
        System.assert(part(cv, 'ppt/slides/slide1.xml').contains('Atlas QA Customer'), 'The JSON value is merged');
    }

    @IsTest
    static void htmlJsonOnlyStillSavesPdf() {
        Id tpl = createTemplate(
            'HTML',
            'PDF',
            'page.html',
            Blob.valueOf('<html><body><p>Customer: {Name}</p></body></html>')
        );
        Test.startTest();
        ContentVersion cv = saved(run(tpl, null));
        Test.stopTest();
        System.assert(cv.PathOnClient.endsWith('.pdf'), 'HTML to PDF is unchanged, got ' + cv.PathOnClient);
    }

    @IsTest
    static void titleComesFromDocumentTitleThenData() {
        Id tpl = createTemplate('Excel', 'Native', 'book.xlsx', xlsx());
        DocGenFlowAction.Request named = new DocGenFlowAction.Request();
        named.templateId = tpl;
        named.jsonData = JSON_DATA;
        named.documentTitle = 'Dispatch Sheet';
        Test.startTest();
        ContentVersion withTitle = saved(
            DocGenFlowAction.generateDocument(new List<DocGenFlowAction.Request>{ named })[0]
        );
        ContentVersion fromData = saved(run(tpl, null));
        Test.stopTest();
        System.assertEquals('Dispatch Sheet.xlsx', withTitle.PathOnClient, 'Document Title names the file');
        System.assertEquals('Atlas QA Customer.xlsx', fromData.PathOnClient, 'Otherwise the data Name does');
    }

    @IsTest
    static void excelJsonOnlyAddsNewVersionOfExistingFile() {
        Id tpl = createTemplate('Excel', 'Native', 'book.xlsx', xlsx());
        ContentVersion existing = new ContentVersion(
            Title = 'Dispatch',
            PathOnClient = 'Dispatch.xlsx',
            VersionData = Blob.valueOf('old')
        );
        insert existing;
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :existing.Id].ContentDocumentId;

        DocGenFlowAction.Request req = new DocGenFlowAction.Request();
        req.templateId = tpl;
        req.jsonData = JSON_DATA;
        req.saveAsNewVersionOf = docId;
        Test.startTest();
        DocGenFlowAction.Response res = DocGenFlowAction.generateDocument(new List<DocGenFlowAction.Request>{ req })[0];
        Test.stopTest();

        System.assertEquals(true, res.success, 'Error: ' + res.errorMessage);
        System.assertEquals(docId, res.contentDocumentId, 'Saved as a version of the existing file');
        System.assertEquals(2, [SELECT COUNT() FROM ContentVersion WHERE ContentDocumentId = :docId]);
        ContentVersion latest = [
            SELECT Id, PathOnClient
            FROM ContentVersion
            WHERE ContentDocumentId = :docId AND IsLatest = TRUE
        ];
        System.assertEquals(latest.Id, res.contentVersionId, 'Content Version ID is the new version');
        System.assert(latest.PathOnClient.endsWith('.xlsx'), 'The new version is a workbook: ' + latest.PathOnClient);
    }
}
