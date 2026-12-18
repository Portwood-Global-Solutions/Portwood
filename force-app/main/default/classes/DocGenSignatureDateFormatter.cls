/**
 * Formats the auto-filled signed date of a Date signature placement.
 *
 * Which calendar day: the signer's own time zone, sent by the signing page (#549). Without
 * a valid zone, the running user's zone is used (the site guest user, GMT by default).
 *
 * Which format, from the placement tag's date-format suffix (DocGen_Signature_Placement__c.Date_Format__c):
 *   {@Signature_Buyer:1:Date}         blank  → 'MMMM d, yyyy' (unchanged legacy behaviour)
 *   {@Signature_Buyer:1:Date:local}   local  → the signer's browser locale, e.g. en-GB → "13 November 2026"
 *   {@Signature_Buyer:1:Date:en-GB}   en-GB  → that locale for every signer (one consistent format
 *                                              across a multi-signer document)
 *
 * Locale-driven dates are always LONG form (the month is spelled out) so a reader in another
 * country can't misread 03/04 as 4 March or 3 April. Month names come from the table below,
 * never from Datetime.format(), so they don't depend on the site guest user's language.
 * Browser locale is the signer's browser language setting, not their physical country.
 */
public with sharing class DocGenSignatureDateFormatter {
    public static final String MODE_LOCAL = 'local';
    private static final String LEGACY_PATTERN = 'MMMM d, yyyy';
    private static final String FALLBACK_LOCALE = 'en-US';

    /** Spelled-out month names per supported language (index 0 = January). */
    private static final Map<String, List<String>> MONTH_NAMES = new Map<String, List<String>>{
        'en' => new List<String>{
            'January',
            'February',
            'March',
            'April',
            'May',
            'June',
            'July',
            'August',
            'September',
            'October',
            'November',
            'December'
        },
        'fr' => new List<String>{
            'janvier',
            'février',
            'mars',
            'avril',
            'mai',
            'juin',
            'juillet',
            'août',
            'septembre',
            'octobre',
            'novembre',
            'décembre'
        },
        'de' => new List<String>{
            'Januar',
            'Februar',
            'März',
            'April',
            'Mai',
            'Juni',
            'Juli',
            'August',
            'September',
            'Oktober',
            'November',
            'Dezember'
        },
        'es' => new List<String>{
            'enero',
            'febrero',
            'marzo',
            'abril',
            'mayo',
            'junio',
            'julio',
            'agosto',
            'septiembre',
            'octubre',
            'noviembre',
            'diciembre'
        },
        'it' => new List<String>{
            'gennaio',
            'febbraio',
            'marzo',
            'aprile',
            'maggio',
            'giugno',
            'luglio',
            'agosto',
            'settembre',
            'ottobre',
            'novembre',
            'dicembre'
        },
        'pt' => new List<String>{
            'janeiro',
            'fevereiro',
            'março',
            'abril',
            'maio',
            'junho',
            'julho',
            'agosto',
            'setembro',
            'outubro',
            'novembro',
            'dezembro'
        },
        'nl' => new List<String>{
            'januari',
            'februari',
            'maart',
            'april',
            'mei',
            'juni',
            'juli',
            'augustus',
            'september',
            'oktober',
            'november',
            'december'
        }
    };

    /** English regions that write the month first ("November 13, 2026"); other English regions put the day first. */
    private static final Set<String> MONTH_FIRST_ENGLISH_REGIONS = new Set<String>{ 'US', 'CA', 'PH' };

    /**
     * Formats a Date placement from the signing page's context string.
     * signerContext is "<IANA time zone>|<browser locale>", e.g. "Europe/London|en-GB".
     * A bare time zone (no '|') is accepted for pages that send only the zone.
     */
    public static String formatForSigner(Datetime signedAt, String signerContext, String dateFormat) {
        String zonePart = signerContext;
        String localePart = null;
        if (signerContext != null && signerContext.contains('|')) {
            zonePart = signerContext.substringBefore('|');
            localePart = signerContext.substringAfter('|');
        }
        return format(signedAt, zonePart, dateFormat, localePart);
    }

    public static String format(Datetime signedAt, String timeZoneId, String dateFormat, String browserLocale) {
        String zone = resolveTimeZone(timeZoneId);
        String locale = effectiveLocale(dateFormat, browserLocale);
        if (locale == null) {
            return zone != null ? signedAt.format(LEGACY_PATTERN, zone) : signedAt.format(LEGACY_PATTERN);
        }
        // Shift by the zone's offset at that instant and read the GMT calendar day — purely
        // numeric, so neither the running user's locale nor language can leak into the result.
        TimeZone tz = zone != null ? TimeZone.getTimeZone(zone) : UserInfo.getTimeZone();
        Date localDay = signedAt.addSeconds(tz.getOffset(signedAt) / 1000).dateGmt();
        return longDate(locale, localDay);
    }

    /**
     * Returns the IANA zone ID when it names a real time zone, otherwise null.
     * TimeZone.getTimeZone() silently returns GMT for unknown IDs, so a zone is accepted only
     * when its ID round-trips exactly. The value comes from the signer's browser, so it is
     * length- and charset-checked first.
     */
    public static String resolveTimeZone(String candidate) {
        if (String.isBlank(candidate)) {
            return null;
        }
        String zoneId = candidate.trim();
        if (zoneId.length() > 64 || !Pattern.matches('[A-Za-z0-9_+\\-/]+', zoneId)) {
            return null;
        }
        TimeZone tz = TimeZone.getTimeZone(zoneId);
        return (tz != null && zoneId.equals(tz.getID())) ? zoneId : null;
    }

    /**
     * Normalizes a BCP 47 / Salesforce-style locale ('en-gb', 'en_GB', 'pt-BR', 'fr') to
     * 'language[-REGION]'. Returns null when it is malformed or its language is not supported.
     */
    public static String normalizeLocale(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        String value = raw.trim().replace('_', '-');
        if (value.length() > 35 || !Pattern.matches('[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*', value)) {
            return null;
        }
        List<String> parts = value.split('-');
        String language = parts[0].toLowerCase();
        if (!MONTH_NAMES.containsKey(language)) {
            return null;
        }
        // Region = first two-letter subtag after the language (skips a script subtag such as 'Latn').
        String region = null;
        for (Integer i = 1; i < parts.size(); i++) {
            if (parts[i].length() == 2 && parts[i].isAlpha()) {
                region = parts[i].toUpperCase();
                break;
            }
        }
        return region == null ? language : language + '-' + region;
    }

    /**
     * Normalizes a tag's date-format suffix for storage on the placement: 'local', a supported
     * locale code, or null when the token is not a date format (so it is ignored).
     */
    public static String normalizeDateFormat(String token) {
        if (String.isBlank(token)) {
            return null;
        }
        if (token.trim().equalsIgnoreCase(MODE_LOCAL)) {
            return MODE_LOCAL;
        }
        return normalizeLocale(token);
    }

    /** The locale to format with, or null to keep the legacy pattern. */
    private static String effectiveLocale(String dateFormat, String browserLocale) {
        if (String.isBlank(dateFormat)) {
            return null;
        }
        if (dateFormat.trim().equalsIgnoreCase(MODE_LOCAL)) {
            String signerLocale = normalizeLocale(browserLocale);
            return signerLocale != null ? signerLocale : FALLBACK_LOCALE;
        }
        return normalizeLocale(dateFormat);
    }

    private static String longDate(String locale, Date day) {
        String language = locale.substringBefore('-');
        String region = locale.contains('-') ? locale.substringAfter('-') : null;
        String month = MONTH_NAMES.get(language)[day.month() - 1];
        String dd = String.valueOf(day.day());
        String yyyy = String.valueOf(day.year());
        switch on language {
            when 'en' {
                // Bare 'en' keeps the month-first form that the legacy default already prints.
                return (region == null || MONTH_FIRST_ENGLISH_REGIONS.contains(region))
                    ? month + ' ' + dd + ', ' + yyyy
                    : dd + ' ' + month + ' ' + yyyy;
            }
            when 'de' {
                return dd + '. ' + month + ' ' + yyyy;
            }
            when 'es', 'pt' {
                return dd + ' de ' + month + ' de ' + yyyy;
            }
            when else {
                return dd + ' ' + month + ' ' + yyyy;
            }
        }
    }
}
