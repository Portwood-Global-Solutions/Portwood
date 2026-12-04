@IsTest
private class DocGenSignatureDateFormatterTest {
    // The #549 example: 8:38 PM Mountain on Nov 13 is 03:38 UTC on Nov 14.
    private static final Datetime SIGNED_AT = Datetime.newInstanceGmt(2026, 11, 14, 3, 38, 51);

    @IsTest
    static void defaultFormatUsesSignerTimeZone() {
        System.assertEquals(
            'November 13, 2026',
            DocGenSignatureDateFormatter.format(SIGNED_AT, 'America/Denver', null, null)
        );
        System.assertEquals(
            'November 14, 2026',
            DocGenSignatureDateFormatter.format(SIGNED_AT, 'Europe/London', '', 'en-GB')
        );
        System.assertEquals(
            'November 13, 2026',
            DocGenSignatureDateFormatter.formatForSigner(SIGNED_AT, '  America/Denver  ', null),
            'A bare zone (no locale part) is accepted and trimmed'
        );
    }

    @IsTest
    static void invalidTimeZoneFallsBackToRunningUser() {
        String runningUserDate = SIGNED_AT.format('MMMM d, yyyy');
        for (String bad : new List<String>{ null, '', '   ', 'Not/AZone', '<script>', 'America/Denver; DROP' }) {
            System.assertEquals(null, DocGenSignatureDateFormatter.resolveTimeZone(bad), 'Rejected: ' + bad);
            System.assertEquals(runningUserDate, DocGenSignatureDateFormatter.format(SIGNED_AT, bad, null, null));
        }
        System.assertEquals(null, DocGenSignatureDateFormatter.resolveTimeZone('A'.repeat(65)));
    }

    @IsTest
    static void localModeFollowsBrowserLocale() {
        Map<String, String> expected = new Map<String, String>{
            'en-US' => 'November 13, 2026',
            'en' => 'November 13, 2026',
            'en-CA' => 'November 13, 2026',
            'en-GB' => '13 November 2026',
            'en-AU' => '13 November 2026',
            'en-IN' => '13 November 2026',
            'fr-FR' => '13 novembre 2026',
            'de-DE' => '13. November 2026',
            'es-ES' => '13 de noviembre de 2026',
            'pt-BR' => '13 de novembro de 2026',
            'it' => '13 novembre 2026',
            'nl-NL' => '13 november 2026',
            'zh-Hant-TW' => 'November 13, 2026', // unsupported language → US English
            '' => 'November 13, 2026' // browser sent nothing → US English
        };
        for (String browserLocale : expected.keySet()) {
            System.assertEquals(
                expected.get(browserLocale),
                DocGenSignatureDateFormatter.formatForSigner(SIGNED_AT, 'America/Denver|' + browserLocale, 'local'),
                'Browser locale: ' + browserLocale
            );
        }
    }

    @IsTest
    static void fixedLocaleIgnoresBrowserLocale() {
        // Every signer gets the template's format, whatever their browser says.
        System.assertEquals(
            '13 November 2026',
            DocGenSignatureDateFormatter.formatForSigner(SIGNED_AT, 'America/Denver|en-US', 'en-GB')
        );
        System.assertEquals(
            'November 14, 2026',
            DocGenSignatureDateFormatter.formatForSigner(SIGNED_AT, 'Europe/London|en-GB', 'en-US')
        );
    }

    @IsTest
    static void monthNamesDoNotDependOnRunningUserLanguage() {
        // Accented month names come from the built-in table.
        Datetime march = Datetime.newInstanceGmt(2026, 3, 5, 12, 0, 0);
        System.assertEquals('5. März 2026', DocGenSignatureDateFormatter.format(march, 'Europe/Berlin', 'de', null));
        System.assertEquals('5 de março de 2026', DocGenSignatureDateFormatter.format(march, 'UTC', 'pt', null));
        Datetime august = Datetime.newInstanceGmt(2026, 8, 1, 12, 0, 0);
        System.assertEquals('1 août 2026', DocGenSignatureDateFormatter.format(august, 'Europe/Paris', 'fr', null));
    }

    @IsTest
    static void normalizesLocalesAndDateFormatTokens() {
        System.assertEquals('en-GB', DocGenSignatureDateFormatter.normalizeLocale('en_gb'));
        System.assertEquals('pt-BR', DocGenSignatureDateFormatter.normalizeLocale(' PT-br '));
        System.assertEquals('fr', DocGenSignatureDateFormatter.normalizeLocale('fr'));
        System.assertEquals('en-US', DocGenSignatureDateFormatter.normalizeLocale('en-Latn-US'));
        System.assertEquals(null, DocGenSignatureDateFormatter.normalizeLocale('ja-JP'), 'Unsupported language');
        System.assertEquals(null, DocGenSignatureDateFormatter.normalizeLocale('en-GB<script>'));
        System.assertEquals(null, DocGenSignatureDateFormatter.normalizeLocale(null));

        System.assertEquals('local', DocGenSignatureDateFormatter.normalizeDateFormat('LOCAL'));
        System.assertEquals('en-GB', DocGenSignatureDateFormatter.normalizeDateFormat('en-GB'));
        System.assertEquals(null, DocGenSignatureDateFormatter.normalizeDateFormat('inline'));
        System.assertEquals(null, DocGenSignatureDateFormatter.normalizeDateFormat(''));
    }
}
