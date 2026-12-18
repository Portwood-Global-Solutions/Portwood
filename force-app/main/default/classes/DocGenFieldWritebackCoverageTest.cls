// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenFieldWritebackCoverageTest {
    private static String token(String seed) {
        return EncodingUtil.convertToHex(Crypto.generateDigest('SHA-256', Blob.valueOf(seed)));
    }

    private static DocGenFieldWritebackService.FormFieldDef fieldDef(String key, String type, String fieldApiName) {
        DocGenFieldWritebackService.FormFieldDef def = new DocGenFieldWritebackService.FormFieldDef();
        def.key = key;
        def.type = type;
        def.fieldApiName = fieldApiName;
        return def;
    }

    private static DocGen_Signer__c insertSigner(Id requestId, String role, Integer sortOrder, String fieldJson) {
        DocGen_Signer__c s = new DocGen_Signer__c(
            Signature_Request__c = requestId,
            Signer_Name__c = 'Signer ' + sortOrder,
            Signer_Email__c = 'signer' + sortOrder + '@example.test',
            Role_Name__c = role,
            Status__c = 'Signed',
            Sort_Order__c = sortOrder,
            Secure_Token__c = token('wb-signer-' + sortOrder + Crypto.getRandomInteger()),
            Field_Data_Json__c = fieldJson
        );
        insert s;
        return s;
    }

    private static DocGen_Signature_Request__c insertWritebackRequest(String relatedRecordId, String signerJson) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Writeback Template',
            Base_Object_API__c = 'Account',
            Form_Fields_Config__c = '{"formFields":[' +
                '{"key":"site","type":"text","fieldApiName":"Site","writeback":true},' +
                '{"key":"emp","type":"text","fieldApiName":"NumberOfEmployees","writeback":true},' +
                '{"key":"rev","type":"number","fieldApiName":"AnnualRevenue","writeback":true}' +
                ']}'
        );
        insert tmpl;
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Template__c = tmpl.Id,
            Related_Record_Id__c = relatedRecordId,
            Secure_Token__c = token('wb-req-' + Crypto.getRandomInteger()),
            Status__c = 'Signed'
        );
        insert req;
        insertSigner(req.Id, 'Buyer', 1, signerJson);
        return req;
    }

    private static List<DocGen_Signature_Audit__c> writebackErrors(Id requestId) {
        return [
            SELECT Error_Message__c
            FROM DocGen_Signature_Audit__c
            WHERE Signature_Request__c = :requestId AND Signer_Name__c = 'SYSTEM (writeback)'
        ];
    }

    @IsTest
    static void ownerResolutionAndNullGuards() {
        Account acc = new Account(Name = 'Owner Co');
        insert acc;
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(Status__c = 'Sent');
        insert req;
        DocGen_Signer__c first = insertSigner(req.Id, 'Buyer', 1, null);
        DocGen_Signer__c second = insertSigner(req.Id, 'Seller', 2, null);
        List<DocGen_Signer__c> signers = DocGenFieldWritebackService.loadSignersInOrder(req.Id);

        DocGenFieldWritebackService.FormFieldDef unknownRole = fieldDef('k1', 'text', null);
        unknownRole.signerRole = 'Notary';
        DocGenFieldWritebackService.FormFieldDef byOrder = fieldDef('k2', 'text', null);
        byOrder.signerOrder = 2;
        DocGenFieldWritebackService.FormFieldDef outOfRange = fieldDef('k3', 'text', null);
        outOfRange.signerOrder = 7;

        System.assertEquals(
            first.Id,
            DocGenFieldWritebackService.ownerOf(unknownRole, signers).Id,
            'Unmatched role -> first'
        );
        System.assertEquals(second.Id, DocGenFieldWritebackService.ownerOf(byOrder, signers).Id, 'Valid order wins');
        System.assertEquals(
            first.Id,
            DocGenFieldWritebackService.ownerOf(outOfRange, signers).Id,
            'Bad order -> first'
        );
        System.assertEquals(null, DocGenFieldWritebackService.ownerOf(byOrder, new List<DocGen_Signer__c>()));

        List<DocGenFieldWritebackService.FormFieldDef> defs = new List<DocGenFieldWritebackService.FormFieldDef>{
            unknownRole,
            byOrder,
            outOfRange
        };
        List<DocGenFieldWritebackService.FormFieldDef> secondsDefs = DocGenFieldWritebackService.defsForSigner(
            defs,
            signers,
            second.Id
        );
        System.assertEquals(1, secondsDefs.size(), 'Second signer owns only the order-2 input');
        System.assertEquals('k2', secondsDefs[0].key);
        System.assertEquals(
            3,
            DocGenFieldWritebackService.defsForSigner(defs, new List<DocGen_Signer__c>(), second.Id).size(),
            'No signer context -> legacy: every input'
        );
        System.assert(DocGenFieldWritebackService.defsForSigner(null, signers, second.Id).isEmpty());
        System.assert(DocGenFieldWritebackService.loadSignersInOrder(null).isEmpty());
        System.assert(
            DocGenFieldWritebackService.publicFormFields((List<DocGenFieldWritebackService.FormFieldDef>) null, null)
                .isEmpty()
        );
    }

    @IsTest
    static void parseConfigNormalizesTypesAndOrders() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"a","type":"","signerOrder":"abc"},{"key":"b","type":"Slider","signerOrder":"2"}]}'
        );
        System.assertEquals(2, defs.size());
        System.assertEquals('text', defs[0].type, 'Blank type defaults to text');
        System.assertEquals(null, defs[0].signerOrder, 'Non-numeric signerOrder is ignored');
        System.assertEquals('text', defs[1].type, 'Unknown type falls back to text');
        System.assertEquals(2, defs[1].signerOrder, 'Numeric-string signerOrder is parsed');
    }

    @IsTest
    static void prefillValuesShapesRecordValuesPerInputType() {
        Contact c = new Contact(
            LastName = 'Notadate-Longname',
            DoNotCall = true,
            Birthdate = Date.newInstance(2020, 2, 3)
        );
        insert c;
        List<DocGenFieldWritebackService.FormFieldDef> defs = new List<DocGenFieldWritebackService.FormFieldDef>{
            fieldDef('dnc', 'checkbox', 'DoNotCall'),
            fieldDef('bday', 'date', 'Birthdate'),
            fieldDef('lname', 'text', 'LastName'),
            fieldDef('badDate', 'date', 'LastName'),
            fieldDef('bogus', 'text', 'Not_A_Field__c'),
            fieldDef('nomap', 'text', null)
        };
        // Only inputs that Write Back are pre-filled.
        for (DocGenFieldWritebackService.FormFieldDef d : defs) {
            d.writeback = true;
        }
        DocGenFieldWritebackService.FormFieldDef readOnly = fieldDef('readOnly', 'text', 'LastName');
        defs.add(readOnly);

        Map<String, Object> values = DocGenFieldWritebackService.prefillValues(defs, c.Id);
        System.assert(
            !values.containsKey('readOnly'),
            'A mapped input without Write Back never shows the record value to the signer'
        );

        System.assertEquals(true, values.get('dnc'), 'Checkbox input receives a Boolean');
        System.assertEquals('2020-02-03', values.get('bday'), 'Date input receives yyyy-MM-dd');
        System.assertEquals('Notadate-Longname', values.get('lname'), 'Text input receives the string value');
        System.assert(!values.containsKey('badDate'), 'Unparseable date value is left out');
        System.assert(!values.containsKey('bogus'), 'Unknown mapped field is ignored');
        System.assert(!values.containsKey('nomap'), 'Unmapped input is ignored');
        System.assert(
            DocGenFieldWritebackService.prefillValues(
                    new List<DocGenFieldWritebackService.FormFieldDef>{ defs[4] },
                    c.Id
                )
                .isEmpty(),
            'No resolvable field -> no query, empty map'
        );

        delete c;
        System.assert(
            DocGenFieldWritebackService.prefillValues(defs, c.Id).isEmpty(),
            'A deleted record yields no prefill'
        );
    }

    @IsTest
    static void collectValuesWithoutConfigMergesAllSignersInOrder() {
        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(Status__c = 'Sent');
        insert req;
        insertSigner(req.Id, 'A', 1, '{"a":"1","b":"x"}');
        insertSigner(req.Id, 'B', 2, '{"a":"2","c":null}');
        insertSigner(req.Id, 'C', 3, '{not json');

        Map<String, Object> merged = DocGenFieldWritebackService.collectValues(
            new List<DocGenFieldWritebackService.FormFieldDef>(),
            DocGenFieldWritebackService.loadSignersInOrder(req.Id)
        );

        System.assertEquals('2', merged.get('a'), 'Later signer wins in the legacy merge');
        System.assertEquals('x', merged.get('b'), 'Earlier unique value kept');
        System.assert(!merged.containsKey('c'), 'Null values are not merged');
        System.assertEquals(2, merged.size(), 'Unparseable payload contributes nothing');
    }

    @IsTest
    static void performWritebackWritesValidFieldsAndLogsCoercionFailure() {
        Account acc = new Account(Name = 'Writeback Co');
        insert acc;
        DocGen_Signature_Request__c req = insertWritebackRequest(acc.Id, '{"site":"HQ","emp":"lots"}');

        Test.startTest();
        DocGenFieldWritebackService.performWriteback(req.Id);
        Test.stopTest();

        Account after = [SELECT Site, NumberOfEmployees, AnnualRevenue FROM Account WHERE Id = :acc.Id];
        System.assertEquals('HQ', after.Site, 'Valid text value is written back');
        System.assertEquals(null, after.NumberOfEmployees, 'Uncoercible integer is not written');
        System.assertEquals(null, after.AnnualRevenue, 'Unanswered writeback field is skipped');
        List<DocGen_Signature_Audit__c> errs = writebackErrors(req.Id);
        System.assertEquals(1, errs.size(), 'Exactly the coercion failure is logged');
        System.assert(
            errs[0].Error_Message__c.startsWith('Writeback coercion failed for NumberOfEmployees'),
            errs[0].Error_Message__c
        );
    }

    @IsTest
    static void performWritebackSkipsWhenNoValuesCollected() {
        Account acc = new Account(Name = 'Quiet Co');
        insert acc;
        DocGen_Signature_Request__c req = insertWritebackRequest(acc.Id, null);

        DocGenFieldWritebackService.performWriteback(req.Id);

        System.assertEquals(null, [SELECT Site FROM Account WHERE Id = :acc.Id].Site, 'Nothing to write');
        System.assert(writebackErrors(req.Id).isEmpty(), 'Nothing collected is not an error');
    }

    @IsTest
    static void performWritebackLogsUnusableRelatedRecordIds() {
        DocGen_Signature_Request__c badId = insertWritebackRequest('not-a-record-id', '{"site":"HQ"}');
        // Well-formed id whose key prefix maps to no object: getSObjectType throws, and
        // the outer guard must log it rather than re-throw into the finalize path.
        DocGen_Signature_Request__c unknownType = insertWritebackRequest('a0Z000000000000AAA', '{"site":"HQ"}');

        Test.startTest();
        DocGenFieldWritebackService.performWriteback(badId.Id);
        DocGenFieldWritebackService.performWriteback(unknownType.Id);
        Test.stopTest();

        List<DocGen_Signature_Audit__c> badErrs = writebackErrors(badId.Id);
        System.assertEquals(1, badErrs.size());
        System.assert(
            badErrs[0].Error_Message__c.startsWith('Invalid Related Record Id for writeback'),
            badErrs[0].Error_Message__c
        );
        List<DocGen_Signature_Audit__c> typeErrs = writebackErrors(unknownType.Id);
        System.assertEquals(1, typeErrs.size(), 'Unexpected failure is logged once, never thrown');
        System.assert(
            typeErrs[0].Error_Message__c.contains('a0Z000000000000AAA'),
            'Logged message names the offending id: ' + typeErrs[0].Error_Message__c
        );
    }

    @IsTest
    static void writebackEntryPointsIgnoreMissingOrMalformedRequests() {
        DocGen_Signature_Request__c gone = new DocGen_Signature_Request__c(Status__c = 'Sent');
        insert gone;
        Id goneId = gone.Id;
        delete gone;
        DocGenFieldWritebackService.WritebackRequest malformed = new DocGenFieldWritebackService.WritebackRequest();
        malformed.requestId = 'xyz';

        Test.startTest();
        DocGenFieldWritebackService.performWriteback(goneId);
        DocGenFieldWritebackService.writeBackFields(
            new List<DocGenFieldWritebackService.WritebackRequest>{ malformed }
        );
        DocGenFieldWritebackService.writeBackFields(null);
        Test.stopTest();

        System.assertEquals(
            0,
            [SELECT COUNT() FROM DocGen_Signature_Audit__c WHERE Signer_Name__c = 'SYSTEM (writeback)'],
            'Missing / malformed requests are silently skipped'
        );
    }

    @IsTest
    static void coercionHelpersCoverScalarDisplayTypes() {
        System.assertEquals(null, DocGenFieldWritebackService.coerceForDisplayType(null, Schema.DisplayType.STRING));
        System.assertEquals(
            123456789012L,
            DocGenFieldWritebackService.coerceForDisplayType('123456789012', Schema.DisplayType.LONG)
        );
        System.assertEquals(null, DocGenFieldWritebackService.coerceForDisplayType(' ', Schema.DisplayType.LONG));
        System.assertEquals(true, DocGenFieldWritebackService.coerceForDisplayType(true, Schema.DisplayType.BOOLEAN));
        System.assertEquals(true, DocGenFieldWritebackService.coerceForDisplayType('Yes', Schema.DisplayType.BOOLEAN));
        System.assertEquals(false, DocGenFieldWritebackService.coerceForDisplayType('no', Schema.DisplayType.BOOLEAN));
        System.assertEquals(
            Date.newInstance(2026, 1, 2),
            DocGenFieldWritebackService.coerceForDisplayType('2026-01-02', Schema.DisplayType.DATE)
        );
        System.assertEquals(null, DocGenFieldWritebackService.coerceForDisplayType('', Schema.DisplayType.DATE));
        System.assertEquals(
            Datetime.newInstance(2026, 1, 2, 3, 4, 5),
            DocGenFieldWritebackService.coerceForDisplayType('2026-01-02T03:04:05', Schema.DisplayType.DATETIME)
        );
        System.assertEquals(null, DocGenFieldWritebackService.coerceForDisplayType('', Schema.DisplayType.DATETIME));
        System.assertEquals(
            false,
            DocGenFieldWritebackService.coerceByType('  ', 'checkbox'),
            'Blank checkbox captures as false'
        );
    }
}
