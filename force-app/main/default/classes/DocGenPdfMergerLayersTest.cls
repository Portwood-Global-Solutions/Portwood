/**
 * Issue #658: merging PDFs dropped each part's /OCProperties, so a PDF layer saved
 * hidden became visible in the merged packet.
 */
@IsTest
private class DocGenPdfMergerLayersTest {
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

    // One page, one layer named layerName. layerOn decides its default state.
    private static Blob drawing(String layerName, Boolean layerOn) {
        String content = 'BT /F1 20 Tf 72 700 Td (Bay A) Tj ET /OC /alt BDC BT /F1 20 Tf 72 600 Td (Bay B) Tj ET EMC';
        return pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R] /D << /Order [5 0 R] ' +
                (layerOn ? '/ON [5 0 R]' : '/OFF [5 0 R]') +
                ' >> >> >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R ' +
                '/Resources << /Font << /F1 6 0 R >> /Properties << /alt 5 0 R >> >> >>',
                stream(content),
                '<< /Type /OCG /Name (' +
                layerName +
                ') >>',
                FONT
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

    private static DocGenPdfDocument merged(List<Blob> parts) {
        return new DocGenPdfDocument(DocGenPdfMerger.mergePdfs(parts, false));
    }

    private static DocGenPdfDocument.Value props(DocGenPdfDocument doc) {
        return doc.resolve(doc.catalog.entries.get('OCProperties'));
    }

    private static DocGenPdfDocument.Value config(DocGenPdfDocument doc) {
        return doc.resolve(props(doc).entries.get('D'));
    }

    private static List<String> names(DocGenPdfDocument doc, DocGenPdfDocument.Value refs) {
        List<String> out = new List<String>();
        if (refs == null)
            return out;
        for (DocGenPdfDocument.Value ref : doc.resolve(refs).items) {
            DocGenPdfDocument.Value ocg = doc.resolve(ref);
            Assert.areEqual('OCG', DocGenPdfDocument.name(ocg.entries.get('Type')), 'reference points at a layer');
            out.add(ocg.entries.get('Name').text);
        }
        return out;
    }

    @IsTest
    static void hiddenLayerStaysHiddenInEitherOrder() {
        for (
            List<Blob> parts : new List<List<Blob>>{
                new List<Blob>{ cover(), drawing('Alternate delivery bay', false) },
                new List<Blob>{ drawing('Alternate delivery bay', false), cover() }
            }
        ) {
            DocGenPdfDocument out = merged(parts);
            Assert.areEqual(2, out.pageList.size(), 'both pages kept');
            Assert.isNotNull(props(out), 'merged catalog keeps /OCProperties');
            Assert.areEqual(
                new List<String>{ '(Alternate delivery bay)' },
                names(out, props(out).entries.get('OCGs')),
                'layer is declared'
            );
            Assert.areEqual(
                new List<String>{ '(Alternate delivery bay)' },
                names(out, config(out).entries.get('OFF')),
                'layer is still off by default'
            );
            Assert.areEqual(
                new List<String>{ '(Alternate delivery bay)' },
                names(out, config(out).entries.get('Order')),
                'layer is still listed in the layers panel'
            );
        }
    }

    @IsTest
    static void visibleLayerStaysVisible() {
        DocGenPdfDocument out = merged(new List<Blob>{ cover(), drawing('Primary route', true) });
        Assert.areEqual(new List<String>{ '(Primary route)' }, names(out, props(out).entries.get('OCGs')));
        Assert.isTrue(names(out, config(out).entries.get('OFF')).isEmpty(), 'nothing is turned off');
    }

    @IsTest
    static void eachPartKeepsItsOwnLayerState() {
        DocGenPdfDocument out = merged(new List<Blob>{ drawing('Hidden bay', false), drawing('Shown bay', true) });
        Assert.areEqual(
            new List<String>{ '(Hidden bay)', '(Shown bay)' },
            names(out, props(out).entries.get('OCGs')),
            'both parts declare their layer'
        );
        Assert.areEqual(new List<String>{ '(Hidden bay)' }, names(out, config(out).entries.get('OFF')));
    }

    @IsTest
    static void baseStateOffTurnsOffEveryLayerNotListedOn() {
        Blob part = pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R 6 0 R] ' +
                '/D << /BaseState /OFF /ON [5 0 R] /Order [(Routes) [5 0 R 6 0 R]] /Locked [5 0 R] ' +
                '/RBGroups [[5 0 R 6 0 R]] /AS [<< /Event /Print /Category [/Print] /OCGs [6 0 R] >>] >> >> >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R ' +
                '/Resources << /Font << /F1 7 0 R >> /Properties << /a 5 0 R /b 6 0 R >> >> >>',
                stream(
                    '/OC /a BDC BT /F1 20 Tf 72 700 Td (A) Tj ET EMC /OC /b BDC BT /F1 20 Tf 72 600 Td (B) Tj ET EMC'
                ),
                '<< /Type /OCG /Name (Route A) >>',
                '<< /Type /OCG /Name (Route B) >>',
                FONT
            }
        );
        DocGenPdfDocument out = merged(new List<Blob>{ cover(), part });
        DocGenPdfDocument.Value d = config(out);
        Assert.areEqual('ON', DocGenPdfDocument.name(d.entries.get('BaseState')), 'packet starts with layers on');
        Assert.areEqual(
            new List<String>{ '(Route B)' },
            names(out, d.entries.get('OFF')),
            'only the layer not listed ON is off'
        );
        Assert.areEqual(new List<String>{ '(Route A)' }, names(out, d.entries.get('Locked')), 'locked layer kept');

        List<DocGenPdfDocument.Value> order = d.entries.get('Order').items;
        Assert.areEqual(2, order.size(), 'label and nested group kept');
        Assert.areEqual('string', order[0].kind, 'group label kept');
        Assert.areEqual(new List<String>{ '(Route A)', '(Route B)' }, names(out, order[1]), 'nested group kept');

        Assert.areEqual(1, d.entries.get('RBGroups').items.size(), 'radio-button group kept');
        Assert.areEqual(
            new List<String>{ '(Route A)', '(Route B)' },
            names(out, d.entries.get('RBGroups').items[0]),
            'radio-button group renumbered'
        );
        DocGenPdfDocument.Value autoState = out.resolve(d.entries.get('AS').items[0]);
        Assert.areEqual(new List<String>{ '(Route B)' }, names(out, autoState.entries.get('OCGs')), 'print state kept');
    }

    @IsTest
    static void partsWithoutLayersAddNoOptionalContent() {
        DocGenPdfDocument out = merged(new List<Blob>{ cover(), cover() });
        Assert.isFalse(out.catalog.entries.containsKey('OCProperties'), 'no empty /OCProperties is written');
    }

    @IsTest
    static void brokenLayerReferenceDoesNotFailTheMerge() {
        Blob part = pdf(
            new List<String>{
                '<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R 99 0 R] /D << /OFF [5 0 R 99 0 R] >> >> >>',
                '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R ' +
                '/Resources << /Font << /F1 6 0 R >> /Properties << /alt 5 0 R >> >> >>',
                stream('/OC /alt BDC BT /F1 20 Tf 72 600 Td (Bay B) Tj ET EMC'),
                '<< /Type /OCG /Name (Alternate delivery bay) >>',
                FONT
            }
        );
        DocGenPdfDocument out = merged(new List<Blob>{ cover(), part });
        Assert.areEqual(new List<String>{ '(Alternate delivery bay)' }, names(out, config(out).entries.get('OFF')));
    }

    @IsTest
    static void mergeFromFilesKeepsHiddenLayer() {
        List<ContentVersion> files = new List<ContentVersion>{
            new ContentVersion(Title = 'Cover', PathOnClient = 'cover.pdf', VersionData = cover()),
            new ContentVersion(
                Title = 'Drawing',
                PathOnClient = 'drawing.pdf',
                VersionData = drawing('Alternate delivery bay', false)
            )
        };
        insert files;
        DocGenPdfDocument out = new DocGenPdfDocument(
            DocGenPdfMerger.mergePdfCvs(new List<Id>{ files[0].Id, files[1].Id }, false)
        );
        Assert.areEqual(new List<String>{ '(Alternate delivery bay)' }, names(out, config(out).entries.get('OFF')));
    }
}
