public with sharing class DocGenDataRetriever {
    /**
     * Represents a parsed subquery with optional nested grandchild subqueries.
     * Used by the multi-level query stitcher to decompose configs like:
     * (SELECT Name, (SELECT Quantity FROM OpportunityLineItems) FROM Opportunities)
     */
    private class SubquerySpec {
        String relationshipName; // e.g., 'Opportunities'
        String childObjectApiName; // e.g., 'Opportunity'
        String parentIdField; // e.g., 'AccountId'
        String fieldsOnly; // e.g., 'Name, Amount' (no nested subqueries)
        String whereClause;
        String orderByClause;
        String limitClause;
        List<SubquerySpec> children = new List<SubquerySpec>();
    }

    /**
     * Executes a dynamic SOQL query based on the fields configuration and record ID.
     * Supports deep grandchild relationships via multi-level query stitching.
     *
     * Configs with nested subqueries like:
     *   Name, (SELECT Name, (SELECT Quantity FROM OpportunityLineItems) FROM Opportunities)
     * are decomposed into separate queries per level and stitched together.
     */
    /**
     * Represents a junction object configuration for two-hop queries.
     * E.g., Opportunity → OpportunityContactRoles → Contact
     */
    private class JunctionSpec {
        String junctionRel; // 'OpportunityContactRoles'
        List<String> junctionFields; // ['Role'] — fields from junction record itself
        String targetObject; // 'Contact'
        String targetIdField; // 'ContactId' — lookup field on junction to target
        List<String> targetFields; // ['FirstName', 'LastName', 'Email']
        String targetWhere;
        String targetOrderBy;
    }

    /**
     * Returns the query config version (1, 2, or 3) for a given fieldsConfig string.
     * Used by DocGenBatch to decide whether bulk caching is available.
     */
    public static Integer getConfigVersion(String fieldsConfig) {
        if (String.isBlank(fieldsConfig) || !fieldsConfig.trim().startsWith('{')) {
            return 1;
        }
        try {
            Map<String, Object> jsonConfig = (Map<String, Object>) JSON.deserializeUntyped(fieldsConfig.trim());
            Object versionObj = jsonConfig.get('v');
            return (versionObj != null) ? Integer.valueOf(String.valueOf(versionObj)) : 2;
        } catch (Exception e) {
            // Malformed JSON — fall back to V1 (legacy flat string format)
            return 1;
        }
    }

    /**
     * Executes a dynamic SOQL query based on the fields configuration and record ID.
     * Auto-detects config version (V1 flat, V2 JSON, V3 tree) and routes accordingly.
     * @param recordId The ID of the record to query
     * @param baseObject The API name of the base SObject
     * @param fieldsConfig The query configuration string (V1/V2/V3 format)
     * @return Map of field names to values, with child relationships nested
     */
    public static Map<String, Object> getRecordData(Id recordId, String baseObject, String fieldsConfig) {
        if (String.isBlank(baseObject) || String.isBlank(fieldsConfig) || recordId == null) {
            throw new DocGenException('Invalid parameters for data retrieval.');
        }
        if (deferredRelationship == null) {
            return readRecordData(recordId, baseObject, fieldsConfig);
        }

        // Excel/PowerPoint Giant Query: the browser fetches the large relationship's rows
        // itself, so leave it out of this read and put a stand-in in its place.
        DeferredChildSpec spec = new DeferredChildSpec();
        String config = withoutDeferredRelationship(stripOuterSelect(fieldsConfig), baseObject, spec);
        Map<String, Object> data = readRecordData(recordId, baseObject, config);
        if (data != null && spec.childObject != null) {
            data.put(
                spec.dataKey,
                new Map<String, Object>{
                    'totalSize' => deferredRowCount,
                    'records' => new List<Object>(),
                    DEFERRED_MARKER => true
                }
            );
            deferredSpec = spec;
            deferredParentId = recordId;
            deferredColumnCache.clear();
        }
        return data;
    }

    // ---------------------------------------------------------------------------
    // Deferred child relationship (Excel/PowerPoint Giant Query)
    // ---------------------------------------------------------------------------

    /**
     * Key set on the stand-in wrapper of a relationship whose rows were not loaded
     * because the browser renders them. The wrapper keeps `totalSize` (the real row
     * count) and an empty `records` list, so a stray second loop over the same list
     * renders nothing instead of a malformed row.
     */
    public static final String DEFERRED_MARKER = '__docgenDeferred';

    private static String deferredRelationship;
    private static Integer deferredRowCount = 0;
    private static Id deferredParentId;
    private static DeferredChildSpec deferredSpec;
    private static Map<String, List<Object>> deferredColumnCache = new Map<String, List<Object>>();

    /** Where the rows of a deferred relationship live, for aggregate tags that need them. */
    private class DeferredChildSpec {
        String dataKey;
        String childObject;
        String lookupField;
        String whereClause;
        String orderByClause;
        String limitClause;
    }

    /** Reports whether a JSON rewrite removed the deferred relationship. */
    private class DeferredRewrite {
        Boolean removed = false;
    }

    /**
     * Until cleared, getRecordData leaves out the named child relationship (a V1, V2 or V3
     * child of the base record, matched by alias or relationship name) and stands in a
     * wrapper carrying `rowCount` as its totalSize. Only the Excel/PowerPoint Giant Query
     * parts call sets this, and it clears it in a finally block.
     */
    public static void deferChildRelationship(String relationshipName, Integer rowCount) {
        deferredRelationship = String.isBlank(relationshipName) ? null : relationshipName.trim();
        deferredRowCount = rowCount == null ? 0 : rowCount;
        deferredSpec = null;
        deferredParentId = null;
        deferredColumnCache.clear();
    }

    public static void clearDeferredChildRelationship() {
        deferChildRelationship(null, null);
    }

    /** True when the value is the stand-in for a relationship whose rows were not loaded. */
    public static Boolean isDeferredWrapper(Object value) {
        return value instanceof Map<String, Object> && ((Map<String, Object>) value).get(DEFERRED_MARKER) == true;
    }

    /**
     * Rows of the deferred relationship carrying just `fieldPath` (plus `extraFields`, such
     * as the currency code an aggregate needs), read with the relationship's own WHERE,
     * ORDER BY and LIMIT. Returns null when `dataKey` is not the deferred relationship or
     * the field does not exist on the child object. One query per distinct field set,
     * cached for the rest of the transaction.
     */
    public static List<Object> loadDeferredChildColumn(String dataKey, String fieldPath, List<String> extraFields) {
        if (deferredSpec == null || String.isBlank(dataKey) || !dataKey.equalsIgnoreCase(deferredSpec.dataKey)) {
            return null;
        }
        SObjectType childType = validateObjectName(deferredSpec.childObject);
        Map<String, SObjectField> fieldMap = childType.getDescribe().fields.getMap();
        String field = validateField(fieldPath, fieldMap);
        if (field == null) {
            return null;
        }
        List<String> selectFields = new List<String>{ field };
        Set<String> seen = new Set<String>{ field.toLowerCase() };
        List<String> wanted = new List<String>();
        if (extraFields != null) {
            wanted.addAll(extraFields);
        }
        if (UserInfo.isMultiCurrencyOrganization() && fieldMap.containsKey('currencyisocode')) {
            wanted.add('CurrencyIsoCode');
        }
        for (String extra : wanted) {
            String v = validateField(extra, fieldMap);
            if (v != null && !seen.contains(v.toLowerCase())) {
                seen.add(v.toLowerCase());
                selectFields.add(v);
            }
        }

        String cacheKey = String.join(selectFields, ',').toLowerCase();
        if (deferredColumnCache.containsKey(cacheKey)) {
            return deferredColumnCache.get(cacheKey);
        }

        Integer expectedRows = Math.max(deferredRowCount, 1);
        if (Limits.getQueryRows() + expectedRows > Limits.getLimitQueryRows()) {
            throw new DocGenException(
                'Too many totals over ' +
                    deferredSpec.dataKey +
                    ' in one template: each {SUM/AVG/MIN/MAX:' +
                    deferredSpec.dataKey +
                    '.Field} tag reads every row. Use a spreadsheet formula over the generated rows instead.'
            );
        }

        String w = sanitizeClause(deferredSpec.whereClause, 'WHERE');
        String o = sanitizeClause(deferredSpec.orderByClause, 'ORDER BY', fieldMap);
        String l = sanitizeClause(deferredSpec.limitClause, 'LIMIT');
        Id parentId = deferredParentId;
        String soql =
            'SELECT ' +
            String.join(selectFields, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(deferredSpec.childObject) +
            ' WHERE ' +
            String.escapeSingleQuotes(deferredSpec.lookupField) +
            ' = :parentId';
        if (String.isNotBlank(w)) {
            soql += ' AND (' + w + ')';
        }
        if (String.isNotBlank(o)) {
            soql += ' ORDER BY ' + o;
        }
        if (String.isNotBlank(l)) {
            soql += ' LIMIT ' + l;
        }

        List<Object> rows = new List<Object>();
        // Object and fields allowlisted by Schema describe, lookup escaped, clauses via sanitizeClause, USER_MODE.
        List<SObject> deferredRows = Database.query(soql, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection
        for (SObject rec : deferredRows) {
            Map<String, Object> row = new Map<String, Object>();
            for (String f : selectFields) {
                putFieldPath(row, rec, f);
            }
            rows.add(row);
        }
        deferredColumnCache.put(cacheKey, rows);
        return rows;
    }

    /** Copies one (possibly dotted, e.g. Product2.ListPrice__c) field into a nested row map. */
    private static void putFieldPath(Map<String, Object> row, SObject rec, String path) {
        List<String> parts = path.split('\\.');
        SObject current = rec;
        Map<String, Object> target = row;
        for (Integer i = 0; i < parts.size() - 1; i++) {
            current = current == null ? null : current.getSObject(parts[i]);
            if (current == null) {
                return;
            }
            Object existing = target.get(parts[i]);
            if (!(existing instanceof Map<String, Object>)) {
                existing = new Map<String, Object>();
                target.put(parts[i], existing);
            }
            target = (Map<String, Object>) existing;
        }
        target.put(parts[parts.size() - 1], current.get(parts[parts.size() - 1]));
    }

    /**
     * Returns the config without the deferred relationship and fills `spec` with where its
     * rows live. Leaves the config unchanged (spec.childObject null) when the relationship
     * is not a plain child of the base record: V4 providers, junctions and parentKeyField
     * joins keep loading the old way.
     */
    private static String withoutDeferredRelationship(String config, String baseObject, DeferredChildSpec spec) {
        try {
            String trimmed = config.trim();
            if (!trimmed.startsWith('{')) {
                return withoutDeferredV1(trimmed, baseObject, spec);
            }
            Map<String, Object> cfg = (Map<String, Object>) JSON.deserializeUntyped(trimmed);
            Object versionObj = cfg.get('v');
            Integer version = versionObj != null ? Integer.valueOf(String.valueOf(versionObj)) : 2;
            if (version == 4) {
                return config;
            }
            DeferredRewrite rw = new DeferredRewrite();
            if (version >= 3) {
                withoutDeferredV3(cfg, spec, rw);
            } else {
                withoutDeferredV2(cfg, baseObject, spec, rw);
            }
            return rw.removed ? JSON.serialize(cfg) : config;
        } catch (Exception e) {
            // Anything unexpected: load the relationship the ordinary way.
            spec.childObject = null;
            return config;
        }
    }

    private static String withoutDeferredV1(String config, String baseObject, DeferredChildSpec spec) {
        Integer depth = 0;
        Integer groupStart = -1;
        Boolean inQuote = false;
        for (Integer i = 0; i < config.length(); i++) {
            String ch = config.substring(i, i + 1);
            if (ch == '\'' && (i == 0 || config.substring(i - 1, i) != '\\')) {
                inQuote = !inQuote;
            }
            if (inQuote) {
                continue;
            }
            if (ch == '(') {
                if (depth == 0) {
                    groupStart = i;
                }
                depth++;
            } else if (ch == ')') {
                depth--;
                if (depth == 0 && groupStart >= 0) {
                    String subquery = config.substring(groupStart + 1, i);
                    if (matchV1Subquery(subquery, baseObject, spec)) {
                        String rest = config.substring(0, groupStart) + config.substring(i + 1);
                        rest = rest.replaceAll(',\\s*,', ',').trim();
                        rest = rest.removeStart(',').removeEnd(',').trim();
                        return String.isBlank(rest) ? 'Id' : rest;
                    }
                    groupStart = -1;
                }
            }
        }
        return config;
    }

    /** True (and fills spec) when a top-level subquery reads the deferred relationship. */
    private static Boolean matchV1Subquery(String subquery, String baseObject, DeferredChildSpec spec) {
        // Flatten nested groups so the FROM found is this subquery's own.
        String flat = '';
        Integer depth = 0;
        for (Integer i = 0; i < subquery.length(); i++) {
            String ch = subquery.substring(i, i + 1);
            if (ch == '(') {
                depth++;
            } else if (ch == ')') {
                depth--;
            } else if (depth == 0) {
                flat += ch;
            }
        }
        Matcher m = Pattern.compile('(?is)^\\s*SELECT\\s+.*?\\s+FROM\\s+(\\w+)(.*)$').matcher(flat);
        if (!m.matches() || !m.group(1).equalsIgnoreCase(deferredRelationship)) {
            return false;
        }
        if (!resolveDeferredChild(baseObject, m.group(1), spec)) {
            return false;
        }
        String clauses = m.group(2) == null ? '' : m.group(2).trim();
        Matcher wm = Pattern.compile('(?is)^WHERE\\s+(.+?)(?:\\s+ORDER\\s+BY\\s|\\s+LIMIT\\s|$)').matcher(clauses);
        if (wm.find()) {
            spec.whereClause = wm.group(1).trim();
        }
        Matcher om = Pattern.compile('(?is)ORDER\\s+BY\\s+(.+?)(?:\\s+LIMIT\\s|$)').matcher(clauses);
        if (om.find()) {
            spec.orderByClause = om.group(1).trim();
        }
        Matcher lm = Pattern.compile('(?is)LIMIT\\s+(\\d+)').matcher(clauses);
        if (lm.find()) {
            spec.limitClause = lm.group(1);
        }
        return true;
    }

    private static void withoutDeferredV2(
        Map<String, Object> cfg,
        String baseObject,
        DeferredChildSpec spec,
        DeferredRewrite rw
    ) {
        List<Object> children = (List<Object>) cfg.get('children');
        if (children == null) {
            return;
        }
        List<Object> kept = new List<Object>();
        for (Object childObj : children) {
            Map<String, Object> child = (Map<String, Object>) childObj;
            String rel = (String) child.get('rel');
            if (
                !rw.removed &&
                String.isNotBlank(rel) &&
                rel.equalsIgnoreCase(deferredRelationship) &&
                resolveDeferredChild(baseObject, rel, spec)
            ) {
                spec.whereClause = (String) child.get('where');
                spec.orderByClause = (String) child.get('orderBy');
                spec.limitClause = child.get('limit') == null ? null : String.valueOf(child.get('limit'));
                rw.removed = true;
                continue;
            }
            kept.add(child);
        }
        cfg.put('children', kept);
    }

    private static void withoutDeferredV3(Map<String, Object> cfg, DeferredChildSpec spec, DeferredRewrite rw) {
        List<Object> nodes = (List<Object>) cfg.get('nodes');
        if (nodes == null) {
            return;
        }
        String rootId = null;
        for (Object nodeObj : nodes) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            if (n.get('parentNode') == null) {
                rootId = (String) n.get('id');
                break;
            }
        }
        Map<String, Object> target = null;
        for (Object nodeObj : nodes) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            String alias = (String) n.get('alias');
            String key = String.isNotBlank(alias) ? alias : (String) n.get('relationshipName');
            if (
                rootId != null &&
                rootId.equals(n.get('parentNode')) &&
                String.isNotBlank(key) &&
                key.equalsIgnoreCase(deferredRelationship) &&
                n.get('junction') == null &&
                supportsGiantQueryCollection(n)
            ) {
                target = n;
                break;
            }
        }
        if (target == null) {
            return;
        }
        SObjectType childType = validateObjectName((String) target.get('object'));
        String lookup = validateField((String) target.get('lookupField'), childType.getDescribe().fields.getMap());
        if (lookup == null) {
            return;
        }
        String alias = (String) target.get('alias');
        spec.dataKey = String.isNotBlank(alias) ? alias : (String) target.get('relationshipName');
        spec.childObject = String.valueOf(childType);
        spec.lookupField = lookup;
        spec.whereClause = (String) target.get('where');
        spec.orderByClause = (String) target.get('orderBy');
        spec.limitClause = target.get('limit') == null ? null : String.valueOf(target.get('limit'));

        // Drop the node and everything beneath it.
        Set<String> dropped = new Set<String>{ (String) target.get('id') };
        Boolean grew = true;
        while (grew) {
            grew = false;
            for (Object nodeObj : nodes) {
                Map<String, Object> n = (Map<String, Object>) nodeObj;
                String id = (String) n.get('id');
                if (!dropped.contains(id) && dropped.contains((String) n.get('parentNode'))) {
                    dropped.add(id);
                    grew = true;
                }
            }
        }
        List<Object> kept = new List<Object>();
        for (Object nodeObj : nodes) {
            if (!dropped.contains((String) ((Map<String, Object>) nodeObj).get('id'))) {
                kept.add(nodeObj);
            }
        }
        cfg.put('nodes', kept);
        rw.removed = true;
    }

    /** Resolves a child relationship of the base object by relationship (or object) name. */
    private static Boolean resolveDeferredChild(String baseObject, String relName, DeferredChildSpec spec) {
        SObjectType parentType = Schema.getGlobalDescribe().get(baseObject);
        if (parentType == null) {
            return false;
        }
        Schema.ChildRelationship match = null;
        for (Schema.ChildRelationship cr : parentType.getDescribe().getChildRelationships()) {
            if (cr.getRelationshipName() != null && cr.getRelationshipName().equalsIgnoreCase(relName)) {
                match = cr;
                break;
            }
        }
        if (match == null) {
            return false;
        }
        spec.dataKey = match.getRelationshipName();
        spec.childObject = String.valueOf(match.getChildSObject());
        spec.lookupField = String.valueOf(match.getField());
        return true;
    }

    /** Strips an outer SELECT … FROM Object from a pasted full SOQL query (V1 only). */
    private static String stripOuterSelect(String fieldsConfig) {
        fieldsConfig = fieldsConfig.trim();
        if (fieldsConfig.toUpperCase().startsWith('SELECT ') && !fieldsConfig.startsWith('{')) {
            fieldsConfig = fieldsConfig.substring(7).trim();
            // Find the last FROM at outermost paren level, strip it and everything after
            Integer lastFromAt = -1;
            Integer pLevel = 0;
            String upper = fieldsConfig.toUpperCase();
            for (Integer idx = 0; idx < fieldsConfig.length(); idx++) {
                String ch = fieldsConfig.substring(idx, idx + 1);
                if (ch == '(')
                    pLevel++;
                if (ch == ')')
                    pLevel--;
                if (pLevel == 0 && upper.substring(idx).startsWith('FROM ')) {
                    lastFromAt = idx;
                }
            }
            if (lastFromAt > 0) {
                fieldsConfig = fieldsConfig.substring(0, lastFromAt).trim();
                if (fieldsConfig.endsWith(',')) {
                    fieldsConfig = fieldsConfig.substring(0, fieldsConfig.length() - 1).trim();
                }
            }
        }
        return fieldsConfig;
    }

    private static Map<String, Object> readRecordData(Id recordId, String baseObject, String fieldsConfig) {
        // Strip outer SELECT / FROM if user pasted a full SOQL query (V1 flat strings only)
        fieldsConfig = stripOuterSelect(fieldsConfig);

        // JSON config: route by version
        if (fieldsConfig.trim().startsWith('{')) {
            Map<String, Object> jsonConfig = (Map<String, Object>) JSON.deserializeUntyped(fieldsConfig.trim());
            Object versionObj = jsonConfig.get('v');
            Integer version = (versionObj != null) ? Integer.valueOf(String.valueOf(versionObj)) : 2;

            // V4: Custom Apex Data Provider
            if (version == 4) {
                return getRecordDataV4(recordId, jsonConfig);
            }
            if (version >= 3) {
                return getRecordDataV3(recordId, jsonConfig);
            }
            return getRecordDataV2(recordId, baseObject, fieldsConfig);
        }

        SObjectType objType = Schema.getGlobalDescribe().get(baseObject);
        if (objType == null) {
            throw new DocGenException('Invalid or inaccessible object.');
        }
        Map<String, SObjectField> fieldMap = objType.getDescribe().fields.getMap();

        // Parse the config into flat fields, direct subqueries, and nested subquery specs
        List<String> flatParts = new List<String>();
        List<SubquerySpec> deepSpecs = new List<SubquerySpec>();
        parseConfigParts(fieldsConfig, baseObject, fieldMap, flatParts, deepSpecs);

        // In multi-currency orgs, make {Field:currency:auto} work out of the box by
        // adding the standard CurrencyIsoCode field to the base SELECT.
        addCurrencyIsoCodeField(flatParts, fieldMap);

        // Build Level 0 query: flat fields + direct child subqueries (no nesting)
        String level0Select = buildLevel0Select(flatParts, deepSpecs);
        if (String.isBlank(level0Select)) {
            level0Select = 'Id';
        }

        String query =
            'SELECT ' +
            level0Select +
            ' FROM ' +
            String.escapeSingleQuotes(baseObject) +
            ' WHERE Id = :recordId LIMIT 1';

        Map<String, Object> data;
        try {
            List<SObject> results = Database.query(query, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection - field names from template config validated by Schema describe; base object escaped; runs with USER_MODE
            if (results.isEmpty()) {
                return null;
            }
            data = mapSObject(results[0]);
        } catch (Exception e) {
            throw new DocGenException(
                'Error executing query. Please verify your template configuration: ' + e.getMessage()
            );
        }

        // 1.72 — getPopulatedFieldsAsMap() drops child relationships that
        // returned zero rows from the SOQL result. Synthesize empty
        // {records:[], totalSize:0} wrappers for every declared subquery so
        // {Rel.totalSize} resolves to 0 (not null) and {#IF Rel.totalSize != 0}
        // evaluates correctly on the empty case.
        List<String> declaredRels = new List<String>();
        for (SubquerySpec spec : deepSpecs) {
            if (String.isNotBlank(spec.relationshipName)) {
                declaredRels.add(spec.relationshipName);
            }
        }
        ensureChildRelKeys(data, declaredRels);

        // Stitch deeper levels (grandchildren, great-grandchildren)
        for (SubquerySpec spec : deepSpecs) {
            if (!spec.children.isEmpty()) {
                stitchGrandchildren(data, spec);
            }
        }

        return data;
    }

    /**
     * In multi-currency orgs, ensures the standard `CurrencyIsoCode` field is in the
     * base-object select list so the {Field:currency:auto} token can read the record's
     * currency without the author listing it explicitly. No-op in single-currency orgs
     * (the field doesn't exist there — selecting it would throw "No such column"),
     * when the base object lacks the field, or when it's already selected.
     * Authors using a non-standard currency field (e.g. an ERP's CustomerCurrency__c)
     * must still list that field in their Query Config and reference it via
     * {Field:currency:auto=CustomerCurrency__c}.
     */
    private static void addCurrencyIsoCodeField(List<String> selectParts, Map<String, SObjectField> baseFieldMap) {
        if (!UserInfo.isMultiCurrencyOrganization()) {
            return;
        }
        if (baseFieldMap == null || !baseFieldMap.containsKey('currencyisocode')) {
            return;
        }
        for (String part : selectParts) {
            if (part != null && part.trim().equalsIgnoreCase('CurrencyIsoCode')) {
                return;
            }
        }
        selectParts.add('CurrencyIsoCode');
    }

    /**
     * Parses the config string into flat fields/direct subqueries and deep subquery specs.
     * Nested subqueries are extracted so Level 0 only contains direct children.
     */
    /**
     * JSON v2 config parser. Builds SOQL from structured JSON, handles junctions.
     *
     * JSON format:
     * { "v":2, "baseObject":"Opportunity", "baseFields":["Name","Amount"],
     *   "parentFields":["Account.Name"], "children":[{"rel":"OpportunityLineItems","fields":["Name"]}],
     *   "junctions":[{"junctionRel":"OpportunityContactRoles","junctionFields":["Role"],
     *     "targetObject":"Contact","targetIdField":"ContactId","targetFields":["FirstName","LastName"]}] }
     */
    private static Map<String, Object> getRecordDataV2(Id recordId, String baseObject, String jsonConfig) {
        Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(jsonConfig);

        // Schema validation: validate base object name
        SObjectType baseType = validateObjectName(baseObject);
        Map<String, SObjectField> baseFieldMap = baseType.getDescribe().fields.getMap();

        // Build SELECT clause from baseFields + parentFields + child subqueries + junction subqueries
        List<String> selectParts = new List<String>();

        // Base fields — validate each against schema
        List<Object> baseFields = (List<Object>) config.get('baseFields');
        if (baseFields != null) {
            for (Object f : baseFields) {
                String validated = validateField(String.valueOf(f).trim(), baseFieldMap);
                if (validated != null) {
                    selectParts.add(validated);
                }
            }
        }

        // Parent fields (Account.Name, Owner.Email) — validate each against schema
        List<Object> parentFields = (List<Object>) config.get('parentFields');
        if (parentFields != null) {
            for (Object f : parentFields) {
                String validated = validateField(String.valueOf(f).trim(), baseFieldMap);
                if (validated != null) {
                    selectParts.add(validated);
                }
            }
        }

        // Direct child subqueries
        List<Object> children = (List<Object>) config.get('children');
        List<SubquerySpec> childSpecs = new List<SubquerySpec>();
        if (children != null) {
            for (Object childObj : children) {
                Map<String, Object> child = (Map<String, Object>) childObj;
                String rel = (String) child.get('rel');
                List<Object> fields = (List<Object>) child.get('fields');
                if (rel == null || fields == null || fields.isEmpty()) {
                    continue;
                }

                // Validate child relationship against base object's child relationships
                SubquerySpec spec = new SubquerySpec();
                spec.relationshipName = rel;
                resolveChildSchema(spec, baseObject);

                // Validate child fields against the resolved child object type
                List<String> fieldNames = new List<String>();
                for (Object f : fields) {
                    fieldNames.add(String.valueOf(f));
                }
                SObjectType childObjType = null;
                if (String.isNotBlank(spec.childObjectApiName)) {
                    childObjType = Schema.getGlobalDescribe().get(spec.childObjectApiName);
                    if (childObjType != null) {
                        fieldNames = validateFieldList(fieldNames, childObjType);
                    }
                }
                if (fieldNames.isEmpty()) {
                    continue;
                }

                // Multi-currency: carry each child row's own ISO code so aggregate tags can
                // detect a mixed-currency row set instead of silently adding across
                // currencies. No-op when the child object has no CurrencyIsoCode field.
                addCurrencyIsoCodeField(
                    fieldNames,
                    childObjType != null ? childObjType.getDescribe().fields.getMap() : null
                );

                String subquery =
                    '(SELECT ' +
                    String.join(fieldNames, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(rel);
                try {
                    // Allowlist validation: ORDER BY fields verified against child object Schema field map
                    Map<String, Schema.SObjectField> childFieldMap = (childObjType != null)
                        ? childObjType.getDescribe().fields.getMap()
                        : null;
                    String w = sanitizeClause((String) child.get('where'), 'WHERE');
                    String o = sanitizeClause((String) child.get('orderBy'), 'ORDER BY', childFieldMap);
                    String l = sanitizeClause((String) child.get('limit'), 'LIMIT');
                    if (String.isNotBlank(w)) {
                        subquery += ' WHERE ' + w;
                    }
                    if (String.isNotBlank(o)) {
                        subquery += ' ORDER BY ' + o;
                    }
                    if (String.isNotBlank(l)) {
                        subquery += ' LIMIT ' + l;
                    }
                    subquery += ')';
                    selectParts.add(subquery);

                    // Track for grandchild stitching (if nested children exist)
                    spec.fieldsOnly = String.join(fieldNames, ', ');
                    childSpecs.add(spec);
                } catch (Exception e) {
                    // Invalid subquery config — skip this subquery
                    continue;
                }
            }
        }

        // Junction subqueries — query the junction relationship as a direct child
        List<JunctionSpec> junctionSpecs = new List<JunctionSpec>();
        List<Object> junctions = (List<Object>) config.get('junctions');
        if (junctions != null) {
            for (Object jObj : junctions) {
                Map<String, Object> j = (Map<String, Object>) jObj;
                JunctionSpec js = new JunctionSpec();
                js.junctionRel = (String) j.get('junctionRel');
                js.targetObject = (String) j.get('targetObject');
                js.targetIdField = (String) j.get('targetIdField');
                js.targetWhere = (String) j.get('targetWhere');
                js.targetOrderBy = (String) j.get('targetOrderBy');

                // Validate target object via Schema
                SObjectType targetType = validateObjectName(js.targetObject);

                // Validate junction relationship against base object's child relationships
                // to resolve the junction child object for field validation
                SubquerySpec juncSpec = new SubquerySpec();
                juncSpec.relationshipName = js.junctionRel;
                resolveChildSchema(juncSpec, baseObject);

                js.junctionFields = new List<String>();
                List<Object> jf = (List<Object>) j.get('junctionFields');
                if (jf != null) {
                    for (Object f : jf) {
                        js.junctionFields.add(String.valueOf(f));
                    }
                }
                // Validate junction fields against the junction child object
                if (String.isNotBlank(juncSpec.childObjectApiName)) {
                    SObjectType juncChildType = Schema.getGlobalDescribe().get(juncSpec.childObjectApiName);
                    if (juncChildType != null) {
                        js.junctionFields = validateFieldList(js.junctionFields, juncChildType);
                        // Validate targetIdField against the junction child object
                        Map<String, SObjectField> juncFieldMap = juncChildType.getDescribe().fields.getMap();
                        String validatedTargetIdField = validateField(js.targetIdField, juncFieldMap);
                        if (validatedTargetIdField != null) {
                            js.targetIdField = validatedTargetIdField;
                        }
                    }
                }

                js.targetFields = new List<String>();
                List<Object> tf = (List<Object>) j.get('targetFields');
                if (tf != null) {
                    for (Object f : tf) {
                        js.targetFields.add(String.valueOf(f));
                    }
                }
                // Validate target fields against the target object
                js.targetFields = validateFieldList(js.targetFields, targetType);

                junctionSpecs.add(js);

                // Build junction subquery: (SELECT ContactId, Role FROM OpportunityContactRoles)
                List<String> jqFields = new List<String>();
                jqFields.add(js.targetIdField); // Always need the lookup ID for stitching
                jqFields.addAll(js.junctionFields);
                selectParts.add(
                    '(SELECT ' +
                        String.join(jqFields, ', ') +
                        ' FROM ' +
                        String.escapeSingleQuotes(js.junctionRel) +
                        ')'
                );
            }
        }

        if (selectParts.isEmpty()) {
            selectParts.add('Id');
        }

        // Multi-currency: surface CurrencyIsoCode for {Field:currency:auto}
        addCurrencyIsoCodeField(selectParts, baseFieldMap);

        // Execute Level 0 query
        String query =
            'SELECT ' +
            String.join(selectParts, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(baseObject) +
            ' WHERE Id = :recordId LIMIT 1';

        Map<String, Object> data;
        try {
            List<SObject> results = Database.query(query, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection - field names from V2 query config; base object escaped; runs with USER_MODE
            if (results.isEmpty()) {
                return null;
            }
            data = mapSObject(results[0]);
        } catch (Exception e) {
            throw new DocGenException(
                'Error executing query. Please verify your template configuration: ' + e.getMessage()
            );
        }

        // 1.72 — synthesize empty wrappers for declared child + junction
        // relationships that returned zero rows. See V1 path comment.
        List<String> declaredRelsV2 = new List<String>();
        for (SubquerySpec spec : childSpecs) {
            if (String.isNotBlank(spec.relationshipName)) {
                declaredRelsV2.add(spec.relationshipName);
            }
        }
        for (JunctionSpec js : junctionSpecs) {
            if (String.isNotBlank(js.junctionRel)) {
                declaredRelsV2.add(js.junctionRel);
            }
        }
        ensureChildRelKeys(data, declaredRelsV2);

        // Stitch junction targets (two-hop: junction record → target object)
        for (JunctionSpec js : junctionSpecs) {
            stitchJunctionTargets(data, js);
        }

        return data;
    }

    /**
     * Stitches target object data into junction records.
     * E.g., for OpportunityContactRoles, queries Contacts by ID and
     * injects Contact data into each OCR record under the 'Contact' key.
     */
    private static void stitchJunctionTargets(Map<String, Object> data, JunctionSpec js) {
        // Allowlist validation: target object and fields verified against Schema
        SObjectType targetType = validateObjectName(js.targetObject);
        js.targetFields = validateFieldList(js.targetFields, targetType);
        // Allowlist validation: get field map for ORDER BY field validation
        Map<String, Schema.SObjectField> targetFieldMap = targetType.getDescribe().fields.getMap();

        Object junctionData = data.get(js.junctionRel);
        if (junctionData == null || !(junctionData instanceof Map<String, Object>)) {
            return;
        }

        Map<String, Object> jMap = (Map<String, Object>) junctionData;
        Object recordsObj = jMap.get('records');
        if (recordsObj == null || !(recordsObj instanceof List<Object>)) {
            return;
        }

        List<Object> junctionRecords = (List<Object>) recordsObj;
        if (junctionRecords.isEmpty()) {
            return;
        }

        // Collect target IDs from junction records
        Set<Id> targetIds = new Set<Id>();
        for (Object rec : junctionRecords) {
            if (rec instanceof Map<String, Object>) {
                Object idVal = ((Map<String, Object>) rec).get(js.targetIdField);
                if (idVal != null) {
                    try {
                        targetIds.add(Id.valueOf(String.valueOf(idVal)));
                    } catch (Exception e) {
                        // Intentionally swallowed — non-ID value in junction lookup
                        String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
                    }
                }
            }
        }
        if (targetIds.isEmpty()) {
            return;
        }

        // Query target objects
        List<String> targetFieldList = new List<String>(js.targetFields);
        if (!targetFieldList.contains('Id')) {
            targetFieldList.add(0, 'Id');
        }

        String targetQuery =
            'SELECT ' +
            String.join(targetFieldList, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(js.targetObject) +
            ' WHERE Id IN :targetIds';
        if (String.isNotBlank(js.targetWhere)) {
            targetQuery += ' AND ' + sanitizeClause(js.targetWhere, 'WHERE');
        }
        if (String.isNotBlank(js.targetOrderBy)) {
            // Allowlist validation: ORDER BY fields verified against Schema.describeSObjects() field map
            targetQuery += ' ORDER BY ' + sanitizeClause(js.targetOrderBy, 'ORDER BY', targetFieldMap);
        }

        Map<Id, Map<String, Object>> targetMap = new Map<Id, Map<String, Object>>();
        try {
            // CxSAST: SOQL injection mitigated by Schema allowlist validation on object, fields, ORDER BY + keyword blocklist + USER_MODE
            List<SObject> targetRecs = Database.query(targetQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — dynamic elements allowlist-validated; USER_MODE enforced
            for (SObject targetRec : targetRecs) {
                targetMap.put(targetRec.Id, mapSObject(targetRec));
            }
        } catch (Exception e) {
            // Junction target query failed — skip stitching for this junction
            return;
        }

        // Stitch target data into each junction record
        for (Object rec : junctionRecords) {
            if (!(rec instanceof Map<String, Object>)) {
                continue;
            }
            Map<String, Object> jRec = (Map<String, Object>) rec;
            Object targetIdVal = jRec.get(js.targetIdField);
            if (targetIdVal == null) {
                continue;
            }

            Id targetId;
            try {
                targetId = Id.valueOf(String.valueOf(targetIdVal));
            } catch (Exception e) {
                // Non-ID value in target lookup — skip this junction record
                continue;
            }

            Map<String, Object> targetData = targetMap.get(targetId);
            if (targetData != null) {
                jRec.put(js.targetObject, targetData);
            }
        }
    }

    // =========================================================================
    // V3: Query Tree Walker — multiple related objects, any depth
    // =========================================================================

    /**
     * Inner class representing a node in the query tree.
     */
    private class TreeNode {
        String id;
        String objectApiName;
        List<String> fields;
        List<String> parentFields;
        String parentNodeId;
        String lookupField;
        String relationshipName;
        // Optional. When present, this is the data-map key AND the merge-tag
        // name (e.g. {#SubscriptionItems}). Lets the same parent→child
        // relationship appear multiple times with different WHERE clauses.
        String alias;
        String whereClause;
        String orderByClause;
        String limitClause;
        // Junction support
        Map<String, Object> junction;
        // Optional. A lookup field on the PARENT node's record whose value is the join
        // key, instead of the parent's own Id. Reaches the children of a parent's lookup:
        // on a custom Project__c root with an Opportunity__c lookup, an
        // OpportunityContactRole node with lookupField OpportunityId and parentKeyField
        // Opportunity__c returns that Opportunity's contact roles, a relationship no
        // subquery can express.
        String parentKeyField;
        // Optional. Stitch the first matching record as a plain object instead of a
        // { totalSize, records } collection, so its fields read like a lookup
        // ({PrimaryContact.Contact.Name}) with no loop. No match stitches an empty map.
        // Matters most in Excel, where a loop that is its row's only tagged region clones
        // the row per record and removes it for zero records.
        Boolean single = false;

        // Effective data-map key: alias if present, else relationshipName.
        String dataMapKey() {
            return String.isNotBlank(alias) ? alias : relationshipName;
        }
    }

    /**
     * Parses the optional parentKeyField / single keys of a V3 node. Shared by the
     * single-record and bulk parsers so both honour the same config.
     */
    private static void parseJoinOptions(TreeNode tn, Map<String, Object> n) {
        Object pk = n.get('parentKeyField');
        tn.parentKeyField = pk == null ? null : String.valueOf(pk).trim();
        if (String.isBlank(tn.parentKeyField)) {
            tn.parentKeyField = null;
        }
        tn.single = n.get('single') == true;
        if (tn.single) {
            if (String.isBlank(tn.orderByClause)) {
                tn.orderByClause = 'Id';
            } else {
                Boolean ordersById = false;
                for (String term : tn.orderByClause.split(',')) {
                    if (term.trim().split('\\s+')[0].equalsIgnoreCase('Id')) {
                        ordersById = true;
                        break;
                    }
                }
                if (!ordersById) {
                    tn.orderByClause += ', Id';
                }
            }
            if (String.isBlank(tn.limitClause)) {
                tn.limitClause = '1';
            }
        }
    }

    /**
     * Whether the node's own shape suits a Giant Query collection: joined by its parent's
     * Id and not a single record. Says nothing about where the node sits in the tree; to
     * pick a node for the Giant Query path use isGiantQueryCandidate, which also rules out
     * nested lists.
     */
    public static Boolean supportsGiantQueryCollection(Map<String, Object> node) {
        Object parentKey = node.get('parentKeyField');
        return (parentKey == null || String.isBlank(String.valueOf(parentKey))) && node.get('single') != true;
    }

    /**
     * Whether the Giant Query path can harvest this V3 node: a plain collection directly
     * under the root. The batch fetches rows WHERE lookupField = the record's Id, so it can
     * only follow a node whose lookup points at the base record (#730).
     */
    public static Boolean isGiantQueryCandidate(Map<String, Object> node, List<Object> nodes) {
        return supportsGiantQueryCollection(node) && !isNestedNode(node, nodes);
    }

    /**
     * Whether a V3 node is a list inside another list, such as Cases under Contacts in
     * {#Contacts}{#Cases}...{/Cases}{/Contacts}. Its lookup points at its parent node's
     * records, not at the base record.
     */
    public static Boolean isNestedNode(Map<String, Object> node, List<Object> nodes) {
        Object parent = node.get('parentNode');
        String rootId = rootNodeId(nodes);
        return parent != null && rootId != null && !rootId.equals(String.valueOf(parent));
    }

    /**
     * #730: the nested lists of a V3 config, each data-map key mapped to the key of the
     * list it sits inside. Empty for V1/V2 configs. A key that a direct child also uses
     * belongs to the direct child and is left out, so callers that skip nested keys never
     * skip a direct child by accident.
     */
    public static Map<String, String> nestedListParents(String queryConfigJson) {
        Map<String, String> result = new Map<String, String>();
        List<Object> nodes = v3Nodes(queryConfigJson);
        if (nodes == null) {
            return result;
        }
        Map<String, Map<String, Object>> byId = new Map<String, Map<String, Object>>();
        for (Object o : nodes) {
            Map<String, Object> n = (Map<String, Object>) o;
            byId.put(String.valueOf(n.get('id')), n);
        }
        Set<String> directKeys = directChildKeys(nodes);
        for (Object o : nodes) {
            Map<String, Object> n = (Map<String, Object>) o;
            String key = nodeKey(n);
            if (!isNestedNode(n, nodes) || String.isBlank(key) || directKeys.contains(key)) {
                continue;
            }
            Map<String, Object> parent = byId.get(String.valueOf(n.get('parentNode')));
            result.put(key, parent == null ? '' : nodeKey(parent));
        }
        return result;
    }

    /** The nodes array of a V3 JSON config, or null for V1/V2 or unparseable config. */
    private static List<Object> v3Nodes(String queryConfigJson) {
        if (String.isBlank(queryConfigJson) || !queryConfigJson.trim().startsWith('{')) {
            return null;
        }
        try {
            Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(queryConfigJson.trim());
            return (List<Object>) config.get('nodes');
        } catch (Exception e) {
            return null;
        }
    }

    /** Id of the V3 root node (the one without a parentNode), or null. */
    private static String rootNodeId(List<Object> nodes) {
        if (nodes == null) {
            return null;
        }
        for (Object o : nodes) {
            Map<String, Object> n = (Map<String, Object>) o;
            if (n.get('parentNode') == null) {
                return String.valueOf(n.get('id'));
            }
        }
        return null;
    }

    /** Data-map key of a V3 node: its alias when present, else its relationship name. */
    private static String nodeKey(Map<String, Object> n) {
        String alias = (String) n.get('alias');
        return String.isNotBlank(alias) ? alias : (String) n.get('relationshipName');
    }

    /** Data-map keys of the nodes directly under the root. */
    private static Set<String> directChildKeys(List<Object> nodes) {
        Set<String> keys = new Set<String>();
        for (Object o : nodes) {
            Map<String, Object> n = (Map<String, Object>) o;
            if (n.get('parentNode') != null && !isNestedNode(n, nodes)) {
                keys.add(nodeKey(n));
            }
        }
        return keys;
    }

    /**
     * Validates each node's parentKeyField against its parent node's object (it must be
     * a lookup there) and makes sure the parent node SELECTs it, so the join key is
     * present on the parent data map. Throws on an unknown or non-reference field.
     */
    private static void resolveParentKeyFields(List<TreeNode> allNodes, Map<String, TreeNode> nodeMap) {
        for (TreeNode tn : allNodes) {
            if (tn.parentKeyField == null) {
                continue;
            }
            TreeNode parent = nodeMap.get(tn.parentNodeId);
            if (parent == null) {
                throw new DocGenException('parentKeyField on node ' + tn.id + ' requires a parent node.');
            }
            Map<String, SObjectField> parentFieldMap = validateObjectName(parent.objectApiName)
                .getDescribe()
                .fields.getMap();
            SObjectField f = parentFieldMap.get(tn.parentKeyField.toLowerCase());
            if (f == null || f.getDescribe().getType() != Schema.DisplayType.REFERENCE) {
                throw new DocGenException(
                    'parentKeyField "' + tn.parentKeyField + '" is not a lookup field on ' + parent.objectApiName + '.'
                );
            }
            tn.parentKeyField = f.getDescribe().getName();
            addFieldOnce(parent.fields, tn.parentKeyField);
        }
    }

    /**
     * Adds a field to a SELECT list unless it is already there (case-insensitive).
     * The lookup field used to be appended unconditionally, so a node that also listed
     * it in "fields" produced "duplicate field selected", the child query failed, and
     * its collection silently came back empty.
     */
    private static void addFieldOnce(List<String> selectFields, String field) {
        if (String.isBlank(field)) {
            return;
        }
        for (String existing : selectFields) {
            if (existing.equalsIgnoreCase(field)) {
                return;
            }
        }
        selectFields.add(field);
    }

    /** The join key a child node uses for one parent record: its Id, or its parentKeyField value. */
    private static Id joinKeyFor(TreeNode child, Map<String, Object> parentData) {
        Object v = parentData.get(child.parentKeyField != null ? child.parentKeyField : 'Id');
        if (v == null) {
            return null;
        }
        try {
            return Id.valueOf(String.valueOf(v));
        } catch (Exception e) {
            return null; // non-Id value — nothing to join on
        }
    }

    /** Stitches a child node's records onto one parent: a collection, or (single) the first record as an object. */
    private static void stitchChild(
        Map<String, Object> parentData,
        TreeNode child,
        List<Map<String, Object>> childRecords
    ) {
        if (child.single) {
            parentData.put(child.dataMapKey(), childRecords.isEmpty() ? new Map<String, Object>() : childRecords[0]);
        } else {
            parentData.put(
                child.dataMapKey(),
                new Map<String, Object>{ 'totalSize' => childRecords.size(), 'records' => childRecords }
            );
        }
    }

    /**
     * Processes a JSON v3 query tree config. Walks the tree top-down,
     * executing one SOQL query per node and stitching results into the
     * parent's data map.
     */
    private static Map<String, Object> getRecordDataV3(Id recordId, Map<String, Object> config) {
        // Parse all nodes
        List<TreeNode> allNodes = new List<TreeNode>();
        Map<String, TreeNode> nodeMap = new Map<String, TreeNode>();

        List<Object> nodesJson = (List<Object>) config.get('nodes');
        if (nodesJson == null || nodesJson.isEmpty()) {
            throw new DocGenException('No query nodes defined.');
        }

        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (Object nodeObj : nodesJson) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            TreeNode tn = new TreeNode();
            tn.id = (String) n.get('id');
            tn.objectApiName = (String) n.get('object');
            // Fix __cs suffix: Custom Setting relationship name sometimes stored as object name
            if (tn.objectApiName != null && tn.objectApiName.endsWith('__cs') && gd.get(tn.objectApiName) == null) {
                tn.objectApiName = tn.objectApiName.removeEnd('s');
            }
            // Schema validation: validate object name
            SObjectType nodeType = validateObjectName(tn.objectApiName);

            tn.parentNodeId = (String) n.get('parentNode');
            tn.lookupField = (String) n.get('lookupField');
            tn.relationshipName = (String) n.get('relationshipName');
            tn.alias = (String) n.get('alias');
            tn.whereClause = (String) n.get('where');
            tn.orderByClause = (String) n.get('orderBy');
            tn.limitClause = (String) n.get('limit');
            tn.junction = (Map<String, Object>) n.get('junction');
            parseJoinOptions(tn, n);

            tn.fields = new List<String>();
            List<Object> flds = (List<Object>) n.get('fields');
            if (flds != null) {
                for (Object f : flds) {
                    tn.fields.add(String.valueOf(f));
                }
            }
            // Validate fields against schema
            tn.fields = validateFieldList(tn.fields, nodeType);

            tn.parentFields = new List<String>();
            List<Object> pFlds = (List<Object>) n.get('parentFields');
            if (pFlds != null) {
                for (Object f : pFlds) {
                    tn.parentFields.add(String.valueOf(f));
                }
            }
            // Validate parent fields against schema
            tn.parentFields = validateFieldList(tn.parentFields, nodeType);

            // Validate lookupField against schema if present
            if (String.isNotBlank(tn.lookupField)) {
                Map<String, SObjectField> nodeFieldMap = nodeType.getDescribe().fields.getMap();
                String validatedLookup = validateField(tn.lookupField, nodeFieldMap);
                if (validatedLookup != null) {
                    tn.lookupField = validatedLookup;
                }
            }

            allNodes.add(tn);
            nodeMap.put(tn.id, tn);
        }

        // Find root node (parentNode is null)
        TreeNode root = null;
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == null) {
                root = tn;
                break;
            }
        }
        if (root == null) {
            throw new DocGenException('No root node found in query tree.');
        }
        // Filtered subsets (alias) must be unique among siblings — otherwise two
        // nodes would write to the same parent data-map key and silently overwrite.
        Set<String> seenKeysPerParent = new Set<String>();
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == null) {
                continue;
            }
            String key = (tn.parentNodeId == null ? '' : tn.parentNodeId) + '::' + tn.dataMapKey();
            if (seenKeysPerParent.contains(key)) {
                throw new DocGenException(
                    'Duplicate loop key under same parent: ' +
                        tn.dataMapKey() +
                        '. Set a unique alias on each filtered subset.'
                );
            }
            seenKeysPerParent.add(key);
        }
        // parentKeyField joins: validate, and make each parent node SELECT its join key.
        resolveParentKeyFields(allNodes, nodeMap);

        // Query root: SELECT fields, parentFields FROM object WHERE Id = :recordId
        List<String> rootSelect = new List<String>();
        rootSelect.addAll(root.fields);
        rootSelect.addAll(root.parentFields);
        if (rootSelect.isEmpty()) {
            rootSelect.add('Id');
        }

        // Multi-currency: surface CurrencyIsoCode for {Field:currency:auto}
        addCurrencyIsoCodeField(rootSelect, gd.get(root.objectApiName).getDescribe().fields.getMap());

        String rootQuery =
            'SELECT ' +
            String.join(rootSelect, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(root.objectApiName) +
            ' WHERE Id = :recordId LIMIT 1';

        Map<String, Object> rootData;
        try {
            List<SObject> results = Database.query(rootQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection - V3 tree node fields from query config; object name escaped; runs with USER_MODE
            if (results.isEmpty()) {
                return null;
            }
            rootData = mapSObject(results[0]);
        } catch (Exception e) {
            throw new DocGenException(e.getMessage());
        }

        // Walk the tree: process children of each node
        processChildNodes(root.id, rootData, allNodes, nodeMap, true);

        return rootData;
    }

    /**
     * Bulk version of getRecordDataV3. Queries all records with a single IN clause
     * and processes all children in bulk. Returns a Map keyed by record Id.
     * Used by DocGenBatch to pre-cache data for all records in one transaction.
     */
    public static Map<Id, Map<String, Object>> getRecordDataV3Bulk(Set<Id> recordIds, Map<String, Object> config) {
        if (recordIds == null || recordIds.isEmpty()) {
            return new Map<Id, Map<String, Object>>();
        }

        // Parse all nodes (same as single-record version)
        List<TreeNode> allNodes = new List<TreeNode>();
        Map<String, TreeNode> nodeMap = new Map<String, TreeNode>();

        List<Object> nodesJson = (List<Object>) config.get('nodes');
        if (nodesJson == null || nodesJson.isEmpty()) {
            throw new DocGenException('No query nodes defined.');
        }

        Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
        for (Object nodeObj : nodesJson) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            TreeNode tn = new TreeNode();
            tn.id = (String) n.get('id');
            tn.objectApiName = (String) n.get('object');
            // Fix __cs suffix: Custom Setting relationship name sometimes stored as object name
            if (tn.objectApiName != null && tn.objectApiName.endsWith('__cs') && gd.get(tn.objectApiName) == null) {
                tn.objectApiName = tn.objectApiName.removeEnd('s');
            }
            // Schema validation: validate object name
            SObjectType nodeType = validateObjectName(tn.objectApiName);

            tn.parentNodeId = (String) n.get('parentNode');
            tn.lookupField = (String) n.get('lookupField');
            tn.relationshipName = (String) n.get('relationshipName');
            // Must mirror getRecordDataV3. dataMapKey() is alias ?? relationshipName,
            // and it is the key the child block is stitched under. Dropping alias here
            // filed the collection under the relationship name, so an aliased loop tag
            // ({#OpenCases} over a Cases node) resolved null in bulk only — rendering
            // nothing for {#…}, and firing the inverse branch for {^…}, with no error.
            tn.alias = (String) n.get('alias');
            tn.whereClause = (String) n.get('where');
            tn.orderByClause = (String) n.get('orderBy');
            tn.limitClause = (String) n.get('limit');
            tn.junction = (Map<String, Object>) n.get('junction');
            parseJoinOptions(tn, n);

            tn.fields = new List<String>();
            List<Object> flds = (List<Object>) n.get('fields');
            if (flds != null) {
                for (Object f : flds) {
                    tn.fields.add(String.valueOf(f));
                }
            }
            // Validate fields against schema
            tn.fields = validateFieldList(tn.fields, nodeType);

            tn.parentFields = new List<String>();
            List<Object> pFlds = (List<Object>) n.get('parentFields');
            if (pFlds != null) {
                for (Object f : pFlds) {
                    tn.parentFields.add(String.valueOf(f));
                }
            }
            // Validate parent fields against schema
            tn.parentFields = validateFieldList(tn.parentFields, nodeType);

            // Validate lookupField against schema if present
            if (String.isNotBlank(tn.lookupField)) {
                Map<String, SObjectField> nodeFieldMap = nodeType.getDescribe().fields.getMap();
                String validatedLookup = validateField(tn.lookupField, nodeFieldMap);
                if (validatedLookup != null) {
                    tn.lookupField = validatedLookup;
                }
            }

            allNodes.add(tn);
            nodeMap.put(tn.id, tn);
        }

        // Find root node
        TreeNode root = null;
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == null) {
                root = tn;
                break;
            }
        }
        if (root == null) {
            throw new DocGenException('No root node found in query tree.');
        }
        // Same sibling-uniqueness guard as getRecordDataV3. Without it, two aliased
        // filtered subsets of one relationship collapse to the same data-map key and
        // the second silently overwrites the first — in bulk only.
        Set<String> seenKeysPerParent = new Set<String>();
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == null) {
                continue;
            }
            String key = tn.parentNodeId + '::' + tn.dataMapKey();
            if (seenKeysPerParent.contains(key)) {
                throw new DocGenException(
                    'Duplicate loop key under same parent: ' +
                        tn.dataMapKey() +
                        '. Set a unique alias on each filtered subset.'
                );
            }
            seenKeysPerParent.add(key);
        }
        // parentKeyField joins: validate, and make each parent node SELECT its join key.
        resolveParentKeyFields(allNodes, nodeMap);

        // Bulk root query: SELECT fields FROM object WHERE Id IN :recordIds
        List<String> rootSelect = new List<String>();
        rootSelect.addAll(root.fields);
        rootSelect.addAll(root.parentFields);
        if (rootSelect.isEmpty()) {
            rootSelect.add('Id');
        }
        if (!rootSelect.contains('Id')) {
            rootSelect.add(0, 'Id');
        }

        // Multi-currency: surface CurrencyIsoCode for {Field:currency:auto}
        addCurrencyIsoCodeField(rootSelect, gd.get(root.objectApiName).getDescribe().fields.getMap());

        String rootQuery =
            'SELECT ' +
            String.join(rootSelect, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(root.objectApiName) +
            ' WHERE Id IN :recordIds';

        Map<Id, Map<String, Object>> allData = new Map<Id, Map<String, Object>>();
        try {
            List<SObject> results = Database.query(rootQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection - V3 tree node fields from query config; object name escaped; runs with USER_MODE
            for (SObject rec : results) {
                allData.put(rec.Id, mapSObject(rec));
            }
        } catch (Exception e) {
            throw new DocGenException(e.getMessage());
        }

        // Walk the tree in bulk: process children for all root records at once
        processChildNodesBulk(root.id, allData, allNodes, nodeMap);

        return allData;
    }

    /**
     * Recursively processes child nodes, querying and stitching results.
     * @param parentId The tree node ID of the parent
     * @param parentDataMap The parent's data map (single record) or null for batch
     * @param allNodes All tree nodes
     * @param nodeMap Map of node ID → TreeNode
     * @param isSingleParent True if parent is a single record (root), false if batch
     */
    private static void processChildNodes(
        String parentId,
        Map<String, Object> parentDataMap,
        List<TreeNode> allNodes,
        Map<String, TreeNode> nodeMap,
        Boolean isSingleParent
    ) {
        // Find children of this parent
        List<TreeNode> children = new List<TreeNode>();
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == parentId) {
                children.add(tn);
            }
        }

        for (TreeNode child : children) {
            if (String.isBlank(child.lookupField) || String.isBlank(child.relationshipName)) {
                continue;
            }

            // Collect parent record IDs (the parent's Id, or its parentKeyField lookup value)
            Set<Id> parentIds = new Set<Id>();
            if (isSingleParent) {
                Id joinKey = joinKeyFor(child, parentDataMap);
                if (joinKey != null) {
                    parentIds.add(joinKey);
                }
            }
            if (parentIds.isEmpty()) {
                if (child.parentKeyField != null) {
                    // Parent's lookup is blank: still stitch an empty result so tags render blank
                    stitchChild(parentDataMap, child, new List<Map<String, Object>>());
                }
                continue;
            }

            // Build child query
            List<String> selectFields = new List<String>();
            if (!child.fields.contains('Id')) {
                selectFields.add('Id');
            }
            selectFields.addAll(child.fields);
            selectFields.addAll(child.parentFields);
            addFieldOnce(selectFields, child.lookupField);

            // Junction fields
            if (child.junction != null) {
                String targetIdField = (String) child.junction.get('targetIdField');
                if (String.isNotBlank(targetIdField) && !selectFields.contains(targetIdField)) {
                    selectFields.add(targetIdField);
                }
                List<Object> jFields = (List<Object>) child.junction.get('junctionFields');
                if (jFields != null) {
                    for (Object jf : jFields) {
                        String jfs = String.valueOf(jf);
                        if (!selectFields.contains(jfs)) {
                            selectFields.add(jfs);
                        }
                    }
                }
            }

            // Allowlist validation: object verified against Schema.getGlobalDescribe()
            SObjectType childObjType = validateObjectName(child.objectApiName);
            // Allowlist validation: get field map for ORDER BY field validation
            Map<String, Schema.SObjectField> childNodeFieldMap = childObjType.getDescribe().fields.getMap();
            addCurrencyIsoCodeField(selectFields, childNodeFieldMap);

            // Issue #67: ProcessInstanceHistory and ProcessInstanceWorkitem
            // are NOT standalone-queryable. Route through a parent subquery
            // from ProcessInstance and unwrap.
            Boolean isProcessInstanceChild =
                child.objectApiName == 'ProcessInstanceHistory' ||
                child.objectApiName == 'ProcessInstanceWorkitem';

            List<SObject> childResults;
            if (isProcessInstanceChild) {
                String piQuery =
                    'SELECT Id, (SELECT ' +
                    String.join(selectFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(child.relationshipName);
                try {
                    if (String.isNotBlank(child.whereClause)) {
                        piQuery += ' WHERE ' + sanitizeClause(child.whereClause, 'WHERE');
                    }
                    if (String.isNotBlank(child.orderByClause)) {
                        piQuery += ' ORDER BY ' + sanitizeClause(child.orderByClause, 'ORDER BY', childNodeFieldMap);
                    }
                    if (String.isNotBlank(child.limitClause)) {
                        piQuery += ' LIMIT ' + sanitizeClause(child.limitClause, 'LIMIT');
                    }
                    piQuery += ') FROM ProcessInstance WHERE Id IN :parentIds';

                    List<SObject> piResults = Database.query(piQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                    childResults = new List<SObject>();
                    for (SObject pi : piResults) {
                        SObject[] piChildren = pi.getSObjects(child.relationshipName);
                        if (piChildren != null) {
                            childResults.addAll(piChildren);
                        }
                    }
                } catch (Exception e) {
                    // ProcessInstance subquery failed — skip this child relationship
                    continue;
                }
            } else {
                String childQuery =
                    'SELECT ' +
                    String.join(selectFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(child.objectApiName) +
                    ' WHERE ' +
                    String.escapeSingleQuotes(child.lookupField) +
                    ' IN :parentIds';
                try {
                    if (String.isNotBlank(child.whereClause)) {
                        childQuery += ' AND ' + sanitizeClause(child.whereClause, 'WHERE');
                    }
                    // Allowlist validation: ORDER BY fields verified against Schema.describeSObjects() field map
                    if (String.isNotBlank(child.orderByClause)) {
                        childQuery += ' ORDER BY ' + sanitizeClause(child.orderByClause, 'ORDER BY', childNodeFieldMap);
                    }
                    if (String.isNotBlank(child.limitClause)) {
                        childQuery += ' LIMIT ' + sanitizeClause(child.limitClause, 'LIMIT');
                    }

                    childResults = Database.query(childQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                } catch (Exception e) {
                    // Child query failed — skip this child relationship
                    continue;
                }
            }

            // Group by parent lookup field
            Map<Id, List<Map<String, Object>>> grouped = new Map<Id, List<Map<String, Object>>>();
            for (SObject rec : childResults) {
                Id parentRecId = (Id) rec.get(child.lookupField);
                if (!grouped.containsKey(parentRecId)) {
                    grouped.put(parentRecId, new List<Map<String, Object>>());
                }
                grouped.get(parentRecId).add(mapSObject(rec));
            }

            // Stitch into parent (keyed by the same join key the query used)
            Id stitchKey = joinKeyFor(child, parentDataMap);
            if (stitchKey != null) {
                List<Map<String, Object>> childRecords = grouped.containsKey(stitchKey)
                    ? grouped.get(stitchKey)
                    : new List<Map<String, Object>>();

                stitchChild(parentDataMap, child, childRecords);

                // Junction stitching: if this node has a junction config, stitch target data
                if (child.junction != null) {
                    stitchJunctionForTree(childRecords, child.junction);
                }

                // Recurse: process this child's children for each child record
                for (Map<String, Object> childRec : childRecords) {
                    processChildNodes(child.id, childRec, allNodes, nodeMap, true);
                }
            }
        }
    }

    /**
     * Bulk version of processChildNodes. Processes children for ALL parent records
     * in a single SOQL query per child node level, then stitches results back.
     * @param parentNodeId The tree node ID of the parent
     * @param parentDataMaps Map of parent record Id → data map (all parents at this level)
     * @param allNodes All tree nodes
     * @param nodeMap Map of node ID → TreeNode
     */
    private static void processChildNodesBulk(
        String parentNodeId,
        Map<Id, Map<String, Object>> parentDataMaps,
        List<TreeNode> allNodes,
        Map<String, TreeNode> nodeMap
    ) {
        // Find children of this parent node
        List<TreeNode> children = new List<TreeNode>();
        for (TreeNode tn : allNodes) {
            if (tn.parentNodeId == parentNodeId) {
                children.add(tn);
            }
        }

        for (TreeNode child : children) {
            if (String.isBlank(child.lookupField) || String.isBlank(child.relationshipName)) {
                continue;
            }

            // Collect ALL parent join keys (record Ids, or each parent's parentKeyField value)
            Set<Id> parentIds;
            if (child.parentKeyField == null) {
                parentIds = parentDataMaps.keySet();
            } else {
                parentIds = new Set<Id>();
                for (Map<String, Object> parentData : parentDataMaps.values()) {
                    Id joinKey = joinKeyFor(child, parentData);
                    if (joinKey != null) {
                        parentIds.add(joinKey);
                    } else {
                        stitchChild(parentData, child, new List<Map<String, Object>>());
                    }
                }
            }
            if (parentIds.isEmpty()) {
                continue;
            }

            // Build child query
            List<String> selectFields = new List<String>();
            if (!child.fields.contains('Id')) {
                selectFields.add('Id');
            }
            selectFields.addAll(child.fields);
            selectFields.addAll(child.parentFields);
            addFieldOnce(selectFields, child.lookupField);

            // Junction fields
            if (child.junction != null) {
                String targetIdField = (String) child.junction.get('targetIdField');
                if (String.isNotBlank(targetIdField) && !selectFields.contains(targetIdField)) {
                    selectFields.add(targetIdField);
                }
                List<Object> jFields = (List<Object>) child.junction.get('junctionFields');
                if (jFields != null) {
                    for (Object jf : jFields) {
                        String jfs = String.valueOf(jf);
                        if (!selectFields.contains(jfs)) {
                            selectFields.add(jfs);
                        }
                    }
                }
            }

            // Allowlist validation: object verified against Schema.getGlobalDescribe()
            SObjectType bulkChildObjType = validateObjectName(child.objectApiName);
            // Allowlist validation: get field map for ORDER BY field validation
            Map<String, Schema.SObjectField> bulkChildFieldMap = bulkChildObjType.getDescribe().fields.getMap();
            addCurrencyIsoCodeField(selectFields, bulkChildFieldMap);

            // Issue #67: ProcessInstanceHistory and ProcessInstanceWorkitem
            // are NOT standalone-queryable. Route through a parent subquery
            // from ProcessInstance and unwrap.
            Boolean isProcessInstanceChild =
                child.objectApiName == 'ProcessInstanceHistory' ||
                child.objectApiName == 'ProcessInstanceWorkitem';

            List<SObject> childResults;
            // Set only on the flat-query branch below, where the authored per-record
            // LIMIT has to be re-applied in memory after grouping. The ProcessInstance
            // branch uses a correlated subquery, whose LIMIT is already per-parent.
            Integer perParentLimit = null;
            if (isProcessInstanceChild) {
                String piQuery =
                    'SELECT Id, (SELECT ' +
                    String.join(selectFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(child.relationshipName);
                try {
                    if (String.isNotBlank(child.whereClause)) {
                        piQuery += ' WHERE ' + sanitizeClause(child.whereClause, 'WHERE');
                    }
                    if (String.isNotBlank(child.orderByClause)) {
                        piQuery += ' ORDER BY ' + sanitizeClause(child.orderByClause, 'ORDER BY', bulkChildFieldMap);
                    }
                    if (String.isNotBlank(child.limitClause)) {
                        piQuery += ' LIMIT ' + sanitizeClause(child.limitClause, 'LIMIT');
                    }
                    piQuery += ') FROM ProcessInstance WHERE Id IN :parentIds';

                    List<SObject> piResults = Database.query(piQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                    childResults = new List<SObject>();
                    for (SObject pi : piResults) {
                        SObject[] piChildren = pi.getSObjects(child.relationshipName);
                        if (piChildren != null) {
                            childResults.addAll(piChildren);
                        }
                    }
                } catch (Exception e) {
                    // ProcessInstance bulk subquery failed — skip this child relationship
                    continue;
                }
            } else {
                // Single query for ALL parents
                String childQuery =
                    'SELECT ' +
                    String.join(selectFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(child.objectApiName) +
                    ' WHERE ' +
                    String.escapeSingleQuotes(child.lookupField) +
                    ' IN :parentIds';

                try {
                    if (String.isNotBlank(child.whereClause)) {
                        childQuery += ' AND ' + sanitizeClause(child.whereClause, 'WHERE');
                    }
                    // Allowlist validation: ORDER BY fields verified against Schema.describeSObjects() field map
                    if (String.isNotBlank(child.orderByClause)) {
                        childQuery += ' ORDER BY ' + sanitizeClause(child.orderByClause, 'ORDER BY', bulkChildFieldMap);
                    }
                    if (String.isNotBlank(child.limitClause)) {
                        String safeLimit = sanitizeClause(child.limitClause, 'LIMIT');
                        Integer authored = null;
                        try {
                            authored = Integer.valueOf(safeLimit.trim());
                        } catch (Exception parseIgnored) {
                            authored = null;
                        }
                        if (authored != null && authored > 0) {
                            // The authored LIMIT is PER RECORD. Unlike the single-record path
                            // — where parentIds holds exactly one Id, so LIMIT n is naturally
                            // per record — this query spans every record in the batch. A bare
                            // LIMIT n returned n rows for the WHOLE job: the first parents
                            // consumed them all and every other record got an empty collection,
                            // so {#Children} rendered nothing and {^Children} fired its inverse
                            // branch.
                            //
                            // No flat SOQL LIMIT can express "n per parent" — scaling it to
                            // n × parentCount still starves a skewed set, because one parent
                            // with more than n children eats the surplus. So the clause is
                            // dropped from the query and re-applied per parent after grouping.
                            // This fetches no more rows than a child node with NO limit clause
                            // already fetches on this same path, so it adds no new ceiling risk.
                            perParentLimit = authored;
                        } else {
                            childQuery += ' LIMIT ' + safeLimit;
                        }
                    }

                    childResults = Database.query(childQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                } catch (Exception e) {
                    // Bulk child query failed — skip this child relationship
                    continue;
                }
            }

            // Group by parent lookup field
            Map<Id, List<Map<String, Object>>> grouped = new Map<Id, List<Map<String, Object>>>();
            for (SObject rec : childResults) {
                Id parentRecId = (Id) rec.get(child.lookupField);
                if (!grouped.containsKey(parentRecId)) {
                    grouped.put(parentRecId, new List<Map<String, Object>>());
                }
                // Re-apply the authored per-record LIMIT. The query's ORDER BY survives
                // grouping — a global sort keeps the correct relative order inside each
                // parent's bucket — so taking the first n per parent yields the same rows
                // the single-record path would have returned.
                if (perParentLimit != null && grouped.get(parentRecId).size() >= perParentLimit) {
                    continue;
                }
                grouped.get(parentRecId).add(mapSObject(rec));
            }

            // Stitch into each parent's data map
            Map<Id, Map<String, Object>> allChildDataMaps = new Map<Id, Map<String, Object>>();
            for (Id parentRecId : parentDataMaps.keySet()) {
                Map<String, Object> parentData = parentDataMaps.get(parentRecId);
                // Several parents can share one parentKeyField value (two projects on one
                // Opportunity); they share the same read-only child maps, so grandchild
                // stitching below lands once and is visible to every parent.
                Id joinKey = child.parentKeyField == null ? parentRecId : joinKeyFor(child, parentData);
                if (joinKey == null) {
                    continue; // already stitched empty above
                }
                List<Map<String, Object>> childRecords = grouped.containsKey(joinKey)
                    ? grouped.get(joinKey)
                    : new List<Map<String, Object>>();

                stitchChild(parentData, child, childRecords);

                // Junction stitching
                if (child.junction != null) {
                    stitchJunctionForTree(childRecords, child.junction);
                }

                // Collect child records for next-level recursion
                for (Map<String, Object> childRec : childRecords) {
                    Object childIdVal = childRec.get('Id');
                    if (childIdVal != null) {
                        try {
                            allChildDataMaps.put(Id.valueOf(String.valueOf(childIdVal)), childRec);
                        } catch (Exception e) {
                            // Intentionally swallowed — non-ID value in child record
                            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
                        }
                    }
                }
            }

            // Recurse: process this child node's children for all child records
            if (!allChildDataMaps.isEmpty()) {
                processChildNodesBulk(child.id, allChildDataMaps, allNodes, nodeMap);
            }
        }
    }

    /**
     * Stitches junction target data into child records (tree version).
     * Same concept as stitchJunctionTargets but works with the tree node junction config.
     */
    private static void stitchJunctionForTree(
        List<Map<String, Object>> junctionRecords,
        Map<String, Object> junctionConfig
    ) {
        String targetObject = (String) junctionConfig.get('targetObject');
        String targetIdField = (String) junctionConfig.get('targetIdField');
        if (String.isBlank(targetObject) || String.isBlank(targetIdField)) {
            return;
        }

        // Schema validation: validate target object and fields
        SObjectType targetType = validateObjectName(targetObject);

        List<String> targetFields = new List<String>();
        List<Object> tfl = (List<Object>) junctionConfig.get('targetFields');
        if (tfl != null) {
            for (Object f : tfl) {
                targetFields.add(String.valueOf(f));
            }
        }
        // Validate target fields against schema
        targetFields = validateFieldList(targetFields, targetType);
        if (targetFields.isEmpty()) {
            return;
        }
        if (!targetFields.contains('Id')) {
            targetFields.add(0, 'Id');
        }

        // Collect target IDs
        Set<Id> targetIds = new Set<Id>();
        for (Map<String, Object> rec : junctionRecords) {
            Object idVal = rec.get(targetIdField);
            if (idVal != null) {
                try {
                    targetIds.add(Id.valueOf(String.valueOf(idVal)));
                } catch (Exception e) {
                    // Intentionally swallowed — non-ID value in junction target
                    String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
                }
            }
        }
        if (targetIds.isEmpty()) {
            return;
        }

        // Query targets
        String tQuery =
            'SELECT ' +
            String.join(targetFields, ', ') +
            ' FROM ' +
            String.escapeSingleQuotes(targetObject) +
            ' WHERE Id IN :targetIds';

        Map<Id, Map<String, Object>> targetMap = new Map<Id, Map<String, Object>>();
        try {
            List<SObject> targetRecs = Database.query(tQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — dynamic elements allowlist-validated; USER_MODE enforced
            for (SObject rec : targetRecs) {
                targetMap.put(rec.Id, mapSObject(rec));
            }
        } catch (Exception e) {
            // Junction target query failed — skip stitching
            return;
        }

        // Stitch
        for (Map<String, Object> jRec : junctionRecords) {
            Object idVal = jRec.get(targetIdField);
            if (idVal == null) {
                continue;
            }
            try {
                Id tId = Id.valueOf(String.valueOf(idVal));
                Map<String, Object> tData = targetMap.get(tId);
                if (tData != null) {
                    jRec.put(targetObject, tData);
                }
            } catch (Exception e) {
                // Intentionally swallowed — non-ID value in target field
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
            }
        }
    }

    private static void parseConfigParts(
        String fieldsConfig,
        String baseObject,
        Map<String, SObjectField> fieldMap,
        List<String> flatParts,
        List<SubquerySpec> deepSpecs
    ) {
        // Split by comma at paren level 0
        List<String> rawParts = splitTopLevel(fieldsConfig);

        for (String part : rawParts) {
            String trimmed = part.trim();
            if (String.isBlank(trimmed)) {
                continue;
            }

            String upper = trimmed.toUpperCase();
            if (trimmed.startsWith('(') && upper.contains('SELECT') && upper.contains('FROM')) {
                // This is a subquery — check if it has nested subqueries
                SubquerySpec spec = parseSubquerySpec(trimmed, baseObject);
                if (spec != null) {
                    deepSpecs.add(spec);
                    // Build a flattened version for Level 0 (strip nested subqueries)
                    String flatSubquery = buildFlatSubquery(spec);
                    flatParts.add(flatSubquery);
                }
                // If parse fails: drop the token. Earlier code passed it through with
                // String.escapeSingleQuotes, which is near-useless for unquoted SOQL —
                // an unparseable subquery should never reach Database.query.
            } else {
                // Regular field — validate
                String validated = validateField(trimmed, fieldMap);
                if (validated != null) {
                    flatParts.add(validated);
                }
            }
        }
    }

    /**
     * Splits a config string by commas, respecting parenthesis nesting.
     */
    private static List<String> splitTopLevel(String input) {
        List<String> parts = new List<String>();
        String current = '';
        Integer parenLevel = 0;

        for (Integer i = 0; i < input.length(); i++) {
            String ch = input.substring(i, i + 1);

            // Auto-split field from adjacent subquery: "Account.Name (SELECT..."
            if (ch == '(' && parenLevel == 0 && String.isNotBlank(current.trim())) {
                parts.add(current.trim());
                current = '';
            }

            if (ch == '(') {
                parenLevel++;
            }
            if (ch == ')') {
                parenLevel--;
            }

            if (ch == ',' && parenLevel == 0) {
                parts.add(current.trim());
                current = '';
            } else {
                current += ch;
            }
        }
        if (String.isNotBlank(current.trim())) {
            parts.add(current.trim());
        }
        return parts;
    }

    /**
     * Parses a subquery string into a SubquerySpec, extracting any nested subqueries.
     * Input: (SELECT Name, Amount, (SELECT Quantity FROM OpportunityLineItems) FROM Opportunities WHERE ...)
     */
    private static SubquerySpec parseSubquerySpec(String subqueryStr, String parentObject) {
        // Strip outer parens
        String innerStr = subqueryStr.trim();
        if (innerStr.startsWith('(')) {
            innerStr = innerStr.substring(1);
        }
        if (innerStr.endsWith(')')) {
            innerStr = innerStr.substring(0, innerStr.length() - 1);
        }
        innerStr = innerStr.trim();

        // Extract: SELECT <fields> FROM <relationship> [WHERE ...] [ORDER BY ...] [LIMIT ...]
        String upperInner = innerStr.toUpperCase();
        Integer selectIdx = upperInner.indexOf('SELECT ');
        Integer fromIdx = findKeywordAtLevel0(innerStr, 'FROM');
        if (selectIdx == -1 || fromIdx == -1) {
            return null;
        }

        String fieldsPart = innerStr.substring(selectIdx + 7, fromIdx).trim();
        String afterFrom = innerStr.substring(fromIdx + 5).trim();

        // Extract relationship name and optional WHERE/ORDER BY/LIMIT
        String relationshipName;
        String whereClause;
        String orderByClause;
        String limitClause;

        Integer whereIdx = findKeywordAtLevel0(afterFrom, 'WHERE');
        Integer orderIdx = findKeywordAtLevel0(afterFrom, 'ORDER');
        Integer limitIdx = findKeywordAtLevel0(afterFrom, 'LIMIT');

        Integer firstClauseIdx = afterFrom.length();
        if (whereIdx != -1 && whereIdx < firstClauseIdx) {
            firstClauseIdx = whereIdx;
        }
        if (orderIdx != -1 && orderIdx < firstClauseIdx) {
            firstClauseIdx = orderIdx;
        }
        if (limitIdx != -1 && limitIdx < firstClauseIdx) {
            firstClauseIdx = limitIdx;
        }

        relationshipName = afterFrom.substring(0, firstClauseIdx).trim();

        whereClause = (whereIdx != -1) ? extractClause(afterFrom, whereIdx + 6, orderIdx, limitIdx) : null;
        orderByClause = (orderIdx != -1) ? extractClause(afterFrom, orderIdx + 9, limitIdx, -1) : null;
        limitClause = (limitIdx != -1) ? afterFrom.substring(limitIdx + 6).trim() : null;

        SubquerySpec spec = new SubquerySpec();
        spec.relationshipName = relationshipName;
        spec.whereClause = whereClause;
        spec.orderByClause = orderByClause;
        spec.limitClause = limitClause;

        // Resolve child object and parent ID field from Schema
        resolveChildSchema(spec, parentObject);

        // Check if fieldsPart contains nested subqueries
        List<String> fieldTokens = splitTopLevel(fieldsPart);
        List<String> plainFields = new List<String>();

        for (String token : fieldTokens) {
            String trimToken = token.trim();
            String upperToken = trimToken.toUpperCase();
            if (trimToken.startsWith('(') && upperToken.contains('SELECT') && upperToken.contains('FROM')) {
                // Nested subquery — parse as grandchild
                if (String.isNotBlank(spec.childObjectApiName)) {
                    SubquerySpec grandchild = parseSubquerySpec(trimToken, spec.childObjectApiName);
                    if (grandchild != null) {
                        spec.children.add(grandchild);
                    }
                }
            } else if (String.isNotBlank(trimToken)) {
                plainFields.add(trimToken);
            }
        }

        // Always include Id for stitching
        Boolean hasId = false;
        for (String f : plainFields) {
            if (f.equalsIgnoreCase('Id')) {
                hasId = true;
                break;
            }
        }
        if (!hasId) {
            plainFields.add(0, 'Id');
        }

        spec.fieldsOnly = String.join(plainFields, ', ');
        return spec;
    }

    /**
     * Finds a SOQL keyword at parenthesis level 0 (not inside a subquery).
     */
    private static Integer findKeywordAtLevel0(String input, String keyword) {
        String upper = input.toUpperCase();
        String target = ' ' + keyword.toUpperCase() + ' ';
        Integer parenLvl = 0;
        // Also check at start of string
        if (upper.startsWith(keyword.toUpperCase() + ' ') && parenLvl == 0) {
            return 0;
        }

        for (Integer i = 0; i < input.length(); i++) {
            String ch = input.substring(i, i + 1);
            if (ch == '(') {
                parenLvl++;
            }
            if (ch == ')') {
                parenLvl--;
            }
            if (parenLvl == 0 && i + target.length() <= upper.length()) {
                if (upper.substring(i, i + target.length()) == target) {
                    return i + 1; // position of keyword (after the space)
                }
            }
        }
        return -1;
    }

    /**
     * Extracts a clause value between the current keyword and the next keyword.
     */
    private static String extractClause(String source, Integer startIdx, Integer nextIdx1, Integer nextIdx2) {
        Integer endIdx = source.length();
        if (nextIdx1 != -1 && nextIdx1 < endIdx) {
            endIdx = nextIdx1;
        }
        if (nextIdx2 != -1 && nextIdx2 < endIdx) {
            endIdx = nextIdx2;
        }
        return source.substring(startIdx, endIdx).trim();
    }

    /**
     * Allowlist validation: relationship name verified against Schema.describeSObjects().getChildRelationships().
     * Resolves the child object API name and parent lookup field from Schema.
     */
    private static void resolveChildSchema(SubquerySpec spec, String parentObjectName) {
        SObjectType parentType = Schema.getGlobalDescribe().get(parentObjectName);
        if (parentType == null) {
            return;
        }

        for (Schema.ChildRelationship cr : parentType.getDescribe().getChildRelationships()) {
            if (cr.getRelationshipName() == spec.relationshipName) {
                spec.childObjectApiName = String.valueOf(cr.getChildSObject());
                spec.parentIdField = String.valueOf(cr.getField());
                return;
            }
        }

        // Fallback: user may have typed the object name (Short_Code__c) instead of the
        // relationship name (Short_Codes__r). Find the child relationship by object name
        // and correct the spec's relationshipName so the SOQL subquery uses the right FROM.
        for (Schema.ChildRelationship cr : parentType.getDescribe().getChildRelationships()) {
            if (
                cr.getRelationshipName() != null &&
                String.valueOf(cr.getChildSObject()).equalsIgnoreCase(spec.relationshipName)
            ) {
                spec.childObjectApiName = String.valueOf(cr.getChildSObject());
                spec.parentIdField = String.valueOf(cr.getField());
                spec.relationshipName = cr.getRelationshipName();
                return;
            }
        }

        // Child relationship not found — throw to prevent unvalidated relationship names in SOQL
        throw new DocGenException(
            'Invalid or inaccessible child relationship: ' + spec.relationshipName + ' on ' + parentObjectName
        );
    }

    /**
     * Builds a flat subquery for Level 0 (strips nested grandchild subqueries).
     * SOQL injection mitigation:
     *   - relationshipName is allowlist-validated by resolveChildSchema (throws if not in
     *     parent describe's child relationships).
     *   - fieldsOnly tokens are allowlist-validated against the child object's field map
     *     before concatenation (parseSubquerySpec leaves them raw; we validate here).
     *   - WHERE/ORDER BY/LIMIT routed through sanitizeClause (keyword blocklist + numeric LIMIT
     *     + Schema-allowlist for ORDER BY field names) — same gate V2/V3 paths use. Earlier
     *     versions used String.escapeSingleQuotes here, which is near-useless for unquoted
     *     SOQL clauses; that path is closed.
     */
    private static String buildFlatSubquery(SubquerySpec spec) {
        // Resolve child object field map for fields + ORDER BY allowlist validation
        Map<String, Schema.SObjectField> childFieldMap = null;
        if (String.isNotBlank(spec.childObjectApiName)) {
            SObjectType childType = Schema.getGlobalDescribe().get(spec.childObjectApiName);
            if (childType != null) {
                childFieldMap = childType.getDescribe().fields.getMap();
            }
        }

        // Validate fieldsOnly tokens against the child describe. Drop unknown tokens
        // (matches V2 silent-drop behavior). If everything got dropped, fall back to Id.
        String validatedFields;
        if (childFieldMap != null && String.isNotBlank(spec.fieldsOnly)) {
            List<String> validated = new List<String>();
            for (String token : spec.fieldsOnly.split(',')) {
                String v = validateField(token.trim(), childFieldMap);
                if (v != null) {
                    validated.add(v);
                }
            }
            if (validated.isEmpty()) {
                validated.add('Id');
            }
            // Multi-currency: carry each child row's own ISO code so aggregate tags can
            // detect a mixed-currency row set instead of silently adding across currencies.
            addCurrencyIsoCodeField(validated, childFieldMap);
            validatedFields = String.join(validated, ', ');
        } else {
            // No describe available — keep prior behavior with single-quote escape as
            // a last-ditch defense. resolveChildSchema would have thrown if the parent
            // describe didn't yield a child; this branch is effectively unreachable for
            // valid configs.
            validatedFields = String.isBlank(spec.fieldsOnly) ? 'Id' : String.escapeSingleQuotes(spec.fieldsOnly);
        }

        String sq = '(SELECT ' + validatedFields + ' FROM ' + String.escapeSingleQuotes(spec.relationshipName);
        if (String.isNotBlank(spec.whereClause)) {
            sq += ' WHERE ' + sanitizeClause(spec.whereClause, 'WHERE');
        }
        if (String.isNotBlank(spec.orderByClause)) {
            sq += ' ORDER BY ' + sanitizeClause(spec.orderByClause, 'ORDER BY', childFieldMap);
        }
        if (String.isNotBlank(spec.limitClause)) {
            sq += ' LIMIT ' + sanitizeClause(spec.limitClause, 'LIMIT');
        }
        sq += ')';
        return sq;
    }

    /**
     * Builds the Level 0 SELECT clause from validated flat parts.
     */
    private static String buildLevel0Select(List<String> parts, List<SubquerySpec> specs) {
        String result = '';
        for (String part : parts) {
            if (String.isNotBlank(result)) {
                result += ', ';
            }
            result += part;
        }
        return result;
    }

    /**
     * Stitches grandchild data into the data map via follow-up queries.
     * For each child record in the parent's child list, queries grandchildren
     * using IN :parentIds and injects them into the child record's map.
     */
    private static void stitchGrandchildren(Map<String, Object> data, SubquerySpec parentSpec) {
        // Get the child records list from the data map
        Object childData = data.get(parentSpec.relationshipName);
        if (childData == null || !(childData instanceof Map<String, Object>)) {
            return;
        }

        Map<String, Object> childMap = (Map<String, Object>) childData;
        Object recordsObj = childMap.get('records');
        if (recordsObj == null || !(recordsObj instanceof List<Object>)) {
            return;
        }

        List<Object> childRecords = (List<Object>) recordsObj;
        if (childRecords.isEmpty()) {
            return;
        }

        // For each grandchild spec, query and stitch
        for (SubquerySpec grandchildSpec : parentSpec.children) {
            if (String.isBlank(grandchildSpec.childObjectApiName) || String.isBlank(grandchildSpec.parentIdField)) {
                continue;
            }

            // Collect parent IDs
            Set<Id> parentIds = new Set<Id>();
            for (Object rec : childRecords) {
                if (rec instanceof Map<String, Object>) {
                    Object idVal = ((Map<String, Object>) rec).get('Id');
                    if (idVal != null) {
                        try {
                            parentIds.add(Id.valueOf(String.valueOf(idVal)));
                        } catch (Exception e) {
                            // Intentionally swallowed — non-ID value in child record
                            String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
                        }
                    }
                }
            }
            if (parentIds.isEmpty()) {
                continue;
            }

            // Query grandchildren
            // Allowlist validation: grandchild object verified against Schema.getGlobalDescribe()
            SObjectType gcObjType = validateObjectName(grandchildSpec.childObjectApiName);
            Map<String, Schema.SObjectField> gcFieldMap = gcObjType.getDescribe().fields.getMap();

            // Allowlist validation: fieldsOnly tokens were parsed from raw user config in
            // parseSubquerySpec; revalidate each against the resolved grandchild describe
            // before concatenation into SOQL.
            List<String> gcValidatedFields = new List<String>();
            if (String.isNotBlank(grandchildSpec.fieldsOnly)) {
                for (String token : grandchildSpec.fieldsOnly.split(',')) {
                    String v = validateField(token.trim(), gcFieldMap);
                    if (v != null) {
                        gcValidatedFields.add(v);
                    }
                }
            }
            if (gcValidatedFields.isEmpty()) {
                gcValidatedFields.add('Id');
            }
            // parentIdField comes from Schema.ChildRelationship.getField() (resolveChildSchema)
            // — already allowlist-trusted, but escape defensively before concat.
            if (!gcValidatedFields.contains(grandchildSpec.parentIdField)) {
                gcValidatedFields.add(String.escapeSingleQuotes(grandchildSpec.parentIdField));
            }

            // Issue #67: ProcessInstanceHistory and ProcessInstanceWorkitem
            // are NOT standalone-queryable. Route through a parent subquery
            // from ProcessInstance and unwrap. Other objects use the regular
            // standalone-query path.
            Boolean isProcessInstanceChild =
                grandchildSpec.childObjectApiName == 'ProcessInstanceHistory' ||
                grandchildSpec.childObjectApiName == 'ProcessInstanceWorkitem';

            List<SObject> gcResults;
            if (isProcessInstanceChild) {
                String piQuery =
                    'SELECT Id, (SELECT ' +
                    String.join(gcValidatedFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(grandchildSpec.relationshipName);
                if (String.isNotBlank(grandchildSpec.whereClause)) {
                    piQuery += ' WHERE ' + sanitizeClause(grandchildSpec.whereClause, 'WHERE');
                }
                if (String.isNotBlank(grandchildSpec.orderByClause)) {
                    piQuery += ' ORDER BY ' + sanitizeClause(grandchildSpec.orderByClause, 'ORDER BY', gcFieldMap);
                }
                if (String.isNotBlank(grandchildSpec.limitClause)) {
                    piQuery += ' LIMIT ' + sanitizeClause(grandchildSpec.limitClause, 'LIMIT');
                }
                piQuery += ') FROM ProcessInstance WHERE Id IN :parentIds';

                List<SObject> piResults;
                try {
                    piResults = Database.query(piQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                } catch (Exception e) {
                    // ProcessInstance subquery failed — skip this relationship
                    continue;
                }

                gcResults = new List<SObject>();
                for (SObject pi : piResults) {
                    SObject[] children = pi.getSObjects(grandchildSpec.relationshipName);
                    if (children != null) {
                        gcResults.addAll(children);
                    }
                }
            } else {
                String gcQuery =
                    'SELECT ' +
                    String.join(gcValidatedFields, ', ') +
                    ' FROM ' +
                    String.escapeSingleQuotes(grandchildSpec.childObjectApiName) +
                    ' WHERE ' +
                    String.escapeSingleQuotes(grandchildSpec.parentIdField) +
                    ' IN :parentIds';
                if (String.isNotBlank(grandchildSpec.whereClause)) {
                    gcQuery += ' AND ' + sanitizeClause(grandchildSpec.whereClause, 'WHERE');
                }
                // Allowlist validation: ORDER BY fields verified against Schema.describeSObjects() field map
                if (String.isNotBlank(grandchildSpec.orderByClause)) {
                    gcQuery += ' ORDER BY ' + sanitizeClause(grandchildSpec.orderByClause, 'ORDER BY', gcFieldMap);
                }
                if (String.isNotBlank(grandchildSpec.limitClause)) {
                    gcQuery += ' LIMIT ' + sanitizeClause(grandchildSpec.limitClause, 'LIMIT');
                }

                try {
                    gcResults = Database.query(gcQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — all dynamic elements allowlist-validated against Schema.describeSObjects() field map; USER_MODE enforced
                } catch (Exception e) {
                    // Grandchild query failed — skip this relationship
                    continue;
                }
            }

            // Group grandchild records by parent ID
            Map<Id, List<Map<String, Object>>> gcByParent = new Map<Id, List<Map<String, Object>>>();
            for (SObject gc : gcResults) {
                Id parentId = (Id) gc.get(grandchildSpec.parentIdField);
                if (!gcByParent.containsKey(parentId)) {
                    gcByParent.put(parentId, new List<Map<String, Object>>());
                }
                gcByParent.get(parentId).add(mapSObject(gc));
            }

            // Stitch into child records
            for (Object rec : childRecords) {
                if (!(rec instanceof Map<String, Object>)) {
                    continue;
                }
                Map<String, Object> childRec = (Map<String, Object>) rec;
                Object childIdVal = childRec.get('Id');
                if (childIdVal == null) {
                    continue;
                }

                Id childId;
                try {
                    childId = Id.valueOf(String.valueOf(childIdVal));
                } catch (Exception e) {
                    // Non-ID value — skip stitching for this child record
                    continue;
                }

                List<Map<String, Object>> gcList = gcByParent.containsKey(childId)
                    ? gcByParent.get(childId)
                    : new List<Map<String, Object>>();

                childRec.put(
                    grandchildSpec.relationshipName,
                    new Map<String, Object>{ 'totalSize' => gcList.size(), 'records' => gcList }
                );
            }

            // Great-grandchildren (and deeper): if the grandchild spec has its
            // own children, aggregate all grandchild records across all parent
            // records into one synthetic data map and recurse. One SOQL per
            // depth level — scales to arbitrary nesting without N+1 queries.
            // Map mutations propagate back to the original data via shared refs.
            if (!grandchildSpec.children.isEmpty()) {
                List<Map<String, Object>> allGrandchildren = new List<Map<String, Object>>();
                for (Object rec : childRecords) {
                    if (!(rec instanceof Map<String, Object>)) {
                        continue;
                    }
                    Object wrapper = ((Map<String, Object>) rec).get(grandchildSpec.relationshipName);
                    if (!(wrapper instanceof Map<String, Object>)) {
                        continue;
                    }
                    Object recsObj = ((Map<String, Object>) wrapper).get('records');
                    if (!(recsObj instanceof List<Object>)) {
                        continue;
                    }
                    for (Object gc : (List<Object>) recsObj) {
                        if (gc instanceof Map<String, Object>) {
                            allGrandchildren.add((Map<String, Object>) gc);
                        }
                    }
                }
                if (!allGrandchildren.isEmpty()) {
                    Map<String, Object> syntheticParent = new Map<String, Object>{
                        grandchildSpec.relationshipName => new Map<String, Object>{
                            'totalSize' => allGrandchildren.size(),
                            'records' => allGrandchildren
                        }
                    };
                    stitchGrandchildren(syntheticParent, grandchildSpec);
                }
            }
        }
    }

    /**
     * Allowlist validation: field verified against Schema.describeSObjects() field map.
     * Returns the validated field name, or null if the field does not exist in the describe.
     */
    private static String validateField(String fieldName, Map<String, SObjectField> fieldMap) {
        if (String.isBlank(fieldName)) {
            return null;
        }

        if (fieldMap.containsKey(fieldName)) {
            return String.escapeSingleQuotes(fieldName);
        }

        // Try appending __c
        if (!fieldName.endsWithIgnoreCase('__c') && fieldMap.containsKey(fieldName + '__c')) {
            return String.escapeSingleQuotes(fieldName + '__c');
        }

        // Relationship field: Account.Name, Owner.Email, etc.
        if (fieldName.contains('.')) {
            List<String> relParts = fieldName.split('\\.');
            if (relParts.size() >= 2) {
                String relName = relParts[0];
                for (Schema.SObjectField sof : fieldMap.values()) {
                    if (sof.getDescribe().getRelationshipName() == relName) {
                        return String.escapeSingleQuotes(fieldName);
                    }
                }
            }
            return null;
        }

        return null;
    }

    /**
     * Allowlist validation: object verified against Schema.getGlobalDescribe().
     * Throws DocGenException if the object is blank or not found in the org's describe.
     */
    private static SObjectType validateObjectName(String objectName) {
        if (String.isBlank(objectName)) {
            throw new DocGenException('Object name is required.');
        }
        SObjectType objType = Schema.getGlobalDescribe().get(objectName);
        if (objType == null) {
            throw new DocGenException('Invalid or inaccessible object: ' + objectName);
        }
        return objType;
    }

    /**
     * Allowlist validation: each field verified against Schema.describeSObjects() field map.
     * Silently drops fields not found in the describe (matching V1 behavior).
     */
    private static List<String> validateFieldList(List<String> fieldNames, SObjectType objType) {
        if (fieldNames == null || fieldNames.isEmpty()) {
            return new List<String>();
        }
        Map<String, SObjectField> fieldMap = objType.getDescribe().fields.getMap();
        List<String> validated = new List<String>();
        for (String f : fieldNames) {
            String v = validateField(f.trim(), fieldMap);
            if (v != null) {
                validated.add(v);
            }
        }
        return validated;
    }

    // 1.72 — getPopulatedFieldsAsMap() strips child subqueries that returned
    // zero rows, so an empty child relationship has no key in the data map.
    // For every declared rel in the template's query config, ensure the
    // map contains at least { 'totalSize': 0, 'records': [] } so
    // {Rel.totalSize} renders 0 (not blank) and {#IF Rel.totalSize != 0}
    // evaluates false. Existing populated wrappers are left alone.
    private static void ensureChildRelKeys(Map<String, Object> data, List<String> relNames) {
        if (data == null || relNames == null) {
            return;
        }
        for (String rel : relNames) {
            if (String.isBlank(rel)) {
                continue;
            }
            if (!data.containsKey(rel)) {
                data.put(rel, new Map<String, Object>{ 'totalSize' => 0, 'records' => new List<Object>() });
            }
        }
    }

    /**
     * Recursively maps an SObject to a Map<String, Object>.
     * Child lists become { 'totalSize': N, 'records': [...] }.
     * Parent lookups become nested maps.
     */
    private static Map<String, Object> mapSObject(SObject record) {
        Map<String, Object> data = new Map<String, Object>();
        Map<String, Object> populatedFields = record.getPopulatedFieldsAsMap();
        Map<String, String> picklistLabels = new Map<String, String>();
        Map<String, Schema.SObjectField> fieldMap = record.getSObjectType().getDescribe().fields.getMap();

        for (String key : populatedFields.keySet()) {
            try {
                Object value = populatedFields.get(key);

                if (value instanceof List<SObject>) {
                    List<Map<String, Object>> childList = new List<Map<String, Object>>();
                    for (SObject child : (List<SObject>) value) {
                        childList.add(mapSObject(child));
                    }
                    data.put(key, new Map<String, Object>{ 'totalSize' => childList.size(), 'records' => childList });
                } else if (value instanceof SObject) {
                    Map<String, Object> parentMap = mapSObject((SObject) value);
                    if (!parentMap.containsKey('Id')) {
                        try {
                            parentMap.put('Id', ((SObject) value).Id);
                        } catch (Exception ignored) {
                            // Parent record may not have Id populated — safe to skip
                            String noop = ignored.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
                        }
                    }
                    data.put(key, parentMap);
                } else if (value instanceof Address) {
                    Address addr = (Address) value;
                    data.put(
                        key,
                        new Map<String, Object>{
                            'street' => addr.getStreet(),
                            'city' => addr.getCity(),
                            'state' => addr.getState(),
                            'postalCode' => addr.getPostalCode(),
                            'country' => addr.getCountry()
                        }
                    );
                } else if (value instanceof Location) {
                    Location loc = (Location) value;
                    data.put(
                        key,
                        new Map<String, Object>{ 'latitude' => loc.getLatitude(), 'longitude' => loc.getLongitude() }
                    );
                } else {
                    // DATE-field timezone fix: Salesforce returns a Date field via untyped
                    // get()/getPopulatedFieldsAsMap() as a GMT-midnight Datetime. The merge
                    // formatter renders Datetimes in the running user's local time zone, so a
                    // user behind UTC saw the date rolled back a day (the "dates off by one"
                    // bug) — and once the value is JSON-serialized into a snapshot/cache it
                    // loses its type entirely. Apex instanceof can't tell Date from Datetime
                    // at runtime (both match Datetime), so we use the Schema field type: store
                    // DATE fields as a timezone-free "yyyy-MM-dd" STRING. That survives JSON
                    // round-trips intact and the formatter renders it by literal calendar day
                    // (GMT), so it never shifts in any time zone. Datetime fields are left
                    // untouched — they SHOULD render in local time.
                    Object toStore = value;
                    if (value instanceof Datetime) {
                        Schema.SObjectField sof = fieldMap.get(key.toLowerCase());
                        if (sof != null && sof.getDescribe().getType() == Schema.DisplayType.DATE) {
                            toStore = ((Datetime) value).formatGmt('yyyy-MM-dd');
                        }
                    }
                    data.put(key, toStore);
                    String label = resolvePicklistLabel(fieldMap, key, value);
                    if (label != null) {
                        picklistLabels.put(key, label);
                    }
                }
            } catch (Exception e) {
                // Intentionally swallowed — field mapping failed (e.g., blob field)
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — satisfies EmptyCatchBlock rule
            }
        }
        if (!picklistLabels.isEmpty()) {
            data.put('__docgenPicklistLabels', picklistLabels);
        }
        return data;
    }

    private static String resolvePicklistLabel(
        Map<String, Schema.SObjectField> fieldMap,
        String fieldName,
        Object value
    ) {
        if (fieldMap == null || String.isBlank(fieldName) || value == null) {
            return null;
        }
        Schema.SObjectField fieldToken = fieldMap.get(fieldName.toLowerCase());
        if (fieldToken == null) {
            return null;
        }
        Schema.DescribeFieldResult dfr = fieldToken.getDescribe();
        Schema.DisplayType fieldType = dfr.getType();
        if (fieldType != Schema.DisplayType.PICKLIST && fieldType != Schema.DisplayType.MULTIPICKLIST) {
            return null;
        }

        Map<String, String> labelsByValue = new Map<String, String>();
        for (Schema.PicklistEntry entry : dfr.getPicklistValues()) {
            labelsByValue.put(entry.getValue(), entry.getLabel());
        }

        String rawValue = String.valueOf(value);
        if (fieldType == Schema.DisplayType.MULTIPICKLIST) {
            List<String> labels = new List<String>();
            for (String part : rawValue.split(';')) {
                String trimmed = part.trim();
                labels.add(labelsByValue.containsKey(trimmed) ? labelsByValue.get(trimmed) : trimmed);
            }
            return String.join(labels, '; ');
        }
        return labelsByValue.containsKey(rawValue) ? labelsByValue.get(rawValue) : rawValue;
    }

    // ---------------------------------------------------------------------------
    // SOQL Clause Sanitization
    // ---------------------------------------------------------------------------

    /**
     * Validates a dynamic SOQL clause (WHERE, ORDER BY, or LIMIT fragment)
     * to prevent injection. Rejects clauses containing dangerous keywords.
     * Returns the clause if safe, throws DocGenException if not.
     */
    private static String sanitizeClause(String clause, String clauseType) {
        return sanitizeClause(clause, clauseType, null);
    }

    /**
     * Public wrapper so other controllers (e.g. DocGenController's template WHERE-clause evaluator)
     * can reuse the same sanitize rules without duplicating the keyword blocklist.
     */
    public static String sanitizeWhereClause(String clause) {
        return sanitizeClause(clause, 'WHERE');
    }

    /**
     * Sanitizes a SOQL clause (WHERE, ORDER BY, LIMIT) with keyword blocklist
     * and optional Schema allowlist validation for ORDER BY field names.
     * @param clause The raw clause value
     * @param clauseType One of 'WHERE', 'ORDER BY', 'LIMIT'
     * @param fieldMap Optional field map for allowlist validation of ORDER BY fields. Pass null to skip.
     */
    private static String sanitizeClause(String clause, String clauseType, Map<String, Schema.SObjectField> fieldMap) {
        if (String.isBlank(clause)) {
            return clause;
        }
        // Reject statement terminators and comments
        if (clause.contains(';') || clause.contains('--') || clause.contains('/*')) {
            throw new DocGenException('Invalid ' + clauseType + ' clause in query config.');
        }
        // Normalize whitespace for keyword matching
        String normalized = clause.replaceAll('\\s+', ' ').toUpperCase().trim();
        // LIMIT should be numeric only
        if (clauseType == 'LIMIT') {
            if (!clause.trim().isNumeric()) {
                throw new DocGenException('LIMIT clause must be a number.');
            }
            return clause;
        }
        // Reject DML and structural SOQL keywords that don't belong in clauses
        List<String> disallowed = new List<String>{
            'INSERT ',
            'UPDATE ',
            'DELETE ',
            'MERGE ',
            'UNDELETE ',
            'DROP ',
            'ALTER ',
            'CREATE ',
            'GRANT ',
            'REVOKE '
        };
        // WHERE clauses should not contain subqueries
        if (clauseType == 'WHERE') {
            disallowed.add('SELECT ');
        }
        for (String keyword : disallowed) {
            if (normalized.contains(keyword)) {
                throw new DocGenException('Invalid ' + clauseType + ' clause: disallowed keyword detected.');
            }
        }
        // Allowlist validation: ORDER BY field names verified against Schema.describeSObjects() field map.
        // Accepts:
        //   - Direct fields:                Name
        //   - Custom relationship fields:   My_Lookup__r.Field   (resolved via My_Lookup__c)
        //   - Standard relationship fields: Account.Name         (resolved via AccountId)
        //                                   Product2.Name        (resolved via Product2Id)
        //   - Polymorphic/owner:            Owner.Name           (resolved via OwnerId)
        if (clauseType == 'ORDER BY' && fieldMap != null) {
            for (String part : clause.split(',')) {
                String fieldName = part.trim().split('\\s+')[0].toLowerCase();
                String baseField = fieldName.contains('.') ? fieldName.split('\\.')[0] : fieldName;
                if (fieldMap.containsKey(baseField)) {
                    continue;
                }
                // Custom relationship: My_Lookup__r → My_Lookup__c
                String asCustomLookup = baseField.endsWith('__r')
                    ? baseField.substring(0, baseField.length() - 3) + '__c'
                    : null;
                if (asCustomLookup != null && fieldMap.containsKey(asCustomLookup)) {
                    continue;
                }
                // Standard relationship: RelName → RelNameId (Account → AccountId, Product2 → Product2Id, Owner → OwnerId)
                String asStdLookup = baseField + 'id';
                if (fieldMap.containsKey(asStdLookup)) {
                    continue;
                }
                throw new DocGenException('Invalid field in ORDER BY: ' + fieldName);
            }
        }
        return clause; // CxSAST: SOQL injection mitigated by keyword blocklist + Schema allowlist validation for ORDER BY fields
    }

    /**
     * V4: Custom Apex Data Provider.
     * Config format: {"v":4,"provider":"MyClassName"}
     * Instantiates the named class (must implement DocGenDataProvider),
     * calls getData(recordId), and returns the result.
     */
    private static Map<String, Object> getRecordDataV4(Id recordId, Map<String, Object> config) {
        String providerClassName = (String) config.get('provider');
        if (String.isBlank(providerClassName)) {
            throw new DocGenException('V4 config requires a "provider" class name.');
        }

        // Resolve class — try plain name first, then with package namespace
        Type providerType = Type.forName(providerClassName);
        if (providerType == null) {
            providerType = Type.forName('portwoodglobal', providerClassName);
        }
        if (providerType == null) {
            throw new DocGenException(
                'Apex class "' + providerClassName + '" not found. Ensure it exists and implements DocGenDataProvider.'
            );
        }

        Object instance = providerType.newInstance();
        if (!(instance instanceof DocGenDataProvider)) {
            throw new DocGenException(
                'Class "' + providerClassName + '" must implement the DocGenDataProvider interface.'
            );
        }

        DocGenDataProvider provider = (DocGenDataProvider) instance;
        Map<String, Object> data = provider.getData(recordId);

        if (data == null) {
            throw new DocGenException('Data provider "' + providerClassName + '" returned null.');
        }

        return (Map<String, Object>) normalizeProviderDates(data, 0);
    }

    /** Deepest provider nesting walked for #670 — far past any real parent/child shape. */
    private static final Integer MAX_PROVIDER_DEPTH = 32;

    /**
     * #670 — Gives a provider's Apex Date values the shape SOQL DATE fields already have.
     *
     * Apex treats a Date as a Datetime (Date instanceof Datetime is true), so the merge
     * formatter cast a provider Date to a Datetime at GMT midnight and printed it in the
     * running user's time zone: a day early for anyone west of UTC, with no error.
     * SOQL DATE fields never hit this because the DATE-field timezone fix above stores
     * them as "yyyy-MM-dd" strings, which every downstream path formats by calendar day.
     * This is the one place provider data enters, so normalizing here covers merge tags,
     * conditions, loops, titles and snapshots together.
     *
     * Walks nested maps (parent lookups) and lists (the 'records' child rows). Datetime
     * values are left alone (Datetime instanceof Date is false): they are meant to render
     * in local time. A typed collection such as List<Date> or Map<String, Date> cannot hold
     * a String, so it is replaced by an untyped copy instead of being changed in place.
     */
    @TestVisible
    private static Object normalizeProviderDates(Object node, Integer depth) {
        if (node == null || depth > MAX_PROVIDER_DEPTH) {
            return node;
        }
        if (node instanceof Date) {
            Date d = (Date) node;
            return Datetime.newInstanceGmt(d.year(), d.month(), d.day()).formatGmt('yyyy-MM-dd');
        }
        if (node instanceof Map<String, Object>) {
            Map<String, Object> source = (Map<String, Object>) node;
            Map<String, Object> changed = new Map<String, Object>();
            for (String key : source.keySet()) {
                Object value = source.get(key);
                Object normalized = normalizeProviderDates(value, depth + 1);
                if (normalized !== value) {
                    changed.put(key, normalized);
                }
            }
            if (changed.isEmpty()) {
                return node;
            }
            try {
                for (String key : changed.keySet()) {
                    source.put(key, changed.get(key));
                }
                return source;
            } catch (TypeException typedMap) {
                Map<String, Object> copy = new Map<String, Object>();
                for (String key : source.keySet()) {
                    copy.put(key, changed.containsKey(key) ? changed.get(key) : source.get(key));
                }
                return copy;
            }
        }
        if (node instanceof List<Object>) {
            List<Object> source = (List<Object>) node;
            Map<Integer, Object> changed = new Map<Integer, Object>();
            for (Integer i = 0; i < source.size(); i++) {
                Object value = source[i];
                Object normalized = normalizeProviderDates(value, depth + 1);
                if (normalized !== value) {
                    changed.put(i, normalized);
                }
            }
            if (changed.isEmpty()) {
                return node;
            }
            try {
                for (Integer i : changed.keySet()) {
                    source.set(i, changed.get(i));
                }
                return source;
            } catch (TypeException typedList) {
                List<Object> copy = new List<Object>();
                for (Integer i = 0; i < source.size(); i++) {
                    copy.add(changed.containsKey(i) ? changed.get(i) : source[i]);
                }
                return copy;
            }
        }
        return node;
    }

    /**
     * Counts child records per relationship for a given parent record.
     * Used by Giant Query to determine if async processing is needed.
     * Parses V3 query config to find child nodes and runs COUNT() for each.
     * @param recordId The parent record ID to count children for
     * @param queryConfigJson The V3 query configuration JSON string
     * @return Map of relationship name to child record count
     */
    public static Map<String, Integer> scoutChildCounts(Id recordId, String queryConfigJson) {
        Map<String, Integer> counts = new Map<String, Integer>();

        if (recordId == null || String.isBlank(queryConfigJson)) {
            return counts;
        }

        String trimmed = queryConfigJson.trim();

        if (trimmed.startsWith('{')) {
            // V3 or V2 JSON config
            scoutFromJsonConfig(recordId, trimmed, counts);
        } else {
            // V1 flat string — parse subqueries like (SELECT ... FROM RelName)
            scoutFromFlatConfig(recordId, trimmed, counts);
        }

        return counts;
    }

    /**
     * Scout child counts from a V1 flat string config.
     * Parses subquery patterns: (SELECT fields FROM RelationshipName)
     * Uses the parent record's SObjectType to resolve relationship → child object.
     */
    private static void scoutFromFlatConfig(Id recordId, String config, Map<String, Integer> counts) {
        // Find all subquery patterns: (SELECT ... FROM RelationshipName)
        Pattern subqueryPattern = Pattern.compile('(?i)\\(\\s*SELECT\\s+.+?\\s+FROM\\s+(\\w+)[^)]*\\)');
        Matcher m = subqueryPattern.matcher(config);

        // Get the parent object's child relationships to resolve rel name → child object + field
        String parentObjectType = String.valueOf(recordId.getSobjectType());
        Schema.DescribeSObjectResult parentDescribe = Schema.getGlobalDescribe().get(parentObjectType)?.getDescribe();
        if (parentDescribe == null) {
            return;
        }

        Map<String, Schema.ChildRelationship> relMap = new Map<String, Schema.ChildRelationship>();
        Map<String, Schema.ChildRelationship> objMap = new Map<String, Schema.ChildRelationship>();
        for (Schema.ChildRelationship cr : parentDescribe.getChildRelationships()) {
            if (cr.getRelationshipName() != null) {
                relMap.put(cr.getRelationshipName().toLowerCase(), cr);
                objMap.put(String.valueOf(cr.getChildSObject()).toLowerCase(), cr);
            }
        }

        while (m.find()) {
            String relName = m.group(1);
            Schema.ChildRelationship cr = relMap.get(relName.toLowerCase());
            // Fallback: user may have typed the object name instead of relationship name
            if (cr == null) {
                cr = objMap.get(relName.toLowerCase());
            }
            if (cr == null) {
                continue;
            }

            String childObject = String.valueOf(cr.getChildSObject());
            String lookupField = String.valueOf(cr.getField());

            try {
                String countQuery =
                    'SELECT COUNT() FROM ' +
                    String.escapeSingleQuotes(childObject) +
                    ' WHERE ' +
                    String.escapeSingleQuotes(lookupField) +
                    ' = :recordId';
                Integer cnt = Database.countQuery(countQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — childObject + lookupField escapeSingleQuotes'd; USER_MODE enforced
                counts.put(relName, cnt);
            } catch (Exception e) {
                String noop = e.getMessage(); // NOPMD UnusedLocalVariable — skip relationships that fail
            }
        }
    }

    /**
     * Scout child counts from a V3 (or V2) JSON config.
     * Parses nodes array to find child relationships and counts them.
     */
    private static void scoutFromJsonConfig(Id recordId, String configJson, Map<String, Integer> counts) {
        Map<String, Object> config = (Map<String, Object>) JSON.deserializeUntyped(configJson);

        // V2 format — has junctions and children arrays
        if (config.containsKey('children')) {
            List<Object> children = (List<Object>) config.get('children');
            if (children != null) {
                Map<String, Schema.SObjectType> gd = Schema.getGlobalDescribe();
                for (Object childObj : children) {
                    Map<String, Object> child = (Map<String, Object>) childObj;
                    String rel = (String) child.get('rel');
                    // V2 doesn't have object/lookupField directly — resolve from parent
                    // For now, use the same flat config approach for V2
                    if (String.isNotBlank(rel)) {
                        String parentObjectType = String.valueOf(recordId.getSobjectType());
                        Schema.DescribeSObjectResult parentDescribe = gd.get(parentObjectType)?.getDescribe();
                        if (parentDescribe != null) {
                            for (Schema.ChildRelationship cr : parentDescribe.getChildRelationships()) {
                                if (
                                    cr.getRelationshipName() != null && cr.getRelationshipName().equalsIgnoreCase(rel)
                                ) {
                                    try {
                                        String childObjName = String.valueOf(cr.getChildSObject());
                                        String lookupFld = String.valueOf(cr.getField());
                                        String countQ =
                                            'SELECT COUNT() FROM ' +
                                            String.escapeSingleQuotes(childObjName) +
                                            ' WHERE ' +
                                            String.escapeSingleQuotes(lookupFld) +
                                            ' = :recordId';
                                        counts.put(rel, Database.countQuery(countQ, AccessLevel.USER_MODE));
                                    } catch (Exception e) {
                                        String noop = e.getMessage(); // NOPMD UnusedLocalVariable
                                    }
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }

        // V3 format — has nodes array
        List<Object> nodesJson = (List<Object>) config.get('nodes');
        if (nodesJson == null || nodesJson.isEmpty()) {
            return;
        }

        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        Map<String, Map<String, Object>> nodesById = new Map<String, Map<String, Object>>();
        for (Object nodeObj : nodesJson) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            nodesById.put(String.valueOf(n.get('id')), n);
        }
        Set<String> directKeys = directChildKeys(nodesJson);
        for (Object nodeObj : nodesJson) {
            Map<String, Object> n = (Map<String, Object>) nodeObj;
            String parentNodeId = (String) n.get('parentNode');

            if (parentNodeId == null) {
                continue;
            }

            // #730: a nested list (Cases under Contacts) has a lookup that points at its
            // parent list's records, so "lookup = recordId" always counted 0 and a large
            // nested list never tripped the size check. Count it through its parent with a
            // semi-join instead. Only one level down: SOQL cannot nest a semi-join inside
            // another, so deeper lists stay uncounted, as they were.
            String parentRecordsQuery = null;
            if (isNestedNode(n, nodesJson)) {
                parentRecordsQuery = parentRecordsSubquery(nodesById.get(parentNodeId), nodesJson, globalDescribe);
                if (parentRecordsQuery == null || directKeys.contains(nodeKey(n))) {
                    continue;
                }
            }

            String childObject = (String) n.get('object');
            String lookupField = (String) n.get('lookupField');
            String relationshipName = (String) n.get('relationshipName');
            String alias = (String) n.get('alias');
            String whereClause = (String) n.get('where');
            // Counts must be keyed by the data-map key (alias when present) so
            // filtered subsets of the same relationship show up as separate rows
            // and the threshold check / giant routing can address each one.
            String countsKey = String.isNotBlank(alias) ? alias : relationshipName;

            if (String.isBlank(childObject) || String.isBlank(lookupField) || String.isBlank(relationshipName)) {
                continue;
            }

            // A parentKeyField node joins through a lookup on its parent, not this record's
            // Id, so a count against recordId means nothing, and the giant-query path cannot
            // follow that join. A single node merges one record, however many match. Leaving
            // either uncounted keeps it on the standard path.
            if (!supportsGiantQueryCollection(n)) {
                continue;
            }

            // Allowlist validation: object must be in Schema.getGlobalDescribe()
            Schema.SObjectType childType = globalDescribe.get(childObject);
            if (childType == null) {
                continue;
            }

            // Allowlist validation: lookupField must be a real field on the child object.
            // Without this, a malicious V3 config could smuggle SOQL fragments like
            // 'Id != null OR Name' into the WHERE position via lookupField (escapeSingleQuotes
            // alone does not block keyword injection in unquoted SOQL identifiers). Mirrors
            // the validation getRecordDataV3 / getRecordDataV3Bulk perform on lookupField at
            // parse time (lines 597-603, 731-737).
            Map<String, Schema.SObjectField> childFieldMap = childType.getDescribe().fields.getMap();
            String validatedLookupField = validateField(lookupField, childFieldMap);
            if (validatedLookupField == null) {
                // Unknown field — skip this node rather than concatenating untrusted input.
                // A nested list is left out entirely rather than reported as an empty one.
                if (parentRecordsQuery == null) {
                    counts.put(countsKey, 0);
                }
                continue;
            }

            try {
                // CxSAST: SOQL injection mitigated by Schema allowlist validation on object,
                // lookupField + sanitizeClause keyword blocklist on WHERE + USER_MODE
                String countQuery =
                    'SELECT COUNT() FROM ' +
                    String.escapeSingleQuotes(childObject) +
                    ' WHERE ' +
                    validatedLookupField +
                    (parentRecordsQuery == null ? ' = :recordId' : ' IN (' + parentRecordsQuery + ')');
                if (String.isNotBlank(whereClause)) {
                    countQuery += ' AND ' + sanitizeClause(whereClause, 'WHERE');
                }
                Integer cnt = Database.countQuery(countQuery, AccessLevel.USER_MODE); // NOPMD ApexSOQLInjection — childObject + lookupField (and the parent subquery's object + lookupField) allowlist-validated; whereClauses sanitized; USER_MODE enforced
                counts.put(countsKey, cnt);
            } catch (Exception e) {
                // Intentionally swallowed — skip relationships that fail to count. A nested
                // list is left out rather than reported as empty (a semi-join can fail where
                // a plain count would not, e.g. a list of the same object as its parent).
                if (parentRecordsQuery == null) {
                    counts.put(countsKey, 0);
                }
            }
        }
    }

    /**
     * #730: the semi-join subquery that selects a nested list's parent records for the
     * scout, "SELECT Id FROM <parent object> WHERE <parent lookup> = :recordId [AND
     * <parent where>]". Binds :recordId, so it only runs inside scoutFromJsonConfig.
     *
     * Null when the parent cannot be expressed that way, which leaves the nested list
     * uncounted: a parent that is itself nested (SOQL cannot nest semi-joins), one joined
     * through parentKeyField or merged as a single record, and one with a row limit, since
     * a semi-join cannot carry LIMIT and counting every parent would overstate the list.
     */
    private static String parentRecordsSubquery(
        Map<String, Object> parent,
        List<Object> nodes,
        Map<String, Schema.SObjectType> globalDescribe
    ) {
        if (parent == null || parent.get('parentNode') == null || isNestedNode(parent, nodes)) {
            return null;
        }
        if (!supportsGiantQueryCollection(parent)) {
            return null;
        }
        Object parentLimit = parent.get('limit');
        if (parentLimit != null && String.isNotBlank(String.valueOf(parentLimit))) {
            return null;
        }
        String parentObject = (String) parent.get('object');
        Schema.SObjectType parentType = String.isBlank(parentObject) ? null : globalDescribe.get(parentObject);
        if (parentType == null) {
            return null;
        }
        String parentLookup = validateField(
            (String) parent.get('lookupField'),
            parentType.getDescribe().fields.getMap()
        );
        if (parentLookup == null) {
            return null;
        }
        String query =
            'SELECT Id FROM ' +
            String.escapeSingleQuotes(parentObject) +
            ' WHERE ' +
            parentLookup +
            ' = :recordId';
        String parentWhere = (String) parent.get('where');
        if (String.isNotBlank(parentWhere)) {
            try {
                query += ' AND ' + sanitizeClause(parentWhere, 'WHERE');
            } catch (Exception e) {
                return null;
            }
        }
        return query;
    }
}
