// DocGen E2E Test 12 — size check for a list inside another list (#730)
// Run: sf apex run --target-org <org> -f scripts/e2e-12-nested-list-scout.apex
// Depends on: nothing (creates its own data inside a savepoint and rolls it back)
// Expected: PASS: N  FAIL: 0
//
// The record-page size check (scout) counted every list with "lookup = record Id".
// For Account -> Contacts -> Cases, a Case's ContactId never equals the Account Id,
// so the nested list always counted 0 and a large one never tripped the check. Now
// it is counted through its parent with a semi-join, which runs in USER_MODE here
// against real sharing, not just in a test context. The giant-query path must still
// never be handed a nested list: its batch harvests "lookup = record Id" too.

Integer pass = 0;
Integer fail = 0;

void check(String name, Boolean ok, String detail) {
    if (ok) {
        pass++;
        System.debug(name + ': PASS — ' + detail);
    } else {
        fail++;
        System.debug(name + ': FAIL — ' + detail);
    }
}

String nestedConfig(String contactsWhere) {
    return '{"v":3,"root":"Account","nodes":[' +
        '{"id":"n0","object":"Account","fields":["Name"],"parentNode":null,"lookupField":null,"relationshipName":null},' +
        '{"id":"n1","object":"Contact","fields":["LastName"],"parentNode":"n0","lookupField":"AccountId","relationshipName":"Contacts"' +
        (contactsWhere == null ? '' : ',"where":"' + contactsWhere + '"') +
        '},' +
        '{"id":"n2","object":"Case","fields":["Subject"],"parentNode":"n1","lookupField":"ContactId","relationshipName":"Cases"}]}';
}

Savepoint sp = Database.setSavepoint();
try {
    Account acc = new Account(Name = 'E2E-12 Nested Scout');
    Account other = new Account(Name = 'E2E-12 Other');
    insert new List<Account>{ acc, other };
    List<Contact> contacts = new List<Contact>();
    for (Integer i = 1; i <= 3; i++) {
        contacts.add(new Contact(LastName = 'E2E12 Mid ' + i, AccountId = acc.Id));
    }
    Contact stranger = new Contact(LastName = 'E2E12 Stranger', AccountId = other.Id);
    contacts.add(stranger);
    insert contacts;
    // 100 Cases on each of the Account's 3 Contacts, and 2 on another Account's Contact
    // that no count for this Account may include.
    List<Case> cases = new List<Case>();
    for (Integer c = 0; c < 3; c++) {
        for (Integer j = 0; j < 100; j++) {
            cases.add(new Case(Subject = 'E2E12 ' + c + '-' + j, ContactId = contacts[c].Id, Origin = 'Web'));
        }
    }
    cases.add(new Case(Subject = 'E2E12 stranger 1', ContactId = stranger.Id, Origin = 'Web'));
    cases.add(new Case(Subject = 'E2E12 stranger 2', ContactId = stranger.Id, Origin = 'Web'));
    insert cases;

    // 1. The nested list is counted through its parent (was always 0).
    try {
        Map<String, Integer> counts = DocGenDataRetriever.scoutChildCounts(acc.Id, nestedConfig(null));
        check(
            'NESTED COUNT',
            counts.get('Contacts') == 3 && counts.get('Cases') == 300,
            'counts=' + JSON.serialize(counts)
        );
    } catch (Exception e) {
        check('NESTED COUNT', false, e.getMessage());
    }

    // 2. The parent list's WHERE narrows the nested count.
    try {
        Map<String, Integer> counts = DocGenDataRetriever.scoutChildCounts(
            acc.Id,
            nestedConfig('LastName = \'E2E12 Mid 1\'')
        );
        check('PARENT FILTER', counts.get('Cases') == 100, 'counts=' + JSON.serialize(counts));
    } catch (Exception e) {
        check('PARENT FILTER', false, e.getMessage());
    }

    // 3. The runner scout names the nested list and offers only the direct list to the
    //    giant path.
    try {
        DocGen_Template__c tpl = new DocGen_Template__c(
            Name = 'E2E-12 Nested Scout',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = nestedConfig(null)
        );
        insert tpl;
        Map<String, Object> scout = DocGenController.scoutChildCounts(acc.Id, tpl.Id);
        Map<String, Map<String, Object>> childNodes = (Map<String, Map<String, Object>>) scout.get('childNodes');
        Map<String, String> nested = (Map<String, String>) scout.get('nestedLists');
        check(
            'RUNNER SCOUT',
            childNodes.keySet().equals(new Set<String>{ 'Contacts' }) && nested.get('Cases') == 'Contacts',
            'childNodes=' + childNodes.keySet() + ' nestedLists=' + JSON.serialize(nested)
        );
    } catch (Exception e) {
        check('RUNNER SCOUT', false, e.getMessage());
    }

    // 4. The Flow router keeps the nested list synchronous. 300 rows is past the PDF
    //    estimate (1 MB + 10 KB a row > 3.6 MB), so routing on it would hand the batch
    //    a list it renders empty.
    try {
        DocGenGiantQueryRouter.Decision d = DocGenGiantQueryRouter.decide(acc.Id, nestedConfig(null), 'PDF');
        check('ROUTER', d.useGiantPath == false && d.counts.get('Cases') == 300, d.reason);
    } catch (Exception e) {
        check('ROUTER', false, e.getMessage());
    }
} finally {
    Database.rollback(sp);
}

System.debug('E2E-12 NESTED LIST SCOUT - PASS: ' + pass + '  FAIL: ' + fail + (fail == 0 ? '  ALL TESTS PASSED' : ''));
