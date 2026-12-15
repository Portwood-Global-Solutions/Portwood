/**
 * #705 — Post-generation field updates.
 *
 * A template can carry a list of field updates (DocGen_Template__c
 * .Post_Generation_Updates__c, JSON) that run on the SOURCE record only after
 * that record's document was generated AND saved to it:
 *
 *   [{"field":"Status__c","value":"Generated"},
 *    {"field":"Last_Generated_Date__c","value":"{!TODAY}"},
 *    {"field":"Latest_Document_Id__c","value":"{!DOCUMENT_ID}"}]
 *
 * The rule the whole feature exists for: a record whose generation FAILED is
 * never updated. Callers therefore hand this class only the records whose file
 * was saved, and they call it once per transaction / bulk chunk — never once
 * per record (one SOQL + one DML per call, whatever the record count).
 *
 * Security: the update changes customer data, so it runs with the running
 * user's permissions — the current-value read is USER_MODE and the DML is
 * Database.update(list, false, AccessLevel.USER_MODE). The admin-guard
 * SYSTEM_MODE pattern used for Portwood's own objects does not apply here.
 * Only the template config itself (package data) is read in SYSTEM_MODE.
 *
 * Failure model: apply() never throws. A failed update is returned as a
 * per-record message so the caller can report "document saved, field update
 * failed" separately — it never turns a saved document into a failed one.
 *
 * Re-trigger guard: fields whose value would not change are left out of the
 * DML, and a record with nothing to change is not updated at all, so a
 * record-triggered Flow that generates a document does not fire again just
 * because the same values were written back.
 */
public with sharing class DocGenPostGenerationUpdates {
    public static final String TOKEN_TODAY = '{!TODAY}';
    public static final String TOKEN_NOW = '{!NOW}';
    public static final String TOKEN_USER_ID = '{!USER_ID}';
    public static final String TOKEN_DOCUMENT_ID = '{!DOCUMENT_ID}';
    public static final String TOKEN_VERSION_ID = '{!VERSION_ID}';
    public static final String TOKEN_TEMPLATE_NAME = '{!TEMPLATE_NAME}';

    private static final List<String> TOKENS = new List<String>{
        TOKEN_TODAY,
        TOKEN_NOW,
        TOKEN_USER_ID,
        TOKEN_DOCUMENT_ID,
        TOKEN_VERSION_ID,
        TOKEN_TEMPLATE_NAME
    };

    /** Upper bound on configured updates — keeps the config readable and the DML small. */
    @TestVisible
    private static final Integer MAX_RULES = 25;

    /** Prefix every caller uses, so a failed update reads the same everywhere. */
    public static final String FAILURE_PREFIX = 'Document saved, field update failed: ';

    private static final Pattern TOKEN_PATTERN = Pattern.compile('\\{![A-Za-z_]+\\}');

    /** One configured update: set `field` to `value` (a literal, a token, or text with tokens). */
    public class Rule {
        public String field;
        public String value;
    }

    /** What a caller knows about the file it just saved for a record. */
    public class SavedFile {
        public Id contentDocumentId;
        public Id contentVersionId;

        public SavedFile(Id contentDocumentId, Id contentVersionId) {
            this.contentDocumentId = contentDocumentId;
            this.contentVersionId = contentVersionId;
        }
    }

    /** Per-record values the tokens resolve to. */
    private class TokenContext {
        Id contentDocumentId;
        Id contentVersionId;
        String templateName;
        Date today;
        Datetime now;
    }

    /** A rule resolved against the target object's schema. */
    private class ResolvedRule {
        Schema.SObjectField field;
        Schema.DescribeFieldResult describe;
        String rawValue;
    }

    // ──────────────────────────────────────────────────────────────────────
    // Configuration: parse + save-time validation
    // ──────────────────────────────────────────────────────────────────────

    /**
     * Parses the stored JSON. Blank means "no updates" (empty list). Throws a
     * DocGenException with a readable message for anything else malformed.
     */
    public static List<Rule> parse(String config) {
        List<Rule> rules = new List<Rule>();
        if (String.isBlank(config)) {
            return rules;
        }
        Object parsed;
        try {
            parsed = JSON.deserializeUntyped(config.trim());
        } catch (Exception e) {
            throw new DocGenException('Post-generation updates are not valid JSON: ' + e.getMessage());
        }
        if (!(parsed instanceof List<Object>)) {
            throw new DocGenException(
                'Post-generation updates must be a JSON list, for example [{"field":"Status__c","value":"Generated"}].'
            );
        }
        Integer position = 0;
        for (Object item : (List<Object>) parsed) {
            position++;
            if (!(item instanceof Map<String, Object>)) {
                throw new DocGenException('Post-generation update #' + position + ' must be an object with a "field".');
            }
            Map<String, Object> entry = (Map<String, Object>) item;
            Object fieldValue = entry.get('field');
            String fieldName = fieldValue == null ? null : String.valueOf(fieldValue).trim();
            if (String.isBlank(fieldName)) {
                throw new DocGenException('Post-generation update #' + position + ' has no field.');
            }
            Rule r = new Rule();
            r.field = fieldName;
            Object rawValue = entry.get('value');
            r.value = rawValue == null ? '' : String.valueOf(rawValue);
            rules.add(r);
        }
        if (rules.size() > MAX_RULES) {
            throw new DocGenException(
                'A template can have at most ' + MAX_RULES + ' post-generation updates (found ' + rules.size() + ').'
            );
        }
        return rules;
    }

    /**
     * Save-time check: every field must exist on the template's base object, be
     * updateable by the user saving the template, appear once, and accept the
     * configured value. Returns the normalised JSON to store (canonical field
     * API names, blank → null). Throws a DocGenException listing every problem.
     */
    public static String validateConfig(String baseObjectApiName, String config) {
        List<Rule> rules = parse(config);
        if (rules.isEmpty()) {
            return null;
        }
        if (String.isBlank(baseObjectApiName)) {
            throw new DocGenException('Choose the template\'s base object before adding post-generation updates.');
        }
        Schema.SObjectType targetType = Schema.getGlobalDescribe().get(baseObjectApiName.trim());
        if (targetType == null) {
            throw new DocGenException('Base object ' + baseObjectApiName + ' was not found.');
        }

        List<String> problems = new List<String>();
        List<ResolvedRule> resolved = resolveRules(targetType, rules, problems);

        TokenContext sample = new TokenContext();
        sample.today = Date.today();
        sample.now = Datetime.now();
        sample.templateName = 'Template';
        sample.contentDocumentId = null;
        sample.contentVersionId = null;
        for (ResolvedRule rr : resolved) {
            String problem = checkValue(rr, sample);
            if (problem != null) {
                problems.add(problem);
            }
        }
        if (!problems.isEmpty()) {
            throw new DocGenException('Post-generation updates: ' + String.join(problems, ' '));
        }

        List<Map<String, Object>> normalised = new List<Map<String, Object>>();
        for (ResolvedRule rr : resolved) {
            normalised.add(new Map<String, Object>{ 'field' => rr.describe.getName(), 'value' => rr.rawValue });
        }
        return JSON.serialize(normalised);
    }

    /**
     * The base object's fields an admin can pick in the template editor:
     * updateable, of a supported type, sorted by label.
     */
    public static List<Map<String, String>> fieldOptions(String baseObjectApiName) {
        List<Map<String, String>> options = new List<Map<String, String>>();
        if (String.isBlank(baseObjectApiName)) {
            return options;
        }
        Schema.SObjectType targetType = Schema.getGlobalDescribe().get(baseObjectApiName.trim());
        if (targetType == null) {
            return options;
        }
        Map<String, Map<String, String>> byLabel = new Map<String, Map<String, String>>();
        for (Schema.SObjectField f : targetType.getDescribe().fields.getMap().values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            if (!d.isUpdateable() || unsupportedType(d.getType())) {
                continue;
            }
            byLabel.put(
                d.getLabel().toLowerCase() + '|' + d.getName(),
                new Map<String, String>{
                    'value' => d.getName(),
                    'label' => d.getLabel() +
                    ' (' +
                    d.getName() +
                    ')',
                    'type' => String.valueOf(d.getType())
                }
            );
        }
        List<String> keys = new List<String>(byLabel.keySet());
        keys.sort();
        for (String k : keys) {
            options.add(byLabel.get(k));
        }
        return options;
    }

    /** True when the template has at least one post-generation update configured. */
    public static Boolean isConfigured(Id templateId) {
        DocGen_Template__c t = loadTemplate(templateId);
        return t != null && String.isNotBlank(t.Post_Generation_Updates__c);
    }

    // ──────────────────────────────────────────────────────────────────────
    // Runtime
    // ──────────────────────────────────────────────────────────────────────

    /**
     * Single-record convenience over apply(). Returns null on success (or when
     * the template has no updates) and the failure message otherwise.
     */
    public static String applyOne(Id templateId, Id recordId, Id contentDocumentId, Id contentVersionId) {
        if (templateId == null || recordId == null) {
            return null;
        }
        Map<Id, String> failures = apply(
            templateId,
            new Map<Id, SavedFile>{ recordId => new SavedFile(contentDocumentId, contentVersionId) }
        );
        return failures.get(recordId);
    }

    /**
     * Runs the template's updates on every record in `savedByRecord` — callers
     * pass ONLY records whose document was saved. One USER_MODE read + one
     * USER_MODE partial-success update per object type. Never throws; returns
     * recordId → failure message for records that were not updated.
     */
    public static Map<Id, String> apply(Id templateId, Map<Id, SavedFile> savedByRecord) {
        Map<Id, String> failures = new Map<Id, String>();
        if (templateId == null || savedByRecord == null || savedByRecord.isEmpty()) {
            return failures;
        }
        try {
            DocGen_Template__c template = loadTemplate(templateId);
            if (template == null || String.isBlank(template.Post_Generation_Updates__c)) {
                return failures;
            }
            List<Rule> rules = parse(template.Post_Generation_Updates__c);
            if (rules.isEmpty()) {
                return failures;
            }

            // Normally one type (the template's base object); grouped anyway so a
            // caller passing a mixed set never sends one object's fields to another.
            Map<Schema.SObjectType, List<Id>> idsByType = new Map<Schema.SObjectType, List<Id>>();
            for (Id recordId : savedByRecord.keySet()) {
                if (recordId == null) {
                    continue;
                }
                Schema.SObjectType t = recordId.getSObjectType();
                if (!idsByType.containsKey(t)) {
                    idsByType.put(t, new List<Id>());
                }
                idsByType.get(t).add(recordId);
            }
            for (Schema.SObjectType t : idsByType.keySet()) {
                failures.putAll(applyToType(template, rules, t, idsByType.get(t), savedByRecord));
            }
        } catch (Exception e) {
            // Never let the update sink a saved document — every record reports it.
            for (Id recordId : savedByRecord.keySet()) {
                if (!failures.containsKey(recordId)) {
                    failures.put(recordId, e.getMessage());
                }
            }
        }
        return failures;
    }

    /**
     * Writes each failure to DocGen_Error_Log__c (buffered, one insert). For
     * callers that have no job record of their own to report on.
     */
    public static void logFailures(String context, Id templateId, Map<Id, String> failures) {
        if (failures == null || failures.isEmpty()) {
            return;
        }
        for (Id recordId : failures.keySet()) {
            DocGenErrorLogger.warn(
                context,
                'Post-generation field update',
                FAILURE_PREFIX + failures.get(recordId),
                templateId,
                String.valueOf(recordId)
            );
        }
        DocGenErrorLogger.flush();
    }

    private static Map<Id, String> applyToType(
        DocGen_Template__c template,
        List<Rule> rules,
        Schema.SObjectType targetType,
        List<Id> recordIds,
        Map<Id, SavedFile> savedByRecord
    ) {
        Map<Id, String> failures = new Map<Id, String>();

        // A field removed or locked down since the template was saved: update
        // nothing rather than half the configured set, and say why.
        List<String> problems = new List<String>();
        List<ResolvedRule> resolved = resolveRules(targetType, rules, problems);
        if (!problems.isEmpty()) {
            String message = String.join(problems, ' ');
            for (Id recordId : recordIds) {
                failures.put(recordId, message);
            }
            return failures;
        }

        // Current values, read with the user's own access. A record the user
        // cannot see is reported, not silently skipped.
        Set<String> selectFields = new Set<String>{ 'Id' };
        for (ResolvedRule rr : resolved) {
            selectFields.add(rr.describe.getName());
        }
        String soql =
            'SELECT ' +
            String.join(new List<String>(selectFields), ', ') +
            ' FROM ' +
            targetType.getDescribe().getName() +
            ' WHERE Id IN :recordIds';
        Map<Id, SObject> current = new Map<Id, SObject>(
            Database.queryWithBinds(soql, new Map<String, Object>{ 'recordIds' => recordIds }, AccessLevel.USER_MODE)
        );

        TokenContext ctx = new TokenContext();
        ctx.templateName = template.Name;
        ctx.today = Date.today();
        ctx.now = Datetime.now();

        List<SObject> toUpdate = new List<SObject>();
        for (Id recordId : recordIds) {
            SObject existing = current.get(recordId);
            if (existing == null) {
                failures.put(recordId, 'the record was not found or you do not have access to it.');
                continue;
            }
            SavedFile file = savedByRecord.get(recordId);
            ctx.contentDocumentId = file == null ? null : file.contentDocumentId;
            ctx.contentVersionId = file == null ? null : file.contentVersionId;

            SObject change = targetType.newSObject(recordId);
            Boolean changed = false;
            String problem = null;
            for (ResolvedRule rr : resolved) {
                Object newValue;
                try {
                    newValue = coerce(rr, ctx);
                } catch (Exception e) {
                    problem = rr.describe.getName() + ': ' + e.getMessage();
                    break;
                }
                if (!sameValue(existing.get(rr.field), newValue)) {
                    change.put(rr.field, newValue);
                    changed = true;
                }
            }
            if (problem != null) {
                failures.put(recordId, problem);
            } else if (changed) {
                toUpdate.add(change);
            }
        }

        if (!toUpdate.isEmpty()) {
            List<Database.SaveResult> results = Database.update(toUpdate, false, AccessLevel.USER_MODE);
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    List<String> msgs = new List<String>();
                    for (Database.Error err : results[i].getErrors()) {
                        msgs.add(err.getMessage());
                    }
                    failures.put(toUpdate[i].Id, String.join(msgs, '; '));
                }
            }
        }
        return failures;
    }

    // ──────────────────────────────────────────────────────────────────────
    // Helpers
    // ──────────────────────────────────────────────────────────────────────

    private static DocGen_Template__c loadTemplate(Id templateId) {
        if (templateId == null) {
            return null;
        }
        // Package configuration, not customer data: read like every other
        // template read (advisory FLS for an upgrade-added field + SYSTEM_MODE).
        DocGenFlsGuard.advisoryAssertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Name', 'Post_Generation_Updates__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation */
        List<DocGen_Template__c> rows = [
            SELECT Name, Post_Generation_Updates__c
            FROM DocGen_Template__c
            WHERE Id = :templateId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return rows.isEmpty() ? null : rows[0];
    }

    private static List<ResolvedRule> resolveRules(
        Schema.SObjectType targetType,
        List<Rule> rules,
        List<String> problems
    ) {
        Map<String, Schema.SObjectField> fieldMap = targetType.getDescribe().fields.getMap();
        String objectName = targetType.getDescribe().getName();
        Set<String> seen = new Set<String>();
        List<ResolvedRule> resolved = new List<ResolvedRule>();
        for (Rule r : rules) {
            Schema.SObjectField f = fieldMap.get(r.field.toLowerCase());
            if (f == null) {
                problems.add('Field ' + r.field + ' does not exist on ' + objectName + '.');
                continue;
            }
            Schema.DescribeFieldResult d = f.getDescribe();
            if (!seen.add(d.getName().toLowerCase())) {
                problems.add('Field ' + d.getName() + ' is listed more than once.');
                continue;
            }
            if (unsupportedType(d.getType())) {
                problems.add(
                    'Field ' + d.getName() + ' (' + d.getType() + ') cannot be set by a post-generation update.'
                );
                continue;
            }
            if (!d.isUpdateable()) {
                problems.add('Field ' + d.getName() + ' is not editable.');
                continue;
            }
            ResolvedRule rr = new ResolvedRule();
            rr.field = f;
            rr.describe = d;
            rr.rawValue = r.value == null ? '' : r.value;
            resolved.add(rr);
        }
        return resolved;
    }

    /** Save-time dry run of coerce(), plus checks that only make sense at config time. */
    private static String checkValue(ResolvedRule rr, TokenContext sample) {
        String name = rr.describe.getName();
        String raw = rr.rawValue.trim();

        Matcher m = TOKEN_PATTERN.matcher(raw);
        while (m.find()) {
            if (!TOKENS.contains(m.group().toUpperCase())) {
                return 'Field ' +
                    name +
                    ': unknown token ' +
                    m.group() +
                    '. Use one of ' +
                    String.join(TOKENS, ', ') +
                    '.';
            }
        }

        Schema.DisplayType dt = rr.describe.getType();
        String upper = raw.toUpperCase();
        if ((upper.contains(TOKEN_DOCUMENT_ID) || upper.contains(TOKEN_VERSION_ID)) && isText(dt)) {
            if (rr.describe.getLength() < 18) {
                return 'Field ' + name + ' is too short to hold an 18-character file ID.';
            }
        }
        if (dt == Schema.DisplayType.REFERENCE && upper == TOKEN_USER_ID) {
            Boolean pointsToUser = false;
            for (Schema.SObjectType refType : rr.describe.getReferenceTo()) {
                pointsToUser = pointsToUser || refType == User.SObjectType;
            }
            if (!pointsToUser) {
                return 'Field ' + name + ' does not look up to User, so it cannot take ' + TOKEN_USER_ID + '.';
            }
        }

        try {
            Object value = coerce(rr, sample);
            if (dt == Schema.DisplayType.PICKLIST && value != null && rr.describe.isRestrictedPicklist()) {
                Set<String> allowed = new Set<String>();
                for (Schema.PicklistEntry pe : rr.describe.getPicklistValues()) {
                    if (pe.isActive()) {
                        allowed.add(pe.getValue());
                    }
                }
                if (!allowed.contains((String) value)) {
                    return 'Field ' + name + ': "' + value + '" is not one of its picklist values.';
                }
            }
            if (isText(dt) && value != null && TOKEN_PATTERN.matcher(raw).find() == false) {
                if (((String) value).length() > rr.describe.getLength()) {
                    return 'Field ' + name + ' holds at most ' + rr.describe.getLength() + ' characters.';
                }
            }
        } catch (Exception e) {
            return 'Field ' + name + ': ' + e.getMessage();
        }
        return null;
    }

    /**
     * Turns a configured value into the typed value for the field. A value that
     * is exactly one token keeps the token's type (Date, Datetime, Id); tokens
     * inside other text are substituted as text, which only text fields accept.
     * Blank clears the field (checkboxes become false).
     */
    @TestVisible
    private static Object coerce(ResolvedRule rr, TokenContext ctx) {
        Schema.DisplayType dt = rr.describe.getType();
        String raw = rr.rawValue == null ? '' : rr.rawValue.trim();
        String upper = raw.toUpperCase();

        if (TOKENS.contains(upper)) {
            return tokenValue(upper, dt, ctx);
        }
        if (TOKEN_PATTERN.matcher(raw).find()) {
            if (!isText(dt)) {
                throw new DocGenException('tokens inside other text only work on text fields.');
            }
            return substituteTokens(raw, ctx);
        }
        if (String.isBlank(raw)) {
            return dt == Schema.DisplayType.BOOLEAN ? (Object) false : null;
        }
        if (dt == Schema.DisplayType.BOOLEAN) {
            if (raw.equalsIgnoreCase('true')) {
                return true;
            }
            if (raw.equalsIgnoreCase('false')) {
                return false;
            }
            throw new DocGenException('use true or false for a checkbox, not "' + raw + '".');
        }
        try {
            if (
                dt == Schema.DisplayType.DOUBLE ||
                dt == Schema.DisplayType.CURRENCY ||
                dt == Schema.DisplayType.PERCENT
            ) {
                return Decimal.valueOf(raw);
            }
            if (dt == Schema.DisplayType.INTEGER) {
                return Integer.valueOf(raw);
            }
            if (dt == Schema.DisplayType.LONG) {
                return Long.valueOf(raw);
            }
        } catch (Exception e) {
            throw new DocGenException('"' + raw + '" is not a number.');
        }
        if (dt == Schema.DisplayType.DATE) {
            try {
                return Date.valueOf(raw);
            } catch (Exception e) {
                throw new DocGenException('"' + raw + '" is not a date; use YYYY-MM-DD or ' + TOKEN_TODAY + '.');
            }
        }
        if (dt == Schema.DisplayType.DATETIME) {
            try {
                return (Datetime) JSON.deserialize('"' + raw + '"', Datetime.class);
            } catch (Exception e) {
                throw new DocGenException(
                    '"' + raw + '" is not a date and time; use ISO format (2026-01-31T09:00:00Z) or ' + TOKEN_NOW + '.'
                );
            }
        }
        if (dt == Schema.DisplayType.REFERENCE) {
            Id refId;
            try {
                refId = Id.valueOf(raw);
            } catch (Exception e) {
                throw new DocGenException('"' + raw + '" is not a record ID.');
            }
            Boolean allowed = false;
            for (Schema.SObjectType refType : rr.describe.getReferenceTo()) {
                allowed = allowed || refType == refId.getSObjectType();
            }
            if (!allowed) {
                throw new DocGenException('"' + raw + '" is not an ID of a record this lookup can point to.');
            }
            return refId;
        }
        return raw;
    }

    private static Object tokenValue(String token, Schema.DisplayType dt, TokenContext ctx) {
        if (token == TOKEN_TODAY) {
            if (dt == Schema.DisplayType.DATE) {
                return ctx.today;
            }
            if (dt == Schema.DisplayType.DATETIME) {
                return Datetime.newInstance(ctx.today, Time.newInstance(0, 0, 0, 0));
            }
        } else if (token == TOKEN_NOW) {
            if (dt == Schema.DisplayType.DATETIME) {
                return ctx.now;
            }
            if (dt == Schema.DisplayType.DATE) {
                return ctx.now.date();
            }
        } else if (token == TOKEN_USER_ID && dt == Schema.DisplayType.REFERENCE) {
            return UserInfo.getUserId();
        }
        if (isText(dt)) {
            return tokenText(token, ctx);
        }
        throw new DocGenException(token + ' cannot be stored in a ' + String.valueOf(dt).toLowerCase() + ' field.');
    }

    private static String substituteTokens(String raw, TokenContext ctx) {
        Matcher m = TOKEN_PATTERN.matcher(raw);
        String result = '';
        Integer last = 0;
        while (m.find()) {
            String token = m.group().toUpperCase();
            if (!TOKENS.contains(token)) {
                throw new DocGenException('unknown token ' + m.group() + '.');
            }
            result += raw.substring(last, m.start()) + tokenText(token, ctx);
            last = m.end();
        }
        return result + raw.substring(last);
    }

    private static String tokenText(String token, TokenContext ctx) {
        if (token == TOKEN_TODAY) {
            return String.valueOf(ctx.today);
        }
        if (token == TOKEN_NOW) {
            return ctx.now.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'');
        }
        if (token == TOKEN_USER_ID) {
            return UserInfo.getUserId();
        }
        if (token == TOKEN_DOCUMENT_ID) {
            return ctx.contentDocumentId == null ? '' : String.valueOf(ctx.contentDocumentId);
        }
        if (token == TOKEN_VERSION_ID) {
            return ctx.contentVersionId == null ? '' : String.valueOf(ctx.contentVersionId);
        }
        return ctx.templateName == null ? '' : ctx.templateName;
    }

    private static Boolean isText(Schema.DisplayType dt) {
        return dt == Schema.DisplayType.STRING ||
            dt == Schema.DisplayType.TEXTAREA ||
            dt == Schema.DisplayType.PICKLIST ||
            dt == Schema.DisplayType.MULTIPICKLIST ||
            dt == Schema.DisplayType.COMBOBOX ||
            dt == Schema.DisplayType.EMAIL ||
            dt == Schema.DisplayType.PHONE ||
            dt == Schema.DisplayType.URL ||
            dt == Schema.DisplayType.ENCRYPTEDSTRING;
    }

    private static Boolean unsupportedType(Schema.DisplayType dt) {
        return dt == Schema.DisplayType.BASE64 ||
            dt == Schema.DisplayType.ADDRESS ||
            dt == Schema.DisplayType.LOCATION ||
            dt == Schema.DisplayType.TIME ||
            dt == Schema.DisplayType.ID ||
            dt == Schema.DisplayType.ANYTYPE ||
            dt == Schema.DisplayType.DATACATEGORYGROUPREFERENCE;
    }

    /** Field-value equality for the "skip unchanged" guard. Ids compare by 15-char form. */
    private static Boolean sameValue(Object a, Object b) {
        if (a == null || b == null) {
            return a == b;
        }
        if (a instanceof Id || b instanceof Id) {
            return String.valueOf(a).left(15) == String.valueOf(b).left(15);
        }
        if (a instanceof Decimal && b instanceof Decimal) {
            return ((Decimal) a) == ((Decimal) b);
        }
        if (a instanceof String && b instanceof String) {
            // Apex String == ignores case; a case-only change is still a change.
            return ((String) a).equals((String) b);
        }
        return a == b;
    }
}
