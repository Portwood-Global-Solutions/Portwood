/**
 * Issue #660: the duplex blank added after an odd-page PDF copied the last page's
 * MediaBox but not its /UserUnit, so a page stored as [0 0 396 306] with UserUnit 2
 * (11 x 8.5 in) got a 5.5 x 4.25 in blank.
 */
@IsTest
private class DocGenPdfMergerUserUnitTest {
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

    // One page. pageExtra goes into the page dictionary, pagesExtra into the page tree root.
    private static Blob onePage(String box, String pageExtra, String pagesExtra) {
        String content = 'BT /F1 14 Tf 20 20 Td (Page) Tj ET';
        return pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 ' +
                pagesExtra +
                ' >>',
                '<< /Type /Page /Parent 2 0 R /MediaBox ' +
                box +
                ' ' +
                pageExtra +
                ' /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
                '<< /Length ' +
                content.length() +
                ' >>\nstream\n' +
                content +
                '\nendstream',
                '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
            }
        );
    }

    private static Blob drawingUserUnit2() {
        return onePage('[0 0 396 306]', '/UserUnit 2', '');
    }

    private static Blob letter() {
        return onePage('[0 0 612 792]', '', '');
    }

    private static DocGenPdfDocument.Value page(DocGenPdfDocument doc, Integer index) {
        return doc.resolve(doc.pageList[index]);
    }

    private static String box(DocGenPdfDocument doc, Integer index) {
        List<String> parts = new List<String>();
        for (DocGenPdfDocument.Value v : doc.resolve(page(doc, index).entries.get('MediaBox')).items)
            parts.add(v.text);
        return String.join(parts, ' ');
    }

    private static String userUnit(DocGenPdfDocument doc, Integer index) {
        DocGenPdfDocument.Value v = page(doc, index).entries.get('UserUnit');
        return v == null ? null : v.text;
    }

    @IsTest
    static void blankBehindUserUnitDrawingKeepsItsUnit() {
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(new List<Blob>{ drawingUserUnit2(), letter() }, true)
        );
        Assert.areEqual(4, out.pageList.size(), 'each one-page part gets one blank');
        Assert.areEqual('2', userUnit(out, 0), 'drawing keeps UserUnit 2');
        Assert.areEqual('0 0 396 306', box(out, 1), 'blank uses the drawing box');
        Assert.areEqual('2', userUnit(out, 1), 'blank uses the drawing unit, so it is 11 x 8.5 in');
        Assert.areEqual('0 0 612 792', box(out, 3), 'letter blank is letter size');
        Assert.isNull(userUnit(out, 3), 'letter blank keeps the default unit');
    }

    @IsTest
    static void blankIsCorrectWhenTheDrawingComesLast() {
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(new List<Blob>{ letter(), drawingUserUnit2() }, true)
        );
        Assert.isNull(userUnit(out, 1), 'letter blank keeps the default unit');
        Assert.areEqual('0 0 396 306', box(out, 3));
        Assert.areEqual('2', userUnit(out, 3), 'blank behind the drawing keeps UserUnit 2');
    }

    @IsTest
    static void drawingInPointsStillGetsAPlainBlank() {
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(new List<Blob>{ onePage('[0 0 792 612]', '', ''), letter() }, true)
        );
        Assert.areEqual('0 0 792 612', box(out, 1), 'landscape blank');
        Assert.isNull(userUnit(out, 1), 'no UserUnit is added when the source has none');
    }

    @IsTest
    static void userUnitWithRotateAndCropBoxCopiesAll() {
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(
                new List<Blob>{
                    onePage('[0 0 396 306]', '/UserUnit 3 /Rotate 90 /CropBox [0 0 300 200]', ''),
                    letter()
                },
                true
            )
        );
        DocGenPdfDocument.Value blank = page(out, 1);
        Assert.areEqual('3', blank.entries.get('UserUnit').text, 'unit copied');
        Assert.areEqual('90', out.resolve(blank.entries.get('Rotate')).text, 'rotation copied');
        Assert.isNotNull(blank.entries.get('CropBox'), 'crop box copied');
    }

    @IsTest
    static void userUnitOnThePageTreeIsNotCopied() {
        // UserUnit belongs on the page itself; a value on the page tree is not inherited.
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(new List<Blob>{ onePage('[0 0 396 306]', '', '/UserUnit 2'), letter() }, true)
        );
        Assert.isNull(userUnit(out, 1), 'blank matches the page, which has the default unit');
    }

    @IsTest
    static void unpaddedMergeAddsNoBlank() {
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfs(new List<Blob>{ drawingUserUnit2(), letter() }, false)
        );
        Assert.areEqual(2, out.pageList.size(), 'no blanks without padding');
        Assert.areEqual('2', userUnit(out, 0), 'drawing keeps UserUnit 2');
    }
}
