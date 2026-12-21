/**
 * #760 — scans that run over a whole merged document must not use a regex. Apex stops a
 * regex that reads about a megabyte of input with "Regex too complicated", a
 * LimitException nothing can catch, and a statement with a few thousand rows is that big.
 *
 * Each scanner is checked two ways: on a body past that size, and against the regex it
 * replaced on small inputs, so its output is unchanged.
 */
@IsTest
private class DocGenLargeBodyTest {
    private static final String BASE = 'https://acme.my.salesforce.com';

    /** About 1.3 MB of statement rows, with `marker` once per 1,000 rows. */
    private static String largeBody(String marker) {
        String body = statementRows(7500, marker);
        Assert.isTrue(body.length() > 1300000, 'the body is past the regex limit: ' + body.length());
        return body;
    }

    /** `rowCount` statement rows of about 180 characters, with `marker` once per 1,000 rows. */
    private static String statementRows(Integer rowCount, String marker) {
        String row =
            '<tr><td style="padding:3px 6px;border-bottom:1px solid #dddddd">Statementline 00042</td>' +
            '<td>Senior Accounts Payable Lead</td><td>Monthly service charge and adjustments</td></tr>\n';
        List<String> rows = new List<String>();
        for (Integer i = 0; i < rowCount; i++) {
            rows.add(row);
            if (marker != null && Math.mod(i, 1000) == 500) {
                rows.add(marker);
            }
        }
        return String.join(rows, '');
    }

    // ---- page counters (#683 tokens, #760 scan) ----

    /** What toPageCounterSpans returned with the #683 pattern, for small inputs. */
    private static String regexPageCounterSpans(String html) {
        Matcher m = Pattern.compile('(?i)\\{\\s*(PageNumber|TotalPages|PageTotal)\\s*\\}').matcher(html);
        String out = '';
        Integer last = 0;
        Boolean found = false;
        while (m.find()) {
            found = true;
            String cls = 'PageNumber'.equalsIgnoreCase(m.group(1))
                ? DocGenService.PAGE_NUMBER_CLASS
                : DocGenService.TOTAL_PAGES_CLASS;
            out += html.substring(last, m.start()) + '<span class="' + cls + '"></span>';
            last = m.end();
        }
        return found ? out + html.substring(last) : html;
    }

    @IsTest
    static void pageCounterScanMatchesTheRegexOnEdgeCases() {
        List<String> cases = new List<String>{
            '{PageNumber}',
            'Page {PageNumber} of {TotalPages}',
            '{ pagenumber }',
            '{\tTOTALPAGES\n}',
            '{\r\n PageTotal \u000B}',
            '{PageTotal}{PageNumber}{totalpages}',
            '{{PageNumber}}',
            '{PageNumberX}',
            '{Page Number}',
            '{ PageNumber',
            'PageNumber}',
            '&#123;PageNumber&#125;',
            '{\u00a0PageNumber}',
            '{Name} and {PageNumber',
            '{#Contacts}{PageNumber}{/Contacts}',
            'no counters here',
            'pagenumber without braces',
            '{',
            '}{PageNumber'
        };
        for (String input : cases) {
            Assert.areEqual(
                regexPageCounterSpans(input),
                DocGenService.toPageCounterSpans(input),
                'same result as the #683 pattern for: ' + input
            );
        }
        Assert.isNull(DocGenService.toPageCounterSpans(null), 'null in, null out');
        Assert.areEqual('', DocGenService.toPageCounterSpans(''), 'empty in, empty out');
    }

    @IsTest
    static void pageCounterScanFinishesOnALargeBodyWithCounters() {
        String body = '{PageNumber}' + largeBody('<p>Page { totalpages }</p>') + '{PageTotal}';

        Test.startTest();
        String out = DocGenService.toPageCounterSpans(body);
        Test.stopTest();

        Assert.areEqual(1, out.countMatches(DocGenService.PAGE_NUMBER_CLASS), 'one page number');
        Assert.areEqual(8, out.countMatches(DocGenService.TOTAL_PAGES_CLASS), 'seven in the body plus {PageTotal}');
        Assert.isFalse(out.containsIgnoreCase('{PageNumber}'), 'no page-number tag left');
        Assert.isFalse(out.containsIgnoreCase('totalpages }'), 'no total-pages tag left');
    }

    @IsTest
    static void pageCounterScanLeavesALargeBodyWithoutCountersAlone() {
        String body = largeBody(null);
        Assert.areEqual(body, DocGenService.toPageCounterSpans(body), 'unchanged');
        // A brace-heavy body that names a counter but never as a tag still scans every brace.
        String braces = largeBody('<p>{Name} pagenumber {x}</p>');
        Assert.areEqual(braces, DocGenService.toPageCounterSpans(braces), 'unchanged');
    }

    @IsTest
    static void wrapHtmlForPdfFinishesOnALargeBody() {
        // The #760 call site: every HTML and Canvas PDF passes its merged body through here.
        String body = largeBody(null);

        Test.startTest();
        String doc = DocGenService.wrapHtmlForPdf(body, '', null, 'Page {PageNumber} of {TotalPages}');
        Test.stopTest();

        Assert.isTrue(doc.length() > body.length(), 'the whole body is in the document');
        Assert.isTrue(doc.contains(DocGenService.PAGE_NUMBER_CLASS), 'the footer counter became a span');
        Assert.isTrue(doc.contains('Statementline 00042'), 'the rows are there');
    }

    // ---- glyph fallbacks in the PDF body (#438, #760 scan) ----

    @IsTest
    static void entityDecodeFinishesOnALargeBodyWithAnAmpersand() {
        // Any `&` sent the whole body through a numeric-entity regex: a statement with
        // "R&amp;D" in it failed exactly like the page-counter scan.
        String body = largeBody('<p>R&amp;D &#65; &#38; end</p>');

        Test.startTest();
        String doc = DocGenService.wrapHtmlForPdf(body, '', null, null);
        Test.stopTest();

        Assert.areEqual(
            7,
            doc.countMatches('R&amp;D &#65; &#38; end'),
            'references the base fonts draw are left alone'
        );
    }

    @IsTest
    static void entityDecodeKeepsItsMatchingRules() {
        String doc = DocGenService.wrapHtmlForPdf(
            '<p>&#8377;5 | &#x4E2D; | &#x4e2d; | &#20013; | &#65; | &#x; | &#X41; | &#12345 | &#&#8377;; | &amp;#8377;</p>',
            '',
            null,
            null
        );
        String body = doc.substringAfter('<body>');
        String zhong = 'sans-serif;">' + String.fromCharArray(new List<Integer>{ 20013 }) + '</span>';
        Assert.areEqual(2, body.countMatches('u20b9.png'), 'the decimal rupee and the one after a stray "&#"');
        Assert.isTrue(body.contains('&amp;#8377;'), 'an escaped reference is text, not a rupee');
        Assert.areEqual(3, body.countMatches(zhong), 'upper- and lower-case hex and decimal CJK are decoded');
        Assert.isTrue(body.contains('| &#65; | &#x; | &#X41; | &#12345 |'), 'the rest is not a reference to decode');
        Assert.isTrue(body.contains('&#<'), 'the stray "&#" before a reference stays');
    }

    @IsTest
    static void glyphWrapStaysLinearOnALargeBodyWithNonLatinText() {
        // One letter outside the base fonts sent every character of the body through the
        // wrap loop, which appended one character at a time: about 12 s of CPU at 500 KB.
        String kovac = 'Kova' + String.fromCharArray(new List<Integer>{ 269 });
        String body = statementRows(3000, '<p>' + kovac + '</p>');

        Test.startTest();
        Integer cpuBefore = Limits.getCpuTime();
        String doc = DocGenService.wrapHtmlForPdf(body, '', null, null);
        Integer cpu = Limits.getCpuTime() - cpuBefore;
        Test.stopTest();

        String wrapped =
            'Kova<span style="font-family:\'Arial Unicode MS\', sans-serif;">' +
            kovac.right(1) +
            '</span>';
        Assert.areEqual(3, doc.countMatches(wrapped), 'each non-Latin letter is in a Unicode-font run');
        Assert.areEqual(3000, doc.countMatches('Statementline 00042'), 'every row is copied');
        Assert.isTrue(cpu < 8000, 'the wrap is linear in the body size; it took ' + cpu + ' ms');
    }

    // ---- root-relative URLs in the .html download (#718, #760 scan) ----

    /** What absolutizeSalesforceUrls returned with its two patterns, for small inputs. */
    private static String regexAbsolutize(String html, String baseUrl) {
        String base = Matcher.quoteReplacement(baseUrl.removeEnd('/'));
        String result = html.replaceAll('(?i)(\\b(?:src|href)\\s*=\\s*["\'])/(?!/)', '$1' + base + '/');
        return result.replaceAll('(?i)(url\\(\\s*["\']?)/(?!/)', '$1' + base + '/');
    }

    @IsTest
    static void urlScanMatchesTheRegexOnEdgeCases() {
        List<String> cases = new List<String>{
            '<img src="/sfc/servlet.shepherd/version/download/068000000000001">',
            '<IMG SRC = \'/a/b\'>',
            '<a href="/lightning/r/Account/001/view">x</a>',
            '<a href="//cdn.example.com/x">x</a>',
            '<a href="https://example.com/a/b">x</a>',
            '<img data-src="/a">',
            '<img xsrc="/a">',
            '<img srcset="/a 1x">',
            '<img src=/a>',
            '<img src= "/a"><img src ="/b">',
            '<div style="background:url(/resource/logo)"></div>',
            '<div style="background:URL( "/a" )"></div>',
            '<div style="background:url( \'/a\')"></div>',
            '<div style="background:url(//cdn/a)"></div>',
            '<div style="background:myurl(/a)"></div>',
            'url(/a)url(/b) src="/c"',
            '<img src="/">',
            '/leading/slash',
            'src="',
            '<a href="#top">x</a>',
            '<img src="data:image/png;base64,AAA/BBB">',
            '<p>1/2 and </p></div>'
        };
        for (String input : cases) {
            Assert.areEqual(
                regexAbsolutize(input, BASE),
                DocGenService.absolutizeSalesforceUrls(input, BASE + '/'),
                'same result as the two patterns for: ' + input
            );
        }
    }

    @IsTest
    static void urlScanFinishesOnALargeDocument() {
        String html = largeBody('<img src="/sfc/servlet.shepherd/version/download/068000000000001">');

        Test.startTest();
        String out = DocGenService.absolutizeSalesforceUrls(html, BASE);
        Test.stopTest();

        Assert.areEqual(7, out.countMatches('src="' + BASE + '/sfc/'), 'every image URL is absolute');
        Assert.isFalse(out.contains('src="/sfc/'), 'no root-relative image URL is left');
    }
}
