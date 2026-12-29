/**
 * Issue #659: merging PDFs dropped each part's named destinations and bookmarks,
 * so a contents link that jumps by name went nowhere in the merged packet.
 */
@IsTest
private class DocGenPdfMergerNamedDestsTest {
    // Builds a small classic-xref PDF from object bodies (object 1 is the catalog).
    private static Blob pdf(List<String> objects) {
        String out = '%PDF-1.7\n';
        List<Integer> offsets = new List<Integer>();
        for (Integer i = 0; i < objects.size(); i++) {
            offsets.add(out.length());
            out += (i + 1) + ' 0 obj\n' + objects[i] + '\nendobj\n';
        }
        Integer xref = out.length();
        out += 'xref\n0 ' + (objects.size() + 1) + '\n0000000000 65535 f \n';
        for (Integer offset : offsets)
            out += String.valueOf(offset).leftPad(10, '0') + ' 00000 n \n';
        out += 'trailer\n<< /Size ' + (objects.size() + 1) + ' /Root 1 0 R >>\nstartxref\n' + xref + '\n%%EOF\n';
        return Blob.valueOf(out);
    }

    private static String stream(String data) {
        return '<< /Length ' + data.length() + ' >>\nstream\n' + data + '\nendstream';
    }

    private static final String FONT = '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>';

    /**
     * Two pages. Page 1 links to page 2 by name, by page and to a website. The
     * catalog holds the destination (name tree, or the older /Dests dictionary
     * when oldStyle) and one bookmark to it.
     */
    private static Blob guide(String destName, String bookmarkTitle, Boolean oldStyle) {
        String catalogDests = oldStyle ? '/Dests << /' + destName + ' [4 0 R /Fit] >>' : '/Names << /Dests 7 0 R >>';
        String jump = oldStyle ? '/' + destName : '(' + destName + ')';
        return pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R ' +
                catalogDests +
                ' /Outlines 8 0 R >>',
                '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] >>',
                '<< /Type /Page /Parent 2 0 R /Contents 5 0 R /Resources << /Font << /F1 6 0 R >> >> ' +
                '/Annots [10 0 R 11 0 R 12 0 R] >>',
                '<< /Type /Page /Parent 2 0 R /Contents 5 0 R /Resources << /Font << /F1 6 0 R >> >> >>',
                stream('BT /F1 20 Tf 72 700 Td (Guide) Tj ET'),
                FONT,
                '<< /Names [(' +
                destName +
                ') [4 0 R /XYZ 0 792 0]] >>',
                '<< /Type /Outlines /First 9 0 R /Last 9 0 R /Count 1 >>',
                '<< /Title (' +
                bookmarkTitle +
                ') /Parent 8 0 R /Dest ' +
                jump +
                ' >>',
                '<< /Type /Annot /Subtype /Link /Rect [70 675 400 695] /A << /S /GoTo /D ' +
                jump +
                ' >> >>',
                '<< /Type /Annot /Subtype /Link /Rect [70 635 400 655] /A << /S /GoTo /D [4 0 R /Fit] >> >>',
                '<< /Type /Annot /Subtype /Link /Rect [70 595 400 615] /A << /S /URI /URI (https://example.com/) >> >>'
            }
        );
    }

    private static Blob cover() {
        return pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
                stream('BT /F1 20 Tf 72 700 Td (Cover) Tj ET'),
                FONT
            }
        );
    }

    private static DocGenPdfDocument merged(List<Blob> parts, Boolean pad) {
        return new DocGenPdfDocument(DocGenPdfMerger.mergePdfs(parts, pad));
    }

    // 1-based page number that a destination array (or a /D dictionary) points at.
    private static Integer pageOf(DocGenPdfDocument doc, DocGenPdfDocument.Value dest) {
        dest = doc.resolve(dest);
        if (dest.kind == 'dict')
            dest = doc.resolve(dest.entries.get('D'));
        String pageKey = dest.items[0].key;
        for (Integer i = 0; i < doc.pageList.size(); i++) {
            if (doc.pageList[i].key == pageKey)
                return i + 1;
        }
        return -1;
    }

    // Packet name tree as name -> page number.
    private static Map<String, Integer> namedPages(DocGenPdfDocument doc) {
        Map<String, Integer> out = new Map<String, Integer>();
        DocGenPdfDocument.Value names = doc.resolve(doc.catalog.entries.get('Names'));
        if (names == null)
            return out;
        DocGenPdfDocument.Value pairs = doc.resolve(doc.resolve(names.entries.get('Dests')).entries.get('Names'));
        for (Integer i = 0; i + 1 < pairs.items.size(); i += 2)
            out.put(DocGenPdfDocument.stringText(pairs.items[i]), pageOf(doc, pairs.items[i + 1]));
        return out;
    }

    private static String jumpName(DocGenPdfDocument.Value target) {
        Assert.areEqual('string', target.kind, 'named jumps are written as strings for the /Names tree');
        return DocGenPdfDocument.stringText(target);
    }

    // The three link targets on a page: named jump name, direct page number, website.
    private static List<Object> links(DocGenPdfDocument doc, Integer pageNumber) {
        List<Object> out = new List<Object>();
        DocGenPdfDocument.Value page = doc.resolve(doc.pageList[pageNumber - 1]);
        for (DocGenPdfDocument.Value annot : doc.resolve(page.entries.get('Annots')).items) {
            DocGenPdfDocument.Value action = doc.resolve(doc.resolve(annot).entries.get('A'));
            DocGenPdfDocument.Value d = action.entries.get('D');
            if (DocGenPdfDocument.name(action.entries.get('S')) == 'URI')
                out.add(DocGenPdfDocument.stringText(action.entries.get('URI')));
            else if (d.kind == 'array')
                out.add(pageOf(doc, d));
            else
                out.add(jumpName(d));
        }
        return out;
    }

    // Top-level bookmarks as 'Title -> name' in order, checking the chain both ways.
    private static List<String> bookmarks(DocGenPdfDocument doc) {
        List<String> out = new List<String>();
        DocGenPdfDocument.Value root = doc.resolve(doc.catalog.entries.get('Outlines'));
        if (root == null)
            return out;
        Assert.areEqual('Outlines', DocGenPdfDocument.name(root.entries.get('Type')));
        DocGenPdfDocument.Value ref = root.entries.get('First');
        DocGenPdfDocument.Value previous;
        while (ref != null) {
            DocGenPdfDocument.Value item = doc.resolve(ref);
            Assert.areEqual(
                doc.catalog.entries.get('Outlines').key,
                item.entries.get('Parent').key,
                'parent is the root'
            );
            Assert.areEqual(previous == null ? null : previous.key, item.entries.get('Prev')?.key, 'Prev links back');
            if (item.entries.get('Next') == null)
                Assert.areEqual(ref.key, root.entries.get('Last').key, 'Last is the final bookmark');
            out.add(
                DocGenPdfDocument.stringText(item.entries.get('Title')) + ' -> ' + jumpName(item.entries.get('Dest'))
            );
            previous = ref;
            ref = item.entries.get('Next');
        }
        return out;
    }

    @IsTest
    static void coverFirstKeepsNamedLinkAndBookmark() {
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), guide('schedule', 'Delivery schedule', false) }, false);
        Assert.areEqual(new Map<String, Integer>{ 'schedule' => 3 }, namedPages(doc), 'destination moved to page 3');
        Assert.areEqual(new List<Object>{ 'schedule', 3, 'https://example.com/' }, links(doc, 2));
        Assert.areEqual(new List<String>{ 'Delivery schedule -> schedule' }, bookmarks(doc));
        Assert.areEqual(
            1,
            DocGenPdfDocument.intValue(doc.resolve(doc.catalog.entries.get('Outlines')).entries.get('Count'))
        );
    }

    @IsTest
    static void coverLastKeepsNamedLink() {
        DocGenPdfDocument doc = merged(new List<Blob>{ guide('schedule', 'Delivery schedule', false), cover() }, false);
        Assert.areEqual(new Map<String, Integer>{ 'schedule' => 2 }, namedPages(doc));
        Assert.areEqual(new List<Object>{ 'schedule', 2, 'https://example.com/' }, links(doc, 1));
        Assert.areEqual(new List<String>{ 'Delivery schedule -> schedule' }, bookmarks(doc));
    }

    @IsTest
    static void sameNameInTwoPartsIsRenamedForTheSecond() {
        DocGenPdfDocument doc = merged(
            new List<Blob>{ guide('schedule', 'First guide', false), guide('schedule', 'Second guide', false) },
            false
        );
        Assert.areEqual(new Map<String, Integer>{ 'schedule' => 2, 'schedule-2' => 4 }, namedPages(doc));
        Assert.areEqual('schedule', links(doc, 1)[0], 'first guide keeps its name');
        Assert.areEqual('schedule-2', links(doc, 3)[0], 'second guide follows its renamed destination');
        Assert.areEqual(
            new List<String>{ 'First guide -> schedule', 'Second guide -> schedule-2' },
            bookmarks(doc),
            'bookmarks from both parts, in part order'
        );
        Assert.areEqual(
            2,
            DocGenPdfDocument.intValue(doc.resolve(doc.catalog.entries.get('Outlines')).entries.get('Count'))
        );
    }

    @IsTest
    static void olderDestsDictionaryBecomesANameTreeEntry() {
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), guide('schedule', 'Delivery schedule', true) }, false);
        Assert.areEqual(3, namedPages(doc).get('schedule'), '/Dests dictionary entry kept');
        Assert.areEqual('schedule', links(doc, 2)[0], 'name-object jump rewritten as a string');
        Assert.areEqual(new List<String>{ 'Delivery schedule -> schedule' }, bookmarks(doc));
    }

    @IsTest
    static void nameTreeWithKidsIsRead() {
        Blob part = pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R /Names << /Dests << /Kids [5 0 R 6 0 R] >> >> >>',
                '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] >>',
                '<< /Type /Page /Parent 2 0 R >>',
                '<< /Type /Page /Parent 2 0 R >>',
                '<< /Limits [(alpha) (alpha)] /Names [(alpha) [3 0 R /Fit]] >>',
                '<< /Limits [(beta) (beta)] /Names [(beta) << /D [4 0 R /Fit] >>] >>'
            }
        );
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), part }, false);
        Assert.areEqual(new Map<String, Integer>{ 'alpha' => 2, 'beta' => 3 }, namedPages(doc));
    }

    @IsTest
    static void paddedDuplexPacketKeepsDestinations() {
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), guide('schedule', 'Delivery schedule', false) }, true);
        Assert.areEqual(4, doc.pageList.size(), 'cover + blank + 2 guide pages');
        Assert.areEqual(new Map<String, Integer>{ 'schedule' => 4 }, namedPages(doc));
        Assert.areEqual(new List<Object>{ 'schedule', 4, 'https://example.com/' }, links(doc, 3));
    }

    @IsTest
    static void partsWithoutDestinationsAddNoCatalogEntries() {
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), cover() }, false);
        Assert.isFalse(doc.catalog.entries.containsKey('Names'), 'no empty name tree');
        Assert.isFalse(doc.catalog.entries.containsKey('Outlines'), 'no empty outline');
    }

    @IsTest
    static void unreadableDestinationLeavesNavigationOutButMerges() {
        Blob part = pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R /Names << /Dests << /Names [(gone) 9 0 R (kept) [3 0 R /Fit]] >> >> >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
                '<< /Type /Page /Parent 2 0 R >>'
            }
        );
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), part }, false);
        Assert.areEqual(2, doc.pageList.size(), 'pages merge as before');
        Assert.isFalse(doc.catalog.entries.containsKey('Names'), 'unreadable navigation is left out, not fatal');
    }

    @IsTest
    static void longBookmarkChainAndStructureLinksMerge() {
        // 200 top-level bookmarks: deeper than the reader's 128-level nesting limit if
        // followed recursively. Each carries /SE, which must not be copied.
        List<String> objs = new List<String>{
            '<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>',
            '<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 612 792] >>',
            '<< /Type /Page /Parent 2 0 R >>',
            '<< /Type /Outlines /First 5 0 R /Last 204 0 R /Count 200 >>'
        };
        for (Integer i = 0; i < 200; i++) {
            Integer n = i + 5;
            objs.add(
                '<< /Title (B' +
                    i +
                    ') /Parent 4 0 R /Dest [3 0 R /Fit] /SE 999 0 R' +
                    (i > 0 ? ' /Prev ' + (n - 1) + ' 0 R' : '') +
                    (i < 199 ? ' /Next ' + (n + 1) + ' 0 R' : '') +
                    ' >>'
            );
        }
        DocGenPdfDocument doc = merged(new List<Blob>{ cover(), pdf(objs) }, false);
        DocGenPdfDocument.Value root = doc.resolve(doc.catalog.entries.get('Outlines'));
        Assert.areEqual(200, DocGenPdfDocument.intValue(root.entries.get('Count')));
        Integer seen = 0;
        DocGenPdfDocument.Value ref = root.entries.get('First');
        while (ref != null) {
            DocGenPdfDocument.Value item = doc.resolve(ref);
            Assert.isFalse(item.entries.containsKey('SE'), 'structure link removed');
            Assert.areEqual(2, pageOf(doc, item.entries.get('Dest')), 'bookmark still opens the page');
            seen++;
            ref = item.entries.get('Next');
        }
        Assert.areEqual(200, seen, 'every bookmark kept, in order');
    }

    @IsTest
    static void stringTextDecodesLiteralAndHexStrings() {
        Assert.areEqual('a(b)c', DocGenPdfDocument.stringText(new DocGenPdfDocument.Value('string', '(a\\(b\\)c)')));
        Assert.areEqual('Hi', DocGenPdfDocument.stringText(new DocGenPdfDocument.Value('string', '<4869>')));
    }
}
