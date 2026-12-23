/**
 * Converts processed DOCX XML (post-merge) to HTML suitable for Blob.toPdf().
 * Uses string-based XML parsing for DOCX-specific namespace handling.
 */
public with sharing class DocGenHtmlRenderer {
    private static final String HTML_PREFIX =
        '<html><head><meta charset="utf-8"/><style>' +
        '@page { size: letter; margin: 1in; }' + // default — overridden by convertToHtmlWithHeaderFooter
        'body { font-family: Arial, "Arial Unicode MS", sans-serif; font-size: 11pt; line-height: 1.15; color: #000; }' +
        'h1 { font-size: 20pt; font-weight: bold; margin: 0 0 6pt 0; }' +
        'h2 { font-size: 16pt; font-weight: bold; margin: 0 0 4pt 0; }' +
        'h3 { font-size: 14pt; font-weight: bold; margin: 0 0 4pt 0; }' +
        'h4 { font-size: 12pt; font-weight: bold; margin: 0 0 4pt 0; }' +
        'h5 { font-size: 11pt; font-weight: bold; margin: 0 0 4pt 0; }' +
        'h6 { font-size: 10pt; font-weight: bold; margin: 0 0 4pt 0; }' +
        'h1, h2, h3, h4, h5, h6 { page-break-after: avoid; }' +
        'table { border-collapse: collapse; width: 100%; page-break-inside: auto; }' +
        'tr { page-break-inside: avoid; page-break-after: auto; }' +
        // Tight defaults: Word always emits explicit <w:spacing>/<w:tcMar> when authors
        // want padding, so a non-zero default ends up "flabby" (extra space the author
        // never asked for). Keep horizontal cell padding because Word's tcMar defaults
        // to ~108 twips (~5.4pt) on each side and zeroing it makes tables visually fuse.
        // #245 — an unbreakable token (URL, record Id, no-spaces reference code) has
        // nowhere to go under table-layout: fixed and spills across the cell border.
        // Both spellings are emitted: word-wrap is the legacy property Flying Saucer
        // recognizes, overflow-wrap is the standard one.
        'td, th { padding: 0 4pt; vertical-align: top; word-wrap: break-word; overflow-wrap: break-word; }' +
        'p { margin: 0; orphans: 2; widows: 2; page-break-inside: avoid; }' +
        // v1.97 — no global max-width on images. Inline width/height (emitted from
        // wp:extent or rich-text size tokens) is the authoritative size. Image-field
        // emits that need a content-fit cap set max-width inline instead.
        '' +
        'ul, ol { margin: 0; padding-left: 36pt; }' +
        'li { margin: 0; page-break-inside: avoid; }' +
        'hr { border: none; border-top: 1px solid #000; margin: 6pt 0; }' +
        'sub { vertical-align: sub; font-size: 0.8em; }' +
        'sup { vertical-align: super; font-size: 0.8em; }' +
        '</style></head><body>';

    private static final String HTML_SUFFIX = '</body></html>';

    // Styles XML from template — set before calling convertToHtml for style resolution
    public static String stylesXml;
    // Admin-set orientation override ('Landscape' | 'Portrait'). When set, uses
    // canonical 11×8.5 / 8.5×11 dimensions regardless of what the source DOCX
    // declares — DOCX page dims are often stale or carry old margins from the
    // author's environment, so the field is the source of truth.
    public static String orientationOverride;
    // 1.68 — page size + margins overrides. When set, parsePageDimensions resolves
    // canonical dimensions from the (size × orientation) matrix instead of reading
    // <w:pgSz>/<w:pgMar> from the source DOCX. Margins follow the preset, or parse
    // Custom_Margins__c when marginsOverride == 'Custom'. Cleared in renderPdf finally.
    public static String pageSizeOverride;
    public static String marginsOverride;
    public static String customMarginsOverride;
    // Document XML for the current render — set at top of convertToHtml so deeper
    // helpers (e.g. processPict for watermark sizing) can call parsePageDimensions
    // without threading documentXml through every method signature.
    private static String currentDocumentXml;
    // Admin-uploaded watermark/background image (ContentVersion ID). Set by
    // callers before convertToHtml when the template has a watermark configured
    // via the docGenAdmin LWC. When set, it OVERRIDES any Word VML watermark
    // extracted from the template's headers — first-class watermarks beat
    // embedded ones because the admin controlled both the size and the image.
    public static String overrideWatermarkCvId;

    /**
     * Injects the admin-uploaded watermark into a ready-to-render HTML document.
     * HTML templates (Type__c = 'HTML') skip convertToHtml entirely, so the DOCX
     * watermark path never runs for them — this is the HTML-path equivalent.
     * Emits the same position:fixed full-page overlay the DOCX path uses:
     * Flying Saucer repeats fixed elements on every page and ignores @page
     * background-size, so the overlay is the mechanism that actually renders.
     * Page dimensions come from the template's page-setup overrides when set,
     * otherwise from the HTML's own @page size declaration, defaulting to Letter.
     */
    public static String injectAdminWatermarkIntoHtml(String html) {
        if (String.isBlank(overrideWatermarkCvId) || String.isBlank(html)) {
            return html;
        }
        Decimal pgW = 8.5;
        Decimal pgH = 11.0;
        if (String.isNotBlank(orientationOverride) || String.isNotBlank(pageSizeOverride)) {
            Map<String, Decimal> dims = parsePageDimensions(html);
            pgW = dims.get('pageWidth');
            pgH = dims.get('pageHeight');
        } else {
            List<Decimal> cssDims = parseCssPageSizeInches(html);
            if (cssDims != null) {
                pgW = cssDims[0];
                pgH = cssDims[1];
            }
        }
        String safeOverride = sanitizeCssUrlToken(overrideWatermarkCvId);
        String adminSrc = '/sfc/servlet.shepherd/version/download/' + safeOverride;
        Decimal halfW = (pgW / 2).setScale(3);
        Decimal halfH = (pgH / 2).setScale(3);
        String overlay =
            '<div class="docgen-watermark" style="position:fixed;top:50%;left:50%;' +
            'margin-left:-' +
            halfW +
            'in;margin-top:-' +
            halfH +
            'in;z-index:0;pointer-events:none;">' +
            '<img src="' +
            adminSrc +
            '" style="width:' +
            pgW +
            'in;height:' +
            pgH +
            'in;"/></div>';
        Matcher bodyOpen = Pattern.compile('(?is)<body\\b[^>]*>').matcher(html);
        if (bodyOpen.find()) {
            return html.substring(0, bodyOpen.end()) + overlay + html.substring(bodyOpen.end());
        }
        return overlay + html;
    }

    /**
     * Parses `@page { size: ... }` from source CSS into inches. Handles explicit
     * two-value sizes with in/mm/cm/pt/px units and the Letter/A4/Legal keywords
     * with an optional `landscape` modifier. Returns null when the HTML declares
     * no usable size (caller falls back to Letter portrait).
     */
    private static List<Decimal> parseCssPageSizeInches(String html) {
        Matcher pageBlock = Pattern.compile('(?is)@page[^\\{]*\\{([^\\}]*)\\}').matcher(html);
        if (!pageBlock.find()) {
            return null;
        }
        Matcher sz = Pattern.compile('(?i)size\\s*:\\s*([^;\\}]+)').matcher(pageBlock.group(1));
        if (!sz.find()) {
            return null;
        }
        String val = sz.group(1).trim().toLowerCase();
        Boolean landscape = val.contains('landscape');
        Decimal w = null;
        Decimal h = null;
        Matcher num = Pattern.compile('([0-9]*\\.?[0-9]+)\\s*(in|mm|cm|pt|px)').matcher(val);
        List<Decimal> nums = new List<Decimal>();
        while (num.find()) {
            Decimal v = Decimal.valueOf(num.group(1));
            String unit = num.group(2);
            if (unit == 'mm') {
                v = v / 25.4;
            } else if (unit == 'cm') {
                v = v / 2.54;
            } else if (unit == 'pt') {
                v = v / 72;
            } else if (unit == 'px') {
                v = v / 96;
            }
            nums.add(v);
        }
        if (nums.size() >= 2) {
            w = nums[0];
            h = nums[1];
        } else if (val.contains('a4')) {
            w = 8.268;
            h = 11.693;
        } else if (val.contains('legal')) {
            w = 8.5;
            h = 14;
        } else if (val.contains('letter')) {
            w = 8.5;
            h = 11;
        }
        if (w == null || h == null) {
            return null;
        }
        if (landscape && h > w) {
            Decimal t = w;
            w = h;
            h = t;
        }
        return new List<Decimal>{ w.setScale(3), h.setScale(3) };
    }
    // #28 async-safe fallback: map of table-style-name → border CSS, pre-extracted in admin
    // context and cached in Signature_Data__c. Checked by resolveTableStyleBorder BEFORE
    // parsing stylesXml, so queueables running as Automated Process (which can't access
    // the pre-decomposed ContentVersions) still render table-style borders correctly.
    public static Map<String, String> tableStyleBorderMap;
    // #28 async fallback: styleName → {color, fontFamily, fontSize, bold, italic} — pre-
    // extracted in admin context, cached in Signature_Data__c, consulted by
    // resolveStyleTextAttributes before parsing stylesXml. Same rationale as the borders map.
    public static Map<String, Map<String, String>> styleTextAttrsMap;

    /**
     * Extracts a compact borders map from styles.xml for async fallback use.
     * Walks every <w:style w:type="table" w:styleId="X"> element, captures the first-found
     * border side if the style has <w:tblBorders>, and returns a name→CSS map. Callers can
     * serialize this to JSON and stash it on a record for later retrieval — useful when
     * the async render context can't re-query the full styles.xml ContentVersion.
     */
    /**
     * Extracts a compact styleName → text-attributes map from styles.xml for async
     * fallback use. Covers color, font, size, bold, italic — enough to fix
     * styles.xml-dependent text rendering in the signature PDF queueable context
     * where the full stylesXml can't be loaded (Automated Process user + ContentVersion).
     */
    public static Map<String, Map<String, String>> extractStyleTextAttributeMap(String stylesXmlSource) {
        Map<String, Map<String, String>> out = new Map<String, Map<String, String>>();
        if (String.isBlank(stylesXmlSource))
            return out;
        Pattern p = Pattern.compile('<w:style [^>]*w:styleId="([^"]+)"[^>]*>([\\s\\S]*?)</w:style>');
        Matcher m = p.matcher(stylesXmlSource);
        while (m.find()) {
            String styleName = m.group(1);
            String styleDef = m.group(2);
            Map<String, String> attrs = new Map<String, String>();
            String color = extractAttr(styleDef, 'w:color', 'w:val');
            if (color != null && color != 'auto' && color.length() >= 6)
                attrs.put('color', color);
            String font = extractAttr(styleDef, 'w:rFonts', 'w:ascii');
            if (font == null)
                font = extractAttr(styleDef, 'w:rFonts', 'w:hAnsi');
            if (String.isNotBlank(font))
                attrs.put('fontFamily', font);
            String sz = extractAttr(styleDef, 'w:sz', 'w:val');
            if (sz != null && sz.isNumeric())
                attrs.put('fontSize', sz);
            if (isOoxmlOnOffElementTrue(styleDef, 'w:b'))
                attrs.put('bold', 'true');
            if (isOoxmlOnOffElementTrue(styleDef, 'w:i'))
                attrs.put('italic', 'true');
            if (!attrs.isEmpty())
                out.put(styleName, attrs);
        }
        return out;
    }

    public static Map<String, String> extractTableStyleBorderMap(String stylesXmlSource) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(stylesXmlSource))
            return out;
        Pattern p = Pattern.compile('<w:style [^>]*w:styleId="([^"]+)"[^>]*>([\\s\\S]*?)</w:style>');
        Matcher m = p.matcher(stylesXmlSource);
        while (m.find()) {
            String styleName = m.group(1);
            String styleDef = m.group(2);
            if (!styleDef.contains('<w:tblBorders'))
                continue;
            String border = parseBorderSide(styleDef, 'w:top');
            if (border == null)
                border = parseBorderSide(styleDef, 'w:insideH');
            if (border == null)
                border = '0.5pt solid #000';
            out.put(styleName, border);
        }
        return out;
    }

    // Numbering XML from template — set before calling convertToHtml for list type resolution
    public static String numberingXml;

    // #661 — the document's footnotes and endnotes for the current convertToHtml call.
    // Set from the DOCGEN_FOOTNOTES / DOCGEN_ENDNOTES markers, cleared once the notes
    // are rendered. Null outside convertToHtml, so other entry points render no marks.
    private static NoteSet footnotes;
    private static NoteSet endnotes;
    // The mark of the note being rendered, written where the note body has <w:footnoteRef/>.
    private static String currentNoteMark;

    // Unit conversions
    private static final Decimal HALF_POINTS_TO_PT = 0.5; // half-points → pt (÷2)
    private static final Decimal TWIPS_TO_PT = 0.05; // twips → pt (÷20)
    private static final Decimal EMU_TO_PX = 0.000104987; // EMU → px (÷9525)

    // Standard Word heading style IDs → HTML heading levels
    private static final Map<String, Integer> HEADING_STYLE_MAP = new Map<String, Integer>{
        'Heading1' => 1,
        'heading1' => 1,
        'Heading 1' => 1,
        'Heading2' => 2,
        'heading2' => 2,
        'Heading 2' => 2,
        'Heading3' => 3,
        'heading3' => 3,
        'Heading 3' => 3,
        'Heading4' => 4,
        'heading4' => 4,
        'Heading 4' => 4,
        'Heading5' => 5,
        'heading5' => 5,
        'Heading 5' => 5,
        'Heading6' => 6,
        'heading6' => 6,
        'Heading 6' => 6
    };

    // Word style IDs that imply a list item
    private static final Set<String> LIST_STYLE_IDS = new Set<String>{
        'ListParagraph',
        'listparagraph',
        'ListBullet',
        'ListNumber',
        'List Paragraph',
        'List Bullet',
        'List Number'
    };

    /**
     * Converts processed DOCX XML content and associated images into an HTML string
     * suitable for Blob.toPdf().
     * @param documentXml The processed word/document.xml content (post-merge)
     * @param images Map of relationship IDs to base64-encoded image data
     * @return HTML string ready for Blob.toPdf()
     */
    public static String convertToHtml(String documentXml, Map<String, String> images) {
        return convertToHtml(documentXml, images, null);
    }

    /**
     * Converts document XML to HTML with custom font CSS injected into the style block.
     * @param documentXml The processed word/document.xml content (post-merge)
     * @param images Map of relationship IDs to image URLs or base64 data
     * @param fontFaceCss @font-face CSS declarations to inject (null = no custom fonts)
     * @return HTML string ready for Blob.toPdf()
     */
    public static String convertToHtml(String documentXml, Map<String, String> images, String fontFaceCss) {
        if (String.isBlank(documentXml)) {
            return HTML_PREFIX + HTML_SUFFIX;
        }
        if (images == null) {
            images = new Map<String, String>();
        }
        currentDocumentXml = documentXml;

        // Extract header/footer markers if present. Six possible markers:
        //   DEFAULT (every page) / FIRST (page 1 when w:titlePg is set) / EVEN (rare)
        // for both header and footer. Older templates only emit DEFAULT — keeping
        // backward compat with the original two-marker behavior.
        String mainXml = documentXml;
        String headerXml = '';
        String footerXml = '';
        String headerFirstXml = '';
        String footerFirstXml = '';
        Map<String, String> extracted = extractMarkerSection(mainXml, 'DOCGEN_HEADER_START', 'DOCGEN_HEADER_END');
        headerXml = extracted.get('content');
        mainXml = extracted.get('remainder');
        extracted = extractMarkerSection(mainXml, 'DOCGEN_HEADER_FIRST_START', 'DOCGEN_HEADER_FIRST_END');
        headerFirstXml = extracted.get('content');
        mainXml = extracted.get('remainder');
        extracted = extractMarkerSection(mainXml, 'DOCGEN_FOOTER_START', 'DOCGEN_FOOTER_END');
        footerXml = extracted.get('content');
        mainXml = extracted.get('remainder');
        extracted = extractMarkerSection(mainXml, 'DOCGEN_FOOTER_FIRST_START', 'DOCGEN_FOOTER_FIRST_END');
        footerFirstXml = extracted.get('content');
        mainXml = extracted.get('remainder');
        // Even-page distinct markers are stripped but not yet wired to a separate
        // CSS @page rule — Flying Saucer's @page :left/:right support is partial
        // and the customer use case for even-only headers is rare. They render
        // as part of the default pair for now.
        extracted = extractMarkerSection(mainXml, 'DOCGEN_HEADER_EVEN_START', 'DOCGEN_HEADER_EVEN_END');
        if (String.isNotBlank(extracted.get('content'))) {
            headerXml += extracted.get('content');
        }
        mainXml = extracted.get('remainder');
        extracted = extractMarkerSection(mainXml, 'DOCGEN_FOOTER_EVEN_START', 'DOCGEN_FOOTER_EVEN_END');
        if (String.isNotBlank(extracted.get('content'))) {
            footerXml += extracted.get('content');
        }
        mainXml = extracted.get('remainder');
        // #661 — footnotes and endnotes. Read before the body so each reference
        // can write its number, then rendered after the body.
        extracted = extractMarkerSection(mainXml, 'DOCGEN_FOOTNOTES_START', 'DOCGEN_FOOTNOTES_END');
        footnotes = parseNotes(
            extracted.get('content'),
            'footnote',
            noteNumberFormat(documentXml, 'w:footnotePr', 'decimal')
        );
        mainXml = extracted.get('remainder');
        extracted = extractMarkerSection(mainXml, 'DOCGEN_ENDNOTES_START', 'DOCGEN_ENDNOTES_END');
        endnotes = parseNotes(
            extracted.get('content'),
            'endnote',
            noteNumberFormat(documentXml, 'w:endnotePr', 'lowerRoman')
        );
        mainXml = extracted.get('remainder');

        String bodyContent = extractBodyContent(mainXml);
        String html;
        try {
            html = processBodyContent(bodyContent, images);
            html += renderNotes(footnotes, images) + renderNotes(endnotes, images);
        } finally {
            footnotes = null;
            endnotes = null;
            currentNoteMark = null;
        }

        // Watermark resolution order:
        //   1. Admin-uploaded watermark (overrideWatermarkCvId set by caller) —
        //      first-class path, admin controlled both size and image, no VML
        //      parsing needed
        //   2. Word-embedded VML watermark extracted from headers — legacy path
        //      with documented Scale/Washout/rotation limitations
        // Parse page dimensions first so we can size the watermark to match
        // what Word would render (VML width/height vs page width/height).
        Map<String, Decimal> wmPageDims = parsePageDimensions(documentXml);
        String watermarkPageBgCss = '';
        String watermarkOverlayHtml = '';
        if (String.isNotBlank(overrideWatermarkCvId)) {
            // Admin upload has no VML — default to filling the page exactly.
            // sanitizeCssUrlToken strips quotes/parens/whitespace so a malformed
            // watermark src can't break out of the surrounding url('...') token.
            String safeOverride = sanitizeCssUrlToken(overrideWatermarkCvId);
            String adminSrc = '/sfc/servlet.shepherd/version/download/' + safeOverride;
            watermarkPageBgCss =
                'background-image: url(\'' +
                adminSrc +
                '\'); ' +
                'background-position: center center; background-repeat: no-repeat; background-size: 100% 100%;';
            // Also emit the position:fixed overlay so the admin-uploaded watermark
            // actually scales (Flying Saucer ignores @page background-size).
            if (
                wmPageDims != null &&
                wmPageDims.containsKey('pageWidth') &&
                wmPageDims.containsKey('pageHeight') &&
                wmPageDims.get('pageWidth') > 0 &&
                wmPageDims.get('pageHeight') > 0
            ) {
                Decimal pgW = wmPageDims.get('pageWidth');
                Decimal pgH = wmPageDims.get('pageHeight');
                Decimal halfWIn = (pgW / 2).setScale(3);
                Decimal halfHIn = (pgH / 2).setScale(3);
                watermarkOverlayHtml =
                    '<div class="docgen-watermark" style="position:fixed;top:50%;left:50%;' +
                    'margin-left:-' +
                    halfWIn +
                    'in;margin-top:-' +
                    halfHIn +
                    'in;z-index:0;pointer-events:none;">' +
                    '<img src="' +
                    adminSrc +
                    '" ' +
                    'style="width:' +
                    pgW +
                    'in;height:' +
                    pgH +
                    'in;"/>' +
                    '</div>';
            }
        }
        Map<String, String> bodyExtract = extractWatermarks(html, wmPageDims);
        html = bodyExtract.get('html');
        if (String.isBlank(watermarkPageBgCss) && String.isNotBlank(bodyExtract.get('pageBgCss'))) {
            watermarkPageBgCss = bodyExtract.get('pageBgCss');
        }
        // Only fall through to VML overlay when admin override didn't already set one
        if (String.isBlank(watermarkOverlayHtml) && String.isNotBlank(bodyExtract.get('watermarkOverlayHtml'))) {
            watermarkOverlayHtml = bodyExtract.get('watermarkOverlayHtml');
        }

        // Process header/footer HTML for Flying Saucer running elements
        String headerHtml = '';
        String footerHtml = '';
        String headerFirstHtml = '';
        String footerFirstHtml = '';
        if (
            String.isNotBlank(headerXml) ||
            String.isNotBlank(footerXml) ||
            String.isNotBlank(headerFirstXml) ||
            String.isNotBlank(footerFirstXml)
        ) {
            headerHtml = String.isNotBlank(headerXml) ? processBodyContent(extractBodyContent(headerXml), images) : '';
            footerHtml = String.isNotBlank(footerXml) ? processBodyContent(extractBodyContent(footerXml), images) : '';
            headerFirstHtml = String.isNotBlank(headerFirstXml)
                ? processBodyContent(extractBodyContent(headerFirstXml), images)
                : '';
            footerFirstHtml = String.isNotBlank(footerFirstXml)
                ? processBodyContent(extractBodyContent(footerFirstXml), images)
                : '';

            // Watermarks may live in any header XML (most common); pick up @page bg from there too.
            // Walk all four header/footer HTMLs in order until we find a watermark.
            for (String htmlVar : new List<String>{ 'header', 'headerFirst', 'footer', 'footerFirst' }) {
                String content;
                if (htmlVar == 'header') {
                    content = headerHtml;
                } else if (htmlVar == 'headerFirst') {
                    content = headerFirstHtml;
                } else if (htmlVar == 'footer') {
                    content = footerHtml;
                } else {
                    content = footerFirstHtml;
                }
                Map<String, String> wExtract = extractWatermarks(content, wmPageDims);
                if (String.isBlank(watermarkOverlayHtml) && String.isNotBlank(wExtract.get('watermarkOverlayHtml'))) {
                    watermarkOverlayHtml = wExtract.get('watermarkOverlayHtml');
                }
                String stripped = wExtract.get('html');
                if (htmlVar == 'header') {
                    headerHtml = stripped;
                } else if (htmlVar == 'headerFirst') {
                    headerFirstHtml = stripped;
                } else if (htmlVar == 'footer') {
                    footerHtml = stripped;
                } else {
                    footerFirstHtml = stripped;
                }
                if (String.isBlank(watermarkPageBgCss) && String.isNotBlank(wExtract.get('pageBgCss'))) {
                    watermarkPageBgCss = wExtract.get('pageBgCss');
                }
            }

            // Zero out paragraph margins inside header/footer for tight spacing
            headerHtml = headerHtml.replace('<p>', '<p style="margin:0;">');
            footerHtml = footerHtml.replace('<p>', '<p style="margin:0;">');
            headerFirstHtml = headerFirstHtml.replace('<p>', '<p style="margin:0;">');
            footerFirstHtml = footerFirstHtml.replace('<p>', '<p style="margin:0;">');

            headerHtml = trimEmptyChromeParagraphs(headerHtml);
            footerHtml = trimEmptyChromeParagraphs(footerHtml);
            headerFirstHtml = trimEmptyChromeParagraphs(headerFirstHtml);
            footerFirstHtml = trimEmptyChromeParagraphs(footerFirstHtml);
        }

        // Check if document has a title page (Different First Page in Word)
        // <w:titlePg/> in the final <w:sectPr> means page 1 gets a separate
        // header/footer pair (or none, if no first-typed reference exists).
        Boolean hasTitlePage = isOoxmlOnOffElementTrue(documentXml, 'w:titlePg');

        // Build dynamic page CSS from document dimensions + styles
        // (wmPageDims was computed above for watermark sizing; reuse here)
        Map<String, Decimal> pageDims = wmPageDims;
        FirstPageChromeReservation firstPageReservation = reserveSpaceForHeaderFooter(
            pageDims,
            documentXml,
            headerXml,
            footerXml,
            headerFirstXml,
            footerFirstXml,
            hasTitlePage
        );
        String cellPadding = resolveDefaultCellPadding();
        Boolean hasHeader = String.isNotBlank(headerHtml);
        Boolean hasFooter = String.isNotBlank(footerHtml);
        Boolean hasHeaderFirst = String.isNotBlank(headerFirstHtml);
        Boolean hasFooterFirst = String.isNotBlank(footerFirstHtml);
        Decimal headerDistance = readPageDistanceInches(documentXml, 'w:header', 0.5);
        Decimal footerDistance = readPageDistanceInches(documentXml, 'w:footer', 0.5);

        // Build @page rule with running header/footer margin boxes (Flying Saucer)
        // CSS @page rule order: properties before nested margin boxes.
        // CRITICAL: the @page `size` property is EITHER `<length> <length>` for
        // explicit dimensions OR `<page-name> [landscape|portrait]` for a named
        // size. Mixing the two (e.g. `size: 11in 8.5in landscape`) is invalid
        // CSS and Flying Saucer falls back to default 8.5×11 portrait. Keep
        // the explicit-dimension form: width > height implicitly produces
        // landscape orientation through the engine's MediaBox derivation.
        // Decimal division can emit scientific notation (zero twips → 0E+1).
        // CSS lengths must use plain decimal strings, including zero margins.
        String dynamicPageCss =
            '@page { size: ' +
            pageDims.get('pageWidth').toPlainString() +
            'in ' +
            pageDims.get('pageHeight').toPlainString() +
            'in; ' +
            'margin: ' +
            pageDims.get('marginTop').toPlainString() +
            'in ' +
            pageDims.get('marginRight').toPlainString() +
            'in ' +
            pageDims.get('marginBottom').toPlainString() +
            'in ' +
            pageDims.get('marginLeft').toPlainString() +
            'in;';
        if (String.isNotBlank(watermarkPageBgCss)) {
            dynamicPageCss += ' ' + watermarkPageBgCss;
        }
        if (hasHeader) {
            dynamicPageCss +=
                ' @top-center { content: element(docgen-running-header); vertical-align: top; padding-top: ' +
                headerDistance.toPlainString() +
                'in; }';
        }
        if (hasFooter) {
            dynamicPageCss +=
                ' @bottom-center { content: element(docgen-running-footer); vertical-align: bottom; padding-bottom: ' +
                footerDistance.toPlainString() +
                'in; }';
        }
        dynamicPageCss += ' }';

        // Title page handling. With <w:titlePg/> the doc tells us page 1 is distinct.
        // Three cases:
        //   1. Has explicit first-typed header/footer → swap in those running elements.
        //   2. Has only default pair → suppress on page 1 (legacy v1 behavior).
        //   3. No headers/footers at all → no rule needed.
        if (hasTitlePage) {
            String firstPageCss = '';
            if (firstPageReservation != null && firstPageReservation.hasOverrides == true) {
                firstPageCss +=
                    'margin: ' +
                    firstPageReservation.marginTop.toPlainString() +
                    'in ' +
                    pageDims.get('marginRight').toPlainString() +
                    'in ' +
                    firstPageReservation.marginBottom.toPlainString() +
                    'in ' +
                    pageDims.get('marginLeft').toPlainString() +
                    'in; ';
            }
            if (hasHeaderFirst) {
                firstPageCss +=
                    '@top-center { content: element(docgen-running-header-first); vertical-align: top; padding-top: ' +
                    headerDistance.toPlainString() +
                    'in; }';
            } else if (hasHeader) {
                firstPageCss += '@top-center { content: normal; }';
            }
            if (hasFooterFirst) {
                firstPageCss +=
                    '@bottom-center { content: element(docgen-running-footer-first); vertical-align: bottom; padding-bottom: ' +
                    footerDistance.toPlainString() +
                    'in; }';
            } else if (hasFooter) {
                firstPageCss += '@bottom-center { content: normal; }';
            }
            if (String.isNotBlank(firstPageCss)) {
                dynamicPageCss += ' @page :first { ' + firstPageCss + ' }';
            }
        }

        // Running element CSS — tells Flying Saucer to pull these divs out of flow
        // and place them in the @page margin boxes on every page
        String runningCss = '';
        if (hasHeader) {
            runningCss += '#docgen-header { position: running(docgen-running-header); }';
        }
        if (hasFooter) {
            runningCss += '#docgen-footer { position: running(docgen-running-footer); }';
        }
        if (hasHeaderFirst) {
            runningCss += '#docgen-header-first { position: running(docgen-running-header-first); }';
        }
        if (hasFooterFirst) {
            runningCss += '#docgen-footer-first { position: running(docgen-running-footer-first); }';
        }

        // Check if document default style is RTL (Normal style with <w:bidi/> in styles.xml)
        // Spring '26 Blob.toPdf() uses the Visualforce PDF engine (Flying Saucer).
        // Flying Saucer does NOT properly implement Unicode Bidi Algorithm —
        // direction:rtl causes double-reversal. Use text-align:right for layout
        // and Arial Unicode MS for glyph rendering (the only multibyte-capable font).
        Boolean isDocRtl = isDefaultStyleRtl();
        String bodyFont = isDocRtl ? '\'Arial Unicode MS\', Arial, sans-serif' : 'Arial, sans-serif';
        // #751 — runs that set no font or size inherit the document default in Word, so
        // the body carries it too. RTL documents keep Arial Unicode MS for glyph coverage.
        Map<String, String> docDefaultText = resolveDocumentDefaultTextAttributes();
        String defaultFont = sanitizeCssToken(docDefaultText.get('fontFamily'));
        if (!isDocRtl && String.isNotBlank(defaultFont)) {
            bodyFont = '\'' + defaultFont.trim() + '\', ' + wordFontFallback(defaultFont);
        }
        String bodyFontSize = '11pt';
        if (docDefaultText.containsKey('fontSize')) {
            bodyFontSize = (Integer.valueOf(docDefaultText.get('fontSize')) * HALF_POINTS_TO_PT) + 'pt';
        }

        String rtlBodyCss = isDocRtl ? ' text-align: right;' : '';
        String dynamicCss =
            dynamicPageCss +
            runningCss +
            // Word's page margins are already applied by @page. The browser's
            // default body inset would add to them and overflow full-page covers.
            'body { margin: 0; font-family: ' +
            bodyFont +
            '; font-size: ' +
            bodyFontSize +
            '; line-height: 1.15; color: #000;' +
            rtlBodyCss +
            ' }' +
            'h1 { font-size: 20pt; font-weight: bold; margin: 0 0 6pt 0; }' +
            'h2 { font-size: 16pt; font-weight: bold; margin: 0 0 4pt 0; }' +
            'h3 { font-size: 14pt; font-weight: bold; margin: 0 0 4pt 0; }' +
            'h4 { font-size: 12pt; font-weight: bold; margin: 0 0 4pt 0; }' +
            'h5 { font-size: 11pt; font-weight: bold; margin: 0 0 4pt 0; }' +
            'h6 { font-size: 10pt; font-weight: bold; margin: 0 0 4pt 0; }' +
            'h1, h2, h3, h4, h5, h6 { page-break-after: avoid; }' +
            // max-width: 100% clamps tables whose authored <w:tblW> is slightly wider
            // than the page content area (e.g. 14696tw / 10.21" on a 10" landscape area
            // with 0.5" margins). Word silently shrink-to-fits; without this clamp the
            // overflow gets clipped by Flying Saucer at the page edge.
            'table { border-collapse: collapse; width: 100%; page-break-inside: auto; }' +
            'tr { page-break-inside: avoid; page-break-after: auto; }' +
            // box-sizing: border-box matches Word's <w:tcW> semantics — the declared cell
            // width is the OUTER width (including tcMar padding). Without this the default
            // content-box adds padding on top of width, so each cell renders ~10.8pt wider
            // than authored and multi-column tables overflow the page margins.
            'td, th { padding: ' +
            cellPadding +
            // #245 — see the static prefix: break unbreakable tokens rather than
            // letting them overflow the cell under table-layout: fixed.
            '; vertical-align: top; box-sizing: border-box; word-wrap: break-word; overflow-wrap: break-word; }' +
            // Tight defaults: Word always emits explicit <w:spacing> when authors want
            // paragraph spacing — letting it default to 8pt produces "flabby" output the
            // author never asked for (especially noticeable in tight address blocks).
            'p { margin: 0; orphans: 2; widows: 2; page-break-inside: avoid; }' +
            // v1.97 — no global max-width on images. Inline width/height (emitted from
            // wp:extent or rich-text size tokens) is the authoritative size. Image-field
            // emits that need a content-fit cap set max-width inline instead.
            '' +
            'ul, ol { margin: 0; padding-left: 36pt; }' +
            'li { margin: 0; page-break-inside: avoid; }' +
            'hr { border: none; border-top: 1px solid #000; margin: 6pt 0; }' +
            'sub { vertical-align: sub; font-size: 0.8em; }' +
            'sup { vertical-align: super; font-size: 0.8em; }' +
            '.docgen-page-num::before { content: counter(page); }' +
            '.docgen-page-total::before { content: counter(pages); }' +
            '.docgen-body-content { position: relative; z-index: 2; }';
        String bodyTag = '<body>';
        String dynamicPrefix = '<html><head><meta charset="utf-8"/><style>' + dynamicCss + '</style></head>' + bodyTag;

        // Always use dynamic prefix — it has resolved page dimensions and cell padding
        // Inject font-face CSS if provided
        if (String.isNotBlank(fontFaceCss)) {
            dynamicPrefix =
                '<html><head><meta charset="utf-8"/><style>' +
                fontFaceCss +
                dynamicCss +
                '</style></head>' +
                bodyTag;
        }

        // Insert running header/footer divs at top of body — Flying Saucer pulls them
        // out of normal flow and places them in @page margin boxes on every page.
        // Watermarks render via @page background-image (set above) and never appear
        // in body DOM — that's how they extend to true page bleed.
        String bodyHtml = '';
        if (String.isNotBlank(watermarkOverlayHtml)) {
            // position:fixed sized watermark — body content sits above via z-index
            bodyHtml += watermarkOverlayHtml;
        }
        // data-dg-region tells the Designer that these divs are running CHROME, not
        // body content, so a Word template converted to HTML puts <w:hdr>/<w:ftr>
        // into Header_Html__c / Footer_Html__c instead of leaving them inline at the
        // top of the document (DESIGNER_PLAN_V2 step 3). Purely an annotation:
        // Flying Saucer selects these divs by #id and ignores unknown data
        // attributes, so PDF output is byte-identical.
        //
        // Only the DEFAULT pair is marked. The -first variants below have no
        // template field to be adopted into (there is one Header_Html__c, not one
        // per page context), and marking them would drop them on import.
        if (hasHeader) {
            bodyHtml += '<div id="docgen-header" data-dg-region="header">' + headerHtml + '</div>';
        }
        if (hasFooter) {
            bodyHtml += '<div id="docgen-footer" data-dg-region="footer">' + footerHtml + '</div>';
        }
        if (hasHeaderFirst) {
            bodyHtml += '<div id="docgen-header-first">' + headerFirstHtml + '</div>';
        }
        if (hasFooterFirst) {
            bodyHtml += '<div id="docgen-footer-first">' + footerFirstHtml + '</div>';
        }
        if (String.isNotBlank(watermarkOverlayHtml)) {
            bodyHtml += '<div class="docgen-body-content">' + html + '</div>';
        } else {
            bodyHtml += html;
        }

        // Post-process textbox sentinel markers into positioned <div>s. The
        // markers were emitted by unwrapTextboxes during XML preprocessing and
        // emerged here as <p>__DGTXBX_OPEN_...__</p> / <p>__DGTXBX_CLOSE__</p>.
        bodyHtml = postProcessTextboxMarkers(bodyHtml, pageDims);

        return dynamicPrefix + wrapNonLatinGlyphs(bodyHtml) + HTML_SUFFIX;
    }

    /**
     * Replaces textbox sentinel paragraphs with positioned <div> wrappers.
     *
     * Markers emitted by unwrapTextboxes look like:
     *   <p>__DGTXBX_OPEN|left=6.349|top=0.44|w=1.469|h=3.05|vert=eaVert__</p>
     *   ... rendered textbox paragraphs ...
     *   <p>__DGTXBX_CLOSE__</p>
     *
     * The OPEN <p> is replaced with a positioned <div> sized to the textbox
     * dimensions. vert=eaVert/vert270/vert270... is mapped to a CSS rotation
     * via transform: rotate(...). Flying Saucer's writing-mode support is
     * incomplete, so we use transform: rotate which IS reliably honored.
     */
    private static String postProcessTextboxMarkers(String html, Map<String, Decimal> pageDims) {
        if (String.isBlank(html) || !html.contains('__DGTXBX_OPEN')) {
            return html;
        }
        String result = html;
        Integer guard = 0;
        while (result.contains('__DGTXBX_OPEN') && guard < 50) {
            guard++;
            Integer openStart = result.indexOf('<p>__DGTXBX_OPEN');
            if (openStart == -1) {
                // Marker text may have been wrapped differently (e.g. <p style="..."><span>...)
                openStart = result.indexOf('__DGTXBX_OPEN');
                if (openStart == -1)
                    break;
                // Walk backwards to find enclosing <p
                Integer pTagStart = result.lastIndexOf('<p', openStart);
                if (pTagStart == -1)
                    break;
                openStart = pTagStart;
            }
            Integer markerEnd = result.indexOf('__', openStart + 13); // skip "<p>__DGTXBX_OPEN"
            if (markerEnd == -1)
                break;
            // Find the closing </p> after the marker
            Integer pCloseEnd = result.indexOf('</p>', markerEnd);
            if (pCloseEnd == -1)
                break;
            String markerBlock = result.substring(openStart, pCloseEnd + 4);

            // Parse the metadata from the marker string
            String metaStart = '__DGTXBX_OPEN';
            Integer metaStartIdx = markerBlock.indexOf(metaStart);
            String meta = markerBlock.substring(metaStartIdx + metaStart.length());
            meta = meta.substringBefore('__');

            Decimal leftIn = 0;
            Decimal topIn = 0;
            Decimal widthIn = 0;
            Decimal heightIn = 0;
            String vert = '';
            String hrel = '';
            String vrel = '';
            Boolean isFlow = false;
            String fillColor = '';
            String bdrColor = '';
            String bdrWidth = '';
            String boxPad = '';
            for (String part : meta.split('\\|')) {
                if (part.startsWith('left=')) {
                    try {
                        leftIn = Decimal.valueOf(part.substring(5));
                    } catch (Exception e) {
                    }
                } else if (part.startsWith('top=')) {
                    try {
                        topIn = Decimal.valueOf(part.substring(4));
                    } catch (Exception e) {
                    }
                } else if (part.startsWith('w=')) {
                    try {
                        widthIn = Decimal.valueOf(part.substring(2));
                    } catch (Exception e) {
                    }
                } else if (part.startsWith('h=')) {
                    try {
                        heightIn = Decimal.valueOf(part.substring(2));
                    } catch (Exception e) {
                    }
                } else if (part.startsWith('vert=')) {
                    vert = part.substring(5);
                } else if (part.startsWith('hrel=')) {
                    hrel = part.substring(5);
                } else if (part.startsWith('vrel=')) {
                    vrel = part.substring(5);
                } else if (part == 'flow=1') {
                    isFlow = true;
                } else if (part.startsWith('fill=')) {
                    fillColor = part.substring(5);
                } else if (part.startsWith('bdr=')) {
                    bdrColor = part.substring(4);
                } else if (part.startsWith('bdrw=')) {
                    bdrWidth = part.substring(5);
                } else if (part.startsWith('pad=')) {
                    boxPad = part.substring(4);
                }
            }

            // Determine rotation angle from vert. Flying Saucer doesn't honor
            // CSS transform/writing-mode on <div> content, so we use SVG
            // <foreignObject> with a transform attribute (which IS honored).
            // - eaVert / vert: top-to-bottom Asian — rotate 90° clockwise
            // - vert270: bottom-to-top (counter-clockwise 90°)
            // - default: no rotation
            Integer rotateDeg = 0;
            if (vert == 'eaVert' || vert == 'vert') {
                rotateDeg = 90;
            } else if (vert == 'vert270') {
                rotateDeg = -90;
            }
            String innerTransform = (rotateDeg != 0) ? 'rotation' : '';

            // Wrap content in TWO divs: outer with position:absolute for placement,
            // inner with explicit width/height for proper child layout. Flying Saucer's
            // position:absolute clamps child widths, but a non-positioned inner div
            // restores the layout context so the table/bars render at full size.
            // Flying Saucer's position:absolute clamps children's width to
            // content-shrink, breaking explicit width on the table/cells inside.
            // Workaround: use position:relative + negative margin trick. The
            // outer wrapper carries the position:absolute for placement; inside
            // it, a normal-flow div with explicit width holds the content.
            // The key is that position:absolute DOES respect width on itself —
            // it just clamps child widths. So we set explicit width on the
            // positioned wrapper, then the table width:100% takes that width.
            // (Empirically this still didn't fix it — Flying Saucer ignores
            // table width inside absolute parents regardless. So we use a
            // fixed-pt width that the renderer DOES honor.)
            // Flying Saucer's position:fixed treats coords as content-area-
            // relative. Apply OOXML relativeFrom math:
            //   page → coords page-relative; subtract margins
            //   margin/column/character/paragraph → coords content-relative; use as-is
            // KNOWN LIMITATION: textboxes that extend past the content area
            // right/bottom edge will be clipped by Flying Saucer's position:fixed
            // clipping. Authors should keep textbox right edge within the
            // content area (page-width - right-margin). For ticket-style
            // layouts where the textbox needs to bleed past margins, author
            // the watermark image with the textbox area inside the content
            // safe zone.
            Decimal mLeftIn = (pageDims != null && pageDims.containsKey('marginLeft')) ? pageDims.get('marginLeft') : 1;
            Decimal mTopIn = (pageDims != null && pageDims.containsKey('marginTop')) ? pageDims.get('marginTop') : 1;
            Decimal effLeftIn = (hrel == 'page') ? Math.max(0, leftIn - mLeftIn) : leftIn;
            Decimal effTopIn = isFlow ? topIn : ((vrel == 'page') ? Math.max(0, topIn - mTopIn) : topIn);
            String posMode = isFlow ? 'absolute' : 'fixed';
            String outerStyle =
                'position:' +
                posMode +
                ';' +
                'left:' +
                effLeftIn +
                'in;' +
                'top:' +
                effTopIn +
                'in;' +
                'width:' +
                widthIn +
                'in;';
            if (heightIn > 0 && (String.isNotBlank(fillColor) || String.isNotBlank(bdrColor))) {
                outerStyle += 'min-height:' + heightIn + 'in;box-sizing:border-box;';
            }
            if (String.isNotBlank(fillColor)) {
                outerStyle += 'background-color:#' + sanitizeCssToken(fillColor) + ';';
            }
            if (String.isNotBlank(bdrColor)) {
                String bw = String.isNotBlank(bdrWidth) ? sanitizeCssToken(bdrWidth) : '0.75';
                outerStyle += 'border:' + bw + 'pt solid #' + sanitizeCssToken(bdrColor) + ';';
            }
            if (String.isNotBlank(boxPad)) {
                outerStyle += 'padding:' + formatTextboxPaddingCss(boxPad) + ';';
            }
            outerStyle += 'overflow:visible;';
            String openHtml = '<div class="docgen-textbox" style="' + outerStyle + '">';
            String closeHtml = '</div>';

            // Capture the inner content between OPEN and CLOSE markers so we can
            // rotation-transform it. Flying Saucer doesn't honor CSS transform
            // or writing-mode on <div> content, and SVG <foreignObject> doesn't
            // render HTML, so for rotated textboxes we transform the content
            // itself: thin "bar" spans (display:inline-block;width:Xpx;height:Ypx)
            // get their dimensions swapped + flow changed from inline to block,
            // which converts a horizontal bar series (e.g., barcode) into a
            // vertical bar stack — visually equivalent to a 90° rotation.
            Integer closeStartIdx = result.indexOf('<p>__DGTXBX_CLOSE__</p>', pCloseEnd);
            String closeMarkerLiteral = '<p>__DGTXBX_CLOSE__</p>';
            if (closeStartIdx == -1) {
                Integer closeTextIdx = result.indexOf('__DGTXBX_CLOSE__', pCloseEnd);
                if (closeTextIdx != -1) {
                    Integer pTagStart = result.lastIndexOf('<p', closeTextIdx);
                    Integer pTagEnd = result.indexOf('</p>', closeTextIdx);
                    if (pTagStart != -1 && pTagEnd != -1) {
                        closeStartIdx = pTagStart;
                        closeMarkerLiteral = result.substring(pTagStart, pTagEnd + 4);
                    }
                }
            }
            if (closeStartIdx == -1) {
                // No close marker — bail out to avoid runaway
                break;
            }

            String innerContent = result.substring(pCloseEnd + 4, closeStartIdx);
            Integer textboxWidthPx = Integer.valueOf(widthIn * 96);
            Integer textboxHeightPx = Integer.valueOf(heightIn * 96);
            // Always auto-fit any QR code inside the textbox to the textbox
            // dimensions (rotation-independent — QR is square and renderable
            // at any size). Default QR size is 250px which overflows narrow
            // textboxes.
            innerContent = autofitQrToTextbox(innerContent, textboxWidthPx, textboxHeightPx);
            // Strip leading empty paragraphs that Word authors often add as
            // vertical spacing inside textboxes — those push subsequent
            // content (like barcodes/QR codes) down out of the textbox top.
            innerContent = innerContent.replaceAll('(?i)<p[^>]*>\\s*&nbsp;\\s*</p>', '');
            if (rotateDeg != 0) {
                innerContent = rotateInlineBarContent(innerContent, rotateDeg, textboxWidthPx, textboxHeightPx);
                innerContent = innerContent.replaceAll('(?i)<p[^>]*>\\s*(<div[^>]*display\\s*:\\s*block[^>]*>)', '$1');
                innerContent = innerContent.replaceAll('(?i)</div>\\s*</p>', '</div>');
            }

            // Splice: replace OPEN marker -> open div, content -> rotated content, CLOSE -> close div
            result =
                result.substring(0, openStart) +
                openHtml +
                innerContent +
                closeHtml +
                result.substring(closeStartIdx + closeMarkerLiteral.length());
        }
        return unwrapTextboxParagraphWrappers(result);
    }

    private static String formatTextboxPaddingCss(String padCsv) {
        List<String> parts = padCsv.split(',');
        List<String> ptParts = new List<String>();
        for (String p : parts) {
            ptParts.add(sanitizeCssToken(p.trim()) + 'pt');
        }
        return String.join(ptParts, ' ');
    }

    private static String unwrapTextboxParagraphWrappers(String html) {
        if (String.isBlank(html) || !html.contains('__DGTXBX_PARA')) {
            return html;
        }
        String result = html;
        Integer guard = 0;
        while (result.contains('__DGTXBX_PARASTART') && guard < 50) {
            guard++;
            Integer markerIdx = result.indexOf('__DGTXBX_PARASTART');
            Integer pStart = result.lastIndexOf('<p', markerIdx);
            Integer pEnd = result.indexOf('</p>', markerIdx);
            if (pStart == -1 || pEnd == -1) {
                break;
            }
            String meta = result.substring(markerIdx + 18, pEnd).substringBefore('__');
            Decimal minHeightIn = 0;
            for (String part : meta.split('\\|')) {
                if (part.startsWith('h=')) {
                    try {
                        minHeightIn = Decimal.valueOf(part.substring(2));
                    } catch (Exception e) {
                    }
                }
            }
            String wrapperStyle = 'position:relative;';
            if (minHeightIn > 0) {
                wrapperStyle += 'min-height:' + minHeightIn + 'in;';
            }
            result =
                result.substring(0, pStart) +
                '<div class="docgen-txbx-anchor" style="' +
                wrapperStyle +
                '">' +
                result.substring(pEnd + 4);
        }

        guard = 0;
        while (result.contains('__DGTXBX_PARAEND__') && guard < 50) {
            guard++;
            Integer markerIdx = result.indexOf('__DGTXBX_PARAEND__');
            Integer pStart = result.lastIndexOf('<p', markerIdx);
            Integer pEnd = result.indexOf('</p>', markerIdx);
            if (pStart == -1 || pEnd == -1) {
                break;
            }
            result = result.substring(0, pStart) + '</div>' + result.substring(pEnd + 4);
        }
        return result;
    }

    /**
     * Overload for when no images are present.
     * @param documentXml The processed word/document.xml content (post-merge)
     * @return HTML string ready for Blob.toPdf()
     */
    public static String convertToHtml(String documentXml) {
        return convertToHtml(documentXml, new Map<String, String>(), null);
    }

    /**
     * Converts DOCX XML to an HTML fragment (no html/head/body wrapper).
     * Used for rendering header/footer content separately.
     */
    public static String convertToHtmlFragment(String xml, Map<String, String> images) {
        if (String.isBlank(xml)) {
            return '';
        }
        if (images == null) {
            images = new Map<String, String>();
        }
        String bodyContent = extractBodyContent(xml);
        if (String.isBlank(bodyContent)) {
            bodyContent = xml;
        }
        return processBodyContent(bodyContent, images);
    }

    /**
     * Converts DOCX XML to HTML with header/footer positioned via CSS running elements.
     * Flying Saucer (Blob.toPdf engine) supports position:running() and @page margin boxes.
     */
    public static String convertToHtmlWithHeaderFooter(
        String documentXml,
        Map<String, String> images,
        String headerHtml,
        String footerHtml
    ) {
        if (String.isBlank(documentXml)) {
            return HTML_PREFIX + HTML_SUFFIX;
        }
        if (images == null) {
            images = new Map<String, String>();
        }

        String bodyContent = extractBodyContent(documentXml);
        String html = processBodyContent(bodyContent, images);

        // Build CSS with fixed-position header/footer for Flying Saucer
        String css =
            '@page { size: letter; margin: 1in; margin-top: ' +
            (String.isNotBlank(headerHtml) ? '1.75in' : '1in') +
            '; margin-bottom: ' +
            (String.isNotBlank(footerHtml) ? '1.75in' : '1in') +
            '; }';
        css += 'body { font-family: Arial, "Arial Unicode MS", sans-serif; font-size: 11pt; line-height: 1.15; color: #000; }';
        css += 'h1 { font-size: 20pt; font-weight: bold; margin: 0 0 6pt 0; }';
        css += 'h2 { font-size: 16pt; font-weight: bold; margin: 0 0 4pt 0; }';
        css += 'h3 { font-size: 14pt; font-weight: bold; margin: 0 0 4pt 0; }';
        css += 'h4 { font-size: 12pt; font-weight: bold; margin: 0 0 4pt 0; }';
        css += 'h5 { font-size: 11pt; font-weight: bold; margin: 0 0 4pt 0; }';
        css += 'h6 { font-size: 10pt; font-weight: bold; margin: 0 0 4pt 0; }';
        css += 'h1, h2, h3, h4, h5, h6 { page-break-after: avoid; }';
        css += 'table { border-collapse: collapse; width: 100%; page-break-inside: auto; }';
        css += 'tr { page-break-inside: avoid; page-break-after: auto; }';
        // #245 — see the static prefix: break unbreakable tokens rather than
        // letting them overflow the cell under table-layout: fixed.
        css += 'td, th { padding: 4pt; vertical-align: top; word-wrap: break-word; overflow-wrap: break-word; }';
        css += 'p { margin: 0 0 8pt 0; orphans: 2; widows: 2; page-break-inside: avoid; }';
        css += // v1.97 — no global max-width on images. Inline width/height (emitted from
            // wp:extent or rich-text size tokens) is the authoritative size. Image-field
            // emits that need a content-fit cap set max-width inline instead.
            '';
        css += 'ul, ol { margin: 0 0 8pt 0; padding-left: 36pt; }';
        css += 'li { margin: 0 0 2pt 0; page-break-inside: avoid; }';
        css += 'hr { border: none; border-top: 1px solid #000; margin: 6pt 0; }';
        css += 'sub { vertical-align: sub; font-size: 0.8em; }';
        css += 'sup { vertical-align: super; font-size: 0.8em; }';
        css += '.docgen-header { border-bottom: 1px solid #ccc; padding-bottom: 6pt; margin-bottom: 12pt; font-size: 9pt; }';
        css += '.docgen-footer { border-top: 1px solid #ccc; padding-top: 6pt; margin-top: 12pt; font-size: 9pt; }';
        css += '.docgen-header table, .docgen-footer table { border-collapse: collapse; width: 100%; }';
        css += '.docgen-header td, .docgen-footer td { padding: 2pt; vertical-align: middle; }';

        String result = '<html><head><meta charset="utf-8"/><style>' + css + '</style></head><body>';

        if (String.isNotBlank(headerHtml)) {
            result += '<div class="docgen-header">' + headerHtml + '</div>';
        }

        result += html;

        if (String.isNotBlank(footerHtml)) {
            result += '<div class="docgen-footer">' + footerHtml + '</div>';
        }

        result += HTML_SUFFIX;
        return wrapNonLatinGlyphsInBody(result);
    }

    // Wraps body content's non-Latin glyphs without touching <head>/<style>.
    private static String wrapNonLatinGlyphsInBody(String html) {
        if (String.isBlank(html))
            return html;
        Integer bodyStart = html.indexOf('<body>');
        Integer bodyEnd = html.lastIndexOf('</body>');
        if (bodyStart == -1 || bodyEnd == -1 || bodyEnd <= bodyStart)
            return html;
        Integer contentStart = bodyStart + '<body>'.length();
        String prefix = html.substring(0, contentStart);
        String body = html.substring(contentStart, bodyEnd);
        String suffix = html.substring(bodyEnd);
        return prefix + wrapNonLatinGlyphs(body) + suffix;
    }

    @TestVisible
    private static String wrapNonLatinGlyphs(String s) {
        if (String.isBlank(s))
            return s;
        s = decodeHighCodepointEntities(s);
        s = normalizeLatinCombiningMarks(s);
        Integer len = s.length();
        Boolean needsWrap = false;
        for (Integer i = 0; i < len; i++) {
            if (codepointNeedsUnicodeFont(s.charAt(i))) {
                needsWrap = true;
                break;
            }
        }
        if (!needsWrap)
            return s;

        // #762 — markup and plain text are copied in ranges and joined once. Appending one
        // character at a time recopied the whole output on every step, so one non-Latin
        // letter in a 450 KB Word document cost more CPU than a synchronous request has.
        // Same change as DocGenService.wrapNonLatinGlyphs (#760).
        List<String> parts = new List<String>();
        Integer plainStart = 0; // start of the text not yet copied, when no run is open
        Integer i = 0;
        Integer runStart = -1;
        List<PdfGlyphStyle> styleStack = new List<PdfGlyphStyle>{ new PdfGlyphStyle('11pt', false) };
        while (i < len) {
            Integer cp = s.charAt(i);
            if (cp == 60) {
                // '<' — entering markup; close any open run first
                if (runStart >= 0) {
                    parts.add(unicodeFontRun(s.substring(runStart, i)));
                    runStart = -1;
                    plainStart = i;
                }
                Integer tagEnd = s.indexOf('>', i);
                if (tagEnd < 0) {
                    i++;
                    continue;
                }
                updatePdfGlyphStyleStack(styleStack, s.substring(i, tagEnd + 1));
                i = tagEnd + 1;
                continue;
            }
            if (codepointNeedsPdfGlyphImage(cp)) {
                if (runStart >= 0) {
                    parts.add(unicodeFontRun(s.substring(runStart, i)));
                    runStart = -1;
                } else {
                    parts.add(s.substring(plainStart, i));
                }
                parts.add(pdfGlyphImageHtml(cp, styleStack[styleStack.size() - 1]));
                plainStart = i + 1;
            } else if (codepointNeedsUnicodeFont(cp) || nextCodepointIsCombiningMark(s, i, len)) {
                if (runStart < 0) {
                    parts.add(s.substring(plainStart, i));
                    runStart = i;
                }
            } else if (runStart >= 0) {
                parts.add(unicodeFontRun(s.substring(runStart, i)));
                runStart = -1;
                plainStart = i;
            }
            i++;
        }
        parts.add(runStart >= 0 ? unicodeFontRun(s.substring(runStart, len)) : s.substring(plainStart, len));
        return String.join(parts, '');
    }

    private static String unicodeFontRun(String text) {
        return '<span style="font-family:\'Arial Unicode MS\', sans-serif;">' + text + '</span>';
    }

    private static Boolean nextCodepointIsCombiningMark(String s, Integer i, Integer len) {
        return i + 1 < len && codepointIsCombiningMark(s.charAt(i + 1));
    }

    private static Boolean codepointIsCombiningMark(Integer cp) {
        return (cp >= 768 && cp <= 879) || (cp >= 6832 && cp <= 6911) || (cp >= 7616 && cp <= 7679);
    }

    private static String normalizeLatinCombiningMarks(String s) {
        if (String.isBlank(s)) {
            return s;
        }
        String commaBelow = String.fromCharArray(new List<Integer>{ 806 });
        return s.replace('S' + commaBelow, String.fromCharArray(new List<Integer>{ 536 }))
            .replace('s' + commaBelow, String.fromCharArray(new List<Integer>{ 537 }));
    }

    private static Boolean codepointNeedsPdfGlyphImage(Integer cp) {
        return cp ==
            8377 || // ₹ Indian rupee
            cp == 8381 || // ₽ Russian ruble
            cp == 8378 || // ₺ Turkish lira
            cp == 8369 || // ₱ Philippine peso
            cp == 8372 || // ₴ Ukrainian hryvnia
            cp == 8383 || // ₿ Bitcoin
            cp == 8382 || // ₾ Georgian lari
            cp == 1423 || // ֏ Armenian dram
            cp == 8380 || // ₼ Azerbaijani manat
            cp == 536 || // Ș Latin capital S with comma below
            cp == 537 || // ș Latin small s with comma below
            cp == 8376; // ₸ Kazakhstani tenge
    }

    private class PdfGlyphStyle {
        String fontSize;
        Boolean bold;

        PdfGlyphStyle(String fontSize, Boolean bold) {
            this.fontSize = String.isBlank(fontSize) ? '11pt' : fontSize;
            this.bold = bold == true;
        }
    }

    private static void updatePdfGlyphStyleStack(List<PdfGlyphStyle> styleStack, String tag) {
        String tagName = pdfGlyphTagName(tag);
        if (String.isBlank(tagName)) {
            return;
        }
        String lower = tag.toLowerCase();
        if (lower.startsWith('</')) {
            if (styleStack.size() > 1) {
                styleStack.remove(styleStack.size() - 1);
            }
            return;
        }
        if (pdfGlyphIsVoidTag(tagName, lower)) {
            return;
        }

        PdfGlyphStyle parent = styleStack[styleStack.size() - 1];
        String fontSize = parent.fontSize;
        Boolean bold = parent.bold || tagName == 'b' || tagName == 'strong';
        if (tagName == 'h1') {
            fontSize = '20pt';
            bold = true;
        } else if (tagName == 'h2') {
            fontSize = '16pt';
            bold = true;
        } else if (tagName == 'h3') {
            fontSize = '14pt';
            bold = true;
        } else if (tagName == 'h4') {
            fontSize = '12pt';
            bold = true;
        } else if (tagName == 'h5') {
            fontSize = '11pt';
            bold = true;
        } else if (tagName == 'h6') {
            fontSize = '10pt';
            bold = true;
        }

        String style = pdfGlyphStyleAttr(tag);
        String tagFontSize = normalizePdfGlyphFontSize(pdfGlyphCssValue(style, 'font-size'));
        if (String.isNotBlank(tagFontSize)) {
            fontSize = tagFontSize;
        }
        String weight = pdfGlyphCssValue(style, 'font-weight');
        if (String.isNotBlank(weight)) {
            bold = pdfGlyphFontWeightIsBold(weight);
        }
        styleStack.add(new PdfGlyphStyle(fontSize, bold));
    }

    private static String pdfGlyphTagName(String tag) {
        Matcher m = Pattern.compile('(?i)^<\\s*/?\\s*([a-z0-9]+)').matcher(tag == null ? '' : tag);
        return m.find() ? m.group(1).toLowerCase() : null;
    }

    private static Boolean pdfGlyphIsVoidTag(String tagName, String lowerTag) {
        return lowerTag.endsWith('/>') ||
            tagName == 'br' ||
            tagName == 'hr' ||
            tagName == 'img' ||
            tagName == 'input' ||
            tagName == 'meta' ||
            tagName == 'link';
    }

    private static String pdfGlyphStyleAttr(String tag) {
        Matcher m = Pattern.compile('(?is)\\sstyle\\s*=\\s*([\'"])(.*?)\\1').matcher(tag == null ? '' : tag);
        return m.find() ? m.group(2) : '';
    }

    private static String pdfGlyphCssValue(String style, String property) {
        if (String.isBlank(style)) {
            return null;
        }
        Matcher m = Pattern.compile('(?i)(^|;)\\s*' + property + '\\s*:\\s*([^;]+)').matcher(style);
        return m.find() ? m.group(2).trim() : null;
    }

    private static String normalizePdfGlyphFontSize(String fontSize) {
        if (String.isBlank(fontSize)) {
            return null;
        }
        String value = fontSize.trim().toLowerCase().replaceAll('\\s+', '');
        return Pattern.matches('^[0-9]+(\\.[0-9]+)?(pt|px)$', value) ? value : null;
    }

    private static Boolean pdfGlyphFontWeightIsBold(String weight) {
        String value = weight == null ? '' : weight.trim().toLowerCase();
        if (value == 'bold' || value == 'bolder') {
            return true;
        }
        if (value == 'normal' || value == 'lighter') {
            return false;
        }
        try {
            return Integer.valueOf(value) >= 600;
        } catch (Exception e) {
            return false;
        }
    }

    // Real lowercase letterforms run smaller than their capital — matched to the
    // actual Arial glyph proportions measured off-platform (capital ~208px tall,
    // lowercase ~168px tall, ratio ~0.8), not an arbitrary guess. Every other
    // glyph here has no case distinction (currency symbols), so this only ever
    // applies to cp 537.
    private static Decimal pdfGlyphSizeScaleFactor(Integer cp) {
        return cp == 537 ? 0.8 : 1.0;
    }

    private static String scalePdfGlyphSize(String size, Decimal factor) {
        if (factor == 1.0) {
            return size;
        }
        Matcher m = Pattern.compile('^([0-9]+(?:\\.[0-9]+)?)(pt|px)$').matcher(size);
        if (!m.matches()) {
            return size;
        }
        Decimal value = Decimal.valueOf(m.group(1)) * factor;
        return value.setScale(2) + m.group(2);
    }

    // Cached per-transaction — glyphResourcePrefix() can be called many times when a
    // document uses several non-Latin characters; the resource's namespace never
    // changes mid-transaction.
    private static String cachedGlyphResourcePrefix = null;

    /**
     * Namespaced static resource URLs need the package namespace prefixed
     * (`portwoodglobal__DocGenPdfGlyphs`) when this code is running inside an
     * installed managed package — a bare `/resource/DocGenPdfGlyphs/...` only
     * resolves in an unnamespaced/unpackaged org. Queries the StaticResource
     * record's own NamespacePrefix directly rather than relying on any Apex
     * reflection trick (class.getName() namespace behavior is not something this
     * codebase had verified), so this is correct regardless of calling context.
     * Found via a real package-install smoke test: every non-Latin glyph fallback
     * (Ș/ș, Armenian ֏, the currency symbols) rendered as a broken-image icon baked
     * into the PDF in a real subscriber-shaped org, despite passing in every
     * source-deployed, unnamespaced scratch org this was tested in all release.
     */
    private static String glyphResourcePrefix() {
        if (cachedGlyphResourcePrefix != null) {
            return cachedGlyphResourcePrefix;
        }
        cachedGlyphResourcePrefix = '';
        for (StaticResource sr : [
            SELECT NamespacePrefix
            FROM StaticResource
            WHERE Name = 'DocGenPdfGlyphs'
            WITH SYSTEM_MODE
            LIMIT 1
        ]) {
            if (String.isNotBlank(sr.NamespacePrefix)) {
                cachedGlyphResourcePrefix = sr.NamespacePrefix + '__';
            }
        }
        return cachedGlyphResourcePrefix;
    }

    private static String pdfGlyphImageHtml(Integer cp, PdfGlyphStyle glyphStyle) {
        String hex = pdfGlyphResourceSuffix(cp);
        String ch = String.fromCharArray(new List<Integer>{ cp }).escapeHtml4();
        String size = glyphStyle == null || String.isBlank(glyphStyle.fontSize) ? '11pt' : glyphStyle.fontSize;
        size = scalePdfGlyphSize(size, pdfGlyphSizeScaleFactor(cp));
        // Flying Saucer caches one rasterized bitmap per image URL, sized by
        // whichever occurrence of that URL it resolves LAST during layout —
        // then reuses that same cached size for every OTHER occurrence of the
        // same URL in the document, regardless of what size each one actually
        // requests. A template using the same glyph at two different sizes
        // (e.g. body text and a heading) ends up with one of them badly
        // mis-sized. Confirmed by direct testing: a single occurrence at any
        // size renders correctly; two occurrences of the same URL at
        // different sizes always leaves one broken, and which one breaks
        // flips with processing order. The query string below is inert for
        // Salesforce's static resource server (same file either way) but
        // gives Flying Saucer a distinct cache key per size, so same-size
        // reuse still shares a cache entry while different sizes don't
        // collide.
        String sizedSrc =
            '/resource/' +
            glyphResourcePrefix() +
            'DocGenPdfGlyphs/u' +
            hex +
            '.png?sz=' +
            EncodingUtil.urlEncode(size, 'UTF-8');
        String imgStyle = 'height:' + size + ';width:' + size + ';vertical-align:-0.20em;display:inline-block;';
        String img = '<img src="' + sizedSrc + '" alt="' + ch + '" style="' + imgStyle + '"/>';
        if (glyphStyle == null || glyphStyle.bold != true) {
            return img;
        }
        return '<span style="display:inline-block;vertical-align:-0.20em;width:' +
            size +
            ';height:' +
            size +
            ';white-space:nowrap;">' +
            img +
            '<img src="' +
            sizedSrc +
            '" alt="" style="' +
            imgStyle +
            'margin-left:-' +
            size +
            ';position:relative;left:0.03em;"/>' +
            '</span>';
    }

    private static String pdfGlyphResourceSuffix(Integer cp) {
        if (cp == 8377)
            return '20b9';
        if (cp == 8381)
            return '20bd';
        if (cp == 8378)
            return '20ba';
        if (cp == 8369)
            return '20b1';
        if (cp == 8372)
            return '20b4';
        if (cp == 8383)
            return '20bf';
        if (cp == 8382)
            return '20be';
        if (cp == 1423)
            return '058f';
        if (cp == 8380)
            return '20bc';
        if (cp == 536)
            return '0218';
        if (cp == 537)
            return '0219';
        return '20b8';
    }

    private static Boolean codepointNeedsUnicodeFont(Integer cp) {
        if (
            cp == 269 ||
            cp == 321 ||
            cp == 322 ||
            cp == 346 ||
            cp == 347 ||
            cp == 350 ||
            cp == 351 ||
            cp == 536 ||
            cp == 537
        )
            return true; // Selected Latin Extended letters blank in the PDF base fonts
        if (cp <= 591)
            return false;
        if (cp == 8211 || cp == 8212)
            return false;
        if (cp == 8216 || cp == 8217)
            return false;
        if (cp == 8220 || cp == 8221)
            return false;
        if (cp == 8226 || cp == 8230)
            return false;
        if (cp == 8224 || cp == 8225)
            return false;
        if (cp == 8482)
            return false;
        if (cp == 8364)
            return false;
        return true;
    }

    // String.escapeHtml4() converts Greek / math / dingbat Unicode chars back into
    // named HTML entities. Flying Saucer renders them, but our font-wrap scan needs
    // literal codepoints to detect chars Helvetica lacks. Decode the entities for
    // glyphs that need the Arial Unicode MS span before wrap-time.
    private static Map<String, Integer> highCodepointEntityMap;
    private static Map<String, Integer> getHighCodepointEntityMap() {
        if (highCodepointEntityMap != null)
            return highCodepointEntityMap;
        highCodepointEntityMap = new Map<String, Integer>{
            'Sacute' => 346,
            'sacute' => 347,
            'Scedil' => 350,
            'scedil' => 351,
            'Scomma' => 536,
            'scomma' => 537,
            // Greek lowercase
            'alpha' => 945,
            'beta' => 946,
            'gamma' => 947,
            'delta' => 948,
            'epsilon' => 949,
            'zeta' => 950,
            'eta' => 951,
            'theta' => 952,
            'iota' => 953,
            'kappa' => 954,
            'lambda' => 955,
            'mu' => 956,
            'nu' => 957,
            'xi' => 958,
            'omicron' => 959,
            'pi' => 960,
            'rho' => 961,
            'sigmaf' => 962,
            'sigma' => 963,
            'tau' => 964,
            'upsilon' => 965,
            'phi' => 966,
            'chi' => 967,
            'psi' => 968,
            'omega' => 969,
            'thetasym' => 977,
            'upsih' => 978,
            'piv' => 982,
            // Greek uppercase
            'Alpha' => 913,
            'Beta' => 914,
            'Gamma' => 915,
            'Delta' => 916,
            'Epsilon' => 917,
            'Zeta' => 918,
            'Eta' => 919,
            'Theta' => 920,
            'Iota' => 921,
            'Kappa' => 922,
            'Lambda' => 923,
            'Mu' => 924,
            'Nu' => 925,
            'Xi' => 926,
            'Omicron' => 927,
            'Pi' => 928,
            'Rho' => 929,
            'Sigma' => 931,
            'Tau' => 932,
            'Upsilon' => 933,
            'Phi' => 934,
            'Chi' => 935,
            'Psi' => 936,
            'Omega' => 937,
            // Math operators
            'forall' => 8704,
            'part' => 8706,
            'exist' => 8707,
            'empty' => 8709,
            'nabla' => 8711,
            'isin' => 8712,
            'notin' => 8713,
            'ni' => 8715,
            'prod' => 8719,
            'sum' => 8721,
            'minus' => 8722,
            'lowast' => 8727,
            'radic' => 8730,
            'prop' => 8733,
            'infin' => 8734,
            'ang' => 8736,
            'and' => 8743,
            'or' => 8744,
            'cap' => 8745,
            'cup' => 8746,
            'int' => 8747,
            'there4' => 8756,
            'sim' => 8764,
            'cong' => 8773,
            'asymp' => 8776,
            'ne' => 8800,
            'equiv' => 8801,
            'le' => 8804,
            'ge' => 8805,
            'sub' => 8834,
            'sup' => 8835,
            'nsub' => 8836,
            'sube' => 8838,
            'supe' => 8839,
            'oplus' => 8853,
            'otimes' => 8855,
            'perp' => 8869,
            'sdot' => 8901,
            // Misc symbols
            'lceil' => 8968,
            'rceil' => 8969,
            'lfloor' => 8970,
            'rfloor' => 8971,
            'lang' => 9001,
            'rang' => 9002,
            'loz' => 9674,
            'spades' => 9824,
            'clubs' => 9827,
            'hearts' => 9829,
            'diams' => 9830,
            'larr' => 8592,
            'uarr' => 8593,
            'rarr' => 8594,
            'darr' => 8595,
            'harr' => 8596,
            'crarr' => 8629,
            'lArr' => 8656,
            'uArr' => 8657,
            'rArr' => 8658,
            'dArr' => 8659,
            'hArr' => 8660
        };
        return highCodepointEntityMap;
    }

    private static String decodeHighCodepointEntities(String s) {
        if (String.isBlank(s) || s.indexOf('&') == -1)
            return s;
        Map<String, Integer> entityMap = getHighCodepointEntityMap();
        for (String name : entityMap.keySet()) {
            String token = '&' + name + ';';
            if (s.contains(token)) {
                s = s.replace(token, String.fromCharArray(new List<Integer>{ entityMap.get(name) }));
            }
        }
        // #762 — this runs over the whole converted Word body, so it scans with indexOf
        // rather than a regex: Apex stops a regex that reads about a megabyte of input with
        // an uncatchable "Regex too complicated", and any `&amp;` in a large document got
        // here. Matches exactly what `&#(x[0-9a-fA-F]+|[0-9]+);` matched. Same change as
        // DocGenService.decodeHighCodepointEntities (#760).
        Integer at = s.indexOf('&#');
        if (at == -1) {
            return s;
        }
        Integer len = s.length();
        List<String> parts = new List<String>();
        Integer last = 0;
        while (at != -1) {
            Integer digitsStart = at + 2;
            Boolean hex = digitsStart < len && s.charAt(digitsStart) == 120; // 'x'
            Integer firstDigit = hex ? digitsStart + 1 : digitsStart;
            Integer j = firstDigit;
            while (j < len && (hex ? isHexDigit(s.charAt(j)) : isDecimalDigit(s.charAt(j)))) {
                j++;
            }
            if (j > firstDigit && j < len && s.charAt(j) == 59) {
                // ';'
                Integer cp = parseHtmlEntityCodepoint(s.substring(digitsStart, j));
                if (cp != null && codepointNeedsUnicodeFont(cp)) {
                    parts.add(s.substring(last, at));
                    parts.add(String.fromCharArray(new List<Integer>{ cp }));
                    last = j + 1;
                }
                at = s.indexOf('&#', j + 1);
            } else {
                at = s.indexOf('&#', at + 1);
            }
        }
        if (last == 0) {
            return s;
        }
        parts.add(s.substring(last));
        return String.join(parts, '');
    }

    private static Boolean isDecimalDigit(Integer c) {
        return c >= 48 && c <= 57;
    }

    private static Boolean isHexDigit(Integer c) {
        return isDecimalDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
    }

    private static Integer parseHtmlEntityCodepoint(String raw) {
        if (String.isBlank(raw)) {
            return null;
        }
        Boolean hex = raw.startsWithIgnoreCase('x');
        String digits = hex ? raw.substring(1) : raw;
        if (String.isBlank(digits)) {
            return null;
        }
        Integer value = 0;
        for (Integer i = 0; i < digits.length(); i++) {
            Integer c = digits.charAt(i);
            Integer n;
            if (c >= 48 && c <= 57) {
                n = c - 48;
            } else if (hex && c >= 65 && c <= 70) {
                n = c - 55;
            } else if (hex && c >= 97 && c <= 102) {
                n = c - 87;
            } else {
                return null;
            }
            value = value * (hex ? 16 : 10) + n;
        }
        return value;
    }

    /**
     * Extracts content from <w:hdr>, <w:body>, and <w:ftr> tags.
     */
    private static String extractBodyContent(String xml) {
        String combinedContent = '';

        // 1. Extract all headers
        Integer cursor = 0;
        while ((cursor = xml.indexOf('<w:hdr', cursor)) != -1) {
            Integer tagEnd = xml.indexOf('>', cursor);
            if (tagEnd == -1) {
                break;
            }
            Integer hdrEnd = findClosingTag(xml, cursor, 'w:hdr');
            if (hdrEnd != -1) {
                combinedContent += xml.substring(tagEnd + 1, hdrEnd);
                cursor = hdrEnd;
            } else {
                cursor = tagEnd + 1;
            }
        }

        // 2. Extract main body
        Integer bodyStart = xml.indexOf('<w:body');
        if (bodyStart != -1) {
            Integer bodyContentStart = xml.indexOf('>', bodyStart) + 1;
            Integer bodyEnd = xml.lastIndexOf('</w:body>');
            if (bodyEnd != -1) {
                String content = xml.substring(bodyContentStart, bodyEnd);
                // Handle <w:sectPr> elements in the body:
                // - Mid-body sectPr = section break → replace with page break marker
                // - Final sectPr = document-level settings → strip entirely
                // sectPr can appear inside <w:pPr> (paragraph properties) or standalone.
                // When inside <w:pPr>, just remove it — the containing paragraph handles spacing.
                // When standalone or the only content in a paragraph, replace with a page break.
                Integer sectCursor = 0;
                String processedContent = '';
                while (sectCursor < content.length()) {
                    Integer sectStart = content.indexOf('<w:sectPr', sectCursor);
                    if (sectStart == -1) {
                        processedContent += content.substring(sectCursor);
                        break;
                    }
                    Integer sectEnd = content.indexOf('</w:sectPr>', sectStart);
                    if (sectEnd == -1) {
                        sectEnd = content.indexOf('/>', sectStart);
                        if (sectEnd != -1) {
                            sectEnd += 2;
                        } else {
                            processedContent += content.substring(sectCursor);
                            break;
                        }
                    } else {
                        sectEnd += 11;
                    }
                    processedContent += content.substring(sectCursor, sectStart);
                    Boolean isLast = content.indexOf('<w:sectPr', sectEnd) == -1;
                    if (!isLast) {
                        // Mid-body section break — insert a page break run into the current context.
                        // If inside a <w:pPr>, just add a page break run after the paragraph closes.
                        // The sectPr is removed; the containing paragraph gets a page-break-after.
                        processedContent += '<w:docgen-section-break/>';
                    }
                    sectCursor = sectEnd;
                }
                content = processedContent;
                combinedContent += content;
            } else {
                combinedContent += xml.substring(bodyContentStart);
            }
        } else if (!xml.contains('<w:hdr') && !xml.contains('<w:ftr')) {
            // Fallback for raw content
            combinedContent = xml;
        }

        // 3. Extract all footers
        cursor = 0;
        while ((cursor = xml.indexOf('<w:ftr', cursor)) != -1) {
            Integer tagEnd = xml.indexOf('>', cursor);
            if (tagEnd == -1) {
                break;
            }
            Integer ftrEnd = findClosingTag(xml, cursor, 'w:ftr');
            if (ftrEnd != -1) {
                combinedContent += xml.substring(tagEnd + 1, ftrEnd);
                cursor = ftrEnd;
            } else {
                cursor = tagEnd + 1;
            }
        }

        return combinedContent;
    }

    /**
     * Processes body-level DOCX XML elements into HTML.
     * Handles consecutive list paragraphs by wrapping them in <ul>/<ol>.
     */
    private static String processBodyContent(String xml, Map<String, String> images) {
        // Pre-pass: unwrap textbox structures (<mc:AlternateContent>, <wps:wsp>,
        // <v:textbox>) so their inner <w:txbxContent> paragraphs flow as regular
        // siblings. Without this, the textbox content is silently dropped because
        // the element walker below only recognizes <w:p>/<w:tbl> at the top level.
        xml = unwrapTextboxes(xml);

        // First pass: collect all paragraphs and tables in order
        List<String> elements = new List<String>();
        List<String> elementTypes = new List<String>(); // 'p' or 'tbl'
        Integer cursor = 0;

        while (cursor < xml.length()) {
            Integer nextTag = xml.indexOf('<', cursor);
            if (nextTag == -1) {
                break;
            }
            cursor = nextTag;

            if (xml.substring(cursor).startsWith('<w:tbl')) {
                Integer tblEnd = findClosingTag(xml, cursor, 'w:tbl');
                if (tblEnd != -1) {
                    elements.add(xml.substring(cursor, tblEnd));
                    elementTypes.add('tbl');
                    cursor = tblEnd;
                } else {
                    cursor++;
                }
            } else if (
                xml.substring(cursor).startsWith('<w:p ') ||
                xml.substring(cursor).startsWith('<w:p>') ||
                xml.substring(cursor).startsWith('<w:p/>')
            ) {
                Integer pEnd = findClosingTag(xml, cursor, 'w:p');
                if (pEnd != -1) {
                    elements.add(xml.substring(cursor, pEnd));
                    elementTypes.add('p');
                    cursor = pEnd;
                } else {
                    cursor++;
                }
            } else {
                Integer tagEnd = xml.indexOf('>', cursor);
                if (tagEnd != -1) {
                    cursor = tagEnd + 1;
                } else {
                    break;
                }
            }
        }

        // Second pass: render elements, grouping consecutive list or shaded/bordered paragraphs
        String result = '';
        Integer i = 0;
        while (i < elements.size()) {
            if (elementTypes[i] == 'tbl') {
                result += processTable(elements[i], images);
                i++;
            } else {
                // Check if this paragraph is a list item
                ListInfo li = getListInfo(elements[i]);
                if (li.isList) {
                    // Collect consecutive list paragraphs
                    List<String> listItems = new List<String>();
                    Boolean isNumbered = li.isNumbered;
                    listItems.add(elements[i]);
                    Integer j = i + 1;
                    while (j < elements.size() && elementTypes[j] == 'p') {
                        ListInfo nextLi = getListInfo(elements[j]);
                        if (!nextLi.isList) {
                            break;
                        }
                        listItems.add(elements[j]);
                        j++;
                    }
                    result += renderList(listItems, isNumbered, images);
                    i = j;
                } else {
                    String firstEffectivePPr = resolveEffectiveParagraphPPr(extractElement(elements[i], 'w:pPr'));
                    String boxKey = isBoxGroupCandidate(elements[i], firstEffectivePPr)
                        ? computeBoxGroupKey(firstEffectivePPr)
                        : null;
                    if (boxKey != null) {
                        List<String> boxParagraphs = new List<String>{ elements[i] };
                        List<String> boxPPrs = new List<String>{ firstEffectivePPr };
                        Integer j = i + 1;
                        while (j < elements.size() && elementTypes[j] == 'p') {
                            if (getListInfo(elements[j]).isList) {
                                break;
                            }
                            String nextPPr = resolveEffectiveParagraphPPr(extractElement(elements[j], 'w:pPr'));
                            if (!isBoxGroupCandidate(elements[j], nextPPr) || computeBoxGroupKey(nextPPr) != boxKey) {
                                break;
                            }
                            boxParagraphs.add(elements[j]);
                            boxPPrs.add(nextPPr);
                            j++;
                        }
                        if (boxParagraphs.size() >= 2) {
                            result += renderParagraphBoxGroup(boxParagraphs, boxPPrs, images);
                            i = j;
                            continue;
                        }
                    }
                    result += processParagraph(elements[i], images, firstEffectivePPr);
                    i++;
                }
            }
        }

        return result;
    }

    /**
     * Detects if a paragraph is a list item by checking for w:numPr or list-style pStyle.
     */
    private static ListInfo getListInfo(String pXml) {
        ListInfo li = new ListInfo();
        li.isList = false;
        li.isNumbered = false;

        String pPr = extractElement(pXml, 'w:pPr');
        if (String.isBlank(pPr)) {
            return li;
        }

        // Check for explicit numbering properties
        if (pPr.contains('<w:numPr')) {
            li.isList = true;
            // numId 0 means "no list" in OOXML
            String numId = extractAttr(pPr, 'w:numId', 'w:val');
            if (numId == '0') {
                li.isList = false;
                return li;
            }
            // Determine list type from numbering.xml definitions
            String ilvl = extractAttr(pPr, 'w:ilvl', 'w:val');
            if (ilvl == null) {
                ilvl = '0';
            }
            li.isNumbered = isNumberedList(numId, ilvl);
            return li;
        }

        // Check for list paragraph style
        String pStyleVal = extractAttr(pPr, 'w:pStyle', 'w:val');
        if (pStyleVal != null && LIST_STYLE_IDS.contains(pStyleVal)) {
            li.isList = true;
            li.isNumbered = pStyleVal.containsIgnoreCase('Number');
        }

        return li;
    }

    /**
     * Renders a group of consecutive list paragraphs as <ul> or <ol>.
     */
    private static String renderList(List<String> listItems, Boolean isNumbered, Map<String, String> images) {
        String tag = isNumbered ? 'ol' : 'ul';
        String result = '<' + tag + '>';
        for (String pXml : listItems) {
            String content = processRuns(pXml, images);
            if (String.isBlank(content)) {
                content = '&nbsp;';
            }

            // Extract paragraph-level styles for the <li>
            String pPr = resolveEffectiveParagraphPPr(extractElement(pXml, 'w:pPr'));
            String style = '';
            if (String.isNotBlank(pPr)) {
                style = applyBorderSpacePadding(parseParagraphStyle(pPr), pPr);
            }

            result += '<li' + (String.isNotBlank(style) ? ' style="' + style + '"' : '') + '>' + content + '</li>';
        }
        result += '</' + tag + '>';
        return result;
    }

    /**
     * Processes a <w:p> element into an HTML paragraph, heading, or horizontal rule.
     */
    private static String extractStyleBlockById(String styleId) {
        if (String.isBlank(stylesXml) || String.isBlank(styleId)) {
            return null;
        }
        String searchKey = 'w:styleId="' + styleId + '"';
        Integer idx = stylesXml.indexOf(searchKey);
        if (idx == -1) {
            idx = stylesXml.indexOf('w:styleId=\'' + styleId + '\'');
        }
        if (idx == -1) {
            return null;
        }
        Integer startIdx = stylesXml.lastIndexOf('<w:style', idx);
        Integer endIdx = stylesXml.indexOf('</w:style>', idx);
        if (startIdx == -1 || endIdx == -1) {
            return null;
        }
        return stylesXml.substring(startIdx, endIdx + 10);
    }

    /**
     * Collects styleIds from most-specific (styleId) up through w:basedOn parents,
     * stopping cleanly on cycles or missing definitions.
     */
    private static List<String> getStyleInheritanceChain(String styleId) {
        List<String> chain = new List<String>();
        Set<String> visited = new Set<String>();
        String current = styleId;
        while (String.isNotBlank(current) && !visited.contains(current) && chain.size() < 20) {
            visited.add(current);
            chain.add(current);
            String block = extractStyleBlockById(current);
            if (String.isBlank(block)) {
                break;
            }
            current = extractAttr(block, 'w:basedOn', 'w:val');
        }
        return chain;
    }

    /**
     * Resolves paragraph text attributes (color, fontFamily) across the style's
     * w:basedOn chain so derived styles inherit parent run defaults while child
     * styles win.
     */
    private static Map<String, String> resolveStyleTextAttributesWithInheritance(String styleName) {
        Map<String, String> merged = new Map<String, String>();
        List<String> chain = getStyleInheritanceChain(styleName);
        for (Integer i = chain.size() - 1; i >= 0; i--) {
            Map<String, String> attrs = resolveStyleTextAttributes(chain[i]);
            if (attrs != null && !attrs.isEmpty()) {
                merged.putAll(attrs);
            }
        }
        return merged;
    }

    /**
     * Builds an effective <w:pPr> block by merging inherited properties from
     * styles.xml (including w:basedOn) with inline paragraph properties, where
     * inline properties override style properties.
     */
    private static String resolveEffectiveParagraphPPr(String inlinePPr) {
        if (String.isBlank(inlinePPr)) {
            return inlinePPr;
        }
        String pStyleVal = extractAttr(inlinePPr, 'w:pStyle', 'w:val');
        if (String.isBlank(pStyleVal) || String.isBlank(stylesXml)) {
            return inlinePPr;
        }

        // Order: most-specific first (inline, target style, basedOn ancestors)
        List<String> pPrChain = new List<String>{ inlinePPr };
        for (String styleId : getStyleInheritanceChain(pStyleVal)) {
            String block = extractStyleBlockById(styleId);
            if (String.isNotBlank(block)) {
                String stylePPr = extractElement(block, 'w:pPr');
                if (String.isNotBlank(stylePPr)) {
                    pPrChain.add(stylePPr);
                }
            }
        }
        if (pPrChain.size() == 1) {
            return inlinePPr;
        }
        return mergeParagraphPPrChain(pPrChain, inlinePPr);
    }

    /**
     * Merges a precedence-ordered list of <w:pPr> fragments (most-specific first)
     * into a single synthetic <w:pPr> element.
     */
    private static String mergeParagraphPPrChain(List<String> pPrChain, String inlinePPr) {
        String innerXml = '';

        String pStyleTag = extractElement(inlinePPr, 'w:pStyle');
        if (String.isNotBlank(pStyleTag)) {
            innerXml += pStyleTag;
        }

        for (
            String singleTag : new List<String>{
                'w:bidi',
                'w:jc',
                'w:shd',
                'w:keepNext',
                'w:keepLines',
                'w:pageBreakBefore',
                'w:numPr'
            }
        ) {
            String found = findFirstElementInChain(pPrChain, singleTag);
            if (String.isNotBlank(found)) {
                innerXml += found;
            }
        }

        String mergedSpacing = mergeElementAttributesInChain(
            pPrChain,
            'w:spacing',
            new List<List<String>>{
                new List<String>{ 'w:before' },
                new List<String>{ 'w:after' },
                new List<String>{ 'w:line' },
                new List<String>{ 'w:lineRule' }
            }
        );
        if (String.isNotBlank(mergedSpacing)) {
            innerXml += mergedSpacing;
        }

        String mergedInd = mergeElementAttributesInChain(
            pPrChain,
            'w:ind',
            new List<List<String>>{
                new List<String>{ 'w:left', 'w:start' },
                new List<String>{ 'w:right', 'w:end' },
                new List<String>{ 'w:firstLine' },
                new List<String>{ 'w:hanging' }
            }
        );
        if (String.isNotBlank(mergedInd)) {
            innerXml += mergedInd;
        }

        String mergedBdr = mergePBdrInChain(pPrChain);
        if (String.isNotBlank(mergedBdr)) {
            innerXml += mergedBdr;
        }

        return '<w:pPr>' + innerXml + '</w:pPr>';
    }

    private static String findFirstElementInChain(List<String> chain, String tagName) {
        for (String item : chain) {
            String elem = extractElement(item, tagName);
            if (String.isNotBlank(elem)) {
                return elem;
            }
        }
        return null;
    }

    private static String mergeElementAttributesInChain(
        List<String> chain,
        String tagName,
        List<List<String>> attrGroups
    ) {
        String attrsOut = '';
        for (List<String> attrGroup : attrGroups) {
            for (String item : chain) {
                String matchedAttr = null;
                String matchedVal = null;
                for (String candidateAttr : attrGroup) {
                    String val = extractAttr(item, tagName, candidateAttr);
                    if (val != null) {
                        matchedAttr = candidateAttr;
                        matchedVal = val;
                        break;
                    }
                }
                if (matchedAttr != null) {
                    attrsOut += ' ' + matchedAttr + '="' + matchedVal.escapeHtml4() + '"';
                    break;
                }
            }
        }
        if (String.isBlank(attrsOut)) {
            return null;
        }
        return '<' + tagName + attrsOut + '/>';
    }

    private static String mergePBdrInChain(List<String> chain) {
        String sidesOut = '';
        for (String side : new List<String>{ 'w:top', 'w:bottom', 'w:left', 'w:right' }) {
            for (String item : chain) {
                if (!item.contains('<w:pBdr')) {
                    continue;
                }
                String pBdr = extractElement(item, 'w:pBdr');
                if (String.isNotBlank(pBdr)) {
                    String sideElem = extractElement(pBdr, side);
                    if (String.isNotBlank(sideElem)) {
                        sidesOut += sideElem;
                        break;
                    }
                }
            }
        }
        if (String.isBlank(sidesOut)) {
            return null;
        }
        return '<w:pBdr>' + sidesOut + '</w:pBdr>';
    }

    /**
     * Honors w:space attributes (points) on <w:pBdr> border sides when present,
     * replacing the generic 4pt fallback with per-side padding; preserves
     * padding:4pt unchanged when no w:space attributes exist.
     */
    private static String applyBorderSpacePadding(String style, String pPr) {
        if (String.isBlank(pPr) || !pPr.contains('<w:pBdr')) {
            return style;
        }
        String pBdr = extractElement(pPr, 'w:pBdr');
        if (String.isBlank(pBdr)) {
            return style;
        }

        List<String> sideTags = new List<String>{ 'w:top', 'w:bottom', 'w:left', 'w:right' };
        List<String> cssSides = new List<String>{ 'padding-top', 'padding-bottom', 'padding-left', 'padding-right' };
        Boolean hasExplicitSpace = false;
        List<String> padDecls = new List<String>();

        for (Integer idx = 0; idx < 4; idx++) {
            String sideElem = extractElement(pBdr, sideTags[idx]);
            if (String.isBlank(sideElem)) {
                continue;
            }
            String spaceVal = extractAttr(pBdr, sideTags[idx], 'w:space');
            if (String.isNotBlank(spaceVal)) {
                hasExplicitSpace = true;
                try {
                    Integer spacePt = Integer.valueOf(spaceVal.trim());
                    if (spacePt > 0) {
                        padDecls.add(cssSides[idx] + ':' + spacePt + 'pt');
                    }
                } catch (Exception e) {
                    // Ignore non-numeric w:space
                }
            } else {
                String bdrCss = parseBorderSide(pBdr, sideTags[idx]);
                if (String.isNotBlank(bdrCss)) {
                    padDecls.add(cssSides[idx] + ':4pt');
                }
            }
        }

        if (!hasExplicitSpace) {
            return style;
        }

        String updated = String.isBlank(style) ? '' : style;
        updated = updated.replace(';padding:4pt', '');
        if (updated == 'padding:4pt') {
            updated = '';
        } else if (updated.startsWith('padding:4pt;')) {
            updated = updated.substring(12);
        }

        if (!padDecls.isEmpty()) {
            String padStr = String.join(padDecls, ';');
            updated += (String.isNotBlank(updated) ? ';' : '') + padStr;
        }
        return updated;
    }

    private static Boolean isBoxGroupCandidate(String pXml, String effectivePPr) {
        if (String.isBlank(effectivePPr)) {
            return false;
        }
        String pStyleVal = extractAttr(effectivePPr, 'w:pStyle', 'w:val');
        if (pStyleVal != null && (HEADING_STYLE_MAP.containsKey(pStyleVal) || pStyleVal.equalsIgnoreCase('Title'))) {
            return false;
        }
        String fill = normalizeShadingFill(effectivePPr);
        if (fill == null) {
            Boolean hasContent =
                pXml.contains('<w:t') ||
                pXml.contains('<w:drawing') ||
                pXml.contains('<w:pict') ||
                pXml.contains('<w:sym') ||
                pXml.contains('<w:br');
            if (!hasContent && effectivePPr.contains('<w:bottom')) {
                // Empty bottom-bordered paragraph renders as <hr/>
                return false;
            }
        }
        return true;
    }

    private static String normalizeShadingFill(String pPr) {
        if (String.isBlank(pPr)) {
            return null;
        }
        String shdVal = extractAttr(pPr, 'w:shd', 'w:val');
        if (shdVal == 'nil') {
            return null;
        }
        String pFill = extractAttr(pPr, 'w:shd', 'w:fill');
        if (String.isBlank(pFill) || pFill == 'auto') {
            return null;
        }
        return sanitizeCssToken(pFill).toUpperCase();
    }

    private static String computeBoxGroupKey(String effectivePPr) {
        String fill = normalizeShadingFill(effectivePPr);
        String bdrKey = '';
        Boolean hasBorderOrSpace = false;

        if (effectivePPr.contains('<w:pBdr')) {
            String pBdr = extractElement(effectivePPr, 'w:pBdr');
            if (String.isNotBlank(pBdr)) {
                List<String> parts = new List<String>();
                for (String side : new List<String>{ 'w:top', 'w:bottom', 'w:left', 'w:right' }) {
                    String bdrCss = parseBorderSide(pBdr, side);
                    String spaceVal = extractAttr(pBdr, side, 'w:space');
                    if (String.isNotBlank(bdrCss) || (String.isNotBlank(spaceVal) && spaceVal != '0')) {
                        hasBorderOrSpace = true;
                    }
                    parts.add((bdrCss != null ? bdrCss : '') + '~' + (spaceVal != null ? spaceVal : ''));
                }
                bdrKey = String.join(parts, '|');
            }
        }

        if (fill == null && !hasBorderOrSpace) {
            return null;
        }
        return (fill != null ? fill : '') + '#' + bdrKey;
    }

    private static String extractIndSideAttr(String pPr, String primaryAttr, String fallbackAttr) {
        String val = extractAttr(pPr, 'w:ind', primaryAttr);
        if (val == null && fallbackAttr != null) {
            val = extractAttr(pPr, 'w:ind', fallbackAttr);
        }
        return val;
    }

    private static String renderParagraphBoxGroup(
        List<String> boxParagraphs,
        List<String> boxPPrs,
        Map<String, String> images
    ) {
        String firstPPr = boxPPrs[0];
        String lastPPr = boxPPrs[boxPPrs.size() - 1];

        String sharedLeft = extractIndSideAttr(firstPPr, 'w:left', 'w:start');
        String sharedRight = extractIndSideAttr(firstPPr, 'w:right', 'w:end');
        Boolean useSharedInd = (sharedLeft != null || sharedRight != null);
        if (useSharedInd) {
            for (Integer k = 1; k < boxPPrs.size(); k++) {
                if (
                    extractIndSideAttr(boxPPrs[k], 'w:left', 'w:start') != sharedLeft ||
                    extractIndSideAttr(boxPPrs[k], 'w:right', 'w:end') != sharedRight
                ) {
                    useSharedInd = false;
                    break;
                }
            }
        }

        String boxInner = '';
        String shdElem = extractElement(firstPPr, 'w:shd');
        if (String.isNotBlank(shdElem)) {
            boxInner += shdElem;
        }
        if (firstPPr.contains('<w:pBdr')) {
            String pBdrElem = extractElement(firstPPr, 'w:pBdr');
            if (String.isNotBlank(pBdrElem)) {
                boxInner += pBdrElem;
            }
        }

        String firstBefore = extractAttr(firstPPr, 'w:spacing', 'w:before');
        String lastAfter = extractAttr(lastPPr, 'w:spacing', 'w:after');
        if (firstBefore != null || lastAfter != null) {
            boxInner +=
                '<w:spacing' +
                (firstBefore != null ? ' w:before="' + firstBefore.escapeHtml4() + '"' : '') +
                (lastAfter != null ? ' w:after="' + lastAfter.escapeHtml4() + '"' : '') +
                '/>';
        }
        if (useSharedInd) {
            boxInner +=
                '<w:ind' +
                (sharedLeft != null ? ' w:left="' + sharedLeft.escapeHtml4() + '"' : '') +
                (sharedRight != null ? ' w:right="' + sharedRight.escapeHtml4() + '"' : '') +
                '/>';
        }

        String boxOnlyPPr = '<w:pPr>' + boxInner + '</w:pPr>';
        String divStyle = applyBorderSpacePadding(parseParagraphStyle(boxOnlyPPr), boxOnlyPPr);

        String childrenHtml = '';
        for (Integer k = 0; k < boxParagraphs.size(); k++) {
            String innerPPr = stripBoxPropertiesFromPPr(
                boxPPrs[k],
                k == 0,
                k == boxParagraphs.size() - 1,
                useSharedInd
            );
            childrenHtml += processParagraph(boxParagraphs[k], images, innerPPr);
        }

        return '<div' +
            (String.isNotBlank(divStyle) ? ' style="' + divStyle + '"' : '') +
            '>' +
            childrenHtml +
            '</div>';
    }

    private static String stripBoxPropertiesFromPPr(
        String pPr,
        Boolean isFirst,
        Boolean isLast,
        Boolean stripLeftRightInd
    ) {
        if (String.isBlank(pPr)) {
            return pPr;
        }
        String innerXml = '';
        for (
            String keepTag : new List<String>{
                'w:pStyle',
                'w:bidi',
                'w:jc',
                'w:keepNext',
                'w:keepLines',
                'w:pageBreakBefore'
            }
        ) {
            String elem = extractElement(pPr, keepTag);
            if (String.isNotBlank(elem)) {
                innerXml += elem;
            }
        }

        if (pPr.contains('<w:spacing')) {
            String b = isFirst ? null : extractAttr(pPr, 'w:spacing', 'w:before');
            String a = isLast ? null : extractAttr(pPr, 'w:spacing', 'w:after');
            String l = extractAttr(pPr, 'w:spacing', 'w:line');
            String lr = extractAttr(pPr, 'w:spacing', 'w:lineRule');
            if (b != null || a != null || l != null || lr != null) {
                innerXml +=
                    '<w:spacing' +
                    (b != null ? ' w:before="' + b.escapeHtml4() + '"' : '') +
                    (a != null ? ' w:after="' + a.escapeHtml4() + '"' : '') +
                    (l != null ? ' w:line="' + l.escapeHtml4() + '"' : '') +
                    (lr != null ? ' w:lineRule="' + lr.escapeHtml4() + '"' : '') +
                    '/>';
            }
        }

        if (pPr.contains('<w:ind')) {
            String l = stripLeftRightInd ? null : extractIndSideAttr(pPr, 'w:left', 'w:start');
            String r = stripLeftRightInd ? null : extractIndSideAttr(pPr, 'w:right', 'w:end');
            String fl = extractAttr(pPr, 'w:ind', 'w:firstLine');
            String hg = extractAttr(pPr, 'w:ind', 'w:hanging');
            if (l != null || r != null || fl != null || hg != null) {
                innerXml +=
                    '<w:ind' +
                    (l != null ? ' w:left="' + l.escapeHtml4() + '"' : '') +
                    (r != null ? ' w:right="' + r.escapeHtml4() + '"' : '') +
                    (fl != null ? ' w:firstLine="' + fl.escapeHtml4() + '"' : '') +
                    (hg != null ? ' w:hanging="' + hg.escapeHtml4() + '"' : '') +
                    '/>';
            }
        }

        return '<w:pPr>' + innerXml + '</w:pPr>';
    }

    private static String processParagraph(String pXml, Map<String, String> images) {
        return processParagraph(pXml, images, null);
    }

    private static String processParagraph(String pXml, Map<String, String> images, String overrideEffectivePPr) {
        String style = '';
        Integer headingLevel = 0;
        Boolean pageBreakBefore = false;
        Boolean isTitle = false;
        // RTL: explicit <w:bidi/> on paragraph OR inherited from Normal style
        Boolean isRtl = isDefaultStyleRtl();

        // Extract paragraph properties (resolving style inheritance when override is null)
        String pPr = overrideEffectivePPr != null
            ? overrideEffectivePPr
            : resolveEffectiveParagraphPPr(extractElement(pXml, 'w:pPr'));
        if (String.isNotBlank(pPr)) {
            style = applyBorderSpacePadding(parseParagraphStyle(pPr), pPr);
            isRtl =
                isOoxmlOnOffElementTrue(pPr, 'w:bidi') ||
                (isDefaultStyleRtl() && extractElement(pPr, 'w:bidi') == null);

            // Check for heading style
            String pStyleVal = extractAttr(pPr, 'w:pStyle', 'w:val');
            if (pStyleVal != null) {
                if (HEADING_STYLE_MAP.containsKey(pStyleVal)) {
                    headingLevel = HEADING_STYLE_MAP.get(pStyleVal);
                } else if (pStyleVal == 'Title' || pStyleVal == 'title') {
                    isTitle = true;
                } else if (pStyleVal == 'Subtitle' || pStyleVal == 'subtitle') {
                    // Render subtitle as styled paragraph
                    style += (String.isNotBlank(style) ? ';' : '') + 'font-size:14pt;color:#595959';
                }
                // Resolve additional attributes (color, font) from the referenced style —
                // applied at paragraph level so runs without explicit rPr inherit them. Inline
                // rPr on runs still overrides these via parseRunStyle.
                Map<String, String> pAttrs = resolveStyleTextAttributesWithInheritance(pStyleVal);
                if (pAttrs.containsKey('color')) {
                    style += (String.isNotBlank(style) ? ';' : '') + 'color:#' + pAttrs.get('color');
                }
                if (pAttrs.containsKey('fontFamily')) {
                    style +=
                        (String.isNotBlank(style) ? ';' : '') +
                        'font-family:\'' +
                        pAttrs.get('fontFamily').escapeHtml4() +
                        '\',' +
                        wordFontFallback(pAttrs.get('fontFamily'));
                }
            }

            // Check for page break before
            if (isOoxmlOnOffElementTrue(pPr, 'w:pageBreakBefore')) {
                pageBreakBefore = true;
            }
        }

        // Section break marker (injected by extractBodyContent for mid-body w:sectPr)
        Boolean sectionBreakAfter = pXml.contains('<w:docgen-section-break/>');

        // Process runs — for RTL paragraphs, reverse run order so first run (rightmost) renders last in HTML
        String content = processRuns(pXml, images, isRtl);

        // Check for page break in runs (w:br w:type="page")
        if (pXml.contains('w:type="page"') || pXml.contains('w:type=\'page\'')) {
            pageBreakBefore = true;
        }

        if (!style.contains('font-size:') && headingLevel == 0 && isTitle == false && String.isNotBlank(content)) {
            Integer paragraphHalfPoints = resolveParagraphFontHalfPoints(pXml);
            if (paragraphHalfPoints != null) {
                Decimal ptSize = paragraphHalfPoints * HALF_POINTS_TO_PT;
                style += (String.isNotBlank(style) ? ';' : '') + 'font-size:' + ptSize + 'pt';
            }
        }

        // Empty paragraph with bottom border = horizontal rule
        if (String.isBlank(content) && String.isNotBlank(pPr) && pPr.contains('<w:pBdr')) {
            String bottomBdr = extractElement(pPr, 'w:bottom');
            String bdrVal = extractAttr(bottomBdr, 'w:bottom', 'w:val');
            if (String.isNotBlank(bottomBdr) && bdrVal != 'nil' && bdrVal != 'none') {
                return (pageBreakBefore ? '<div style="page-break-before:always"></div>' : '') + '<hr/>';
            }
        }

        String pageBreakDiv = pageBreakBefore ? '<div style="page-break-before:always"></div>' : '';

        // Section break after this paragraph (mid-body w:sectPr)
        if (sectionBreakAfter) {
            style += (String.isNotBlank(style) ? ';' : '') + 'page-break-after:always';
        }

        // Empty paragraph = line break
        if (String.isBlank(content)) {
            return pageBreakDiv + '<p' + (String.isNotBlank(style) ? ' style="' + style + '"' : '') + '>&nbsp;</p>';
        }

        // Heading
        if (headingLevel > 0) {
            String tag = 'h' + headingLevel;
            return pageBreakDiv +
                '<' +
                tag +
                (String.isNotBlank(style) ? ' style="' + style + '"' : '') +
                '>' +
                content +
                '</' +
                tag +
                '>';
        }

        // Title style
        if (isTitle) {
            return pageBreakDiv +
                '<h1 style="font-size:26pt;font-weight:normal' +
                (String.isNotBlank(style) ? ';' + style : '') +
                '">' +
                content +
                '</h1>';
        }

        return pageBreakDiv +
            '<p' +
            (String.isNotBlank(style) ? ' style="' + style + '"' : '') +
            '>' +
            content +
            '</p>';
    }

    private static Integer resolveParagraphFontHalfPoints(String pXml) {
        Integer maxHalfPoints = null;
        Integer cursor = 0;
        while (cursor < pXml.length()) {
            Integer szStart = pXml.indexOf('<w:sz', cursor);
            if (szStart == -1) {
                break;
            }
            Integer szEnd = pXml.indexOf('>', szStart);
            if (szEnd == -1) {
                break;
            }
            String val = extractAttrFromTag(pXml.substring(szStart, szEnd), 'w:val');
            if (val != null && val.isNumeric()) {
                Integer halfPoints = Integer.valueOf(val);
                maxHalfPoints = maxHalfPoints == null ? halfPoints : Math.max(maxHalfPoints, halfPoints);
            }
            cursor = szEnd + 1;
        }
        if (maxHalfPoints == null) {
            maxHalfPoints = resolveReferencedStyleFontHalfPoints(pXml);
        }
        return maxHalfPoints;
    }

    /**
     * Parses <w:pPr> into CSS style string.
     */
    private static String parseParagraphStyle(String pPr) {
        List<String> styles = new List<String>();

        // RTL / Bidi: <w:bidi/> marks right-to-left paragraph (Hebrew, Arabic)
        // Flying Saucer: use text-align:right (not direction:rtl which causes double-reversal)
        if (isOoxmlOnOffElementTrue(pPr, 'w:bidi')) {
            styles.add('text-align:right');
        }

        // Alignment: <w:jc w:val="center"/>
        String jcVal = extractAttr(pPr, 'w:jc', 'w:val');
        if (jcVal != null) {
            if (jcVal == 'center') {
                styles.add('text-align:center');
            } else if (jcVal == 'right' || jcVal == 'end') {
                styles.add('text-align:right');
            } else if (jcVal == 'left' || jcVal == 'start') {
                styles.add('text-align:left');
            } else if (jcVal == 'both' || jcVal == 'distribute') {
                styles.add('text-align:justify');
            }
        }

        // Spacing: <w:spacing w:before="120" w:after="120" w:line="240" w:lineRule="auto"/>
        String spacingBefore = extractAttr(pPr, 'w:spacing', 'w:before');
        if (spacingBefore != null && spacingBefore.isNumeric()) {
            styles.add('margin-top:' + twipsToPt(Integer.valueOf(spacingBefore)) + 'pt');
        }
        String spacingAfter = extractAttr(pPr, 'w:spacing', 'w:after');
        if (spacingAfter != null && spacingAfter.isNumeric()) {
            styles.add('margin-bottom:' + twipsToPt(Integer.valueOf(spacingAfter)) + 'pt');
        }

        // Line spacing: <w:spacing w:line="360" w:lineRule="auto"/>
        // In "auto" mode: 240 = single, 360 = 1.5, 480 = double
        // In "exact"/"atLeast" mode: value is in twips
        String lineSpacing = extractAttr(pPr, 'w:spacing', 'w:line');
        String lineRule = extractAttr(pPr, 'w:spacing', 'w:lineRule');
        if (lineSpacing != null && lineSpacing.isNumeric()) {
            Integer lineVal = Integer.valueOf(lineSpacing);
            if (lineRule == 'exact' || lineRule == 'atLeast') {
                styles.add('line-height:' + twipsToPt(lineVal) + 'pt');
            } else {
                // "auto" or default — value/240 gives the multiplier
                Decimal multiplier = lineVal / 240.0;
                styles.add('line-height:' + multiplier);
            }
        }

        // Indent: <w:ind w:left="720" w:right="0" w:firstLine="360" w:hanging="360"/>
        // Also supports bidi-aware w:start/w:end as fallback for w:left/w:right
        String indLeft = extractAttr(pPr, 'w:ind', 'w:left');
        if (indLeft == null) {
            indLeft = extractAttr(pPr, 'w:ind', 'w:start');
        }
        String indHanging = extractAttr(pPr, 'w:ind', 'w:hanging');
        if (indLeft != null && indLeft.isNumeric()) {
            styles.add('margin-left:' + twipsToPt(Integer.valueOf(indLeft)) + 'pt');
        }
        String indRight = extractAttr(pPr, 'w:ind', 'w:right');
        if (indRight == null) {
            indRight = extractAttr(pPr, 'w:ind', 'w:end');
        }
        if (indRight != null && indRight.isNumeric()) {
            styles.add('margin-right:' + twipsToPt(Integer.valueOf(indRight)) + 'pt');
        }
        String indFirst = extractAttr(pPr, 'w:ind', 'w:firstLine');
        if (indFirst != null && indFirst.isNumeric()) {
            styles.add('text-indent:' + twipsToPt(Integer.valueOf(indFirst)) + 'pt');
        }
        // Hanging indent: negative text-indent
        if (indHanging != null && indHanging.isNumeric()) {
            Decimal hangPt = twipsToPt(Integer.valueOf(indHanging));
            styles.add('text-indent:-' + hangPt + 'pt');
            // If no explicit left indent, add padding to compensate
            if (indLeft == null) {
                styles.add('padding-left:' + hangPt + 'pt');
            }
        }

        // Paragraph shading: <w:shd w:val="clear" w:fill="FFFF00"/>
        String pFill = extractAttr(pPr, 'w:shd', 'w:fill');
        if (pFill != null && pFill != 'auto') {
            styles.add('background-color:#' + sanitizeCssToken(pFill));
        }

        // Paragraph borders: <w:pBdr><w:top w:val="single" w:sz="4" w:color="000000"/>...
        if (pPr.contains('<w:pBdr')) {
            String pBdr = extractElement(pPr, 'w:pBdr');
            if (String.isNotBlank(pBdr)) {
                String topBdr = parseBorderSide(pBdr, 'w:top');
                String bottomBdr = parseBorderSide(pBdr, 'w:bottom');
                String leftBdr = parseBorderSide(pBdr, 'w:left');
                String rightBdr = parseBorderSide(pBdr, 'w:right');

                if (String.isNotBlank(topBdr) && topBdr != 'none' && topBdr != 'nil') {
                    styles.add('border-top:' + topBdr);
                }
                if (String.isNotBlank(bottomBdr) && bottomBdr != 'none' && bottomBdr != 'nil') {
                    styles.add('border-bottom:' + bottomBdr);
                }
                if (String.isNotBlank(leftBdr) && leftBdr != 'none' && leftBdr != 'nil') {
                    styles.add('border-left:' + leftBdr);
                }
                if (String.isNotBlank(rightBdr) && rightBdr != 'none' && rightBdr != 'nil') {
                    styles.add('border-right:' + rightBdr);
                }

                if (
                    (String.isNotBlank(topBdr) &&
                    topBdr != 'none' &&
                    topBdr != 'nil') ||
                    (String.isNotBlank(bottomBdr) &&
                    bottomBdr != 'none' &&
                    bottomBdr != 'nil') ||
                    (String.isNotBlank(leftBdr) &&
                    leftBdr != 'none' &&
                    leftBdr != 'nil') ||
                    (String.isNotBlank(rightBdr) &&
                    rightBdr != 'none' &&
                    rightBdr != 'nil')
                ) {
                    styles.add('padding:4pt');
                }
            }
        }

        // Keep with next (avoid page break after this paragraph)
        if (isOoxmlOnOffElementTrue(pPr, 'w:keepNext')) {
            styles.add('page-break-after:avoid');
        }

        // Keep lines together (avoid page break inside this paragraph)
        if (isOoxmlOnOffElementTrue(pPr, 'w:keepLines')) {
            styles.add('page-break-inside:avoid');
        }

        return String.join(styles, ';');
    }

    /**
     * Parses a single border shorthand from a tcBorders element.
     * E.g., <w:top w:val="single" w:sz="4" w:color="000000"/> → "1pt solid #000000"
     */
    private static String parseBorderSide(String bdrXml, String side) {
        String val = extractAttr(bdrXml, side, 'w:val');
        if (val == null || val == 'none' || val == 'nil') {
            return null;
        }

        String sz = extractAttr(bdrXml, side, 'w:sz');
        String color = extractAttr(bdrXml, side, 'w:color');

        // sz is in 8ths of a point
        Decimal widthPt = 1;
        if (sz != null && sz.isNumeric()) {
            widthPt = Integer.valueOf(sz) / 8.0;
            if (widthPt < 0.5) {
                widthPt = 0.5;
            }
        }

        String cssColor = '#000000';
        if (color != null && color != 'auto') {
            cssColor = '#' + color;
        }

        // Map common Word border styles to CSS
        String cssStyle = 'solid';
        if (val == 'dashed' || val == 'dashSmallGap') {
            cssStyle = 'dashed';
        } else if (val == 'dotted') {
            cssStyle = 'dotted';
        } else if (val == 'double') {
            cssStyle = 'double';
        }

        return widthPt + 'pt ' + cssStyle + ' ' + cssColor;
    }

    /**
     * Processes all <w:r> (run) elements within a paragraph.
     */
    private static String processRuns(String pXml, Map<String, String> images) {
        return processRuns(pXml, images, false);
    }

    private static String processRuns(String pXml, Map<String, String> images, Boolean isRtlParagraph) {
        // Resolve Word field codes (PAGE, NUMPAGES) that span multiple runs.
        // Field structure: <w:fldChar begin/> ... <w:instrText> PAGE </w:instrText> ...
        // <w:fldChar separate/> ... cached value ... <w:fldChar end/>
        // Also handles <w:fldSimple w:instr=" PAGE ">...</w:fldSimple>
        pXml = resolveFieldCodes(pXml);

        List<String> parts = new List<String>();
        Integer cursor = 0;

        while (cursor < pXml.length()) {
            Integer runStart = pXml.indexOf('<w:r>', cursor);
            Integer runStart2 = pXml.indexOf('<w:r ', cursor);
            Integer drawingStart = pXml.indexOf('<w:drawing>', cursor);
            Integer drawingStart2 = pXml.indexOf('<w:drawing ', cursor);
            Integer pictStart = pXml.indexOf('<w:pict>', cursor);
            Integer pictStart2 = pXml.indexOf('<w:pict ', cursor);
            Integer hyperlinkStart = pXml.indexOf('<w:hyperlink', cursor);

            Integer nextRun = -1;
            if (runStart != -1 && runStart2 != -1) {
                nextRun = Math.min(runStart, runStart2);
            } else if (runStart != -1) {
                nextRun = runStart;
            } else if (runStart2 != -1) {
                nextRun = runStart2;
            }

            Integer nextDrawing = -1;
            if (drawingStart != -1 && drawingStart2 != -1) {
                nextDrawing = Math.min(drawingStart, drawingStart2);
            } else if (drawingStart != -1) {
                nextDrawing = drawingStart;
            } else if (drawingStart2 != -1) {
                nextDrawing = drawingStart2;
            }

            Integer nextPict = -1;
            if (pictStart != -1 && pictStart2 != -1) {
                nextPict = Math.min(pictStart, pictStart2);
            } else if (pictStart != -1) {
                nextPict = pictStart;
            } else if (pictStart2 != -1) {
                nextPict = pictStart2;
            }

            Integer nextElement = -1;
            String elementType = '';
            if (nextRun != -1) {
                nextElement = nextRun;
                elementType = 'run';
            }
            if (nextDrawing != -1 && (nextElement == -1 || nextDrawing < nextElement)) {
                nextElement = nextDrawing;
                elementType = 'drawing';
            }
            if (nextPict != -1 && (nextElement == -1 || nextPict < nextElement)) {
                nextElement = nextPict;
                elementType = 'pict';
            }
            if (hyperlinkStart != -1 && (nextElement == -1 || hyperlinkStart < nextElement)) {
                nextElement = hyperlinkStart;
                elementType = 'hyperlink';
            }
            if (nextElement == -1) {
                break;
            }

            if (elementType == 'run') {
                Integer runEnd = findClosingTag(pXml, nextRun, 'w:r');
                if (runEnd != -1) {
                    parts.add(processRun(pXml.substring(nextRun, runEnd), images));
                    cursor = runEnd;
                } else {
                    cursor = nextRun + 1;
                }
            } else if (elementType == 'drawing') {
                Integer drawEnd = findClosingTag(pXml, nextDrawing, 'w:drawing');
                if (drawEnd != -1) {
                    parts.add(processDrawing(pXml.substring(nextDrawing, drawEnd), images));
                    cursor = drawEnd;
                } else {
                    cursor = nextDrawing + 1;
                }
            } else if (elementType == 'pict') {
                Integer pictEnd = findClosingTag(pXml, nextPict, 'w:pict');
                if (pictEnd != -1) {
                    parts.add(processPict(pXml.substring(nextPict, pictEnd), images));
                    cursor = pictEnd;
                } else {
                    cursor = nextPict + 1;
                }
            } else if (elementType == 'hyperlink') {
                Integer hlEnd = findClosingTag(pXml, hyperlinkStart, 'w:hyperlink');
                if (hlEnd != -1) {
                    parts.add(processHyperlink(pXml.substring(hyperlinkStart, hlEnd), images));
                    cursor = hlEnd;
                } else {
                    cursor = hyperlinkStart + 1;
                }
            }
        }

        // RTL paragraph: reverse run order so first run (rightmost) renders last in LTR HTML
        if (isRtlParagraph && parts.size() > 1) {
            List<String> reversed = new List<String>();
            for (Integer i = parts.size() - 1; i >= 0; i--) {
                reversed.add(parts[i]);
            }
            parts = reversed;
        }

        return String.join(parts, '');
    }

    // Schemes a resolved hyperlink may carry into the emitted <a href>. Word writes
    // http/https/mailto/tel/ftp for Insert → Link; anything else (javascript:, data:)
    // is dropped back to the styled-span fallback, because this same HTML is rendered
    // in the signature viewer, not only through Blob.toPdf.
    private static final Set<String> ALLOWED_LINK_SCHEMES = new Set<String>{
        'http://',
        'https://',
        'mailto:',
        'tel:',
        'ftp://',
        'ftps://',
        'sms:',
        'callto:'
    };

    /**
     * Stamps `w:docgen-url` onto every `<w:hyperlink r:id="rIdN">` whose relationship
     * resolves to an external URL in the supplied rels part (#363).
     *
     * Word stores a hyperlink's target in the rels part, not in document.xml — the
     * element itself only carries the r:id. processHyperlink cannot see the rels, so
     * callers run the document (and each header/footer) through this pass first; the
     * stamped attribute then takes the `<a href>` branch that rich-text-generated
     * links already use (DocGenService.convertRichTextToDocxXml).
     *
     * Callers must pass the rels part that belongs to THIS xml — document.xml.rels for
     * the body, headerN.xml.rels for headerN.xml. r:id values are per-part, so crossing
     * them resolves to a different (wrong) target.
     *
     * Only TargetMode="External" relationships resolve; internal targets are file paths,
     * not URLs. `<w:hyperlink w:anchor="...">` (in-document bookmarks/TOC) has no r:id
     * and is deliberately left alone — it needs a matching anchor to be worth emitting.
     *
     * The stamped value is copied verbatim out of the rels XML, so it stays escaped
     * exactly as authored — a query string's `&amp;` reaches the href already correct.
     */
    public static String resolveHyperlinkRelIds(String xml, String relsXml) {
        if (String.isBlank(xml) || String.isBlank(relsXml) || !xml.contains('<w:hyperlink')) {
            return xml;
        }
        Map<String, String> urlByRelId = parseExternalHyperlinkRels(relsXml);
        if (urlByRelId.isEmpty()) {
            return xml;
        }

        // Accumulate into a list rather than concatenating: a giant-query document.xml
        // is multi-megabyte, and `result +=` per link would be quadratic over it.
        List<String> parts = new List<String>();
        Integer cursor = 0;
        while (cursor < xml.length()) {
            Integer hlStart = xml.indexOf('<w:hyperlink', cursor);
            if (hlStart == -1) {
                break;
            }
            Integer tagEnd = xml.indexOf('>', hlStart);
            if (tagEnd == -1) {
                break;
            }
            String openTag = xml.substring(hlStart, tagEnd + 1);
            parts.add(xml.substring(cursor, hlStart));

            String url = null;
            // A rich-text-generated link already carries its URL — don't restamp it.
            if (!openTag.contains('w:docgen-url=')) {
                String relId = extractAttrFromTag(openTag, 'r:id');
                if (String.isNotBlank(relId)) {
                    url = urlByRelId.get(relId);
                }
            }
            if (url == null) {
                parts.add(openTag);
            } else {
                // The rels Target is normally XML-escaped already (`&amp;`), but a
                // hand-built .docx can write a bare `&` — copied verbatim into
                // w:docgen-url that becomes a bare `&` in combinedDocumentXml and
                // fails the strict downstream parse, blanking the whole PDF. Decode
                // then re-escape so the attribute (and the later `<a href>`) carries
                // exactly-once-escaped markup regardless of how the Target arrived.
                String safeUrl = unescapeXmlEntities(url).escapeXml();
                parts.add('<w:hyperlink w:docgen-url="' + safeUrl + '"' + openTag.substring('<w:hyperlink'.length()));
            }
            cursor = tagEnd + 1;
        }
        parts.add(xml.substring(cursor));
        return String.join(parts, '');
    }

    /**
     * Parses an OOXML rels part into relId → external hyperlink target.
     * Skips internal targets and any scheme outside ALLOWED_LINK_SCHEMES.
     */
    private static Map<String, String> parseExternalHyperlinkRels(String relsXml) {
        Map<String, String> out = new Map<String, String>();
        Integer cursor = 0;
        while (cursor < relsXml.length()) {
            Integer relStart = relsXml.indexOf('<Relationship ', cursor);
            if (relStart == -1) {
                break;
            }
            Integer relClose = relsXml.indexOf('>', relStart);
            if (relClose == -1) {
                break;
            }
            String relTag = relsXml.substring(relStart, relClose + 1);
            String relType = extractAttrFromTag(relTag, 'Type');
            String targetMode = extractAttrFromTag(relTag, 'TargetMode');
            if (relType != null && relType.endsWith('/hyperlink') && 'External'.equalsIgnoreCase(targetMode)) {
                String relId = extractAttrFromTag(relTag, 'Id');
                String target = extractAttrFromTag(relTag, 'Target');
                if (String.isNotBlank(relId) && isSafeLinkTarget(target)) {
                    out.put(relId, target);
                }
            }
            cursor = relClose + 1;
        }
        return out;
    }

    /**
     * True when the rels target opens with a scheme we're willing to emit as an href.
     * Entities and whitespace are stripped before the scheme is tested — a hand-built
     * .docx can write "java&#115;cript:" or "java\tscript:" and still have a browser
     * resolve it, so the raw prefix is not what needs checking.
     */
    private static Boolean isSafeLinkTarget(String target) {
        if (String.isBlank(target)) {
            return false;
        }
        String probe = target.replaceAll('&#?[a-zA-Z0-9]+;', '').replaceAll('[\\s\\u0000-\\u001F]', '').toLowerCase();
        for (String scheme : ALLOWED_LINK_SCHEMES) {
            if (probe.startsWith(scheme)) {
                return true;
            }
        }
        return false;
    }

    /**
     * Processes a <w:hyperlink> element — extracts inner runs and wraps in <a> if possible.
     */
    private static String processHyperlink(String hlXml, Map<String, String> images) {
        // Hyperlinks carry either an anchor (in-document bookmark) or an r:id whose
        // target lives in the rels part. r:id is resolved upstream by
        // resolveHyperlinkRelIds, which stamps w:docgen-url; anything still unresolved
        // here (no rels available, internal target, disallowed scheme, or a bare
        // w:anchor) renders as text with the link styling but no href.
        String innerContent = '';
        Integer cursor = 0;
        while (cursor < hlXml.length()) {
            Integer runStart = hlXml.indexOf('<w:r>', cursor);
            Integer runStart2 = hlXml.indexOf('<w:r ', cursor);
            Integer nextRun = -1;
            if (runStart != -1 && runStart2 != -1) {
                nextRun = Math.min(runStart, runStart2);
            } else if (runStart != -1) {
                nextRun = runStart;
            } else if (runStart2 != -1) {
                nextRun = runStart2;
            }
            if (nextRun == -1) {
                break;
            }

            Integer runEnd = findClosingTag(hlXml, nextRun, 'w:r');
            if (runEnd != -1) {
                innerContent += processRun(hlXml.substring(nextRun, runEnd), images);
                cursor = runEnd;
            } else {
                cursor = nextRun + 1;
            }
        }

        if (String.isBlank(innerContent)) {
            return '';
        }

        // Direct URL: stamped by resolveHyperlinkRelIds for a Word-authored r:id link,
        // or by DocGenService.convertRichTextToWordXml for a rich-text-generated one.
        String directUrl = null;
        Integer urlAttr = hlXml.indexOf('w:docgen-url="');
        if (urlAttr != -1) {
            Integer urlStart = urlAttr + 14;
            Integer urlEnd = hlXml.indexOf('"', urlStart);
            if (urlEnd != -1) {
                directUrl = hlXml.substring(urlStart, urlEnd);
            }
        }

        if (String.isNotBlank(directUrl)) {
            return '<a href="' +
                directUrl +
                '" style="color:#0563C1;text-decoration:underline">' +
                innerContent +
                '</a>';
        }
        // No URL resolved — render as styled text (see processHyperlink's opening note)
        return '<span style="color:#0563C1;text-decoration:underline">' + innerContent + '</span>';
    }

    /**
     * Processes a single <w:r> (run) element into an HTML <span>.
     */
    private static String processRun(String rXml, Map<String, String> images) {
        // Extract run properties
        String rPr = extractElement(rXml, 'w:rPr');
        String style = (String.isNotBlank(rPr)) ? parseRunStyle(rPr) : '';
        // RTL run: Flying Saucer renders all chars LTR, so we reverse RTL text in Apex
        Boolean isRtlRun = String.isNotBlank(rPr) && isOoxmlOnOffElementTrue(rPr, 'w:rtl');

        String openTags = '';
        String closeTags = '';
        if (String.isNotBlank(rPr)) {
            // Bold
            if (isOoxmlOnOffElementTrue(rPr, 'w:b')) {
                openTags += '<b>';
                closeTags = '</b>' + closeTags;
            }
            // Italic
            if (isOoxmlOnOffElementTrue(rPr, 'w:i')) {
                openTags += '<i>';
                closeTags = '</i>' + closeTags;
            }
            // Underline: w:u takes a value enum (single/double/none/...) rather than on/off,
            // so don't route through isOoxmlOnOffElementTrue. "none" disables it.
            String uVal = extractAttr(rPr, 'w:u', 'w:val');
            if (uVal != null && uVal != 'none') {
                openTags += '<u>';
                closeTags = '</u>' + closeTags;
            }
            // Strikethrough
            if (isOoxmlOnOffElementTrue(rPr, 'w:strike')) {
                openTags += '<s>';
                closeTags = '</s>' + closeTags;
            }
            // Superscript / Subscript
            String vertAlign = extractAttr(rPr, 'w:vertAlign', 'w:val');
            if (vertAlign == 'superscript') {
                openTags += '<sup>';
                closeTags = '</sup>' + closeTags;
            } else if (vertAlign == 'subscript') {
                openTags += '<sub>';
                closeTags = '</sub>' + closeTags;
            }
        }

        String runContent = '';
        Integer cursor = 0;

        // Walk through the run elements in order
        while (cursor < rXml.length()) {
            Integer nextBr = rXml.indexOf('<w:br', cursor);
            Integer nextTab = rXml.indexOf('<w:tab', cursor);
            Integer nextDrawing = rXml.indexOf('<w:drawing', cursor);
            Integer nextPict = rXml.indexOf('<w:pict', cursor);
            Integer nextSym = rXml.indexOf('<w:sym', cursor);
            // Find <w:t> or <w:t  but NOT <w:tab — indexOf('<w:t') false-matches <w:tab
            Integer nextT = -1;
            Integer tSearch = cursor;
            while (tSearch < rXml.length()) {
                Integer candidate = rXml.indexOf('<w:t', tSearch);
                if (candidate == -1) {
                    break;
                }
                Integer afterTag = candidate + 4;
                if (afterTag < rXml.length()) {
                    String ch = rXml.substring(afterTag, afterTag + 1);
                    if (ch == '>' || ch == ' ') {
                        nextT = candidate;
                        break;
                    }
                }
                tSearch = afterTag;
            }

            // Find the earliest element
            Integer nextPos = -1;
            String type = '';

            if (nextT != -1 && (nextPos == -1 || nextT < nextPos)) {
                nextPos = nextT;
                type = 't';
            }
            if (nextBr != -1 && (nextPos == -1 || nextBr < nextPos)) {
                nextPos = nextBr;
                type = 'br';
            }
            if (nextTab != -1 && (nextPos == -1 || nextTab < nextPos)) {
                nextPos = nextTab;
                type = 'tab';
            }
            if (nextDrawing != -1 && (nextPos == -1 || nextDrawing < nextPos)) {
                nextPos = nextDrawing;
                type = 'drawing';
            }
            if (nextPict != -1 && (nextPos == -1 || nextPict < nextPos)) {
                nextPos = nextPict;
                type = 'pict';
            }
            if (nextSym != -1 && (nextPos == -1 || nextSym < nextPos)) {
                nextPos = nextSym;
                type = 'sym';
            }

            if (nextPos == -1) {
                break;
            }

            if (type == 't') {
                Integer tagEnd = rXml.indexOf('>', nextPos);
                if (tagEnd != -1 && rXml.substring(tagEnd - 1, tagEnd) != '/') {
                    Integer tEnd = rXml.indexOf('</w:t>', tagEnd);
                    if (tEnd != -1) {
                        String text = unescapeXmlEntities(rXml.substring(tagEnd + 1, tEnd));
                        if (text.contains('<span class="docgen-page-')) {
                            // Page counter spans — pass through as raw HTML (injected by resolveFieldCodes)
                            runContent += text;
                        } else if (text.contains('##BARCODE:')) {
                            runContent += renderBarcodeHtml(text);
                        } else {
                            // Check for caps in rPr
                            if (String.isNotBlank(rPr)) {
                                if (isOoxmlOnOffElementTrue(rPr, 'w:caps')) {
                                    text = text.toUpperCase();
                                }
                                if (isOoxmlOnOffElementTrue(rPr, 'w:smallCaps')) {
                                    text = text.toUpperCase();
                                    if (!style.contains('font-variant:small-caps')) {
                                        style += (String.isNotBlank(style) ? ';' : '') + 'font-variant:small-caps';
                                    }
                                }
                            }
                            if (isRtlRun) {
                                text = reverseRtlText(text);
                            }
                            runContent += wrapUnicodeCheckmarks(text.escapeHtml4());
                        }
                        cursor = tEnd + 6;
                    } else {
                        cursor = tagEnd + 1;
                    }
                } else {
                    cursor = (tagEnd != -1) ? tagEnd + 1 : nextPos + 1;
                }
            } else if (type == 'br') {
                if (rXml.substring(nextPos).contains('w:type="page"')) {
                    runContent += '<div style="page-break-before:always"></div>';
                } else if (rXml.substring(nextPos).contains('w:type="column"')) {
                    runContent += '<br/>';
                } else {
                    runContent += '<br/>';
                }
                Integer tagEnd = rXml.indexOf('>', nextPos);
                cursor = (tagEnd != -1) ? tagEnd + 1 : nextPos + 1;
            } else if (type == 'tab') {
                runContent += '<span style="display:inline-block;width:36pt"></span>';
                Integer tagEnd = rXml.indexOf('>', nextPos);
                cursor = (tagEnd != -1) ? tagEnd + 1 : nextPos + 1;
            } else if (type == 'drawing') {
                Integer drawEnd = findClosingTag(rXml, nextDrawing, 'w:drawing');
                if (drawEnd != -1) {
                    runContent += processDrawing(rXml.substring(nextDrawing, drawEnd), images);
                    cursor = drawEnd;
                } else {
                    cursor = nextDrawing + 1;
                }
            } else if (type == 'pict') {
                Integer pictEnd = findClosingTag(rXml, nextPict, 'w:pict');
                if (pictEnd != -1) {
                    runContent += processPict(rXml.substring(nextPict, pictEnd), images);
                    cursor = pictEnd;
                } else {
                    cursor = nextPict + 1;
                }
            } else if (type == 'sym') {
                Integer tagEnd = rXml.indexOf('>', nextPos);
                if (tagEnd != -1) {
                    runContent += processSym(rXml.substring(nextPos, tagEnd + 1));
                    cursor = tagEnd + 1;
                } else {
                    cursor = nextPos + 1;
                }
            }
        }

        // #661 — a footnote or endnote reference has no <w:t>, so without this
        // the reference number was dropped along with the note.
        runContent += noteMarksForRun(rXml, openTags.contains('<sup>'));

        if (runContent.length() == 0) {
            return '';
        }

        if (String.isNotBlank(style)) {
            return '<span style="' + style + '">' + openTags + runContent + closeTags + '</span>';
        }
        return openTags + runContent + closeTags;
    }

    /**
     * #661 — footnotes or endnotes of one document. Word places footnotes at the
     * foot of the page, but Flying Saucer has no per-page footnote area, so the
     * PDF lists the referenced notes, in reference order, after the body.
     */
    private class NoteSet {
        String kind; // 'footnote' or 'endnote'
        String numberFormat;
        Map<String, String> bodyById = new Map<String, String>();
        List<String> referencedIds = new List<String>();
        Map<String, String> markById = new Map<String, String>();
        Integer numbered = 0;
    }

    /**
     * Reads <w:footnote> or <w:endnote> elements into a NoteSet. Separator and
     * continuation notes are layout parts, never referenced, so they are skipped.
     */
    @TestVisible
    private static NoteSet parseNotes(String partXml, String kind, String numberFormat) {
        NoteSet notes = new NoteSet();
        notes.kind = kind;
        notes.numberFormat = numberFormat;
        if (String.isBlank(partXml)) {
            return notes;
        }
        String openTag = '<w:' + kind + ' ';
        String closeTag = '</w:' + kind + '>';
        Integer cursor = 0;
        while (cursor < partXml.length()) {
            Integer start = partXml.indexOf(openTag, cursor);
            if (start == -1) {
                break;
            }
            Integer tagEnd = partXml.indexOf('>', start);
            if (tagEnd == -1) {
                break;
            }
            String tag = partXml.substring(start, tagEnd + 1);
            if (tag.endsWith('/>')) {
                cursor = tagEnd + 1;
                continue;
            }
            Integer noteEnd = partXml.indexOf(closeTag, tagEnd);
            if (noteEnd == -1) {
                break;
            }
            String id = extractAttr(tag, 'w:' + kind, 'w:id');
            String type = extractAttr(tag, 'w:' + kind, 'w:type');
            if (id != null && (type == null || type == 'normal')) {
                notes.bodyById.put(id, partXml.substring(tagEnd + 1, noteEnd));
            }
            cursor = noteEnd + closeTag.length();
        }
        return notes;
    }

    /** The note number format from the document's <w:footnotePr>/<w:endnotePr>, or Word's default. */
    private static String noteNumberFormat(String documentXml, String propertiesTag, String defaultFormat) {
        if (String.isBlank(documentXml) || !documentXml.contains('<' + propertiesTag + '>')) {
            return defaultFormat;
        }
        String properties = extractElement(documentXml, propertiesTag);
        String format = String.isBlank(properties) ? null : extractAttr(properties, 'w:numFmt', 'w:val');
        return String.isBlank(format) ? defaultFormat : format;
    }

    /**
     * Superscript marks for the note references in one run, plus the note's own
     * mark where a note body carries <w:footnoteRef/> or <w:endnoteRef/>. A
     * reference with w:customMarkFollows gets no number: Word shows the custom
     * symbol, which follows as ordinary text.
     */
    private static String noteMarksForRun(String rXml, Boolean alreadySuperscript) {
        if (!rXml.contains('<w:footnote') && !rXml.contains('<w:endnote')) {
            return '';
        }
        String marks = noteReferenceMarks(rXml, footnotes) + noteReferenceMarks(rXml, endnotes);
        if (
            currentNoteMark != null &&
            (rXml.contains('<w:footnoteRef/>') ||
            rXml.contains('<w:footnoteRef ') ||
            rXml.contains('<w:endnoteRef/>') ||
            rXml.contains('<w:endnoteRef '))
        ) {
            marks += currentNoteMark;
        }
        if (marks.length() == 0) {
            return '';
        }
        return alreadySuperscript ? marks : '<sup>' + marks + '</sup>';
    }

    private static String noteReferenceMarks(String rXml, NoteSet notes) {
        if (notes == null || notes.bodyById.isEmpty()) {
            return '';
        }
        String openTag = '<w:' + notes.kind + 'Reference';
        String marks = '';
        Integer cursor = 0;
        while (cursor < rXml.length()) {
            Integer start = rXml.indexOf(openTag, cursor);
            if (start == -1) {
                break;
            }
            Integer tagEnd = rXml.indexOf('>', start);
            if (tagEnd == -1) {
                break;
            }
            String tag = rXml.substring(start, tagEnd + 1);
            cursor = tagEnd + 1;
            String id = extractAttr(tag, 'w:' + notes.kind + 'Reference', 'w:id');
            if (id == null || !notes.bodyById.containsKey(id)) {
                continue;
            }
            if (!notes.markById.containsKey(id)) {
                String mark = '';
                if (!tag.contains('w:customMarkFollows="1"') && !tag.contains('w:customMarkFollows="true"')) {
                    notes.numbered++;
                    mark = formatNoteNumber(notes.numbered, notes.numberFormat);
                }
                notes.markById.put(id, mark);
                notes.referencedIds.add(id);
            }
            marks += notes.markById.get(id).escapeHtml4();
        }
        return marks;
    }

    /** Renders the referenced notes after the body, under a short rule like Word's separator. */
    private static String renderNotes(NoteSet notes, Map<String, String> images) {
        if (notes == null || notes.referencedIds.isEmpty()) {
            return '';
        }
        String body = '';
        for (String id : notes.referencedIds) {
            currentNoteMark = notes.markById.get(id).escapeHtml4();
            try {
                body += processBodyContent(notes.bodyById.get(id), images);
            } finally {
                currentNoteMark = null;
            }
        }
        return '<div class="docgen-' +
            notes.kind +
            's" style="margin-top: 12pt; page-break-inside: avoid">' +
            '<div style="width: 2in; border-top: 0.5pt solid #000; margin-bottom: 4pt"></div>' +
            body +
            '</div>';
    }

    /** Word's note number formats; anything else falls back to decimal. */
    @TestVisible
    private static String formatNoteNumber(Integer n, String format) {
        if (format == 'lowerRoman' || format == 'upperRoman') {
            List<Integer> values = new List<Integer>{ 1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1 };
            List<String> symbols = new List<String>{
                'm',
                'cm',
                'd',
                'cd',
                'c',
                'xc',
                'l',
                'xl',
                'x',
                'ix',
                'v',
                'iv',
                'i'
            };
            String roman = '';
            Integer rest = n;
            for (Integer i = 0; i < values.size(); i++) {
                while (rest >= values[i]) {
                    roman += symbols[i];
                    rest -= values[i];
                }
            }
            return format == 'upperRoman' ? roman.toUpperCase() : roman;
        }
        if (format == 'lowerLetter' || format == 'upperLetter') {
            // Word repeats the letter past z: a..z, aa..zz, aaa..
            String letter = 'abcdefghijklmnopqrstuvwxyz'.substring(Math.mod(n - 1, 26), Math.mod(n - 1, 26) + 1);
            String out = letter.repeat((n - 1) / 26 + 1);
            return format == 'upperLetter' ? out.toUpperCase() : out;
        }
        return String.valueOf(n);
    }

    // Wingdings/Symbol → Unicode for checkbox/check glyphs. Flying Saucer can't render
    // Wingdings at all, but Arial Unicode MS covers the equivalent Unicode codepoints.
    private static final Map<String, String> SYM_MAP = new Map<String, String>{
        'Wingdings|F0A8' => '☐', // empty box
        'Wingdings|F0FE' => '☑', // checked box
        'Wingdings|F0FD' => '☒', // x'd box
        'Wingdings|F0A2' => '✗', // ballot x
        'Wingdings|F0FC' => '✓', // check
        'Wingdings|F0FB' => '✔', // heavy check
        'Wingdings 2|F050' => '✗',
        'Wingdings 2|F051' => '✘',
        'Wingdings 2|F052' => '✓',
        'Wingdings 2|F053' => '✔',
        'Wingdings 2|F0A3' => '☐',
        'Wingdings 2|F0A4' => '☑',
        'Symbol|F0FC' => '✓'
    };

    private static final String[] CHECKMARK_CHARS = new List<String>{ '☐', '☑', '☒', '✓', '✔', '✗', '✘' };

    private static String processSym(String symXml) {
        String font = extractAttr(symXml, 'w:sym', 'w:font');
        String ch = extractAttr(symXml, 'w:sym', 'w:char');
        if (String.isBlank(ch))
            return '';
        ch = ch.toUpperCase();
        String key = (String.isBlank(font) ? '' : font) + '|' + ch;
        String mapped = SYM_MAP.get(key);
        if (mapped == null) {
            // Unknown Wingdings glyph — emit a neutral placeholder rather than tofu
            return '<span style="font-family:\'Arial Unicode MS\', sans-serif;">□</span>';
        }
        return '<span style="font-family:\'Arial Unicode MS\', sans-serif;">' + mapped + '</span>';
    }

    private static String wrapUnicodeCheckmarks(String s) {
        if (String.isBlank(s))
            return s;
        for (String c : CHECKMARK_CHARS) {
            if (s.contains(c)) {
                s = s.replace(c, '<span style="font-family:\'Arial Unicode MS\', sans-serif;">' + c + '</span>');
            }
        }
        return s;
    }

    /**
     * Processes a run containing a tab character into HTML.
     * Renders the tab as a fixed-width space and appends any styled text.
     */
    private static String processTabRun(String rXml) {
        String tabResult = '<span style="display:inline-block;width:36pt"></span>';
        String text = extractTextContent(rXml);
        if (String.isBlank(text)) {
            return tabResult;
        }

        String rPr = extractElement(rXml, 'w:rPr');
        if (String.isNotBlank(rPr)) {
            String style = parseRunStyle(rPr);
            tabResult += '<span style="' + style + '">' + text.escapeHtml4() + '</span>';
        } else {
            tabResult += text.escapeHtml4();
        }
        return tabResult;
    }

    /**
     * Resolves the key text-formatting attributes (color, font, size, bold, italic) from a
     * named style in styles.xml. Used to fill in values missing from inline rPr/pPr when
     * the run/paragraph references a named Word style (e.g. Heading 1 with a built-in color).
     * Returns a Map with keys: color, fontFamily, fontSize, bold, italic (any subset of those
     * that the style defines).
     */
    private static Map<String, String> resolveStyleTextAttributes(String styleName) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(styleName))
            return out;
        // Async-safe fast path — cached from admin context at request creation.
        if (styleTextAttrsMap != null && styleTextAttrsMap.containsKey(styleName)) {
            Map<String, String> cached = styleTextAttrsMap.get(styleName);
            if (cached != null)
                return cached;
        }
        if (String.isBlank(stylesXml))
            return out;
        // Find <w:style ... w:styleId="STYLENAME"> ... </w:style>
        String searchKey = 'w:styleId="' + styleName + '"';
        Integer idx = stylesXml.indexOf(searchKey);
        if (idx < 0)
            return out;
        Integer startIdx = stylesXml.lastIndexOf('<w:style', idx);
        Integer endIdx = stylesXml.indexOf('</w:style>', idx);
        if (startIdx < 0 || endIdx < 0)
            return out;
        String styleDef = stylesXml.substring(startIdx, endIdx);

        String color = extractAttr(styleDef, 'w:color', 'w:val');
        if (color != null && color != 'auto' && color.length() >= 6) {
            out.put('color', color);
        }
        String font = extractAttr(styleDef, 'w:rFonts', 'w:ascii');
        if (font == null)
            font = extractAttr(styleDef, 'w:rFonts', 'w:hAnsi');
        if (String.isNotBlank(font))
            out.put('fontFamily', font);
        String sz = extractAttr(styleDef, 'w:sz', 'w:val');
        if (sz != null && sz.isNumeric())
            out.put('fontSize', sz);
        if (isOoxmlOnOffElementTrue(styleDef, 'w:b'))
            out.put('bold', 'true');
        if (isOoxmlOnOffElementTrue(styleDef, 'w:i'))
            out.put('italic', 'true');
        return out;
    }

    // #751 — Blob.toPdf (Flying Saucer) has only three faces: sans-serif, serif and
    // monospace (see scripts/css-probe-fonts.apex). It recognises no named family, so
    // a Word font name always falls through to the generic that follows it. Ending
    // every Word font with `sans-serif` turned Times New Roman into Helvetica — serif
    // Word fonts must end with a serif generic instead.
    private static final Set<String> SERIF_WORD_FONTS = new Set<String>{
        'times new roman',
        'times',
        'georgia',
        'garamond',
        'cambria',
        'palatino',
        'palatino linotype',
        'book antiqua',
        'bookman old style',
        'century schoolbook',
        'constantia'
    };

    /**
     * #751 — the generic family to put after a Word font name: `Times,serif` for serif
     * fonts, `sans-serif` (the historical fallback) for everything else.
     */
    @TestVisible
    private static String wordFontFallback(String font) {
        return String.isNotBlank(font) && SERIF_WORD_FONTS.contains(font.trim().toLowerCase())
            ? 'Times,serif'
            : 'sans-serif';
    }

    /**
     * #751 — the document's default run font and size, as Word resolves them: the
     * <w:docDefaults><w:rPrDefault> values, overridden by the Normal style when it sets
     * its own. Returns keys fontFamily and fontSize (half-points), each only when known.
     * Theme-font defaults (w:asciiTheme) are skipped: the renderer does not resolve theme
     * fonts anywhere else either, so the body keeps its Arial default for them.
     */
    @TestVisible
    private static Map<String, String> resolveDocumentDefaultTextAttributes() {
        Map<String, String> out = new Map<String, String>();
        if (String.isNotBlank(stylesXml)) {
            String rPrDefault = extractElement(stylesXml, 'w:rPrDefault');
            if (String.isNotBlank(rPrDefault)) {
                String rFonts = extractElement(rPrDefault, 'w:rFonts');
                if (String.isNotBlank(rFonts) && !rFonts.contains('w:asciiTheme')) {
                    String font = extractAttr(rFonts, 'w:rFonts', 'w:ascii');
                    if (font == null) {
                        font = extractAttr(rFonts, 'w:rFonts', 'w:hAnsi');
                    }
                    if (String.isNotBlank(font)) {
                        out.put('fontFamily', font);
                    }
                }
                String sz = extractAttr(rPrDefault, 'w:sz', 'w:val');
                if (isUsableHalfPoints(sz)) {
                    out.put('fontSize', sz);
                }
            }
        }
        Map<String, String> normal = resolveStyleTextAttributes('Normal');
        if (normal.containsKey('fontFamily')) {
            out.put('fontFamily', normal.get('fontFamily'));
        }
        if (isUsableHalfPoints(normal.get('fontSize'))) {
            out.put('fontSize', normal.get('fontSize'));
        }
        return out;
    }

    // A w:sz value safe to turn into a body font size: digits only, short enough that
    // Integer.valueOf cannot overflow, and greater than zero.
    private static Boolean isUsableHalfPoints(String sz) {
        return sz != null && sz.isNumeric() && sz.length() <= 4 && Integer.valueOf(sz) > 0;
    }

    /**
     * Parses <w:rPr> into CSS style string.
     */
    private static String parseRunStyle(String rPr) {
        List<String> styles = new List<String>();

        // Resolve run-style reference first — inline attributes can still override below.
        String rStyleVal = extractAttr(rPr, 'w:rStyle', 'w:val');
        Map<String, String> styleAttrs = (rStyleVal != null)
            ? resolveStyleTextAttributes(rStyleVal)
            : new Map<String, String>();

        // Font: <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="David"/>
        // w:cs = Complex Script font (Hebrew, Arabic) — try this first for RTL content
        String font = extractAttr(rPr, 'w:rFonts', 'w:ascii');
        if (font == null) {
            font = extractAttr(rPr, 'w:rFonts', 'w:hAnsi');
        }
        if (font == null) {
            font = styleAttrs.get('fontFamily');
        }
        String fontCs = extractAttr(rPr, 'w:rFonts', 'w:cs');
        // RTL run detection: <w:rtl/> marks a run as right-to-left
        Boolean isRtlRun = isOoxmlOnOffElementTrue(rPr, 'w:rtl');
        if (isRtlRun && fontCs != null) {
            // Use complex script font for RTL runs, fall back to Arial Unicode MS
            styles.add('font-family:\'Arial Unicode MS\',\'' + fontCs.escapeHtml4() + '\',sans-serif');
        } else if (font != null) {
            styles.add('font-family:\'' + font.escapeHtml4() + '\',' + wordFontFallback(font));
        }

        // Font size: <w:sz w:val="24"/> (half-points)
        String sz = extractAttr(rPr, 'w:sz', 'w:val');
        if (sz != null && sz.isNumeric()) {
            Decimal ptSize = Integer.valueOf(sz) * HALF_POINTS_TO_PT;
            styles.add('font-size:' + ptSize + 'pt');
        }

        // Color: <w:color w:val="FF0000"/> or <w:color w:val="auto" w:themeColor="accent1"/>
        // Note: sanitizeCssToken() guards against a malformed DOCX value smuggling
        // `;` or `}` to escape the surrounding `style="..."`. Trust boundary is admin,
        // but preview HTML reaches the browser via LWC innerHTML, so we harden anyway.
        String color = extractAttr(rPr, 'w:color', 'w:val');
        if (color != null && color != 'auto' && color.length() >= 6) {
            styles.add('color:#' + sanitizeCssToken(color));
        } else if (color == 'auto' || color == null) {
            // Check for theme color — Word stores colors as theme references
            String themeColor = extractAttr(rPr, 'w:color', 'w:themeColor');
            if (themeColor != null) {
                String resolved = resolveThemeColor(themeColor);
                if (resolved != null) {
                    styles.add('color:#' + sanitizeCssToken(resolved));
                }
            } else if (styleAttrs.containsKey('color')) {
                // Fall back to the color defined on the referenced style (Heading 1 / custom style / etc)
                styles.add('color:#' + sanitizeCssToken(styleAttrs.get('color')));
            }
        }

        // Highlight: <w:highlight w:val="yellow"/>
        String highlight = extractAttr(rPr, 'w:highlight', 'w:val');
        if (highlight != null) {
            styles.add('background-color:' + sanitizeCssToken(highlight));
        }

        // Shading (different from highlight): <w:shd w:val="clear" w:fill="FFFF00"/>
        String shdFill = extractAttr(rPr, 'w:shd', 'w:fill');
        if (shdFill != null && shdFill != 'auto' && highlight == null) {
            styles.add('background-color:#' + sanitizeCssToken(shdFill));
        }

        // Letter spacing: <w:spacing w:val="20"/> (in twips)
        String letterSpacing = extractAttr(rPr, 'w:spacing', 'w:val');
        if (letterSpacing != null && letterSpacing.isNumeric()) {
            Integer lsVal = Integer.valueOf(letterSpacing);
            if (lsVal != 0) {
                styles.add('letter-spacing:' + twipsToPt(lsVal) + 'pt');
            }
        }

        return String.join(styles, ';');
    }

    /**
     * Processes a <w:tbl> element into an HTML <table>.
     */
    private static String processTable(String tblXml, Map<String, String> images) {
        // v1.97 — Default to authored construction, not forced full width. Tables
        // get their width from (in priority): explicit <w:tblW>, then the sum of
        // <w:tblGrid> columns, then the global CSS fallback. This stops the
        // renderer from silently stretching a narrow authored table to fill the
        // page. Inline style overrides the global `table { width: 100% }` rule
        // via CSS specificity.
        String tableStyle = 'border-collapse:collapse';
        Boolean tableWidthSet = false;
        // Interior grid borders (Word insideH/insideV) applied to cells; null = none.
        // Outer table borders (top/right/bottom/left) go on the <table> element.
        String cellInsideH = null;
        String cellInsideV = null;

        // Parse table properties
        String tblPr = extractElement(tblXml, 'w:tblPr');
        if (String.isNotBlank(tblPr)) {
            // Table width
            String tblW = extractAttr(tblPr, 'w:tblW', 'w:w');
            String tblWType = extractAttr(tblPr, 'w:tblW', 'w:type');
            if (tblWType == 'auto') {
                // Word's "auto" = shrink-wrap to sum of cell widths.
                tableStyle = 'border-collapse:collapse;width:auto';
                tableWidthSet = true;
            } else if (tblW != null && tblW.isNumeric() && Integer.valueOf(tblW) > 0) {
                if (tblWType == 'pct') {
                    // OOXML pct is in 50ths of a percent. setScale avoids Decimal's
                    // scientific-notation toString (e.g. 50.0 → "5E+1") in CSS output.
                    Decimal pct = (Integer.valueOf(tblW) / 50.0).setScale(2);
                    tableStyle = 'border-collapse:collapse;width:' + pct + '%';
                    tableWidthSet = true;
                } else if (tblWType == 'dxa' || tblWType == null) {
                    Decimal pt = twipsToPt(Integer.valueOf(tblW)).setScale(2);
                    tableStyle = 'border-collapse:collapse;width:' + pt + 'pt';
                    tableWidthSet = true;
                }
            }

            // Table borders — translate each authored side faithfully. An explicit
            // <w:tblBorders> overrides the named style. Outer sides (top/right/bottom/
            // left) go on the <table>; insideH/insideV become the cells' horizontal/
            // vertical grid lines. A partial border (e.g. a footer with top-only and
            // everything else "none") therefore renders exactly as authored — a single
            // top rule — instead of the old forced full black box.
            String bTop = null;
            String bBottom = null;
            String bLeft = null;
            String bRight = null;
            if (tblPr.contains('<w:tblBorders')) {
                String tblBdr = extractElement(tblPr, 'w:tblBorders');
                if (String.isNotBlank(tblBdr)) {
                    bTop = parseBorderSide(tblBdr, 'w:top');
                    bBottom = parseBorderSide(tblBdr, 'w:bottom');
                    bLeft = parseBorderSide(tblBdr, 'w:left');
                    bRight = parseBorderSide(tblBdr, 'w:right');
                    cellInsideH = parseBorderSide(tblBdr, 'w:insideH');
                    cellInsideV = parseBorderSide(tblBdr, 'w:insideV');
                }
            } else if (tblPr.contains('w:tblStyle')) {
                // Named style (e.g. TableGrid) — resolve to one border and apply it to
                // every side, matching how Word draws the style's default full grid.
                String styleVal = extractAttr(tblPr, 'w:tblStyle', 'w:val');
                if (styleVal != null) {
                    String resolvedBorder = resolveTableStyleBorder(styleVal);
                    if (resolvedBorder != null) {
                        bTop = resolvedBorder;
                        bBottom = resolvedBorder;
                        bLeft = resolvedBorder;
                        bRight = resolvedBorder;
                        cellInsideH = resolvedBorder;
                        cellInsideV = resolvedBorder;
                    }
                }
            }
            if (bTop != null) {
                tableStyle += ';border-top:' + bTop;
            }
            if (bRight != null) {
                tableStyle += ';border-right:' + bRight;
            }
            if (bBottom != null) {
                tableStyle += ';border-bottom:' + bBottom;
            }
            if (bLeft != null) {
                tableStyle += ';border-left:' + bLeft;
            }

            // RTL table: cells reversed manually in processTableRow

            // Table alignment
            String tblJc = extractAttr(tblPr, 'w:jc', 'w:val');
            if (tblJc == 'center') {
                tableStyle += ';margin-left:auto;margin-right:auto';
            } else if (tblJc == 'right' || tblJc == 'end') {
                tableStyle += ';margin-left:auto';
            }

            // Table cell margins (default padding for all cells)
            String tblCellMar = extractElement(tblPr, 'w:tblCellMar');
            if (String.isNotBlank(tblCellMar)) {
                String leftMar = extractAttr(tblCellMar, 'w:left', 'w:w');
                if (leftMar == null) {
                    leftMar = extractAttr(tblCellMar, 'w:start', 'w:w');
                }
                String rightMar = extractAttr(tblCellMar, 'w:right', 'w:w');
                if (rightMar == null) {
                    rightMar = extractAttr(tblCellMar, 'w:end', 'w:w');
                }
                // These values will be used on cells; for now they affect the table-level default
            }
        }

        // RTL table: reverse cell order manually
        Boolean isBidiVisual = String.isNotBlank(tblPr) && isOoxmlOnOffElementTrue(tblPr, 'w:bidiVisual');

        // <colgroup> emission from <w:tblGrid>. Without this, Flying Saucer's
        // default table-layout:auto sizes columns from cell content — so visually
        // identical tables render with different column widths when some have
        // empty cells (the empty columns collapse and their width is redistributed
        // to filled neighbors, typically the description column). Pinning widths
        // from the grid declaration + forcing fixed layout makes column widths
        // depend on the authored grid rather than the iteration data.
        //
        // Widths are emitted as PERCENTAGES of the grid total, not absolute pt.
        // Absolute pt widths in <col> elements override the table's width:100%
        // constraint in Flying Saucer — a grid total wider than the printable
        // page area then overflows the right margin (clipping the last columns).
        // Percentages preserve the authored column proportions and always fit
        // within the table's width, regardless of whether the source grid sum
        // is narrower, equal to, or wider than the printable area.
        String colGroupHtml = '';
        String tblGrid = extractElement(tblXml, 'w:tblGrid');
        if (String.isNotBlank(tblGrid)) {
            List<Integer> rawWidths = new List<Integer>();
            Integer totalTwips = 0;
            Boolean anyExplicit = false;
            Integer gcCursor = 0;
            while (gcCursor < tblGrid.length()) {
                Integer gcStart = tblGrid.indexOf('<w:gridCol', gcCursor);
                if (gcStart == -1) {
                    break;
                }
                Integer gcEnd = tblGrid.indexOf('/>', gcStart);
                if (gcEnd == -1) {
                    gcEnd = tblGrid.indexOf('>', gcStart);
                }
                if (gcEnd == -1) {
                    break;
                }
                String gcElem = tblGrid.substring(gcStart, gcEnd + 2);
                String wAttr = extractAttr(gcElem, 'w:gridCol', 'w:w');
                if (wAttr != null && wAttr.isNumeric() && Integer.valueOf(wAttr) > 0) {
                    Integer twips = Integer.valueOf(wAttr);
                    rawWidths.add(twips);
                    totalTwips += twips;
                    anyExplicit = true;
                } else {
                    rawWidths.add(0);
                }
                gcCursor = gcEnd + 2;
            }
            if (anyExplicit && totalTwips > 0 && !rawWidths.isEmpty()) {
                List<String> cols = new List<String>();
                for (Integer w : rawWidths) {
                    if (w > 0) {
                        Decimal pct = (Decimal.valueOf(w) / Decimal.valueOf(totalTwips) * 100).setScale(2);
                        cols.add('<col style="width:' + pct + '%"/>');
                    } else {
                        cols.add('<col/>');
                    }
                }
                colGroupHtml = '<colgroup>' + String.join(cols, '') + '</colgroup>';
                tableStyle += ';table-layout:fixed';
                // v1.97 — when no explicit <w:tblW> was set, take the sum of the
                // grid as the authored intent. Without this, the global stylesheet
                // `table { width: 100% }` stretches narrow tables to fill the page.
                // If the auto-derived width exceeds the page content area, fall
                // through to the global 100% rule so the table fits the printable
                // area (matches Word's behavior — Word silently shrinks tables that
                // would overflow). Cap reference is the default Letter content area
                // (6.5in = 468pt at 1in margins); narrower margins are still safe
                // because explicit dxa/pct widths bypass this branch entirely.
                if (!tableWidthSet) {
                    Decimal pt = twipsToPt(totalTwips).setScale(2);
                    if (pt <= 468) {
                        tableStyle += ';width:' + pt + 'pt';
                        tableWidthSet = true;
                    }
                }
            }
        }

        // Process rows. Rows flagged as repeat-headers — Word's <w:tblHeader/>, which the
        // {RepeatHeader} marker also sets in a pre-merge pass — are grouped into a single
        // <thead> so Flying Saucer repeats them at the top of every page the table spans.
        String headerRows = '';
        String bodyRows = '';
        Integer cursor = 0;
        Integer rowIndex = 0;
        Map<String, Integer> verticalMergeRowspans = calculateVerticalMergeRowspans(tblXml);
        Set<String> verticalMergeContinuationCells = calculateVerticalMergeContinuationCells(tblXml);
        while (cursor < tblXml.length()) {
            Integer trStart = tblXml.indexOf('<w:tr', cursor);
            if (trStart == -1) {
                break;
            }

            Integer trEnd = findClosingTag(tblXml, trStart, 'w:tr');
            if (trEnd == -1) {
                break;
            }

            String rowXml = tblXml.substring(trStart, trEnd);
            String rowHtml = processTableRow(
                rowXml,
                images,
                tblPr,
                cellInsideH,
                cellInsideV,
                isBidiVisual,
                verticalMergeRowspans,
                verticalMergeContinuationCells,
                rowIndex
            );
            if (rowIsHeader(rowXml)) {
                headerRows += rowHtml;
            } else {
                bodyRows += rowHtml;
            }
            rowIndex++;
            cursor = trEnd;
        }
        String rows = bodyRows;
        if (String.isNotBlank(headerRows)) {
            rows = '<thead>' + headerRows + '</thead>' + bodyRows;
        }

        return '<table style="' + tableStyle + '">' + colGroupHtml + rows + '</table>';
    }

    /**
     * True when a <w:tr> is a repeat-header row (carries <w:tblHeader/>). Uses the
     * direct-child guard from issue #49: <w:trPr> is the first child of a row, so a
     * <w:trPr> appearing only AFTER the first <w:tc> belongs to a NESTED row and must
     * not flag the outer row. The {RepeatHeader} pre-merge pass injects <w:tblHeader/>,
     * so authoring that marker routes through this same detection.
     */
    private static Boolean rowIsHeader(String trXml) {
        Integer trPrIdx = trXml.indexOf('<w:trPr');
        if (trPrIdx == -1) {
            return false;
        }
        Integer firstTcIdx = trXml.indexOf('<w:tc');
        if (firstTcIdx != -1 && trPrIdx >= firstTcIdx) {
            return false;
        }
        String trPr = extractElement(trXml, 'w:trPr');
        return String.isNotBlank(trPr) && isOoxmlOnOffElementTrue(trPr, 'w:tblHeader');
    }

    /**
     * Processes a <w:tr> element into an HTML <tr>. cellInsideH/cellInsideV are the
     * authored interior grid borders (Word insideH/insideV), applied to cells that
     * don't declare their own <w:tcBorders>; null means no interior border.
     */
    private static String processTableRow(
        String trXml,
        Map<String, String> images,
        String tblPr,
        String cellInsideH,
        String cellInsideV,
        Boolean isBidiVisual,
        Map<String, Integer> verticalMergeRowspans,
        Set<String> verticalMergeContinuationCells,
        Integer rowIndex
    ) {
        Integer cursor = 0;
        Integer cellIndex = 0;

        Boolean isHeader = rowIsHeader(trXml);

        List<String> cellList = new List<String>();
        while (cursor < trXml.length()) {
            Integer tcStart = trXml.indexOf('<w:tc', cursor);
            if (tcStart == -1) {
                break;
            }

            Integer tcEnd = findClosingTag(trXml, tcStart, 'w:tc');
            if (tcEnd == -1) {
                break;
            }

            String cellKey = rowIndex + ':' + cellIndex;
            if (!verticalMergeContinuationCells.contains(cellKey)) {
                Integer rowspan = verticalMergeRowspans.containsKey(cellKey) ? verticalMergeRowspans.get(cellKey) : 0;
                cellList.add(
                    processTableCell(
                        trXml.substring(tcStart, tcEnd),
                        images,
                        tblPr,
                        cellInsideH,
                        cellInsideV,
                        isHeader,
                        rowspan
                    )
                );
            }
            cellIndex++;
            cursor = tcEnd;
        }

        // RTL table: reverse cell order so rightmost column appears first in HTML
        if (isBidiVisual) {
            List<String> reversed = new List<String>();
            for (Integer i = cellList.size() - 1; i >= 0; i--) {
                reversed.add(cellList[i]);
            }
            cellList = reversed;
        }

        return '<tr>' + String.join(cellList, '') + '</tr>';
    }

    private static Map<String, Integer> calculateVerticalMergeRowspans(String tblXml) {
        Map<String, Integer> rowspans = new Map<String, Integer>();
        List<String> rows = extractDirectTableRows(tblXml);
        for (Integer rowIndex = 0; rowIndex < rows.size(); rowIndex++) {
            List<String> cells = extractDirectTableCells(rows[rowIndex]);
            for (Integer cellIndex = 0; cellIndex < cells.size(); cellIndex++) {
                String tcPr = extractDirectTableCellProperties(cells[cellIndex]);
                if (!isVerticalMergeRestart(tcPr)) {
                    continue;
                }
                Integer span = 1;
                for (Integer nextRowIndex = rowIndex + 1; nextRowIndex < rows.size(); nextRowIndex++) {
                    List<String> nextCells = extractDirectTableCells(rows[nextRowIndex]);
                    if (cellIndex >= nextCells.size()) {
                        break;
                    }
                    String nextTcPr = extractDirectTableCellProperties(nextCells[cellIndex]);
                    if (!isVerticalMergeContinuation(nextTcPr)) {
                        break;
                    }
                    span++;
                }
                if (span > 1) {
                    rowspans.put(rowIndex + ':' + cellIndex, span);
                }
            }
        }
        return rowspans;
    }

    private static Set<String> calculateVerticalMergeContinuationCells(String tblXml) {
        Set<String> cellsToSkip = new Set<String>();
        List<String> rows = extractDirectTableRows(tblXml);
        for (Integer rowIndex = 0; rowIndex < rows.size(); rowIndex++) {
            List<String> cells = extractDirectTableCells(rows[rowIndex]);
            for (Integer cellIndex = 0; cellIndex < cells.size(); cellIndex++) {
                String tcPr = extractDirectTableCellProperties(cells[cellIndex]);
                if (isVerticalMergeContinuation(tcPr)) {
                    cellsToSkip.add(rowIndex + ':' + cellIndex);
                }
            }
        }
        return cellsToSkip;
    }

    private static List<String> extractDirectTableRows(String tblXml) {
        List<String> rows = new List<String>();
        Integer cursor = 0;
        while (cursor < tblXml.length()) {
            Integer trStart = tblXml.indexOf('<w:tr', cursor);
            if (trStart == -1) {
                break;
            }
            Integer trEnd = findClosingTag(tblXml, trStart, 'w:tr');
            if (trEnd == -1) {
                break;
            }
            rows.add(tblXml.substring(trStart, trEnd));
            cursor = trEnd;
        }
        return rows;
    }

    private static List<String> extractDirectTableCells(String trXml) {
        List<String> cells = new List<String>();
        Integer cursor = 0;
        while (cursor < trXml.length()) {
            Integer tcStart = trXml.indexOf('<w:tc', cursor);
            if (tcStart == -1) {
                break;
            }
            Integer tcEnd = findClosingTag(trXml, tcStart, 'w:tc');
            if (tcEnd == -1) {
                break;
            }
            cells.add(trXml.substring(tcStart, tcEnd));
            cursor = tcEnd;
        }
        return cells;
    }

    private static String extractDirectTableCellProperties(String tcXml) {
        String tcPr = null;
        Integer tcPrIdx = tcXml.indexOf('<w:tcPr');
        if (tcPrIdx != -1) {
            Integer firstChildIdx = -1;
            Integer pIdx = tcXml.indexOf('<w:p');
            Integer tblIdx = tcXml.indexOf('<w:tbl');
            if (pIdx != -1) {
                firstChildIdx = pIdx;
            }
            if (tblIdx != -1 && (firstChildIdx == -1 || tblIdx < firstChildIdx)) {
                firstChildIdx = tblIdx;
            }
            if (firstChildIdx == -1 || tcPrIdx < firstChildIdx) {
                tcPr = extractElement(tcXml, 'w:tcPr');
            }
        }
        return tcPr;
    }

    private static Boolean isVerticalMergeRestart(String tcPr) {
        if (String.isBlank(tcPr) || !tcPr.contains('<w:vMerge')) {
            return false;
        }
        String val = extractAttr(tcPr, 'w:vMerge', 'w:val');
        return val == 'restart';
    }

    private static Boolean isVerticalMergeContinuation(String tcPr) {
        if (String.isBlank(tcPr) || !tcPr.contains('<w:vMerge')) {
            return false;
        }
        String val = extractAttr(tcPr, 'w:vMerge', 'w:val');
        return String.isBlank(val) || val == 'continue';
    }

    /**
     * #246 — maps an OOXML <w:vAlign w:val="..."> value onto a legal CSS
     * `vertical-align` keyword for a table cell.
     *
     * Word uses top | center | bottom | both; CSS 2.1 table cells accept
     * top | middle | bottom. The mismatch on "center" is the whole point of this
     * method — see the call site. Returns null for anything unrecognized so the
     * stylesheet default applies rather than an invalid declaration.
     */
    @TestVisible
    private static String toCssVerticalAlign(String wordVAlign) {
        if (String.isBlank(wordVAlign)) {
            return null;
        }
        String v = wordVAlign.trim().toLowerCase();
        if (v == 'top') {
            return 'top';
        }
        // "both" is Word's vertically-justified setting; middle is the closest
        // thing CSS 2.1 can express.
        if (v == 'center' || v == 'middle' || v == 'both') {
            return 'middle';
        }
        if (v == 'bottom') {
            return 'bottom';
        }
        return null;
    }

    /**
     * Processes a <w:tc> element into an HTML <td> or <th>.
     */
    private static String processTableCell(
        String tcXml,
        Map<String, String> images,
        String tblPr,
        String cellInsideH,
        String cellInsideV,
        Boolean isHeader,
        Integer rowspan
    ) {
        List<String> styles = new List<String>();
        Integer colspan = 0;

        // Cell properties. Same direct-child guard as processTableRow (issue #49):
        // when a cell contains a nested table, the inner cells' <w:tcPr> would
        // otherwise be returned by the naive extractElement. <w:tcPr> is always the
        // first child of <w:tc>, so a tcPr position after the first <w:p or <w:tbl
        // belongs to a nested cell.
        String tcPr = null;
        Integer tcPrIdx = tcXml.indexOf('<w:tcPr');
        if (tcPrIdx != -1) {
            Integer firstChildIdx = -1;
            Integer pIdx = tcXml.indexOf('<w:p');
            Integer tblIdx = tcXml.indexOf('<w:tbl');
            if (pIdx != -1) {
                firstChildIdx = pIdx;
            }
            if (tblIdx != -1 && (firstChildIdx == -1 || tblIdx < firstChildIdx)) {
                firstChildIdx = tblIdx;
            }
            if (firstChildIdx == -1 || tcPrIdx < firstChildIdx) {
                tcPr = extractElement(tcXml, 'w:tcPr');
            }
        }
        if (String.isNotBlank(tcPr)) {
            // Cell width: <w:tcW w:w="2880" w:type="dxa"/>
            String tcW = extractAttr(tcPr, 'w:tcW', 'w:w');
            String tcWType = extractAttr(tcPr, 'w:tcW', 'w:type');
            if (tcW != null && tcW.isNumeric()) {
                if (tcWType == 'pct') {
                    Decimal pct = Integer.valueOf(tcW) / 50.0;
                    styles.add('width:' + pct + '%');
                } else {
                    // dxa = twips
                    styles.add('width:' + twipsToPt(Integer.valueOf(tcW)) + 'pt');
                }
            }

            // Shading: <w:shd w:val="clear" w:fill="E2EFDA"/>
            String fill = extractAttr(tcPr, 'w:shd', 'w:fill');
            if (fill != null && fill != 'auto') {
                styles.add('background-color:#' + sanitizeCssToken(fill));
            }

            // Vertical alignment: <w:vAlign w:val="center"/>
            //
            // #246 — Word's vocabulary is top | center | bottom | both, but CSS
            // vertical-align on a table cell accepts top | middle | bottom. Emitting
            // Word's "center" verbatim produced `vertical-align:center`, which is
            // INVALID CSS — Flying Saucer dropped the declaration and the cell fell back
            // to the stylesheet default of `top`. Every centre-aligned Word cell has been
            // silently rendering top-aligned. Translate instead of passing through.
            String vAlign = extractAttr(tcPr, 'w:vAlign', 'w:val');
            if (vAlign != null) {
                String cssVAlign = toCssVerticalAlign(vAlign);
                if (cssVAlign != null) {
                    styles.add('vertical-align:' + cssVAlign);
                }
            }

            // Cell-specific borders: <w:tcBorders> override; otherwise inherit the
            // table's interior grid borders (insideH → top/bottom, insideV → left/right).
            String tcBdr = tcPr.contains('<w:tcBorders') ? extractElement(tcPr, 'w:tcBorders') : null;
            if (String.isNotBlank(tcBdr)) {
                addBorderStyles(styles, tcBdr);
            } else {
                addInteriorBorders(styles, cellInsideH, cellInsideV);
            }

            // Column span: <w:gridSpan w:val="2"/>
            String gridSpan = extractAttr(tcPr, 'w:gridSpan', 'w:val');
            if (gridSpan != null && gridSpan.isNumeric()) {
                colspan = Integer.valueOf(gridSpan);
            }

            // Cell padding: <w:tcMar>
            // Cell padding: <w:tcMar>
            String tcMar = tcPr.contains('<w:tcMar') ? extractElement(tcPr, 'w:tcMar') : null;
            if (String.isNotBlank(tcMar)) {
                addCellPaddingStyles(styles, tcMar);
            }
        } else {
            addInteriorBorders(styles, cellInsideH, cellInsideV);
        }

        // Process cell content (paragraphs)
        String content = processBodyContent(tcXml, images);

        String styleStr = String.join(styles, ';');
        String tag = isHeader ? 'th' : 'td';
        String attrs = '';
        if (String.isNotBlank(styleStr)) {
            attrs += ' style="' + styleStr + '"';
        }
        if (colspan > 1) {
            attrs += ' colspan="' + colspan + '"';
        }
        if (rowspan != null && rowspan > 1) {
            attrs += ' rowspan="' + rowspan + '"';
        }

        return '<' + tag + attrs + '>' + content + '</' + tag + '>';
    }

    /**
     * Adds border CSS styles from a tcBorders element.
     */
    /**
     * Resolves a table style name to its border CSS by looking it up in stylesXml.
     * Returns a CSS border shorthand (e.g., "0.5pt solid #000") or null if not found.
     */
    /**
     * Calculates the usable content height from page dimensions in w:sectPr.
     * Parses pgSz (page height) and pgMar (top + bottom margins) from the XML.
     * Returns a CSS length value (e.g., "8.8in").
     */
    /**
     * Parses page dimensions from w:sectPr and returns usable content height.
     */
    private static String calculatePageContentHeight(String xml) {
        Map<String, Decimal> dims = parsePageDimensions(xml);
        Decimal usable = dims.get('contentHeight');
        return usable.setScale(1, System.RoundingMode.DOWN) + 'in';
    }

    /**
     * Parses page dimensions from w:sectPr. Returns map with keys:
     * pageWidth, pageHeight, marginTop, marginRight, marginBottom, marginLeft,
     * contentHeight, contentWidth (all in inches).
     */
    private static Map<String, Decimal> parsePageDimensions(String xml) {
        Map<String, Decimal> dims = new Map<String, Decimal>();
        // Defaults: Letter, 1in margins
        Integer pgW = 12240;
        Integer pgH = 15840;
        Integer mTop = 1440;
        Integer mRight = 1440;
        Integer mBottom = 1440;
        Integer mLeft = 1440;

        // 1.68 — admin override path. When orientationOverride OR pageSizeOverride
        // is set, resolve canonical dimensions from the (size × orientation) matrix
        // and skip parsing source pgSz/pgMar entirely. This is the source of truth
        // when admins set Page_Size__c / Page_Orientation__c on the template — DOCX
        // page dims are often stale or carry old margins from the author's tool.
        if (String.isNotBlank(orientationOverride) || String.isNotBlank(pageSizeOverride)) {
            Boolean isLandscape = 'Landscape'.equalsIgnoreCase(orientationOverride);
            String size = String.isNotBlank(pageSizeOverride) ? pageSizeOverride : 'Letter';
            // Portrait twips for each size (W, H)
            Integer portraitW;
            Integer portraitH;
            if ('Legal'.equalsIgnoreCase(size)) {
                portraitW = 12240;
                portraitH = 20160; // 8.5 x 14 in
            } else if ('A4'.equalsIgnoreCase(size)) {
                portraitW = 11906;
                portraitH = 16838; // 210 x 297 mm
            } else {
                portraitW = 12240;
                portraitH = 15840; // Letter 8.5 x 11 in
            }
            if (isLandscape) {
                pgW = portraitH;
                pgH = portraitW;
            } else {
                pgW = portraitW;
                pgH = portraitH;
            }
            // Resolve margins: preset → custom string → size-appropriate default
            // Special case: 'FromSource' parses <w:pgMar> from the source DOCX so
            // the admin keeps their authored margins while we still flip page dims.
            // Falls back to size-default if pgMar can't be parsed (HTML templates,
            // non-DOCX source, missing tag).
            if ('FromSource'.equalsIgnoreCase(marginsOverride)) {
                Integer[] sourceMargins = readSourceMargins(xml);
                if (sourceMargins != null) {
                    mTop = sourceMargins[0];
                    mRight = sourceMargins[1];
                    mBottom = sourceMargins[2];
                    mLeft = sourceMargins[3];
                } else {
                    // No source margins available — use size-default
                    Integer m = isLandscape ? 720 : 1440;
                    mTop = m;
                    mRight = m;
                    mBottom = m;
                    mLeft = m;
                }
            } else {
                Integer[] resolvedMargins = resolveMarginsForOverride(size, isLandscape);
                mTop = resolvedMargins[0];
                mRight = resolvedMargins[1];
                mBottom = resolvedMargins[2];
                mLeft = resolvedMargins[3];
            }
            return finalizePageDims(dims, pgW, pgH, mTop, mRight, mBottom, mLeft);
        }

        if (String.isNotBlank(xml) && xml.contains('<w:pgSz')) {
            try {
                String val;
                val = extractAttr(xml, 'w:pgSz', 'w:w');
                if (val != null && val.isNumeric()) {
                    pgW = Integer.valueOf(val);
                }
                val = extractAttr(xml, 'w:pgSz', 'w:h');
                if (val != null && val.isNumeric()) {
                    pgH = Integer.valueOf(val);
                }
                val = extractAttr(xml, 'w:pgMar', 'w:top');
                if (val != null && Pattern.matches('-?\\d+', val)) {
                    mTop = Math.abs(Integer.valueOf(val));
                }
                val = extractAttr(xml, 'w:pgMar', 'w:right');
                if (val != null && Pattern.matches('-?\\d+', val)) {
                    mRight = Math.abs(Integer.valueOf(val));
                }
                val = extractAttr(xml, 'w:pgMar', 'w:bottom');
                if (val != null && Pattern.matches('-?\\d+', val)) {
                    mBottom = Math.abs(Integer.valueOf(val));
                }
                val = extractAttr(xml, 'w:pgMar', 'w:left');
                if (val != null && Pattern.matches('-?\\d+', val)) {
                    mLeft = Math.abs(Integer.valueOf(val));
                }
            } catch (Exception e) {
                // Intentionally swallowed — page dimension parsing failed, using defaults
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
            }
        }

        return finalizePageDims(dims, pgW, pgH, mTop, mRight, mBottom, mLeft);
    }

    /** Shared finalization for parsePageDimensions — assembles the inch-converted map. */
    private static Map<String, Decimal> finalizePageDims(
        Map<String, Decimal> dims,
        Integer pgW,
        Integer pgH,
        Integer mTop,
        Integer mRight,
        Integer mBottom,
        Integer mLeft
    ) {
        dims.put('pageWidth', pgW / 1440.0);
        dims.put('pageHeight', pgH / 1440.0);
        dims.put('marginTop', mTop / 1440.0);
        dims.put('marginRight', mRight / 1440.0);
        dims.put('marginBottom', mBottom / 1440.0);
        dims.put('marginLeft', mLeft / 1440.0);
        dims.put('contentHeight', (pgH - mTop - mBottom - 288) / 1440.0);
        dims.put('contentWidth', (pgW - mLeft - mRight) / 1440.0);
        return dims;
    }

    /**
     * Word does not make the body margin flow around the header; authors reserve
     * that space with pgMar top/bottom. Flying Saucer renders running headers in
     * page margin boxes, so tall Word headers overlap body text unless we expand
     * the PDF margin box to fit the authored header/footer content.
     */
    private class FirstPageChromeReservation {
        Boolean hasOverrides = false;
        Decimal marginTop;
        Decimal marginBottom;
    }

    private static final Decimal CHROME_OVERLAP_TOLERANCE_IN = 0.08;
    private static final Decimal HEADER_BODY_CLEARANCE_IN = 0.35;

    private static FirstPageChromeReservation reserveSpaceForHeaderFooter(
        Map<String, Decimal> dims,
        String documentXml,
        String headerXml,
        String footerXml,
        String headerFirstXml,
        String footerFirstXml,
        Boolean hasTitlePage
    ) {
        FirstPageChromeReservation first = new FirstPageChromeReservation();
        if (dims == null || String.isBlank(documentXml)) {
            return first;
        }
        Decimal baseTop = dims.containsKey('marginTop') ? dims.get('marginTop') : 1;
        Decimal baseBottom = dims.containsKey('marginBottom') ? dims.get('marginBottom') : 1;
        Decimal headerDistance = readPageDistanceInches(documentXml, 'w:header', 0.5);
        Decimal headerHeight = estimateDocxFragmentHeightInches(headerXml);
        Decimal footerHeight = estimateDocxFragmentHeightInches(footerXml);

        if (headerHeight > 0 && dims.containsKey('marginTop')) {
            dims.put('marginTop', headerDistance + headerHeight + HEADER_BODY_CLEARANCE_IN);
        }
        if (footerHeight > 0 && dims.containsKey('marginBottom')) {
            Decimal neededBottom = footerHeight;
            if (neededBottom > baseBottom + CHROME_OVERLAP_TOLERANCE_IN) {
                dims.put('marginBottom', neededBottom);
            }
        }
        first.marginTop = dims.containsKey('marginTop') ? dims.get('marginTop') : baseTop;
        first.marginBottom = dims.containsKey('marginBottom') ? dims.get('marginBottom') : baseBottom;
        if (hasTitlePage == true) {
            Decimal firstTop = baseTop;
            Decimal firstBottom = baseBottom;
            Decimal firstHeaderHeight = estimateDocxFragmentHeightInches(headerFirstXml);
            Decimal firstFooterHeight = estimateDocxFragmentHeightInches(footerFirstXml);
            if (firstHeaderHeight > 0) {
                firstTop = headerDistance + firstHeaderHeight + HEADER_BODY_CLEARANCE_IN;
            }
            if (firstFooterHeight > 0) {
                Decimal neededFirstBottom = firstFooterHeight;
                if (neededFirstBottom > baseBottom + CHROME_OVERLAP_TOLERANCE_IN) {
                    firstBottom = neededFirstBottom;
                }
            }
            first.marginTop = firstTop;
            first.marginBottom = firstBottom;
            first.hasOverrides = firstTop != dims.get('marginTop') || firstBottom != dims.get('marginBottom');
        }
        if (dims.containsKey('pageHeight') && dims.containsKey('marginTop') && dims.containsKey('marginBottom')) {
            dims.put('contentHeight', dims.get('pageHeight') - dims.get('marginTop') - dims.get('marginBottom') - 0.2);
        }
        return first;
    }

    private static String trimEmptyChromeParagraphs(String html) {
        if (String.isBlank(html)) {
            return html;
        }
        String emptyParagraph = '<p[^>]*>\\s*(?:&nbsp;|&#160;|\\u00A0)?\\s*</p>';
        html = html.replaceAll('(?is)^(?:\\s*' + emptyParagraph + '\\s*)+', '');
        html = html.replaceAll('(?is)(?:\\s*' + emptyParagraph + '\\s*)+$', '');
        return html;
    }

    private static Decimal readPageDistanceInches(String xml, String attrName, Decimal fallbackInches) {
        String val = extractAttr(xml, 'w:pgMar', attrName);
        if (val == null || !Pattern.matches('-?\\d+', val)) {
            return fallbackInches;
        }
        return Math.abs(Integer.valueOf(val)) / 1440.0;
    }

    private static Decimal estimateDocxFragmentHeightInches(String xml) {
        if (String.isBlank(xml)) {
            return 0;
        }
        return estimateDocxBlockHeightInches(xml);
    }

    private static Decimal estimateDocxBlockHeightInches(String xml) {
        if (String.isBlank(xml)) {
            return 0;
        }
        Decimal height = 0;
        Integer cursor = 0;
        while (cursor < xml.length()) {
            Integer pStart = xml.indexOf('<w:p', cursor);
            Integer tblStart = xml.indexOf('<w:tbl', cursor);
            if (pStart == -1 && tblStart == -1) {
                break;
            }
            if (tblStart != -1 && (pStart == -1 || tblStart < pStart)) {
                Integer tblEnd = findClosingTag(xml, tblStart, 'w:tbl');
                if (tblEnd == -1) {
                    break;
                }
                height += estimateDocxTableHeightInches(xml.substring(tblStart, tblEnd));
                cursor = tblEnd;
                continue;
            }
            Integer pOpenEnd = xml.indexOf('>', pStart);
            Integer pEnd = xml.indexOf('</w:p>', pStart);
            if (pOpenEnd == -1 || pEnd == -1) {
                break;
            }
            String pXml = xml.substring(pStart, pEnd + 6);
            Boolean hasVisibleContent =
                pXml.contains('<w:t') ||
                pXml.contains('<w:drawing') ||
                pXml.contains('<w:pict');
            if (hasVisibleContent) {
                Decimal runHeight = estimateParagraphRunHeightInches(pXml);
                Decimal objectHeight = estimateParagraphObjectHeightInches(pXml);
                Decimal spacing = readParagraphSpacingInches(pXml);
                height += Math.max(runHeight, objectHeight) + spacing;
            } else {
                Decimal spacingOnly = readParagraphSpacingInches(pXml);
                if (spacingOnly > 0) {
                    height += spacingOnly;
                }
            }
            cursor = pEnd + 6;
        }
        return height;
    }

    private static Decimal estimateDocxTableHeightInches(String tblXml) {
        Decimal height = 0;
        Integer cursor = 0;
        while (cursor < tblXml.length()) {
            Integer trStart = tblXml.indexOf('<w:tr', cursor);
            if (trStart == -1) {
                break;
            }
            Integer trEnd = findClosingTag(tblXml, trStart, 'w:tr');
            if (trEnd == -1) {
                break;
            }
            height += estimateDocxTableRowHeightInches(tblXml.substring(trStart, trEnd));
            cursor = trEnd;
        }
        return height;
    }

    private static Decimal estimateDocxTableRowHeightInches(String trXml) {
        Decimal rowHeight = 0;
        Integer cursor = 0;
        while (cursor < trXml.length()) {
            Integer tcStart = trXml.indexOf('<w:tc', cursor);
            if (tcStart == -1) {
                break;
            }
            Integer tcEnd = findClosingTag(trXml, tcStart, 'w:tc');
            if (tcEnd == -1) {
                break;
            }
            String tcXml = trXml.substring(tcStart, tcEnd);
            rowHeight = Math.max(
                rowHeight,
                estimateDocxBlockHeightInches(tcXml) + readCellVerticalPaddingInches(tcXml)
            );
            cursor = tcEnd;
        }
        if (rowHeight <= 0 && String.isNotBlank(trXml.replaceAll('(?is)<[^>]+>', '').trim())) {
            rowHeight = estimateParagraphRunHeightInches(trXml);
        }
        return rowHeight;
    }

    private static Decimal estimateParagraphRunHeightInches(String pXml) {
        Integer maxHalfPoints = null;
        Integer cursor = 0;
        while (cursor < pXml.length()) {
            Integer szStart = pXml.indexOf('<w:sz', cursor);
            if (szStart == -1) {
                break;
            }
            Integer szEnd = pXml.indexOf('>', szStart);
            if (szEnd == -1) {
                break;
            }
            String val = extractAttrFromTag(pXml.substring(szStart, szEnd), 'w:val');
            if (val != null && val.isNumeric()) {
                Integer halfPoints = Integer.valueOf(val);
                maxHalfPoints = maxHalfPoints == null ? halfPoints : Math.max(maxHalfPoints, halfPoints);
            }
            cursor = szEnd + 1;
        }
        if (maxHalfPoints == null) {
            maxHalfPoints = resolveReferencedStyleFontHalfPoints(pXml);
        }
        if (maxHalfPoints == null) {
            maxHalfPoints = 22;
        }
        Decimal points = maxHalfPoints / 2.0;
        return (points * 1.15) / 72.0;
    }

    private static Integer resolveReferencedStyleFontHalfPoints(String pXml) {
        List<String> styleIds = new List<String>();
        String rStyle = extractAttr(pXml, 'w:rStyle', 'w:val');
        if (String.isNotBlank(rStyle)) {
            styleIds.add(rStyle);
        }
        String pStyle = extractAttr(pXml, 'w:pStyle', 'w:val');
        if (String.isNotBlank(pStyle)) {
            styleIds.add(pStyle);
        }
        for (String styleId : styleIds) {
            Map<String, String> attrs = resolveStyleTextAttributes(styleId);
            String fontSize = attrs.get('fontSize');
            if (fontSize != null && fontSize.isNumeric()) {
                return Integer.valueOf(fontSize);
            }
        }
        return null;
    }

    private static Decimal readCellVerticalPaddingInches(String tcXml) {
        String tcPr = extractElement(tcXml, 'w:tcPr');
        String tcMar = String.isNotBlank(tcPr) && tcPr.contains('<w:tcMar') ? extractElement(tcPr, 'w:tcMar') : null;
        if (String.isBlank(tcMar)) {
            return 0;
        }
        Decimal padding = 0;
        String top = extractAttr(tcMar, 'w:top', 'w:w');
        String bottom = extractAttr(tcMar, 'w:bottom', 'w:w');
        if (top != null && Pattern.matches('-?\\d+', top)) {
            padding += Math.abs(Integer.valueOf(top)) / 1440.0;
        }
        if (bottom != null && Pattern.matches('-?\\d+', bottom)) {
            padding += Math.abs(Integer.valueOf(bottom)) / 1440.0;
        }
        return padding;
    }

    private static Decimal estimateParagraphObjectHeightInches(String pXml) {
        Decimal maxHeight = 0;
        Integer cursor = 0;
        while (cursor < pXml.length()) {
            Integer extentStart = pXml.indexOf('<wp:extent', cursor);
            if (extentStart == -1) {
                break;
            }
            Integer extentEnd = pXml.indexOf('>', extentStart);
            if (extentEnd == -1) {
                break;
            }
            String cy = extractAttrFromTag(pXml.substring(extentStart, extentEnd), 'cy');
            if (cy != null && cy.isNumeric()) {
                maxHeight = Math.max(maxHeight, Integer.valueOf(cy) / 914400.0);
            }
            cursor = extentEnd + 1;
        }
        return maxHeight;
    }

    private static Decimal readParagraphSpacingInches(String pXml) {
        Decimal spacing = 0;
        Integer spacingStart = pXml.indexOf('<w:spacing');
        if (spacingStart == -1) {
            return spacing;
        }
        Integer spacingEnd = pXml.indexOf('>', spacingStart);
        if (spacingEnd == -1) {
            return spacing;
        }
        String tag = pXml.substring(spacingStart, spacingEnd);
        String before = extractAttrFromTag(tag, 'w:before');
        String after = extractAttrFromTag(tag, 'w:after');
        if (before != null && Pattern.matches('-?\\d+', before)) {
            spacing += Math.abs(Integer.valueOf(before)) / 1440.0;
        }
        if (after != null && Pattern.matches('-?\\d+', after)) {
            spacing += Math.abs(Integer.valueOf(after)) / 1440.0;
        }
        return spacing;
    }

    /**
     * 1.68 — reads <w:pgMar> from the source DOCX XML (twips, T/R/B/L). Returns
     * null when the tag is missing or the document isn't DOCX (e.g. HTML body).
     * Used by the FromSource margins preset so admins can carry authored margins
     * forward while still using our canonical page-size dimensions.
     */
    private static Integer[] readSourceMargins(String xml) {
        if (String.isBlank(xml) || !xml.contains('<w:pgMar'))
            return null;
        try {
            String t = extractAttr(xml, 'w:pgMar', 'w:top');
            String r = extractAttr(xml, 'w:pgMar', 'w:right');
            String b = extractAttr(xml, 'w:pgMar', 'w:bottom');
            String l = extractAttr(xml, 'w:pgMar', 'w:left');
            if (t == null || r == null || b == null || l == null)
                return null;
            if (
                !Pattern.matches('-?\\d+', t) ||
                !Pattern.matches('-?\\d+', r) ||
                !Pattern.matches('-?\\d+', b) ||
                !Pattern.matches('-?\\d+', l)
            )
                return null;
            return new List<Integer>{
                Math.abs(Integer.valueOf(t)),
                Math.abs(Integer.valueOf(r)),
                Math.abs(Integer.valueOf(b)),
                Math.abs(Integer.valueOf(l))
            };
        } catch (Exception e) {
            return null;
        }
    }

    /**
     * 1.68 — resolves margins (in twips, T/R/B/L order) for the override path.
     * Preset takes priority: Narrow/Normal/Wide are uniform; Custom parses the
     * Custom_Margins__c string; Default falls back to size-appropriate defaults.
     * 1 inch = 1440 twips. A4 defaults: 2.54cm portrait / 1.27cm landscape.
     */
    private static Integer[] resolveMarginsForOverride(String size, Boolean isLandscape) {
        String preset = String.isNotBlank(marginsOverride) ? marginsOverride : 'Default';
        if ('Narrow'.equalsIgnoreCase(preset)) {
            return new List<Integer>{ 720, 720, 720, 720 };
        }
        if ('Normal'.equalsIgnoreCase(preset)) {
            return new List<Integer>{ 1440, 1440, 1440, 1440 };
        }
        if ('Wide'.equalsIgnoreCase(preset)) {
            return new List<Integer>{ 2160, 2160, 2160, 2160 };
        }
        if ('Custom'.equalsIgnoreCase(preset)) {
            Integer[] parsed = parseCustomMargins(customMarginsOverride);
            if (parsed != null)
                return parsed;
            // Fall through to default if parse failed
        }
        // Default for size — A4 uses metric defaults, Letter/Legal use 1in/0.5in
        if ('A4'.equalsIgnoreCase(size)) {
            // 2.54cm = 1.0in = 1440 twips ; 1.27cm = 0.5in = 720 twips
            Integer m = isLandscape ? 720 : 1440;
            return new List<Integer>{ m, m, m, m };
        }
        // Letter / Legal default
        Integer mm = isLandscape ? 720 : 1440;
        return new List<Integer>{ mm, mm, mm, mm };
    }

    /**
     * Parses Custom_Margins__c. Accepts "T,R,B,L" or "T R B L" in inches,
     * or a single value applied to all four sides. Returns twips array or null.
     */
    private static Integer[] parseCustomMargins(String raw) {
        if (String.isBlank(raw))
            return null;
        try {
            String cleaned = raw.replaceAll('\\s+', ' ').trim();
            List<String> parts;
            if (cleaned.contains(',')) {
                parts = cleaned.split('\\s*,\\s*');
            } else {
                parts = cleaned.split(' ');
            }
            if (parts.isEmpty())
                return null;
            Decimal t = Decimal.valueOf(parts[0].trim());
            Decimal r = parts.size() >= 2 ? Decimal.valueOf(parts[1].trim()) : t;
            Decimal b = parts.size() >= 3 ? Decimal.valueOf(parts[2].trim()) : t;
            Decimal l = parts.size() >= 4 ? Decimal.valueOf(parts[3].trim()) : r;
            // Clamp to sane range (0.1in - 3in) to prevent rendering disasters
            t = clampMargin(t);
            r = clampMargin(r);
            b = clampMargin(b);
            l = clampMargin(l);
            return new List<Integer>{
                (Integer) (t * 1440),
                (Integer) (r * 1440),
                (Integer) (b * 1440),
                (Integer) (l * 1440)
            };
        } catch (Exception e) {
            return null;
        }
    }

    private static Decimal clampMargin(Decimal v) {
        if (v < 0.1)
            return 0.1;
        if (v > 3.0)
            return 3.0;
        return v;
    }

    /**
     * Resolves default table cell padding from TableNormal style in stylesXml.
     * Returns CSS padding value (e.g., "0pt 5.4pt").
     */
    /**
     * Resolves Word field codes (PAGE, NUMPAGES, fldSimple) within paragraph XML.
     * Complex fields span multiple <w:r> elements:
     *   <w:r><w:fldChar w:fldCharType="begin"/></w:r>
     *   <w:r><w:instrText> PAGE </w:instrText></w:r>
     *   <w:r><w:fldChar w:fldCharType="separate"/></w:r>
     *   <w:r><w:t>1</w:t></w:r>  (cached value — discard)
     *   <w:r><w:fldChar w:fldCharType="end"/></w:r>
     * Replaces the entire field construct with a single run containing a CSS-driven span.
     * Flying Saucer resolves counter(page)/counter(pages) at PDF render time.
     */
    private static String resolveFieldCodes(String pXml) {
        // Handle <w:fldSimple w:instr="..."> wrappers first
        pXml = resolveFldSimple(pXml);

        // Handle complex field codes (fldChar begin/separate/end)
        if (!pXml.contains('<w:fldChar')) {
            return pXml;
        }

        String result = '';
        Integer cursor = 0;
        Boolean inField = false;
        Boolean inFieldResult = false;
        String fieldInstr = '';
        String fieldRpr = '';
        Integer fieldStartPos = -1;

        while (cursor < pXml.length()) {
            Integer nextFldChar = pXml.indexOf('<w:fldChar', cursor);
            Integer nextInstrText = pXml.indexOf('<w:instrText', cursor);

            if (nextFldChar == -1 && !inField) {
                result += pXml.substring(cursor);
                break;
            }

            if (!inField) {
                // Look for field begin
                if (nextFldChar == -1) {
                    result += pXml.substring(cursor);
                    break;
                }
                if (
                    pXml.indexOf('fldCharType="begin"', nextFldChar) != -1 &&
                    pXml.indexOf('fldCharType="begin"', nextFldChar) < pXml.indexOf('>', nextFldChar) + 1
                ) {
                    // Found field begin — find the enclosing run start
                    fieldStartPos = pXml.lastIndexOf('<w:r>', nextFldChar);
                    if (fieldStartPos == -1) {
                        fieldStartPos = pXml.lastIndexOf('<w:r ', nextFldChar);
                    }
                    if (fieldStartPos == -1 || fieldStartPos < cursor) {
                        fieldStartPos = nextFldChar;
                    }
                    result += pXml.substring(cursor, fieldStartPos);
                    inField = true;
                    inFieldResult = false;
                    fieldInstr = '';
                    // Capture <w:rPr> from the begin run so page number spans preserve font size
                    fieldRpr = '';
                    Integer rprStart = pXml.indexOf('<w:rPr>', fieldStartPos);
                    if (rprStart != -1 && rprStart < nextFldChar) {
                        Integer rprEnd = pXml.indexOf('</w:rPr>', rprStart);
                        if (rprEnd != -1 && rprEnd < nextFldChar) {
                            fieldRpr = pXml.substring(rprStart, rprEnd + 8);
                        }
                    }
                    // Skip past this fldChar tag
                    Integer tagEnd = pXml.indexOf('>', nextFldChar);
                    cursor = (tagEnd != -1) ? tagEnd + 1 : nextFldChar + 1;
                } else {
                    // Not a begin — pass through
                    Integer tagEnd = pXml.indexOf('>', nextFldChar);
                    result += pXml.substring(cursor, (tagEnd != -1) ? tagEnd + 1 : nextFldChar + 1);
                    cursor = (tagEnd != -1) ? tagEnd + 1 : nextFldChar + 1;
                }
            } else {
                // Inside a field — look for instrText, separate, or end
                if (nextInstrText != -1 && (nextFldChar == -1 || nextInstrText < nextFldChar)) {
                    // Capture instruction text
                    Integer tagEnd = pXml.indexOf('>', nextInstrText);
                    if (tagEnd != -1) {
                        Integer closeInstr = pXml.indexOf('</w:instrText>', tagEnd);
                        if (closeInstr != -1) {
                            fieldInstr += pXml.substring(tagEnd + 1, closeInstr).trim().toUpperCase();
                            cursor = closeInstr + '</w:instrText>'.length();
                        } else {
                            cursor = tagEnd + 1;
                        }
                    } else {
                        cursor = nextInstrText + 1;
                    }
                } else if (nextFldChar != -1) {
                    Integer fldTagEnd = pXml.indexOf('>', nextFldChar);
                    String fldTag = (fldTagEnd != -1) ? pXml.substring(nextFldChar, fldTagEnd + 1) : '';

                    if (fldTag.contains('fldCharType="separate"')) {
                        inFieldResult = true;
                        cursor = (fldTagEnd != -1) ? fldTagEnd + 1 : nextFldChar + 1;
                    } else if (fldTag.contains('fldCharType="end"')) {
                        // Field complete — skip to end of enclosing run
                        Integer runEnd = pXml.indexOf('</w:r>', nextFldChar);
                        cursor = (runEnd != -1) ? runEnd + 6 : ((fldTagEnd != -1) ? fldTagEnd + 1 : nextFldChar + 1);

                        // Emit replacement with preserved run properties (font size, color, etc.)
                        if (fieldInstr.contains('NUMPAGES')) {
                            result += '<w:r>' + fieldRpr + '<w:t><span class="docgen-page-total"></span></w:t></w:r>';
                        } else if (fieldInstr.contains('PAGE')) {
                            result += '<w:r>' + fieldRpr + '<w:t><span class="docgen-page-num"></span></w:t></w:r>';
                        }
                        // Other field types: silently drop (DATE, TIME, etc. have static cached values)
                        inField = false;
                    } else {
                        // Nested or other fldChar — skip
                        cursor = (fldTagEnd != -1) ? fldTagEnd + 1 : nextFldChar + 1;
                    }
                } else {
                    // No more fldChar/instrText — malformed field, dump remaining
                    cursor = pXml.length();
                    inField = false;
                }
            }
        }
        return result;
    }

    /**
     * Handles <w:fldSimple w:instr=" PAGE "> wrapper elements.
     * Replaces them with a run containing the appropriate CSS counter span.
     */
    private static String resolveFldSimple(String pXml) {
        if (!pXml.contains('<w:fldSimple')) {
            return pXml;
        }
        String result = '';
        Integer cursor = 0;
        while (cursor < pXml.length()) {
            Integer fldStart = pXml.indexOf('<w:fldSimple', cursor);
            if (fldStart == -1) {
                result += pXml.substring(cursor);
                break;
            }
            result += pXml.substring(cursor, fldStart);
            Integer tagEnd = pXml.indexOf('>', fldStart);
            if (tagEnd == -1) {
                result += pXml.substring(fldStart);
                break;
            }
            String tag = pXml.substring(fldStart, tagEnd + 1).toUpperCase();
            Integer closeTag = pXml.indexOf('</w:fldSimple>', tagEnd);
            if (closeTag == -1) {
                closeTag = pXml.indexOf('</w:fldSimple>', tagEnd);
            }
            if (closeTag == -1) {
                result += pXml.substring(fldStart);
                break;
            }

            // Capture <w:rPr> from the inner run to preserve font size on page number spans
            String innerContent = pXml.substring(tagEnd + 1, closeTag);
            String fldRpr = '';
            Integer rprIdx = innerContent.indexOf('<w:rPr>');
            if (rprIdx != -1) {
                Integer rprEndIdx = innerContent.indexOf('</w:rPr>', rprIdx);
                if (rprEndIdx != -1) {
                    fldRpr = innerContent.substring(rprIdx, rprEndIdx + 8);
                }
            }

            if (tag.contains('NUMPAGES')) {
                result += '<w:r>' + fldRpr + '<w:t><span class="docgen-page-total"></span></w:t></w:r>';
            } else if (tag.contains('PAGE')) {
                result += '<w:r>' + fldRpr + '<w:t><span class="docgen-page-num"></span></w:t></w:r>';
            }
            // Skip other fldSimple types
            cursor = closeTag + '</w:fldSimple>'.length();
        }
        return result;
    }

    /**
     * Checks if the document's default paragraph style (Normal) is RTL.
     * In Hebrew/Arabic documents, the Normal style typically has <w:bidi/> in its pPr,
     * meaning ALL paragraphs inherit RTL direction unless explicitly overridden.
     */
    /**
     * Reverses RTL character sequences for Flying Saucer compatibility.
     * Flying Saucer renders all characters LTR — reversing RTL text makes it
     * display correctly when read right-to-left.
     *
     * Only reverses text that actually contains RTL characters (Hebrew/Arabic).
     * English merge field values in RTL runs are left untouched.
     * Mixed content (Hebrew + English in one run) reverses RTL segments only.
     */

    private static Boolean isRtlCodePoint(Integer cp) {
        return (cp >= 1424 &&
            cp <= 1535) || // Hebrew (U+0590-U+05FF)
            (cp >= 1536 &&
            cp <= 1791) || // Arabic (U+0600-U+06FF)
            (cp >= 1872 &&
            cp <= 1919) || // Arabic Supplement (U+0750-U+077F)
            (cp >= 64336 &&
            cp <= 65023) || // Arabic Presentation Forms-A
            (cp >= 65136 &&
            cp <= 65279); // Arabic Presentation Forms-B
    }

    /**
     * Reverses RTL text for Flying Saucer. Full string reversal gives correct
     * character order + word order when rendered LTR with text-align:right.
     * English merge values are left untouched.
     */
    private static String reverseRtlText(String input) {
        if (String.isBlank(input)) {
            return input;
        }

        Boolean hasRtl = false;
        for (Integer i = 0; i < input.length(); i++) {
            if (isRtlCodePoint(input.charAt(i))) {
                hasRtl = true;
                break;
            }
        }
        if (!hasRtl) {
            return input;
        }

        // Check all chars are RTL + neutral ASCII
        for (Integer i = 0; i < input.length(); i++) {
            Integer cp = input.charAt(i);
            if (!isRtlCodePoint(cp) && cp > 127) {
                return input; // Mixed extended chars — don't reverse
            }
        }

        String result = '';
        for (Integer i = input.length() - 1; i >= 0; i--) {
            result += input.substring(i, i + 1);
        }
        return result;
    }

    /**
     * Extracts the content between an HTML-comment start/end marker pair (e.g.
     * `<!-- DOCGEN_HEADER_FIRST_START -->...<!-- DOCGEN_HEADER_FIRST_END -->`).
     * Returns a 2-key map: `content` (extracted body, or "") and `remainder`
     * (input with the marker section stripped, or unchanged when no match).
     */
    @TestVisible
    private static Map<String, String> extractMarkerSection(String input, String startMarker, String endMarker) {
        Map<String, String> result = new Map<String, String>{ 'content' => '', 'remainder' => input };
        if (String.isBlank(input)) {
            return result;
        }
        String startTag = '<!-- ' + startMarker + ' -->';
        String endTag = '<!-- ' + endMarker + ' -->';
        Integer startIdx = input.indexOf(startTag);
        if (startIdx == -1) {
            return result;
        }
        Integer contentStart = startIdx + startTag.length();
        Integer endIdx = input.indexOf(endTag, contentStart);
        if (endIdx == -1) {
            return result;
        }
        result.put('content', input.substring(contentStart, endIdx));
        result.put('remainder', input.substring(0, startIdx) + input.substring(endIdx + endTag.length()));
        return result;
    }

    private static Boolean isDefaultStyleRtl() {
        if (String.isBlank(stylesXml)) {
            return false;
        }
        try {
            // Find the Normal style (default paragraph style)
            Integer normalIdx = stylesXml.indexOf('w:styleId="Normal"');
            if (normalIdx == -1) {
                normalIdx = stylesXml.indexOf('w:styleId="normal"');
            }
            if (normalIdx == -1) {
                return false;
            }
            Integer styleStart = stylesXml.lastIndexOf('<w:style', normalIdx);
            Integer styleEnd = stylesXml.indexOf('</w:style>', normalIdx);
            if (styleStart == -1 || styleEnd == -1) {
                return false;
            }
            return isOoxmlOnOffElementTrue(stylesXml.substring(styleStart, styleEnd), 'w:bidi');
        } catch (Exception e) {
            return false;
        }
    }

    /**
     * OOXML on/off element evaluator (ECMA-376 §17.17.4).
     *
     * Returns true if `<elementName/>` (self-closing, no attrs) is present, OR
     * `<elementName w:val="X"/>` where X is "1", "true", or "on". False otherwise.
     *
     * Critical: LibreOffice's .doc→.docx conversion emits `<w:bidi w:val="0"/>` in
     * the Normal style for every LTR document. A naive `contains('<w:bidi ')` check
     * matches this and incorrectly flags the doc as RTL — fixed in v1.80.
     */
    @TestVisible
    private static Boolean isOoxmlOnOffElementTrue(String xml, String elementName) {
        if (String.isBlank(xml) || String.isBlank(elementName)) {
            return false;
        }
        // Self-closing with no attributes — implicit val="1" per spec
        if (xml.contains('<' + elementName + '/>')) {
            return true;
        }
        Integer idx = xml.indexOf('<' + elementName + ' ');
        if (idx == -1) {
            return false;
        }
        Integer tagEnd = xml.indexOf('>', idx);
        if (tagEnd == -1) {
            return false;
        }
        String tag = xml.substring(idx, tagEnd);
        Integer valIdx = tag.indexOf('w:val="');
        if (valIdx == -1) {
            // Element present with attributes but no w:val — defaults to true per spec.
            return true;
        }
        String afterVal = tag.substring(valIdx + 7);
        Integer quoteIdx = afterVal.indexOf('"');
        if (quoteIdx == -1) {
            return true;
        }
        String val = afterVal.substring(0, quoteIdx).toLowerCase();
        return val == '1' || val == 'true' || val == 'on';
    }

    /**
     * Maps standard Word theme color names to default hex values.
     * These match the default Office theme (Office 2013+). Not perfect for custom
     * themes, but covers the vast majority of documents.
     */
    private static final Map<String, String> THEME_COLOR_DEFAULTS = new Map<String, String>{
        'dark1' => '000000',
        'light1' => 'FFFFFF',
        'dark2' => '44546A',
        'light2' => 'E7E6E6',
        'accent1' => '4472C4',
        'accent2' => 'ED7D31',
        'accent3' => 'A5A5A5',
        'accent4' => 'FFC000',
        'accent5' => '5B9BD5',
        'accent6' => '70AD47',
        'hyperlink' => '0563C1',
        'followedHyperlink' => '954F72',
        'text1' => '000000',
        'text2' => '44546A',
        'background1' => 'FFFFFF',
        'background2' => 'E7E6E6'
    };

    private static String resolveThemeColor(String themeColor) {
        if (themeColor == null) {
            return null;
        }
        return THEME_COLOR_DEFAULTS.get(themeColor);
    }

    /**
     * Determines if a list is numbered by looking up the numId in numbering.xml.
     * Falls back to style-name heuristic if numbering.xml is not available.
     * numbering.xml structure: <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
     * then: <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
     * Bullet formats: "bullet"
     * Numbered formats: "decimal", "lowerLetter", "upperLetter", "lowerRoman", "upperRoman", etc.
     */
    private static Boolean isNumberedList(String numId, String ilvl) {
        if (String.isBlank(numberingXml) || numId == null) {
            // Fallback: assume bullet (safer default than the old odd/even heuristic)
            return false;
        }
        try {
            // Step 1: Find <w:num w:numId="X"> and get the abstractNumId
            String numSearch = 'w:numId="' + numId + '"';
            Integer numIdx = numberingXml.indexOf(numSearch);
            if (numIdx == -1) {
                return false;
            }

            // Find the abstractNumId within this <w:num> element
            Integer numStart = numberingXml.lastIndexOf('<w:num ', numIdx);
            Integer numEnd = numberingXml.indexOf('</w:num>', numIdx);
            if (numStart == -1 || numEnd == -1) {
                // Self-closing <w:num> — look for abstractNumId within the tag area
                numEnd = numberingXml.indexOf('>', numIdx);
                if (numEnd == -1) {
                    return false;
                }
            }
            String numBlock = numberingXml.substring(numStart, numEnd);
            String abstractNumId = extractAttr(numBlock, 'w:abstractNumId', 'w:val');
            if (abstractNumId == null) {
                return false;
            }

            // Step 2: Find <w:abstractNum w:abstractNumId="Y"> and get the numFmt for the ilvl
            String absSearch = 'w:abstractNumId="' + abstractNumId + '"';
            Integer absIdx = numberingXml.indexOf(absSearch);
            if (absIdx == -1) {
                return false;
            }

            Integer absStart = numberingXml.lastIndexOf('<w:abstractNum ', absIdx);
            Integer absEnd = numberingXml.indexOf('</w:abstractNum>', absIdx);
            if (absStart == -1 || absEnd == -1) {
                return false;
            }
            String absBlock = numberingXml.substring(absStart, absEnd);

            // Step 3: Find the <w:lvl w:ilvl="Z"> within the abstract definition
            String lvlSearch = 'w:ilvl="' + ilvl + '"';
            Integer lvlIdx = absBlock.indexOf(lvlSearch);
            if (lvlIdx == -1) {
                // Try ilvl 0 as fallback
                lvlIdx = absBlock.indexOf('w:ilvl="0"');
                if (lvlIdx == -1) {
                    return false;
                }
            }

            Integer lvlStart = absBlock.lastIndexOf('<w:lvl ', lvlIdx);
            Integer lvlEnd = absBlock.indexOf('</w:lvl>', lvlIdx);
            if (lvlStart == -1 || lvlEnd == -1) {
                return false;
            }
            String lvlBlock = absBlock.substring(lvlStart, lvlEnd);

            // Step 4: Get the numFmt value
            String numFmt = extractAttr(lvlBlock, 'w:numFmt', 'w:val');
            if (numFmt == null) {
                return false;
            }

            // "bullet" = bullet list, everything else = numbered
            return numFmt != 'bullet';
        } catch (Exception e) {
            return false;
        }
    }

    private static String resolveDefaultCellPadding() {
        if (String.isBlank(stylesXml)) {
            return '0pt 5.4pt';
        }
        try {
            Integer tnIdx = stylesXml.indexOf('w:styleId="TableNormal"');
            if (tnIdx == -1) {
                return '0pt 5.4pt';
            }
            Integer tnStart = stylesXml.lastIndexOf('<w:style', tnIdx);
            Integer tnEnd = stylesXml.indexOf('</w:style>', tnIdx);
            if (tnStart == -1 || tnEnd == -1) {
                return '0pt 5.4pt';
            }
            String tnDef = stylesXml.substring(tnStart, tnEnd + 10);

            String topW = extractAttr(tnDef, 'w:top', 'w:w');
            String leftW = extractAttr(tnDef, 'w:left', 'w:w');
            String bottomW = extractAttr(tnDef, 'w:bottom', 'w:w');
            String rightW = extractAttr(tnDef, 'w:right', 'w:w');

            Decimal top = (topW != null && topW.isNumeric()) ? twipsToPt(Integer.valueOf(topW)) : 0;
            Decimal left = (leftW != null && leftW.isNumeric()) ? twipsToPt(Integer.valueOf(leftW)) : 5.4;
            Decimal bottom = (bottomW != null && bottomW.isNumeric()) ? twipsToPt(Integer.valueOf(bottomW)) : 0;
            Decimal right = (rightW != null && rightW.isNumeric()) ? twipsToPt(Integer.valueOf(rightW)) : 5.4;

            return top + 'pt ' + right + 'pt ' + bottom + 'pt ' + left + 'pt';
        } catch (Exception e) {
            return '0pt 5.4pt';
        }
    }

    private static String resolveTableStyleBorder(String styleName) {
        if (String.isBlank(styleName))
            return null;
        // Async-safe fast path — borders map pre-extracted in admin context and cached.
        if (tableStyleBorderMap != null && tableStyleBorderMap.containsKey(styleName)) {
            return tableStyleBorderMap.get(styleName);
        }
        if (String.isBlank(stylesXml)) {
            return null;
        }

        // Find the style definition: <w:style ... w:styleId="TableGrid">
        String searchKey = 'w:styleId="' + styleName + '"';
        Integer styleIdx = stylesXml.indexOf(searchKey);
        if (styleIdx == -1) {
            return null;
        }

        Integer styleStart = stylesXml.lastIndexOf('<w:style', styleIdx);
        Integer styleEnd = stylesXml.indexOf('</w:style>', styleIdx);
        if (styleStart == -1 || styleEnd == -1) {
            return null;
        }

        String styleDef = stylesXml.substring(styleStart, styleEnd + 10);

        // Check for tblBorders
        if (!styleDef.contains('<w:tblBorders')) {
            return null;
        }

        // Parse the first border side to get size and color
        String topBorder = parseBorderSide(styleDef, 'w:top');
        if (topBorder != null) {
            return topBorder;
        }

        // Fallback: check for insideH (grid borders)
        String insideH = parseBorderSide(styleDef, 'w:insideH');
        if (insideH != null) {
            return insideH;
        }

        return '0.5pt solid #000'; // Default for styles with tblBorders
    }

    /**
     * Resolves a table's authored interior grid borders into a CSS declaration block
     * for a <td>/<th> rule. Mirrors processTable's resolution exactly (explicit
     * <w:tblBorders> insideH/insideV, else the named-style default) so the giant-query
     * path can style its self-built data rows with the SAME borders the snapshot's
     * header row gets — instead of an invented gray. tblPropsXml is the <w:tblPr>.
     * Returns '' when the table has no interior borders (faithful: no grid lines).
     */
    public static String resolveCellGridBorderCss(String tblPropsXml) {
        if (String.isBlank(tblPropsXml)) {
            return '';
        }
        String insideH = null;
        String insideV = null;
        if (tblPropsXml.contains('<w:tblBorders')) {
            String tblBdr = extractElement(tblPropsXml, 'w:tblBorders');
            if (String.isNotBlank(tblBdr)) {
                insideH = parseBorderSide(tblBdr, 'w:insideH');
                insideV = parseBorderSide(tblBdr, 'w:insideV');
            }
        } else if (tblPropsXml.contains('w:tblStyle')) {
            String styleVal = extractAttr(tblPropsXml, 'w:tblStyle', 'w:val');
            if (styleVal != null) {
                String resolved = resolveTableStyleBorder(styleVal);
                insideH = resolved;
                insideV = resolved;
            }
        }
        String css = '';
        if (insideH != null) {
            css += 'border-top:' + insideH + ';border-bottom:' + insideH + ';';
        }
        if (insideV != null) {
            css += 'border-left:' + insideV + ';border-right:' + insideV + ';';
        }
        return css;
    }

    /**
     * Applies the table's interior grid borders to a cell that declares no explicit
     * <w:tcBorders>: insideH → top & bottom, insideV → left & right. Either may be
     * null (that direction has no grid line). With border-collapse, neighbouring
     * cells' borders merge into single lines — reproducing Word's authored grid
     * (full grid for TableGrid, none for a top-rule-only footer).
     */
    private static void addInteriorBorders(List<String> styles, String insideH, String insideV) {
        if (insideH != null) {
            styles.add('border-top:' + insideH);
            styles.add('border-bottom:' + insideH);
        }
        if (insideV != null) {
            styles.add('border-left:' + insideV);
            styles.add('border-right:' + insideV);
        }
    }

    private static void addBorderStyles(List<String> styles, String bdrXml) {
        String topBdr = parseBorderSide(bdrXml, 'w:top');
        String bottomBdr = parseBorderSide(bdrXml, 'w:bottom');
        String leftBdr = parseBorderSide(bdrXml, 'w:left');
        if (leftBdr == null) {
            leftBdr = parseBorderSide(bdrXml, 'w:start');
        }
        String rightBdr = parseBorderSide(bdrXml, 'w:right');
        if (rightBdr == null) {
            rightBdr = parseBorderSide(bdrXml, 'w:end');
        }
        if (topBdr != null) {
            styles.add('border-top:' + topBdr);
        }
        if (bottomBdr != null) {
            styles.add('border-bottom:' + bottomBdr);
        }
        if (leftBdr != null) {
            styles.add('border-left:' + leftBdr);
        }
        if (rightBdr != null) {
            styles.add('border-right:' + rightBdr);
        }
    }

    /**
     * Adds cell padding CSS from a tcMar element.
     */
    private static void addCellPaddingStyles(List<String> styles, String tcMar) {
        String cellPadTop = extractAttr(tcMar, 'w:top', 'w:w');
        String cellPadBottom = extractAttr(tcMar, 'w:bottom', 'w:w');
        String cellPadLeft = extractAttr(tcMar, 'w:left', 'w:w');
        if (cellPadLeft == null) {
            cellPadLeft = extractAttr(tcMar, 'w:start', 'w:w');
        }
        String cellPadRight = extractAttr(tcMar, 'w:right', 'w:w');
        if (cellPadRight == null) {
            cellPadRight = extractAttr(tcMar, 'w:end', 'w:w');
        }

        List<String> padParts = new List<String>();
        padParts.add(
            (cellPadTop != null && cellPadTop.isNumeric()) ? twipsToPt(Integer.valueOf(cellPadTop)) + 'pt' : '4pt'
        );
        padParts.add(
            (cellPadRight != null && cellPadRight.isNumeric()) ? twipsToPt(Integer.valueOf(cellPadRight)) + 'pt' : '4pt'
        );
        padParts.add(
            (cellPadBottom != null && cellPadBottom.isNumeric())
                ? twipsToPt(Integer.valueOf(cellPadBottom)) + 'pt'
                : '4pt'
        );
        padParts.add(
            (cellPadLeft != null && cellPadLeft.isNumeric()) ? twipsToPt(Integer.valueOf(cellPadLeft)) + 'pt' : '4pt'
        );
        styles.add('padding:' + String.join(padParts, ' '));
    }

    /**
     * Processes a <w:drawing> element into an HTML <img> tag.
     */
    private static String processDrawing(String drawingXml, Map<String, String> images) {
        // Extract dimensions from <wp:extent cx="..." cy="..."/>
        Integer widthPx = 200; // default
        Integer heightPx = 150; // default

        String cx = extractAttr(drawingXml, 'wp:extent', 'cx');
        String cy = extractAttr(drawingXml, 'wp:extent', 'cy');
        if (cx == null) {
            cx = extractAttr(drawingXml, 'a:ext', 'cx');
        }
        if (cy == null) {
            cy = extractAttr(drawingXml, 'a:ext', 'cy');
        }

        if (cx != null && cx.isNumeric()) {
            widthPx = Math.round(Long.valueOf(cx) * EMU_TO_PX);
        }
        if (cy != null && cy.isNumeric()) {
            heightPx = Math.round(Long.valueOf(cy) * EMU_TO_PX);
        }

        // Extract relationship ID from <a:blip r:embed="rIdImg1"/>
        String relId = extractAttr(drawingXml, 'a:blip', 'r:embed');
        if (relId == null) {
            return '';
        }

        String imageValue = images.get(relId);
        if (imageValue == null) {
            return '';
        }

        // Sizing strategy: default to exact width/height from wp:extent — that's
        // the authoritative value Word stores for both template-embedded images
        // (matching native aspect) and rich text images with explicit user sizing.
        // The DOCGEN_AUTOSIZE marker (set by processRichTextImage when no width
        // OR height info was found in the rich text) flips us to max-width +
        // width:auto so we preserve aspect for unsized phone-photo style images.
        //
        // Critical for Flying Saucer (v1.80+): emit HTML width/height attributes
        // alongside CSS. For high-resolution embedded images (Mantis ROM example:
        // 15068×5731 px native, Word displays at 8.46"×2.39" = 813×229 px),
        // CSS-only sizing falls through to natural pixel dimensions because
        // Flying Saucer's image scaler reads HTML attrs first and uses them as
        // the authoritative size, regardless of the parent's `max-width: 100%`.
        Boolean autoSize = drawingXml.contains('DOCGEN_AUTOSIZE');
        String sizeStyle = autoSize
            ? ('max-width:' + widthPx + 'px;max-height:' + heightPx + 'px;')
            : ('width:' + widthPx + 'px;height:' + heightPx + 'px;');
        // autoSize: emit HTML width attr only (single axis). Flying Saucer ignores
        // CSS max-width on <img> when width:auto/height:auto are set with no HTML
        // anchor — images render at natural pixel dimensions, blowing past the cap
        // (issue #46 follow-up: 4032×3024 phone photos rendered at full content
        // width despite :240 token). With an HTML width attr present, FS scales
        // height proportionally from the source image's intrinsic aspect ratio.
        // Single-number tokens (:240) make widthPx == heightPx so width attr alone
        // is correct; for explicit :WxH tokens autoSize is never set in the first
        // place (hasExplicitFixed gates useAutoSize off).
        String sizeAttrs = autoSize
            ? (' width="' + widthPx + '"')
            : (' width="' + widthPx + '" height="' + heightPx + '"');

        if (
            imageValue.startsWith('/sfc/') ||
            imageValue.startsWith('/servlet/') ||
            imageValue.startsWith('/apex/') ||
            imageValue.startsWithIgnoreCase('http')
        ) {
            // v1.97 — wrap in a width-constrained inline-block. Flying Saucer's
            // image loader for URL-fetched images uses the source's natural pixel
            // dimensions and the inline width/height attributes on <img> alone
            // don't always pin the rendered size. Wrapping in a div with explicit
            // width AND letting the img inherit 100% of the wrapper produces the
            // authored size reliably.
            if (autoSize) {
                return '<img src="' +
                    imageValue +
                    '"' +
                    sizeAttrs +
                    ' style="' +
                    sizeStyle +
                    'image-orientation:from-image;" />';
            }
            return '<span style="display:inline-block;width:' +
                widthPx +
                'px;height:' +
                heightPx +
                'px;line-height:0;"><img src="' +
                imageValue +
                '" width="' +
                widthPx +
                '" height="' +
                heightPx +
                '" style="width:100%;height:100%;image-orientation:from-image;" /></span>';
        }

        String mimeType = 'image/png';
        if (imageValue.startsWith('/9j/') || imageValue.startsWith('/9J/')) {
            mimeType = 'image/jpeg';
        }

        return '<img src="data:' +
            mimeType +
            ';base64,' +
            imageValue +
            '"' +
            sizeAttrs +
            ' style="' +
            sizeStyle +
            'image-orientation:from-image;" />';
    }

    /**
     * Processes a <w:pict> element (VML — used by Word watermarks and legacy images).
     * Extracts the image relationship from <v:imagedata r:id="..."/> and renders an <img>.
     * Watermark detection: the pict's <v:shape> usually has style containing "rotation:" or
     * "mso-position-horizontal:center" plus a <v:fill opacity=".5"/> child. When detected,
     * we render the image as a centered, rotated, semi-transparent overlay so Flying Saucer
     * approximates Word's watermark look.
     */
    private static String processPict(String pictXml, Map<String, String> images) {
        String relId = extractAttr(pictXml, 'v:imagedata', 'r:id');
        if (relId == null) {
            relId = extractAttr(pictXml, 'v:imagedata', 'r:pict');
        }
        if (relId == null) {
            return '';
        }

        String imageValue = images.get(relId);
        if (imageValue == null) {
            return '';
        }

        // Use 'v:shape ' (trailing space) to disambiguate from <v:shapetype>
        // which is the shape DEFINITION, not the instance with dimensions.
        // extractAttr's substring match would otherwise grab the shapetype's
        // style (none) and fall back to default sizes.
        String shapeStyle = extractAttr(pictXml, 'v:shape ', 'style');
        if (shapeStyle == null) {
            shapeStyle = '';
        }
        String shapeStyleLower = shapeStyle.toLowerCase();

        // Strict watermark detection: only the two Word-specific identifiers.
        // The mso-position-horizontal:center / rotation: heuristics matched any
        // centered/rotated header logo and incorrectly hijacked them as watermarks
        // (pushing them to @page background, removing them from inline body flow).
        Boolean isWatermark = pictXml.contains('PowerPlusWaterMarkObject') || pictXml.contains('WordPictureWatermark');

        Decimal opacity = null;
        Integer fillIdx = pictXml.indexOf('<v:fill ');
        if (fillIdx != -1) {
            Integer fillEnd = pictXml.indexOf('>', fillIdx);
            if (fillEnd != -1) {
                String fillTag = pictXml.substring(fillIdx, fillEnd);
                Integer opIdx = fillTag.indexOf('opacity="');
                if (opIdx != -1) {
                    Integer opStart = opIdx + 9;
                    Integer opEnd = fillTag.indexOf('"', opStart);
                    if (opEnd != -1) {
                        try {
                            opacity = Decimal.valueOf(fillTag.substring(opStart, opEnd));
                        } catch (Exception e) {
                        }
                    }
                }
            }
        }
        // Note: Word's "Washout" markers (<v:imagedata gain="..." blacklevel="..."/>)
        // are intentionally NOT translated into opacity. Flying Saucer's rendering
        // can't approximate Word's gain/contrast adjustments, and the resulting
        // values were too aggressive (showing the watermark at ~34% strength when
        // a true washout looks more like 5–15%). Default opacity below produces a
        // strong wash that matches what users expect from "Washout" in Word.

        Integer rotation = 0;
        Integer rotIdx = shapeStyleLower.indexOf('rotation:');
        if (rotIdx != -1) {
            Integer rotStart = rotIdx + 9;
            Integer rotEnd = rotStart;
            while (rotEnd < shapeStyle.length()) {
                String ch = shapeStyle.substring(rotEnd, rotEnd + 1);
                if (ch == ';' || ch == ' ') {
                    break;
                }
                rotEnd++;
            }
            String rotStr = shapeStyle.substring(rotStart, rotEnd).replace('deg', '').trim();
            try {
                rotation = Integer.valueOf(Decimal.valueOf(rotStr).round());
            } catch (Exception e) {
            }
        }

        Integer widthPx = 0;
        Integer heightPx = 0;
        Integer wIdx = shapeStyleLower.indexOf('width:');
        if (wIdx != -1) {
            Integer wStart = wIdx + 6;
            Integer wEnd = shapeStyle.indexOf(';', wStart);
            if (wEnd == -1) {
                wEnd = shapeStyle.length();
            }
            String wStr = shapeStyle.substring(wStart, wEnd).trim();
            widthPx = parseVmlLengthToPx(wStr);
        }
        Integer hIdx = shapeStyleLower.indexOf('height:');
        if (hIdx != -1) {
            Integer hStart = hIdx + 7;
            Integer hEnd = shapeStyle.indexOf(';', hStart);
            if (hEnd == -1) {
                hEnd = shapeStyle.length();
            }
            String hStr = shapeStyle.substring(hStart, hEnd).trim();
            heightPx = parseVmlLengthToPx(hStr);
        }
        if (widthPx <= 0) {
            widthPx = isWatermark ? 480 : 200;
        }
        if (heightPx <= 0) {
            heightPx = isWatermark ? 240 : 150;
        }

        String src;
        if (
            imageValue.startsWith('/sfc/') ||
            imageValue.startsWith('/servlet/') ||
            imageValue.startsWith('/apex/') ||
            imageValue.startsWithIgnoreCase('http')
        ) {
            src = imageValue;
        } else {
            String mimeType = 'image/png';
            if (imageValue.startsWith('/9j/') || imageValue.startsWith('/9J/')) {
                mimeType = 'image/jpeg';
            }
            src = 'data:' + mimeType + ';base64,' + imageValue;
        }

        if (isWatermark) {
            // Watermarks fill the entire page. The wrapper is sized to the parsed
            // page dimensions (or letter 8.5×11 default) and centered via top:50%/
            // left:50% + negative margins. The image inside uses width:100%/
            // height:100%/object-fit:contain so the watermark scales up to span
            // the full page while preserving its native aspect ratio. VML-declared
            // dimensions are intentionally ignored for watermarks — Word's defaults
            // (often 4–5 inches) leave too much empty space; users picking a
            // watermark expect it to span the page like a real document watermark.
            Decimal effOpacity = (opacity != null) ? opacity : 0.05;
            Decimal whiteAlpha = 1 - effOpacity;
            if (whiteAlpha > 0.95) {
                whiteAlpha = 0.95;
            }
            if (whiteAlpha < 0.85) {
                whiteAlpha = 0.85;
            }
            // Watermarks emit a marker; extractWatermarks() reads it and converts
            // into @page { background-image: url(...) } CSS — Flying Saucer's
            // documented page-background mechanism that truly extends to the
            // page bleed (position:fixed clips at the content-area boundary,
            // and oversizing tricks didn't escape the clip). Body content keeps
            // its normal margin behavior; watermark fills the entire page.
            return '<!--DGWM:src=' + src + '|wash=' + whiteAlpha + '|w=' + widthPx + '|h=' + heightPx + '-->';
        }

        String style =
            'max-width:' +
            widthPx +
            'px;max-height:' +
            heightPx +
            'px;height:auto;width:auto;image-orientation:from-image;';
        if (opacity != null) {
            style += 'opacity:' + opacity + ';';
        }
        return '<img src="' + src + '" style="' + style + '" />';
    }

    /**
     * Extracts an attribute value from a single tag string (no element search).
     * E.g., extractAttrFromTag('<v:imagedata gain=".26" blacklevel="22938f"/>', 'gain') → '.26'.
     */
    private static String extractAttrFromTag(String tag, String attrName) {
        if (String.isBlank(tag)) {
            return null;
        }
        String marker = ' ' + attrName + '="';
        Integer idx = tag.indexOf(marker);
        if (idx == -1) {
            marker = ' ' + attrName + '=\'';
            idx = tag.indexOf(marker);
            if (idx == -1) {
                return null;
            }
        }
        String quote = tag.substring(idx + marker.length() - 1, idx + marker.length());
        Integer valStart = idx + marker.length();
        Integer valEnd = tag.indexOf(quote, valStart);
        if (valEnd == -1) {
            return null;
        }
        return tag.substring(valStart, valEnd);
    }

    /**
     * Pulls <!--DGWM:src=...|wash=...--> markers out of header/footer HTML and
     * synthesizes the S-Docs-style background CSS:
     *   html { background: url(SRC) center center fixed no-repeat; background-size: 70% auto; }
     *   body { background-color: rgba(255,255,255, WASH); }
     * Returns map: 'html' (cleaned input), 'htmlBg' (CSS for html selector), 'bodyBg' (CSS for body selector).
     */
    private static Map<String, String> extractWatermarks(String html, Map<String, Decimal> pageDims) {
        Map<String, String> result = new Map<String, String>{ 'html' => '', 'watermarks' => '', 'pageBgCss' => '' };
        if (String.isBlank(html)) {
            result.put('html', html != null ? html : '');
            return result;
        }

        String marker = '<!--DGWM:';
        String cleaned = '';
        String firstSrc = null;
        Decimal washAlpha = 0;
        Integer firstWidthPx = 0;
        Integer firstHeightPx = 0;
        Integer cursor = 0;
        while (cursor < html.length()) {
            Integer start = html.indexOf(marker, cursor);
            if (start == -1) {
                cleaned += html.substring(cursor);
                break;
            }
            cleaned += html.substring(cursor, start);
            Integer endMark = html.indexOf('-->', start);
            if (endMark == -1) {
                cleaned += html.substring(start);
                break;
            }
            String payload = html.substring(start + marker.length(), endMark);
            String src = null;
            String washStr = null;
            String wStr = null;
            String hStr = null;
            for (String part : payload.split('\\|')) {
                if (part.startsWith('src=')) {
                    src = part.substring(4);
                } else if (part.startsWith('wash=')) {
                    washStr = part.substring(5);
                } else if (part.startsWith('w=')) {
                    wStr = part.substring(2);
                } else if (part.startsWith('h=')) {
                    hStr = part.substring(2);
                }
            }
            if (src != null && firstSrc == null) {
                firstSrc = src;
                if (wStr != null && wStr.isNumeric()) {
                    firstWidthPx = Integer.valueOf(wStr);
                }
                if (hStr != null && hStr.isNumeric()) {
                    firstHeightPx = Integer.valueOf(hStr);
                }
            }
            if (washStr != null) {
                try {
                    Decimal w = Decimal.valueOf(washStr);
                    if (w > washAlpha) {
                        washAlpha = w;
                    }
                } catch (Exception e) {
                }
            }
            cursor = endMark + 3;
        }
        if (firstSrc != null) {
            // Flying Saucer truly ignores background-size on @page boxes (issue
            // #109 — verified with 'contain'/'100% 100%'/'10% 10%'/'4in 6in';
            // all produce identical output). The image is always placed at its
            // intrinsic 96-DPI pixel size and clipped. To actually size the
            // watermark to the author-declared dimensions, fall back to the
            // pre-v1.65 position:fixed <img> mechanism. Trade-off: it clips at
            // content area rather than bleeding to page edge — but a properly-
            // sized watermark fills the content area anyway, and a centered
            // image with explicit dimensions is what 99% of authors want.
            String sizeCss = 'background-size: 100% 100%;';
            Decimal wmWidthIn = -1;
            Decimal wmHeightIn = -1;
            if (
                firstWidthPx > 0 &&
                firstHeightPx > 0 &&
                pageDims != null &&
                pageDims.containsKey('pageWidth') &&
                pageDims.containsKey('pageHeight') &&
                pageDims.get('pageWidth') > 0 &&
                pageDims.get('pageHeight') > 0
            ) {
                wmWidthIn = Decimal.valueOf(firstWidthPx) / 96.0;
                wmHeightIn = Decimal.valueOf(firstHeightPx) / 96.0;
                Decimal pageWidthIn = pageDims.get('pageWidth');
                Decimal pageHeightIn = pageDims.get('pageHeight');
                Decimal widthPct = (wmWidthIn / pageWidthIn * 100).setScale(2);
                Decimal heightPct = (wmHeightIn / pageHeightIn * 100).setScale(2);
                // Emit the intent even though Flying Saucer ignores it — round-trips
                // when the engine adds @page background-size support.
                sizeCss = 'background-size: ' + widthPct + '% ' + heightPct + '%;';
            }
            // sanitizeCssUrlToken strips quotes/parens/whitespace so a malformed
            // watermark src can't break out of the surrounding url('...') token.
            String pageBgCss =
                'background-image: url(\'' +
                sanitizeCssUrlToken(firstSrc) +
                '\'); ' +
                'background-position: center center; background-repeat: no-repeat; ' +
                sizeCss;
            result.put('pageBgCss', pageBgCss);

            // Pre-v1.65 mechanism (restored): position:fixed wrapper centered via
            // top:50%/left:50% with negative-margin offsets. <img> width/height ARE
            // honored by Flying Saucer (unlike @page background-size), so this
            // actually scales the image. Use page dimensions directly so the
            // watermark always fills the full page — Word's "Auto" scale and
            // user-resized scales both end up rendering to fit, which is what
            // 99% of authors actually want.
            if (
                pageDims != null &&
                pageDims.containsKey('pageWidth') &&
                pageDims.containsKey('pageHeight') &&
                pageDims.get('pageWidth') > 0 &&
                pageDims.get('pageHeight') > 0
            ) {
                Decimal pgW = pageDims.get('pageWidth');
                Decimal pgH = pageDims.get('pageHeight');
                Decimal halfWIn = (pgW / 2).setScale(3);
                Decimal halfHIn = (pgH / 2).setScale(3);
                String overlayHtml =
                    '<div class="docgen-watermark" style="position:fixed;top:50%;left:50%;' +
                    'margin-left:-' +
                    halfWIn +
                    'in;margin-top:-' +
                    halfHIn +
                    'in;z-index:0;pointer-events:none;">' +
                    '<img src="' +
                    sanitizeCssUrlToken(firstSrc) +
                    '" ' +
                    'style="width:' +
                    pgW +
                    'in;height:' +
                    pgH +
                    'in;"/>' +
                    '</div>';
                result.put('watermarkOverlayHtml', overlayHtml);
            }
        }
        result.put('html', cleaned);
        return result;
    }

    /**
     * Parses a VML length value like "468pt", "6.5in", "240px" into pixels.
     */
    private static Integer parseVmlLengthToPx(String val) {
        if (String.isBlank(val)) {
            return 0;
        }
        String unit = '';
        String num = val;
        for (String u : new List<String>{ 'pt', 'in', 'cm', 'mm', 'px', 'em' }) {
            if (val.endsWith(u)) {
                unit = u;
                num = val.substring(0, val.length() - u.length());
                break;
            }
        }
        Decimal n;
        try {
            n = Decimal.valueOf(num.trim());
        } catch (Exception e) {
            return 0;
        }
        if (unit == 'pt') {
            return Math.round(n * 96 / 72);
        }
        if (unit == 'in') {
            return Math.round(n * 96);
        }
        if (unit == 'cm') {
            return Math.round(n * 96 / 2.54);
        }
        if (unit == 'mm') {
            return Math.round(n * 96 / 25.4);
        }
        if (unit == 'em') {
            return Math.round(n * 16);
        }
        return Math.round(n);
    }

    // ===== XML PARSING UTILITIES =====

    /**
     * Extracts all text content from <w:t> elements within the given XML.
     */
    private static String extractTextContent(String xml) {
        String result = '';
        Integer cursor = 0;

        while (cursor < xml.length()) {
            Integer tStart = xml.indexOf('<w:t', cursor);
            if (tStart == -1) {
                break;
            }

            // Skip self-closing <w:t/>
            Integer tagEnd = xml.indexOf('>', tStart);
            if (tagEnd == -1) {
                break;
            }

            if (xml.substring(tagEnd - 1, tagEnd) == '/') {
                cursor = tagEnd + 1;
                continue;
            }

            Integer contentStart = tagEnd + 1;
            Integer tEnd = xml.indexOf('</w:t>', contentStart);
            if (tEnd == -1) {
                break;
            }

            result += xml.substring(contentStart, tEnd);
            cursor = tEnd + 6; // length of </w:t>
        }

        return unescapeXmlEntities(result);
    }

    /**
     * Unescapes standard XML entities so downstream escapeHtml4() doesn't double-encode.
     */
    @TestVisible
    private static String unescapeXmlEntities(String text) {
        if (String.isBlank(text)) {
            return text;
        }
        text = decodeNumericEntities(text);
        text = text.replace('&amp;', '&');
        text = text.replace('&lt;', '<');
        text = text.replace('&gt;', '>');
        text = text.replace('&apos;', '\'');
        text = text.replace('&quot;', '"');
        return text;
    }

    /**
     * Decodes numeric character references: &#NNNN; (decimal) and &#xHH; (hex).
     * Leaves named entities and malformed sequences untouched. Skips C0 control codes
     * other than tab/LF/CR so we don't inject anything that breaks downstream XML.
     */
    @TestVisible
    public static String decodeNumericEntities(String text) {
        if (text == null || text.indexOf('&#') == -1) {
            return text;
        }
        String result = '';
        Integer cursor = 0;
        Integer len = text.length();
        while (cursor < len) {
            Integer amp = text.indexOf('&#', cursor);
            if (amp == -1) {
                result += text.substring(cursor);
                break;
            }
            result += text.substring(cursor, amp);
            Integer semi = text.indexOf(';', amp);
            if (semi == -1 || semi - amp > 10) {
                result += text.substring(amp, amp + 2);
                cursor = amp + 2;
                continue;
            }
            String body = text.substring(amp + 2, semi);
            Integer codepoint = -1;
            if (body.length() > 1 && (body.startsWith('x') || body.startsWith('X'))) {
                String hex = body.substring(1);
                if (hex.length() <= 6 && hex.toLowerCase().replaceAll('[0-9a-f]', '').length() == 0) {
                    codepoint = parseHex(hex);
                }
            } else if (body.length() > 0 && body.isNumeric()) {
                try {
                    codepoint = Integer.valueOf(body);
                } catch (Exception e) {
                    codepoint = -1;
                }
            }
            if (
                codepoint >= 0 &&
                codepoint <= 1114111 &&
                (codepoint == 9 ||
                codepoint == 10 ||
                codepoint == 13 ||
                codepoint >= 32)
            ) {
                result += String.fromCharArray(new List<Integer>{ codepoint });
                cursor = semi + 1;
            } else {
                result += text.substring(amp, amp + 2);
                cursor = amp + 2;
            }
        }
        return result;
    }

    private static Integer parseHex(String hex) {
        Integer value = 0;
        for (Integer i = 0; i < hex.length(); i++) {
            Integer code = hex.substring(i, i + 1).toLowerCase().charAt(0);
            Integer digit;
            if (code >= 48 && code <= 57) {
                digit = code - 48;
            } else if (code >= 97 && code <= 102) {
                digit = code - 87;
            } else {
                return -1;
            }
            value = value * 16 + digit;
        }
        return value;
    }

    /**
     * Extracts the first occurrence of an element's content.
     * Returns the content including the element's own tags.
     */
    private static String extractElement(String xml, String tagName) {
        Integer start = xml.indexOf('<' + tagName);
        if (start == -1) {
            return null;
        }

        // Check for self-closing
        Integer tagEnd = xml.indexOf('>', start);
        if (tagEnd == -1) {
            return null;
        }
        if (xml.substring(tagEnd - 1, tagEnd) == '/') {
            return xml.substring(start, tagEnd + 1);
        }

        Integer endPos = findClosingTag(xml, start, tagName);
        if (endPos == -1) {
            return xml.substring(start, tagEnd + 1);
        }
        return xml.substring(start, endPos);
    }

    /**
     * Extracts an attribute value from a specific element.
     * E.g., extractAttr(xml, 'w:jc', 'w:val') from <w:jc w:val="center"/>
     */
    private static String extractAttr(String xml, String tagName, String attrName) {
        Integer tagStart = xml.indexOf('<' + tagName);
        if (tagStart == -1) {
            return null;
        }

        Integer tagEnd = xml.indexOf('>', tagStart);
        if (tagEnd == -1) {
            return null;
        }

        String tagContent = xml.substring(tagStart, tagEnd + 1);

        // Try double quotes
        String searchDouble = attrName + '="';
        Integer attrStart = tagContent.indexOf(searchDouble);
        String quoteUsed = '"';

        if (attrStart == -1) {
            // Try single quotes
            String searchSingle = attrName + '=\'';
            attrStart = tagContent.indexOf(searchSingle);
            quoteUsed = '\'';
        }

        if (attrStart == -1) {
            return null;
        }

        Integer valueStart = attrStart + attrName.length() + 2; // skip attr=" or attr='
        Integer valueEnd = tagContent.indexOf(quoteUsed, valueStart);
        if (valueEnd == -1) {
            return null;
        }

        return tagContent.substring(valueStart, valueEnd);
    }

    /**
     * Finds the position after the closing tag, handling nesting.
     * Returns the position after </tagName>.
     */
    private static Integer findClosingTag(String xml, Integer startPos, String tagName) {
        String openTag = '<' + tagName;
        String closeTag = '</' + tagName + '>';
        Integer depth = 0;
        Integer cursor = startPos;

        while (cursor < xml.length()) {
            Integer nextOpen = xml.indexOf(openTag, cursor);
            Integer nextClose = xml.indexOf(closeTag, cursor);

            if (nextClose == -1) {
                return -1;
            }

            if (nextOpen != -1 && nextOpen < nextClose) {
                // Check if it's actually the tag (not a prefix match like <w:tblPr matching <w:tbl)
                Integer afterOpen = nextOpen + openTag.length();
                Boolean isRealTag =
                    afterOpen < xml.length() &&
                    (xml.substring(afterOpen, afterOpen + 1) == '>' ||
                    xml.substring(afterOpen, afterOpen + 1) == ' ' ||
                    xml.substring(afterOpen, afterOpen + 1) == '/');
                if (isRealTag) {
                    depth++;
                    cursor = afterOpen;
                    continue;
                }
                // Not a real match, skip past it
                cursor = afterOpen;
            } else {
                depth--;
                if (depth == 0) {
                    return nextClose + closeTag.length();
                }
                cursor = nextClose + closeTag.length();
            }
        }
        return -1;
    }

    /**
     * Converts twips to points.
     */
    private static Decimal twipsToPt(Integer twips) {
        return twips * TWIPS_TO_PT;
    }

    /**
     * Sanitizes a value bound for inline CSS (color/fill/font/etc.) so that a
     * malformed DOCX attribute can't break out of the surrounding `style="..."`
     * declaration. Strips the CSS reserved chars (`;` `}` `{` `:` `<` `>` `"` `'`
     * `(` `)` `\\` newline) and returns the cleaned value. Returns null if the
     * input is null. The trust boundary is "admin uploaded the DOCX," but the
     * preview HTML reaches a browser via LWC `innerHTML`, so this is
     * defense-in-depth against a malicious template.
     */
    private static String sanitizeCssToken(String val) {
        if (val == null) {
            return null;
        }
        // Block: control chars, quotes, parens, braces, semicolon, colon, lt/gt, backslash, whitespace newlines
        return val.replaceAll('[\\u0000-\\u001F;{}<>"\'\\\\()\\r\\n]', '');
    }

    /**
     * Sanitizes a value bound for a CSS `url(...)` token. Same treatment as
     * sanitizeCssToken plus blocks the comment sequences `/*` and `*\/`. The
     * watermark page-background path concatenates a CV-derived path here; the
     * caller-controlled portion is strictly numeric in normal flow, but a
     * malformed DOCX could otherwise smuggle a `'` to break out of url('...').
     */
    private static String sanitizeCssUrlToken(String val) {
        if (val == null) {
            return null;
        }
        String cleaned = val.replaceAll('[\\u0000-\\u001F"\'\\\\()\\r\\n\\s]', '');
        // Block CSS comment delimiters defensively
        cleaned = cleaned.replace('/*', '').replace('*/', '');
        return cleaned;
    }

    // Inner class for list detection
    private class ListInfo {
        Boolean isList;
        Boolean isNumbered;
    }

    // ---------------------------------------------------------------------------
    // Barcode rendering — CSS bars for Blob.toPdf()
    // ---------------------------------------------------------------------------

    /**
     * Detects ##BARCODE:type:value## markers in text and renders as HTML/CSS bars.
     * No images needed — Blob.toPdf() renders CSS perfectly.
     */
    public static String renderBarcodeHtml(String text) {
        // Extract marker: ##BARCODE:type:size:VALUE##
        Integer startIdx = text.indexOf('##BARCODE:');
        if (startIdx == -1) {
            return text.escapeHtml4();
        }
        Integer endIdx = text.indexOf('##', startIdx + 10);
        if (endIdx == -1) {
            return text.escapeHtml4();
        }

        String marker = text.substring(startIdx + 10, endIdx);
        List<String> parts = marker.split(':', 3);
        String barcodeType = parts[0];
        String sizeSpec = parts.size() > 1 ? parts[1] : '';
        String value = parts.size() > 2 ? parts[2] : '';

        // Unescape XML entities
        value = value.replace('&amp;', '&').replace('&lt;', '<').replace('&gt;', '>');

        String pattern = BarcodeGenerator.getPattern(value, barcodeType);
        if (pattern == null) {
            return value.escapeHtml4();
        }

        String html;
        if (barcodeType == 'qr') {
            html = renderQrHtml(pattern, sizeSpec);
        } else {
            html = renderLinearBarcodeHtml(pattern, sizeSpec);
        }

        String before = text.substring(0, startIdx);
        String after = text.substring(endIdx + 2);
        return (String.isNotBlank(before) ? before.escapeHtml4() : '') +
            html +
            (String.isNotBlank(after) ? after.escapeHtml4() : '');
    }

    /**
     * Replaces EVERY ##BARCODE:type:size:value## marker in already-HTML content
     * with inline CSS barcode / QR markup, leaving the surrounding HTML intact.
     *
     * Used by the HTML-template path (see DocGenService.mergeHtmlTemplate). The
     * Word path renders markers per text-run via renderBarcodeHtml (which escapes
     * its surrounding plain text); HTML-template bodies are already HTML, so the
     * surrounding content must NOT be escaped — only the marker is swapped out.
     * Blob.toPdf() renders the CSS perfectly — no images needed.
     */
    public static String replaceBarcodeMarkersInHtml(String html) {
        if (String.isBlank(html) || !html.contains('##BARCODE:')) {
            return html;
        }
        String result = '';
        Integer cursor = 0;
        while (true) {
            Integer startIdx = html.indexOf('##BARCODE:', cursor);
            if (startIdx == -1) {
                result += html.substring(cursor);
                break;
            }
            Integer endIdx = html.indexOf('##', startIdx + 10);
            if (endIdx == -1) {
                result += html.substring(cursor);
                break;
            }
            result += html.substring(cursor, startIdx);
            String marker = html.substring(startIdx + 10, endIdx);
            List<String> parts = marker.split(':', 3);
            String barcodeType = parts.size() > 0 ? parts[0] : '';
            String sizeSpec = parts.size() > 1 ? parts[1] : '';
            String value = parts.size() > 2 ? parts[2] : '';
            value = value.replace('&amp;', '&').replace('&lt;', '<').replace('&gt;', '>');
            String pattern = BarcodeGenerator.getPattern(value, barcodeType);
            if (pattern == null) {
                result += value.escapeHtml4();
            } else if (barcodeType == 'qr') {
                result += renderQrHtml(pattern, sizeSpec);
            } else {
                result += renderLinearBarcodeHtml(pattern, sizeSpec);
            }
            cursor = endIdx + 2;
        }
        return result;
    }

    /**
     * Renders a 1D barcode (Code 128 / Code 39) as absolutely-positioned bars —
     * the same zero-gap technique renderQrHtml uses. The old per-module
     * inline-block spans accumulated Flying Saucer sub-pixel rounding between
     * spans, which distorted bar widths enough that scanners rejected the
     * symbol (QR survived because its modules are 2D and chunky). Also adds
     * the spec-required quiet zone (>=10 modules each side) on a white
     * background, and run-length merges consecutive black modules into single
     * bars so every bar edge lands on an exact integer pixel.
     */
    private static String renderLinearBarcodeHtml(String pattern, String sizeSpec) {
        // Scanner-grade geometry, in the PDF's native unit (integer points —
        // px offsets get rounded per-bar by Flying Saucer and wreck the
        // symbol). Module width: 2pt (~27.8 mil) whenever the symbol fits the
        // printable width, else 1pt (~13.9 mil, still above the 10 mil
        // scanner floor). The container carries vertical margin so adjacent
        // barcodes/content can never fuse into one unreadable blob, plus a
        // generous default height — 1D scanners want tall bars.
        Integer maxTotalPt = 460; // ~printable Letter width at default margins
        Integer requestedPt = 0;
        Integer barHeight = 60; // pt (~0.83in)
        if (String.isNotBlank(sizeSpec) && sizeSpec.toLowerCase().contains('x')) {
            List<String> dims = sizeSpec.toLowerCase().split('x');
            if (dims.size() == 2 && dims[0].trim().isNumeric() && dims[1].trim().isNumeric()) {
                requestedPt = (Integer.valueOf(dims[0].trim()) * 3) / 4;
                barHeight = Math.max(30, (Integer.valueOf(dims[1].trim()) * 3) / 4);
            }
        } else if (String.isNotBlank(sizeSpec) && sizeSpec.trim().isNumeric()) {
            requestedPt = (Integer.valueOf(sizeSpec.trim()) * 3) / 4;
        }
        Integer totalModules = pattern.length() + 20; // incl. quiet zones
        Integer moduleW = 2;
        if (requestedPt > 0) {
            moduleW = Math.max(1, requestedPt / totalModules);
        }
        // Scannability beats the requested size: prefer 2pt (~27.8 mil)
        // modules whenever the symbol still fits the printable width.
        if (moduleW < 2 && 2 * totalModules <= maxTotalPt) {
            moduleW = 2;
        }
        // Never exceed the printable width; never go below 1pt.
        while (moduleW > 1 && moduleW * totalModules > maxTotalPt) {
            moduleW--;
        }
        Integer quietPt = moduleW * 10;
        Integer totalW = pattern.length() * moduleW + quietPt * 2;
        String html =
            '<div style="position:relative;display:inline-block;margin:8pt 0;width:' +
            totalW +
            'pt;height:' +
            barHeight +
            'pt;background:#fff;">';
        Integer i = 0;
        while (i < pattern.length()) {
            if (pattern.substring(i, i + 1) == '1') {
                Integer runStart = i;
                while (i < pattern.length() && pattern.substring(i, i + 1) == '1') {
                    i++;
                }
                html +=
                    '<span style="position:absolute;left:' +
                    (quietPt + runStart * moduleW) +
                    'pt;top:0;width:' +
                    ((i - runStart) * moduleW) +
                    'pt;height:' +
                    barHeight +
                    'pt;background:#000;"></span>';
            } else {
                i++;
            }
        }
        html += '</div>';
        return html;
    }

    /** Renders QR code with absolute positioning — zero-gap guarantee in Flying Saucer. */
    private static String renderQrHtml(String pattern, String sizeSpec) {
        List<String> rows = pattern.split('\n');
        Integer modules = rows.size();

        // Parse size. QR is always square, but accept both forms:
        //   "200"      → 200px square
        //   "100x300"  → min(100,300) = 100px square (Code-128-style WxH)
        // Default 250px when omitted.
        Integer totalPx = 250;
        if (String.isNotBlank(sizeSpec)) {
            String s = sizeSpec.trim();
            if (s.isNumeric()) {
                totalPx = Integer.valueOf(s);
            } else if (s.contains('x') || s.contains('X')) {
                List<String> dims = s.toLowerCase().split('x');
                if (dims.size() == 2 && dims[0].trim().isNumeric() && dims[1].trim().isNumeric()) {
                    Integer w = Integer.valueOf(dims[0].trim());
                    Integer h = Integer.valueOf(dims[1].trim());
                    totalPx = Math.min(w, h);
                }
            }
        }

        // QR spec requires 4-module quiet zone on each side
        Integer quietZone = 4;
        Integer totalModules = modules + (quietZone * 2);
        Integer cellPx = Math.max(3, totalPx / totalModules);
        Integer quietPx = cellPx * quietZone;
        Integer totalSizePx = cellPx * totalModules;

        // Relative container with white background; only black modules are emitted
        // as absolutely positioned spans. No layout engine gaps possible.
        String html =
            '<div style="position:relative;display:inline-block;width:' +
            totalSizePx +
            'px;height:' +
            totalSizePx +
            'px;background:#fff;">';

        Integer yPx = quietPx;
        for (Integer r = 0; r < rows.size(); r++) {
            String row = rows[r];
            Integer c = 0;
            while (c < row.length()) {
                String bit = row.substring(c, c + 1);
                Integer run = 1;
                while (c + run < row.length() && row.substring(c + run, c + run + 1) == bit) {
                    run++;
                }
                // Only emit black modules; white is the container background
                if (bit == '1') {
                    Integer xPx = quietPx + (c * cellPx);
                    html +=
                        '<span style="position:absolute;left:' +
                        xPx +
                        'px;top:' +
                        yPx +
                        'px;width:' +
                        (cellPx * run) +
                        'px;height:' +
                        cellPx +
                        'px;background:#000;"></span>';
                }
                c += run;
            }
            yPx += cellPx;
        }

        html += '</div>';
        return html;
    }

    /**
     * Scales a QR code's HTML (the position:relative + absolute-spans pattern
     * emitted by renderQrHtml) to fit within the given textbox dimensions —
     * UNLESS the QR already has an explicit non-default size from its merge tag.
     *
     * QR is square; we use min(textbox W, H) as the target size.
     *
     * Walks every `Xpx` value inside the QR's outer div and multiplies by the
     * scale factor — this correctly resizes the outer container, every cell's
     * position (left/top), and every cell's width/height.
     *
     * The "explicit size" check looks at the QR's outer container width: the
     * default rendering produces 250+ (scaled by quiet-zone math). Any QR
     * smaller than that suggests the author specified a size via {*F:qr:N}.
     */
    private static String autofitQrToTextbox(String html, Integer textboxWidthPx, Integer textboxHeightPx) {
        if (String.isBlank(html)) {
            return html;
        }
        // Detect QR by its distinctive outer container pattern
        Pattern qrPat = Pattern.compile(
            '(?i)<div\\s+style="position\\s*:\\s*relative\\s*;\\s*display\\s*:\\s*inline-block\\s*;\\s*width\\s*:\\s*([0-9]+)px\\s*;\\s*height\\s*:\\s*([0-9]+)px\\s*;\\s*background\\s*:\\s*#fff\\s*;\\s*"[^>]*>'
        );
        Matcher m = qrPat.matcher(html);
        if (!m.find()) {
            return html;
        }
        Integer currentSize = Integer.valueOf(m.group(1));
        if (currentSize <= 0 || textboxWidthPx <= 0 || textboxHeightPx <= 0) {
            return html;
        }
        // If the QR is smaller than the textbox already (author specified a
        // size via {*F:qr:N}), DON'T scale it up — respect the explicit size.
        Integer targetSize = Math.min(textboxWidthPx, textboxHeightPx);
        if (currentSize < targetSize) {
            return html;
        }
        if (currentSize == targetSize) {
            return html;
        }
        // Find the QR block bounds so we only rescale within it
        Integer qrStart = m.start();
        Integer qrEnd = html.indexOf('</div>', m.end());
        if (qrEnd == -1) {
            return html;
        }
        // Walk all <div> close tags after qrStart to find the QR's closing </div>.
        // The QR outer div contains many absolutely-positioned spans (self-closing
        // or paired), so we need to find its matching close. Easier: find the
        // sequence of spans + close. The outer div closes after the last span.
        Integer depth = 1;
        Integer scanCur = m.end();
        while (depth > 0 && scanCur < html.length()) {
            Integer nextOpen = html.indexOf('<div', scanCur);
            Integer nextClose = html.indexOf('</div>', scanCur);
            if (nextClose == -1)
                break;
            if (nextOpen != -1 && nextOpen < nextClose) {
                depth++;
                scanCur = nextOpen + 4;
            } else {
                depth--;
                if (depth == 0) {
                    qrEnd = nextClose + 6;
                    break;
                }
                scanCur = nextClose + 6;
            }
        }
        String qrBlock = html.substring(qrStart, qrEnd);

        // Scale every "Npx" value inside the QR block by targetSize/currentSize.
        Decimal scale = Decimal.valueOf(targetSize) / Decimal.valueOf(currentSize);
        Pattern pxPat = Pattern.compile('([0-9]+)px');
        Matcher pxM = pxPat.matcher(qrBlock);
        String scaled = '';
        Integer last = 0;
        while (pxM.find()) {
            scaled += qrBlock.substring(last, pxM.start());
            Integer origVal = Integer.valueOf(pxM.group(1));
            Integer newVal = Math.max(1, Integer.valueOf((Decimal.valueOf(origVal) * scale).round()));
            scaled += newVal + 'px';
            last = pxM.end();
        }
        scaled += qrBlock.substring(last);

        return html.substring(0, qrStart) + scaled + html.substring(qrEnd);
    }

    /**
     * Converts horizontally-flowing thin-bar content (e.g., HTML barcode) into
     * vertically-stacked equivalent — used when a textbox is rotated 90° or 270°
     * and Flying Saucer's CSS transform/writing-mode are unreliable.
     *
     * Pattern matched: <span style="...display:inline-block;width:Xpx;height:Ypx..."/>
     * Replacement:    <span style="...display:block;width:Ypx;height:Xpx..."/>
     *
     * For rotateDeg = -90 (going up), the bar order is reversed too so the
     * leftmost bar of the horizontal source becomes the bottommost bar of the
     * vertical output (i.e., text/barcode reads bottom-to-top).
     *
     * Container <div> wrappers with white-space:nowrap also get block-flow so
     * the bars stack rather than flow inline.
     */
    private static String rotateInlineBarContent(
        String html,
        Integer rotateDeg,
        Integer textboxWidthPx,
        Integer textboxHeightPx
    ) {
        if (String.isBlank(html)) {
            return html;
        }
        // Extract each bar's color from the original spans (we'll re-emit as table rows).
        Pattern colorPat = Pattern.compile(
            '(?i)<span\\s+style="[^"]*display\\s*:\\s*inline-block[^"]*background\\s*:\\s*(#[0-9a-fA-F]+)[^"]*"[^>]*>\\s*</span>'
        );
        Matcher colorM = colorPat.matcher(html);
        List<String> barColors = new List<String>();
        Integer firstBarStart = -1;
        Integer lastBarEnd = -1;
        while (colorM.find()) {
            if (firstBarStart == -1)
                firstBarStart = colorM.start();
            lastBarEnd = colorM.end();
            barColors.add(colorM.group(1));
        }

        Integer barCount = barColors.size();

        if (barCount == 0 || firstBarStart == -1) {
            // No barcode bars to rotate
            return html;
        }

        // Find the wrapping container start/end so we can replace the whole barcode HTML
        // The barcode renderer wraps bars in <div style="display:inline-block;white-space:nowrap;line-height:0;">
        Integer containerStart = html.lastIndexOf('<div', firstBarStart);
        Integer containerEnd = html.indexOf('</div>', lastBarEnd);
        if (containerStart == -1 || containerEnd == -1) {
            return html;
        }

        // Reverse order for vert270 (bottom-to-top reading)
        if (rotateDeg == -90) {
            List<String> reversed = new List<String>();
            for (Integer i = barColors.size() - 1; i >= 0; i--) {
                reversed.add(barColors[i]);
            }
            barColors = reversed;
        }

        // Auto-fit dimensions to fill the textbox.
        Integer totalWidthPx = (textboxWidthPx > 0) ? textboxWidthPx : 50;
        Integer totalHeightPx = (textboxHeightPx > 0) ? textboxHeightPx : barCount;
        // Compute each bar's height — must be at least 1 px integer.
        // If barCount > totalHeightPx, bars would round down to 0; force min 1px and accept overflow.
        Integer barHeightPx = Math.max(1, totalHeightPx / barCount);
        // Render as SVG embedded in an <img> via data URI — Flying Saucer
        // honors <img> width/height attributes inside positioned parents
        // (proven by the watermark img path), whereas raw HTML tables and
        // inline SVG don't survive the absolute-parent width clamp.
        Integer totalHeightActual = barHeightPx * barCount;
        String svgSource =
            '<svg xmlns="http://www.w3.org/2000/svg" ' +
            'width="' +
            totalWidthPx +
            '" height="' +
            totalHeightActual +
            '" ' +
            'viewBox="0 0 ' +
            totalWidthPx +
            ' ' +
            totalHeightActual +
            '" ' +
            'preserveAspectRatio="none">';
        Integer yPos = 0;
        for (String color : barColors) {
            if (color != '#fff' && color != '#FFF' && color != '#ffffff' && color != '#FFFFFF') {
                svgSource +=
                    '<rect x="0" y="' +
                    yPos +
                    '" width="' +
                    totalWidthPx +
                    '" height="' +
                    barHeightPx +
                    '" fill="' +
                    color +
                    '"/>';
            }
            yPos += barHeightPx;
        }
        svgSource += '</svg>';
        String svgB64 = EncodingUtil.base64Encode(Blob.valueOf(svgSource));
        String tableHtml =
            '<img src="data:image/svg+xml;base64,' +
            svgB64 +
            '" ' +
            'width="' +
            totalWidthPx +
            '" height="' +
            totalHeightActual +
            '" ' +
            'style="display:block;width:' +
            totalWidthPx +
            'px;height:' +
            totalHeightActual +
            'px;" alt=""/>';

        // Splice: keep the original HTML before/after the container, swap container content
        String result =
            html.substring(0, containerStart) +
            tableHtml +
            html.substring(containerEnd + '</div>'.length());

        // Remove any <p>...</p> wrapping that just contains our table now
        result = result.replaceAll('(?i)<p[^>]*>\\s*(<table[^>]*>.*?</table>)\\s*</p>', '$1');

        return result;
    }

    /**
     * Unwraps OOXML textbox structures (modern <mc:AlternateContent><wps:wsp>...
     * <w:txbxContent>... and legacy <w:pict><v:textbox>...<w:txbxContent>...)
     * so their inner <w:p> paragraphs surface as regular body-flow siblings.
     *
     * Without this, processBodyContent's <w:p>/<w:tbl> walker skips over the
     * textbox content entirely and the rendered output is missing both the
     * textbox box AND its text. Merge tags inside the textbox (e.g. {*Name})
     * also never get a chance to resolve.
     *
     * Each textbox emits an HTML-comment marker carrying its positioning +
     * orientation metadata; a later pass (renderTextboxWrappers) reads the
     * marker and converts to a positioned <div> with writing-mode CSS.
     *
     * For mc:AlternateContent, prefer <mc:Choice Requires="wps"> (modern
     * DrawingML wps:wsp shape) over <mc:Fallback> (legacy VML v:textbox).
     * Both branches duplicate the same <w:txbxContent>, so only one is used.
     */
    @TestVisible
    private static String unwrapTextboxes(String xml) {
        return unwrapTextboxes(xml, true);
    }

    /**
     * withMarkers=false is used for a textbox nested inside another textbox:
     * its paragraphs flow inside the outer box, because nested position
     * markers would pair with the wrong close marker.
     */
    private class UnwrappedTextbox {
        Boolean isFlowAnchored;
        Decimal bottomIn;
        String markersXml;
    }

    private static String unwrapTextboxes(String xml, Boolean withMarkers) {
        if (
            String.isBlank(xml) ||
            (!xml.contains('<mc:AlternateContent') &&
            !xml.contains('<w:txbxContent') &&
            !xml.contains('<v:textbox'))
        ) {
            return xml;
        }

        String out = '';
        Integer cursor = 0;
        Integer copyFrom = 0;
        while (cursor < xml.length()) {
            Integer altStart = xml.indexOf('<mc:AlternateContent', cursor);
            Integer pictStart = xml.indexOf('<w:pict', cursor);
            Boolean isAlt = altStart != -1 && (pictStart == -1 || altStart < pictStart);
            Integer nextStart = isAlt ? altStart : pictStart;
            if (nextStart == -1) {
                break;
            }

            // Match the block's own closing tag. A textbox can hold another
            // AlternateContent, and the first closing tag would cut the block
            // short, leaving its Fallback copy to be emitted as a duplicate.
            Integer blockEnd = findInnerEnd(xml, nextStart, isAlt ? 'mc:AlternateContent' : 'w:pict');
            if (blockEnd == -1) {
                break;
            }
            blockEnd += (isAlt ? '</mc:AlternateContent>' : '</w:pict>').length();
            String block = xml.substring(nextStart, blockEnd);
            cursor = blockEnd;
            if (!block.contains('<w:txbxContent')) {
                continue;
            }

            if (withMarkers && nextStart >= copyFrom) {
                Integer outerPStart = findEnclosingParagraphStart(xml, nextStart);
                Integer outerPEnd = outerPStart >= copyFrom ? findClosingTag(xml, outerPStart, 'w:p') : -1;
                if (outerPEnd >= blockEnd) {
                    out += stripAlternateFallbacks(xml.substring(copyFrom, outerPStart));
                    out += unwrapTextboxesInParagraph(xml.substring(outerPStart, outerPEnd));
                    copyFrom = outerPEnd;
                    cursor = outerPEnd;
                    continue;
                }
            }

            UnwrappedTextbox unwrapped = extractUnwrappedTextbox(block, isAlt, withMarkers);
            if (unwrapped == null) {
                continue;
            }
            if (nextStart >= copyFrom) {
                out += stripAlternateFallbacks(xml.substring(copyFrom, nextStart));
                copyFrom = blockEnd;
            }
            out += unwrapped.markersXml;
        }
        return out + stripAlternateFallbacks(xml.substring(copyFrom));
    }

    private static String unwrapTextboxesInParagraph(String pXml) {
        String nonTextboxParts = '';
        String flowBoxesXml = '';
        String fixedBoxesXml = '';
        Decimal maxFlowBottom = 0;

        Integer cursor = 0;
        Integer copyFrom = 0;
        while (cursor < pXml.length()) {
            Integer altStart = pXml.indexOf('<mc:AlternateContent', cursor);
            Integer pictStart = pXml.indexOf('<w:pict', cursor);
            Boolean isAlt = altStart != -1 && (pictStart == -1 || altStart < pictStart);
            Integer nextStart = isAlt ? altStart : pictStart;
            if (nextStart == -1) {
                break;
            }
            Integer blockEnd = findInnerEnd(pXml, nextStart, isAlt ? 'mc:AlternateContent' : 'w:pict');
            if (blockEnd == -1) {
                break;
            }
            blockEnd += (isAlt ? '</mc:AlternateContent>' : '</w:pict>').length();
            String block = pXml.substring(nextStart, blockEnd);
            cursor = blockEnd;
            if (!block.contains('<w:txbxContent')) {
                continue;
            }

            UnwrappedTextbox unwrapped = extractUnwrappedTextbox(block, isAlt, true);
            if (unwrapped == null) {
                continue;
            }
            nonTextboxParts += pXml.substring(copyFrom, nextStart);
            copyFrom = blockEnd;

            if (unwrapped.isFlowAnchored) {
                flowBoxesXml += unwrapped.markersXml;
                if (unwrapped.bottomIn > maxFlowBottom) {
                    maxFlowBottom = unwrapped.bottomIn;
                }
            } else {
                fixedBoxesXml += unwrapped.markersXml;
            }
        }
        nonTextboxParts += pXml.substring(copyFrom);

        String cleanedPXml = stripAlternateFallbacks(nonTextboxParts);
        Boolean hasContent = hasParagraphVisibleContent(cleanedPXml);

        String result = '';
        if (String.isNotBlank(flowBoxesXml)) {
            result += '<w:p><w:r><w:t>__DGTXBX_PARASTART|h=' + maxFlowBottom + '__</w:t></w:r></w:p>';
            result += flowBoxesXml;
            if (hasContent) {
                result += cleanedPXml;
            }
            result += '<w:p><w:r><w:t>__DGTXBX_PARAEND__</w:t></w:r></w:p>';
        } else if (hasContent) {
            result += cleanedPXml;
        }
        result += fixedBoxesXml;
        return result;
    }

    private static Boolean hasParagraphVisibleContent(String pXml) {
        if (String.isBlank(pXml)) {
            return false;
        }
        String withoutPPr = pXml;
        String pPr = extractElement(pXml, 'w:pPr');
        if (String.isNotBlank(pPr)) {
            Integer idx = pXml.indexOf(pPr);
            if (idx != -1) {
                withoutPPr = pXml.substring(0, idx) + pXml.substring(idx + pPr.length());
            }
        }
        return withoutPPr.contains('<w:t') ||
            withoutPPr.contains('<w:drawing') ||
            withoutPPr.contains('<w:pict') ||
            withoutPPr.contains('<w:sym') ||
            withoutPPr.contains('<w:br');
    }

    private static Decimal parseEmuToInches(String emuStr) {
        if (String.isBlank(emuStr)) {
            return 0;
        }
        try {
            return (Decimal.valueOf(emuStr.trim()) / 914400.0).setScale(3);
        } catch (Exception e) {
            return 0;
        }
    }

    private static Boolean isPageAnchoredTextbox(String posVRel) {
        return posVRel == 'page' || posVRel == 'margin' || posVRel == 'topMargin' || posVRel == 'bottomMargin';
    }

    private static Map<String, String> extractTextboxShapeStyle(String tbInner, Boolean isAlt) {
        Map<String, String> styleInfo = new Map<String, String>();
        if (isAlt && tbInner.contains('<wps:spPr')) {
            String spPr = extractElement(tbInner, 'wps:spPr');
            if (String.isNotBlank(spPr)) {
                String lnXml = spPr.contains('<a:ln') ? extractElement(spPr, 'a:ln') : null;
                String spPrNoLn = spPr;
                if (String.isNotBlank(lnXml)) {
                    Integer lnIdx = spPr.indexOf(lnXml);
                    if (lnIdx != -1) {
                        spPrNoLn = spPr.substring(0, lnIdx) + spPr.substring(lnIdx + lnXml.length());
                    }
                }
                if (!spPrNoLn.contains('<a:noFill') && spPrNoLn.contains('<a:solidFill')) {
                    String fillXml = extractElement(spPrNoLn, 'a:solidFill');
                    String hex = extractSrgbOrSchemeHex(fillXml);
                    if (String.isNotBlank(hex)) {
                        styleInfo.put('fill', hex);
                    }
                }
                if (String.isNotBlank(lnXml) && !lnXml.contains('<a:noFill')) {
                    String bdrHex = extractSrgbOrSchemeHex(lnXml);
                    if (String.isBlank(bdrHex) && lnXml.contains('<a:solidFill')) {
                        bdrHex = '000000';
                    }
                    if (String.isNotBlank(bdrHex)) {
                        styleInfo.put('bdr', bdrHex);
                        String wAttr = extractAttr(lnXml, 'a:ln', 'w');
                        Decimal wPt = 0.75;
                        if (String.isNotBlank(wAttr) && wAttr.isNumeric()) {
                            wPt = Math.max(0.5, (Decimal.valueOf(wAttr) / 12700.0).setScale(2));
                        }
                        styleInfo.put('bdrw', String.valueOf(wPt));
                    }
                }
            }
            if (tbInner.contains('<wps:bodyPr')) {
                String t = extractAttr(tbInner, 'wps:bodyPr', 'tIns');
                String r = extractAttr(tbInner, 'wps:bodyPr', 'rIns');
                String b = extractAttr(tbInner, 'wps:bodyPr', 'bIns');
                String l = extractAttr(tbInner, 'wps:bodyPr', 'lIns');
                Boolean hasAnyInset = t != null || r != null || b != null || l != null;
                if (hasAnyInset || styleInfo.containsKey('fill') || styleInfo.containsKey('bdr')) {
                    styleInfo.put(
                        'pad',
                        emuToPtStr(t, '3.6') +
                            ',' +
                            emuToPtStr(r, '7.2') +
                            ',' +
                            emuToPtStr(b, '3.6') +
                            ',' +
                            emuToPtStr(l, '7.2')
                    );
                }
            }
        } else if (tbInner.contains('<v:shape') || tbInner.contains('<v:rect')) {
            String vTag = tbInner.contains('<v:shape') ? 'v:shape' : 'v:rect';
            String filled = extractAttr(tbInner, vTag, 'filled');
            String fillClr = extractAttr(tbInner, vTag, 'fillcolor');
            if (filled != 'f' && filled != 'false' && String.isNotBlank(fillClr)) {
                styleInfo.put('fill', fillClr.replace('#', ''));
            }
            String stroked = extractAttr(tbInner, vTag, 'stroked');
            String strokeClr = extractAttr(tbInner, vTag, 'strokecolor');
            if (stroked != 'f' && stroked != 'false' && (String.isNotBlank(strokeClr) || stroked == 't')) {
                styleInfo.put('bdr', String.isNotBlank(strokeClr) ? strokeClr.replace('#', '') : '000000');
                String sw = extractAttr(tbInner, vTag, 'strokeweight');
                if (String.isNotBlank(sw)) {
                    styleInfo.put('bdrw', sw.replace('pt', '').trim());
                }
            }
        }
        return styleInfo;
    }

    private static String emuToPtStr(String emuStr, String defaultPt) {
        if (String.isBlank(emuStr)) {
            return defaultPt;
        }
        try {
            return String.valueOf((Decimal.valueOf(emuStr.trim()) / 12700.0).setScale(1));
        } catch (Exception e) {
            return defaultPt;
        }
    }

    private static String extractSrgbOrSchemeHex(String xmlFrag) {
        if (String.isBlank(xmlFrag)) {
            return null;
        }
        String srgb = extractAttr(xmlFrag, 'a:srgbClr', 'val');
        if (String.isNotBlank(srgb)) {
            return srgb.toUpperCase();
        }
        String scheme = extractAttr(xmlFrag, 'a:schemeClr', 'val');
        if (scheme == 'bg1' || scheme == 'lt1') {
            return 'FFFFFF';
        }
        if (scheme == 'tx1' || scheme == 'dk1') {
            return '000000';
        }
        return null;
    }

    private static UnwrappedTextbox extractUnwrappedTextbox(String block, Boolean isAlt, Boolean withMarkers) {
        // Prefer modern Choice branch for AlternateContent. Either way, pull
        // the first <w:txbxContent> we can find.
        String tbInner = '';
        Boolean usedAltChoice = false;
        if (isAlt) {
            Integer choiceStart = block.indexOf('<mc:Choice');
            Integer choiceEnd = -1;
            if (choiceStart != -1) {
                Integer choiceTagEnd = block.indexOf('>', choiceStart);
                choiceEnd = findInnerEnd(block, choiceStart, 'mc:Choice');
                if (choiceTagEnd != -1 && choiceEnd != -1) {
                    tbInner = block.substring(choiceTagEnd + 1, choiceEnd);
                    usedAltChoice = true;
                }
            }
            if (String.isBlank(tbInner)) {
                // Search after the Choice so a nested box's Fallback is not taken.
                Integer fbStart = block.indexOf('<mc:Fallback', Math.max(choiceEnd, 0));
                if (fbStart != -1) {
                    Integer fbTagEnd = block.indexOf('>', fbStart);
                    Integer fbEnd = findInnerEnd(block, fbStart, 'mc:Fallback');
                    if (fbTagEnd != -1 && fbEnd != -1) {
                        tbInner = block.substring(fbTagEnd + 1, fbEnd);
                        usedAltChoice = false;
                    }
                }
            }
        } else {
            tbInner = block; // <w:pict>...</w:pict>
        }

        if (!tbInner.contains('<w:txbxContent')) {
            return null;
        }

        Decimal widthIn = 0;
        Decimal heightIn = 0;
        Decimal leftIn = 0;
        Decimal topIn = 0;
        String cxAttr = extractAttrFromTag(tbInner, 'cx');
        String cyAttr = extractAttrFromTag(tbInner, 'cy');
        if (cxAttr != null && cxAttr.isNumeric()) {
            widthIn = parseEmuToInches(cxAttr);
        }
        if (cyAttr != null && cyAttr.isNumeric()) {
            heightIn = parseEmuToInches(cyAttr);
        }

        String posHRel = '';
        String posVRel = '';
        Integer phStart = tbInner.indexOf('<wp:positionH');
        if (phStart != -1) {
            Integer phTagEnd = tbInner.indexOf('>', phStart);
            if (phTagEnd != -1) {
                String phTag = tbInner.substring(phStart, phTagEnd);
                Integer rfIdx = phTag.indexOf('relativeFrom="');
                if (rfIdx != -1) {
                    Integer rfStart = rfIdx + 14;
                    Integer rfEnd = phTag.indexOf('"', rfStart);
                    if (rfEnd != -1) {
                        posHRel = phTag.substring(rfStart, rfEnd);
                    }
                }
            }
            Integer offStart = tbInner.indexOf('<wp:posOffset>', phStart);
            Integer offEnd = tbInner.indexOf('</wp:posOffset>', offStart);
            if (offStart != -1 && offEnd != -1) {
                leftIn = parseEmuToInches(tbInner.substring(offStart + 14, offEnd));
            }
        }
        Integer pvStart = tbInner.indexOf('<wp:positionV');
        if (pvStart != -1) {
            Integer pvTagEnd = tbInner.indexOf('>', pvStart);
            if (pvTagEnd != -1) {
                String pvTag = tbInner.substring(pvStart, pvTagEnd);
                Integer rfIdx = pvTag.indexOf('relativeFrom="');
                if (rfIdx != -1) {
                    Integer rfStart = rfIdx + 14;
                    Integer rfEnd = pvTag.indexOf('"', rfStart);
                    if (rfEnd != -1) {
                        posVRel = pvTag.substring(rfStart, rfEnd);
                    }
                }
            }
            Integer offStart = tbInner.indexOf('<wp:posOffset>', pvStart);
            Integer offEnd = tbInner.indexOf('</wp:posOffset>', offStart);
            if (offStart != -1 && offEnd != -1) {
                topIn = parseEmuToInches(tbInner.substring(offStart + 14, offEnd));
            }
        }

        String vert = '';
        Integer bodyPrStart = tbInner.indexOf('<wps:bodyPr');
        if (bodyPrStart != -1) {
            Integer bodyPrEnd = tbInner.indexOf('>', bodyPrStart);
            if (bodyPrEnd != -1) {
                String bodyPrTag = tbInner.substring(bodyPrStart, bodyPrEnd);
                Integer vIdx = bodyPrTag.indexOf('vert="');
                if (vIdx != -1) {
                    Integer vStart = vIdx + 6;
                    Integer vEnd = bodyPrTag.indexOf('"', vStart);
                    if (vEnd != -1) {
                        vert = bodyPrTag.substring(vStart, vEnd);
                    }
                }
            }
        }

        Integer txbxStart = tbInner.indexOf('<w:txbxContent');
        if (txbxStart == -1) {
            return null;
        }
        Integer txbxTagEnd = tbInner.indexOf('>', txbxStart);
        Integer txbxEnd = findInnerEnd(tbInner, txbxStart, 'w:txbxContent');
        if (txbxTagEnd == -1 || txbxEnd == -1) {
            return null;
        }

        String txbxInner = unwrapTextboxes(tbInner.substring(txbxTagEnd + 1, txbxEnd), false);
        UnwrappedTextbox res = new UnwrappedTextbox();
        res.isFlowAnchored = withMarkers && !isPageAnchoredTextbox(posVRel);
        res.bottomIn = Math.max(0, topIn + heightIn);

        if (!withMarkers) {
            res.markersXml = txbxInner;
            return res;
        }

        Map<String, String> shapeStyle = extractTextboxShapeStyle(tbInner, usedAltChoice);
        String openMarker =
            '__DGTXBX_OPEN|left=' +
            leftIn +
            '|top=' +
            topIn +
            '|w=' +
            widthIn +
            '|h=' +
            heightIn +
            '|vert=' +
            vert +
            '|hrel=' +
            posHRel +
            '|vrel=' +
            posVRel;
        if (res.isFlowAnchored) {
            openMarker += '|flow=1';
        }
        if (shapeStyle.containsKey('fill')) {
            openMarker += '|fill=' + shapeStyle.get('fill');
        }
        if (shapeStyle.containsKey('bdr')) {
            openMarker += '|bdr=' + shapeStyle.get('bdr');
        }
        if (shapeStyle.containsKey('bdrw')) {
            openMarker += '|bdrw=' + shapeStyle.get('bdrw');
        }
        if (shapeStyle.containsKey('pad')) {
            openMarker += '|pad=' + shapeStyle.get('pad');
        }
        openMarker += '__';

        res.markersXml =
            '<w:p><w:r><w:t>' +
            openMarker +
            '</w:t></w:r></w:p>' +
            txbxInner +
            '<w:p><w:r><w:t>__DGTXBX_CLOSE__</w:t></w:r></w:p>';
        return res;
    }

    /**
     * Finds the opening index of the <w:p> paragraph enclosing fromIdx, searching
     * backward. CRITICAL: '<w:p' is a prefix of <w:pPr>, <w:pStyle>, <w:proofErr>,
     * <w:pgSz>, etc. A naive lastIndexOf('<w:p', fromIdx) matches one of those (they
     * sit between the real <w:p> and the textbox) and lands mid-paragraph, which
     * corrupts the enclosing-paragraph bounds in unwrapTextboxes — splitting the
     * paragraph, orphaning its <w:pPr>, and leaking the __DGTXBX_ sentinel as raw
     * text (collapsed running header). The real paragraph tag is only '<w:p>' or
     * '<w:p ' — i.e. the character right after the '<w:p' prefix is '>' or whitespace.
     */
    @TestVisible
    private static Integer findEnclosingParagraphStart(String xml, Integer fromIdx) {
        Integer searchFrom = fromIdx;
        while (searchFrom >= 0) {
            Integer idx = xml.lastIndexOf('<w:p', searchFrom);
            if (idx == -1) {
                return -1;
            }
            Integer afterIdx = idx + 4; // char immediately after the '<w:p' prefix
            if (afterIdx < xml.length()) {
                String c = xml.substring(afterIdx, afterIdx + 1);
                if (c == '>' || c == ' ' || c == '\n' || c == '\r' || c == '\t') {
                    return idx;
                }
            }
            searchFrom = idx - 1; // prefix false-match (<w:pPr> etc.) — keep walking back
        }
        return -1;
    }

    /**
     * Returns the index of the closing </tagName> that matches the element
     * opening at openIdx, counting nested elements of the same name. Falls back
     * to the first closing tag when the opening tag is not in the expected
     * '<tagName>' / '<tagName ' form. Returns -1 when there is no closing tag.
     */
    private static Integer findInnerEnd(String xml, Integer openIdx, String tagName) {
        String closeTag = '</' + tagName + '>';
        Integer afterName = openIdx + tagName.length() + 1;
        if (afterName < xml.length()) {
            String c = xml.substring(afterName, afterName + 1);
            if (c == '>' || c == ' ') {
                Integer matched = findClosingTag(xml, openIdx, tagName);
                if (matched != -1) {
                    return matched - closeTag.length();
                }
            }
        }
        return xml.indexOf(closeTag, openIdx);
    }

    /**
     * Removes the <mc:Fallback> branch of each top-level <mc:AlternateContent>
     * whose <mc:Choice> holds a <w:drawing>. Both branches carry the same
     * content, so leaving both for the run walker renders it twice. Nested
     * AlternateContent inside a kept Choice is handled the same way. Blocks
     * whose Choice has no drawing are left unchanged.
     */
    @TestVisible
    private static String stripAlternateFallbacks(String xml) {
        if (String.isBlank(xml) || !xml.contains('<mc:Fallback')) {
            return xml;
        }
        String out = '';
        Integer cursor = 0;
        while (cursor < xml.length()) {
            Integer altStart = xml.indexOf('<mc:AlternateContent', cursor);
            if (altStart == -1) {
                break;
            }
            Integer altInnerEnd = findInnerEnd(xml, altStart, 'mc:AlternateContent');
            if (altInnerEnd == -1) {
                break;
            }
            Integer altEnd = altInnerEnd + '</mc:AlternateContent>'.length();
            Integer choiceStart = xml.indexOf('<mc:Choice', altStart);
            Integer choiceTagEnd = choiceStart == -1 ? -1 : xml.indexOf('>', choiceStart);
            Integer choiceInnerEnd = (choiceStart == -1 ||
                choiceStart > altInnerEnd)
                ? -1
                : findInnerEnd(xml, choiceStart, 'mc:Choice');
            Integer choiceEnd = choiceInnerEnd == -1 ? -1 : choiceInnerEnd + '</mc:Choice>'.length();
            Integer fbStart = choiceEnd == -1 ? -1 : xml.indexOf('<mc:Fallback', choiceEnd);
            Integer fbInnerEnd = (fbStart == -1 ||
                fbStart > altInnerEnd)
                ? -1
                : findInnerEnd(xml, fbStart, 'mc:Fallback');
            Integer fbEnd = fbInnerEnd == -1 ? -1 : fbInnerEnd + '</mc:Fallback>'.length();
            String choiceInner = (choiceTagEnd == -1 ||
                choiceInnerEnd == -1 ||
                choiceTagEnd > choiceInnerEnd)
                ? ''
                : xml.substring(choiceTagEnd + 1, choiceInnerEnd);
            if (choiceInner.contains('<w:drawing') && fbEnd != -1 && fbEnd <= altInnerEnd) {
                out +=
                    xml.substring(cursor, choiceTagEnd + 1) +
                    stripAlternateFallbacks(choiceInner) +
                    xml.substring(choiceInnerEnd, fbStart) +
                    xml.substring(fbEnd, altEnd);
            } else {
                out += xml.substring(cursor, altEnd);
            }
            cursor = altEnd;
        }
        return out + xml.substring(cursor);
    }
}
