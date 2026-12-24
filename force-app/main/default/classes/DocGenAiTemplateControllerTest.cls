/**
 * Proves the whole pipeline minus the model: provider -> staging field ->
 * validator -> ContentVersion -> readable by the Designer's existing loader.
 * Runs anywhere, no Einstein entitlement.
 */
@isTest
private class DocGenAiTemplateControllerTest {
    private static DocGen_Template__c makeTemplate() {
        DocGen_Template__c t = new DocGen_Template__c(
            Name = 'AI Spike Template',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name',
            Is_Active__c = true
        );
        insert t;
        return t;
    }

    /** Provider that returns exactly what a test wants, or throws on demand. */
    private class FakeProvider implements DocGenAiProvider {
        private String response;
        private Boolean shouldThrow;
        private Boolean available = true;
        FakeProvider(String response) {
            this.response = response;
            this.shouldThrow = false;
        }
        FakeProvider(Boolean shouldThrow) {
            this.shouldThrow = shouldThrow;
        }
        public Boolean isAvailable() {
            return this.available;
        }
        public String getName() {
            return 'Fake';
        }
        public String generateHtml(String prompt) {
            if (this.shouldThrow) {
                throw new FakeProviderException('einstein is unhappy');
            }
            return this.response;
        }
    }

    // Deliberately NOT DocGenEinsteinProvider.DocGenAiException — that class
    // only compiles in an Einstein-enabled org, and this suite has to run
    // everywhere. See DocGenAiProviderFactory for the same constraint.
    private class FakeProviderException extends Exception {
    }

    @isTest
    static void endToEndGenerationWritesAReadableBody() {
        DocGen_Template__c t = makeTemplate();

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'Build me an invoice for the Account object.',
            null
        );
        Test.stopTest();

        System.assertNotEquals(null, res, 'a result is expected');
        System.assertEquals('Stub', res.providerName, 'the factory must hand back the stub under test');
        System.assertNotEquals(null, res.contentVersionId, 'a ContentVersion must have been written');
        System.assert(res.rawLength > 0, 'raw output length should be reported');

        // The Designer reads it back through the existing loader — the whole
        // point of reusing saveHtmlTemplateBody rather than a bespoke write.
        String loaded = DocGenController.getHtmlTemplateBody(t.Id);
        System.assertNotEquals(null, loaded, 'the Designer loader must find the body');
        System.assertEquals(res.html, loaded, 'what the Designer loads is what the validator produced');
        System.assert(!loaded.containsIgnoreCase('display:flex'), 'the SAVED body must be the sanitized one');
        System.assert(!loaded.containsIgnoreCase('rgba('), 'the SAVED body must be the sanitized one');

        // Raw output is staged for comparison, and is NOT the sanitized version.
        DocGen_Template__c reread = [SELECT Draft_Body__c FROM DocGen_Template__c WHERE Id = :t.Id];
        System.assertNotEquals(null, reread.Draft_Body__c, 'raw output should be staged');
        System.assert(
            reread.Draft_Body__c.containsIgnoreCase('display: flex'),
            'the staging field holds the RAW model output'
        );
        System.assertNotEquals(reread.Draft_Body__c, loaded, 'staged raw and saved clean must differ');
    }

    @isTest
    static void portwoodAdminStagesTheRawOutputInUserMode() {
        // The staging update runs in user mode, so it must still succeed for a user whose
        // only Portwood access is DocGen_Admin, the one permission set that grants this class.
        Profile standard = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User admin = new User(
            Alias = 'dgaiadm',
            Email = 'docgen-ai-admin-test@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'DocGen AI Admin Test',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = standard.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            Username = 'docgen-ai-admin-test.' +
                UserInfo.getOrganizationId() +
                '.' +
                System.currentTimeMillis() +
                '@example.com'
        );
        PermissionSet portwoodAdmin = [
            SELECT Id
            FROM PermissionSet
            WHERE Name IN ('DocGen_Admin', 'portwoodglobal__DocGen_Admin')
            LIMIT 1
        ];
        // Setup-object DML runs in its own runAs block to avoid MIXED_DML_OPERATION.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert admin;
            insert new PermissionSetAssignment(AssigneeId = admin.Id, PermissionSetId = portwoodAdmin.Id);
        }

        System.runAs(admin) {
            DocGen_Template__c t = makeTemplate();
            Test.startTest();
            DocGenAiTemplateController.generateTemplateBody(t.Id, 'Build me an invoice for the Account object.', null);
            Test.stopTest();

            DocGen_Template__c reread = [SELECT Draft_Body__c FROM DocGen_Template__c WHERE Id = :t.Id];
            System.assertNotEquals(null, reread.Draft_Body__c, 'a DocGen_Admin user stages the raw output');
        }
    }

    @isTest
    static void findingsAreReportedToTheCaller() {
        DocGen_Template__c t = makeTemplate();
        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'anything',
            null
        );
        Test.stopTest();

        System.assert(res.findings.size() > 0, 'the author must be told what changed');
        System.assert(res.removedCount > 0, 'the dirty sample has removals');
        System.assert(res.repairedCount > 0, 'the dirty sample has repairs');
        Boolean sawDetail = false;
        for (DocGenAiHtmlValidator.Finding f : res.findings) {
            System.assertNotEquals(null, f.rule, 'every finding names a rule');
            System.assert(String.isNotBlank(f.detail), 'every finding explains itself: ' + f.rule);
            if (f.rule.containsIgnoreCase('rgba')) {
                sawDetail = true;
            }
        }
        System.assert(sawDetail, 'the rgba repair must be surfaced by name');
    }

    @isTest
    static void providerIsSwappable() {
        DocGen_Template__c t = makeTemplate();
        String canned = '<html><body><p style="opacity:0.5">{Name}</p></body></html>';
        DocGenAiProviderFactory.setProvider(new FakeProvider(canned));

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'x',
            null
        );
        Test.stopTest();

        System.assertEquals('Fake', res.providerName, 'the seam must be honoured');
        System.assert(!res.html.contains('opacity'), 'the validator still runs on a swapped provider');
    }

    @isTest
    static void providerFailureSurfacesAnActionableMessage() {
        DocGen_Template__c t = makeTemplate();
        DocGenAiProviderFactory.setProvider(new FakeProvider(true));

        Test.startTest();
        Boolean threw = false;
        try {
            DocGenAiTemplateController.generateTemplateBody(t.Id, 'x', null);
        } catch (Exception e) {
            threw = true;
            System.assert(
                e.getMessage().containsIgnoreCase('einstein'),
                'the underlying reason must reach the UI: ' + e.getMessage()
            );
        }
        Test.stopTest();
        System.assert(threw, 'a provider failure must not be swallowed');
    }

    @isTest
    static void guardsRejectMissingInput() {
        DocGen_Template__c t = makeTemplate();
        Integer caught = 0;
        Test.startTest();
        try {
            DocGenAiTemplateController.generateTemplateBody(null, 'x', null);
        } catch (Exception e) {
            caught++;
        }
        try {
            DocGenAiTemplateController.generateTemplateBody(t.Id, '   ', null);
        } catch (Exception e) {
            caught++;
        }
        Test.stopTest();
        System.assertEquals(2, caught, 'both guards must fire');
    }

    @isTest
    static void editModeRunsTheEditGuardAndFlagsLostTags() {
        DocGen_Template__c t = makeTemplate();
        String previous =
            '<!DOCTYPE html><html><head><style>@page{size:Letter portrait;}</style></head><body>' +
            '<h1>{Account.Name}</h1><table><tr><td>{Name}</td><td>{Amount:currency}</td></tr></table>' +
            '</body></html>';
        // The model "edits" but silently loses a binding — the failure the guard exists for.
        String mangled =
            '<!DOCTYPE html><html><head><style>@page{size:Letter portrait;}</style></head><body>' +
            '<h1 style="color:#184d47;">{Account.Name}</h1><table><tr><td>{Name}</td><td>&nbsp;</td></tr></table>' +
            '</body></html>';
        DocGenAiProviderFactory.setProvider(new FakeProvider(mangled));

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'make the heading dark green',
            previous
        );
        Test.stopTest();

        System.assertEquals(true, res.wasEdit, 'passing a previous body means this was an edit');
        Boolean flagged = false;
        for (DocGenAiHtmlValidator.Finding f : res.findings) {
            if (f.rule == 'Merge tags lost in the edit') {
                flagged = true;
                System.assert(f.detail.contains('{Amount:currency}'), 'the lost tag is named: ' + f.detail);
            }
        }
        System.assert(flagged, 'the edit guard must run on an edit: ' + res.findings);
        System.assert(res.warningCount > 0, 'guard findings must count toward the warnings');
        System.assert(
            res.summary.containsIgnoreCase('check it'),
            'the summary must lead with the problem: ' + res.summary
        );
    }

    @isTest
    static void aFaithfulEditReportsCleanly() {
        DocGen_Template__c t = makeTemplate();
        String previous =
            '<!DOCTYPE html><html><head><style>@page{size:Letter portrait;}</style></head><body>' +
            '<h1>{Account.Name}</h1><table><tr><td>{Name}</td></tr></table></body></html>';
        String edited = previous.replace('<h1>', '<h1 style="color:#184d47;">');
        DocGenAiProviderFactory.setProvider(new FakeProvider(edited));

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'make the heading dark green',
            previous
        );
        Test.stopTest();

        System.assertEquals(true, res.wasEdit);
        System.assert(res.html.contains('#184d47'), 'the requested change must be present');
        System.assert(res.html.contains('{Account.Name}'), 'and everything else preserved');
        for (DocGenAiHtmlValidator.Finding f : res.findings) {
            System.assertNotEquals('Merge tags lost in the edit', f.rule, 'nothing was lost, so do not cry wolf');
        }
        System.assert(res.summary.containsIgnoreCase('survived'), 'a clean edit should say so: ' + res.summary);
    }

    @isTest
    static void theValidatorsOwnRemovalsAreNotBlamedOnTheEdit() {
        // The validator strips {!} and rewrites {!Field} by design. Comparing a
        // RAW previous body against a SANITIZED result reported both as "lost in
        // the edit" — a false alarm on the guard's most important signal.
        DocGen_Template__c t = makeTemplate();
        String previous = '<html><body><p>{Name}</p><td>Industry {!}</td><p>{!Account.Name}</p></body></html>';
        // A faithful edit: only the colour changed. The {!} / {!Field} handling
        // is entirely the validator's doing, on both sides.
        String edited = '<html><body><p style="color:#184d47;">{Name}</p><td>Industry {!}</td><p>{!Account.Name}</p></body></html>';
        DocGenAiProviderFactory.setProvider(new FakeProvider(edited));

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'make it green',
            previous
        );
        Test.stopTest();

        for (DocGenAiHtmlValidator.Finding f : res.findings) {
            System.assertNotEquals(
                'Merge tags lost in the edit',
                f.rule,
                'the validator cleaning both sides is not a loss: ' + f.detail
            );
        }
    }

    @isTest
    static void aRefusalNeverOverwritesTheTemplate() {
        // Einstein intermittently answers a good prompt with "I don't know."
        // The old code saved it, replacing a 6,883-character template with 13.
        // Nothing downstream can recover from that, so it must be refused here.
        DocGen_Template__c t = makeTemplate();
        String previous = '<!DOCTYPE html><html><body><h1>{Account.Name}</h1><p>{Name}</p></body></html>';
        DocGenAiTemplateController.generateTemplateBody(t.Id, 'seed', null); // establish a body
        String bodyBefore = DocGenController.getHtmlTemplateBody(t.Id);

        DocGenAiProviderFactory.setProvider(new FakeProvider('I don\'t know.'));

        Test.startTest();
        Boolean threw = false;
        try {
            DocGenAiTemplateController.generateTemplateBody(t.Id, 'make the header green', previous);
        } catch (Exception e) {
            threw = true;
            System.assert(
                e.getMessage().containsIgnoreCase('has NOT been changed'),
                'the author must be told the template is intact: ' + e.getMessage()
            );
            System.assert(e.getMessage().contains('I don\'t know.'), 'quote what came back: ' + e.getMessage());
        }
        Test.stopTest();

        System.assert(threw, 'a refusal must not be treated as a document');
        System.assertEquals(
            bodyBefore,
            DocGenController.getHtmlTemplateBody(t.Id),
            'THE TEMPLATE MUST BE UNTOUCHED — this is the whole point'
        );
    }

    @isTest
    static void shortProseIsRefusedButRealHtmlIsAccepted() {
        DocGen_Template__c t = makeTemplate();
        DocGenAiProviderFactory.setProvider(new FakeProvider('Sure! Here is a summary of what I would do.'));
        Integer caught = 0;
        Test.startTest();
        try {
            DocGenAiTemplateController.generateBodyPreview('x');
        } catch (Exception e) {
            caught++;
            System.assert(e.getMessage().containsIgnoreCase('nothing was saved'), e.getMessage());
        }
        // A real document of adequate length passes.
        String realDoc =
            '<!DOCTYPE html><html><head><style>@page{size:Letter portrait;}</style></head><body>' +
            '<table><tr><td>{Name}</td></tr></table><p>' +
            'x'.repeat(200) +
            '</p></body></html>';
        DocGenAiProviderFactory.setProvider(new FakeProvider(realDoc));
        DocGenAiTemplateController.GenerationResult ok = DocGenAiTemplateController.generateBodyPreview('x');
        Test.stopTest();
        System.assertEquals(1, caught, 'prose must be refused');
        System.assert(ok.html.contains('{Name}'), 'real HTML must pass through');
    }

    @isTest
    static void generatingFreshDoesNotRunTheEditGuard() {
        DocGen_Template__c t = makeTemplate();
        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateTemplateBody(
            t.Id,
            'a fresh invoice',
            null
        );
        Test.stopTest();
        System.assertEquals(false, res.wasEdit, 'no previous body means this was not an edit');
        for (DocGenAiHtmlValidator.Finding f : res.findings) {
            System.assertNotEquals('Merge tags lost in the edit', f.rule, 'there was nothing to lose');
        }
    }

    @isTest
    static void previewGeneratesWithoutTouchingAnyRecord() {
        // The wizard calls this before the template record exists, so it must
        // not write a ContentVersion, a Draft_Body__c, or anything else.
        Integer cvBefore = [SELECT COUNT() FROM ContentVersion];

        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.generateBodyPreview(
            'an invoice for the Account object'
        );
        Test.stopTest();

        System.assertNotEquals(null, res.html, 'HTML must come back');
        System.assert(res.html.length() > 0, 'and it must be non-empty');
        System.assertEquals(null, res.contentVersionId, 'preview must NOT save a ContentVersion');
        System.assertEquals(false, res.wasEdit, 'a preview is never an edit');
        System.assertEquals('Stub', res.providerName);
        System.assert(res.findings.size() > 0, 'the validator still runs and still reports');
        System.assert(!res.html.containsIgnoreCase('display:flex'), 'and still sanitizes');
        System.assertEquals(cvBefore, [SELECT COUNT() FROM ContentVersion], 'nothing may be persisted');
    }

    @isTest
    static void previewRejectsABlankPrompt() {
        Test.startTest();
        Boolean threw = false;
        try {
            DocGenAiTemplateController.generateBodyPreview('  ');
        } catch (Exception e) {
            threw = true;
        }
        Test.stopTest();
        System.assert(threw, 'a blank prompt must not reach the model');
    }

    @isTest
    static void validateOnlyRunsWithoutGenerating() {
        Test.startTest();
        DocGenAiTemplateController.GenerationResult res = DocGenAiTemplateController.validateOnly(
            '<div style="border-radius:4pt;background:rgba(0,0,0,0.5)">x</div>'
        );
        Test.stopTest();
        System.assert(!res.html.contains('border-radius'), 'still sanitizes');
        System.assert(!res.html.contains('rgba('), 'still sanitizes');
        System.assert(res.findings.size() >= 2, 'still reports');
    }

    @isTest
    static void availabilityIsReportedNotThrown() {
        Test.startTest();
        Boolean available = DocGenAiTemplateController.isAiAvailable();
        Test.stopTest();
        // Under test the factory hands back the stub, which is always available.
        System.assertEquals(true, available, 'availability must be a boolean, never an exception');
    }

    @isTest
    static void providerClassNameComesFromSettings() {
        // An admin can point Portwood at their own class without editing Apex.
        System.assertEquals(
            'DocGenEinsteinProvider',
            DocGenAiProviderFactory.configuredProviderClass(),
            'blank settings fall back to the documented default'
        );
        System.assertEquals(
            'DocGen_HTML_Body',
            DocGenAiProviderFactory.configuredPromptTemplate(),
            'blank settings fall back to the documented default'
        );

        DocGen_Settings__c s = DocGen_Settings__c.getOrgDefaults();
        s.AI_Provider_Class__c = '  MyOwnProvider  ';
        s.AI_Prompt_Template__c = 'My_Template';
        upsert s;

        Test.startTest();
        System.assertEquals('MyOwnProvider', DocGenAiProviderFactory.configuredProviderClass(), 'trimmed and honoured');
        System.assertEquals('My_Template', DocGenAiProviderFactory.configuredPromptTemplate(), 'honoured');
        Test.stopTest();
    }

    @isTest
    static void aClassThatDoesNotImplementTheInterfaceSaysSo() {
        // Named but wrong. Reporting "AI unavailable" would send an admin
        // hunting a missing entitlement that is not missing.
        DocGenAiProvider p = new DocGenAiProviderFactory.DocGenUnavailableProvider(
            'The class "Foo" does not implement the DocGenAiProvider interface, so Portwood cannot use it.'
        );
        System.assertEquals(false, p.isAvailable());
        Test.startTest();
        Boolean threw = false;
        try {
            p.generateHtml('x');
        } catch (DocGenAiProviderFactory.DocGenAiUnavailableException e) {
            threw = true;
            System.assert(
                e.getMessage().contains('does not implement'),
                'the real reason must reach the admin: ' + e.getMessage()
            );
        }
        Test.stopTest();
        System.assert(threw);
    }

    @isTest
    static void unavailableProviderIsHonestRatherThanBroken() {
        // What an org with no Einstein classes gets. It must report false and
        // give an actionable message, never blow up on the availability probe.
        DocGenAiProvider p = new DocGenAiProviderFactory.DocGenUnavailableProvider();
        System.assertEquals(false, p.isAvailable());
        System.assertEquals('Unavailable', p.getName());
        Test.startTest();
        Boolean threw = false;
        try {
            p.generateHtml('anything');
        } catch (DocGenAiProviderFactory.DocGenAiUnavailableException e) {
            threw = true;
            System.assert(
                e.getMessage().containsIgnoreCase('Copy AI Prompt'),
                'must point at the fallback path: ' + e.getMessage()
            );
        }
        Test.stopTest();
        System.assert(threw, 'generating with no provider must fail loudly, not silently');
    }

    @isTest
    static void stubHonoursACannedResponse() {
        DocGenAiProvider p = new DocGenAiStubProvider('<p>canned</p>');
        System.assertEquals('<p>canned</p>', p.generateHtml('ignored'));
        System.assertEquals(true, p.isAvailable());
        System.assertEquals('Stub', p.getName());
    }
}
