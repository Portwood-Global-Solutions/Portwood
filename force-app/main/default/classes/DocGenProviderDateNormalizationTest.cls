/**
 * #670 — A Date returned by a custom DocGenDataProvider must render as its own
 * calendar day for every user, including users west of UTC.
 *
 * Every test that renders runs as a user in America/Los_Angeles: the bug only shows
 * behind UTC, so a test run as a UTC (or east-of-UTC) user would pass even without
 * the fix.
 */
@IsTest
private class DocGenProviderDateNormalizationTest {
    private static final Date SEP_30 = Date.newInstance(2026, 9, 30);

    /** Provider resolved by name through the real V4 path. */
    public class DateProvider implements DocGenDataProvider {
        public Map<String, Object> getData(Id recordId) {
            return new Map<String, Object>{
                'D' => SEP_30,
                'Stamp' => Datetime.newInstanceGmt(2026, 9, 30, 5, 0, 0),
                'Name' => 'Quote 42',
                'Amount' => 125.5,
                'Owner' => new Map<String, Object>{ 'Since' => Date.newInstance(2025, 1, 15) },
                'Items' => new Map<String, Object>{
                    'records' => new List<Object>{
                        new Map<String, Object>{ 'CD' => Date.newInstance(2026, 1, 5) },
                        new Map<String, Object>{ 'CD' => Date.newInstance(2026, 12, 1) }
                    }
                },
                'TypedDates' => new List<Date>{ SEP_30 },
                'TypedMap' => new Map<String, Date>{ 'Due' => SEP_30 }
            };
        }
        public List<String> getFieldNames() {
            return new List<String>{ 'D', 'Stamp', 'Name', 'Amount', 'Owner.Since', '#Items', 'Items.CD', '/Items' };
        }
    }

    private static User westOfUtcUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        return new User(
            Alias = 'dgpdt',
            Email = 'dgproviderdate@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'ProviderDate',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            UserName = 'dgproviderdate_' +
                System.currentTimeMillis() +
                '_' +
                Math.abs(Crypto.getRandomInteger()) +
                '@example.com.docgen'
        );
    }

    private static Map<String, Object> providerData() {
        Account acc = new Account(Name = 'Provider Date Test');
        insert acc;
        return DocGenDataRetriever.getRecordData(
            acc.Id,
            'Account',
            // getName() gives the name Type.forName resolves, namespace included when packaged.
            JSON.serialize(new Map<String, Object>{ 'v' => 4, 'provider' => DateProvider.class.getName() })
        );
    }

    @IsTest
    static void providerDatesBecomeCalendarDayStrings() {
        Map<String, Object> data;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            data = providerData();
            Test.stopTest();
        }
        System.assertEquals('2026-09-30', data.get('D'), 'Root Date becomes yyyy-MM-dd');
        System.assertEquals(
            '2025-01-15',
            ((Map<String, Object>) data.get('Owner')).get('Since'),
            'Nested-map Date becomes yyyy-MM-dd'
        );
        List<Object> rows = (List<Object>) ((Map<String, Object>) data.get('Items')).get('records');
        System.assertEquals('2026-01-05', ((Map<String, Object>) rows[0]).get('CD'), 'Child-row Date normalized');
        System.assertEquals('2026-12-01', ((Map<String, Object>) rows[1]).get('CD'), 'Every child row normalized');
        System.assertEquals(
            '2026-09-30',
            ((List<Object>) data.get('TypedDates'))[0],
            'A List<Date> is copied, not left holding a Date'
        );
        System.assertEquals(
            '2026-09-30',
            ((Map<String, Object>) data.get('TypedMap')).get('Due'),
            'A Map<String, Date> is copied, not left holding a Date'
        );
        System.assert(data.get('Stamp') instanceof Datetime, 'Datetime values are left alone');
        System.assertEquals('Quote 42', data.get('Name'), 'Strings untouched');
        System.assertEquals(125.5, data.get('Amount'), 'Numbers untouched');
    }

    @IsTest
    static void mergeTagsRenderTheProviderDayWestOfUtc() {
        String merged;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            Map<String, Object> data = providerData();
            merged = DocGenService.processXmlForTest(
                '[{D:MM/dd/yyyy}][{D:date:en_US}][{D:dd MMM yyyy}][{Owner.Since:MM/dd/yyyy}]' +
                '[{#IF D == 2026-09-30}EQ{/IF}][{#Items}{CD:MM/dd/yyyy};{/Items}]',
                data
            );
            Test.stopTest();
        }
        System.assertEquals(
            '[09/30/2026][09/30/2026][30 Sep 2026][01/15/2025][EQ][01/05/2026;12/01/2026;]',
            merged,
            'Provider dates must render their own calendar day for a user behind UTC'
        );
    }

    @IsTest
    static void bareTagNoLongerPrintsMidnight() {
        String merged;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            merged = DocGenService.processXmlForTest('{D}', providerData());
            Test.stopTest();
        }
        System.assert(!merged.contains('00:00:00'), 'Bare {D} must not print a midnight time; got: ' + merged);
        System.assert(merged.contains('30') && !merged.contains('29'), 'Bare {D} shows the 30th; got: ' + merged);
    }

    @IsTest
    static void datetimeStillRendersInLocalTime() {
        String merged;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            merged = DocGenService.processXmlForTest('{Stamp:yyyy-MM-dd HH:mm}', providerData());
            Test.stopTest();
        }
        // 05:00 GMT on Sep 30 is 22:00 on Sep 29 in Los Angeles — a Datetime is a moment, not a day.
        System.assertEquals('2026-09-29 22:00', merged, 'Datetime values keep local-time formatting');
    }

    @IsTest
    static void titlesFormatDateStringsByCalendarDay() {
        String providerTitle;
        String recordTitle;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            providerTitle = DocGenService.generateDocTitle('Q-{D:MM/dd/yyyy}-{D:date:en_US}', providerData());
            // A SOQL DATE field reaches the title as the same yyyy-MM-dd string.
            recordTitle = DocGenService.generateDocTitle(
                'Close {CloseDate:MM/DD/YYYY}',
                new Map<String, Object>{ 'CloseDate' => '2026-09-30' }
            );
            Test.stopTest();
        }
        System.assertEquals('Q-09/30/2026-09/30/2026', providerTitle, 'Provider date in a title keeps its day');
        System.assertEquals('Close 09/30/2026', recordTitle, 'A record DATE string honours the title format');
    }

    @IsTest
    static void titleLeavesNonDateValuesAlone() {
        String title;
        System.runAs(westOfUtcUser()) {
            Test.startTest();
            title = DocGenService.generateDocTitle(
                '{Code:MM/dd/yyyy}-{Ref}',
                new Map<String, Object>{ 'Code' => '2026-9-30', 'Ref' => '2026-09-30' }
            );
            Test.stopTest();
        }
        System.assertEquals('2026-9-30-2026-09-30', title, 'Only exact yyyy-MM-dd strings with a format change');
    }
}
