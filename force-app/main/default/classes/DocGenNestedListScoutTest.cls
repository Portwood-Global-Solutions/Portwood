/**
 * #730: the record-page size check (scout) and the giant-query routing for a list nested
 * inside another list, here Account -> Contacts -> Cases.
 *
 * The scout counted every node with "lookup = record Id". A Case's ContactId never equals
 * an Account Id, so a nested list always counted 0 and never tripped the size check. Once
 * it is counted, the giant-query batch must still never be handed it: the batch harvests
 * "lookup = record Id" too, so it would find none of its rows.
 */
@IsTest
private class DocGenNestedListScoutTest {
    private static final String ROOT_NODE = '{"id":"n0","object":"Account","fields":["Name"],"parentNode":null,"lookupField":null,"relationshipName":null}';
    private static final String CASES_NODE = '{"id":"n2","object":"Case","fields":["Subject"],"parentNode":"n1","lookupField":"ContactId","relationshipName":"Cases"}';

    @TestSetup
    static void setup() {
        TestDataFactory.createStandardTestData();
    }

    /** Account -> Contacts -> Cases, with optional extra keys on the Contacts node. */
    private static String nestedConfig(String contactsExtras) {
        return '{"v":3,"root":"Account","nodes":[' +
            ROOT_NODE +
            ',{"id":"n1","object":"Contact","fields":["LastName"],"parentNode":"n0","lookupField":"AccountId",' +
            '"relationshipName":"Contacts"' +
            (String.isBlank(contactsExtras) ? '' : ',' + contactsExtras) +
            '},' +
            CASES_NODE +
            ']}';
    }

    /**
     * Puts casesPerContact Cases on each of the standard Account's 3 Contacts, plus 2 on a
     * Contact of another Account, which no count for the standard Account may include.
     */
    private static Account seedCases(Integer casesPerContact) {
        Account acc = TestDataFactory.getTestAccount();
        Account other = new Account(Name = 'Other Account');
        insert other;
        Contact stranger = new Contact(LastName = 'Stranger', AccountId = other.Id);
        insert stranger;

        List<Case> cases = new List<Case>();
        for (Contact c : TestDataFactory.getTestContacts()) {
            for (Integer i = 0; i < casesPerContact; i++) {
                cases.add(new Case(Subject = c.LastName + ' case ' + i, ContactId = c.Id, Origin = 'Web'));
            }
        }
        cases.add(new Case(Subject = 'Stranger case 1', ContactId = stranger.Id, Origin = 'Web'));
        cases.add(new Case(Subject = 'Stranger case 2', ContactId = stranger.Id, Origin = 'Web'));
        insert cases;
        return acc;
    }

    private static List<Object> nodesOf(String config) {
        return (List<Object>) ((Map<String, Object>) JSON.deserializeUntyped(config)).get('nodes');
    }

    @IsTest
    static void scoutCountsANestedListThroughItsParent() {
        Account acc = seedCases(4);

        Test.startTest();
        Map<String, Integer> counts = DocGenDataRetriever.scoutChildCounts(acc.Id, nestedConfig(null));
        Test.stopTest();

        System.assertEquals(3, counts.get('Contacts'), 'The direct list still counts against the record');
        System.assertEquals(
            12,
            counts.get('Cases'),
            'The nested list counts every Case under the record\'s Contacts, and none of another Account\'s'
        );
    }

    @IsTest
    static void theParentListFilterNarrowsTheNestedCount() {
        Account acc = seedCases(4);
        String config = nestedConfig('"where":"LastName = \'Contact 1\'"');

        Test.startTest();
        Map<String, Integer> counts = DocGenDataRetriever.scoutChildCounts(acc.Id, config);
        Test.stopTest();

        System.assertEquals(1, counts.get('Contacts'), 'The filter applies to the direct list');
        System.assertEquals(4, counts.get('Cases'), 'Only Cases under the Contacts the filter keeps are counted');
    }

    @IsTest
    static void aNestedListItCannotCountIsLeftOutNotReportedEmpty() {
        Account acc = seedCases(2);
        // A semi-join cannot carry the parent's LIMIT, so counting every Contact's Cases
        // would overstate a list the merge caps. Leave it uncounted instead.
        String limited = nestedConfig('"limit":"1"');
        // SOQL cannot nest a semi-join inside another, so a list three levels down stays
        // uncounted, as it was before #730.
        String deeper =
            '{"v":3,"root":"Account","nodes":[' +
            ROOT_NODE +
            ',{"id":"n1","object":"Contact","fields":["LastName"],"parentNode":"n0","lookupField":"AccountId","relationshipName":"Contacts"},' +
            CASES_NODE +
            ',{"id":"n3","object":"CaseComment","fields":["CommentBody"],"parentNode":"n2","lookupField":"ParentId","relationshipName":"CaseComments"}]}';

        Test.startTest();
        Map<String, Integer> limitedCounts = DocGenDataRetriever.scoutChildCounts(acc.Id, limited);
        Map<String, Integer> deeperCounts = DocGenDataRetriever.scoutChildCounts(acc.Id, deeper);
        Test.stopTest();

        System.assertEquals(false, limitedCounts.containsKey('Cases'), 'A nested list under a limited parent');
        System.assertEquals(6, deeperCounts.get('Cases'), 'Two levels down is counted');
        System.assertEquals(false, deeperCounts.containsKey('CaseComments'), 'Three levels down is not');
    }

    @IsTest
    static void nestedListsAreNamedAndNeverGiantQueryCandidates() {
        String config = nestedConfig(null);
        List<Object> nodes = nodesOf(config);

        System.assertEquals(
            new Map<String, String>{ 'Cases' => 'Contacts' },
            DocGenDataRetriever.nestedListParents(config),
            'Each nested list is mapped to the list it sits inside'
        );
        System.assertEquals(true, DocGenDataRetriever.isGiantQueryCandidate((Map<String, Object>) nodes[1], nodes));
        System.assertEquals(false, DocGenDataRetriever.isGiantQueryCandidate((Map<String, Object>) nodes[2], nodes));
        System.assertEquals(
            true,
            DocGenDataRetriever.nestedListParents('Name, (SELECT LastName FROM Contacts)').isEmpty(),
            'A V1 flat config has no nested lists'
        );
    }

    @IsTest
    static void runnerScoutOffersOnlyDirectListsToTheGiantPath() {
        Account acc = seedCases(2);
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        tpl.Query_Config__c = nestedConfig(null);
        Database.update(tpl, AccessLevel.SYSTEM_MODE);

        Test.startTest();
        Map<String, Object> scout = DocGenController.scoutChildCounts(acc.Id, tpl.Id);
        Test.stopTest();

        Map<String, Integer> counts = (Map<String, Integer>) scout.get('counts');
        Map<String, Map<String, Object>> childNodes = (Map<String, Map<String, Object>>) scout.get('childNodes');
        Map<String, String> nestedLists = (Map<String, String>) scout.get('nestedLists');
        System.assertEquals(6, counts.get('Cases'), 'The runner sees the real nested count');
        System.assertEquals(
            new Set<String>{ 'Contacts' },
            childNodes.keySet(),
            'A nested node is never offered to the giant path, which would harvest none of its rows'
        );
        System.assertEquals(new Map<String, String>{ 'Cases' => 'Contacts' }, nestedLists);
    }

    @IsTest
    static void flowRouterNeverRoutesANestedList() {
        // 300 Cases is past the PDF estimate (1 MB + 10 KB a row > 3.6 MB). Before #730 the
        // scout counted them 0; counted now, they must still not reach the batch.
        Account acc = seedCases(100);
        String config = nestedConfig(null);

        Test.startTest();
        DocGenGiantQueryRouter.Decision d = DocGenGiantQueryRouter.decide(acc.Id, config, 'PDF');
        Test.stopTest();

        System.assertEquals(300, d.counts.get('Cases'));
        System.assertEquals(false, d.useGiantPath, 'A nested list stays synchronous: ' + d.reason);
        System.assertEquals(null, DocGenGiantQueryRouter.resolveNodeConfig(acc.Id, config, 'Cases'));
        System.assertNotEquals(null, DocGenGiantQueryRouter.resolveNodeConfig(acc.Id, config, 'Contacts'));
    }

    private static String loopDocXml() {
        return TestDataFactory.buildMinimalDocXml('{#Contacts}{LastName} {/Contacts}');
    }

    @IsTest
    static void officeHeapPressureSaysTooMuchDataNotCheckTheTemplate() {
        Account acc = TestDataFactory.getTestAccount();
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        TestDataFactory.createValidDocxFile(tpl.Id, loopDocXml());
        DocGenService.forceHeapPressureForTest = true;
        DocGenService.HEAP_CHECK_EVERY_N_ITERS = 1;

        String message = null;
        Test.startTest();
        try {
            DocGenController.generateDocumentParts(tpl.Id, acc.Id, null, null);
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'Heap pressure must surface as an error');
        System.assert(message.contains('too much related data'), message);
        System.assert(message.contains('"Contacts" list'), 'Names the list: ' + message);
        System.assert(!message.contains('switching to giant-query path'), 'Nothing switches here: ' + message);
        System.assert(!message.contains('check the template configuration'), 'Not a template problem: ' + message);
    }

    @IsTest
    static void flowActionHeapPressureSaysTooMuchData() {
        Account acc = TestDataFactory.getTestAccount();
        DocGen_Template__c tpl = TestDataFactory.getTestTemplate();
        DocGen_Template_Version__c ver = TestDataFactory.getTestTemplateVersion();
        ver.Content_Version_Id__c = TestDataFactory.createValidDocxFile(tpl.Id, loopDocXml()).Id;
        Database.update(ver, AccessLevel.SYSTEM_MODE);
        DocGenService.forceHeapPressureForTest = true;
        DocGenService.HEAP_CHECK_EVERY_N_ITERS = 1;

        DocGenFlowAction.Request req = new DocGenFlowAction.Request();
        req.templateId = tpl.Id;
        req.recordId = acc.Id;

        Test.startTest();
        List<DocGenFlowAction.Response> res = DocGenFlowAction.generateDocument(
            new List<DocGenFlowAction.Request>{ req }
        );
        Test.stopTest();

        System.assertEquals(false, res[0].success);
        System.assert(res[0].errorMessage.contains('too much related data'), res[0].errorMessage);
        System.assert(!res[0].errorMessage.contains('switching to giant-query path'), res[0].errorMessage);
    }

    @IsTest
    static void autoGiantQueryFlowActionHeapPressureOnANestedListSaysTooMuchData() {
        // The #730 shape on the Auto Giant Query action: the router keeps a nested list
        // synchronous (the batch cannot harvest it), so if the merge then runs out of heap
        // the action must say so plainly, not report a switch that never happens.
        Account acc = seedCases(2);
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'Nested HTML ' + Datetime.now().getTime(),
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = nestedConfig(null)
        );
        insert tpl;
        ContentVersion cv = new ContentVersion(
            Title = tpl.Name,
            PathOnClient = 'body.html',
            VersionData = Blob.valueOf(
                '<html><body><h1>{Name}</h1>{#Contacts}<h2>{LastName}</h2>' +
                '{#Cases}<p>{Subject}</p>{/Cases}{/Contacts}</body></html>'
            ),
            FirstPublishLocationId = tpl.Id
        );
        insert cv;
        insert new DocGen_Template_Version__c(Template__c = tpl.Id, Content_Version_Id__c = cv.Id, Is_Active__c = true);
        DocGenService.forceHeapPressureForTest = true;
        DocGenService.HEAP_CHECK_EVERY_N_ITERS = 1;

        DocGenGiantQueryFlowAction.Request req = new DocGenGiantQueryFlowAction.Request();
        req.templateId = tpl.Id;
        req.recordId = acc.Id;
        req.saveToRecord = false;

        Test.startTest();
        List<DocGenGiantQueryFlowAction.Response> res = DocGenGiantQueryFlowAction.generateDocument(
            new List<DocGenGiantQueryFlowAction.Request>{ req }
        );
        Test.stopTest();

        DocGenGiantQueryFlowAction.Response r = res[0];
        System.assertEquals(false, r.success, 'Heap pressure must fail the request');
        System.assertNotEquals(true, r.isGiantQuery, 'A nested list is never sent to the background batch');
        System.assertEquals(0, [SELECT COUNT() FROM DocGen_Job__c], 'No background job is started');
        System.assert(r.errorMessage.contains('too much related data'), r.errorMessage);
        System.assert(r.errorMessage.contains('"Cases" list'), 'Names the nested list: ' + r.errorMessage);
        System.assert(!r.errorMessage.contains('switching to giant-query path'), r.errorMessage);
    }

    @IsTest
    static void userMessageWithoutARelationshipStillReads() {
        HeapPressureException hp = new HeapPressureException('heap');
        System.assert(hp.userMessage().contains('A related list is too large'), hp.userMessage());
    }
}
