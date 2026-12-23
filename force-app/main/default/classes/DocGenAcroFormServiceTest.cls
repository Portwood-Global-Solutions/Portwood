@IsTest
private class DocGenAcroFormServiceTest {
    @IsTest
    static void fillsSimpleTextFieldsWithIncrementalUpdate() {
        Blob pdf = Blob.valueOf(simpleAcroFormPdf());
        Map<String, Object> data = new Map<String, Object>{
            'Name' => 'Ada (Pilot) \\ One',
            'Owner' => new Map<String, Object>{ 'Email' => 'ada@example.com' }
        };

        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, data);

        System.assert(filled.size() > pdf.size(), 'Filled PDF should append an incremental update');
        System.assert(
            blobContains(filled, '/NeedAppearances true'),
            'AcroForm should ask readers to regenerate appearances'
        );
        System.assert(
            blobContains(filled, '/V (Ada \\(Pilot\\) \\\\ One)'),
            'Name field value should be escaped and filled'
        );
        System.assert(
            blobContains(filled, '/V (ada@example.com)'),
            'Nested field path should resolve from template data'
        );
        System.assert(blobContains(filled, '/Prev 0'), 'Incremental update should point back to the original xref');
    }

    @IsTest
    static void fillsAccentedTextFieldsWithPdfDocEncoding() {
        Blob pdf = Blob.valueOf(simpleAcroFormPdf());
        String arvore = 'Poda de ' + String.fromCharArray(new List<Integer>{ 193 }) + 'rvore';
        String solicitacao =
            'Solicita' +
            String.fromCharArray(new List<Integer>{ 231 }) +
            String.fromCharArray(new List<Integer>{ 227 }) +
            'o';
        Map<String, Object> data = new Map<String, Object>{
            'Name' => arvore,
            'Owner' => new Map<String, Object>{ 'Email' => solicitacao }
        };

        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, data);
        String filledHex = EncodingUtil.convertToHex(filled).toLowerCase();

        System.assert(filled.size() > pdf.size(), 'Accented values should still append an incremental update');
        System.assert(
            filledHex.contains(
                EncodingUtil.convertToHex(
                        Blob.valueOf('/V <FEFF0050006F00640061002000640065002000C100720076006F00720065>')
                    )
                    .toLowerCase()
            ),
            'Accented field value should be written as UTF-16BE PDF text, not UTF-8 text'
        );
        System.assert(
            filledHex.contains(EncodingUtil.convertToHex(Blob.valueOf('00E7')).toLowerCase()) &&
            filledHex.contains(EncodingUtil.convertToHex(Blob.valueOf('00E3')).toLowerCase()),
            'Portuguese cedilla/tilde characters should be preserved in the PDF field value'
        );
    }

    @IsTest
    static void returnsOriginalWhenNoMappedFieldsResolve() {
        Blob pdf = Blob.valueOf(simpleAcroFormPdf());

        Blob out = DocGenAcroFormService.fillPdfTemplate(pdf, new Map<String, Object>{ 'Other' => 'Ignored' });

        System.assertEquals(pdf.size(), out.size(), 'Unmapped AcroForm should remain unchanged');
    }

    @IsTest
    static void inspectsFillableFieldNames() {
        String fields = DocGenAcroFormService.inspectFillableFields(Blob.valueOf(simpleAcroFormPdf()));

        System.assertEquals('Name,Owner.Email', fields);
    }

    @IsTest
    static void fillsRecursiveFieldTree() {
        Blob pdf = Blob.valueOf(recursiveAcroFormPdf());

        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, new Map<String, Object>{ 'Name' => 'Recursive Ada' });

        System.assert(filled.size() > pdf.size(), 'Nested field should be filled through /Kids traversal');
        System.assert(blobContains(filled, '/V (Recursive Ada)'), 'Terminal child field should receive the value');
    }

    @IsTest
    static void fillsButtonFieldsWithNameValuesAndAppearanceState() {
        Blob pdf = Blob.valueOf(buttonAcroFormPdf());

        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, new Map<String, Object>{ 'Approved__c' => true });

        System.assert(filled.size() > pdf.size(), 'Checked button field should append an incremental update');
        System.assert(blobContains(filled, '/V /Yes'), 'Button value should use a PDF name, not a text literal');
        System.assert(blobContains(filled, '/AS /Yes'), 'Widget appearance state should be checked');
    }

    @IsTest
    static void appendsXrefStreamWhenSourceUsesXrefStream() {
        Blob pdf = Blob.valueOf(xrefStreamMarkedAcroFormPdf());

        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, new Map<String, Object>{ 'Name' => 'Stream Ada' });

        System.assert(filled.size() > pdf.size(), 'XRef-stream PDFs should still receive an incremental update');
        System.assert(blobContains(filled, '/Type /XRef'), 'Incremental update should use an xref stream');
        System.assert(blobContains(filled, '/V (Stream Ada)'), 'Field should be filled before xref-stream append');
    }

    @IsTest
    static void updatesXfaDatasetNodes() {
        String selfClosing = '<xfa:datasets><f1_01\n/><f1_02/></xfa:datasets>';
        String updatedSelfClosing = DocGenAcroFormService.withXfaFieldValue(selfClosing, 'f1_01', 'Ada & Co <Pilot>');

        System.assert(
            updatedSelfClosing.contains('<f1_01>Ada &amp; Co &lt;Pilot&gt;</f1_01>'),
            'XFA self-closing data node should be expanded with escaped text'
        );

        String paired = '<xfa:datasets><f1_01>Old</f1_01></xfa:datasets>';
        String updatedPaired = DocGenAcroFormService.withXfaFieldValue(paired, 'f1_01', 'New');

        System.assert(updatedPaired.contains('<f1_01>New</f1_01>'), 'Existing XFA data node value should be replaced');

        String accented = 'Poda de ' + String.fromCharArray(new List<Integer>{ 193 }) + 'rvore';
        String updatedAccented = DocGenAcroFormService.withXfaFieldValue(paired, 'f1_01', accented);

        System.assert(
            updatedAccented.contains('<f1_01>Poda de &#193;rvore</f1_01>'),
            'XFA XML should use numeric character references for accented values'
        );
    }

    @IsTest
    static void fillsFromSavedSnapshotAndUpdatesXfaDatasets() {
        DocGen_Template__c template = new DocGen_Template__c(
            Name = 'PDF Snapshot Render Test',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name'
        );
        insert template;

        DocGen_Template_Version__c version = new DocGen_Template_Version__c(
            Template__c = template.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        insert version;

        insert new ContentVersion(
            Title = 'docgen_tmpl_pdf_' + String.valueOf(version.Id) + '_acroform',
            PathOnClient = 'snapshot.json',
            VersionData = Blob.valueOf(simpleSnapshotJson()),
            IsMajorVersion = true
        );

        Blob pdf = Blob.valueOf(snapshotBackedXfaPdf());
        String arvore = 'Poda de ' + String.fromCharArray(new List<Integer>{ 193 }) + 'rvore';
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'Name' => arvore },
            template.Id
        );
        String filledHex = EncodingUtil.convertToHex(filled).toLowerCase();

        System.assert(filled.size() > pdf.size(), 'Saved snapshot should drive an incremental PDF update');
        System.assert(
            filledHex.contains(
                EncodingUtil.convertToHex(
                        Blob.valueOf('/V <FEFF0050006F00640061002000640065002000C100720076006F00720065>')
                    )
                    .toLowerCase()
            ),
            'Snapshot-mapped field value should be stored as UTF-16BE PDF text'
        );
        System.assert(
            filledHex.contains(
                EncodingUtil.convertToHex(Blob.valueOf(' Td <506F646120646520C172766F7265> Tj ')).toLowerCase()
            ),
            'Visible appearance text should use single-byte PDF font bytes for Latin accents'
        );
        System.assert(
            filledHex.contains(EncodingUtil.convertToHex(Blob.valueOf('<f1_01>')).toLowerCase()),
            'XFA datasets packet should be updated alongside AcroForm value'
        );
        System.assert(
            filledHex.contains(EncodingUtil.convertToHex(Blob.valueOf('Poda de &#193;rvore')).toLowerCase()),
            'XFA datasets packet should avoid raw UTF-8 accented bytes'
        );
    }

    @IsTest
    static void fillsSnapshotWithSeparateWidgetsAndButtonAppearances() {
        DocGen_Template__c template = new DocGen_Template__c(
            Name = 'PDF Widget Snapshot Render Test',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name,Approved__c'
        );
        insert template;

        DocGen_Template_Version__c version = new DocGen_Template_Version__c(
            Template__c = template.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        insert version;

        insert new ContentVersion(
            Title = 'docgen_tmpl_pdf_' + String.valueOf(version.Id) + '_acroform',
            PathOnClient = 'snapshot.json',
            VersionData = Blob.valueOf(widgetSnapshotJson()),
            IsMajorVersion = true
        );

        Blob pdf = Blob.valueOf(widgetSnapshotPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'Name' => 'Widget Ada', 'Approved__c' => true },
            template.Id
        );

        System.assert(filled.size() > pdf.size(), 'Widget snapshot should append an incremental update');
        System.assert(blobContains(filled, '/V (Widget Ada)'), 'Parent text field should receive the value');
        System.assert(blobContains(filled, '/AS /Yes'), 'Button widget should use the checked appearance state');
        System.assert(blobContains(filled, '/AP <</N <<'), 'Widgets should receive generated normal appearances');
    }

    @IsTest
    static void rejectsPdfWithoutAcroForm() {
        Boolean threw = false;
        try {
            DocGenAcroFormService.fillPdfTemplate(
                Blob.valueOf(
                    '%PDF-1.4\n' +
                        '1 0 obj\n<< /Type /Catalog >>\nendobj\n' +
                        'trailer\n<< /Size 2 /Root 1 0 R >>\n' +
                        'startxref\n0\n%%EOF\n'
                ),
                new Map<String, Object>{ 'Name' => 'Ada' }
            );
        } catch (DocGenException e) {
            threw = e.getMessage().contains('AcroForm');
        }

        System.assert(threw, 'PDF templates without AcroForm data should fail clearly');
    }

    @IsTest
    static void rejectsXfaFormClearly() {
        Boolean threw = false;
        try {
            DocGenAcroFormService.fillPdfTemplate(
                Blob.valueOf(
                    '%PDF-1.7\n' +
                        '1 0 obj\n<< /Type /Catalog /AcroForm 2 0 R >>\nendobj\n' +
                        '2 0 obj\n<< /XFA [ (template) 3 0 R ] >>\nendobj\n' +
                        '3 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
                        'trailer\n<< /Size 4 /Root 1 0 R >>\n' +
                        'startxref\n0\n%%EOF\n'
                ),
                new Map<String, Object>{ 'Name' => 'Ada' }
            );
        } catch (DocGenException e) {
            threw = e.getMessage().contains('XFA PDF forms are not supported yet');
        }

        System.assert(threw, 'XFA PDFs should fail with a specific message');
    }

    @IsTest
    static void rejectsEncryptedPdfBeforeParsing() {
        Boolean threw = false;
        try {
            DocGenAcroFormService.fillPdfTemplate(
                Blob.valueOf(
                    '%PDF-1.7\n' +
                        '1 0 obj\n<< /Type /Catalog >>\nendobj\n' +
                        'trailer\n<< /Size 2 /Root 1 0 R /Encrypt 99 0 R >>\n' +
                        'startxref\n0\n%%EOF\n'
                ),
                new Map<String, Object>{ 'Name' => 'Ada' }
            );
        } catch (DocGenException e) {
            threw = e.getMessage().contains('Encrypted PDF AcroForm templates require a saved browser field snapshot');
        }

        System.assert(threw, 'Encrypted PDFs without a saved snapshot should fail before AcroForm parsing');
    }

    // ---- #534 Flatten PDF on generation ----

    @IsTest
    static void flattenDrawsWidgetAppearancesIntoPageAndDropsForm() {
        Blob flat = DocGenAcroFormService.flattenFilledPdf(Blob.valueOf(flattenablePdf()));

        System.assert(
            blobContains(flat, '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>'),
            'Catalog should no longer reference the AcroForm'
        );
        System.assert(blobContains(flat, '/Annots [10 0 R]'), 'Widgets leave /Annots; the link annotation stays');
        System.assert(
            blobContains(flat, '/Contents [13 0 R 7 0 R 14 0 R]'),
            'Original content is wrapped between a q stream and the field drawing stream'
        );
        System.assert(
            blobContains(flat, 'q 1 0 0 1 10 10 cm /PwFlat5 Do Q'),
            'Text widget appearance should be painted on its /Rect'
        );
        System.assert(
            blobContains(flat, 'q 1 0 0 1 10 40 cm /PwFlat6 Do Q'),
            'Checkbox appearance should be painted on its /Rect'
        );
        System.assert(blobContains(flat, '/PwFlat5 8 0 R'), 'Text appearance stream registered as page XObject');
        System.assert(blobContains(flat, '/PwFlat6 12 0 R'), 'Checkbox should flatten its /AS (Yes) state stream');
        System.assert(blobContains(flat, '/F1 9 0 R'), 'Inherited page fonts are preserved');
        System.assert(
            blobContains(flat, '/Helv << /Type /Font /Subtype /Type1 /BaseFont /Helvetica'),
            'Appearances without their own resources get the form default font on the page'
        );
        System.assert(blobContains(flat, '/Prev 0'), 'Flatten is appended as an incremental update');
    }

    @IsTest
    static void flattenGeneratesAppearanceForValueOnlyFields() {
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            Blob.valueOf(simpleAcroFormPdf()),
            new Map<String, Object>{ 'Name' => 'Ada' }
        );

        Blob flat = DocGenAcroFormService.flattenFilledPdf(filled);

        System.assert(blobContains(flat, '(Ada) Tj'), 'A value without an appearance must still be drawn');
        System.assert(blobContains(flat, 'cm /PwFlat5 Do Q'), 'Generated appearance should be painted on the page');
        System.assert(
            blobContains(flat, '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>'),
            'Flattened output should have no AcroForm'
        );
    }

    @IsTest
    static void flattenUsesReadableSizeForAutoFontFields() {
        String pdf = simpleAcroFormPdf()
            .replace(
                '3 0 obj\n<< /Fields [5 0 R 6 0 R] >>',
                '3 0 obj\n<< /Fields [5 0 R 6 0 R] /DA (/Helv 0 Tf 0 g) >>'
            );
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            Blob.valueOf(pdf),
            new Map<String, Object>{ 'Name' => 'Ada' }
        );

        Blob flat = DocGenAcroFormService.flattenFilledPdf(filled);

        System.assert(blobContains(flat, 'BT /Helv 12 Tf'), 'Auto (0) font size should become a visible size');
    }

    @IsTest
    static void fillFlattensOnlyWhenTemplateOptsIn() {
        DocGen_Template__c flatTemplate = new DocGen_Template__c(
            Name = 'Flatten On',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name',
            Flatten_PDF__c = true
        );
        DocGen_Template__c fillableTemplate = new DocGen_Template__c(
            Name = 'Flatten Off',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name'
        );
        insert new List<DocGen_Template__c>{ flatTemplate, fillableTemplate };
        Blob pdf = Blob.valueOf(simpleAcroFormPdf());
        Map<String, Object> data = new Map<String, Object>{ 'Name' => 'Ada' };

        Blob flat = DocGenAcroFormService.fillPdfTemplate(pdf, data, flatTemplate.Id);
        Blob fillable = DocGenAcroFormService.fillPdfTemplate(pdf, data, fillableTemplate.Id);

        System.assert(blobContains(flat, '/PwFlat5'), 'Flatten_PDF__c = true should flatten the generated PDF');
        System.assert(!blobContains(fillable, '/PwFlat'), 'Templates without the option stay fillable');
        System.assert(blobContains(fillable, '/NeedAppearances true'), 'Unflattened output keeps the live form');
    }

    @IsTest
    static void templateEditorSavesFlattenOption() {
        DocGen_Template__c template = new DocGen_Template__c(
            Name = 'Flatten Edit',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name'
        );
        insert template;
        Map<String, Object> fields = new Map<String, Object>{
            'Id' => template.Id,
            'Name' => 'Flatten Edit',
            'Type__c' => 'PDF',
            'Base_Object_API__c' => 'Account',
            'Query_Config__c' => 'Name',
            'Flatten_PDF__c' => true
        };

        DocGenController.saveTemplate(fields, false, null);
        System.assertEquals(
            true,
            [SELECT Flatten_PDF__c FROM DocGen_Template__c WHERE Id = :template.Id].Flatten_PDF__c,
            'Edit Template save should persist Flatten PDF on generation'
        );

        fields.put('Flatten_PDF__c', false);
        DocGenController.saveTemplate(fields, false, null);
        System.assertEquals(
            false,
            [SELECT Flatten_PDF__c FROM DocGen_Template__c WHERE Id = :template.Id].Flatten_PDF__c,
            'Turning the toggle off should persist too'
        );
    }

    @IsTest
    static void flattenLeavesPdfWithoutFormUnchanged() {
        Blob pdf = Blob.valueOf(
            '%PDF-1.4\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n' +
            'trailer\n<< /Size 3 /Root 1 0 R >>\nstartxref\n0\n%%EOF\n'
        );

        System.assertEquals(pdf.size(), DocGenAcroFormService.flattenFilledPdf(pdf).size(), 'Nothing to flatten');
    }

    @IsTest
    static void flattenFailsClearlyWhenPagesAreUnreadable() {
        Boolean threw = false;
        try {
            DocGenAcroFormService.flattenFilledPdf(
                Blob.valueOf(
                    '%PDF-1.5\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
                        '3 0 obj\n<< /Fields [] >>\nendobj\n' +
                        'trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n0\n%%EOF\n'
                )
            );
        } catch (DocGenException e) {
            threw = e.getMessage().contains('Flatten PDF on generation');
        }

        System.assert(threw, 'Pages hidden in object streams must fail loudly, never ship an editable PDF');
    }

    @IsTest
    static void removingDictionaryValuedKeysLeavesNoFragments() {
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            Blob.valueOf(buttonAcroFormPdf()),
            new Map<String, Object>{ 'Approved__c' => true }
        );

        // The old helper cut only "/AP <" and left "/Rect [10 10 30 30] < /N << /Off 7 0 R …" behind.
        System.assert(!blobContains(filled, '30] < /N'), 'Removing /AP must remove its whole dictionary value');
        System.assert(blobContains(filled, '/AS /Yes'), 'Button state is still written');
    }

    @IsTest
    static void snapshotMappedNullClearsPrefilledFieldsAndKeepsUnmapped() {
        DocGen_Template__c editableTpl = new DocGen_Template__c(
            Name = 'Issue 649 Editable',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name, Phone, Description',
            Flatten_PDF__c = false
        );
        DocGen_Template__c flatTpl = new DocGen_Template__c(
            Name = 'Issue 649 Flattened',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name, Phone, Description',
            Flatten_PDF__c = true
        );
        insert new List<DocGen_Template__c>{ editableTpl, flatTpl };

        DocGen_Template_Version__c editableVer = new DocGen_Template_Version__c(
            Template__c = editableTpl.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        DocGen_Template_Version__c flatVer = new DocGen_Template_Version__c(
            Template__c = flatTpl.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        insert new List<DocGen_Template_Version__c>{ editableVer, flatVer };

        String snapshotJson = prefilledDispatchSnapshotJson();
        insert new List<ContentVersion>{
            new ContentVersion(
                Title = 'docgen_tmpl_pdf_' + String.valueOf(editableVer.Id) + '_acroform',
                PathOnClient = 'snapshot_edit.json',
                VersionData = Blob.valueOf(snapshotJson),
                IsMajorVersion = true
            ),
            new ContentVersion(
                Title = 'docgen_tmpl_pdf_' + String.valueOf(flatVer.Id) + '_acroform',
                PathOnClient = 'snapshot_flat.json',
                VersionData = Blob.valueOf(snapshotJson),
                IsMajorVersion = true
            )
        };

        Blob pdf = Blob.valueOf(prefilledDispatchPdf());
        // Phone and Description are omitted/null (matching SObject.getPopulatedFieldsAsMap behavior).
        Map<String, Object> data = new Map<String, Object>{ 'Name' => 'Acme Null Customer' };

        Blob editableOut = DocGenAcroFormService.fillPdfTemplate(pdf, data, editableTpl.Id);
        Blob flatOut = DocGenAcroFormService.fillPdfTemplate(pdf, data, flatTpl.Id);

        String editableTail = editableOut.toString().substring(pdf.size());
        System.assert(blobContains(editableOut, '/V (Acme Null Customer)'), 'Mapped populated field should render');
        System.assert(
            editableTail.contains('6 0 obj') && editableTail.contains('7 0 obj'),
            'Null mapped fields must be updated'
        );
        System.assert(!editableTail.contains('555-0199'), 'Prefilled Phone sample must not remain on updated object');
        System.assert(!editableTail.contains('Template directions'), 'Prefilled Instructions sample must not remain');
        System.assert(!editableTail.contains('8 0 obj'), 'Intentionally unmapped Office copy must stay untouched');

        String flatTail = flatOut.toString().substring(pdf.size());
        System.assert(flatTail.contains('(Acme Null Customer) Tj'), 'Flattened PDF should draw populated Name');
        System.assert(flatTail.contains('(Retain office copy) Tj'), 'Flattened PDF should keep unmapped Office copy');
        System.assert(!flatTail.contains('555-0199'), 'Flattened PDF must not print prefilled sample Phone');
        System.assert(
            !flatTail.contains('Template directions'),
            'Flattened PDF must not print prefilled sample Instructions'
        );
    }

    @IsTest
    static void snapshotMappedNullCheckboxClearsCheckedState() {
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Checkbox Clear Test',
            Type__c = 'PDF',
            Base_Object_API__c = 'Account',
            Output_Format__c = 'PDF',
            Query_Config__c = 'Name, Approved__c'
        );
        insert tpl;
        DocGen_Template_Version__c ver = new DocGen_Template_Version__c(
            Template__c = tpl.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        insert ver;

        String snapJson = widgetSnapshotJson().replace('/V /Off /AS /Off', '/V /Yes /AS /Yes');
        insert new ContentVersion(
            Title = 'docgen_tmpl_pdf_' + String.valueOf(ver.Id) + '_acroform',
            PathOnClient = 'snapshot.json',
            VersionData = Blob.valueOf(snapJson),
            IsMajorVersion = true
        );

        Blob pdf = Blob.valueOf(widgetSnapshotPdf().replace('/V /Off /AS /Off', '/V /Yes /AS /Yes'));
        Blob out = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'Name' => 'Ada', 'Approved__c' => null },
            tpl.Id
        );

        String tail = out.toString().substring(pdf.size());
        System.assert(tail.contains('/V /Off'), 'Null checkbox source should clear /V to /Off: ' + tail);
        System.assert(tail.contains('/AS /Off'), 'Null checkbox source should clear /AS to /Off: ' + tail);
    }

    @IsTest
    static void nonSnapshotExplicitNullKeyClearsFieldWhileAbsentKeyStaysUntouched() {
        Blob pdf = Blob.valueOf(simpleAcroFormPdf());

        Blob cleared = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'Name' => 'Ada', 'Owner' => new Map<String, Object>{ 'Email' => null } }
        );
        String tail = cleared.toString().substring(pdf.size());
        System.assert(tail.contains('/V (Ada)'), 'Populated Name should fill');
        System.assert(tail.contains('/V ()'), 'Explicitly null nested key should clear prior value (old): ' + tail);
        System.assert(!tail.contains('(old)'), 'Prior prefilled sample should not remain in update: ' + tail);
    }

    private static String flattenablePdf() {
        return '%PDF-1.4\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 /Resources << /Font << /F1 9 0 R >> >> >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R 6 0 R] /NeedAppearances true >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 7 0 R /Annots [5 0 R 10 0 R 6 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (Name) /Subtype /Widget /Rect [10 10 200 30] /V (Ada) /AP << /N 8 0 R >> >>\nendobj\n' +
            '6 0 obj\n<< /FT /Btn /T (Approved) /Subtype /Widget /Rect [10 40 30 60] /V /Yes /AS /Yes /AP << /N << /Off 11 0 R /Yes 12 0 R >> >> >>\nendobj\n' +
            '7 0 obj\n<< /Length 5 >>\nstream\nBT ET\nendstream\nendobj\n' +
            '8 0 obj\n<< /Type /XObject /Subtype /Form /BBox [0 0 190 20] /Length 21 >>\nstream\nBT /Helv 9 Tf (Ada) Tj\nendstream\nendobj\n' +
            '9 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Times-Roman >>\nendobj\n' +
            '10 0 obj\n<< /Type /Annot /Subtype /Link /Rect [0 0 5 5] >>\nendobj\n' +
            '11 0 obj\n<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            '12 0 obj\n<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            'trailer\n<< /Size 13 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String simpleAcroFormPdf() {
        return '%PDF-1.4\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R 6 0 R] >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R 6 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (Name) /Subtype /Widget /Rect [10 10 200 30] >>\nendobj\n' +
            '6 0 obj\n<< /FT /Tx /T (Owner.Email) /Subtype /Widget /Rect [10 40 200 60] /V (old) >>\nendobj\n' +
            'xref\n0 7\n' +
            '0000000000 65535 f \n' +
            '0000000009 00000 n \n' +
            '0000000076 00000 n \n' +
            '0000000135 00000 n \n' +
            '0000000184 00000 n \n' +
            '0000000281 00000 n \n' +
            '0000000357 00000 n \n' +
            'trailer\n<< /Size 7 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String xrefStreamMarkedAcroFormPdf() {
        return '%PDF-1.5\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R] >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (Name) /Subtype /Widget /Rect [10 10 200 30] >>\nendobj\n' +
            '6 0 obj\n<< /Type /XRef /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            'trailer\n<< /Size 7 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String recursiveAcroFormPdf() {
        return '%PDF-1.4\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R] >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [6 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /T (Parent) /Kids [6 0 R] >>\nendobj\n' +
            '6 0 obj\n<< /FT /Tx /T (Name) /Subtype /Widget /Rect [10 10 200 30] >>\nendobj\n' +
            'xref\n0 7\n' +
            '0000000000 65535 f \n' +
            '0000000009 00000 n \n' +
            '0000000076 00000 n \n' +
            '0000000135 00000 n \n' +
            '0000000177 00000 n \n' +
            '0000000259 00000 n \n' +
            '0000000309 00000 n \n' +
            'trailer\n<< /Size 7 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String buttonAcroFormPdf() {
        return '%PDF-1.4\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R] >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Btn /T (Approved__c) /Subtype /Widget /Rect [10 10 30 30] /AP << /N << /Off 7 0 R /Yes 8 0 R >> >> /V /Off /AS /Off >>\nendobj\n' +
            '7 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            '8 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            'xref\n0 9\n' +
            '0000000000 65535 f \n' +
            '0000000009 00000 n \n' +
            '0000000076 00000 n \n' +
            '0000000135 00000 n \n' +
            '0000000177 00000 n \n' +
            '0000000274 00000 n \n' +
            '0000000000 00000 f \n' +
            '0000000418 00000 n \n' +
            '0000000470 00000 n \n' +
            'trailer\n<< /Size 9 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String snapshotBackedXfaPdf() {
        return '%PDF-1.7\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R] /XFA [ (datasets) 7 0 R ] >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (f1_01) /Subtype /Widget /Rect [10 10 200 30] >>\nendobj\n' +
            '7 0 obj\n<</Length 39/Type/EmbeddedFile>>stream\n' +
            '<xfa:datasets><f1_01/></xfa:datasets>\n' +
            'endstream\nendobj\n' +
            'xref\n0 8\n' +
            '0000000000 65535 f \n' +
            '0000000009 00000 n \n' +
            '0000000076 00000 n \n' +
            '0000000135 00000 n \n' +
            '0000000207 00000 n \n' +
            '0000000304 00000 n \n' +
            '0000000000 00000 f \n' +
            '0000000383 00000 n \n' +
            'trailer\n<< /Size 8 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String simpleSnapshotJson() {
        return JSON.serialize(
            new Map<String, Object>{
                'version' => 1,
                'rootObjectNumber' => 1,
                'rootBody' => '<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>',
                'acroFormObjectNumber' => 3,
                'acroFormBody' => '<< /Fields [5 0 R] /XFA [ (datasets) 7 0 R ] >>',
                'size' => 8,
                'fields' => new List<Object>{
                    new Map<String, Object>{
                        'objectNumber' => 5,
                        'body' => '<< /FT /Tx /T (f1_01) /Subtype /Widget /Rect [10 10 200 30] >>',
                        'name' => 'form1[0].#subform[0].f1_01[0]',
                        'partialName' => 'f1_01[0]',
                        'fieldType' => 'Tx',
                        'mappedPath' => 'Name'
                    }
                },
                'xfaPackets' => new List<Object>{
                    new Map<String, Object>{
                        'name' => 'datasets',
                        'objectNumber' => 7,
                        'decodedStream' => '<xfa:datasets><f1_01/></xfa:datasets>'
                    }
                }
            }
        );
    }

    private static String widgetSnapshotPdf() {
        return '%PDF-1.7\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R 8 0 R] /DA (/Helv 10 Tf 0 g) >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [6 0 R 8 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (Name) /Kids [6 0 R] >>\nendobj\n' +
            '6 0 obj\n<< /Subtype /Widget /Parent 5 0 R /Rect [10 10 210 35] >>\nendobj\n' +
            '8 0 obj\n<< /FT /Btn /T (Approved__c) /Subtype /Widget /Rect [10 45 30 65] /AP << /N << /Off 9 0 R /Yes 10 0 R >> >> /V /Off /AS /Off >>\nendobj\n' +
            '9 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            '10 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            'trailer\n<< /Size 11 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String widgetSnapshotJson() {
        return JSON.serialize(
            new Map<String, Object>{
                'version' => 1,
                'rootObjectNumber' => 1,
                'rootBody' => '<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>',
                'acroFormObjectNumber' => 3,
                'acroFormBody' => '<< /Fields [5 0 R 8 0 R] /DA (/Helv 10 Tf 0 g) >>',
                'size' => 11,
                'fields' => new List<Object>{
                    new Map<String, Object>{
                        'objectNumber' => 5,
                        'valueObjectNumber' => 5,
                        'widgetObjectNumber' => 6,
                        'body' => '<< /FT /Tx /T (Name) /Kids [6 0 R] >>',
                        'widgetBody' => '<< /Subtype /Widget /Parent 5 0 R /Rect [10 10 210 35] >>',
                        'name' => 'Name',
                        'partialName' => 'Name',
                        'fieldType' => 'Tx',
                        'mappedPath' => 'Name'
                    },
                    new Map<String, Object>{
                        'objectNumber' => 8,
                        'body' => '<< /FT /Btn /T (Approved__c) /Subtype /Widget /Rect [10 45 30 65] /AP << /N << /Off 9 0 R /Yes 10 0 R >> >> /V /Off /AS /Off >>',
                        'name' => 'Approved__c',
                        'partialName' => 'Approved__c',
                        'fieldType' => 'Btn',
                        'mappedPath' => 'Approved__c',
                        'buttonOnValue' => 'Yes',
                        'widgets' => new List<Object>{
                            new Map<String, Object>{
                                'objectNumber' => 8,
                                'body' => '<< /FT /Btn /T (Approved__c) /Subtype /Widget /Rect [10 45 30 65] /AP << /N << /Off 9 0 R /Yes 10 0 R >> >> /V /Off /AS /Off >>',
                                'exportValue' => 'Yes'
                            }
                        }
                    }
                }
            }
        );
    }

    private static String prefilledDispatchPdf() {
        return '%PDF-1.4\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R] /DA (/Helv 10 Tf 0 g) >>\nendobj\n' +
            '4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [5 0 R 6 0 R 7 0 R 8 0 R] >>\nendobj\n' +
            '5 0 obj\n<< /FT /Tx /T (Client) /Subtype /Widget /Rect [10 700 200 720] /V () >>\nendobj\n' +
            '6 0 obj\n<< /FT /Tx /T (Telephone) /Subtype /Widget /Rect [10 660 200 680] /V (555-0199) >>\nendobj\n' +
            '7 0 obj\n<< /FT /Tx /T (Instructions) /Subtype /Widget /Rect [10 620 200 640] /V (Template directions) >>\nendobj\n' +
            '8 0 obj\n<< /FT /Tx /T (Office copy) /Subtype /Widget /Rect [10 580 200 600] /V (Retain office copy) >>\nendobj\n' +
            'trailer\n<< /Size 9 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    private static String prefilledDispatchSnapshotJson() {
        return JSON.serialize(
            new Map<String, Object>{
                'version' => 1,
                'rootObjectNumber' => 1,
                'rootBody' => '<< /Type /Catalog /Pages 2 0 R /AcroForm 3 0 R >>',
                'acroFormObjectNumber' => 3,
                'acroFormBody' => '<< /Fields [5 0 R 6 0 R 7 0 R 8 0 R] /DA (/Helv 10 Tf 0 g) >>',
                'size' => 9,
                'fields' => new List<Object>{
                    new Map<String, Object>{
                        'objectNumber' => 5,
                        'body' => '<< /FT /Tx /T (Client) /Subtype /Widget /Rect [10 700 200 720] /V () >>',
                        'name' => 'Client',
                        'partialName' => 'Client',
                        'fieldType' => 'Tx',
                        'mappedPath' => 'Name'
                    },
                    new Map<String, Object>{
                        'objectNumber' => 6,
                        'body' => '<< /FT /Tx /T (Telephone) /Subtype /Widget /Rect [10 660 200 680] /V (555-0199) >>',
                        'name' => 'Telephone',
                        'partialName' => 'Telephone',
                        'fieldType' => 'Tx',
                        'mappedPath' => 'Phone'
                    },
                    new Map<String, Object>{
                        'objectNumber' => 7,
                        'body' => '<< /FT /Tx /T (Instructions) /Subtype /Widget /Rect [10 620 200 640] /V (Template directions) >>',
                        'name' => 'Instructions',
                        'partialName' => 'Instructions',
                        'fieldType' => 'Tx',
                        'mappedPath' => 'Description'
                    },
                    new Map<String, Object>{
                        'objectNumber' => 8,
                        'body' => '<< /FT /Tx /T (Office copy) /Subtype /Widget /Rect [10 580 200 600] /V (Retain office copy) >>',
                        'name' => 'Office copy',
                        'partialName' => 'Office copy',
                        'fieldType' => 'Tx',
                        'mappedPath' => ''
                    }
                }
            }
        );
    }

    private static Boolean blobContains(Blob value, String needle) {
        return EncodingUtil.convertToHex(value).contains(EncodingUtil.convertToHex(Blob.valueOf(needle)));
    }

    // =========================================================================
    // #652 — a radio group mapped one row per option
    // =========================================================================

    private static final String ROUTE_PARENT = '<< /FT /Btn /Ff 49152 /T (Route) /V /North /Kids [8 0 R 9 0 R] >>';
    private static final String ROUTE_NORTH = '<< /Type /Annot /Subtype /Widget /Parent 7 0 R /Rect [72 650 92 670] /AS /North /AP << /N << /North 10 0 R /Off 11 0 R >> >> >>';
    private static final String ROUTE_SOUTH = '<< /Type /Annot /Subtype /Widget /Parent 7 0 R /Rect [72 620 92 640] /AS /Off /AP << /N << /South 12 0 R /Off 11 0 R >> >> >>';

    private static String routeRadioPdf() {
        return '%PDF-1.7\n' +
            '1 0 obj\n<< /Type /Catalog /Pages 2 0 R /AcroForm 4 0 R >>\nendobj\n' +
            '2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n' +
            '3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [8 0 R 9 0 R] >>\nendobj\n' +
            '4 0 obj\n<< /Fields [7 0 R] /DA (/Helv 10 Tf 0 g) >>\nendobj\n' +
            '7 0 obj\n' +
            ROUTE_PARENT +
            '\nendobj\n' +
            '8 0 obj\n' +
            ROUTE_NORTH +
            '\nendobj\n' +
            '9 0 obj\n' +
            ROUTE_SOUTH +
            '\nendobj\n' +
            '10 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            '11 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            '12 0 obj\n<< /Length 0 >>\nstream\n\nendstream\nendobj\n' +
            'trailer\n<< /Size 13 /Root 1 0 R >>\n' +
            'startxref\n0\n' +
            '%%EOF\n';
    }

    // The rows the PDF scanner produces for this group: one per option, both
    // pointing at the parent (object 7) for the value.
    private static Map<String, Object> routeRow(Integer widget, String option, String widgetBody, String mappedPath) {
        return new Map<String, Object>{
            'objectNumber' => widget,
            'valueObjectNumber' => 7,
            'widgetObjectNumber' => widget,
            'body' => ROUTE_PARENT,
            'widgetBody' => widgetBody,
            'name' => 'Route',
            'partialName' => 'Route',
            'fieldType' => 'Btn',
            'mappedPath' => mappedPath,
            'buttonOnValue' => option,
            'widgets' => new List<Object>{
                new Map<String, Object>{ 'objectNumber' => widget, 'body' => widgetBody, 'exportValue' => option }
            }
        };
    }

    private static List<Object> routeRows(String northPath, String southPath) {
        return new List<Object>{
            routeRow(8, 'North', ROUTE_NORTH, northPath),
            routeRow(9, 'South', ROUTE_SOUTH, southPath)
        };
    }

    private static Id routeTemplate(List<Object> rows) {
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Route Radio Test',
            Type__c = 'PDF',
            Base_Object_API__c = 'Opportunity',
            Output_Format__c = 'PDF',
            Query_Config__c = 'IsPrivate, IsWon'
        );
        insert tpl;
        DocGen_Template_Version__c ver = new DocGen_Template_Version__c(
            Template__c = tpl.Id,
            Type__c = 'PDF',
            Output_Format__c = 'PDF',
            Is_Active__c = true
        );
        insert ver;
        String snapshot = JSON.serialize(
            new Map<String, Object>{
                'version' => 1,
                'rootObjectNumber' => 1,
                'rootBody' => '<< /Type /Catalog /Pages 2 0 R /AcroForm 4 0 R >>',
                'acroFormObjectNumber' => 4,
                'acroFormBody' => '<< /Fields [7 0 R] /DA (/Helv 10 Tf 0 g) >>',
                'size' => 13,
                'fields' => rows
            }
        );
        insert new ContentVersion(
            Title = 'docgen_tmpl_pdf_' + String.valueOf(ver.Id) + '_acroform',
            PathOnClient = 'snapshot.json',
            VersionData = Blob.valueOf(snapshot),
            IsMajorVersion = true
        );
        return tpl.Id;
    }

    /** The body of object n in the incremental update. */
    private static String updatedObject(Blob filled, Blob original, Integer n) {
        String tail = filled.toString().substring(original.size());
        Integer start = tail.indexOf('\n' + n + ' 0 obj');
        System.assert(start != -1, 'Object ' + n + ' should be rewritten: ' + tail);
        return tail.substring(start, tail.indexOf('endobj', start));
    }

    private static void assertRoute(Blob filled, Blob pdf, String expected) {
        String parent = updatedObject(filled, pdf, 7);
        Assert.isTrue(parent.contains('/V /' + expected), 'The group value is ' + expected + ': ' + parent);
        Assert.areEqual(1, parent.countMatches('/V '), 'One group value: ' + parent);
        String north = updatedObject(filled, pdf, 8);
        String south = updatedObject(filled, pdf, 9);
        Assert.isTrue(
            north.contains('/AS /' + (expected == 'North' ? 'North' : 'Off')),
            'North option state: ' + north
        );
        Assert.isTrue(
            south.contains('/AS /' + (expected == 'South' ? 'South' : 'Off')),
            'South option state: ' + south
        );
    }

    @IsTest
    static void radioGroupKeepsTheFirstOptionWhenTheLaterOptionIsFalse() {
        // Before #652 the South row ran last and wrote Off over North.
        Id tplId = routeTemplate(routeRows('IsPrivate', 'IsWon'));
        Blob pdf = Blob.valueOf(routeRadioPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'IsPrivate' => true, 'IsWon' => false },
            tplId
        );
        assertRoute(filled, pdf, 'North');
    }

    @IsTest
    static void radioGroupSelectsTheLaterOption() {
        Id tplId = routeTemplate(routeRows('IsPrivate', 'IsWon'));
        Blob pdf = Blob.valueOf(routeRadioPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'IsPrivate' => false, 'IsWon' => true },
            tplId
        );
        assertRoute(filled, pdf, 'South');
    }

    @IsTest
    static void radioGroupSelectsTheOptionNamedByTheValue() {
        Id tplId = routeTemplate(routeRows('Route__c', 'Route__c'));
        Blob pdf = Blob.valueOf(routeRadioPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'Route__c' => 'South' },
            tplId
        );
        assertRoute(filled, pdf, 'South');
    }

    @IsTest
    static void radioGroupIsOffWhenNoOptionApplies() {
        Id tplId = routeTemplate(routeRows('IsPrivate', 'IsWon'));
        Blob pdf = Blob.valueOf(routeRadioPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(
            pdf,
            new Map<String, Object>{ 'IsPrivate' => false, 'IsWon' => false },
            tplId
        );
        assertRoute(filled, pdf, 'Off');
    }

    @IsTest
    static void unmappedOptionOfAMappedGroupIsSwitchedOff() {
        // The template was saved with North selected; only South is mapped.
        Id tplId = routeTemplate(routeRows('', 'IsWon'));
        Blob pdf = Blob.valueOf(routeRadioPdf());
        Blob filled = DocGenAcroFormService.fillPdfTemplate(pdf, new Map<String, Object>{ 'IsWon' => true }, tplId);
        assertRoute(filled, pdf, 'South');
    }

    @IsTest
    static void groupValuePrefersTheNamedOptionOverATruthyText() {
        // "Yes" both names the Yes option and reads as true for the No row.
        List<Object> rows = new List<Object>{
            new Map<String, Object>{
                'objectNumber' => 21,
                'valueObjectNumber' => 20,
                'fieldType' => 'Btn',
                'mappedPath' => 'Answer',
                'buttonOnValue' => 'No'
            },
            new Map<String, Object>{
                'objectNumber' => 22,
                'valueObjectNumber' => 20,
                'fieldType' => 'Btn',
                'mappedPath' => 'Answer',
                'buttonOnValue' => 'Yes'
            },
            new Map<String, Object>{
                'objectNumber' => 30,
                'fieldType' => 'Btn',
                'mappedPath' => 'Agreed',
                'buttonOnValue' => 'On'
            },
            new Map<String, Object>{ 'objectNumber' => 40, 'fieldType' => 'Tx', 'mappedPath' => 'Name' }
        };
        Map<Integer, String> values = DocGenAcroFormService.resolveButtonGroupValues(
            rows,
            new Map<String, Object>{ 'Answer' => 'Yes', 'Agreed' => true, 'Name' => 'Ada' }
        );
        Assert.areEqual('Yes', values.get(20), 'The option named by the value wins');
        Assert.areEqual('On', values.get(30), 'A single checkbox keeps its checked value');
        Assert.isFalse(values.containsKey(40), 'Text fields are not button groups');
    }
}
