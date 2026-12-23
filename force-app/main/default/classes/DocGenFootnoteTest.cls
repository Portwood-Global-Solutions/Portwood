/**
 * #661 — Word footnotes and endnotes in Word-to-PDF output. The reference used to
 * vanish from the body and the note text never reached the PDF.
 */
@IsTest
private class DocGenFootnoteTest {
    private static final String W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';
    private static final String FEE = 'Weekend delivery carries a separate fee.';

    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    private static String reference(String kind, String id) {
        return '<w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr><w:' +
            kind +
            'Reference w:id="' +
            id +
            '"/></w:r>';
    }

    private static String document(String body) {
        return '<w:document ' + W + '><w:body>' + body + '</w:body></w:document>';
    }

    private static String notesPart(String kind, Map<String, String> textById) {
        String xml =
            '<w:' +
            kind +
            's ' +
            W +
            '>' +
            '<w:' +
            kind +
            ' w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:' +
            kind +
            '>' +
            '<w:' +
            kind +
            ' w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:' +
            kind +
            '>';
        for (String id : textById.keySet()) {
            xml +=
                '<w:' +
                kind +
                ' w:id="' +
                id +
                '"><w:p><w:r><w:' +
                kind +
                'Ref/></w:r>' +
                '<w:r><w:t xml:space="preserve"> ' +
                textById.get(id) +
                '</w:t></w:r></w:p></w:' +
                kind +
                '>';
        }
        return xml + '</w:' + kind + 's>';
    }

    private static String render(String documentXml, String footnotesXml, String endnotesXml) {
        String combined = documentXml;
        if (footnotesXml != null) {
            combined += '<!-- DOCGEN_FOOTNOTES_START -->' + footnotesXml + '<!-- DOCGEN_FOOTNOTES_END -->';
        }
        if (endnotesXml != null) {
            combined += '<!-- DOCGEN_ENDNOTES_START -->' + endnotesXml + '<!-- DOCGEN_ENDNOTES_END -->';
        }
        return DocGenHtmlRenderer.convertToHtml(combined, new Map<String, String>());
    }

    @IsTest
    static void footnoteReferenceAndTextReachThePdf() {
        String html = render(
            document(
                '<w:p><w:r><w:t>Your service renewal includes one delivery at no charge.</w:t></w:r>' +
                    reference('footnote', '1') +
                    '</w:p>' +
                    '<w:p><w:r><w:t>We look forward to serving you.</w:t></w:r></w:p>'
            ),
            notesPart('footnote', new Map<String, String>{ '1' => FEE }),
            null
        );

        Assert.isTrue(
            html.contains('no charge.</span><sup>1</sup>') || html.contains('no charge.<sup>1</sup>'),
            'The reference number should follow the offer: ' + html
        );
        Integer feeAt = html.indexOf(FEE);
        Assert.isTrue(feeAt > html.indexOf('We look forward'), 'The note text should follow the body');
        Assert.isTrue(html.contains('class="docgen-footnotes"'), 'The notes should sit in their own block');
        Assert.isTrue(
            html.substring(html.indexOf('class="docgen-footnotes"'), feeAt).contains('<sup>1</sup>'),
            'The note should carry its number'
        );
    }

    @IsTest
    static void footnotesAreNumberedInReferenceOrder() {
        // Word ids need not match the reading order; the numbers do.
        String html = render(
            document(
                '<w:p><w:r><w:t>First</w:t></w:r>' +
                    reference('footnote', '7') +
                    '</w:p>' +
                    '<w:p><w:r><w:t>Second</w:t></w:r>' +
                    reference('footnote', '3') +
                    '</w:p>'
            ),
            notesPart('footnote', new Map<String, String>{ '3' => 'Note for second', '7' => 'Note for first' }),
            null
        );

        Assert.isTrue(html.indexOf('First') < html.indexOf('<sup>1</sup>'), 'First reference is 1');
        Assert.isTrue(html.indexOf('Note for first') < html.indexOf('Note for second'), 'Notes follow reference order');
        String notes = html.substring(html.indexOf('class="docgen-footnotes"'));
        Assert.isTrue(notes.indexOf('<sup>2</sup>') > notes.indexOf('Note for first'), 'Second note is numbered 2');
        Assert.isFalse(html.contains('<w:separator'), 'Separator notes are not rendered');
    }

    @IsTest
    static void unreferencedNotesAreLeftOut() {
        String html = render(
            document('<w:p><w:r><w:t>Body only</w:t></w:r></w:p>'),
            notesPart('footnote', new Map<String, String>{ '1' => 'Orphan note' }),
            null
        );

        Assert.isFalse(html.contains('Orphan note'), 'A note nobody references stays out');
        Assert.isFalse(html.contains('docgen-footnotes'), 'No empty notes block');
    }

    @IsTest
    static void endnotesFollowFootnotesWithRomanNumbers() {
        String html = render(
            document(
                '<w:p><w:r><w:t>Offer</w:t></w:r>' +
                    reference('footnote', '1') +
                    '<w:r><w:t> and terms</w:t></w:r>' +
                    reference('endnote', '1') +
                    '</w:p>'
            ),
            notesPart('footnote', new Map<String, String>{ '1' => 'Foot text' }),
            notesPart('endnote', new Map<String, String>{ '1' => 'End text' })
        );

        Assert.isTrue(html.contains('<sup>i</sup>'), 'Endnotes use Word\'s default lower roman: ' + html);
        Assert.isTrue(html.indexOf('Foot text') < html.indexOf('End text'), 'Endnotes come after footnotes');
        Assert.isTrue(html.contains('class="docgen-endnotes"'), 'Endnotes have their own block');
    }

    @IsTest
    static void documentNumberFormatIsHonoured() {
        String html = render(
            document(
                '<w:p><w:r><w:t>Offer</w:t></w:r>' +
                    reference('footnote', '1') +
                    '</w:p>' +
                    '<w:sectPr><w:footnotePr><w:numFmt w:val="upperLetter"/></w:footnotePr></w:sectPr>'
            ),
            notesPart('footnote', new Map<String, String>{ '1' => 'Lettered note' }),
            null
        );

        Assert.isTrue(html.contains('<sup>A</sup>'), 'The footnote number format from the section is used: ' + html);
    }

    @IsTest
    static void customMarkKeepsTheAuthorsSymbol() {
        String html = render(
            document(
                '<w:p><w:r><w:t>Offer</w:t></w:r>' +
                '<w:r><w:footnoteReference w:customMarkFollows="1" w:id="1"/><w:t>*</w:t></w:r></w:p>'
            ),
            '<w:footnotes ' +
                W +
                '><w:footnote w:id="1"><w:p><w:r><w:t>* Custom marked note</w:t></w:r></w:p></w:footnote></w:footnotes>',
            null
        );

        Assert.isFalse(html.contains('<sup>1</sup>'), 'A custom mark gets no number');
        Assert.isTrue(html.contains('* Custom marked note'), 'The note itself is still rendered');
    }

    @IsTest
    static void referenceWithoutItsNoteRendersNothingExtra() {
        String html = render(
            document('<w:p><w:r><w:t>Offer</w:t></w:r>' + reference('footnote', '1') + '</w:p>'),
            null,
            null
        );

        Assert.isFalse(html.contains('<sup>'), 'No dangling number when the note text is unavailable');
        Assert.isTrue(html.contains('Offer'), 'Body still renders');
    }

    @IsTest
    static void noteNumberFormats() {
        Assert.areEqual('iv', DocGenHtmlRenderer.formatNoteNumber(4, 'lowerRoman'));
        Assert.areEqual('XIV', DocGenHtmlRenderer.formatNoteNumber(14, 'upperRoman'));
        Assert.areEqual('b', DocGenHtmlRenderer.formatNoteNumber(2, 'lowerLetter'));
        Assert.areEqual('aa', DocGenHtmlRenderer.formatNoteNumber(27, 'lowerLetter'));
        Assert.areEqual('3', DocGenHtmlRenderer.formatNoteNumber(3, 'chicago'));
    }

    @IsTest
    static void notesPartsAreRecognised() {
        Assert.isTrue(DocGenService.isWordNotesPart('word/footnotes.xml'));
        Assert.isTrue(DocGenService.isWordNotesPart('word/endnotes.xml'));
        Assert.isFalse(DocGenService.isWordNotesPart('word/document.xml'));

        String withRef = document('<w:p>' + reference('footnote', '1') + '</w:p>');
        Assert.isTrue(
            DocGenService.preDecomposedPartsMissNotes(new Map<String, String>{ 'word__document.xml' => withRef }),
            'Parts saved before #661 lack the footnotes part'
        );
        Assert.isFalse(
            DocGenService.preDecomposedPartsMissNotes(
                new Map<String, String>{ 'word__document.xml' => withRef, 'word__footnotes.xml' => '<w:footnotes/>' }
            ),
            'Parts saved with the footnotes part are complete'
        );
        Assert.isFalse(
            DocGenService.preDecomposedPartsMissNotes(new Map<String, String>{ 'word__document.xml' => document('') }),
            'Documents without notes never fall back'
        );
    }

    private static ContentVersion createDocxWithFootnote(Id templateId) {
        Compression.ZipWriter zw = new Compression.ZipWriter();
        zw.addEntry(
            '[Content_Types].xml',
            Blob.valueOf(
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
                    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">' +
                    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>' +
                    '<Default Extension="xml" ContentType="application/xml"/>' +
                    '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>' +
                    '<Override PartName="/word/footnotes.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"/>' +
                    '</Types>'
            )
        );
        zw.addEntry(
            '_rels/.rels',
            Blob.valueOf(
                '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
                    '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>' +
                    '</Relationships>'
            )
        );
        zw.addEntry(
            'word/_rels/document.xml.rels',
            Blob.valueOf(
                '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
                    '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footnotes" Target="footnotes.xml"/>' +
                    '</Relationships>'
            )
        );
        zw.addEntry(
            'word/document.xml',
            Blob.valueOf(
                document('<w:p><w:r><w:t>Renewal for {Name}</w:t></w:r>' + reference('footnote', '1') + '</w:p>')
            )
        );
        // The note carries a merge tag, so it must be merged like a header.
        zw.addEntry(
            'word/footnotes.xml',
            Blob.valueOf(notesPart('footnote', new Map<String, String>{ '1' => 'Fee applies to {Name}.' }))
        );
        ContentVersion cv = new ContentVersion(
            Title = 'FootnoteDocx',
            PathOnClient = 'FootnoteDocx.docx',
            VersionData = zw.getArchive()
        );
        insert cv;
        Id conDocId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id].ContentDocumentId;
        insert new ContentDocumentLink(LinkedEntityId = templateId, ContentDocumentId = conDocId, ShareType = 'V');
        return cv;
    }

    @IsTest
    static void generatedPdfCarriesTheMergedFootnote() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        Account acc = TestDataFactory.getTestAccount();
        createDocxWithFootnote(tpl.Id);

        Test.startTest();
        String source = DocGenService.pdfSourceXmlForTest(tpl.Id, acc.Id);
        Test.stopTest();

        Assert.isTrue(
            source.contains('<!-- DOCGEN_FOOTNOTES_START -->'),
            'The footnotes part reaches the PDF renderer'
        );
        String html = DocGenHtmlRenderer.convertToHtml(source, new Map<String, String>());
        Assert.isTrue(html.contains('<sup>1</sup>'), 'The reference number is in the PDF HTML: ' + html);
        Assert.isTrue(
            html.contains('Fee applies to ' + acc.Name + '.'),
            'The footnote is in the PDF with its tag merged'
        );
    }

    @IsTest
    static void generatedWordFileMergesTheFootnote() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        Account acc = TestDataFactory.getTestAccount();
        createDocxWithFootnote(tpl.Id);

        Test.startTest();
        Map<String, Object> result = DocGenService.processDocument(tpl.Id, acc.Id, null, 'Word');
        Test.stopTest();

        Compression.ZipReader reader = new Compression.ZipReader((Blob) result.get('blob'));
        String footnotesXml = reader.extract('word/footnotes.xml').toString();
        Assert.isTrue(
            footnotesXml.contains('Fee applies to ' + acc.Name + '.'),
            'The Word output merges tags in footnotes: ' + footnotesXml
        );
    }

    @IsTest
    static void templateSaveKeepsTheFootnotesPart() {
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        ContentVersion cv = createDocxWithFootnote(tpl.Id);
        DocGen_Template_Version__c ver = new DocGen_Template_Version__c(
            Template__c = tpl.Id,
            Content_Version_Id__c = cv.Id,
            Is_Active__c = true,
            Type__c = 'Word',
            Base_Object_API__c = 'Account'
        );
        Database.insert(ver, AccessLevel.SYSTEM_MODE);

        Test.startTest();
        DocGenService.extractAndSaveTemplateImages(tpl.Id, ver.Id);
        Test.stopTest();

        String title = 'docgen_tmpl_xml_' + ver.Id + '_word__footnotes.xml';
        Assert.areEqual(
            1,
            [SELECT COUNT() FROM ContentVersion WHERE Title = :title],
            'The footnotes part is saved for PDF generation'
        );
    }
}
