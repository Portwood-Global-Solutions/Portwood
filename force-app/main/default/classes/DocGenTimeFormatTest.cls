/**
 * #530 — Time-field formatting and ":tz=" time-zone selection.
 *
 * Fixed instant used throughout: 2026-12-15 14:30 UTC
 *   America/New_York → 9:30 AM EST · Asia/Kolkata → 8:00 PM IST · Europe/Berlin → 3:30 PM CET
 * Assertions pin explicit patterns and zones so they hold for any running-user locale/zone.
 */
@IsTest
private class DocGenTimeFormatTest {
    private static final DateTime EVENT = DateTime.newInstanceGmt(2026, 12, 15, 14, 30, 0);
    private static final Time START = Time.newInstance(14, 30, 0, 0);

    private static Map<String, Object> data() {
        return new Map<String, Object>{
            'Start' => START,
            'Event' => EVENT,
            'Zone' => 'Asia/Kolkata',
            'Blank' => null,
            'Typo' => 'America/NewYork',
            'Account' => new Map<String, Object>{ 'Zone' => 'Europe/Berlin' }
        };
    }

    private static String render(String tag) {
        return DocGenService.processXmlForTest(tag, data());
    }

    private static String errorOf(String tag) {
        try {
            render(tag);
        } catch (Exception e) {
            return e.getMessage();
        }
        return null;
    }

    // ── Time fields ────────────────────────────────────────────────────────

    @IsTest
    static void timeFieldHonorsFormatPattern() {
        System.assertEquals('2:30 PM', render('{Start:h:mm a}'));
        System.assertEquals('14:30', render('{Start:HH:mm}'));
        System.assertEquals('02:30:00 PM', render('{Start:hh:mm:ss a}'));
    }

    @IsTest
    static void bareTimeFieldUsesLocaleClockNotRawValue() {
        String expected = DateTime.newInstanceGmt(Date.newInstance(1970, 1, 1), START)
            .formatGmt(DocGenService.getLocaleTimePattern());
        System.assertEquals(expected, render('{Start}'));
        System.assertEquals(expected, render('{Start:date}'), ':date on a Time falls back to the locale time');
        System.assert(!render('{Start}').contains('000Z'), 'Raw Apex Time string must never print');
    }

    @IsTest
    static void timeNeverShiftsWithTimeZone() {
        // A wall-clock Time is formatted in GMT after a GMT anchor, so the running
        // user's zone can never move it.
        System.assertEquals('14:30', render('{Start:HH:mm}'));
        System.assertEquals('2:30 PM', DocGenService.generateDocTitle('{Start:h:mm a}', data()));
    }

    @IsTest
    static void snapshotTimeStringIsRestored() {
        Map<String, Object> snap = new Map<String, Object>{ 'T' => '14:30:00.000Z' };
        System.assertEquals('2:30 PM', DocGenService.processXmlForTest('{T:h:mm a}', snap));
        System.assertEquals(START, DocGenService.asTimeValue('14:30:00.000Z'));
        System.assertEquals(null, DocGenService.asTimeValue('14:30'), 'Only the exact serialized shape converts');
        System.assertEquals(null, DocGenService.asTimeValue(42));
    }

    @IsTest
    static void timeZoneOnTimeFieldIsRejected() {
        String err = errorOf('{Start:h:mm a:tz=America/New_York}');
        System.assert(err != null && err.contains('cannot be applied to a Time field'), err);
    }

    // ── Fixed zone ─────────────────────────────────────────────────────────

    @IsTest
    static void literalZoneOverridesRunningUser() {
        System.assertEquals('12/15/2026 9:30 AM EST', render('{Event:MM/dd/yyyy h:mm a z:tz=America/New_York}'));
        System.assertEquals('Dec 15 8:00 PM IST', render('{Event:MMM d h:mm a z:tz=Asia/Kolkata}'));
    }

    @IsTest
    static void zoneCanMoveTheCalendarDay() {
        // 14:30 UTC on the 15th is already the 16th in Auckland.
        System.assertEquals('2026-12-16', render('{Event:yyyy-MM-dd:tz=Pacific/Auckland}'));
    }

    @IsTest
    static void zoneWithDateKeywordAndNoPattern() {
        System.assertEquals('15.12.2026', render('{Event:date:de_DE:tz=Asia/Kolkata}'));
        String zoneOnly = render('{Event:tz=Asia/Kolkata}');
        System.assert(zoneOnly.endsWith(' IST'), 'Zone-only tag carries the zone label: ' + zoneOnly);
    }

    @IsTest
    static void unknownLiteralZoneFailsInsteadOfPrintingGmt() {
        String err = errorOf('{Event:h:mm a z:tz=America/NewYork}');
        System.assert(err != null && err.contains('Unknown time zone "America/NewYork"'), err);
        err = errorOf('{Event:h:mm a:tz=}');
        System.assert(err != null && err.contains('Empty time zone'), err);
    }

    @IsTest
    static void zoneOnDateOnlyValueIsRejected() {
        Map<String, Object> d = new Map<String, Object>{ 'D' => Date.newInstance(2026, 12, 15) };
        Boolean threw = false;
        try {
            DocGenService.processXmlForTest('{D:MM/dd/yyyy:tz=Asia/Tokyo}', d);
        } catch (Exception e) {
            threw = e.getMessage().contains('Date/Time fields only');
        }
        System.assert(threw, 'A Date has no time of day to convert');
    }

    // ── Zone from the record ───────────────────────────────────────────────

    @IsTest
    static void zoneReadFromRecordField() {
        System.assertEquals('8:00 PM IST', render('{Event:h:mm a z:tz=@Zone}'));
        System.assertEquals('3:30 PM CET', render('{Event:h:mm a z:tz=@Account.Zone}'));
    }

    @IsTest
    static void fallbackCoversBlankAndInvalidFieldValues() {
        System.assertEquals('9:30 AM EST', render('{Event:h:mm a z:tz=@Blank|America/New_York}'));
        System.assertEquals('9:30 AM EST', render('{Event:h:mm a z:tz=@Typo|America/New_York}'));
        System.assertEquals('8:00 PM IST', render('{Event:h:mm a z:tz=@Zone|America/New_York}'));
    }

    @IsTest
    static void fieldZoneWithoutFallbackFailsLoudly() {
        String err = errorOf('{Event:h:mm a z:tz=@Blank}');
        System.assert(err != null && err.contains('Time zone field Blank is blank'), err);
        err = errorOf('{Event:h:mm a z:tz=@Typo}');
        System.assert(err != null && err.contains('holds an unknown time zone "America/NewYork"'), err);
        err = errorOf('{Event:h:mm a z:tz=@Blank|Not/AZone}');
        System.assert(err != null && err.contains('Unknown fallback time zone'), err);
    }

    @IsTest
    static void loopRowsReadTheirOwnZone() {
        Map<String, Object> d = new Map<String, Object>{
            'Flights' => new List<Object>{
                new Map<String, Object>{
                    'City' => 'London',
                    'Dep' => DateTime.newInstanceGmt(2026, 12, 15, 9, 0, 0),
                    'Tz' => 'Europe/London'
                },
                new Map<String, Object>{
                    'City' => 'Tokyo',
                    'Dep' => DateTime.newInstanceGmt(2026, 12, 16, 1, 0, 0),
                    'Tz' => 'Asia/Tokyo'
                }
            }
        };
        System.assertEquals(
            '[London 9:00 AM GMT][Tokyo 10:00 AM JST]',
            DocGenService.processXmlForTest('{#Flights}[{City} {Dep:h:mm a z:tz=@Tz}]{/Flights}', d)
        );
    }

    @IsTest
    static void documentTitleSupportsTimeAndZone() {
        System.assertEquals(
            'Meeting 2:30 PM - Dec 15 8:00 PM IST',
            DocGenService.generateDocTitle('Meeting {Start:h:mm a} - {Event:MMM d h:mm a z:tz=@Zone}', data())
        );
    }

    // ── Helpers ────────────────────────────────────────────────────────────

    @IsTest
    static void timeZoneIdsAreValidatedExactly() {
        System.assert(DocGenService.isValidTimezoneId('America/New_York'));
        System.assert(DocGenService.isValidTimezoneId('UTC'));
        System.assert(DocGenService.isValidTimezoneId('GMT'));
        System.assert(!DocGenService.isValidTimezoneId('america/new_york'), 'IDs are case-sensitive');
        System.assert(!DocGenService.isValidTimezoneId('Bogus/Zone'));
        System.assert(!DocGenService.isValidTimezoneId(''));
        System.assert(!DocGenService.isValidTimezoneId(null));
    }

    @IsTest
    static void timezoneSuffixParsing() {
        System.assertEquals(
            new List<String>{ 'h:mm a z', 'America/New_York' },
            DocGenService.splitTimezoneSuffix('h:mm a z:tz=America/New_York')
        );
        System.assertEquals(new List<String>{ null, '@Zone|UTC' }, DocGenService.splitTimezoneSuffix('tz=@Zone|UTC'));
        System.assertEquals(null, DocGenService.splitTimezoneSuffix('MM/dd/yyyy'));
        System.assertEquals(null, DocGenService.splitTimezoneSuffix('currency:EUR'));
        System.assertEquals(null, DocGenService.splitTimezoneSuffix(null));
        System.assertEquals('Account.Zone', DocGenService.timezoneSourceField('h:mm a:tz=@Account.Zone|UTC'));
        System.assertEquals(null, DocGenService.timezoneSourceField('h:mm a:tz=UTC'));
        System.assertEquals(null, DocGenService.timezoneSourceField('h:mm a'));
    }

    @IsTest
    static void existingFormatsAreUnchanged() {
        Map<String, Object> d = new Map<String, Object>{ 'N' => 1234.5, 'Name' => 'Acme', 'B' => true };
        System.assertEquals('1,234.50', DocGenService.processXmlForTest('{N:#,##0.00}', d));
        System.assertEquals('Acme', DocGenService.processXmlForTest('{Name}', d));
        System.assertEquals('[X]', DocGenService.processXmlForTest('{B:checkbox}', d));
        System.assertEquals(
            EVENT.format('MM/dd/yyyy h:mm a'),
            DocGenService.processXmlForTest('{E:MM/dd/yyyy h:mm a}', new Map<String, Object>{ 'E' => EVENT }),
            'Without tz= a Date/Time still renders in the running user zone'
        );
    }

    // ── Giant-query parent path ────────────────────────────────────────────

    @IsTest
    static void giantQueryParentTagsResolveZoneFromRelatedRecord() {
        Account a = new Account(Name = 'Giant TZ Co');
        insert a;
        DocGen_Template__c t = new DocGen_Template__c(
            Name = 'Giant tz',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert t;
        Account reread = [SELECT CreatedDate, Owner.TimeZoneSidKey FROM Account WHERE Id = :a.Id];

        DocGenGiantQueryAssembler giant = new DocGenGiantQueryAssembler(null, t.Id, a.Id, 'Contacts');
        String merged = giant.resolveParentMergeTags(
            '[{CreatedDate:yyyy-MM-dd HH:mm:tz=@Owner.TimeZoneSidKey|UTC}] [{CreatedDate:yyyy-MM-dd HH:mm z:tz=Asia/Kolkata}]'
        );
        System.assertEquals(
            '[' +
                reread.CreatedDate.format('yyyy-MM-dd HH:mm', reread.Owner.TimeZoneSidKey) +
                '] [' +
                reread.CreatedDate.format('yyyy-MM-dd HH:mm z', 'Asia/Kolkata') +
                ']',
            merged
        );
    }
}
