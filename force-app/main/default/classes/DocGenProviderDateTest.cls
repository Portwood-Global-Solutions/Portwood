/**
 * #670 - Dates returned by a DocGenDataProvider render one day early for users west of UTC.
 *
 * Root cause: Apex Date satisfies instanceof DateTime, so the merge formatter took the
 * DateTime branch, called DateTime.newInstance(Date, midnight), then .format() — which
 * converts midnight-UTC to the running user's local time and can step back a day.
 *
 * Fix: test instanceof Date before instanceof DateTime at every formatting site and use
 * DateTime.newInstanceGmt + .formatGmt so a plain Date always renders its own calendar day.
 *
 * Tests use a fixed date (2026-09-30) which showed as 09/29 for US-Pacific users before the fix.
 */
@IsTest
private class DocGenProviderDateTest {
    private static final Date TEST_DATE = Date.newInstance(2026, 9, 30);

    // Data map simulating what a DocGenDataProvider returns
    private static Map<String, Object> data() {
        return new Map<String, Object>{ 'D' => TEST_DATE };
    }

    private static String render(String tag) {
        return DocGenService.processXmlForTest(tag, data());
    }

    // ── processXml: explicit format suffix ────────────────────────────────────

    @IsTest
    static void explicitPatternDateNeverShifts() {
        // Before the fix this returned 09/29/2026 for users west of UTC
        System.assertEquals('09/30/2026', render('{D:MM/dd/yyyy}'),
            'Explicit date pattern must render the calendar day, not shift by timezone');
    }

    @IsTest
    static void explicitPatternIsoDateNeverShifts() {
        System.assertEquals('2026-09-30', render('{D:yyyy-MM-dd}'));
    }

    @IsTest
    static void colonDateSuffixNeverShifts() {
        // {D:date} uses the locale default date pattern
        String result = render('{D:date}');
        System.assert(
            result.contains('30') && result.contains('2026'),
            'The day 30 and year 2026 must appear; got: ' + result
        );
        System.assert(!result.contains('29'), '{D:date} must not render as the 29th; got: ' + result);
    }

    @IsTest
    static void bareDateTagFormatsByCalendarDay() {
        // {D} without a suffix — raw Date.toString() shows ISO date, no timezone shift
        String result = render('{D}');
        // Apex Date.toString() returns "2026-09-30" regardless of timezone — just verify no regression
        System.assert(result.contains('2026') && result.contains('30'),
            'Bare {D} tag must contain the correct year and day; got: ' + result);
        System.assert(!result.contains('29'), 'Bare {D} must not show the 29th; got: ' + result);
    }

    // ── generateDocTitle ──────────────────────────────────────────────────────

    @IsTest
    static void titleExplicitPatternNeverShifts() {
        String result = DocGenService.generateDocTitle('{D:MM/dd/yyyy}', data());
        System.assertEquals('09/30/2026', result,
            'generateDocTitle explicit pattern must not shift the date');
    }

    @IsTest
    static void titleColonDateSuffixNeverShifts() {
        String result = DocGenService.generateDocTitle('{D:date}', data());
        System.assert(
            result.contains('30') && result.contains('2026'),
            'generateDocTitle :date suffix must render the 30th; got: ' + result
        );
        System.assert(!result.contains('29'), 'generateDocTitle must not show the 29th; got: ' + result);
    }

    // ── Datetime values are unaffected ────────────────────────────────────────

    @IsTest
    static void datetimeValuesStillFormatInLocalTime() {
        // A Datetime is intentionally rendered in local time — the fix must not break that
        DateTime dt = DateTime.newInstanceGmt(2026, 9, 30, 20, 0, 0); // 1 PM PDT
        Map<String, Object> dtData = new Map<String, Object>{ 'DT' => dt };
        String result = DocGenService.processXmlForTest('{DT:yyyy-MM-dd HH:mm}', dtData);
        // We don't assert a specific local time (depends on running org's timezone),
        // but the call must succeed and return a non-empty string
        System.assert(String.isNotBlank(result), 'Datetime formatting must still work after the fix');
    }
}
