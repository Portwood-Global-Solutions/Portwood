/**
 * #718 — HTML output: an HTML or Canvas template set to Output Format = HTML
 * hands over the merged .html file instead of a PDF, and every path that would
 * save, bulk-produce or giant-query such a template refuses by name.
 */
@IsTest
private class DocGenHtmlOutputTest {
    private static final String IMAGE_CV_PATH = '/sfc/servlet.shepherd/version/download/068000000000001AAA';

    @TestSetup
    static void setup() {
        insert new Account(Name = 'HTMLOut Co', Industry = 'Technology');
    }

    private static Account account() {
        return [SELECT Id, Name FROM Account WHERE Name = 'HTMLOut Co' LIMIT 1];
    }

    private static Id createTemplate(String type, String outputFormat, Boolean lockFormat) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'HTMLOut ' + type + ' ' + outputFormat,
            Type__c = type,
            Output_Format__c = outputFormat,
            Lock_Output_Format__c = lockFormat,
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name, Industry'
        );
        insert tmpl;

        String body =
            '<html><head><style>.hero{background:url(/resource/hero.png)}</style></head>' +
            '<body><h1 class="hero">{Name}</h1><p>{Industry}</p>' +
            '<img src="' +
            IMAGE_CV_PATH +
            '" alt="logo"/>' +
            '<a href="https://example.com/terms">Terms</a></body></html>';
        ContentVersion cv = new ContentVersion(
            Title = tmpl.Name + ' Body',
            PathOnClient = 'body.html',
            VersionData = Blob.valueOf(body),
            FirstPublishLocationId = tmpl.Id
        );
        insert cv;

        insert new DocGen_Template_Version__c(
            Template__c = tmpl.Id,
            Content_Version_Id__c = cv.Id,
            Is_Active__c = true,
            Output_Format__c = outputFormat
        );
        return tmpl.Id;
    }

    private static String decode(Map<String, Object> result) {
        return EncodingUtil.base64Decode((String) result.get('base64')).toString();
    }

    @IsTest
    static void htmlTemplateDownloadsMergedHtmlWithoutRenderingPdf() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        DocGenService.lastRenderedHtml = null;

        Test.startTest();
        Map<String, Object> result = DocGenController.generateHtmlDocument(tmplId, account().Id, null, null);
        Test.stopTest();

        String html = decode(result);
        Assert.areEqual('HTMLOut Co', result.get('title'), 'title falls back to the record Name');
        Assert.isTrue(html.contains('>HTMLOut Co</h1>'), 'body merge tag resolved: ' + html);
        Assert.isTrue(html.contains('Technology'), 'second merge tag resolved');
        Assert.isFalse(html.contains('{Name}') || html.contains('{Industry}'), 'no merge tag left unresolved');
        Assert.isNull(DocGenService.lastRenderedHtml, 'the HTML path never calls Blob.toPdf');
    }

    @IsTest
    static void downloadedHtmlUsesAbsoluteSalesforceUrls() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        String org = URL.getOrgDomainUrl().toExternalForm();

        Test.startTest();
        String html = decode(DocGenController.generateHtmlDocument(tmplId, account().Id, null, null));
        Test.stopTest();

        Assert.isTrue(html.contains('src="' + org + IMAGE_CV_PATH + '"'), 'image made absolute: ' + html);
        Assert.isFalse(html.contains('src="' + IMAGE_CV_PATH), 'no relative image left behind');
        Assert.isTrue(html.contains('url(' + org + '/resource/hero.png)'), 'CSS url() made absolute');
        Assert.isTrue(html.contains('href="https://example.com/terms"'), 'absolute links untouched');
    }

    @IsTest
    static void canvasTemplateDownloadsMergedHtml() {
        Id tmplId = createTemplate('Canvas', 'HTML', false);

        Test.startTest();
        String html = decode(DocGenController.generateHtmlDocument(tmplId, account().Id, null, null));
        Test.stopTest();

        Assert.isTrue(html.contains('HTMLOut Co'), 'Canvas renders through the HTML path: ' + html);
    }

    @IsTest
    static void pdfOutputIsUnchanged() {
        Id tmplId = createTemplate('HTML', 'PDF', false);

        Test.startTest();
        Map<String, Object> result = DocGenService.generatePdfBlob(tmplId, account().Id);
        Test.stopTest();

        Assert.isNotNull(result.get('blob'), 'PDF still produced');
        String rendered = DocGenService.lastRenderedHtml;
        Assert.isTrue(rendered.contains('src="' + IMAGE_CV_PATH + '"'), 'PDF keeps relative image URLs: ' + rendered);
        Assert.isFalse(rendered.contains(URL.getOrgDomainUrl().toExternalForm()), 'nothing absolutized for the PDF');
    }

    @IsTest
    static void pdfOutputTemplateIsNotDownloadedAsHtml() {
        Id tmplId = createTemplate('HTML', 'PDF', false);
        String message;
        Test.startTest();
        try {
            DocGenController.generateHtmlDocument(tmplId, account().Id, null, null);
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();
        Assert.isTrue(message != null && message.contains('set to PDF output'), 'explains the format: ' + message);
    }

    @IsTest
    static void savingTheDocumentRefusesHtmlOutput() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        Id accountId = account().Id;
        String message;
        Test.startTest();
        try {
            DocGenService.generateDocument(tmplId, accountId);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Test.stopTest();
        Assert.areEqual(DocGenService.HTML_OUTPUT_ONLY_MESSAGE, message, 'Flow, button and bulk refuse by name');
        Assert.areEqual(
            0,
            [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :accountId],
            'no file was quietly saved as a PDF'
        );
    }

    @IsTest
    static void processDocumentRefusesHtmlOutput() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        String message;
        try {
            DocGenService.processDocument(tmplId, account().Id, null);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Assert.areEqual(DocGenService.HTML_OUTPUT_ONLY_MESSAGE, message, 'processDocument refuses too');
    }

    @IsTest
    static void explicitPdfOverrideStillProducesPdf() {
        Id tmplId = createTemplate('HTML', 'HTML', false);

        Test.startTest();
        Id docId = DocGenService.generateDocument(tmplId, account().Id, 'PDF');
        Test.stopTest();

        Assert.isNotNull(docId, 'a caller that asks for PDF by name still gets one');
    }

    @IsTest
    static void lockedPdfTemplateRefusesHtmlOverride() {
        Id tmplId = createTemplate('HTML', 'PDF', true);
        String message;
        try {
            DocGenService.generateDocument(tmplId, account().Id, 'HTML');
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Assert.isTrue(message != null && message.contains('locks its output format'), 'lock wins: ' + message);
    }

    @IsTest
    static void htmlOverrideIsOnlyForHtmlBackedTypes() {
        DocGen_Template__c word = new DocGen_Template__c(
            Name = 'HTMLOut Word',
            Type__c = 'Word',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account'
        );
        DocGen_Template__c fillable = new DocGen_Template__c(
            Name = 'HTMLOut Fillable',
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account'
        );
        insert new List<DocGen_Template__c>{ word, fillable };

        String wordMessage;
        try {
            DocGenService.validateOutputFormatOverride(word.Id, 'HTML');
        } catch (DocGenException e) {
            wordMessage = e.getMessage();
        }
        Assert.areEqual(DocGenService.HTML_OUTPUT_TYPES_MESSAGE, wordMessage, 'Word cannot output HTML');

        String fillableMessage;
        try {
            DocGenService.validateOutputFormatOverride(fillable.Id, 'HTML');
        } catch (DocGenException e) {
            fillableMessage = e.getMessage();
        }
        Assert.isNotNull(fillableMessage, 'a fillable PDF cannot output HTML');

        Id htmlId = createTemplate('HTML', 'PDF', false);
        DocGenService.validateOutputFormatOverride(htmlId, 'HTML');
        Assert.isTrue(true, 'an unlocked HTML template accepts the HTML override');
    }

    @IsTest
    static void combinedPdfBulkRefusesHtmlOutput() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        String message;
        try {
            DocGenService.generateHtmlForRecord(tmplId, account().Id, null);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Assert.areEqual(DocGenService.HTML_OUTPUT_ONLY_MESSAGE, message, 'Combined PDF does not quietly make a PDF');
    }

    @IsTest
    static void bulkSubmitRefusesHtmlOutputBeforeCreatingAJob() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        String message;
        Test.startTest();
        try {
            DocGenBulkController.submitJobInternal(tmplId, null, 'HTML bulk', false, 1, false);
        } catch (DocGenException e) {
            message = e.getMessage();
        }
        Test.stopTest();
        Assert.isTrue(
            message != null && message.contains(DocGenService.HTML_OUTPUT_ONLY_MESSAGE),
            'bulk refuses at submit: ' + message
        );
        Assert.areEqual(0, [SELECT COUNT() FROM DocGen_Job__c], 'no job was created');
    }

    @IsTest
    static void giantQueryRefusesHtmlOutput() {
        Id tmplId = createTemplate('HTML', 'HTML', false);
        String message;
        try {
            DocGenController.generateDocumentGiantQuery(tmplId, account().Id);
        } catch (Exception e) {
            message = e.getMessage();
        }
        Assert.isTrue(
            message != null && message.contains(DocGenService.HTML_OUTPUT_ONLY_MESSAGE),
            'giant query refuses: ' + message
        );
    }

    @IsTest
    static void saveTemplateAcceptsHtmlOnlyForHtmlBackedTypes() {
        Id htmlId = createTemplate('HTML', 'PDF', false);
        DocGenController.saveTemplate(
            new Map<String, Object>{
                'Id' => htmlId,
                'Name' => 'HTMLOut saved',
                'Type__c' => 'HTML',
                'Base_Object_API__c' => 'Account',
                'Query_Config__c' => 'Name',
                'Output_Format__c' => 'HTML'
            },
            false,
            null
        );
        Assert.areEqual(
            'HTML',
            [SELECT Output_Format__c FROM DocGen_Template__c WHERE Id = :htmlId].Output_Format__c,
            'an HTML template can be set to HTML output'
        );

        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'HTMLOut Word save',
            Type__c = 'Word',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account'
        );
        insert tpl;
        String message;
        try {
            DocGenController.saveTemplate(
                new Map<String, Object>{
                    'Id' => tpl.Id,
                    'Name' => tpl.Name,
                    'Type__c' => 'Word',
                    'Base_Object_API__c' => 'Account',
                    'Query_Config__c' => 'Name',
                    'Output_Format__c' => 'HTML'
                },
                false,
                null
            );
        } catch (Exception e) {
            message = e.getMessage();
        }
        Assert.isTrue(
            message != null && message.contains('Only HTML and Canvas templates'),
            'a Word template is refused: ' + message
        );
    }

    @IsTest
    static void absolutizeLeavesNonRootRelativeUrlsAlone() {
        String base = 'https://acme.my.salesforce.com';
        String input =
            '<img src="/a.png"><a href=\'/b\'>b</a><div style="background:url(/c.png)"></div>' +
            '<style>.x{background:url("/d.png")}</style>' +
            '<img src="https://cdn.example.com/e.png"><img src="//cdn.example.com/f.png">' +
            '<img src="data:image/png;base64,AAAA"><a href="#top">top</a><img src="g.png">';

        String out = DocGenService.absolutizeSalesforceUrls(input, base + '/');

        Assert.isTrue(out.contains('src="' + base + '/a.png"'), 'src');
        Assert.isTrue(out.contains('href=\'' + base + '/b\''), 'single-quoted href');
        Assert.isTrue(out.contains('url(' + base + '/c.png)'), 'bare url()');
        Assert.isTrue(out.contains('url("' + base + '/d.png")'), 'quoted url()');
        Assert.isTrue(out.contains('src="https://cdn.example.com/e.png"'), 'absolute untouched');
        Assert.isTrue(out.contains('src="//cdn.example.com/f.png"'), 'protocol-relative untouched');
        Assert.isTrue(out.contains('src="data:image/png;base64,AAAA"'), 'data URI untouched');
        Assert.isTrue(out.contains('href="#top"'), 'fragment untouched');
        Assert.isTrue(out.contains('src="g.png"'), 'document-relative untouched');
        Assert.isNull(DocGenService.absolutizeSalesforceUrls(null, base), 'null in, null out');
    }
}
