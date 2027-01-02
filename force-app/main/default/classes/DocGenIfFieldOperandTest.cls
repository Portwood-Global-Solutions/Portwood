/**
 * Issue #646: {#IF} comparisons with a field name on the right-hand side
 * ({#IF Amount > ExpectedRevenue}) compared against the literal text of the
 * field name, so every field-to-field comparison took the wrong branch.
 */
@IsTest
private class DocGenIfFieldOperandTest {
    private static String run(String expr, Map<String, Object> data) {
        return DocGenService.processXmlForTest('{#IF ' + expr + '}YES{:else}NO{/IF}', data);
    }

    @IsTest
    static void issueScenarioOnRealOpportunityRecords() {
        List<Opportunity> ops = new List<Opportunity>{
            new Opportunity(
                Name = 'Issue646 Greater',
                Amount = 1032.87,
                Probability = 75,
                StageName = 'Prospecting',
                CloseDate = Date.today().addDays(30)
            ),
            new Opportunity(
                Name = 'Issue646 Equal',
                Amount = 27500.00,
                Probability = 100,
                StageName = 'Prospecting',
                CloseDate = Date.today().addDays(30)
            )
        };
        insert ops;
        String tpl =
            '{#IF Amount > ExpectedRevenue}GT{:else}notGT{/IF}|' +
            '{#IF Amount = ExpectedRevenue}EQ{:else}notEQ{/IF}|' +
            '{#IF Amount >= ExpectedRevenue}GE{:else}notGE{/IF}|' +
            '{#IF Amount != ExpectedRevenue}NE{:else}notNE{/IF}';

        Map<String, Object> greater = DocGenDataRetriever.getRecordData(
            ops[0].Id,
            'Opportunity',
            'Name,Amount,ExpectedRevenue'
        );
        Assert.areEqual(
            'GT|notEQ|GE|NE',
            DocGenService.processXmlForTest(tpl, greater),
            'Amount above ExpectedRevenue'
        );

        Map<String, Object> equal = DocGenDataRetriever.getRecordData(
            ops[1].Id,
            'Opportunity',
            'Name,Amount,ExpectedRevenue'
        );
        Assert.areEqual(
            'notGT|EQ|GE|notNE',
            DocGenService.processXmlForTest(tpl, equal),
            'Amount equal to ExpectedRevenue'
        );
    }

    @IsTest
    static void jsonNumbersCompareFieldToField() {
        Map<String, Object> data = new Map<String, Object>{ 'Amount' => 20, 'Threshold' => 11 };
        Assert.areEqual('YES', run('Amount >= Threshold', data), '20 >= 11');
        Assert.areEqual('YES', run('Amount > Threshold', data), '20 > 11');
        Assert.areEqual('NO', run('Amount < Threshold', data), '20 < 11');
        Assert.areEqual('NO', run('Amount <= Threshold', data), '20 <= 11');
        Assert.areEqual('YES', run('Threshold < Amount', data), '11 < 20');
        Assert.areEqual('NO', run('Amount = Threshold', data), '20 = 11');
        Assert.areEqual('YES', run('Amount != Threshold', data), '20 != 11');
        Assert.areEqual('YES', run('Amount == Amount', data), 'a field equals itself');
    }

    @IsTest
    static void textDateAndBooleanFieldsCompareByValue() {
        Map<String, Object> data = new Map<String, Object>{
            'BillingCity' => 'Pune',
            'ShippingCity' => 'Pune',
            'MailingCity' => 'Delhi',
            'StartDate' => '2026-01-15',
            'EndDate' => '2026-03-01',
            'IsWon' => true,
            'IsClosed' => true
        };
        Assert.areEqual('YES', run('BillingCity = ShippingCity', data), 'same text');
        Assert.areEqual('YES', run('BillingCity != MailingCity', data), 'different text');
        Assert.areEqual('YES', run('EndDate > StartDate', data), 'later date');
        Assert.areEqual('YES', run('IsWon = IsClosed', data), 'two true checkboxes');
    }

    @IsTest
    static void relatedAndBaseObjectPathsResolve() {
        Map<String, Object> data = new Map<String, Object>{
            'Amount' => 500,
            'Account' => new Map<String, Object>{ 'AnnualRevenue' => 1000 }
        };
        Assert.areEqual('YES', run('Amount < Account.AnnualRevenue', data), 'related field on the right');
        Assert.areEqual('YES', run('Account.AnnualRevenue > Amount', data), 'related field on the left');
        Assert.areEqual('YES', run('Amount < Opportunity.Account.AnnualRevenue', data), 'base object prefix');
    }

    @IsTest
    static void blankFieldOnEitherSide() {
        Map<String, Object> data = new Map<String, Object>{
            'Amount' => 100,
            'ExpectedRevenue' => null,
            'Other' => null
        };
        Assert.areEqual('NO', run('Amount > ExpectedRevenue', data), 'blank right side is not smaller');
        Assert.areEqual('NO', run('Amount < ExpectedRevenue', data), 'blank right side is not bigger');
        Assert.areEqual('NO', run('ExpectedRevenue > Amount', data), 'blank left side is not bigger');
        Assert.areEqual('NO', run('ExpectedRevenue >= Amount', data), 'blank left side is not bigger or equal');
        Assert.areEqual('NO', run('Amount = ExpectedRevenue', data), 'value is not equal to blank');
        Assert.areEqual('YES', run('Amount != ExpectedRevenue', data), 'value differs from blank');
        Assert.areEqual('YES', run('ExpectedRevenue = Other', data), 'two blank fields are equal');
    }

    @IsTest
    static void blankFieldsOnRealRecords() {
        // Real query results leave blank fields out of getPopulatedFieldsAsMap(), unlike the
        // hand-built maps above.
        Account acc = new Account(Name = 'Issue646 Blank', AnnualRevenue = 1000);
        insert acc;
        insert new List<Contact>{
            new Contact(LastName = 'A', AccountId = acc.Id, Title = 'X', Department = 'X'),
            new Contact(LastName = 'B', AccountId = acc.Id, Title = 'X')
        };
        List<String> configs = new List<String>{
            'Name,AnnualRevenue,NumberOfEmployees,Site,Fax,(SELECT LastName,Title,Department FROM Contacts ORDER BY LastName)',
            '{"v":3,"root":"Account","nodes":[{"id":"n0","object":"Account","fields":["Name","AnnualRevenue","NumberOfEmployees","Site","Fax"],"parentFields":[],"parentNode":null,"lookupField":null,"relationshipName":null},' +
            '{"id":"n1","object":"Contact","fields":["LastName","Title","Department"],"parentFields":[],"parentNode":"n0","lookupField":"AccountId","relationshipName":"Contacts","orderBy":"LastName"}]}'
        };
        for (String config : configs) {
            Map<String, Object> data = DocGenDataRetriever.getRecordData(acc.Id, 'Account', config);
            Assert.areEqual('NO', run('AnnualRevenue < NumberOfEmployees', data), 'blank is not bigger');
            Assert.areEqual('NO', run('AnnualRevenue <= NumberOfEmployees', data), 'blank is not bigger or equal');
            Assert.areEqual('NO', run('NumberOfEmployees < AnnualRevenue', data), 'blank left side');
            Assert.areEqual('YES', run('AnnualRevenue != NumberOfEmployees', data), 'value differs from blank');
            Assert.areEqual('YES', run('Site = Fax', data), 'two blank fields are equal');
            Assert.areEqual('NO', run('Site != Fax', data), 'two blank fields do not differ');
            Assert.areEqual('YES', run('Name != Phone', data), 'Phone is not selected, so it stays text');
            Assert.isFalse(DocGenService.isFieldOperand(data, 'Phone'), 'unselected field is a literal');
            Assert.areEqual(
                'A:same B:differ ',
                DocGenService.processXmlForTest(
                    '{#Contacts}{LastName}:{#IF Title = Department}same{:else}differ{/IF} {/Contacts}',
                    data
                ),
                'second row has a blank Department'
            );
        }
    }

    @IsTest
    static void emptyLookupOnRealRecord() {
        Opportunity opp = new Opportunity(
            Name = 'Issue646 No Account',
            Amount = 500,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30)
        );
        insert opp;
        Map<String, Object> data = DocGenDataRetriever.getRecordData(
            opp.Id,
            'Opportunity',
            'Name,Amount,Account.Name,Account.AnnualRevenue'
        );
        Assert.areEqual('NO', run('Amount < Account.AnnualRevenue', data), 'no Account: nothing to compare with');
        Assert.areEqual('NO', run('Name = Account.Name', data), 'must not fall back to the Opportunity name');
        Assert.areEqual('NO', run('Amount < Opportunity.Account.AnnualRevenue', data), 'base object prefix');
        Assert.areEqual('YES', run('Amount = Opportunity.Amount', data), 'base object prefix on its own field');
    }

    @IsTest
    static void literalsAreUnchanged() {
        Map<String, Object> data = new Map<String, Object>{
            'StageName' => 'Prospecting',
            'Status' => 'open',
            'Amount' => 1032.87,
            'IsWon' => true
        };
        Assert.areEqual('YES', run('StageName = Prospecting', data), 'unquoted text that is not a field');
        Assert.areEqual('YES', run('StageName = \'Prospecting\'', data), 'quoted text');
        Assert.areEqual('YES', run('Status = open', data), 'unquoted lower-case text');
        Assert.areEqual('YES', run('Amount > 774.6525', data), 'number literal');
        Assert.areEqual('YES', run('IsWon = true', data), 'true literal');
        Assert.areEqual('NO', run('IsWon = false', data), 'false literal');
        Assert.areEqual('YES', run('Amount != null', data), 'null literal stays text');
    }

    @IsTest
    static void quotedFieldNameStaysText() {
        Map<String, Object> data = new Map<String, Object>{ 'Status' => 'Threshold', 'Threshold' => 11 };
        Assert.areEqual('YES', run('Status = \'Threshold\'', data), 'quotes force a text comparison');
        Assert.areEqual('NO', run('Status = Threshold', data), 'unquoted compares with the Threshold field');
    }

    @IsTest
    static void compoundExpressionsAndLoopRows() {
        Map<String, Object> data = new Map<String, Object>{
            'Amount' => 20,
            'Threshold' => 11,
            'Floor' => 25,
            'Items' => new List<Object>{
                new Map<String, Object>{ 'Name' => 'A', 'Qty' => 5, 'Min' => 3 },
                new Map<String, Object>{ 'Name' => 'B', 'Qty' => 1, 'Min' => 3 }
            }
        };
        Assert.areEqual('NO', run('Amount > Threshold AND Amount > Floor', data), 'AND');
        Assert.areEqual('YES', run('Amount > Floor OR Amount > Threshold', data), 'OR');
        Assert.areEqual('YES', run('NOT (Amount > Floor)', data), 'NOT');
        Assert.areEqual(
            'A:ok B:low ',
            DocGenService.processXmlForTest('{#Items}{Name}:{#IF Qty >= Min}ok{:else}low{/IF} {/Items}', data),
            'row fields on both sides inside a loop'
        );
    }

    @IsTest
    static void isFieldOperandRules() {
        Map<String, Object> data = new Map<String, Object>{ 'Amount' => 5, 'Blank' => null };
        Assert.isTrue(DocGenService.isFieldOperand(data, 'Amount'), 'present field');
        Assert.isTrue(DocGenService.isFieldOperand(data, 'amount'), 'any case');
        Assert.isTrue(DocGenService.isFieldOperand(data, 'Blank'), 'queried but blank');
        Assert.isFalse(DocGenService.isFieldOperand(data, 'Missing'), 'not in the data');
        Assert.isFalse(DocGenService.isFieldOperand(data, '12'), 'number');
        Assert.isFalse(DocGenService.isFieldOperand(data, 'true'), 'boolean literal');
        Assert.isFalse(DocGenService.isFieldOperand(data, 'Closed Won'), 'text with a space');
        Assert.isFalse(DocGenService.isFieldOperand(null, 'Amount'), 'no data');
    }
}
