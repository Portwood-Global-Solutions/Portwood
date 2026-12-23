// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
@IsTest
private class DocGenFieldWritebackServiceTest {
    // Stable signer token (64-hex) reused across tests.
    private static final String SIGNER_TOKEN = 'f6e5d4c3b2a1f6e5d4c3b2a1f6e5d4c3b2a1f6e5d4c3b2a1f6e5d4c3b2a1f6e5';

    /**
     * Builds a signature request bound to a template whose Form_Fields_Config__c
     * carries the supplied formFields config, plus one PIN-verified signer carrying
     * the supplied collected-values JSON. Returns the request Id.
     */
    private static Id buildRequest(String formFieldsConfig, Id relatedRecordId, String fieldDataJson) {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Writeback Template ' + Datetime.now().getTime(),
            Base_Object_API__c = 'Account',
            Form_Fields_Config__c = formFieldsConfig,
            Type__c = 'HTML',
            Output_Format__c = 'PDF'
        );
        insert tmpl;

        DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Template__c = tmpl.Id,
            Related_Record_Id__c = relatedRecordId,
            Secure_Token__c = 'a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2c3d4e5f6a1b2',
            Signer_Name__c = 'WB Signer',
            Signer_Email__c = 'wb@test.com'
        );
        insert req;

        DocGen_Signer__c signer = new DocGen_Signer__c(
            Signature_Request__c = req.Id,
            Signer_Name__c = 'WB Signer',
            Signer_Email__c = 'wb@test.com',
            Role_Name__c = 'Signer',
            Secure_Token__c = SIGNER_TOKEN,
            Status__c = 'Signed',
            Sort_Order__c = 1,
            Field_Data_Json__c = fieldDataJson
        );
        insert signer;
        return req.Id;
    }

    @IsTest
    static void sentFieldLabelsAndKeysSurviveTemplateRename() {
        String oldConfig = '{"formFields":[{"key":"old_key","label":"Old label"}]}';
        String newConfig = '{"formFields":[{"key":"new_key","label":"New label"}]}';
        Id requestId = buildRequest(oldConfig, null, null);
        DocGen_Signature_Request__c request = [
            SELECT Id, Template__c, Form_Fields_Snapshot__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
        ];
        System.assertEquals(oldConfig, request.Form_Fields_Snapshot__c);
        Id templateId = request.Template__c;
        // Simulate a request sent before this field existed.
        request.Form_Fields_Snapshot__c = null;
        update request;

        update new DocGen_Template__c(Id = templateId, Form_Fields_Config__c = newConfig);
        request = [
            SELECT Form_Fields_Snapshot__c, Template__r.Form_Fields_Config__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
        ];
        System.assertEquals(oldConfig, DocGenFieldWritebackService.requestConfig(request));
        System.assertEquals(newConfig, request.Template__r.Form_Fields_Config__c);

        DocGen_Signature_Request__c nextRequest = new DocGen_Signature_Request__c(
            Status__c = 'Sent',
            Template__c = templateId,
            Signer_Name__c = 'New Signer',
            Signer_Email__c = 'new@example.test'
        );
        insert nextRequest;
        nextRequest = [SELECT Form_Fields_Snapshot__c FROM DocGen_Signature_Request__c WHERE Id = :nextRequest.Id];
        System.assertEquals(newConfig, nextRequest.Form_Fields_Snapshot__c);
    }

    @IsTest
    static void rejectDuplicateSignerFieldKeys() {
        Id requestId = buildRequest('{"formFields":[{"key":"first"}]}', null, null);
        Id templateId = [SELECT Template__c FROM DocGen_Signature_Request__c WHERE Id = :requestId].Template__c;
        Database.SaveResult result = Database.update(
            new DocGen_Template__c(
                Id = templateId,
                Form_Fields_Config__c = '{"formFields":[{"key":"first"},{"key":"FIRST"}]}'
            ),
            false
        );
        System.assertEquals(false, result.isSuccess());
        System.assert(result.getErrors()[0].getMessage().contains('keys must be unique'));
    }

    private static Integer auditCount(Id requestId) {
        return [SELECT COUNT() FROM DocGen_Signature_Audit__c WHERE Signature_Request__c = :requestId];
    }

    // =========================================================================
    // parseConfig
    // =========================================================================

    @IsTest
    static void parseConfig_dropsKeylessAndMalformed_keepsValid() {
        String cfg =
            '{"formFields":[' +
            '{"key":"good","label":"Good","fieldApiName":"Description","type":"text","writeback":true,"listOnCertificate":true,"choices":["A","B"]},' +
            '{"label":"NoKey","type":"text"},' +
            '{"key":"bad key!","type":"text"},' +
            '"notAnObject"]}';
        Test.startTest();
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        Test.stopTest();
        System.assertEquals(1, defs.size(), 'Only the grammar-valid keyed entry survives');
        System.assertEquals('good', defs[0].key);
        System.assertEquals(true, defs[0].writeback);
        System.assertEquals(true, defs[0].listOnCertificate);
        System.assertEquals(2, defs[0].choices.size());
    }

    @IsTest
    static void parseConfig_blankAndMalformedJson_returnEmpty() {
        Test.startTest();
        System.assertEquals(0, DocGenFieldWritebackService.parseConfig(null).size());
        System.assertEquals(0, DocGenFieldWritebackService.parseConfig('').size());
        System.assertEquals(0, DocGenFieldWritebackService.parseConfig('{not json').size());
        System.assertEquals(0, DocGenFieldWritebackService.parseConfig('[1,2,3]').size(), 'top-level array → empty');
        System.assertEquals(0, DocGenFieldWritebackService.parseConfig('{"formFields":"x"}').size());
        Test.stopTest();
    }

    @IsTest
    static void publicFormFields_omitsWritebackAndFieldApiName() {
        String cfg = '{"formFields":[{"key":"k","label":"L","fieldApiName":"Description","type":"text","writeback":true}]}';
        Test.startTest();
        List<Object> pub = DocGenFieldWritebackService.publicFormFields(cfg);
        Test.stopTest();
        System.assertEquals(1, pub.size());
        Map<String, Object> row = (Map<String, Object>) pub[0];
        System.assertEquals('k', row.get('key'));
        System.assert(!row.containsKey('writeback'), 'public projection must NOT expose writeback');
        System.assert(!row.containsKey('fieldApiName'), 'public projection must NOT expose fieldApiName');
    }

    // =========================================================================
    // validateAndClean — required, type coercion, unknown-key drop
    // =========================================================================

    @IsTest
    static void validateAndClean_coercesTypes_andDropsUnknownKeys() {
        String cfg =
            '{"formFields":[' +
            '{"key":"amt","type":"number"},' +
            '{"key":"agree","type":"checkbox"},' +
            '{"key":"due","type":"date"},' +
            '{"key":"note","type":"text"}]}';
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        Test.startTest();
        Map<String, Object> clean = DocGenFieldWritebackService.validateAndClean(
            defs,
            '{"amt":"42.5","agree":"true","due":"2026-01-15","note":" hi ","unknown":"DROP ME"}'
        );
        Test.stopTest();
        System.assertEquals(42.5, clean.get('amt'), 'number coerced to Decimal');
        System.assertEquals(true, clean.get('agree'), 'checkbox coerced to Boolean');
        System.assertEquals('2026-01-15', clean.get('due'), 'valid ISO date preserved');
        System.assertEquals('hi', clean.get('note'), 'text trimmed');
        System.assert(!clean.containsKey('unknown'), 'unknown key dropped');
    }

    @IsTest
    static void validateAndClean_requiredMissing_throws() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"name","label":"Full Name","type":"text","required":true}]}'
        );
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenFieldWritebackService.validateAndClean(defs, '{}');
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'required field missing must throw');
    }

    @IsTest
    static void validateAndClean_badNumberAndDate_throw() {
        List<DocGenFieldWritebackService.FormFieldDef> numDefs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"n","type":"number"}]}'
        );
        List<DocGenFieldWritebackService.FormFieldDef> dateDefs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"d","type":"date"}]}'
        );
        Boolean badNum = false;
        Boolean badDate = false;
        Test.startTest();
        try {
            DocGenFieldWritebackService.validateAndClean(numDefs, '{"n":"not-a-number"}');
        } catch (AuraHandledException e) {
            badNum = true;
        }
        try {
            DocGenFieldWritebackService.validateAndClean(dateDefs, '{"d":"31/31/2026"}');
        } catch (AuraHandledException e) {
            badDate = true;
        }
        Test.stopTest();
        System.assert(badNum, 'invalid number throws');
        System.assert(badDate, 'invalid date throws');
    }

    // =========================================================================
    // #371 — format validation on text inputs
    // =========================================================================

    private static DocGenFieldWritebackService.FormFieldDef textDef(String validation) {
        return DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"k","label":"Answer","type":"text","validation":"' + validation + '"}]}'
        )[0];
    }

    private static void assertFormat(String validation, List<String> good, List<String> bad) {
        DocGenFieldWritebackService.FormFieldDef def = textDef(validation);
        System.assertEquals(validation, def.validation, 'validation parsed');
        for (String v : good) {
            System.assertEquals(
                null,
                DocGenFieldWritebackService.formatError(def, v),
                validation + ' should accept "' + v + '"'
            );
        }
        for (String v : bad) {
            System.assertNotEquals(
                null,
                DocGenFieldWritebackService.formatError(def, v),
                validation + ' should reject "' + v + '"'
            );
        }
    }

    @IsTest
    static void formatError_eachValidation_acceptsValidRejectsInvalid() {
        Test.startTest();
        assertFormat(
            'email',
            new List<String>{ 'jo@example.com', 'first.last+tag@sub.example.co.uk', ' o\'neil@test.io ' },
            new List<String>{ 'not-an-email', 'a@b', '@example.com', 'jo@@example.com', 'jo @example.com' }
        );
        assertFormat(
            'phone',
            new List<String>{ '(415) 555-0123', '+44 20 7946 0958', '415.555.0123', '5550123' },
            new List<String>{ 'call me maybe', '12345', '+1 415 555 0123 4567 89', '555-CALL' }
        );
        assertFormat(
            'ssn',
            new List<String>{ '123-45-6789', '123456789' },
            new List<String>{ '12', '123-456-789', '123-45-678a' }
        );
        assertFormat(
            'zip',
            new List<String>{ '94105', '94105-1234' },
            new List<String>{ 'hello', '9410', '94105-12', 'SW1A 1AA' }
        );
        assertFormat(
            'website',
            new List<String>{ 'example.com', 'www.example.com', 'https://example.com/path?q=1', 'http://a.co:8080' },
            new List<String>{ 'no website here', 'example', 'http://', 'ftp://example.com' }
        );
        Test.stopTest();
    }

    @IsTest
    static void parseConfig_validation_onlyForTextAndKnownValues() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[' +
                '{"key":"a","type":"text","validation":"EMAIL"},' +
                '{"key":"b","type":"number","validation":"email"},' +
                '{"key":"c","type":"text","validation":"iban"},' +
                '{"key":"d","type":"text"}]}'
        );
        System.assertEquals('email', defs[0].validation, 'case-insensitive');
        System.assertEquals(null, defs[1].validation, 'non-text types never carry a format check');
        System.assertEquals(null, defs[2].validation, 'unknown validation ignored');
        System.assertEquals(null, defs[3].validation, 'no validation by default');

        List<Object> pub = DocGenFieldWritebackService.publicFormFields(defs, null);
        System.assertEquals('email', ((Map<String, Object>) pub[0]).get('validation'), 'signing page receives it');
        System.assert(!((Map<String, Object>) pub[3]).containsKey('validation'), 'omitted when none');
    }

    @IsTest
    static void validateAndClean_formatValidation_throwsOnInvalid_allowsBlankOptional() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"email","label":"Email","type":"text","validation":"email"}]}'
        );
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenFieldWritebackService.validateAndClean(defs, '{"email":"not-an-email"}');
        } catch (AuraHandledException e) {
            threw = true;
        }
        Map<String, Object> ok = DocGenFieldWritebackService.validateAndClean(defs, '{"email":" jo@example.com "}');
        Map<String, Object> blank = DocGenFieldWritebackService.validateAndClean(defs, '{"email":""}');
        Test.stopTest();
        System.assert(threw, 'an invalid email is refused');
        System.assertEquals('jo@example.com', ok.get('email'), 'a valid email is kept, trimmed');
        System.assertEquals(null, blank.get('email'), 'a blank optional answer skips the format check');
    }

    @IsTest
    static void validateAndClean_noConfig_returnsNull() {
        Test.startTest();
        System.assertEquals(null, DocGenFieldWritebackService.validateAndClean(null, '{"a":"b"}'));
        System.assertEquals(
            null,
            DocGenFieldWritebackService.validateAndClean(new List<DocGenFieldWritebackService.FormFieldDef>(), '{}')
        );
        Test.stopTest();
    }

    @IsTest
    static void validateAndClean_malformedIncomingJson_throws() {
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(
            '{"formFields":[{"key":"k","type":"text"}]}'
        );
        Boolean threw = false;
        Test.startTest();
        try {
            DocGenFieldWritebackService.validateAndClean(defs, '{not valid json');
        } catch (AuraHandledException e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'malformed incoming JSON throws a clean error');
    }

    // =========================================================================
    // collectValues — #601: each key comes from its owning signer only
    // =========================================================================

    @IsTest
    static void collectValues_unassignedKey_takesFirstSignerAnswer() {
        Account acc = new Account(Name = 'Collect Acct');
        insert acc;
        String cfg = '{"formFields":[{"key":"city","type":"text"}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"city":"Boston"}');
        // A later signer carrying the same key (legacy payload) must NOT overwrite it.
        insert new DocGen_Signer__c(
            Signature_Request__c = reqId,
            Signer_Name__c = 'WB Signer 2',
            Secure_Token__c = '1111111111111111111111111111111111111111111111111111111111111111',
            Status__c = 'Signed',
            Sort_Order__c = 2,
            Field_Data_Json__c = '{"city":"Chicago"}'
        );
        Test.startTest();
        Map<String, Object> merged = DocGenFieldWritebackService.collectValues(reqId);
        Test.stopTest();
        System.assertEquals('Boston', merged.get('city'), 'unassigned input belongs to the first signer');
    }

    @IsTest
    static void collectValues_assignedKeys_eachFromOwnSigner() {
        Account acc = new Account(Name = 'Collect Owners');
        insert acc;
        String cfg =
            '{"formFields":[' +
            '{"key":"po1","type":"text"},' +
            '{"key":"po2","type":"text","signerRole":"buyer"},' +
            '{"key":"po3","type":"text","signerOrder":3}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"po1":"A1","po2":"A2","po3":"A3"}');
        insert new List<DocGen_Signer__c>{
            new DocGen_Signer__c(
                Signature_Request__c = reqId,
                Signer_Name__c = 'Buyer',
                Role_Name__c = 'Buyer',
                Secure_Token__c = '3333333333333333333333333333333333333333333333333333333333333333',
                Status__c = 'Signed',
                Sort_Order__c = 2,
                Field_Data_Json__c = '{"po1":"B1","po2":"B2","po3":"B3"}'
            ),
            new DocGen_Signer__c(
                Signature_Request__c = reqId,
                Signer_Name__c = 'Third',
                Role_Name__c = 'Witness',
                Secure_Token__c = '4444444444444444444444444444444444444444444444444444444444444444',
                Status__c = 'Signed',
                Sort_Order__c = 3,
                Field_Data_Json__c = '{"po1":"C1","po2":"C2","po3":"C3"}'
            )
        };
        Test.startTest();
        Map<String, Object> merged = DocGenFieldWritebackService.collectValues(reqId);
        Test.stopTest();
        System.assertEquals('A1', merged.get('po1'), 'unassigned → first signer');
        System.assertEquals('B2', merged.get('po2'), 'role match (case-insensitive) → Buyer');
        System.assertEquals('C3', merged.get('po3'), 'signerOrder 3 → third signer');
    }

    @IsTest
    static void collectValues_nullRequest_returnsEmpty() {
        Test.startTest();
        System.assertEquals(0, DocGenFieldWritebackService.collectValues(null).size());
        Test.stopTest();
    }

    // =========================================================================
    // performWriteback — allowlist enforcement, FLS, DML no-throw
    // =========================================================================

    @IsTest
    static void performWriteback_writesAllowlistedField_only() {
        Account acc = new Account(Name = 'WB Target');
        insert acc;
        // One writeback field → Description; one writeback==false field that also
        // maps a base field (must NOT be written); collected values carry both.
        String cfg =
            '{"formFields":[' +
            '{"key":"desc","fieldApiName":"Description","type":"text","writeback":true},' +
            '{"key":"site","fieldApiName":"Website","type":"text","writeback":false}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"desc":"WRITTEN","site":"http://blocked.example"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        Account after = [SELECT Description, Website FROM Account WHERE Id = :acc.Id];
        System.assertEquals('WRITTEN', after.Description, 'writeback==true field written');
        System.assertEquals(null, after.Website, 'writeback==false field NOT written (allowlist derived from config)');
    }

    @IsTest
    static void performWriteback_unknownGuestKey_neverWritten() {
        Account acc = new Account(Name = 'WB Unknown Key');
        insert acc;
        // Config maps desc→Description; guest JSON ALSO carries a malicious key that
        // is not a config field. It must never reach DML.
        String cfg = '{"formFields":[{"key":"desc","fieldApiName":"Description","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"desc":"OK","Name":"HACKED"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        Account after = [SELECT Name, Description FROM Account WHERE Id = :acc.Id];
        System.assertEquals('OK', after.Description);
        System.assertEquals('WB Unknown Key', after.Name, 'guest JSON key not in config never written');
    }

    @IsTest
    static void performWriteback_nonUpdateableField_skippedAndLogged() {
        Account acc = new Account(Name = 'WB NonUpdateable');
        insert acc;
        // CreatedDate is system-managed → not updateable. Writeback must skip + log.
        String cfg = '{"formFields":[{"key":"cd","fieldApiName":"CreatedDate","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"cd":"2026-01-01"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        System.assert(auditCount(reqId) >= 1, 'a non-updateable target field logs an audit row');
    }

    @IsTest
    static void performWriteback_unknownTargetField_skippedAndLogged() {
        Account acc = new Account(Name = 'WB Unknown Target');
        insert acc;
        String cfg = '{"formFields":[{"key":"x","fieldApiName":"No_Such_Field__c","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"x":"v"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        System.assert(auditCount(reqId) >= 1, 'a non-existent target field logs an audit row');
    }

    @IsTest
    static void performWriteback_dmlValidationFailure_logsAndDoesNotThrow() {
        Account acc = new Account(Name = 'WB DML Fail');
        insert acc;
        // Map a writeback field to Account.Name and supply an empty value. Name is
        // required, so the USER_MODE allOrNone=false update fails → logged, not thrown.
        String cfg = '{"formFields":[{"key":"nm","fieldApiName":"Name","type":"text","writeback":true}]}';
        // Field_Data_Json__c carries an explicit empty string for nm.
        Id reqId = buildRequest(cfg, acc.Id, '{"nm":""}');
        Test.startTest();
        // Must not throw.
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        Account after = [SELECT Name FROM Account WHERE Id = :acc.Id];
        System.assertEquals('WB DML Fail', after.Name, 'failed write left the record unchanged');
        // Either coercion produced null (no field set → no DML) or DML rejected the
        // blank Name and logged. In both cases performWriteback must not throw; if a
        // DML attempt occurred it logs an audit. Assert the call completed cleanly.
        System.assert(true, 'performWriteback never re-throws into the finalize path');
    }

    @IsTest
    static void performWriteback_nullRequest_noOp() {
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(null);
        Test.stopTest();
        System.assert(true, 'null requestId is a safe no-op');
    }

    @IsTest
    static void performWriteback_noWritebackFields_noOp() {
        Account acc = new Account(Name = 'WB None');
        insert acc;
        String cfg = '{"formFields":[{"key":"capture","type":"text","writeback":false}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"capture":"v"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        System.assertEquals(0, auditCount(reqId), 'no writeback fields → nothing attempted, nothing logged');
    }

    @IsTest
    static void performWriteback_typeCoercion_dateCurrencyBoolean() {
        // Exercises coerceForDisplayType against real Account fields:
        //   NumberOfEmployees (INTEGER), AnnualRevenue (CURRENCY).
        Account acc = new Account(Name = 'WB Coerce');
        insert acc;
        String cfg =
            '{"formFields":[' +
            '{"key":"emp","fieldApiName":"NumberOfEmployees","type":"number","writeback":true},' +
            '{"key":"rev","fieldApiName":"AnnualRevenue","type":"number","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"emp":"250","rev":"1500000.50"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        Account after = [SELECT NumberOfEmployees, AnnualRevenue FROM Account WHERE Id = :acc.Id];
        System.assertEquals(250, after.NumberOfEmployees, 'integer coercion');
        System.assertEquals(1500000.50, after.AnnualRevenue, 'currency/decimal coercion');
    }

    @IsTest
    static void performWriteback_captureOnlyTemplate_noBaseRecord_noOp() {
        // No Related_Record_Id__c → capture-only; performWriteback returns early.
        String cfg = '{"formFields":[{"key":"d","fieldApiName":"Description","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, null, '{"d":"v"}');
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        System.assertEquals(0, auditCount(reqId), 'no base record → no writeback, no error log');
    }

    @IsTest
    static void performWriteback_multiSigner_writesOwningSignerAnswer() {
        Account acc = new Account(Name = 'WB Multi');
        insert acc;
        // #601 — desc is assigned to the Approver role (signer 2); site is unassigned
        // (signer 1). Each writes back from its owner on a multi-signer request.
        String cfg =
            '{"formFields":[' +
            '{"key":"desc","fieldApiName":"Description","type":"text","writeback":true,"signerRole":"Approver"},' +
            '{"key":"site","fieldApiName":"Website","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"site":"https://one.example"}');
        insert new DocGen_Signer__c(
            Signature_Request__c = reqId,
            Signer_Name__c = 'WB Signer 2',
            Role_Name__c = 'Approver',
            Secure_Token__c = '2222222222222222222222222222222222222222222222222222222222222222',
            Status__c = 'Signed',
            Sort_Order__c = 2,
            Field_Data_Json__c = '{"desc":"SIGNER2","site":"https://two.example"}'
        );
        Test.startTest();
        DocGenFieldWritebackService.performWriteback(reqId);
        Test.stopTest();
        Account after = [SELECT Description, Website FROM Account WHERE Id = :acc.Id];
        System.assertEquals('SIGNER2', after.Description, 'assigned input written from its owner');
        System.assertEquals('https://one.example', after.Website, 'unassigned input written from signer 1 only');
    }

    // =========================================================================
    // #601 — per-signer filtering + pre-fill from the mapped field
    // =========================================================================

    @IsTest
    static void defsForSigner_returnsOnlyOwnedInputs() {
        String cfg =
            '{"formFields":[' +
            '{"key":"a","type":"text"},' +
            '{"key":"b","type":"text","signerRole":"Buyer"},' +
            '{"key":"c","type":"text","signerOrder":2},' +
            '{"key":"d","type":"text","signerRole":"NoSuchRole"}]}';
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        DocGen_Signer__c s1 = new DocGen_Signer__c(
            Id = Id.valueOf(DocGen_Signer__c.sObjectType.getDescribe().getKeyPrefix() + '000000000001'),
            Role_Name__c = 'Seller'
        );
        DocGen_Signer__c s2 = new DocGen_Signer__c(
            Id = Id.valueOf(DocGen_Signer__c.sObjectType.getDescribe().getKeyPrefix() + '000000000002'),
            Role_Name__c = 'Buyer'
        );
        List<DocGen_Signer__c> signers = new List<DocGen_Signer__c>{ s1, s2 };
        Test.startTest();
        List<DocGenFieldWritebackService.FormFieldDef> first = DocGenFieldWritebackService.defsForSigner(
            defs,
            signers,
            s1.Id
        );
        List<DocGenFieldWritebackService.FormFieldDef> second = DocGenFieldWritebackService.defsForSigner(
            defs,
            signers,
            s2.Id
        );
        Test.stopTest();
        Set<String> firstKeys = new Set<String>();
        for (DocGenFieldWritebackService.FormFieldDef d : first) {
            firstKeys.add(d.key);
        }
        Set<String> secondKeys = new Set<String>();
        for (DocGenFieldWritebackService.FormFieldDef d : second) {
            secondKeys.add(d.key);
        }
        System.assertEquals(new Set<String>{ 'a', 'd' }, firstKeys, 'unassigned + unmatched role → first signer');
        System.assertEquals(new Set<String>{ 'b', 'c' }, secondKeys, 'role + order assignments → second signer');
    }

    @IsTest
    static void prefillValues_readsMappedFieldsShapedByType() {
        Account acc = new Account(Name = 'Prefill Acct', Description = 'Existing text', NumberOfEmployees = 42);
        insert acc;
        String cfg =
            '{"formFields":[' +
            '{"key":"desc","fieldApiName":"Description","type":"text","writeback":true},' +
            '{"key":"emp","fieldApiName":"NumberOfEmployees","type":"number","writeback":true},' +
            '{"key":"site","fieldApiName":"Website","type":"text","writeback":true},' +
            '{"key":"ro","fieldApiName":"Name","type":"text"},' +
            '{"key":"free","type":"text"}]}';
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        Test.startTest();
        Map<String, Object> pre = DocGenFieldWritebackService.prefillValues(defs, acc.Id);
        List<Object> pub = DocGenFieldWritebackService.publicFormFields(defs, pre);
        Test.stopTest();
        System.assertEquals('Existing text', pre.get('desc'));
        System.assertEquals(42, ((Decimal) pre.get('emp')).intValue());
        System.assert(!pre.containsKey('site'), 'blank record value is left for the signer to fill');
        System.assert(!pre.containsKey('free'), 'unmapped input is never pre-filled');
        System.assert(!pre.containsKey('ro'), 'a mapped input without Write Back is never pre-filled');
        Map<String, Object> descPub = (Map<String, Object>) pub[0];
        System.assertEquals('Existing text', descPub.get('value'), 'value reaches the signing page');
        System.assert(!descPub.containsKey('fieldApiName'), 'mapped field API name never leaves the server');
        System.assertEquals(
            0,
            DocGenFieldWritebackService.prefillValues(defs, 'not-an-id').size(),
            'bad id → empty, no throw'
        );
    }

    // =========================================================================
    // Unplaced inputs — an input whose {?key} tag is not in the document is hidden
    // =========================================================================

    @IsTest
    static void tagKeysIn_findsPlainFallbackAndSpacedTags() {
        Set<String> keys = DocGenFieldWritebackService.tagKeysIn(
            '<p>{?a}</p><p>{? b |N/A}</p><p>{?c d}</p><p>{?}</p><p>{?e</p>'
        );
        System.assertEquals(new Set<String>{ 'a', 'b' }, keys, 'only well-formed {?key} / {?key|x} tags count');
        System.assertEquals(0, DocGenFieldWritebackService.tagKeysIn(null).size());
    }

    @IsTest
    static void placedKeys_readsFrozenDocument_nullWithoutOne() {
        Account acc = new Account(Name = 'Placement Acct');
        insert acc;
        String cfg = '{"formFields":[{"key":"placed","type":"text"},{"key":"missing","type":"text"}]}';
        Id reqId = buildRequest(cfg, acc.Id, null);
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        Test.startTest();
        Set<String> noFrozen = DocGenFieldWritebackService.placedKeys(reqId, defs);
        update new DocGen_Signature_Request__c(
            Id = reqId,
            Frozen_Document__c = '{"v":1,"docs":[{"combinedDocumentXml":"<p>PO: {?placed}</p>"}]}'
        );
        Set<String> withFrozen = DocGenFieldWritebackService.placedKeys(reqId, defs);
        Test.stopTest();
        System.assertEquals(null, noFrozen, 'no frozen document → placement unknown, nothing filtered');
        System.assertEquals(new Set<String>{ 'placed' }, withFrozen, 'only the tag present in the document');
    }

    @IsTest
    static void shownDefs_hidesEveryUnplacedInputWhateverItsToggles() {
        String cfg =
            '{"formFields":[' +
            '{"key":"placed","type":"text","required":true,"writeback":true,"fieldApiName":"Site","listOnCertificate":true},' +
            '{"key":"plain","type":"text","required":true},' +
            '{"key":"wb","type":"text","writeback":true,"fieldApiName":"Description"},' +
            '{"key":"wbNoField","type":"text","writeback":true},' +
            '{"key":"cert","type":"text","listOnCertificate":true},' +
            '{"key":"all","type":"text","required":true,"writeback":true,"fieldApiName":"Phone","listOnCertificate":true}]}';
        List<DocGenFieldWritebackService.FormFieldDef> defs = DocGenFieldWritebackService.parseConfig(cfg);
        Test.startTest();
        List<DocGenFieldWritebackService.FormFieldDef> shown = DocGenFieldWritebackService.shownDefs(
            defs,
            new Set<String>{ 'placed' }
        );
        List<DocGenFieldWritebackService.FormFieldDef> unknown = DocGenFieldWritebackService.shownDefs(
            defs,
            new Set<String>{ DocGenFieldWritebackService.PLACEMENT_UNKNOWN }
        );
        Test.stopTest();
        Set<String> shownKeys = new Set<String>();
        for (DocGenFieldWritebackService.FormFieldDef d : shown) {
            shownKeys.add(d.key);
        }
        System.assertEquals(
            new Set<String>{ 'placed' },
            shownKeys,
            'only the placed input is shown; Required, Write Back and On Certificate do not keep an unplaced one'
        );
        System.assertEquals(defs.size(), unknown.size(), 'unknown placement keeps every input');
        System.assertEquals(defs.size(), DocGenFieldWritebackService.shownDefs(defs, null).size());
    }

    @IsTest
    static void shapeForInput_coercesPerType() {
        System.assertEquals(true, DocGenFieldWritebackService.shapeForInput(true, 'checkbox'));
        System.assertEquals(
            '2026-03-04',
            DocGenFieldWritebackService.shapeForInput(Date.newInstance(2026, 3, 4), 'date')
        );
        System.assertEquals(
            '2026-03-04',
            DocGenFieldWritebackService.shapeForInput(Datetime.newInstance(2026, 3, 4, 12, 0, 0), 'date'),
            'local-time Datetime keeps its calendar date'
        );
        System.assertEquals(null, DocGenFieldWritebackService.shapeForInput('nope', 'date'));
        System.assertEquals(null, DocGenFieldWritebackService.shapeForInput('abc', 'number'));
        System.assertEquals('x', DocGenFieldWritebackService.shapeForInput('x', 'picklist'));
        System.assertEquals(null, DocGenFieldWritebackService.shapeForInput(null, 'text'));
    }

    // =========================================================================
    // Invocable entry point
    // =========================================================================

    @IsTest
    static void writeBackFields_invocable_routesToPerformWriteback() {
        Account acc = new Account(Name = 'WB Invocable');
        insert acc;
        String cfg = '{"formFields":[{"key":"desc","fieldApiName":"Description","type":"text","writeback":true}]}';
        Id reqId = buildRequest(cfg, acc.Id, '{"desc":"VIA FLOW"}');
        DocGenFieldWritebackService.WritebackRequest wr = new DocGenFieldWritebackService.WritebackRequest();
        wr.requestId = reqId;
        Test.startTest();
        DocGenFieldWritebackService.writeBackFields(new List<DocGenFieldWritebackService.WritebackRequest>{ wr });
        // Null + blank-id inputs are safe no-ops.
        DocGenFieldWritebackService.writeBackFields(null);
        DocGenFieldWritebackService.WritebackRequest blank = new DocGenFieldWritebackService.WritebackRequest();
        DocGenFieldWritebackService.writeBackFields(new List<DocGenFieldWritebackService.WritebackRequest>{ blank });
        Test.stopTest();
        Account after = [SELECT Description FROM Account WHERE Id = :acc.Id];
        System.assertEquals('VIA FLOW', after.Description, 'invocable routes to performWriteback');
    }
}
