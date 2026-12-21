public with sharing class DocGenBulkController {
    /**
     * Returns all Portwood templates for the bulk generation UI.
     * @return List of DocGen_Template__c records ordered by name
     */
    @AuraEnabled(cacheable=true)
    public static List<DocGen_Template__c> getBulkTemplates() {
        // v2.0.1 — per-field FLS enforcement on SOQL reads (the "Apex SOQL
        // USER_MODE Missing" finding category). DocGenFlsGuard.assertAccessible
        // calls Schema.SObjectField.getDescribe().isAccessible() on every field
        // the SELECT lists; throws DocGenException with the offending field name
        // before any query runs. SYSTEM_MODE on the SOQL sidesteps the
        // package-build @TestSetup FLS-propagation issue documented in
        // DocGenFlsGuard.cls.
        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{
                'Name',
                'Base_Object_API__c',
                'Description__c',
                'Output_Format__c',
                'Type__c',
                'Query_Config__c',
                'Test_Record_Id__c',
                'Category__c',
                'Sort_Order__c',
                'Lock_Output_Format__c',
                'Required_Permission_Sets__c',
                'Record_Filter__c'
            }
        );
        // Is_Active__c mirrors the single-record runner exactly
        // (getTemplatesForObjectInternal uses `!= FALSE`). Without it a
        // DEACTIVATED template stayed selectable here — and this is the bulk
        // screen, so the blast radius is a job across thousands of records rather
        // than one document.
        //
        // `!= FALSE`, NOT `= TRUE OR = NULL`. Is_Active__c is a CHECKBOX, and SOQL
        // treats `= NULL` on a Boolean as `= FALSE` — so the OR-NULL form matched
        // every row and filtered nothing. It looked right, deployed clean, and the
        // test kept failing until the predicate itself was checked against a
        // known-inactive record.
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> all = [
            SELECT
                Id,
                Name,
                Base_Object_API__c,
                Description__c,
                Output_Format__c,
                Type__c,
                Query_Config__c,
                Test_Record_Id__c,
                Category__c,
                Sort_Order__c,
                Lock_Output_Format__c,
                Required_Permission_Sets__c,
                Record_Filter__c
            FROM DocGen_Template__c
            WHERE Is_Active__c != FALSE
            WITH SYSTEM_MODE
            ORDER BY Sort_Order__c ASC NULLS LAST, Name ASC
            LIMIT 2000
        ];

        // Bulk has no single record, so pass null to apply only sharing + audience filters.
        return DocGenController.filterTemplatesForSender(all, null);
    }

    /**
     * Validates a SOQL WHERE clause filter and returns the count of matching records.
     * @param objectName The SObject API name to query against
     * @param condition The WHERE clause condition to validate
     * @return The number of records matching the filter
     */
    @AuraEnabled
    public static Integer validateFilter(String objectName, String condition) {
        if (String.isBlank(objectName)) {
            return 0;
        }
        return countMatchingRecords(objectName, condition, null);
    }

    /**
     * Returns true when a WHERE-clause token names a field on the object described by
     * fieldMap, either directly (Name, RecordTypeId) or as a relationship path whose first
     * hop is a lookup on that object:
     *   - custom relationships:   My_Lookup__r.Name  → My_Lookup__c
     *   - standard relationships: RecordType.DeveloperName → RecordTypeId,
     *                             Owner.Name → OwnerId, Account.Name → AccountId (#535)
     * Shared by the bulk filter validator and DocGenController's WHERE validator so the
     * two allowlists stay identical. Mirrors the standard-relationship rule the ORDER BY
     * validators already apply.
     */
    public static Boolean isAllowedFieldPath(String token, Map<String, Schema.SObjectField> fieldMap) {
        if (String.isBlank(token) || fieldMap == null) {
            return false;
        }
        Boolean isPath = token.contains('.');
        String baseField = (isPath ? token.substringBefore('.') : token).toLowerCase();
        if (fieldMap.containsKey(baseField)) {
            return true;
        }
        // Custom relationship traversal: My_Lookup__r → My_Lookup__c
        if (baseField.endsWith('__r') && fieldMap.containsKey(baseField.removeEnd('__r') + '__c')) {
            return true;
        }
        // Standard relationship traversal: RecordType → RecordTypeId. Only for dotted paths,
        // and only when the matching ...Id field really is a lookup.
        if (isPath) {
            Schema.SObjectField idField = fieldMap.get(baseField + 'id');
            if (idField != null && idField.getDescribe().getType() == Schema.DisplayType.REFERENCE) {
                return true;
            }
        }
        return false;
    }

    /**
     * Error text for a filter token that failed isAllowedFieldPath. Adds a hint when the
     * token targets Record Types on an object that has none (no RecordTypeId field).
     */
    public static String invalidFieldMessage(String prefix, String token, Map<String, Schema.SObjectField> fieldMap) {
        String msg = prefix + token;
        if (token != null && token.toLowerCase().startsWith('recordtype') && !fieldMap.containsKey('recordtypeid')) {
            msg += '. This object has no Record Types, so it cannot be filtered by Record Type.';
        }
        return msg;
    }

    /**
     * Allowlist validation: extracts field-name tokens from a WHERE clause and validates
     * each against the provided Schema field map. Tokens that look like values (quoted strings,
     * numbers, dates, booleans, null, bind variables) are skipped.
     */
    @TestVisible
    private static void validateWhereClauseFields(String whereClause, Map<String, Schema.SObjectField> fieldMap) {
        // Strip quoted string literals so they don't confuse the tokenizer
        String stripped = whereClause.replaceAll('\'[^\']*\'', '\'\'');
        // Tokenize on whitespace, parentheses, commas and comparison operators — so
        // RecordTypeId='012…' (no spaces round the operator) yields the field token on its own
        List<String> tokens = stripped.split('[\\s(),=<>!]+');
        // SOQL operators and keywords to skip
        Set<String> skipTokens = new Set<String>{
            '=',
            '!=',
            '<',
            '>',
            '<=',
            '>=',
            'LIKE',
            'IN',
            'NOT',
            'AND',
            'OR',
            'NULL',
            'TRUE',
            'FALSE',
            'INCLUDES',
            'EXCLUDES',
            'LAST_N_DAYS',
            'NEXT_N_DAYS',
            'TODAY',
            'YESTERDAY',
            'TOMORROW',
            'LAST_WEEK',
            'THIS_WEEK',
            'NEXT_WEEK',
            'LAST_MONTH',
            'THIS_MONTH',
            'NEXT_MONTH',
            'LAST_QUARTER',
            'THIS_QUARTER',
            'NEXT_QUARTER',
            'LAST_YEAR',
            'THIS_YEAR',
            'NEXT_YEAR',
            'LAST_90_DAYS',
            'NEXT_90_DAYS',
            'LAST_N_MONTHS',
            'NEXT_N_MONTHS',
            'LAST_N_QUARTERS',
            'NEXT_N_QUARTERS',
            'LAST_N_YEARS',
            'NEXT_N_YEARS',
            ''
        };
        for (String token : tokens) {
            String t = token.trim();
            if (String.isBlank(t)) {
                continue;
            }
            String upper = t.toUpperCase();
            // Skip SOQL keywords, operators, quoted literals, numbers, date literals, bind vars
            if (skipTokens.contains(upper)) {
                continue;
            }
            if (t.startsWith('\'') || t.startsWith(':')) {
                continue;
            }
            if (t.isNumeric() || Pattern.matches('[0-9]{4}-[0-9]{2}-[0-9]{2}.*', upper)) {
                continue;
            }
            if (Pattern.matches('LAST_N_.*:\\d+', upper) || Pattern.matches('NEXT_N_.*:\\d+', upper)) {
                continue;
            }
            // This looks like a field name — allowlist validate against Schema
            if (!isAllowedFieldPath(t, fieldMap)) {
                throw DocGenService.ahe(invalidFieldMessage('Invalid field in filter condition: ', t, fieldMap));
            }
        }
    }

    /** Validates the selection the Bulk Generation screen will submit. */
    @AuraEnabled
    public static Integer validateTemplateFilter(Id templateId, String condition) {
        try {
            DocGenFlsGuard.assertAccessible(
                DocGen_Template__c.sObjectType,
                new Set<String>{ 'Base_Object_API__c', 'Record_Filter__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            List<DocGen_Template__c> templates = [
                SELECT Base_Object_API__c, Record_Filter__c
                FROM DocGen_Template__c
                WHERE Id = :templateId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (templates.isEmpty()) {
                throw new DocGenException('Template not found.');
            }
            DocGen_Template__c template = templates[0];
            return countMatchingRecords(template.Base_Object_API__c, condition, template.Record_Filter__c);
        } catch (DocGenException e) {
            throw DocGenService.ahe(e);
        }
    }

    private static Integer countMatchingRecords(String objectName, String condition, String templateFilter) {
        SObjectType objectType = String.isBlank(objectName) ? null : Schema.getGlobalDescribe().get(objectName);
        if (objectType == null) {
            throw DocGenService.ahe('Invalid or inaccessible object.');
        }
        try {
            String whereClause = DocGenBulkCondition.combineRouted(objectName, condition, templateFilter);
            // Filters without a sub-select keep the field allowlist they have always had;
            // sub-select filters were validated field by field by the parser (#600).
            if (
                String.isNotBlank(condition) &&
                !DocGenBulkCondition.hasSubquery(condition) &&
                !DocGenBulkCondition.hasSubquery(templateFilter)
            ) {
                validateWhereClauseFields(condition, objectType.getDescribe().fields.getMap());
            }
            String query = 'SELECT Count() FROM ' + objectType.getDescribe().getName();
            if (String.isNotBlank(whereClause)) {
                query += ' WHERE ' + whereClause;
            }
            return Database.countQuery(query, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection - Schema object name, parsed filter, user-mode query
        } catch (QueryException e) {
            throw DocGenService.ahe(e, 'The filter condition could not be run');
        } catch (DocGenException e) {
            throw DocGenService.ahe(e);
        }
    }

    /**
     * Sanitization of dynamic WHERE conditions to prevent SOQL injection.
     * Two layers: (1) keyword blocklist rejects structural SOQL/DML keywords,
     * (2) the related-record picker validates field names against Schema describe.
     */
    public static String sanitizeCondition(String condition) {
        try {
            return sanitizeConditionInternal(condition);
        } catch (DocGenException e) {
            throw DocGenService.ahe(e);
        }
    }

    public static String sanitizeConditionInternal(String condition) {
        if (String.isBlank(condition)) {
            return condition;
        }
        // Reject dangerous characters (statement termination, comments)
        if (condition.contains(';') || condition.contains('--') || condition.contains('/*')) {
            throw new DocGenException('Invalid filter condition.');
        }
        // Normalize whitespace for keyword matching (tabs, newlines, multiple spaces -> single space)
        String normalized = condition.replaceAll('\\s+', ' ').toUpperCase().trim();
        // Reject conditions containing SOQL/DML keywords that don't belong in a WHERE clause
        List<String> disallowed = new List<String>{
            'SELECT ',
            'INSERT ',
            'UPDATE ',
            'DELETE ',
            'MERGE ',
            'UNDELETE ',
            'WITH ',
            'GROUP BY ',
            'ORDER BY ',
            'LIMIT ',
            'OFFSET ',
            'FOR UPDATE',
            'HAVING ',
            'TYPEOF '
        };
        for (String keyword : disallowed) {
            if (normalized.contains(keyword)) {
                throw new DocGenException('Invalid filter condition.');
            }
        }
        return condition;
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Sort order (parent-level ORDER BY for the bulk query)
    //
    // The bulk query had no ORDER BY at all, so records were processed in
    // whatever order the QueryLocator returned them — effectively record Id, i.e.
    // creation order. That is invisible for individual files but decides page
    // order in a merged PDF: DocGenBatch stamps a zero-padded counter on each
    // HTML snippet as it processes records, and DocGenMergeJob assembles by that
    // title. Sorting the locator therefore sorts the packet, with no change to
    // the merge pipeline itself.
    // ─────────────────────────────────────────────────────────────────────────

    /** Relationship hops permitted in one sort field path (Account.Owner.Name = 2). */
    private static final Integer MAX_SORT_HOPS = 2;

    /** Sort terms permitted in one clause — bounded so the result fits Sort_Order__c (255). */
    private static final Integer MAX_SORT_TERMS = 3;

    /**
     * Validates a SOQL ORDER BY clause against the base object's schema and returns
     * it in canonical form (correct field casing, explicit direction and NULLS
     * handling on every term).
     *
     * Deliberately NOT DocGenDataRetriever.sanitizeClause(…, 'ORDER BY', …), which
     * validates the CHILD-relationship sort clauses stored in a Query Config. That
     * one keeps a free-text clause intact for an author editing raw SOQL; this one
     * backs a field picker, so it can canonicalize, verify the field is actually
     * sortable, and check what follows a relationship hop rather than only the
     * token before the dot.
     *
     * Accepts only characters used by field paths, commas, spaces, and sort
     * keywords. Each path is resolved against Schema describe so an unknown
     * field fails at submit time.
     *
     * @param objectName The base SObject the bulk query runs against
     * @param sortOrder Author-supplied clause, with or without a leading "ORDER BY"
     * @return The canonical clause, or null when nothing was supplied
     */
    public static String normalizeSortOrder(String objectName, String sortOrder) {
        if (String.isBlank(sortOrder)) {
            return null;
        }
        SObjectType objType = String.isBlank(objectName) ? null : Schema.getGlobalDescribe().get(objectName);
        if (objType == null) {
            throw new DocGenException('Invalid or inaccessible object: ' + objectName);
        }
        String clause = sortOrder.trim();
        // Authors paste the whole clause as readily as just the field list.
        if (clause.length() > 9 && clause.substring(0, 9).equalsIgnoreCase('ORDER BY ')) {
            clause = clause.substring(9).trim();
        }
        if (!Pattern.matches('[A-Za-z0-9_., ]+', clause)) {
            throw new DocGenException('Invalid characters in sort order: ' + sortOrder);
        }

        List<String> terms = new List<String>();
        Set<String> seenPaths = new Set<String>();
        for (String rawTerm : clause.split(',')) {
            String term = rawTerm.trim();
            if (String.isBlank(term)) {
                continue;
            }
            if (terms.size() >= MAX_SORT_TERMS) {
                throw new DocGenException('A sort order may combine at most ' + MAX_SORT_TERMS + ' fields.');
            }
            terms.add(normalizeSortTerm(objType, term, seenPaths));
        }
        if (terms.isEmpty()) {
            return null;
        }

        // Deterministic tie-break. Sorting 200 Opportunities by Account.Name leaves
        // every same-account group in arbitrary order, so two runs of the same job
        // can produce two different packets. Appending the base object's own name
        // field makes the order reproducible; skipped when the author already
        // supplied more than one term, or when that field is already in the clause.
        if (terms.size() == 1) {
            String tieBreak = nameFieldPath(objType);
            if (tieBreak != null && !seenPaths.contains(tieBreak.toLowerCase())) {
                terms.add(tieBreak + ' ASC NULLS LAST');
            }
        }

        String result = String.join(terms, ', ');
        if (result.length() > 255) {
            throw new DocGenException('Sort order is too long — use fewer or shorter fields.');
        }
        return result;
    }

    /**
     * Canonicalizes one `Field [ASC|DESC] [NULLS FIRST|LAST]` term.
     */
    private static String normalizeSortTerm(SObjectType objType, String term, Set<String> seenPaths) {
        List<String> tokens = term.split(' +');
        String path = validateSortFieldPath(objType, tokens[0]);
        if (!seenPaths.add(path.toLowerCase())) {
            throw new DocGenException('Duplicate sort field: ' + tokens[0]);
        }

        String direction = 'ASC';
        String nullsClause = null;
        Integer i = 1;
        if (i < tokens.size() && (tokens[i].equalsIgnoreCase('ASC') || tokens[i].equalsIgnoreCase('DESC'))) {
            direction = tokens[i].toUpperCase();
            i++;
        }
        if (i < tokens.size() && tokens[i].equalsIgnoreCase('NULLS')) {
            i++;
            if (i >= tokens.size() || !(tokens[i].equalsIgnoreCase('FIRST') || tokens[i].equalsIgnoreCase('LAST'))) {
                throw new DocGenException('NULLS must be followed by FIRST or LAST: ' + term);
            }
            nullsClause = ' NULLS ' + tokens[i].toUpperCase();
            i++;
        }
        if (i < tokens.size()) {
            throw new DocGenException('Unrecognized sort option: ' + tokens[i]);
        }
        // SOQL sorts blanks first on an ascending sort, which would open a merged
        // packet with the records that have nothing in the sort field. Default the
        // empties to the back unless the author asked for the opposite.
        if (nullsClause == null) {
            nullsClause = ' NULLS LAST';
        }
        return path + ' ' + direction + nullsClause;
    }

    /**
     * Resolves a (possibly relationship-traversing) sort field path against Schema
     * and returns it with the API's own casing. Throws for anything unknown,
     * unsortable, or beyond MAX_SORT_HOPS.
     *
     * Polymorphic lookups (OwnerId on Case, WhatId on Task) are carried as a LIST
     * of candidate types: SOQL only permits traversing one when the field being
     * reached exists on every type the lookup can point at, so that is exactly the
     * condition checked at each hop.
     */
    @TestVisible
    private static String validateSortFieldPath(SObjectType objType, String path) {
        List<String> parts = path.split('\\.');
        if (parts.size() > MAX_SORT_HOPS + 1) {
            throw new DocGenException('A sort field may traverse at most ' + MAX_SORT_HOPS + ' relationships: ' + path);
        }
        List<SObjectType> currentTypes = new List<SObjectType>{ objType };
        List<String> canonical = new List<String>();

        for (Integer i = 0; i < parts.size(); i++) {
            String part = parts[i];
            if (String.isBlank(part)) {
                throw new DocGenException('Invalid sort field: ' + path);
            }
            Boolean isLast = (i == parts.size() - 1);

            if (isLast) {
                String resolvedName = null;
                for (SObjectType t : currentTypes) {
                    Schema.SObjectField f = t.getDescribe().fields.getMap().get(part.toLowerCase());
                    if (f == null) {
                        throw new DocGenException('Unknown sort field: ' + path);
                    }
                    Schema.DescribeFieldResult dfr = f.getDescribe();
                    if (!dfr.isSortable()) {
                        throw new DocGenException('This field cannot be sorted on: ' + path);
                    }
                    resolvedName = dfr.getName();
                }
                canonical.add(resolvedName);
            } else {
                List<SObjectType> nextTypes = new List<SObjectType>();
                String relationshipName = null;
                for (SObjectType t : currentTypes) {
                    Schema.DescribeFieldResult rel = findRelationshipField(t, part);
                    if (rel == null) {
                        throw new DocGenException('Unknown relationship in sort field: ' + part);
                    }
                    relationshipName = rel.getRelationshipName();
                    nextTypes.addAll(rel.getReferenceTo());
                }
                canonical.add(relationshipName);
                currentTypes = nextTypes;
            }
        }
        return String.join(canonical, '.');
    }

    /**
     * Finds the lookup field on objType whose relationship name matches relName
     * (`Account` -> AccountId, `Custom__r` -> Custom__c). Null when there is none.
     */
    private static Schema.DescribeFieldResult findRelationshipField(SObjectType objType, String relName) {
        for (Schema.SObjectField f : objType.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult dfr = f.getDescribe();
            if (dfr.getType() != Schema.DisplayType.REFERENCE || dfr.getReferenceTo().isEmpty()) {
                continue;
            }
            if (relName.equalsIgnoreCase(dfr.getRelationshipName())) {
                return dfr;
            }
        }
        return null;
    }

    /** The object's sortable name field (`Name`, `CaseNumber`, …), or null when it has none. */
    private static String nameFieldPath(SObjectType objType) {
        for (Schema.SObjectField f : objType.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult dfr = f.getDescribe();
            if (dfr.isNameField() && dfr.isSortable()) {
                return dfr.getName();
            }
        }
        return null;
    }

    /**
     * Field options for the bulk runner's Sort By picker: every sortable field on
     * the base object, plus the name field of each lookup's parent so the common
     * "order these Opportunities by Account name" case is one click rather than a
     * hand-typed relationship path.
     *
     * @param objectName The base SObject the bulk query runs against
     * @return Picklist-shaped options, ordered by label
     */
    @AuraEnabled(cacheable=true)
    public static List<SortFieldOption> getSortableFields(String objectName) {
        try {
            SObjectType objType = String.isBlank(objectName) ? null : Schema.getGlobalDescribe().get(objectName);
            if (objType == null) {
                return new List<SortFieldOption>();
            }
            List<SortFieldOption> options = new List<SortFieldOption>();
            List<Schema.DescribeFieldResult> lookups = new List<Schema.DescribeFieldResult>();

            for (Schema.SObjectField f : objType.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult dfr = f.getDescribe();
                if (!dfr.isSortable() || !dfr.isAccessible()) {
                    continue;
                }
                options.add(new SortFieldOption(dfr.getLabel(), dfr.getName()));
                // Single-target lookups only: a polymorphic one needs the reached
                // field to exist on every candidate type, which is more than a
                // picker entry can promise.
                if (dfr.getType() == Schema.DisplayType.REFERENCE && dfr.getReferenceTo().size() == 1) {
                    lookups.add(dfr);
                }
            }

            for (Schema.DescribeFieldResult lookup : lookups) {
                if (String.isBlank(lookup.getRelationshipName())) {
                    continue;
                }
                SObjectType parent = lookup.getReferenceTo()[0];
                for (Schema.SObjectField pf : parent.getDescribe().fields.getMap().values()) {
                    Schema.DescribeFieldResult pdfr = pf.getDescribe();
                    if (!pdfr.isNameField() || !pdfr.isSortable() || !pdfr.isAccessible()) {
                        continue;
                    }
                    options.add(
                        new SortFieldOption(
                            lookup.getLabel() + ' > ' + pdfr.getLabel(),
                            lookup.getRelationshipName() + '.' + pdfr.getName()
                        )
                    );
                    break;
                }
            }

            options.sort();
            return options;
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error loading sortable fields.');
        }
    }

    /** One entry in the bulk runner's Sort By picker. */
    public class SortFieldOption implements Comparable {
        @AuraEnabled
        public String label { get; set; }
        @AuraEnabled
        public String value { get; set; }

        public SortFieldOption(String label, String value) {
            this.label = label;
            this.value = value;
        }

        public Integer compareTo(Object other) {
            SortFieldOption o = (SortFieldOption) other;
            Integer byLabel = this.label.compareTo(o.label);
            // Labels are not unique on a Salesforce object; fall back to the API
            // name so the picker order is stable rather than describe-order.
            return byLabel != 0 ? byLabel : this.value.compareTo(o.value);
        }
    }

    /**
     * Analyzes a bulk job for governor limit risks before execution.
     * Checks SOQL queries, DML statements, heap (merge mode), and record count.
     * @param templateId The Portwood template record ID
     * @param recordCount Total number of records to be processed
     * @param batchSize Records per batch execution
     * @param mergePdf Whether merge mode is enabled
     * @param duplexPadding Whether Combined-PDF duplex padding is on (#382) — its
     *        merge renders a PDF per record and stitches them, which has a much
     *        lower record ceiling than the HTML-concatenation merge.
     * @return JobAnalysis with per-check results and overall verdict
     */
    @AuraEnabled
    public static JobAnalysis analyzeJob(
        Id templateId,
        Integer recordCount,
        Integer batchSize,
        Boolean mergePdf,
        Boolean duplexPadding
    ) {
        // canProceed gates the Run button and is reserved for HARD blockers only —
        // conditions no batch size or record set can work around (unsupported
        // template/mode combination, or the platform's own QueryLocator ceiling).
        //
        // The SOQL / DML / heap items below are ESTIMATES computed in this
        // synchronous Aura request and are systematically pessimistic about the
        // async job they describe: they measure a synchronous transaction against
        // the background heap limit (#771), multiply DocGenBatch's once-per-execute() fixed
        // costs by batch size, and ignore both the shared dataCache (which drops
        // per-record SOQL to ~0) and DocGenBulkGiantFallbackJob (which already
        // re-runs heap-failed records one per Queueable). They stay visible as
        // 'error' items so the panel keeps its diagnostic value, but they must not
        // disable the button — the server enforces none of them, so the Flow
        // action happily runs the exact same job the UI was refusing.
        JobAnalysis analysis = new JobAnalysis();
        analysis.recordCount = recordCount;
        analysis.items = new List<AnalysisItem>();
        analysis.canProceed = true;

        if (templateId == null || recordCount == null || recordCount <= 0) {
            analysis.summary = 'No records to process.';
            return analysis;
        }

        Integer safeBatchSize = (batchSize != null && batchSize >= 1 && batchSize <= 200) ? batchSize : 1;
        Boolean isMerge = (mergePdf == true);

        // The heap limit the background job will run with (#771). This request is
        // synchronous, so Limits.getLimitHeapSize() here returns the synchronous
        // limit, not the batch's: read the limit a bulk job recorded instead. The
        // thresholds keep the old ratios to the limit (10 / 7 / 9 MB of 12 MB), so
        // until a job has recorded the limit the panel behaves exactly as before.
        Long asyncHeapBytes = asyncHeapLimitBytes();
        Decimal heapLimitMb = asyncHeapBytes / (1024.0 * 1024.0);
        String heapLimitLabel = heapMbLabel(heapLimitMb);
        Decimal heapErrorMb = heapLimitMb * 10.0 / 12.0;
        Decimal heapWarningMb = heapLimitMb * 7.0 / 12.0;
        Decimal heapSuggestMb = heapLimitMb * 9.0 / 12.0;

        try {
            DocGenFlsGuard.assertAccessible(
                DocGen_Template__c.sObjectType,
                new Set<String>{ 'Query_Config__c', 'Test_Record_Id__c', 'Output_Format__c', 'Type__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            List<DocGen_Template__c> tempList = [
                SELECT Query_Config__c, Test_Record_Id__c, Output_Format__c, Type__c
                FROM DocGen_Template__c
                WHERE Id = :templateId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            DocGen_Template__c temp = tempList[0];
            Boolean isFillablePdfTemplate = temp.Type__c == 'PDF';

            if (isMerge && isFillablePdfTemplate) {
                AnalysisItem formatItem = new AnalysisItem();
                formatItem.label = 'Template Format';
                formatItem.status = 'error';
                formatItem.message =
                    'Fillable PDF templates can be generated in bulk as Individual Files. ' +
                    'Merged PDF and Merge Only modes are not supported for fillable PDF templates.';
                analysis.items.add(formatItem);
                analysis.canProceed = false;
            }

            // PowerPoint / Excel have no DOCX→HTML conversion, so there is nothing to
            // merge into a combined PDF. A genuine hard blocker, not an estimate.
            if (isMerge && (temp.Type__c == 'PowerPoint' || temp.Type__c == 'Excel')) {
                AnalysisItem mergeItem = new AnalysisItem();
                mergeItem.label = 'Template Format';
                mergeItem.status = 'error';
                mergeItem.message =
                    temp.Type__c +
                    ' templates cannot be combined into a single PDF. ' +
                    'Switch to Individual Files to get one file per record.';
                analysis.items.add(mergeItem);
                analysis.canProceed = false;
            }

            // --- 1. SOQL Queries per batch execution ---
            Integer queriesPerRecord = countQueriesPerRecord(temp.Query_Config__c);
            // Overhead: template load (~3 queries first batch, cached after), job update (1)
            Integer overhead = 4;
            Integer soqlPerBatch = (queriesPerRecord * safeBatchSize) + overhead;
            Integer soqlLimit = 100; // async limit

            AnalysisItem soqlItem = new AnalysisItem();
            soqlItem.label = 'SOQL Queries';
            soqlItem.estimated = soqlPerBatch;
            soqlItem.limitVal = soqlLimit;
            if (soqlPerBatch > soqlLimit) {
                soqlItem.status = 'error';
                soqlItem.message =
                    soqlPerBatch +
                    ' / ' +
                    soqlLimit +
                    ' per batch — worst case exceeds the limit. This estimate assumes every record ' +
                    're-runs the full query tree; the batch job caches shared data and usually issues ' +
                    'far fewer. Reduce batch size to ' +
                    Math.max(1, Math.floor((soqlLimit - overhead) / queriesPerRecord)) +
                    ' or lower if the job fails.';
            } else if (soqlPerBatch >= 80) {
                soqlItem.status = 'warning';
                soqlItem.message =
                    soqlPerBatch +
                    ' / ' +
                    soqlLimit +
                    ' per batch — approaching limit. Consider reducing batch size.';
            } else {
                soqlItem.status = 'ok';
                soqlItem.message = soqlPerBatch + ' / ' + soqlLimit + ' per batch.';
            }
            analysis.items.add(soqlItem);

            // --- 2. DML Statements per batch execution ---
            // Each record: 1 CV insert. Merge mode: +1 HTML snippet CV per record. Job update: 1.
            Integer dmlPerRecord = isMerge ? 2 : 1;
            Integer dmlPerBatch = (dmlPerRecord * safeBatchSize) + 1;
            Integer dmlLimit = 150;

            AnalysisItem dmlItem = new AnalysisItem();
            dmlItem.label = 'DML Statements';
            dmlItem.estimated = dmlPerBatch;
            dmlItem.limitVal = dmlLimit;
            if (dmlPerBatch > dmlLimit) {
                dmlItem.status = 'error';
                dmlItem.message = dmlPerBatch + ' / ' + dmlLimit + ' per batch — exceeds the limit. Reduce batch size.';
            } else if (dmlPerBatch >= 120) {
                dmlItem.status = 'warning';
                dmlItem.message = dmlPerBatch + ' / ' + dmlLimit + ' per batch — approaching limit.';
            } else {
                dmlItem.status = 'ok';
                dmlItem.message = dmlPerBatch + ' / ' + dmlLimit + ' per batch.';
            }
            analysis.items.add(dmlItem);

            // --- 3. Record Count ---
            AnalysisItem countItem = new AnalysisItem();
            countItem.label = 'Record Count';
            countItem.estimated = recordCount;
            countItem.limitVal = 50000;
            if (recordCount > 50000) {
                countItem.status = 'error';
                countItem.message = recordCount + ' records — exceeds 50,000 batch query locator limit.';
                analysis.canProceed = false;
            } else if (recordCount > 10000) {
                countItem.status = 'warning';
                countItem.message = recordCount + ' records — large job, may take a while.';
            } else {
                countItem.status = 'ok';
                countItem.message = recordCount + ' records.';
            }
            analysis.items.add(countItem);

            // --- 3b. Duplex packet ceiling (#382) ---
            // A duplex packet renders a PDF per record and assembles them ALL in
            // one Queueable (background heap, #771). The real ceiling is driven by
            // output SIZE, not record count — a lightweight text document packs
            // ~400, a branded template with a logo and an embedded font
            // (~180 KB/doc) fails near 60. When the template has a Test Record we
            // render one and size the ceiling to it; otherwise we fall back to a
            // conservative record-count cap. This runs unconditionally — it must
            // NOT sit behind the Test_Record_Id__c gate below, or a template with
            // no test record gets no block at all.
            if (isMerge && duplexPadding == true) {
                AnalysisItem dItem = new AnalysisItem();
                dItem.label = 'Duplex Packet';
                dItem.estimated = recordCount;

                Integer maxDocs = 400; // count-based fallback / absolute cap
                Long perDocBytes = null;
                if (String.isNotBlank(temp.Test_Record_Id__c)) {
                    try {
                        // Estimate the per-document size from ONE HTML render — never a
                        // real Blob.toPdf here. analyzeJob is @AuraEnabled and runs
                        // synchronously in the panel request; Blob.toPdf is the heaviest,
                        // most OOM-prone step and its LimitException can be uncatchable,
                        // which would take the whole pre-flight panel down. The HTML
                        // output length is a safe over-estimate of the PDF byte size
                        // (base64 fonts/images inflate the HTML more than the PDF), and
                        // over-estimating only tightens the ceiling (#382).
                        String oneDocHtml = DocGenService.generateHtmlForRecord(
                            templateId,
                            temp.Test_Record_Id__c,
                            null
                        );
                        perDocBytes = (oneDocHtml == null) ? null : (Long) oneDocHtml.length();
                        oneDocHtml = null;
                        maxDocs = duplexPacketMaxDocs(perDocBytes, asyncHeapBytes);
                    } catch (Exception e) {
                        // A heap failure rendering ONE record is itself a signal the
                        // template is heavy — cap hard rather than fall back to 400.
                        String m = (e.getMessage() == null) ? '' : e.getMessage().toLowerCase();
                        maxDocs = m.contains('heap') ? 50 : 400;
                    }
                }
                Integer warnDocs = Math.max(1, (Integer) (maxDocs * 0.65));
                dItem.limitVal = maxDocs;
                String sizeNote = (perDocBytes != null)
                    ? ' (~' + ((Integer) (perDocBytes / 1024)) + ' KB per document)'
                    : '';

                if (recordCount > maxDocs) {
                    dItem.status = 'error';
                    dItem.message =
                        recordCount +
                        ' documents' +
                        sizeNote +
                        ' — a duplex packet is assembled in one job, and this template tops out near ' +
                        maxDocs +
                        '. Turn off Duplex Padding, switch to Individual Files, or narrow the filter.';
                    analysis.canProceed = false;
                } else if (recordCount > warnDocs) {
                    dItem.status = 'warning';
                    dItem.message =
                        recordCount +
                        ' documents' +
                        sizeNote +
                        ' — large duplex packet, near this template\'s ~' +
                        maxDocs +
                        ' ceiling. If assembly fails, run Individual Files or split the filter.';
                } else {
                    dItem.status = 'ok';
                    dItem.message =
                        recordCount +
                        ' documents' +
                        sizeNote +
                        ' — within the duplex packet limit (~' +
                        maxDocs +
                        ').';
                }
                analysis.items.add(dItem);
            }

            // --- 4. Heap estimation ---
            if (isMerge && isFillablePdfTemplate) {
                AnalysisItem heapItem = new AnalysisItem();
                heapItem.label = 'Heap Estimate';
                heapItem.status = 'error';
                heapItem.message = 'Merged bulk output is unavailable for fillable PDF templates.';
                analysis.items.add(heapItem);
            } else if (String.isNotBlank(temp.Test_Record_Id__c)) {
                try {
                    // Measure actual heap consumed by generation (queries + template + rendering)
                    Integer heapBefore = Limits.getHeapSize();
                    String html = DocGenService.generateHtmlForRecord(templateId, temp.Test_Record_Id__c, null);
                    Integer heapAfter = Limits.getHeapSize();
                    // Generation heap = full cost (queries + parsing + rendering) — used for batch estimate
                    Long generationBytes = Math.max(heapAfter - heapBefore, html.length() * 2);
                    // Snippet size = just the HTML output — used for merge estimate
                    // Merge Queueable only reads back saved HTML snippets, not full generation heap
                    Long snippetBytes = html.length() * 2; // UTF-16

                    if (isMerge && duplexPadding != true) {
                        // Merge heap: Queueable reads all HTML snippets + concatenates + Blob.toPdf()
                        // (Duplex packets are sized by the unconditional 3b check above.)
                        AnalysisItem heapItem = new AnalysisItem();
                        heapItem.label = 'Merge Heap';
                        heapItem.limitVal = heapLimitMb.setScale(1);
                        // snippetBytes × records × 1.5 (overhead for string concat + PDF render)
                        Decimal totalMb = ((snippetBytes * recordCount) * 1.5) / (1024.0 * 1024.0);
                        heapItem.estimated = totalMb.setScale(2);

                        if (totalMb >= heapErrorMb) {
                            heapItem.status = 'error';
                            heapItem.message =
                                totalMb.setScale(1) +
                                'MB / ' +
                                heapLimitLabel +
                                'MB — high risk of heap failure. Records that run out of heap are ' +
                                'automatically retried one at a time, so the job can still finish. To lower the ' +
                                'risk, reduce record count or switch to Individual Files.';
                        } else if (totalMb >= heapWarningMb) {
                            heapItem.status = 'warning';
                            heapItem.message =
                                totalMb.setScale(1) +
                                'MB / ' +
                                heapLimitLabel +
                                'MB — moderate usage, monitor job.';
                        } else {
                            heapItem.status = 'ok';
                            heapItem.message = totalMb.setScale(1) + 'MB / ' + heapLimitLabel + 'MB — safe.';
                        }
                        analysis.items.add(heapItem);
                    }

                    // Per-batch heap: measured heap × batch size (each execute() gets a fresh
                    // background heap, #771)
                    AnalysisItem batchHeapItem = new AnalysisItem();
                    batchHeapItem.label = 'Batch Heap';
                    batchHeapItem.limitVal = heapLimitMb.setScale(1);
                    Decimal batchMb = ((generationBytes * safeBatchSize) * 1.3) / (1024.0 * 1024.0);
                    batchHeapItem.estimated = batchMb.setScale(2);

                    if (batchMb >= heapErrorMb) {
                        batchHeapItem.status = 'error';
                        // Suggesting a batch size the user is already at is a dead end —
                        // it reads as "do something" while offering nothing to do. When a
                        // single record alone trips the estimate, say so instead.
                        Integer suggestedBatch = Math.max(
                            1,
                            Integer.valueOf(Math.floor(heapSuggestMb / (batchMb / safeBatchSize)))
                        );
                        batchHeapItem.message =
                            batchMb.setScale(1) +
                            'MB / ' +
                            heapLimitLabel +
                            'MB per batch — ' +
                            (suggestedBatch < safeBatchSize
                                ? 'reduce batch size to ' + suggestedBatch + ' or lower.'
                                : 'one record alone approaches the async heap ceiling. This figure is measured ' +
                                  'in a synchronous request and overstates the batch job, which gets a fresh ' +
                                  heapLimitLabel +
                                  'MB per execution; records that do run out of heap are retried individually.');
                    } else if (batchMb >= heapWarningMb) {
                        batchHeapItem.status = 'warning';
                        batchHeapItem.message =
                            batchMb.setScale(1) +
                            'MB / ' +
                            heapLimitLabel +
                            'MB per batch — consider reducing batch size.';
                    } else {
                        batchHeapItem.status = 'ok';
                        batchHeapItem.message = batchMb.setScale(1) + 'MB / ' + heapLimitLabel + 'MB per batch.';
                    }
                    analysis.items.add(batchHeapItem);
                } catch (Exception e) {
                    AnalysisItem heapItem = new AnalysisItem();
                    heapItem.label = 'Heap Estimate';
                    heapItem.status = 'warning';
                    heapItem.message = 'Could not estimate — test record may be inaccessible.';
                    analysis.items.add(heapItem);
                }
            } else {
                AnalysisItem heapItem = new AnalysisItem();
                heapItem.label = 'Heap Estimate';
                heapItem.status = 'warning';
                heapItem.message = 'No test record on template — heap estimate unavailable.';
                analysis.items.add(heapItem);
            }

            // --- Build summary ---
            Integer errors = 0;
            Integer warnings = 0;
            for (AnalysisItem item : analysis.items) {
                if (item.status == 'error') {
                    errors++;
                } else if (item.status == 'warning') {
                    warnings++;
                }
            }
            // "Cannot proceed" is now driven by canProceed (hard blockers only), not by
            // the error count — an over-limit ESTIMATE is a risk to flag, not a veto.
            if (!analysis.canProceed) {
                analysis.summary = 'Cannot proceed — see the blocking item(s) below.';
            } else if (errors > 0) {
                analysis.summary =
                    'You can run this, but ' +
                    errors +
                    ' estimate(s) exceed a limit — the job may need a smaller batch size to finish cleanly.';
            } else if (warnings > 0) {
                analysis.summary = 'Should work, but ' + warnings + ' item(s) need attention.';
            } else {
                analysis.summary = 'All checks passed. Safe to proceed.';
            }
        } catch (Exception e) {
            analysis.summary = 'Analysis error: ' + e.getMessage();
        }
        return analysis;
    }

    /**
     * The largest duplex packet this template can assemble in one Queueable,
     * from the size of one document, against the pre-#771 12 MB background heap.
     * analyzeJob uses the two-argument form with the recorded limit.
     */
    @TestVisible
    private static Integer duplexPacketMaxDocs(Long perDocBytes) {
        return duplexPacketMaxDocs(perDocBytes, DEFAULT_ASYNC_HEAP_BYTES);
    }

    /**
     * The largest duplex packet this template can assemble in one Queueable,
     * from the size of one document (#382). The merge job holds the whole packet
     * as a hex string inside the background heap (`heapLimitBytes`, #771); the
     * limit less 1 MB is the safe budget after GC variance, which is the 11 MB
     * this always used against a 12 MB heap. The merged output is smaller than the sum of the parts
     * (font deduplication, structural overlap), so the peak works out near ~1.2x
     * a part per document.
     *
     * `perDocBytes` is the HTML-render length, not a real PDF size — analyzeJob
     * must not run Blob.toPdf synchronously (see caller). The HTML length is a
     * conservative over-estimate of the PDF (base64 fonts/images weigh more in
     * the HTML), so the ceiling errs toward blocking a borderline packet rather
     * than letting the batch OOM. Never returns above 400 (the count-based cap
     * that's been load-tested) or below 1.
     */
    @TestVisible
    private static Integer duplexPacketMaxDocs(Long perDocBytes, Long heapLimitBytes) {
        if (perDocBytes == null || perDocBytes <= 0) {
            return 400;
        }
        Long heapBytes = (heapLimitBytes == null || heapLimitBytes <= 0) ? DEFAULT_ASYNC_HEAP_BYTES : heapLimitBytes;
        Long budgetBytes = Math.max(1024L * 1024, heapBytes - 1024L * 1024);
        Long peakPerDoc = (perDocBytes * 12) / 10;
        Integer bySize = (Integer) (budgetBytes / peakPerDoc);
        return Math.max(1, Math.min(400, bySize));
    }

    // ── Background heap limit (#771) ─────────────────────────────────────────
    // analyzeJob runs synchronously, where Limits.getLimitHeapSize() is the
    // synchronous limit (10 MB in current orgs), while the bulk job it sizes runs
    // in the background (25 MB in current orgs, 12 MB in older ones). The bulk
    // batches record the limit they actually got, and analyzeJob reads it back.

    /** The background heap analyzeJob assumed before #771, used until a bulk job records the real one. */
    @TestVisible
    private static final Long DEFAULT_ASYNC_HEAP_BYTES = 12L * 1024 * 1024;

    /** The background heap limit a bulk job recorded, or the 12 MB default when none has run yet. */
    @TestVisible
    private static Long asyncHeapLimitBytes() {
        try {
            DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
            Decimal recorded = (settings == null) ? null : settings.Async_Heap_Limit_Bytes__c;
            if (recorded != null && recorded > 0) {
                return recorded.longValue();
            }
        } catch (Exception e) {
            // Intentionally swallowed: settings unreadable — fall back to the 12 MB default below
            return DEFAULT_ASYNC_HEAP_BYTES;
        }
        return DEFAULT_ASYNC_HEAP_BYTES;
    }

    /** A heap size in MB for the pre-check messages: 12 → "12", 23.84 → "23.8". */
    private static String heapMbLabel(Decimal mb) {
        return String.valueOf(mb.setScale(1)).removeEnd('.0');
    }

    /**
     * Called at the top of each bulk batch execute(): saves the heap limit this
     * background transaction runs with, so analyzeJob can size its estimates
     * against it (#771). Does nothing outside a batch or Queueable, writes only
     * when the value changes, and never throws — a failed write just leaves the
     * pre-check on its previous value.
     */
    public static void recordAsyncHeapLimit() {
        if (!System.isBatch() && !System.isQueueable()) {
            return;
        }
        recordAsyncHeapLimit(Limits.getLimitHeapSize());
    }

    @TestVisible
    private static void recordAsyncHeapLimit(Long limitBytes) {
        if (limitBytes == null || limitBytes <= 0) {
            return;
        }
        try {
            DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
            if (
                settings.Async_Heap_Limit_Bytes__c != null &&
                settings.Async_Heap_Limit_Bytes__c.longValue() == limitBytes
            ) {
                return;
            }
            settings.Async_Heap_Limit_Bytes__c = limitBytes;
            Set<String> heapFields = new Set<String>{ 'Async_Heap_Limit_Bytes__c' };
            DocGenFlsGuard.assertCreateable(settings, heapFields);
            DocGenFlsGuard.assertUpdateable(settings, heapFields);
            /* code-analyzer-suppress ApexFlsViolation */
            Database.upsert(settings, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            // Intentionally swallowed: recording the limit is best-effort and must never fail a bulk job
            return;
        }
    }

    /**
     * Counts the number of SOQL queries needed per record based on the query config format.
     */
    private static Integer countQueriesPerRecord(String queryConfig) {
        if (String.isBlank(queryConfig)) {
            return 1;
        }
        if (!queryConfig.trim().startsWith('{')) {
            return 1;
        } // V1 flat string

        try {
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(queryConfig);
            Object versionObj = config.get('v');
            Integer version = (versionObj instanceof Integer)
                ? (Integer) versionObj
                : ((Decimal) versionObj).intValue();

            if (version == 2) {
                // V2: 1 base + children + junctions
                Integer count = 1;
                List<Object> children = (List<Object>) config.get('children');
                if (children != null) {
                    count += children.size();
                }
                List<Object> junctions = (List<Object>) config.get('junctions');
                if (junctions != null) {
                    count += junctions.size() * 2;
                } // junction query + target query
                return count;
            } else if (version == 3) {
                // V3: one query per node
                List<Object> nodes = (List<Object>) config.get('nodes');
                return (nodes != null) ? nodes.size() : 1;
            }
        } catch (Exception e) {
            // NOPMD EmptyCatchBlock — intentional fallback to 1 query for unparseable configs
        }
        return 1;
    }

    public class JobAnalysis {
        @AuraEnabled
        public Integer recordCount;
        @AuraEnabled
        public Boolean canProceed = true;
        @AuraEnabled
        public List<AnalysisItem> items;
        @AuraEnabled
        public String summary;
    }

    public class AnalysisItem {
        @AuraEnabled
        public String label;
        @AuraEnabled
        public String status; // 'ok', 'warning', 'error'
        @AuraEnabled
        public String message;
        @AuraEnabled
        public Decimal estimated;
        @AuraEnabled
        public Decimal limitVal;
    }

    // Keep for backward compatibility — delegates to analyzeJob
    @AuraEnabled
    public static HeapEstimate estimateHeapUsage(Id templateId, Integer recordCount) {
        JobAnalysis analysis = analyzeJob(templateId, recordCount, 1, true, false);
        HeapEstimate estimate = new HeapEstimate();
        for (AnalysisItem item : analysis.items) {
            if (item.label == 'Merge Heap') {
                estimate.estimatedHeapMb = item.estimated;
                estimate.isRisk = (item.status == 'error');
                estimate.message = item.message;
                return estimate;
            }
        }
        estimate.message = analysis.summary;
        return estimate;
    }

    public class HeapEstimate {
        @AuraEnabled
        public Decimal estimatedHeapMb;
        @AuraEnabled
        public Boolean isRisk = false;
        @AuraEnabled
        public String message;
    }

    @AuraEnabled
    public static ReportSelection previewReport(Id templateId, Id reportId) {
        try {
            return resolveReportSelection(templateId, reportId);
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Could not preview report records.');
        }
    }

    @AuraEnabled
    public static Id submitReportJob(
        Id templateId,
        Id reportId,
        Integer expectedCount,
        Boolean allowTruncatedReport,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder,
        Boolean duplexPadding
    ) {
        try {
            String reportCondition = confirmedReportCondition(
                templateId,
                reportId,
                expectedCount,
                allowTruncatedReport
            );
            return submitJobInternal(
                templateId,
                reportCondition,
                jobLabel,
                mergePdf,
                batchSize,
                mergeOnly,
                sortOrder,
                duplexPadding,
                true
            );
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error starting bulk generation from the report.');
        }
    }

    private static String confirmedReportCondition(
        Id templateId,
        Id reportId,
        Integer expectedCount,
        Boolean allowTruncatedReport
    ) {
        ReportSelection selection = resolveReportSelection(templateId, reportId);
        if (selection.truncated && allowTruncatedReport != true) {
            throw new DocGenException('Preview the report and confirm that you want to use its first 2,000 rows.');
        }
        if (selection.eligibleCount == 0 || selection.eligibleCount != expectedCount) {
            throw new DocGenException('The eligible record count changed. Preview the report again before running.');
        }
        return selection.condition;
    }

    @AuraEnabled
    public static Id submitBrowserReportJob(
        Id templateId,
        Id reportId,
        Integer expectedCount,
        Boolean allowTruncatedReport,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submitBrowserReportJobWithIndividualFiles(
            templateId,
            reportId,
            expectedCount,
            allowTruncatedReport,
            jobLabel,
            batchSize,
            sortOrder,
            duplexPadding,
            false
        );
    }

    /** #740 — report-sourced browser merge that can also keep each record's PDF. */
    @AuraEnabled
    public static Id submitBrowserReportJobWithIndividualFiles(
        Id templateId,
        Id reportId,
        Integer expectedCount,
        Boolean allowTruncatedReport,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding,
        Boolean keepIndividualFiles
    ) {
        try {
            String condition = confirmedReportCondition(templateId, reportId, expectedCount, allowTruncatedReport);
            return DocGenBrowserPdf.submit(
                templateId,
                condition,
                jobLabel,
                batchSize,
                sortOrder,
                duplexPadding,
                keepIndividualFiles
            );
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error starting browser PDF generation from the report.');
        }
    }

    /**
     * Catchable report entry point for Flow. Resolves a saved report into the same
     * `Id IN (...)` condition the Bulk Generation screen uses. A Flow has no preview
     * step, so it runs against the report's current results instead of a confirmed
     * count, and a report over 2,000 rows needs an explicit opt-in. Throws
     * DocGenException, never AuraHandledException, so the Flow action can report it.
     */
    public static String reportConditionInternal(Id templateId, Id reportId, Boolean allowTruncatedReport) {
        // Running a report after uncommitted DML makes Flow fault the whole interview
        // ("Invocable action released connection with pendingDML"), which bypasses the
        // action's Error Message output. Refuse first, while the error is still catchable.
        if (Limits.getDmlStatements() > 0) {
            throw new DocGenException(
                'A report cannot run after this Flow transaction has created, updated or deleted records. ' +
                    'Run Generate Bulk Documents before those elements, or in a separate transaction such ' +
                    'as a scheduled path.'
            );
        }
        ReportSelection selection = resolveReportSelection(templateId, reportId);
        if (selection.truncated && allowTruncatedReport != true) {
            throw new DocGenException(
                'The report returned more than 2,000 rows. Narrow its filters, or set Allow Truncated Report ' +
                'to True to generate from the first 2,000 rows.'
            );
        }
        if (String.isBlank(selection.condition) || selection.eligibleCount == 0) {
            throw new DocGenException('The report has no records this template can generate.');
        }
        return selection.condition;
    }

    /**
     * Catchable server-side submit for a report-sourced Flow job. Marks the job as
     * report-based so a Print-Ready Packet retries with a smaller batch when it hits
     * the SOQL query limit, as it does from the Bulk Generation screen.
     */
    public static Id submitReportJobInternal(
        Id templateId,
        String reportCondition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submitJobInternal(
            templateId,
            reportCondition,
            jobLabel,
            mergePdf,
            batchSize,
            mergeOnly,
            sortOrder,
            duplexPadding,
            true
        );
    }

    public class ReportSelection {
        private String condition;
        @AuraEnabled
        public Integer eligibleCount = 0;
        @AuraEnabled
        public Boolean truncated = false;
    }

    private static final Integer MAX_REPORT_ROWS = 2000;

    private static ReportSelection resolveReportSelection(Id templateId, Id reportId) {
        if (templateId == null || reportId == null || reportId.getSObjectType() != Report.SObjectType) {
            throw new DocGenException('Select a template and a saved Salesforce report.');
        }
        String baseObject = templateBaseObject(templateId);
        Schema.SObjectType baseType = Schema.getGlobalDescribe().get(baseObject);
        if (baseType == null) {
            throw new DocGenException('The template base object is invalid.');
        }

        Reports.ReportDescribeResult description = Reports.ReportManager.describeReport(reportId);
        if (description.getReportMetadata().getReportFormat() != Reports.ReportFormat.TABULAR) {
            throw new DocGenException('Select a tabular report for bulk generation.');
        }
        Reports.ReportResults results = Reports.ReportManager.runReport(reportId, true);

        List<String> columns = results.getReportMetadata().getDetailColumns();
        Map<String, Reports.DetailColumn> columnInfo = results.getReportExtendedMetadata().getDetailColumnInfo();
        List<Integer> idColumns = new List<Integer>();
        for (Integer index = 0; index < columns.size(); index++) {
            Reports.DetailColumn column = columnInfo.get(columns[index]);
            if (column != null && column.getDataType() == Reports.ColumnDataType.ID_DATA) {
                idColumns.add(index);
            }
        }
        String idHelp = 'Add the ' + baseObject + ' record ID column to the report and save it.';
        if (idColumns.isEmpty()) {
            throw new DocGenException(idHelp);
        }

        ReportSelection selection = new ReportSelection();
        selection.truncated = results.getAllData() != true;
        Reports.ReportFact detail = results.getFactMap().get('T!T');
        if (!(detail instanceof Reports.ReportFactWithDetails)) {
            return selection;
        }
        List<Reports.ReportDetailRow> rows = ((Reports.ReportFactWithDetails) detail).getRows();
        selection.truncated = selection.truncated || rows.size() > MAX_REPORT_ROWS;
        if (rows.isEmpty()) {
            return selection;
        }
        Set<Id> recordIds = matchingReportIds(rows, idColumns, baseType, idHelp);

        // The batch already persists and combines a WHERE condition with the template
        // audience filter. Only typed Salesforce IDs returned by the report enter it.
        List<String> literals = new List<String>();
        for (Id recordId : recordIds) {
            literals.add('\'' + String.valueOf(recordId) + '\'');
        }
        selection.condition = 'Id IN (' + String.join(literals, ',') + ')';
        String eligibleCondition = DocGenBatch.andTemplateFilter(templateId, baseObject, selection.condition);
        selection.eligibleCount = Database.countQuery(
            'SELECT COUNT() FROM ' + baseType.getDescribe().getName() + ' WHERE ' + eligibleCondition,
            AccessLevel.USER_MODE
        );
        return selection;
    }

    private static Set<Id> matchingReportIds(
        List<Reports.ReportDetailRow> rows,
        List<Integer> idColumns,
        Schema.SObjectType baseType,
        String idHelp
    ) {
        Set<Id> matchedIds;
        Integer rowLimit = Math.min(rows.size(), MAX_REPORT_ROWS);
        for (Integer columnIndex : idColumns) {
            Set<Id> candidateIds = new Set<Id>();
            for (Integer rowIndex = 0; rowIndex < rowLimit; rowIndex++) {
                Object value = rows[rowIndex].getDataCells()[columnIndex].getValue();
                if (value == null || String.isBlank(String.valueOf(value))) {
                    continue;
                }
                Id recordId = (Id) String.valueOf(value);
                if (recordId.getSObjectType() != baseType) {
                    candidateIds.clear();
                    break;
                }
                candidateIds.add(recordId);
            }
            if (!candidateIds.isEmpty()) {
                if (matchedIds != null && matchedIds != candidateIds) {
                    throw new DocGenException(
                        'The report has multiple matching record ID columns. Keep one and preview again.'
                    );
                }
                matchedIds = candidateIds;
            }
        }
        if (matchedIds == null) {
            throw new DocGenException(idHelp);
        }
        return matchedIds;
    }

    /**
     * Submits a bulk document generation job for async processing.
     * @param templateId The Portwood template record ID
     * @param condition Optional SOQL WHERE clause to filter records
     * @param jobLabel Optional human-readable label for the job
     * @param mergePdf Whether to merge all outputs into a single PDF
     * @param batchSize Number of records per batch execution (1-200)
     * @param mergeOnly Whether to only generate merged PDF without individual files
     * @param sortOrder Optional SOQL ORDER BY clause controlling processing (and merged page) order
     * @param duplexPadding Combined-PDF only (#382): when true, each odd-length document gets a
     *        blank page before the merge so it starts on the front of a sheet. Null = off.
     * @return The DocGen_Job__c record ID
     */
    @AuraEnabled
    public static Id submitJob(
        Id templateId,
        String condition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder,
        Boolean duplexPadding
    ) {
        // The LWC boundary, and the ONLY place AuraHandledException may be raised.
        try {
            return submitJobInternal(
                templateId,
                condition,
                jobLabel,
                mergePdf,
                batchSize,
                mergeOnly,
                sortOrder,
                duplexPadding
            );
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error starting bulk generation job.');
        }
    }

    /** Generates private PDF sources whose exact versions are combined in the browser. */
    @AuraEnabled
    public static Id submitBrowserMergeJob(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder
    ) {
        return submitBrowserMergeJobWithPadding(templateId, condition, jobLabel, batchSize, sortOrder, false);
    }

    @AuraEnabled
    public static Id submitBrowserMergeJobWithPadding(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submitBrowserMergeJobWithIndividualFiles(
            templateId,
            condition,
            jobLabel,
            batchSize,
            sortOrder,
            duplexPadding,
            false
        );
    }

    /**
     * #740 — Browser merge, optionally also keeping each record's PDF on that record and
     * in the job's Files. One job, one render per record.
     */
    @AuraEnabled
    public static Id submitBrowserMergeJobWithIndividualFiles(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding,
        Boolean keepIndividualFiles
    ) {
        try {
            return submitBrowserMergeJobInternal(
                templateId,
                condition,
                jobLabel,
                batchSize,
                sortOrder,
                duplexPadding,
                keepIndividualFiles
            );
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error starting browser PDF generation.');
        }
    }

    /** Catchable entry point for Flow and other package-internal callers. */
    public static Id submitBrowserMergeJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder
    ) {
        return submitBrowserMergeJobInternal(templateId, condition, jobLabel, batchSize, sortOrder, false);
    }

    public static Id submitBrowserMergeJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submitBrowserMergeJobInternal(
            templateId,
            condition,
            jobLabel,
            batchSize,
            sortOrder,
            duplexPadding,
            false
        );
    }

    public static Id submitBrowserMergeJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Integer batchSize,
        String sortOrder,
        Boolean duplexPadding,
        Boolean keepIndividualFiles
    ) {
        return DocGenBrowserPdf.submit(
            templateId,
            condition,
            jobLabel,
            batchSize,
            sortOrder,
            duplexPadding,
            keepIndividualFiles
        );
    }

    @AuraEnabled
    public static Id retryBrowserMergeJob(Id jobId) {
        try {
            return DocGenBrowserPdf.retry(jobId);
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error retrying browser PDF generation.');
        }
    }

    @AuraEnabled
    public static String getBrowserMergeDownloadUrl(Id jobId) {
        try {
            return DocGenBrowserPdf.downloadUrl(jobId);
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error opening the bulk PDF download.');
        }
    }

    /**
     * Cancels a running bulk job. Allowed for the job's owner or creator and for
     * Portwood administrators. See DocGenJobCancel for how each step stops.
     * @param jobId The DocGen_Job__c to cancel
     */
    @AuraEnabled
    public static void cancelJob(Id jobId) {
        try {
            DocGenJobCancel.cancel(jobId);
        } catch (Exception e) {
            throw DocGenService.ahe(e);
        }
    }

    /**
     * Whether the current user can cancel other people's jobs (a Portwood administrator).
     * The UI uses it to show Cancel on jobs the user did not start; cancelJob re-checks.
     */
    @AuraEnabled(cacheable=true)
    public static Boolean canCancelAnyJob() {
        return DocGenBrowserPdf.isAdministrator();
    }

    /** What the current user can do with one job right now. */
    public class JobActions {
        @AuraEnabled
        public String status;
        @AuraEnabled
        public Boolean isRunning = false;
        @AuraEnabled
        public Boolean isBrowserMerge = false;
        @AuraEnabled
        public Boolean canCancel = false;
        @AuraEnabled
        public Boolean downloadReady = false;
        @AuraEnabled
        public Boolean retryReady = false;
    }

    /**
     * The actions for one job, for the job record page: download the merged PDF,
     * retry missing PDFs, or cancel. Download and retry stay owner-only, as on
     * the Bulk Generation screen.
     * @param jobId The DocGen_Job__c record ID
     */
    @AuraEnabled
    public static JobActions getJobActions(Id jobId) {
        try {
            // Per-field FLS check, then SYSTEM_MODE (sharing still applies: the class is
            // `with sharing`). WITH USER_MODE drops namespaced fields in the package build
            // org and fails with "No such column" (see DocGenFlsGuard).
            DocGenFlsGuard.assertAccessible(
                DocGen_Job__c.sObjectType,
                new Set<String>{
                    'OwnerId',
                    'CreatedById',
                    'Status__c',
                    'Parent_Record_Id__c',
                    'Browser_Merge__c',
                    'Total_Records__c',
                    'Success_Count__c',
                    'Error_Count__c'
                }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            List<DocGen_Job__c> jobs = [
                SELECT
                    OwnerId,
                    CreatedById,
                    Status__c,
                    Parent_Record_Id__c,
                    Browser_Merge__c,
                    Total_Records__c,
                    Success_Count__c,
                    Error_Count__c
                FROM DocGen_Job__c
                WHERE Id = :jobId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            JobActions actions = new JobActions();
            if (jobs.isEmpty()) {
                return actions;
            }
            DocGen_Job__c job = jobs[0];
            Id userId = UserInfo.getUserId();
            Integer total = job.Total_Records__c == null ? 0 : job.Total_Records__c.intValue();
            Integer success = job.Success_Count__c == null ? 0 : job.Success_Count__c.intValue();
            Integer errors = job.Error_Count__c == null ? 0 : job.Error_Count__c.intValue();
            actions.status = job.Status__c;
            actions.isRunning = !FINISHED_JOB_STATUSES.contains(job.Status__c);
            actions.isBrowserMerge = job.Browser_Merge__c == true;
            actions.canCancel = DocGenJobCancel.canCancel(job);
            Boolean owner = actions.isBrowserMerge && job.OwnerId == userId;
            actions.downloadReady =
                owner &&
                job.Status__c == 'Completed' &&
                total > 0 &&
                success == total &&
                errors == 0;
            actions.retryReady =
                owner &&
                job.CreatedById == userId &&
                total > 0 &&
                (job.Status__c == 'Failed' ||
                job.Status__c == 'Completed with Errors');
            return actions;
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error reading the job.');
        }
    }

    private static final Set<String> FINISHED_JOB_STATUSES = new Set<String>{
        'Completed',
        'Completed with Errors',
        'Failed',
        DocGenJobCancel.CANCELLED
    };

    /**
     * The same work, throwing a CATCHABLE exception.
     *
     * AuraHandledException can only be THROWN from an Aura/VF request. Raising it
     * anywhere else — a Flow interview, a queueable, anonymous Apex — does not
     * produce that exception at all; it produces
     *
     *     System.LimitException: Can only throw this exception type from
     *     VisualForce or Aura context
     *
     * and a LimitException is UNCATCHABLE. So a Flow action calling the
     * @AuraEnabled entry point could not report a failure however carefully it
     * was written: its own catch(Exception) never ran and the whole interview
     * faulted. Passing a null or deleted Template Id — the commonest Flow-author
     * mistake — took the entire Flow down instead of setting Success = false.
     *
     * Non-Aura callers (Flow actions above all) MUST call this. Only submitJob
     * converts to AuraHandledException, because only it is answering an LWC.
     */
    public static Id submitJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly
    ) {
        return submitJobInternal(templateId, condition, jobLabel, mergePdf, batchSize, mergeOnly, null, null);
    }

    /**
     * As above, with an ORDER BY clause for the bulk query. Plain-Apex overload —
     * NOT @AuraEnabled, which permits only one method of a given name.
     */
    public static Id submitJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder
    ) {
        return submitJobInternal(templateId, condition, jobLabel, mergePdf, batchSize, mergeOnly, sortOrder, null);
    }

    /**
     * As above, with Combined-PDF duplex padding (#382).
     */
    public static Id submitJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder,
        Boolean duplexPadding
    ) {
        return submitJobInternal(
            templateId,
            condition,
            jobLabel,
            mergePdf,
            batchSize,
            mergeOnly,
            sortOrder,
            duplexPadding,
            false
        );
    }

    private static Id submitJobInternal(
        Id templateId,
        String condition,
        String jobLabel,
        Boolean mergePdf,
        Integer batchSize,
        Boolean mergeOnly,
        String sortOrder,
        Boolean duplexPadding,
        Boolean fromReport
    ) {
        try {
            // #718 — an .html file can only be downloaded from the record page.
            DocGenService.assertTemplateNotHtmlOutput(templateId);
            Boolean isMergeOnly = (mergeOnly == true);
            Boolean isMergeMode = (mergePdf == true) || isMergeOnly;
            if (isMergeMode && isFillablePdfTemplate(templateId)) {
                throw new DocGenException(
                    'Fillable PDF templates can be generated in bulk as Individual Files. ' +
                    'Turn off Merged PDF and Merge Only for this template.'
                );
            }
            // Fail up front rather than per-record. generateHtmlForRecord throws for
            // these too, but only once the batch is already running — which surfaces
            // as N failed records on a job that should never have started.
            String unmergeable = isMergeMode ? unmergeableTemplateType(templateId) : null;
            if (unmergeable != null) {
                throw new DocGenException(
                    unmergeable +
                        ' templates cannot be combined into a single PDF. ' +
                        'Turn off Merged PDF and Merge Only to get one file per record.'
                );
            }

            // Validate the sort clause HERE, where the caller still has somewhere to
            // put the error. DocGenBatch.start() re-validates it, but a throw there
            // aborts the batch after the job record already exists — the author sees
            // a job that never leaves Processing instead of "Unknown sort field".
            String safeSortOrder = String.isBlank(sortOrder)
                ? null
                : normalizeSortOrder(templateBaseObject(templateId), sortOrder);

            // Duplex padding (#382) only applies to a Combined PDF; it is
            // meaningless on an Individual-Files job, so it's dropped there
            // rather than errored.
            Boolean safeDuplex = isMergeMode && duplexPadding == true;

            // #542/#600 — check the selection DocGenBatch.start() will run (job condition and
            // the template's Record Filter together) here, so a filter it would reject fails
            // at submit instead of leaving a job that never leaves Processing.
            assertBulkSelectionValid(templateId, condition);

            // 1. Create Job Record
            DocGen_Job__c job = new DocGen_Job__c(
                Template__c = templateId,
                Query_Condition__c = condition,
                Status__c = 'Queued',
                Merge_Only__c = isMergeOnly,
                Sort_Order__c = safeSortOrder,
                Duplex_Padding__c = safeDuplex
            );
            if (String.isNotBlank(jobLabel)) {
                job.Label__c = jobLabel;
            }
            // v2.0.1 — per-field FLS enforcement (the "FLS Create" finding category
            // from the v1.56 Checkmarx review). DocGenFlsGuard.assertCreateable
            // calls Schema.SObjectField.getDescribe().isCreateable() on every
            // field the DML writes; throws DocGenException with the offending
            // field name before any DML is attempted. SYSTEM_MODE on the DML
            // sidesteps the package-build @TestSetup FLS-propagation issue
            // documented in DocGenFlsGuard.cls.
            DocGenFlsGuard.assertCreateable(
                job,
                new Set<String>{
                    'Template__c',
                    'Query_Condition__c',
                    'Status__c',
                    'Merge_Only__c',
                    'Label__c',
                    'Sort_Order__c',
                    'Duplex_Padding__c'
                }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            Database.insert(job, AccessLevel.SYSTEM_MODE);

            // 2. Run Batch — user-configurable batch size (default 1, max 200)
            Integer size = (batchSize != null && batchSize >= 1 && batchSize <= 200) ? batchSize : 1;
            DocGenBatch batch = new DocGenBatch(job.Id, isMergeMode, isMergeOnly);
            if (fromReport && isMergeOnly) {
                batch.setReportMergeBatchSize(size);
            }
            Database.executeBatch(batch, size);

            return job.Id;
        } catch (Exception e) {
            // Catchable by design — see the note above.
            throw new DocGenException('Error starting bulk generation job. (' + e.getMessage() + ')');
        }
    }

    /**
     * The SObject a template runs against — the schema a sort clause is validated
     * against and Flow uses to combine a condition with explicit record IDs.
     */
    private static void assertBulkSelectionValid(Id templateId, String condition) {
        if (templateId == null) {
            return;
        }
        DocGenFlsGuard.assertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Base_Object_API__c', 'Record_Filter__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> templates = [
            SELECT Base_Object_API__c, Record_Filter__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (!templates.isEmpty()) {
            DocGenBulkCondition.combineRouted(
                templates[0].Base_Object_API__c,
                condition,
                templates[0].Record_Filter__c
            );
        }
    }

    public static String templateBaseObject(Id templateId) {
        if (templateId == null) {
            return null;
        }
        DocGenFlsGuard.assertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Base_Object_API__c' });
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> templates = [
            SELECT Base_Object_API__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            throw new DocGenException('Template not found.');
        }
        return templates[0].Base_Object_API__c;
    }

    private static Boolean isFillablePdfTemplate(Id templateId) {
        if (templateId == null) {
            return false;
        }
        DocGenFlsGuard.assertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Type__c' });
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> templates = [
            SELECT Type__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return !templates.isEmpty() && templates[0].Type__c == 'PDF';
    }

    /**
     * Template types that cannot be combined into a single PDF, because they have no
     * DOCX→HTML conversion and the merge path is HTML-based. Returns the type name so
     * callers can name it in the error, or null when the template is mergeable.
     *
     * Without this, a PPTX/XLSX combined-PDF job produced a PDF of blank pages and
     * reported success — the merge path never ran the output-format validation that
     * the individual-file path does.
     */
    @TestVisible
    private static String unmergeableTemplateType(Id templateId) {
        if (templateId == null) {
            return null;
        }
        DocGenFlsGuard.assertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Type__c' });
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> templates = [
            SELECT Type__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (templates.isEmpty()) {
            return null;
        }
        String t = templates[0].Type__c;
        return (t == 'PowerPoint' || t == 'Excel') ? t : null;
    }

    /**
     * Returns the current status and progress of a bulk generation job.
     * @param jobId The DocGen_Job__c record ID
     * @return The job record with status and count fields
     */
    @AuraEnabled
    public static DocGen_Job__c getJobStatus(Id jobId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.sObjectType,
            new Set<String>{
                'Name',
                'OwnerId',
                'CreatedById',
                'Status__c',
                'Success_Count__c',
                'Error_Count__c',
                'Total_Records__c',
                'Error_Log__c',
                'Browser_Merge__c',
                'Parent_Record_Id__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> jsRecords = [
            SELECT
                Id,
                Name,
                OwnerId,
                CreatedById,
                Status__c,
                Success_Count__c,
                Error_Count__c,
                Total_Records__c,
                Error_Log__c,
                Browser_Merge__c,
                Parent_Record_Id__c,
                Template__r.Type__c,
                Template__r.Output_Format__c
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
        ];
        return jsRecords[0];
    }

    /**
     * Returns the 20 most recent bulk generation jobs ordered by creation date.
     * @return List of DocGen_Job__c records with status and template info
     */
    @AuraEnabled
    public static List<DocGen_Job__c> getRecentJobs() {
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.sObjectType,
            new Set<String>{
                'Name',
                'OwnerId',
                'CreatedById',
                'Browser_Merge__c',
                'Label__c',
                'Status__c',
                'Success_Count__c',
                'Error_Count__c',
                'Total_Records__c',
                'CreatedDate',
                'Template__c',
                'Parent_Record_Id__c'
            }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        return [
            SELECT
                Id,
                Name,
                OwnerId,
                CreatedById,
                Browser_Merge__c,
                Label__c,
                Status__c,
                Success_Count__c,
                Error_Count__c,
                Total_Records__c,
                CreatedDate,
                Parent_Record_Id__c,
                Template__r.Name,
                Template__r.Type__c,
                Template__r.Output_Format__c
            FROM DocGen_Job__c
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 20
        ];
    }

    /**
     * Returns ContentVersion IDs for PDFs generated by a completed bulk job.
     * Queries the same records the job processed, finds PDFs created after the job started.
     * @param jobId The DocGen_Job__c record ID
     * @return List of maps with 'label' (file title) and 'value' (ContentVersion ID)
     */
    @AuraEnabled
    public static List<Map<String, String>> getJobGeneratedPdfs(Id jobId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Job__c.sObjectType,
            new Set<String>{ 'Template__c', 'Query_Condition__c', 'CreatedDate' }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Job__c> gpRecords = [
            SELECT Template__c, Template__r.Base_Object_API__c, Template__r.Name, Query_Condition__c, CreatedDate
            FROM DocGen_Job__c
            WHERE Id = :jobId
            WITH SYSTEM_MODE
        ];
        DocGen_Job__c job = gpRecords[0];

        String baseObject = job.Template__r.Base_Object_API__c;
        if (Schema.getGlobalDescribe().get(baseObject) == null) {
            throw DocGenService.ahe('Invalid base object on job template.');
        }

        // Query the same records the batch processed
        String recQuery = 'SELECT Id FROM ' + String.escapeSingleQuotes(baseObject);
        String condition;
        try {
            condition = DocGenBulkCondition.combineRouted(baseObject, job.Query_Condition__c, null);
        } catch (DocGenException e) {
            throw DocGenService.ahe(e);
        }
        if (String.isNotBlank(condition)) {
            recQuery += ' WHERE ' + condition;
        }
        recQuery += ' LIMIT 2000';

        Set<Id> recordIds = new Set<Id>();
        for (SObject rec : Database.query(recQuery, AccessLevel.USER_MODE)) {
            recordIds.add(rec.Id);
        }

        if (recordIds.isEmpty()) {
            return new List<Map<String, String>>();
        }

        // Find PDFs attached to those records created after the job was created
        Datetime jobStart = job.CreatedDate.addMinutes(-1);
        List<ContentDocumentLink> links = [
            SELECT ContentDocument.LatestPublishedVersionId, ContentDocument.Title, LinkedEntityId
            FROM ContentDocumentLink
            WHERE
                LinkedEntityId IN :recordIds
                AND ContentDocument.FileExtension = 'pdf'
                AND ContentDocument.CreatedDate >= :jobStart
            WITH USER_MODE
            ORDER BY ContentDocument.Title
        ];

        List<Map<String, String>> result = new List<Map<String, String>>();
        for (ContentDocumentLink link : links) {
            result.add(
                new Map<String, String>{
                    'label' => link.ContentDocument.Title + '.pdf',
                    'value' => link.ContentDocument.LatestPublishedVersionId
                }
            );
        }
        return result;
    }

    // --- Saved Queries ---
    /**
     * Returns saved filter queries for a template, ordered by creation date descending.
     * @param templateId The Portwood template record ID
     * @return List of DocGen_Saved_Query__c records
     */
    @AuraEnabled(cacheable=true)
    public static List<DocGen_Saved_Query__c> getSavedQueries(Id templateId) {
        DocGenFlsGuard.assertAccessible(
            DocGen_Saved_Query__c.sObjectType,
            new Set<String>{ 'Name', 'Description__c', 'Query_Condition__c', 'DocGen_Template__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        return [
            SELECT Id, Name, Description__c, Query_Condition__c
            FROM DocGen_Saved_Query__c
            WHERE DocGen_Template__c = :templateId
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ];
    }

    /**
     * Saves a named filter query for reuse with a template.
     * @param templateId The Portwood template record ID
     * @param label The display name for the saved query
     * @param description Optional description of the query
     * @param condition The SOQL WHERE clause condition
     */
    @AuraEnabled
    public static void saveQuery(Id templateId, String label, String description, String condition) {
        try {
            DocGen_Saved_Query__c sq = new DocGen_Saved_Query__c(
                DocGen_Template__c = templateId,
                Name = label,
                Description__c = description,
                Query_Condition__c = condition
            );
            DocGenFlsGuard.assertCreateable(
                sq,
                new Set<String>{ 'DocGen_Template__c', 'Name', 'Description__c', 'Query_Condition__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            Database.insert(sq, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error saving query.');
        }
    }

    /**
     * Deletes a saved filter query.
     * @param queryId The DocGen_Saved_Query__c record ID to delete
     */
    @AuraEnabled
    public static void deleteQuery(Id queryId) {
        try {
            Database.delete(new DocGen_Saved_Query__c(Id = queryId), true, AccessLevel.USER_MODE);
        } catch (Exception e) {
            throw DocGenService.ahe(e, 'Error deleting query.');
        }
    }
}
