/**
 * DocGenSendEmailComposer
 * -----------------------
 * #605 — the prefilled subject and body for the Send Email record action.
 *
 * Source order, decided separately for the subject and the body:
 *   1. the Portwood template being sent (Send_Email_Subject__c / Send_Email_Body__c)
 *   2. the organization default (DocGen_Settings__c.Send_Email_Default_Subject__c / _Body__c)
 *   3. blank — the compose step then behaves exactly as it did before #605
 * With DocGen_Settings__c.Send_Email_Default_Override__c checked, 1 and 2 swap: a non-blank
 * org default wins over the template, and a blank one still falls back to the template.
 *
 * Merge tags use the same syntax as document titles ({Name}, {Account.Name},
 * {CloseDate:MM/dd/yyyy}, {Amount:currency}, {StageName:label}, {Today}, {Now},
 * {RunningUser.Name}, {$Label.X}); formatting is delegated to
 * DocGenService.generateDocTitle so a tag renders identically in a file name and an email.
 *
 * Three rules differ from document titles, because this text is shown to the sending user
 * and leaves the org:
 *   - The record is read WITH USER_MODE. A field the sender cannot read renders blank, never
 *     its value (the title loader reads in system mode for the guest signing finalize).
 *   - Record values merged into the body are HTML-escaped. The subject is plain text.
 *   - A tag that is not a field on the record's object is left exactly as written, so an
 *     author's typo stays visible in the compose step and CSS braces in a body survive.
 */
public with sharing class DocGenSendEmailComposer {
    public static final String SOURCE_TEMPLATE = 'template';
    public static final String SOURCE_ORG_DEFAULT = 'orgDefault';
    public static final String SOURCE_NONE = 'none';

    /** Distinct field tags merged per email. The per-field retry in queryRow issues one query per
     *  tag, so this also bounds the worst case well under the 100-query transaction limit. */
    @TestVisible
    private static final Integer MAX_FIELD_TAGS = 40;

    private static final Pattern TAG_PATTERN = Pattern.compile('\\{([^{}]+)\\}');
    private static final String FIELD_PATH_REGEX = '(?i)[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)*';
    private static final String PICKLIST_LABELS_KEY = '__docgenPicklistLabels';

    public class Draft {
        @AuraEnabled
        public String subject;
        @AuraEnabled
        public String body;
        @AuraEnabled
        public String subjectSource;
        @AuraEnabled
        public String bodySource;
    }

    private enum PathStatus {
        READABLE,
        HIDDEN,
        INVALID
    }

    /** Per-transaction cache: SObjectType -> lower-case relationship name -> lookup field. */
    private static Map<Schema.SObjectType, Map<String, Schema.SObjectField>> relationshipCache = new Map<Schema.SObjectType, Map<String, Schema.SObjectField>>();

    // ---------------------------------------------------------------------
    // Compose
    // ---------------------------------------------------------------------

    /**
     * The merged draft for sending templateId's document from recordId. The caller has already
     * checked that the user may send this template for this record (DocGenButtonController).
     */
    public static Draft compose(Id recordId, Id templateId) {
        String templateSubject;
        String templateBody;
        if (templateId != null) {
            DocGen_Template__c tpl = readTemplateEmail(templateId);
            if (tpl != null) {
                templateSubject = tpl.Send_Email_Subject__c;
                templateBody = tpl.Send_Email_Body__c;
            }
        }
        DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
        String orgSubject = settings == null ? null : settings.Send_Email_Default_Subject__c;
        String orgBody = settings == null ? null : settings.Send_Email_Default_Body__c;
        // Opt-in: the admin wants one standard wording for every template, so a non-blank
        // org default is tried BEFORE the template's own text instead of after it.
        Boolean orgFirst = settings != null && settings.Send_Email_Default_Override__c == true;

        Boolean hasTemplateSubject = String.isNotBlank(templateSubject);
        Boolean hasOrgSubject = String.isNotBlank(orgSubject);
        Draft d = new Draft();
        String subjectText;
        if (hasOrgSubject && (orgFirst || !hasTemplateSubject)) {
            subjectText = orgSubject;
            d.subjectSource = SOURCE_ORG_DEFAULT;
        } else if (hasTemplateSubject) {
            subjectText = templateSubject;
            d.subjectSource = SOURCE_TEMPLATE;
        } else {
            d.subjectSource = SOURCE_NONE;
        }

        Boolean hasTemplateBody = hasVisibleText(templateBody);
        Boolean hasOrgBody = String.isNotBlank(orgBody);
        String bodyHtml;
        if (hasOrgBody && (orgFirst || !hasTemplateBody)) {
            // The org default is plain text: escape it, then keep its line breaks.
            bodyHtml = orgBody.escapeHtml4().replace('\r\n', '\n').replace('\n', '<br>');
            d.bodySource = SOURCE_ORG_DEFAULT;
        } else if (hasTemplateBody) {
            // Rich text from the template editor: already HTML.
            bodyHtml = templateBody;
            d.bodySource = SOURCE_TEMPLATE;
        } else {
            d.bodySource = SOURCE_NONE;
        }

        // One record read for both fields.
        Map<String, Object> data = loadRecordData(
            recordId,
            (subjectText == null ? '' : subjectText) + ' ' + (bodyHtml == null ? '' : bodyHtml)
        );
        d.subject = subjectText == null ? '' : mergeWith(subjectText, data, false).replaceAll('[\\r\\n]+', ' ').trim();
        d.body = bodyHtml == null ? '' : mergeWith(bodyHtml, data, true);
        return d;
    }

    /**
     * Merges {Field} tags in text against recordId. escapeHtml = true for HTML bodies, so a
     * record value such as "A < B & C" cannot inject markup.
     */
    public static String mergeText(String text, Id recordId, Boolean escapeHtml) {
        if (String.isBlank(text)) {
            return text;
        }
        return mergeWith(text, loadRecordData(recordId, text), escapeHtml == true);
    }

    // ---------------------------------------------------------------------
    // Merge
    // ---------------------------------------------------------------------

    private class LoadedData {
        Map<String, Object> values = new Map<String, Object>();
        /** Lower-case paths that are real fields; tags for these render (blank when hidden or empty). */
        Set<String> knownPaths = new Set<String>();
    }

    private static Map<String, Object> loadRecordData(Id recordId, String text) {
        LoadedData loaded = load(recordId, text);
        Map<String, Object> out = loaded.values;
        out.put('__knownPaths', loaded.knownPaths);
        return out;
    }

    private static String mergeWith(String text, Map<String, Object> data, Boolean escapeHtml) {
        Set<String> knownPaths = (Set<String>) data.get('__knownPaths');
        if (knownPaths == null) {
            knownPaths = new Set<String>();
        }
        Matcher m = TAG_PATTERN.matcher(text);
        List<String> out = new List<String>();
        Integer last = 0;
        while (m.find()) {
            String key = m.group(1);
            String replacement = resolveTag(key, data, knownPaths);
            out.add(text.substring(last, m.start()));
            if (replacement == null) {
                // Not a tag we recognise — keep it exactly as the author wrote it.
                out.add(m.group(0));
            } else {
                out.add(escapeHtml ? replacement.escapeHtml4() : replacement);
            }
            last = m.end();
        }
        out.add(text.substring(last));
        return String.join(out, '');
    }

    /** The rendered value of one tag, or null when the tag should be left untouched. */
    private static String resolveTag(String key, Map<String, Object> data, Set<String> knownPaths) {
        String head = tagHead(key);
        if (head == null) {
            return null;
        }
        if (!key.contains(':')) {
            // A bare {Today} / {Now} in a document title renders as a GMT timestamp
            // ("2026-12-21 08:00:00"); in an email the reader wants their own date and time.
            String upper = head.toUpperCase();
            if (upper == 'TODAY') {
                return Date.today().format();
            }
            if (upper == 'NOW') {
                return DateTime.now().format();
            }
        }
        if (isBuiltIn(head)) {
            return nullToEmpty(DocGenService.generateDocTitle('{' + key + '}', data));
        }
        if (!knownPaths.contains(head.toLowerCase())) {
            return null;
        }
        return nullToEmpty(DocGenService.generateDocTitle('{' + key + '}', data));
    }

    /** The field path or built-in name of a tag: "{!Account.Name:label}" -> "Account.Name". */
    private static String tagHead(String key) {
        if (key == null) {
            return null;
        }
        String head = key.contains(':') ? key.substringBefore(':') : key;
        head = head.trim();
        if (head.startsWith('!')) {
            head = head.substring(1).trim();
        }
        return String.isBlank(head) ? null : head;
    }

    private static Boolean isBuiltIn(String head) {
        String upper = head.toUpperCase();
        return upper == 'TODAY' ||
            upper == 'NOW' ||
            (upper.startsWith('RUNNINGUSER.') && upper.length() > 12) ||
            (upper.startsWith('$LABEL.') && upper.length() > 7);
    }

    // ---------------------------------------------------------------------
    // Record read
    // ---------------------------------------------------------------------

    private static LoadedData load(Id recordId, String text) {
        LoadedData loaded = new LoadedData();
        if (recordId == null || String.isBlank(text)) {
            return loaded;
        }
        Schema.SObjectType rootType = recordId.getSObjectType();

        // Field-path tags, deduplicated case-insensitively.
        Map<String, String> pathsByLower = new Map<String, String>();
        Matcher m = TAG_PATTERN.matcher(text);
        while (m.find() && pathsByLower.size() < MAX_FIELD_TAGS) {
            String head = tagHead(m.group(1));
            if (head == null || isBuiltIn(head) || !Pattern.matches(FIELD_PATH_REGEX, head)) {
                continue;
            }
            if (!pathsByLower.containsKey(head.toLowerCase())) {
                pathsByLower.put(head.toLowerCase(), head);
            }
        }
        if (pathsByLower.isEmpty()) {
            return loaded;
        }

        List<String> readable = new List<String>();
        for (String lower : pathsByLower.keySet()) {
            String path = pathsByLower.get(lower);
            PathStatus status = checkPath(rootType, path);
            if (status == PathStatus.INVALID) {
                continue;
            }
            loaded.knownPaths.add(lower);
            if (status == PathStatus.READABLE) {
                readable.add(path);
            }
        }
        if (readable.isEmpty()) {
            return loaded;
        }

        SObject row = queryRow(rootType, recordId, readable);
        if (row == null) {
            // Nothing readable came back: every known tag renders blank rather than leaking
            // the raw tag text into a customer email.
            return loaded;
        }
        for (String path : readable) {
            putValue(loaded.values, rootType, row, path);
        }
        return loaded;
    }

    /**
     * Reads the record once; if that query fails (a field the describe allowed but SOQL
     * rejects, such as a field on a polymorphic lookup), retries per field and keeps what works.
     */
    private static SObject queryRow(Schema.SObjectType rootType, Id recordId, List<String> paths) {
        String objectName = rootType.getDescribe().getName();
        try {
            return queryFields(objectName, recordId, paths);
        } catch (Exception e) {
            System.debug(
                LoggingLevel.DEBUG,
                'Send Email merge: combined read failed, retrying per field: ' + e.getMessage()
            );
        }
        List<String> working = new List<String>();
        for (String path : paths) {
            try {
                queryFields(objectName, recordId, new List<String>{ path });
                working.add(path);
            } catch (Exception e) {
                System.debug(LoggingLevel.DEBUG, 'Send Email merge: skipped ' + path + ': ' + e.getMessage());
            }
        }
        if (working.isEmpty()) {
            return null;
        }
        try {
            return queryFields(objectName, recordId, working);
        } catch (Exception e) {
            return null;
        }
    }

    private static SObject queryFields(String objectName, Id recordId, List<String> paths) {
        // Every path was matched against FIELD_PATH_REGEX and resolved through the schema
        // describe, so nothing user-typed reaches the query unchecked. USER_MODE enforces the
        // sender's object, field and sharing access.
        String soql =
            'SELECT Id, ' +
            String.join(paths, ', ') +
            ' FROM ' +
            objectName +
            ' WHERE Id = :recordId LIMIT 1';
        /* code-analyzer-suppress ApexFlsViolation */
        List<SObject> rows = Database.queryWithBinds(
            soql,
            new Map<String, Object>{ 'recordId' => recordId },
            AccessLevel.USER_MODE
        );
        return rows.isEmpty() ? null : rows[0];
    }

    /** Stores row's value for path in the nested map shape generateDocTitle walks. */
    private static void putValue(Map<String, Object> out, Schema.SObjectType rootType, SObject row, String path) {
        List<String> parts = path.split('\\.');
        SObject cursor = row;
        Map<String, Object> target = out;
        Schema.SObjectType cursorType = rootType;
        for (Integer i = 0; i < parts.size() - 1; i++) {
            try {
                cursor = cursor.getSObject(parts[i]);
            } catch (Exception e) {
                return;
            }
            if (cursor == null) {
                return;
            }
            cursorType = cursor.getSObjectType();
            // {Account.Name} and {account.rating} must share one "Account" branch:
            // DocGenService matches an exact key first, so a second, differently cased
            // branch would hide the first one's fields.
            String branchKey = existingKey(target, parts[i]);
            Object child = target.get(branchKey);
            if (!(child instanceof Map<String, Object>)) {
                child = new Map<String, Object>();
                target.put(branchKey, child);
            }
            target = (Map<String, Object>) child;
        }
        String leaf = parts[parts.size() - 1];
        Object value;
        try {
            value = cursor.get(leaf);
        } catch (Exception e) {
            return;
        }
        if (value == null) {
            return;
        }
        target.put(leaf, value);

        // {Field:label} — DocGenService reads picklist labels from this side map.
        Schema.SObjectField field = cursorType.getDescribe().fields.getMap().get(leaf.toLowerCase());
        if (field == null) {
            return;
        }
        Schema.DescribeFieldResult fd = field.getDescribe();
        if (fd.getType() != Schema.DisplayType.PICKLIST) {
            return;
        }
        for (Schema.PicklistEntry entry : fd.getPicklistValues()) {
            if (entry.getValue() == String.valueOf(value)) {
                Map<String, Object> labels = (Map<String, Object>) target.get(PICKLIST_LABELS_KEY);
                if (labels == null) {
                    labels = new Map<String, Object>();
                    target.put(PICKLIST_LABELS_KEY, labels);
                }
                labels.put(leaf, entry.getLabel());
                break;
            }
        }
    }

    /** Whether path is a field on rootType (through lookups), and whether the user may read it. */
    private static PathStatus checkPath(Schema.SObjectType rootType, String path) {
        List<String> parts = path.split('\\.');
        Schema.SObjectType current = rootType;
        Boolean hidden = false;
        for (Integer i = 0; i < parts.size() - 1; i++) {
            Schema.SObjectField lookup = relationshipField(current, parts[i]);
            if (lookup == null) {
                return PathStatus.INVALID;
            }
            Schema.DescribeFieldResult ld = lookup.getDescribe();
            if (!ld.isAccessible()) {
                hidden = true;
            }
            List<Schema.SObjectType> targets = ld.getReferenceTo();
            if (targets == null || targets.isEmpty()) {
                return PathStatus.INVALID;
            }
            current = targets[0];
            // A polymorphic lookup (Case.Owner -> User or Queue): prefer User, which carries
            // the fields an email usually wants (Name, Email, Title).
            for (Schema.SObjectType t : targets) {
                if (t == User.SObjectType) {
                    current = t;
                }
            }
        }
        Schema.SObjectField leaf = current.getDescribe().fields.getMap().get(parts[parts.size() - 1].toLowerCase());
        if (leaf == null) {
            return PathStatus.INVALID;
        }
        if (!leaf.getDescribe().isAccessible()) {
            hidden = true;
        }
        return hidden ? PathStatus.HIDDEN : PathStatus.READABLE;
    }

    private static Schema.SObjectField relationshipField(Schema.SObjectType sot, String relationshipName) {
        Map<String, Schema.SObjectField> byName = relationshipCache.get(sot);
        if (byName == null) {
            byName = new Map<String, Schema.SObjectField>();
            for (Schema.SObjectField f : sot.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult d = f.getDescribe();
                if (d.getType() == Schema.DisplayType.REFERENCE && String.isNotBlank(d.getRelationshipName())) {
                    byName.put(d.getRelationshipName().toLowerCase(), f);
                }
            }
            relationshipCache.put(sot, byName);
        }
        return byName.get(relationshipName.toLowerCase());
    }

    // ---------------------------------------------------------------------
    // Template read
    // ---------------------------------------------------------------------

    private static DocGen_Template__c readTemplateEmail(Id templateId) {
        try {
            // #605 — the fields arrived in an upgrade: an advisory check, so an org whose users
            // reach Portwood through their own permission sets still gets the org default
            // instead of an error. Same rule as Signer_Consent_Text__c (#719).
            DocGenFlsGuard.advisoryAssertAccessible(
                DocGen_Template__c.sObjectType,
                new Set<String>{ 'Send_Email_Subject__c', 'Send_Email_Body__c' }
            );
            /* code-analyzer-suppress ApexCRUDViolation ApexFlsViolation */
            List<DocGen_Template__c> rows = [
                SELECT Id, Send_Email_Subject__c, Send_Email_Body__c
                FROM DocGen_Template__c
                WHERE Id = :templateId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            return rows.isEmpty() ? null : rows[0];
        } catch (Exception e) {
            System.debug(LoggingLevel.DEBUG, 'Send Email template text unavailable: ' + e.getMessage());
            return null;
        }
    }

    // ---------------------------------------------------------------------
    // Small helpers
    // ---------------------------------------------------------------------

    /** Rich text that is only empty paragraphs ("<p><br></p>") counts as blank. */
    @TestVisible
    private static Boolean hasVisibleText(String html) {
        if (String.isBlank(html)) {
            return false;
        }
        return String.isNotBlank(html.replaceAll('<[^>]*>', '').replace('&nbsp;', ' ').trim());
    }

    /** The key already in map that equals key ignoring case, else key itself. */
    private static String existingKey(Map<String, Object> m, String key) {
        if (m.containsKey(key)) {
            return key;
        }
        for (String existing : m.keySet()) {
            if (existing.equalsIgnoreCase(key)) {
                return existing;
            }
        }
        return key;
    }

    private static String nullToEmpty(String value) {
        return value == null ? '' : value;
    }
}
