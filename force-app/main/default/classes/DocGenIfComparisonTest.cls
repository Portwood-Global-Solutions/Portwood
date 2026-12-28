// CxSAST: Test class — SOQL/DML findings are test data operations, not production code paths
/**
 * #645 — {#IF} equality against a quoted text value must be exact: case-sensitive,
 * and leading zeros count. Numbers, Booleans and the ordering operators keep
 * their existing behaviour.
 */
@IsTest
private class DocGenIfComparisonTest {
    private static final String RULES =
        '{#IF Site = \'Depot-A\'}MATCH{:else}DIFFERENT{/IF}|' +
        '{#IF AccountNumber = \'0012\'}MATCH{:else}DIFFERENT{/IF}|' +
        '{#IF Site != \'Depot-A\'}NOT-EQUAL{:else}EQUAL{/IF}';

    private static String run(String template, Map<String, Object> data) {
        return DocGenService.processXmlForTest(template, data);
    }

    @IsTest
    static void issueScenarioOnRealAccountRecords() {
        List<Account> accs = new List<Account>{
            new Account(Name = 'One', Site = 'Depot-A', AccountNumber = '0012'),
            new Account(Name = 'Two', Site = 'depot-a', AccountNumber = '12'),
            new Account(Name = 'Three', Site = 'Depot-B', AccountNumber = '0130')
        };
        insert accs;

        Map<String, String> outByName = new Map<String, String>();
        Test.startTest();
        for (Account a : accs) {
            Map<String, Object> data = DocGenDataRetriever.getRecordData(a.Id, 'Account', 'Name,Site,AccountNumber');
            outByName.put(a.Name, run(RULES, data));
        }
        Test.stopTest();

        System.assertEquals('MATCH|MATCH|EQUAL', outByName.get('One'), 'Exact values match');
        System.assertEquals(
            'DIFFERENT|DIFFERENT|NOT-EQUAL',
            outByName.get('Two'),
            'depot-a is not Depot-A, and 12 is not 0012'
        );
        System.assertEquals('DIFFERENT|DIFFERENT|NOT-EQUAL', outByName.get('Three'), 'Different values');
    }

    @IsTest
    static void quotedTextIsCaseSensitive() {
        Map<String, Object> d = new Map<String, Object>{ 'Status' => 'approved' };
        System.assertEquals('NO', run('{#IF Status = \'Approved\'}YES{:else}NO{/IF}', d), 'JSON case mismatch');
        System.assertEquals('NO', run('{#IF Status == "Approved"}YES{:else}NO{/IF}', d), 'Double quotes too');
        System.assertEquals('YES', run('{#IF Status != \'Approved\'}YES{:else}NO{/IF}', d), '!= sees the difference');
        System.assertEquals('YES', run('{#IF Status = \'approved\'}YES{:else}NO{/IF}', d), 'Same case matches');
    }

    @IsTest
    static void quotedTextKeepsLeadingZeros() {
        Map<String, Object> d = new Map<String, Object>{ 'Code' => '12' };
        System.assertEquals('NO', run('{#IF Code = \'0012\'}YES{:else}NO{/IF}', d), '12 is not 0012');
        System.assertEquals('YES', run('{#IF Code != \'0012\'}YES{:else}NO{/IF}', d), '!= sees the difference');
        System.assertEquals('NO', run('{#IF Code = \'12.0\'}YES{:else}NO{/IF}', d), 'Text 12 is not 12.0');
        System.assertEquals('YES', run('{#IF Code = \'12\'}YES{:else}NO{/IF}', d), 'Same text matches');
    }

    @IsTest
    static void unquotedStringValueIsCaseSensitive() {
        Map<String, Object> d = new Map<String, Object>{ 'Status' => 'open' };
        System.assertEquals('YES', run('{#IF Status = open}YES{:else}NO{/IF}', d), 'Same case matches');
        System.assertEquals('NO', run('{#IF Status = Open}YES{:else}NO{/IF}', d), 'Different case does not');
    }

    @IsTest
    static void numberFieldsStillCompareAsNumbers() {
        Map<String, Object> d = new Map<String, Object>{ 'Amount' => 1000.00, 'Qty' => 7 };
        System.assertEquals('YES', run('{#IF Amount = \'1000\'}YES{:else}NO{/IF}', d), 'Quoted number, number field');
        System.assertEquals('YES', run('{#IF Amount = 1000}YES{:else}NO{/IF}', d), 'Unquoted number');
        System.assertEquals('YES', run('{#IF Qty != \'8\'}YES{:else}NO{/IF}', d), 'Integer field');
        System.assertEquals('YES', run('{#IF Amount > 999}YES{:else}NO{/IF}', d), 'Ordering unchanged');
    }

    @IsTest
    static void unquotedNumberAgainstTextStillComparesAsNumbers() {
        // Unchanged: an unquoted number means a numeric comparison.
        Map<String, Object> d = new Map<String, Object>{ 'Code' => '0012' };
        System.assertEquals('YES', run('{#IF Code = 12}YES{:else}NO{/IF}', d), 'Unquoted 12 equals 0012');
        System.assertEquals('YES', run('{#IF Code > \'9\'}YES{:else}NO{/IF}', d), 'Ordering stays numeric');
    }

    @IsTest
    static void booleanFieldsMatchTrueFalseInAnyCase() {
        Map<String, Object> d = new Map<String, Object>{ 'Active' => true, 'Closed' => false };
        System.assertEquals('YES', run('{#IF Active = true}YES{:else}NO{/IF}', d), 'lower case');
        System.assertEquals('YES', run('{#IF Active == TRUE}YES{:else}NO{/IF}', d), 'upper case');
        System.assertEquals('YES', run('{#IF Active = \'True\'}YES{:else}NO{/IF}', d), 'quoted, mixed case');
        System.assertEquals('YES', run('{#IF Closed != true}YES{:else}NO{/IF}', d), '!= on a Boolean');
        System.assertEquals('NO', run('{#IF Closed = TRUE}YES{:else}NO{/IF}', d), 'false is not TRUE');
    }

    @IsTest
    static void blankAndMissingValues() {
        Map<String, Object> d = new Map<String, Object>{ 'Empty' => '' };
        System.assertEquals('YES', run('{#IF Empty = \'\'}YES{:else}NO{/IF}', d), 'Blank equals empty quotes');
        System.assertEquals('YES', run('{#IF Missing = \'\'}YES{:else}NO{/IF}', d), 'Missing field is blank');
        System.assertEquals('YES', run('{#IF Missing != \'X\'}YES{:else}NO{/IF}', d), 'Missing is not X');
    }

    @IsTest
    static void compoundExpressionsUseTheSameRules() {
        Map<String, Object> d = new Map<String, Object>{ 'Site' => 'depot-a', 'AccountNumber' => '0012' };
        System.assertEquals(
            'NO',
            run('{#IF Site = \'Depot-A\' AND AccountNumber = \'0012\'}YES{:else}NO{/IF}', d),
            'AND fails on the case mismatch'
        );
        System.assertEquals(
            'YES',
            run('{#IF Site = \'Depot-A\' OR AccountNumber = \'0012\'}YES{:else}NO{/IF}', d),
            'OR passes on the exact number'
        );
    }
}
