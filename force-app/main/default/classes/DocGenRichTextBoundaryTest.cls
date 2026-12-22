/**
 * convertRichTextToDocxXml used to mark paragraph boundaries with a chain of whole-body
 * regexes. A shared snippet can expand to 1,000,000 characters, and Apex throws the
 * uncatchable `System.LimitException: Regex too complicated` once a Matcher reads about a
 * megabyte of input, so every Word template whose snippet expanded that far failed to
 * generate. normalizeRichTextParagraphBoundaries replaces the chain with linear scans.
 *
 * The first two tests are the equivalence proof: the scanner must agree with the regex
 * chain it replaced, quirks included. The last one is the ceiling itself.
 */
@IsTest
private class DocGenRichTextBoundaryTest {
    /** The exact regex chain the scanner replaced, for differential testing. */
    private static String boundariesViaOldRegex(String html) {
        String delim = '\n__PARA__\n';
        String normalized = html;
        normalized = normalized.replaceAll('(?i)</p>\\s*<p[^>]*>', delim);
        normalized = normalized.replaceAll('(?i)</div>\\s*<div[^>]*>', delim);
        normalized = normalized.replaceAll('(?i)<br\\s*/?>', delim);
        normalized = normalized.replaceAll('(?i)</?p[^>]*>', delim);
        normalized = normalized.replaceAll('(?i)</?div[^>]*>', delim);
        for (String heading : new List<String>{ 'h1', 'h2', 'h3', 'h4', 'h5', 'h6' }) {
            normalized = normalized.replaceAll('(?i)<' + heading, delim + '<' + heading);
            normalized = normalized.replaceAll('(?i)</' + heading + '>', '</' + heading + '>' + delim);
        }
        return normalized;
    }

    private static void assertSameAsOldRegex(String html) {
        System.assertEquals(
            boundariesViaOldRegex(html),
            DocGenService.normalizeRichTextParagraphBoundaries(html),
            'Scanner disagrees with the old regex chain for input: ' + html
        );
    }

    @IsTest
    static void scannerMatchesTheRegexChainOnEdgeCases() {
        String dotlessI = String.fromCharArray(new List<Integer>{ 305 }); // 'ı' must not fold to 'i'
        String capitalDottedI = String.fromCharArray(new List<Integer>{ 304 }); // 'İ'
        List<String> cases = new List<String>{
            '',
            'plain text with no tags',
            '<p>a</p><p>b</p>',
            '<P>a</P>  \n <P class="x">b</P>',
            '</p>\t\r\n\u000B\f<p>after every regex whitespace',
            '</p> x <p>text between the pair',
            '</p><pre>code</pre>',
            '<param name="x"><path d="m">',
            '<div>a</div><div style="color:red">b</div>',
            '</DIV>\r\n<DIV>',
            '<div><p>nested</p></div>',
            '<br>',
            '<br/>',
            '<BR />',
            '<br\n/>',
            '<br / >',
            '<br class="x">',
            '<brx>',
            '<b>bold</b><big>big</big>',
            '<pp <br> b',
            'unclosed <p at the end',
            'unclosed <div and <p with a later > here',
            '</p><p',
            '</p></p><p><p>',
            '<<p>>',
            '<h1>Title</h1>',
            '<H2 class="a">Title</H2>',
            '<h10>ten</h10>',
            '<h7>seven</h7>',
            '</h3 >not a close',
            '</H4>',
            '<hr><header>',
            '<h1><h2>a</h2></h1>',
            '<ul><li>a</li><li>b</li></ul>',
            '&lt;p&gt;escaped&lt;/p&gt;',
            'literal \n__PARA__\n marker',
            '<d' +
            dotlessI +
            'v>dotless</d' +
            dotlessI +
            'v>',
            '<d' +
            capitalDottedI +
            'v>dotted</d' +
            capitalDottedI +
            'v>',
            '<p>Kova' +
            String.fromCharArray(new List<Integer>{ 269 }) +
            '</p><p>R&D</p>',
            '<p style="margin:0">One</p>\n<p>Two<br>Three</p><div>Four</div><h3>Five</h3>'
        };
        for (String html : cases) {
            assertSameAsOldRegex(html);
        }
    }

    @IsTest
    static void scannerMatchesTheRegexChainOnGeneratedInput() {
        // Deterministic fragments-and-noise generator, so a failure always reproduces.
        List<String> fragments = new List<String>{
            '<',
            '>',
            '/',
            ' ',
            '\n',
            '\t',
            'p',
            'P',
            'd',
            'i',
            'v',
            'b',
            'r',
            'h',
            'H',
            '1',
            '6',
            '7',
            'x',
            '<p>',
            '</p>',
            '<P class="a">',
            '<div>',
            '</div>',
            '<DIV>',
            '<br>',
            '<br/>',
            '<br />',
            '<h2>',
            '</h2>',
            '<H5 id="z">',
            '</h5>',
            '<pre>',
            '<span>',
            '</span>',
            'text',
            '&amp;',
            String.fromCharArray(new List<Integer>{ 305 })
        };
        Integer seed = 7;
        for (Integer run = 0; run < 400; run++) {
            List<String> parts = new List<String>();
            for (Integer k = 0; k < 24; k++) {
                seed = Math.mod(seed * 1103 + 12345, 65521);
                parts.add(fragments[Math.mod(seed, fragments.size())]);
            }
            assertSameAsOldRegex(String.join(parts, ''));
        }
    }

    @IsTest
    static void largeNestedSnippetConvertsForWordWithoutRegexLimit() {
        String prose = 'The Insured shall maintain commercial general liability coverage in the amounts set forth in the accompanying schedule. Coverage applies to bodily injury and property damage arising out of the operations described. ';
        String para = '<p>' + prose + prose + '</p>';
        Integer perClause = 245000 / para.length();
        DocGenSnippetController.saveSnippet(
            null,
            'Large clause',
            'large-clause',
            'QA',
            para.repeat(perClause),
            null,
            true
        );
        DocGenSnippetController.saveSnippet(
            null,
            'Large bundle',
            'large-bundle',
            'QA',
            '<h2>Terms</h2>' + '{%snippet:large-clause}'.repeat(4),
            null,
            true
        );
        DocGenSnippetService.clearCache();
        Integer expanded = DocGenSnippetService.expand('{%snippet:large-bundle}').length();
        // Above about a megabyte of regex input the old chain threw; make sure this fixture
        // is in that range rather than passing because it is small.
        System.assert(expanded > 950000, 'Fixture must expand close to MAX_EXPANDED: ' + expanded);

        Test.startTest();
        String word = DocGenService.processXmlForTest(
            '<w:p><w:r><w:t>{%snippet:large-bundle}</w:t></w:r></w:p>',
            new Map<String, Object>(),
            'Word'
        );
        Test.stopTest();

        System.assert(word.contains('Terms'), 'heading text converted');
        System.assert(word.contains('The Insured shall maintain'), 'clause text converted');
        System.assert(!word.contains('{%snippet:'), 'snippet tag consumed');
        System.assert(!word.contains('<p>') && !word.contains('__PARA__'), 'HTML boundaries converted, not leaked');
        // One Word paragraph break per clause paragraph after the first (the heading starts
        // the merge tag's own paragraph).
        System.assertEquals(
            perClause * 4,
            word.countMatches('</w:p><w:p>'),
            'every clause paragraph became a Word paragraph'
        );
    }
}
