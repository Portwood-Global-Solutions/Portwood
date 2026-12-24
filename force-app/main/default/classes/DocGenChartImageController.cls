/**
 * DocGenChartImageController
 *
 * Bridge between the runner LWC and the chart pipeline (#117). The LWC calls
 * `prepareChartImages` to get a list of SVG strings (one per top-level
 * {Chart:...} tag in the active Word template body) plus a stable signature
 * per chart. The LWC rasterizes each SVG to PNG via a hidden <canvas>, then
 * calls `uploadChartImage` to land each PNG as a ContentVersion. The
 * resulting `Map<signature, ContentVersionId>` is passed back into the merge
 * pipeline so DocGenChartTagExpander can substitute the chart tag with the
 * format-specific image markup. After generate completes, the LWC calls
 * `deleteChartImages` to reap the transient CVs.
 *
 * Scope (PR 1, DOCX + PDF):
 *   - Word template type only. HTML templates keep the existing CSS-bar
 *     path; PPT/Excel deferred to follow-up PRs.
 *   - Top-level {Chart:...} tags only — charts inside {#Loop}...{/Loop}
 *     bodies stay HTML-only because their bucket data depends on the loop
 *     iteration item, which isn't available pre-merge.
 *
 * Bucket cost: `prepareChartImages` issues a GROUP BY SOQL per chart that
 * falls into the SOQL-fallback path (>2000 child rows, `where=`, or
 * `groupBy=`). The subsequent generate transaction re-computes the same
 * buckets when DocGenService.processXml runs ChartBucket preprocessing.
 * Tolerable for v1 — chart SOQL is the bottleneck the existing 50-budget
 * already governs. A future PR can cache by signature to avoid the double.
 */
public with sharing class DocGenChartImageController {
    private static final String CHART_OPEN_PREFIX = '{Chart:';
    private static final String BUCKET_OPEN_PREFIX = '{#ChartBucket:';
    private static final String CV_TITLE_PREFIX = 'docgen_chart_';

    // Styles both DocGenSvgChartSerializer AND DocGenChartRasterizer can emit.
    // Any tag whose style is in this set keeps its style end-to-end through
    // both the browser-canvas and the pure-Apex raster paths. Styles outside
    // this set (e.g. `pivot`, future `scatter`) degrade to plain `bar` so a
    // render still produces something visible rather than crashing.
    private static final Set<String> SVG_STYLES = new Set<String>{
        'bar',
        'column',
        'pie',
        'donut',
        'stacked',
        'clustered',
        'line',
        'area'
    };

    /**
     * Discovers top-level chart tags in the active Word template body, resolves
     * each tag's buckets against the source record, and emits an SVG fragment
     * per chart. The LWC rasterizes the SVGs to PNGs and uploads them via
     * `uploadChartImage`.
     *
     * Returns an empty list for non-Word templates (HTML keeps CSS bars; PPT
     * and Excel are not yet wired to the PNG pipeline).
     */
    @AuraEnabled
    public static List<ChartImageRequest> prepareChartImages(Id templateId, Id recordId) {
        if (templateId == null || recordId == null) {
            throw DocGenService.ahe('Template and record IDs are required.');
        }

        // Template read in USER_MODE (Checkmarx 494): every caller is an internal Portwood user, who can
        // read these fields. The guard gives a clear error naming the missing field. The FLS gate on the
        // chart's TARGET object data lives downstream in DocGenDataRetriever.getRecordData and the
        // bucket-resolver SOQL.
        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Type__c', 'Base_Object_API__c', 'Query_Config__c' }
        );
        List<DocGen_Template__c> templates = [
            SELECT Id, Type__c, Base_Object_API__c, Query_Config__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            throw DocGenService.ahe('Template not found or access denied.');
        }
        DocGen_Template__c template = templates[0];

        // Word, HTML, and PowerPoint all flow through the PNG-via-CV pipeline.
        // PowerPoint scans its slide XML for chart tags; the merge-time expander
        // + postProcessPowerPointSlides embed the resulting PNG as a <p:pic>. (#116/PPTX)
        if (
            template.Type__c != 'Word' &&
            !DocGenService.isHtmlBacked(template.Type__c) &&
            template.Type__c != 'PowerPoint'
        ) {
            return new List<ChartImageRequest>();
        }

        String body = loadActiveBody(template.Type__c, templateId);
        if (String.isBlank(body) || !body.contains(CHART_OPEN_PREFIX)) {
            return new List<ChartImageRequest>();
        }

        Map<String, Object> recordData = DocGenDataRetriever.getRecordData(
            recordId,
            template.Base_Object_API__c,
            template.Query_Config__c
        );

        List<ChartImageRequest> out = new List<ChartImageRequest>();
        for (ParsedChartTag tag : findTopLevelChartTags(body)) {
            ChartImageRequest req = renderChartAsRequest(tag, recordData);
            if (req != null) {
                out.add(req);
            }
        }
        return out;
    }

    /**
     * Server-side equivalent of `prepareChartImages` — rasterizes each
     * top-level {Chart:...} tag in the active Word body to a PNG entirely in
     * Apex (no browser, no canvas, no callouts), uploads each PNG as a
     * transient `docgen_chart_*` ContentVersion, and returns the chartCvMap
     * the merge pipeline already understands: `signature -> "cvId|WxH"`.
     *
     * Same map shape the LWC currently produces after rasterizing SVGs in a
     * hidden <canvas>; lets Flow actions, batch jobs, Queueables, and bulk
     * runners produce Word/PDF charts without a DOM. Pairs with
     * `DocGenChartRasterizer.emitWithMeta` (PNG + logical dimensions).
     *
     * Cleanup contract: the CALLER owns the returned CV ids. They get the
     * full map back and decide when to call `deleteChartImages` (typically
     * in a try/finally around `processAndReturnDocument`). The
     * `docgen_chart_*` title prefix also lets the orphan-reaper schedulable
     * clean up if the caller dies mid-flow.
     *
     * Returns an empty map for non-Word templates and for templates whose
     * active body has no {Chart:...} tags — same early-exit semantics as
     * `prepareChartImages`.
     */
    @AuraEnabled
    /**
     * Cheap "is it even worth calling prepareChartImagesServerSide?" probe.
     *
     * Exists for batch callers. prepareChartImagesServerSide has to load the active
     * template body to find chart tags, and in a bulk job that is a per-record SOQL
     * spent proving a negative on the overwhelming majority of templates, which have
     * no charts at all. A batch resolves this ONCE and skips the whole path when false.
     *
     * Same template-type and tag-presence rules as the real call, so a true here means
     * the real call will actually do work.
     */
    public static Boolean hasChartTags(Id templateId) {
        if (templateId == null) {
            return false;
        }
        DocGenFlsGuard.assertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Type__c' });
        List<DocGen_Template__c> templates = [
            SELECT Id, Type__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            return false;
        }
        String t = templates[0].Type__c;
        if (t != 'Word' && !DocGenService.isHtmlBacked(t) && t != 'PowerPoint') {
            return false;
        }
        String body = loadActiveBody(t, templateId);
        return String.isNotBlank(body) && body.contains(CHART_OPEN_PREFIX);
    }

    /**
     * Extracts the ContentVersion Ids from a chartCvMap so a caller can reap them.
     * Values are `cvId|WxH`; the dimensions are for the image markup, not the CV.
     */
    public static List<Id> chartCvIdsFrom(Map<String, String> chartCvMap) {
        List<Id> ids = new List<Id>();
        if (chartCvMap == null) {
            return ids;
        }
        for (String v : chartCvMap.values()) {
            if (String.isBlank(v)) {
                continue;
            }
            String rawId = v.contains('|') ? v.substringBefore('|') : v;
            try {
                ids.add(Id.valueOf(rawId));
            } catch (Exception ignored) {
                // Malformed entry — nothing to reap, and a bad Id must not abort cleanup
                // of the well-formed ones alongside it.
                continue;
            }
        }
        return ids;
    }

    public static Map<String, String> prepareChartImagesServerSide(Id templateId, Id recordId) {
        if (templateId == null || recordId == null) {
            throw DocGenService.ahe('Template and record IDs are required.');
        }

        // USER_MODE template read, as in prepareChartImages: this runs as the user who started the batch.
        // The FLS gate on the chart's TARGET-object data lives downstream in
        // DocGenDataRetriever.getRecordData and the bucket-resolver SOQL.
        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Type__c', 'Base_Object_API__c', 'Query_Config__c' }
        );
        List<DocGen_Template__c> templates = [
            SELECT Id, Type__c, Base_Object_API__c, Query_Config__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            throw DocGenService.ahe('Template not found or access denied.');
        }
        DocGen_Template__c template = templates[0];

        Map<String, String> chartCvMap = new Map<String, String>();
        // Word, HTML, and PowerPoint flow through the PNG-via-CV pipeline.
        // Excel embedding is not wired on this path yet.
        if (
            template.Type__c != 'Word' &&
            !DocGenService.isHtmlBacked(template.Type__c) &&
            template.Type__c != 'PowerPoint'
        ) {
            return chartCvMap;
        }

        String body = loadActiveBody(template.Type__c, templateId);
        if (String.isBlank(body) || !body.contains(CHART_OPEN_PREFIX)) {
            return chartCvMap;
        }

        Map<String, Object> recordData = DocGenDataRetriever.getRecordData(
            recordId,
            template.Base_Object_API__c,
            template.Query_Config__c
        );

        // Every chart's file is built in the loop and saved with one insert after it (Checkmarx 501).
        List<ContentVersion> files = new List<ContentVersion>();
        List<String> signatures = new List<String>();
        List<String> dimensions = new List<String>();
        for (ParsedChartTag tag : findTopLevelChartTags(body)) {
            // Mirror renderChartAsRequest's style normalization so cross-tab
            // styles still produce a Word-embeddable PNG (degrades to `bar`
            // for now; pivot/clustered/stacked PNG emitters land in a
            // follow-up).
            List<Map<String, Object>> buckets = DocGenChartBucketResolver.resolveBucketsForTag(
                recordData,
                tag.relName,
                tag.fieldApi,
                tag.modifiersRaw
            );
            Map<String, String> rasterOpts = new Map<String, String>();
            for (String k : tag.options.keySet()) {
                rasterOpts.put(k, tag.options.get(k));
            }
            String rasterStyle = (tag.style != null && SVG_STYLES.contains(tag.style)) ? tag.style : 'bar';
            rasterOpts.put('style', rasterStyle);
            // Default scale=1 for the server-side path. The rasterizer's
            // bar/column emitters default to 2x supersampling which is great
            // for one-off browser-canvas rasterization but blows the 10s sync
            // CPU budget when stacking multiple charts in one Apex
            // transaction (single 6-bucket bar at scale=2 measured ~11s on
            // staging). The author can still opt back in per-tag via
            // `:scale=2` for higher quality when chart count is low.
            if (!rasterOpts.containsKey('scale')) {
                rasterOpts.put('scale', '1');
            }

            Map<String, Object> meta = DocGenChartRasterizer.emitWithMeta(buckets, rasterOpts);
            Blob png = (Blob) meta.get('png');
            Integer logicalW = (Integer) meta.get('logicalWidth');
            Integer logicalH = (Integer) meta.get('logicalHeight');
            if (png == null) {
                continue;
            }

            String signature = tagSignature(tag.relName, tag.fieldApi, tag.style, tag.options);
            if (signatures.contains(signature)) {
                // An identical tag (same relationship, field, style and options) draws the
                // same image; the merge maps both tags to one file, so don't save a second.
                continue;
            }
            files.add(chartImageFile(recordId, signature, png));
            signatures.add(signature);
            dimensions.add(logicalW + 'x' + logicalH);
        }
        if (files.isEmpty()) {
            return chartCvMap;
        }
        // Security review (Checkmarx 501): one insert for all of this record's charts. The batches call
        // this once per record by design: each record's charts are drawn from its own data and deleted in
        // that record's finally (see deleteChartImages).
        Database.insert(files, AccessLevel.USER_MODE);
        for (Integer i = 0; i < files.size(); i++) {
            chartCvMap.put(signatures[i], String.valueOf(files[i].Id) + '|' + dimensions[i]);
        }
        return chartCvMap;
    }

    /**
     * Saves a base64-encoded PNG as a ContentVersion linked to the source
     * record. Returns the CV Id for the LWC to pass back into the generate
     * call (and later into `deleteChartImages` for cleanup).
     *
     * Title shape: `docgen_chart_<recordId-15>_<signature-16>`. This lets the
     * cleanup schedulable reap orphans (browser-closed-mid-flow) with one
     * LIKE query without scanning the whole ContentVersion table.
     * FirstPublishLocationId is intentionally NULL so the chart PNG does not
     * show up in the source record's Files related list during the brief
     * window it exists.
     */
    @AuraEnabled
    public static Id uploadChartImage(Id recordId, String signature, String base64Png) {
        if (recordId == null || String.isBlank(signature) || String.isBlank(base64Png)) {
            throw DocGenService.ahe('Record ID, signature, and PNG data are required.');
        }
        ContentVersion cv = chartImageFile(recordId, signature, EncodingUtil.base64Decode(base64Png));
        // Package-internal transient chart CV — USER_MODE enforces calling user's
        // ContentVersion insert access (standard object users can typically create).
        Database.insert(cv, AccessLevel.USER_MODE);
        return cv.Id;
    }

    // The unsaved transient chart file for one chart of one record.
    private static ContentVersion chartImageFile(Id recordId, String signature, Blob png) {
        if (signature.length() > 24 || !signature.replaceAll('[^A-Za-z0-9]', '').equalsIgnoreCase(signature)) {
            // Defense in depth: signature is concatenated into the CV title, so
            // restrict it to alphanumerics to prevent SOQL LIKE pattern abuse
            // from a tampered LWC payload. Real signatures are 16 hex chars.
            throw DocGenService.ahe('Invalid chart signature.');
        }
        String recordKey = String.valueOf(recordId).substring(0, 15);
        return new ContentVersion(
            Title = CV_TITLE_PREFIX + recordKey + '_' + signature,
            PathOnClient = 'chart.png',
            VersionData = png
        );
    }

    /**
     * Reaps the transient chart CVs after the merge finishes. Idempotent —
     * silently skips IDs already deleted by the cleanup schedulable or by a
     * concurrent re-render.
     */
    @AuraEnabled
    public static void deleteChartImages(List<Id> cvIds) {
        if (cvIds == null || cvIds.isEmpty()) {
            return;
        }
        List<ContentVersion> existing;
        try {
            existing = [
                SELECT Id, ContentDocumentId, Title
                FROM ContentVersion
                WHERE Id IN :cvIds AND Title LIKE :(CV_TITLE_PREFIX + '%')
                WITH USER_MODE
            ];
        } catch (QueryException qe) {
            // Caller lacks access — treat as already-deleted, do not surface
            // a deletion error to the user-facing LWC.
            return;
        }
        if (existing.isEmpty()) {
            return;
        }
        Set<Id> docIds = new Set<Id>();
        for (ContentVersion cv : existing) {
            if (cv.ContentDocumentId != null) {
                docIds.add(cv.ContentDocumentId);
            }
        }
        if (!docIds.isEmpty()) {
            List<ContentDocument> docs = [SELECT Id FROM ContentDocument WHERE Id IN :docIds WITH USER_MODE];
            if (!docs.isEmpty()) {
                // Cleanup of transient chart CVs the same caller just created —
                // USER_MODE delete enforces calling user's ContentDocument access.
                // Security review (Checkmarx 502): one delete for all the files passed in. The batches
                // call this once per record, in that record's finally, on purpose: a failed record still
                // cleans up and a long job never piles up chart files. DocGenChartCvReaper is the backstop.
                Database.delete(docs, true, AccessLevel.USER_MODE);
            }
        }
    }

    /**
     * Stable 16-hex-char signature for a chart tag. Same relationship/field/
     * style/options produces the same signature regardless of option order in
     * the source template — necessary because the LWC and the merge engine
     * each compute the signature independently from their own parse of the
     * tag, and both sides must agree on which CV maps to which tag.
     */
    public static String tagSignature(String relName, String fieldApi, String style, Map<String, String> options) {
        List<String> sortedKeys = new List<String>(options == null ? new Set<String>() : options.keySet());
        sortedKeys.sort();
        List<String> kvs = new List<String>();
        for (String k : sortedKeys) {
            kvs.add(k.toLowerCase() + '=' + options.get(k));
        }
        String basis =
            (relName == null ? '' : relName.toLowerCase()) +
            ':' +
            (fieldApi == null ? '' : fieldApi.toLowerCase()) +
            ':' +
            (style == null ? 'bar' : style.toLowerCase()) +
            ':' +
            String.join(kvs, '&');
        Blob digest = Crypto.generateDigest('SHA-256', Blob.valueOf(basis));
        return EncodingUtil.convertToHex(digest).substring(0, 16);
    }

    // =====================================================================
    // Internals
    // =====================================================================

    /**
     * Dispatches to the right active-version body loader for chart-tag scanning,
     * so prepareChartImages / prepareChartImagesServerSide see the same body text
     * the merge engine processes. HTML → raw template HTML; PowerPoint → all slide
     * XML concatenated; everything else (Word) → word/document.xml.
     */
    private static String loadActiveBody(String templateType, Id templateId) {
        if (DocGenService.isHtmlBacked(templateType)) {
            return loadActiveHtmlBody(templateId);
        }
        if (templateType == 'PowerPoint') {
            return loadActivePptxBody(templateId);
        }
        return loadActiveWordBody(templateId);
    }

    /**
     * PowerPoint body loader — concatenates every pre-decomposed slide part
     * (docgen_tmpl_xml_<versionId>_ppt__slides__slideN.xml) so findTopLevelChartTags
     * can locate {Chart:...} tags across all slides. Mirrors loadActiveWordBody;
     * the merge-time expander in processXml de-fragments <a:t> runs and recomputes
     * the same signature, so contiguous tags match the CV uploaded here. (PPTX charts)
     */
    private static String loadActivePptxBody(Id templateId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Template_Version__c.sObjectType,
            new Set<String>{ 'Template__c', 'Is_Active__c' }
        );
        List<DocGen_Template_Version__c> vs = [
            SELECT Id
            FROM DocGen_Template_Version__c
            WHERE Template__c = :templateId AND Is_Active__c = TRUE
            WITH USER_MODE
            LIMIT 1
        ];
        if (vs.isEmpty()) {
            return null;
        }
        // ppt/slides/slide1.xml → docgen_tmpl_xml_<vid>_ppt__slides__slide1.xml
        // (the '/' → '__' encoding from DocGenService pre-decomposition).
        String slidePrefix = 'docgen_tmpl_xml_' + vs[0].Id + '_ppt__slides__slide';
        /* code-analyzer-suppress ApexFlsViolation */
        List<ContentVersion> cvs = [
            SELECT VersionData
            FROM ContentVersion
            WHERE Title LIKE :(slidePrefix + '%') AND IsLatest = TRUE
            WITH USER_MODE
        ];
        if (cvs.isEmpty()) {
            return null;
        }
        String body = '';
        for (ContentVersion cv : cvs) {
            if (cv.VersionData != null) {
                body += cv.VersionData.toString();
            }
        }
        return body;
    }

    private static String loadActiveWordBody(Id templateId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Template_Version__c.sObjectType,
            new Set<String>{ 'Template__c', 'Is_Active__c' }
        );
        List<DocGen_Template_Version__c> vs = [
            SELECT Id
            FROM DocGen_Template_Version__c
            WHERE Template__c = :templateId AND Is_Active__c = TRUE
            WITH USER_MODE
            LIMIT 1
        ];
        if (vs.isEmpty()) {
            return null;
        }
        String xmlTitle = 'docgen_tmpl_xml_' + vs[0].Id + '_word__document.xml';
        // The pre-decomposed XML file is read in USER_MODE: the user only scans template files they can see.
        /* code-analyzer-suppress ApexFlsViolation */
        List<ContentVersion> cvs = [
            SELECT VersionData
            FROM ContentVersion
            WHERE Title = :xmlTitle AND IsLatest = TRUE
            WITH USER_MODE
            LIMIT 1
        ];
        if (cvs.isEmpty() || cvs[0].VersionData == null) {
            return null;
        }
        return cvs[0].VersionData.toString();
    }

    /**
     * HTML template body loader — pulls the raw template HTML from the CV
     * referenced by the active version's Content_Version_Id__c. Mirrors the
     * load path DocGenService uses (see line 7300+) so chart-tag scanning
     * sees the same body text the merge engine processes.
     */
    private static String loadActiveHtmlBody(Id templateId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Template_Version__c.sObjectType,
            new Set<String>{ 'Template__c', 'Is_Active__c', 'Content_Version_Id__c' }
        );
        List<DocGen_Template_Version__c> vs = [
            SELECT Id, Content_Version_Id__c
            FROM DocGen_Template_Version__c
            WHERE Template__c = :templateId AND Is_Active__c = TRUE
            WITH USER_MODE
            LIMIT 1
        ];
        if (vs.isEmpty() || String.isBlank(vs[0].Content_Version_Id__c)) {
            return null;
        }
        Id sourceCvId = (Id) vs[0].Content_Version_Id__c;
        /* code-analyzer-suppress ApexFlsViolation */
        List<ContentVersion> cvs = [
            SELECT VersionData
            FROM ContentVersion
            WHERE Id = :sourceCvId
            WITH USER_MODE
            LIMIT 1
        ];
        if (cvs.isEmpty() || cvs[0].VersionData == null) {
            return null;
        }
        return cvs[0].VersionData.toString();
    }

    /**
     * Scans `body` for {Chart:...} tags at brace-depth 0 — i.e. not inside any
     * {#section}...{/section} block. Charts inside loop bodies are skipped
     * intentionally; their bucket data is loop-iteration-scoped and only
     * resolvable during processXml recursion. Returns the parsed pieces of
     * each top-level chart, in document order.
     */
    private static List<ParsedChartTag> findTopLevelChartTags(String body) {
        List<ParsedChartTag> out = new List<ParsedChartTag>();
        Integer len = body.length();
        Integer cursor = 0;
        Integer depth = 0;
        while (cursor < len) {
            Integer nextBrace = body.indexOf('{', cursor);
            if (nextBrace == -1) {
                break;
            }
            cursor = nextBrace;
            Integer tagClose = body.indexOf('}', cursor);
            if (tagClose == -1) {
                break;
            }
            String tagFull = body.substring(cursor, tagClose + 1);
            // Section opener / closer — track depth, skip everything inside.
            if (cursor + 2 <= len && body.substring(cursor, cursor + 2) == '{#') {
                depth++;
            } else if (cursor + 2 <= len && body.substring(cursor, cursor + 2) == '{/') {
                if (depth > 0) {
                    depth--;
                }
            } else if (depth == 0 && tagFull.startsWith(CHART_OPEN_PREFIX)) {
                ParsedChartTag parsed = parseChartTag(tagFull);
                if (parsed != null) {
                    out.add(parsed);
                }
            }
            cursor = tagClose + 1;
        }
        return out;
    }

    /**
     * Parses one {Chart:rel:field[:style[:opts]]} tag. Returns null when the
     * tag is malformed — prepareChartImages skips bad tags silently and lets
     * the main merge engine surface the same error during processXml (which
     * already has authoritative error reporting for chart tags).
     */
    private static ParsedChartTag parseChartTag(String fullTag) {
        // Strip leading "{Chart:" and trailing "}". `inner` is an Apex reserved
        // identifier; `tagInner` is the local name.
        String tagInner = fullTag.substring(CHART_OPEN_PREFIX.length(), fullTag.length() - 1);
        tagInner = decodeEntities(tagInner);
        List<String> parts = splitLimit(tagInner, ':', 4);
        if (parts.size() < 2) {
            return null;
        }
        ParsedChartTag t = new ParsedChartTag();
        t.relName = parts[0].trim();
        t.fieldApi = parts[1].trim();
        t.style = (parts.size() >= 3 && String.isNotBlank(parts[2])) ? parts[2].trim().toLowerCase() : 'bar';
        t.modifiersRaw = parts.size() >= 4 ? parts[3] : '';
        if (String.isBlank(t.relName) || String.isBlank(t.fieldApi)) {
            return null;
        }
        t.options = parseOptions(t.modifiersRaw);
        return t;
    }

    /**
     * Resolves buckets for one parsed chart tag and emits the SVG. Returns
     * null when the bucket resolution comes back empty AND there's no
     * `{:else}` fallback expected from the SVG emitter — the SVG emitter
     * still produces an "empty state" placeholder so the chart never silently
     * disappears, but at this layer a null guard would be safer if we ever
     * needed to filter zero-data charts from the LWC pipeline. For PR 1 we
     * always emit (and ship the placeholder) so authors see a clear "No data"
     * box rather than wondering why the chart is gone.
     */
    private static ChartImageRequest renderChartAsRequest(ParsedChartTag tag, Map<String, Object> recordData) {
        List<Map<String, Object>> buckets = DocGenChartBucketResolver.resolveBucketsForTag(
            recordData,
            tag.relName,
            tag.fieldApi,
            tag.modifiersRaw
        );
        // The SVG serializer expects the style to be in the options map so its
        // dispatch can route by it. Styles known to the emitter ship per
        // follow-up commit; styles still served by the HTML+CSS path
        // (pivot/clustered/stacked cross-tabs) fall back to `bar` here so a
        // Word render still produces something visible rather than crashing.
        Map<String, String> svgOptions = new Map<String, String>();
        for (String k : tag.options.keySet()) {
            svgOptions.put(k, tag.options.get(k));
        }
        String svgStyle = (tag.style != null && SVG_STYLES.contains(tag.style)) ? tag.style : 'bar';
        svgOptions.put('style', svgStyle);
        String svg = DocGenSvgChartSerializer.emit(buckets, svgOptions);

        ChartImageRequest req = new ChartImageRequest();
        req.signature = tagSignature(tag.relName, tag.fieldApi, tag.style, tag.options);
        req.svgString = svg;
        // Parse the actual emitted dimensions out of the <svg ...> root so
        // the LWC rasterizes at the right size AND the Word substitution gets
        // accurate WxH for {%FieldName:WxH} sizing. Each style auto-computes
        // its own height (bar grows by bucket count, pie/donut by legend
        // length, etc.), so the SVG itself is the source of truth.
        Integer parsedW = parseSvgDimension(svg, 'width');
        Integer parsedH = parseSvgDimension(svg, 'height');
        req.width = parsedW > 0 ? parsedW : 500;
        req.height = parsedH > 0 ? parsedH : 200;
        return req;
    }

    /**
     * Pulls `width="N"` or `height="N"` out of the SVG root element. The
     * emitter always sets these as the first attributes, so a simple
     * substring search is enough — no XML parsing needed.
     */
    private static Integer parseSvgDimension(String svg, String attr) {
        if (svg == null) {
            return 0;
        }
        String needle = attr + '="';
        Integer at = svg.indexOf(needle);
        if (at == -1 || at > 100) {
            return 0;
        }
        Integer start = at + needle.length();
        Integer endAt = svg.indexOf('"', start);
        if (endAt == -1) {
            return 0;
        }
        try {
            return Integer.valueOf(svg.substring(start, endAt));
        } catch (Exception e) {
            return 0;
        }
    }

    private static Integer safeInt(String raw, Integer fallback) {
        try {
            return Integer.valueOf(raw);
        } catch (Exception e) {
            return fallback;
        }
    }

    /**
     * Parses "k=v&k=v" into a Map. Mirrors DocGenChartTagExpander.parseOptions;
     * kept private here to avoid widening the expander's surface for one
     * internal helper.
     */
    private static Map<String, String> parseOptions(String raw) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(raw)) {
            return out;
        }
        for (String chunk : raw.split('&')) {
            Integer eq = chunk.indexOf('=');
            if (eq <= 0) {
                continue;
            }
            String k = chunk.substring(0, eq).trim();
            String v = chunk.substring(eq + 1).trim();
            if (String.isNotBlank(k)) {
                out.put(k, v);
            }
        }
        return out;
    }

    /**
     * Decode the same entity set DocGenChartTagExpander handles, so a Google-
     * Docs-exported template ({Chart:Rel:Field:bar:colors=#aaa&amp;width=400})
     * round-trips correctly through the pre-flight scan.
     */
    private static String decodeEntities(String s) {
        if (s == null || s.indexOf('&') == -1) {
            return s;
        }
        return s.replace('&amp;', '&')
            .replace('&lt;', '<')
            .replace('&gt;', '>')
            .replace('&quot;', '"')
            .replace('&apos;', '\'')
            .replace('&#39;', '\'')
            .replace('&#34;', '"')
            .replace('&#38;', '&');
    }

    private static List<String> splitLimit(String s, String delim, Integer maxParts) {
        List<String> out = new List<String>();
        if (s == null) {
            return out;
        }
        Integer cursor = 0;
        Integer len = s.length();
        while (out.size() < maxParts - 1) {
            Integer at = s.indexOf(delim, cursor);
            if (at == -1) {
                break;
            }
            out.add(s.substring(cursor, at));
            cursor = at + delim.length();
        }
        out.add(s.substring(cursor, len));
        return out;
    }

    /**
     * Payload returned to the LWC per chart tag found in the template body.
     */
    public class ChartImageRequest {
        @AuraEnabled
        public String signature;
        @AuraEnabled
        public String svgString;
        @AuraEnabled
        public Integer width;
        @AuraEnabled
        public Integer height;
    }

    /**
     * Chart tag metadata for the client-side (Chart.js) rendering path.
     *
     * Unlike `prepareChartImages`, this deliberately does NOT call
     * `DocGenDataRetriever.getRecordData` — that is the whole point. Resolving
     * buckets in Apex requires either the child rows in heap (which blows the
     * 6 MB sync limit past ~1,800 rows) or a SOQL `GROUP BY` (impossible when
     * the grouped field is a long textarea). The browser instead pages the
     * child rows via `DocGenController.getChildRecordPage`, buckets them in JS,
     * and rasterizes with Chart.js — constant Apex heap at any row count.
     *
     * Returns everything the client needs to do that: the same `signature` the
     * merge pipeline keys `chartCvMap` on, plus the child object / lookup field
     * to page against.
     */
    public class ChartTagInfo {
        @AuraEnabled
        public String signature;
        @AuraEnabled
        public String relName;
        @AuraEnabled
        public String fieldApi;
        @AuraEnabled
        public String style;
        @AuraEnabled
        public String childObject;
        @AuraEnabled
        public String lookupField;
        @AuraEnabled
        public Map<String, String> options;
        // 'chart'  — needs a rendered PNG, returned via chartCvMap.
        // 'bucket' — a {#ChartBucket:...} table; needs the counts only, returned
        //            via chartBucketMap. Both are aggregated in the same sweep.
        @AuraEnabled
        public String kind;
    }

    /**
     * Lists every top-level {Chart:...} tag in the template's active body,
     * annotated with the child object + lookup field to page against.
     *
     * Cheap by design: one template row, one active-body load, zero record
     * data. Safe to call before deciding which rendering path to take.
     */
    @AuraEnabled
    public static List<ChartTagInfo> getChartTagsForTemplate(Id templateId) {
        List<ChartTagInfo> out = new List<ChartTagInfo>();
        if (templateId == null) {
            return out;
        }

        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Type__c', 'Base_Object_API__c' }
        );
        List<DocGen_Template__c> templates = [
            SELECT Id, Type__c, Base_Object_API__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH USER_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            throw DocGenService.ahe('Template not found or access denied.');
        }
        DocGen_Template__c template = templates[0];

        String body = loadActiveBody(template.Type__c, templateId);
        if (String.isBlank(body)) {
            return out;
        }
        Boolean hasChart = body.contains(CHART_OPEN_PREFIX);
        Boolean hasBucket = body.contains(BUCKET_OPEN_PREFIX);
        if (!hasChart && !hasBucket) {
            return out;
        }

        // Resolve the base object's child relationships once so each tag can be
        // mapped to the object + lookup the client pages against.
        Map<String, Schema.ChildRelationship> relMap = new Map<String, Schema.ChildRelationship>();
        Schema.SObjectType parentType = Schema.getGlobalDescribe().get(template.Base_Object_API__c);
        if (parentType != null) {
            for (Schema.ChildRelationship cr : parentType.getDescribe().getChildRelationships()) {
                if (cr.getRelationshipName() != null) {
                    relMap.put(cr.getRelationshipName().toLowerCase(), cr);
                }
            }
        }

        if (hasChart) {
            for (ParsedChartTag tag : findTopLevelChartTags(body)) {
                ChartTagInfo info = new ChartTagInfo();
                info.kind = 'chart';
                info.signature = tagSignature(tag.relName, tag.fieldApi, tag.style, tag.options);
                info.relName = tag.relName;
                info.fieldApi = tag.fieldApi;
                info.style = String.isBlank(tag.style) ? 'bar' : tag.style;
                info.options = tag.options == null ? new Map<String, String>() : tag.options;
                applyRelationship(info, relMap);
                out.add(info);
            }
        }

        // {#ChartBucket:...} tables need the same counts but no image. Reported
        // so one paging sweep can satisfy both, and so a table next to a chart
        // renders from identical numbers.
        if (hasBucket) {
            for (DocGenChartBucketResolver.BucketTagRef ref : DocGenChartBucketResolver.findTopLevelBucketTags(body)) {
                ChartTagInfo info = new ChartTagInfo();
                info.kind = 'bucket';
                info.signature = ref.signature;
                info.relName = ref.relName;
                info.fieldApi = ref.fieldApi;
                info.style = 'bucket';
                info.options = ref.mods == null ? new Map<String, String>() : ref.mods;
                applyRelationship(info, relMap);
                out.add(info);
            }
        }
        return out;
    }

    private static void applyRelationship(ChartTagInfo info, Map<String, Schema.ChildRelationship> relMap) {
        Schema.ChildRelationship cr = relMap.get(info.relName == null ? '' : info.relName.toLowerCase());
        if (cr != null) {
            info.childObject = String.valueOf(cr.getChildSObject());
            info.lookupField = String.valueOf(cr.getField());
        }
    }

    private class ParsedChartTag {
        String relName;
        String fieldApi;
        String style;
        String modifiersRaw;
        Map<String, String> options;
    }
}
