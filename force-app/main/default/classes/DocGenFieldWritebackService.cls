/**
 * Signer form-field capture, validation, and decoupled record writeback.
 *
 * ─────────────────────────────────────────────────────────────────────────
 * WHY THIS IS A SEPARATE, SYSTEM-CONTEXT SUBSYSTEM
 * ─────────────────────────────────────────────────────────────────────────
 *
 * Portwood e-signing lets an admin configure extra "form fields" on a template
 * (DocGen_Template__c.Form_Fields_Config__c → formFields[]), each optionally mapped
 * to a base-object field. The guest signer fills them in during signing; the
 * values are (a) merged into the re-rendered signed PDF at {?key} positions,
 * (b) optionally listed on the signing certificate, and (c) written back to
 * the base record.
 *
 * The GUEST never performs DML on the base record. The guest only persists the
 * collected values as a validated JSON blob on DocGen_Signer__c.Field_Data_Json__c
 * (inside the existing token-bound, allowlisted guest write boundary — see
 * DocGenSignatureGuestSecurity). A platform event (DocGen_Field_Writeback__e),
 * published by the signature finalizer ONLY after the signed PDF is saved, is
 * consumed by DocGenFieldWritebackTrigger running as the Automated Process user;
 * that subscriber calls performWriteback() in system context.
 *
 * TWO INDEPENDENT SECURITY CONTROLS (both enforced here, neither optional):
 *   1. SERVER-DERIVED ALLOWLIST — the set of writable fields is rebuilt from
 *      the template config at write time (writeback==true). The guest's JSON
 *      keys are NEVER trusted to decide what gets written.
 *   2. PER-FIELD FLS — each target field is re-checked with isUpdateable(), and
 *      the DML runs Database.update(..., allOrNone=false, AccessLevel.USER_MODE)
 *      so the automation user's FLS + validation rules apply. A field the
 *      automation user can't write, or a validation-rule failure, is skipped +
 *      logged to DocGen_Signature_Audit__c and NEVER re-thrown into signing.
 *
 * `global without sharing`: global so subscriber Flows can route writeback via
 * the @InvocableMethod; without sharing because the subscriber runs as the
 * Automated Process user and the base-record write is intentionally a
 * system-context operation gated by USER_MODE FLS, not by record sharing.
 * ─────────────────────────────────────────────────────────────────────────
 */
global without sharing class DocGenFieldWritebackService { // NOPMD AvoidGlobalModifier - global required so subscriber Flows can call writeBackFields
    // Stable id grammar for a form-field key. Mirrors the cross-workstream
    // contract pinned with the frontend: key is [A-Za-z0-9_]+.
    private static final Pattern KEY_PATTERN = Pattern.compile('^[A-Za-z0-9_]+$');

    // This internal snapshot is written only from a sent request or its existing template.
    private static final String EMPTY_FORM_FIELDS = '{"formFields":[]}';

    public static void snapshotSendingRequests(
        List<DocGen_Signature_Request__c> requests,
        Map<Id, DocGen_Signature_Request__c> oldRequests
    ) {
        List<DocGen_Signature_Request__c> sending = new List<DocGen_Signature_Request__c>();
        Set<Id> templateIds = new Set<Id>();
        for (DocGen_Signature_Request__c request : requests) {
            if (
                request.Template__c != null &&
                request.Status__c != 'Draft' &&
                (oldRequests == null ||
                oldRequests.get(request.Id).Status__c == 'Draft')
            ) {
                templateIds.add(request.Template__c);
                sending.add(request);
            }
        }
        if (templateIds.isEmpty()) {
            return;
        }
        Map<Id, DocGen_Template__c> templates = new Map<Id, DocGen_Template__c>(
            [SELECT Id, Form_Fields_Config__c FROM DocGen_Template__c WHERE Id IN :templateIds WITH SYSTEM_MODE]
        );
        for (DocGen_Signature_Request__c request : sending) {
            DocGen_Template__c template = templates.get(request.Template__c);
            if (template != null) {
                request.Form_Fields_Snapshot__c = snapshotValue(template.Form_Fields_Config__c);
            }
        }
    }

    public static void preserveOpenRequestFields(
        List<DocGen_Template__c> templates,
        Map<Id, DocGen_Template__c> oldTemplates
    ) {
        Map<Id, String> previousByTemplate = new Map<Id, String>();
        for (DocGen_Template__c template : templates) {
            String oldConfig = oldTemplates.get(template.Id).Form_Fields_Config__c;
            if (
                oldConfig == null
                    ? template.Form_Fields_Config__c != null
                    : !oldConfig.equals(template.Form_Fields_Config__c)
            ) {
                Set<String> keys = new Set<String>();
                Boolean duplicate = false;
                for (FormFieldDef field : parseConfig(template.Form_Fields_Config__c)) {
                    String key = field.key.toLowerCase();
                    if (keys.contains(key)) {
                        duplicate = true;
                        break;
                    }
                    keys.add(key);
                }
                if (duplicate) {
                    template.Form_Fields_Config__c.addError('Signer merge tag keys must be unique.');
                } else {
                    previousByTemplate.put(template.Id, snapshotValue(oldConfig));
                }
            }
        }
        if (previousByTemplate.isEmpty()) {
            return;
        }
        Set<Id> templateIds = previousByTemplate.keySet();
        List<DocGen_Signature_Request__c> snapshots = new List<DocGen_Signature_Request__c>();
        for (DocGen_Signature_Request__c request : [
            SELECT Id, Template__c, Form_Fields_Snapshot__c
            FROM DocGen_Signature_Request__c
            WHERE Template__c IN :templateIds AND Status__c IN ('Sent', 'Viewed', 'In Progress')
            WITH SYSTEM_MODE
        ]) {
            if (String.isBlank(request.Form_Fields_Snapshot__c)) {
                snapshots.add(
                    new DocGen_Signature_Request__c(
                        Id = request.Id,
                        Form_Fields_Snapshot__c = previousByTemplate.get(request.Template__c)
                    )
                );
            }
        }
        if (!snapshots.isEmpty()) {
            Database.update(snapshots, AccessLevel.SYSTEM_MODE);
        }
    }

    private static String snapshotValue(String config) {
        return String.isBlank(config) ? EMPTY_FORM_FIELDS : config;
    }

    public static String requestConfig(DocGen_Signature_Request__c request) {
        return String.isNotBlank(request.Form_Fields_Snapshot__c)
            ? request.Form_Fields_Snapshot__c
            : (request.Template__r == null ? null : request.Template__r.Form_Fields_Config__c);
    }

    /**
     * One configured signer form field, parsed from the template's
     * Form_Fields_Config__c formFields[] array.
     */
    public class FormFieldDef {
        public String key;
        public String label;
        public String fieldApiName;
        public String type; // text | number | date | checkbox | picklist
        public Boolean required = false;
        public Boolean writeback = false;
        public String mergeTag;
        public List<String> choices = new List<String>();
        public Boolean listOnCertificate = false;
        // #601 — which signer owns (fills) this input on a request. signerRole matches
        // DocGen_Signer__c.Role_Name__c (case-insensitive); signerOrder is the 1-based
        // position in signing order. Neither set (or no signer matches) → the FIRST
        // signer. Exactly one signer owns each input, so the {?key} value, the drawn-path
        // stamp and the record writeback each have one unambiguous answer.
        public String signerRole;
        public Integer signerOrder;
        // #371 — optional format check for a text input: email | phone | ssn | zip |
        // website. Null for no check, and always null for non-text types.
        public String validation;
    }

    // #371 — format checks a text signer input can require. The signing pages
    // (DocGenSignaturePdf.page, docGenFlowSigner/signerCore.js) mirror these
    // patterns for inline errors; this server check is the one that holds.
    private static final Map<String, Pattern> VALIDATION_PATTERNS = new Map<String, Pattern>{
        'email' => Pattern.compile(
            '^[A-Za-z0-9._%+\'-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*\\.[A-Za-z]{2,}$'
        ),
        // Digits with optional leading +, spaces, dots, dashes and parentheses;
        // the 7–15 digit count is checked separately.
        'phone' => Pattern.compile('^\\+?[0-9 ().-]+$'),
        'ssn' => Pattern.compile('^[0-9]{3}-?[0-9]{2}-?[0-9]{4}$'),
        'zip' => Pattern.compile('^[0-9]{5}(?:-[0-9]{4})?$'),
        'website' => Pattern.compile(
            '^(?:https?://)?(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\\.)+[A-Za-z]{2,}(?::[0-9]{1,5})?(?:[/?#][^\\s]*)?$'
        )
    };

    private static final Map<String, String> VALIDATION_NOUNS = new Map<String, String>{
        'email' => 'an email address',
        'phone' => 'a phone number',
        'ssn' => 'a Social Security number (123-45-6789)',
        'zip' => 'a ZIP code (12345 or 12345-6789)',
        'website' => 'a website address'
    };

    /**
     * #371 — null when the value passes the input's format check (or the input has
     * none), else the message to show the signer. Blank values pass: whether an
     * answer is needed at all is the Required setting's job.
     */
    @TestVisible
    private static String formatError(FormFieldDef def, String value) {
        if (def == null || String.isBlank(def.validation) || String.isBlank(value)) {
            return null;
        }
        Pattern p = VALIDATION_PATTERNS.get(def.validation);
        if (p == null) {
            return null;
        }
        String v = value.trim();
        Boolean ok = v.length() <= 255 && p.matcher(v).matches();
        if (ok && def.validation == 'phone') {
            Integer digits = v.replaceAll('[^0-9]', '').length();
            ok = digits >= 7 && digits <= 15;
        }
        if (ok) {
            return null;
        }
        String fieldLabel = String.isNotBlank(def.label) ? def.label : def.key;
        return 'Please enter ' + VALIDATION_NOUNS.get(def.validation) + ' for: ' + fieldLabel + '.';
    }

    private static String normalizeValidation(String validation, String type) {
        if (type != 'text' || String.isBlank(validation)) {
            return null;
        }
        String v = validation.trim().toLowerCase();
        return VALIDATION_PATTERNS.containsKey(v) ? v : null;
    }

    /**
     * Flow-invocable wrapper input — carries only the request Id. The writeback
     * field allowlist is re-derived from the template config (never from Flow
     * input) so this stays a safe automation entry point.
     */
    global class WritebackRequest {
        @InvocableVariable(
            required=true
            label='Signature Request Id'
            description='The Portwood Signature Request whose collected signer form-field values should be written back to the base record.'
        )
        @AuraEnabled
        global String requestId;

        global WritebackRequest() {
        }
    }

    /**
     * Parses the formFields[] array out of a template Form_Fields_Config__c JSON.
     * Tolerant of missing/blank config (returns an empty list) and of malformed
     * JSON (logs + returns empty) — writeback/merge degrade gracefully rather
     * than break the signing transaction. Unknown / malformed entries are
     * skipped; entries without a grammar-valid key are dropped.
     */
    public static List<FormFieldDef> parseConfig(String queryConfigJson) {
        List<FormFieldDef> defs = new List<FormFieldDef>();
        if (String.isBlank(queryConfigJson)) {
            return defs;
        }
        Object parsed;
        try {
            parsed = JSON.deserializeUntyped(queryConfigJson);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: form-field config parse failed: ' + e.getMessage());
            return defs;
        }
        if (!(parsed instanceof Map<String, Object>)) {
            return defs;
        }
        Object ffRaw = ((Map<String, Object>) parsed).get('formFields');
        if (!(ffRaw instanceof List<Object>)) {
            return defs;
        }
        for (Object item : (List<Object>) ffRaw) {
            if (!(item instanceof Map<String, Object>)) {
                continue;
            }
            Map<String, Object> row = (Map<String, Object>) item;
            String key = stringVal(row.get('key'));
            if (String.isBlank(key) || !KEY_PATTERN.matcher(key).matches()) {
                // No valid stable id — unusable for capture, merge, or writeback.
                continue;
            }
            FormFieldDef def = new FormFieldDef();
            def.key = key;
            def.label = stringVal(row.get('label'));
            def.fieldApiName = stringVal(row.get('fieldApiName'));
            def.type = normalizeType(stringVal(row.get('type')));
            def.required = boolVal(row.get('required'));
            def.writeback = boolVal(row.get('writeback'));
            def.mergeTag = stringVal(row.get('mergeTag'));
            def.listOnCertificate = boolVal(row.get('listOnCertificate'));
            String role = stringVal(row.get('signerRole'));
            def.signerRole = String.isBlank(role) ? null : role.trim();
            def.signerOrder = intVal(row.get('signerOrder'));
            def.validation = normalizeValidation(stringVal(row.get('validation')), def.type);
            Object choicesRaw = row.get('choices');
            if (choicesRaw instanceof List<Object>) {
                for (Object c : (List<Object>) choicesRaw) {
                    if (c != null) {
                        def.choices.add(String.valueOf(c));
                    }
                }
            }
            defs.add(def);
        }
        return defs;
    }

    /**
     * PUBLIC-SAFE projection for the guest signing page (validateToken response).
     * Exposes ONLY {key,label,type,required,choices,listOnCertificate} — never the
     * writeback flag or the base-object field API name (the writeback allowlist is
     * re-derived server-side at completion). listOnCertificate is a presentation
     * flag, not a capability, so the drawn-path client can render it on its
     * Certificate of Completion just like the server cert does.
     */
    public static List<Object> publicFormFields(String queryConfigJson) {
        return publicFormFields(parseConfig(queryConfigJson), null);
    }

    /**
     * #601 — same public-safe projection over an already-filtered def list (the
     * current signer's inputs only), plus an optional "value" per input: the related
     * record's current value of the mapped field (see prefillValues), so the signer
     * sees it pre-filled and can edit it. Only the VALUE leaves the server — never the
     * mapped field API name or the writeback flag.
     */
    public static List<Object> publicFormFields(List<FormFieldDef> defs, Map<String, Object> prefill) {
        List<Object> publicDefs = new List<Object>();
        if (defs == null) {
            return publicDefs;
        }
        for (FormFieldDef def : defs) {
            Map<String, Object> pub = new Map<String, Object>{
                'key' => def.key,
                'label' => def.label,
                'type' => def.type,
                'required' => def.required,
                'choices' => def.choices,
                'listOnCertificate' => def.listOnCertificate
            };
            if (def.validation != null) {
                pub.put('validation', def.validation);
            }
            if (prefill != null && prefill.get(def.key) != null) {
                pub.put('value', prefill.get(def.key));
            }
            publicDefs.add(pub);
        }
        return publicDefs;
    }

    /**
     * #601 — the request signers in signing order (Sort_Order__c, then creation),
     * with the fields owner resolution and value collection need. SYSTEM_MODE: called
     * from the token-bound guest path and from the async finalize/writeback
     * (Automated Process) — neither has Portwood CRUD on DocGen_Signer__c.
     */
    public static List<DocGen_Signer__c> loadSignersInOrder(Id requestId) {
        if (requestId == null) {
            return new List<DocGen_Signer__c>();
        }
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signer__c.sObjectType,
            new Set<String>{ 'Role_Name__c', 'Sort_Order__c', 'Field_Data_Json__c', 'Signature_Request__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        return [
            SELECT Id, Role_Name__c, Sort_Order__c, Field_Data_Json__c
            FROM DocGen_Signer__c
            WHERE Signature_Request__c = :requestId
            WITH SYSTEM_MODE
            ORDER BY Sort_Order__c ASC NULLS LAST, CreatedDate ASC, Id ASC
        ]; // NOPMD ApexCRUDViolation - package-internal custom object; CRUD controlled by Portwood permission sets
    }

    /**
     * #601 — the signer that owns def among signers (signing order). A role match
     * wins; else a valid 1-based signerOrder; else (unassigned, or the role/position
     * is not on this request) the first signer. Returns null only when there are no signers.
     */
    public static DocGen_Signer__c ownerOf(FormFieldDef def, List<DocGen_Signer__c> signers) {
        if (signers == null || signers.isEmpty()) {
            return null;
        }
        if (def != null && String.isNotBlank(def.signerRole)) {
            for (DocGen_Signer__c s : signers) {
                if (String.isNotBlank(s.Role_Name__c) && s.Role_Name__c.trim().equalsIgnoreCase(def.signerRole)) {
                    return s;
                }
            }
        } else if (
            def != null &&
            def.signerOrder != null &&
            def.signerOrder >= 1 &&
            def.signerOrder <= signers.size()
        ) {
            return signers[def.signerOrder - 1];
        }
        return signers[0];
    }

    /**
     * #601 — the inputs signerId owns. These are the only inputs that signer is shown,
     * validated against, and allowed to save — another signer's keys are dropped.
     */
    public static List<FormFieldDef> defsForSigner(
        List<FormFieldDef> defs,
        List<DocGen_Signer__c> signers,
        Id signerId
    ) {
        List<FormFieldDef> mine = new List<FormFieldDef>();
        if (defs == null || signerId == null) {
            return mine;
        }
        if (signers == null || signers.isEmpty()) {
            return defs; // no signer context — legacy single-signer behaviour
        }
        for (FormFieldDef def : defs) {
            DocGen_Signer__c owner = ownerOf(def, signers);
            if (owner != null && owner.Id == signerId) {
                mine.add(def);
            }
        }
        return mine;
    }

    /**
     * #601 — current values of the mapped fields on the related record, keyed by input
     * key and shaped for the input type (date → yyyy-MM-dd, checkbox → Boolean,
     * number → Decimal, else String), so the signing page can pre-fill them. Only
     * inputs with a Mapped Field are read; blank record values are left out so the
     * signer fills them. SYSTEM_MODE: the guest signer has no access to the record —
     * exposure is limited to fields the template admin mapped onto this signer's inputs.
     * Field + object names come from the schema describe, never from guest input.
     * Never throws: any failure returns what was read so far (signing must not break).
     */
    public static Map<String, Object> prefillValues(List<FormFieldDef> defs, String relatedRecordId) {
        Map<String, Object> out = new Map<String, Object>();
        if (defs == null || defs.isEmpty() || String.isBlank(relatedRecordId)) {
            return out;
        }
        try {
            Id recordId = Id.valueOf(relatedRecordId);
            Schema.DescribeSObjectResult objDescribe = recordId.getSObjectType().getDescribe();
            Map<String, Schema.SObjectField> fieldMap = objDescribe.fields.getMap();
            Map<String, String> keyToField = new Map<String, String>();
            Set<String> selectFields = new Set<String>();
            for (FormFieldDef def : defs) {
                // Pre-fill only inputs that Write Back. A mapped field with Write Back off was
                // never sent to the signer before #601; showing its record value now would
                // expose data to external signers on existing templates with no admin change.
                if (String.isBlank(def.fieldApiName) || def.writeback != true) {
                    continue;
                }
                Schema.SObjectField sof = fieldMap.get(def.fieldApiName.trim().toLowerCase());
                if (sof == null) {
                    continue;
                }
                String apiName = sof.getDescribe().getName();
                keyToField.put(def.key, apiName);
                selectFields.add(apiName);
            }
            if (selectFields.isEmpty()) {
                return out;
            }
            String soql =
                'SELECT ' +
                String.join(new List<String>(selectFields), ', ') +
                ' FROM ' +
                objDescribe.getName() +
                ' WHERE Id = :recordId LIMIT 1';
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            List<SObject> rows = Database.queryWithBinds(
                soql,
                new Map<String, Object>{ 'recordId' => recordId },
                AccessLevel.SYSTEM_MODE
            ); // NOPMD ApexSOQLInjection - field/object names come from the schema describe
            if (rows.isEmpty()) {
                return out;
            }
            for (FormFieldDef def : defs) {
                String apiName = keyToField.get(def.key);
                if (apiName == null) {
                    continue;
                }
                Object shaped = shapeForInput(rows[0].get(apiName), def.type);
                if (shaped != null) {
                    out.put(def.key, shaped);
                }
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: form-field prefill skipped: ' + e.getMessage());
        }
        return out;
    }

    /**
     * Keys whose {?key} tag is actually placed in the document this request is being
     * signed on. Read from the send-time frozen document (Frozen_Document_CV_Id__c,
     * else the legacy inline Frozen_Document__c), which keeps {?key} verbatim for the
     * finalize re-render, plus the template header/footer HTML. Returns null when the
     * request has no frozen document (e.g. the {#Signatures} snapshot path): nothing is
     * filtered and every input is shown. Returns a set holding only PLACEMENT_UNKNOWN
     * when a frozen document exists but could not be read (too large for the remaining
     * heap, or an error).
     */
    public static Set<String> placedKeys(Id requestId, List<FormFieldDef> defs) {
        if (requestId == null || defs == null || defs.isEmpty()) {
            return null;
        }
        try {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Frozen_Document__c', 'Frozen_Document_CV_Id__c', 'Template__c' }
            );
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Template__c.sObjectType,
                new Set<String>{ 'Header_Html__c', 'Footer_Html__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            List<DocGen_Signature_Request__c> reqs = [
                SELECT
                    Frozen_Document__c,
                    Frozen_Document_CV_Id__c,
                    Template__r.Header_Html__c,
                    Template__r.Footer_Html__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ]; // NOPMD ApexCRUDViolation - package-internal custom object; CRUD controlled by Portwood permission sets
            if (reqs.isEmpty()) {
                return null;
            }
            Boolean hasFrozen =
                String.isNotBlank(reqs[0].Frozen_Document_CV_Id__c) || String.isNotBlank(reqs[0].Frozen_Document__c);
            if (!hasFrozen) {
                return null;
            }
            String body = frozenBodyText(reqs[0]);
            if (body == null) {
                return new Set<String>{ PLACEMENT_UNKNOWN };
            }
            if (reqs[0].Template__r != null) {
                body += ' ' + (reqs[0].Template__r.Header_Html__c == null ? '' : reqs[0].Template__r.Header_Html__c);
                body += ' ' + (reqs[0].Template__r.Footer_Html__c == null ? '' : reqs[0].Template__r.Footer_Html__c);
            }
            Set<String> found = tagKeysIn(body);
            Set<String> placed = new Set<String>();
            for (FormFieldDef def : defs) {
                if (found.contains(def.key)) {
                    placed.add(def.key);
                }
            }
            return placed;
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: form-field placement scan skipped: ' + e.getMessage());
            return new Set<String>{ PLACEMENT_UNKNOWN };
        }
    }

    /**
     * Every key used in a {?key} or {?key|fallback} tag in text. One indexOf pass, no
     * regex (Apex regex can fail on multi-megabyte input). The send-time merge keeps
     * the raw tag, so spaces around the key ({? key }) are allowed.
     */
    @TestVisible
    private static Set<String> tagKeysIn(String text) {
        Set<String> keys = new Set<String>();
        if (String.isBlank(text)) {
            return keys;
        }
        Integer n = text.length();
        Integer at = text.indexOf('{?');
        while (at != -1) {
            Integer i = at + 2;
            while (i < n && text.substring(i, i + 1) == ' ') {
                i++;
            }
            Integer start = i;
            while (i < n && isKeyChar(text.charAt(i))) {
                i++;
            }
            String key = text.substring(start, i);
            while (i < n && text.substring(i, i + 1) == ' ') {
                i++;
            }
            if (key.length() > 0 && i < n && (text.substring(i, i + 1) == '}' || text.substring(i, i + 1) == '|')) {
                keys.add(key);
            }
            at = text.indexOf('{?', at + 2);
        }
        return keys;
    }

    // [A-Za-z0-9_] by char code.
    private static Boolean isKeyChar(Integer c) {
        return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
    }

    // Marker in a placedKeys result: a frozen document exists but could not be read.
    // Not a valid input key ([A-Za-z0-9_]+), so it can never collide with one.
    public static final String PLACEMENT_UNKNOWN = '*';

    // The frozen document text, or null when there is none or it will not fit the heap.
    private static String frozenBodyText(DocGen_Signature_Request__c req) {
        if (String.isNotBlank(req.Frozen_Document_CV_Id__c)) {
            Id cvId = (Id) req.Frozen_Document_CV_Id__c;
            DocGenFlsGuard.guestAssertAccessible(
                ContentVersion.sObjectType,
                new Set<String>{ 'ContentSize', 'VersionData' }
            );
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            List<ContentVersion> sized = [
                SELECT ContentSize
                FROM ContentVersion
                WHERE Id = :cvId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (sized.isEmpty()) {
                return req.Frozen_Document__c;
            }
            // The blob and its String copy both sit on the heap; keep a margin for the caller.
            Integer headroom = Limits.getLimitHeapSize() - Limits.getHeapSize();
            if (sized[0].ContentSize == null || sized[0].ContentSize * 3 > headroom) {
                return null;
            }
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            List<ContentVersion> cvs = [
                SELECT VersionData
                FROM ContentVersion
                WHERE Id = :cvId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            return cvs.isEmpty() || cvs[0].VersionData == null ? null : cvs[0].VersionData.toString();
        }
        return String.isBlank(req.Frozen_Document__c) ? null : req.Frozen_Document__c;
    }

    /**
     * The inputs to show the signer: only those whose {?key} tag is placed in the
     * document. An unplaced input is hidden whatever its Required, Write Back or On
     * Certificate settings, so it is never asked for, saved, written back or listed on
     * the certificate. A null placed set (no frozen document) or an unknown placement
     * keeps all.
     */
    public static List<FormFieldDef> shownDefs(List<FormFieldDef> defs, Set<String> placed) {
        if (defs == null || placed == null || placed.contains(PLACEMENT_UNKNOWN)) {
            return defs;
        }
        List<FormFieldDef> shown = new List<FormFieldDef>();
        for (FormFieldDef def : defs) {
            if (placed.contains(def.key)) {
                shown.add(def);
            }
        }
        return shown;
    }

    /**
     * Validates the guest-supplied {key:value} JSON against the template config:
     *   • enforces `required` (throws AuraHandledException naming the field),
     *   • coerces each value by `type`,
     *   • DROPS unknown keys (anything not in the config),
     * and returns a clean, config-ORDERED map ready to serialize onto
     * DocGen_Signer__c.Field_Data_Json__c. Returns null when there are no
     * configured form fields (caller then writes nothing).
     */
    public static Map<String, Object> validateAndClean(List<FormFieldDef> defs, String incomingJson) {
        if (defs == null || defs.isEmpty()) {
            return null;
        }
        Map<String, Object> incoming = new Map<String, Object>();
        if (String.isNotBlank(incomingJson)) {
            try {
                Object parsed = JSON.deserializeUntyped(incomingJson);
                if (parsed instanceof Map<String, Object>) {
                    incoming = (Map<String, Object>) parsed;
                }
            } catch (Exception e) {
                throw new AuraHandledException('The submitted form data could not be read.');
            }
        }
        // Config-ordered clean map — unknown keys in `incoming` are simply never
        // read, so they are dropped.
        Map<String, Object> clean = new Map<String, Object>();
        for (FormFieldDef def : defs) {
            Object raw = incoming.get(def.key);
            Object coerced = coerceByType(raw, def.type);
            Boolean isEmpty = coerced == null || (coerced instanceof String && String.isBlank((String) coerced));
            if (def.required && isEmpty) {
                String fieldLabel = String.isNotBlank(def.label) ? def.label : def.key;
                throw new AuraHandledException('Please complete the required field: ' + fieldLabel + '.');
            }
            String formatMessage = isEmpty ? null : formatError(def, String.valueOf(coerced));
            if (formatMessage != null) {
                throw new AuraHandledException(formatMessage);
            }
            clean.put(def.key, coerced);
        }
        return clean;
    }

    /**
     * Builds the single {key:value} map for the finalize re-render ({?key}) and
     * writeback. #601 — each key is taken ONLY from the signer that owns it
     * (ownerOf: assigned role / position, else the first signer), so one signer
     * can never overwrite another signer's answer. Runs in the async finalize
     * (Automated Process) context — SYSTEM_MODE required.
     */
    public static Map<String, Object> collectValues(Id requestId) {
        if (requestId == null) {
            return new Map<String, Object>();
        }
        return collectValues(loadDefsForRequest(requestId), loadSignersInOrder(requestId));
    }

    /**
     * Owner-aware merge over pre-loaded defs + signers (signing order). With no
     * form-field config (e.g. a packet with no single template) it falls back to
     * the legacy merge: every signer's non-null values, later signers last.
     */
    public static Map<String, Object> collectValues(List<FormFieldDef> defs, List<DocGen_Signer__c> signers) {
        Map<String, Object> merged = new Map<String, Object>();
        if (signers == null || signers.isEmpty()) {
            return merged;
        }
        // NOTE: Field_Data_Json__c is a LongTextArea and cannot be filtered in a
        // SOQL WHERE clause, so the null/blank filter is applied here.
        Map<Id, Map<String, Object>> valuesBySigner = new Map<Id, Map<String, Object>>();
        for (DocGen_Signer__c s : signers) {
            Map<String, Object> vals = new Map<String, Object>();
            if (String.isNotBlank(s.Field_Data_Json__c)) {
                try {
                    Object parsed = JSON.deserializeUntyped(s.Field_Data_Json__c);
                    if (parsed instanceof Map<String, Object>) {
                        vals = (Map<String, Object>) parsed;
                    }
                } catch (Exception e) {
                    System.debug(LoggingLevel.WARN, 'Portwood: collectValues parse skip: ' + e.getMessage());
                }
            }
            valuesBySigner.put(s.Id, vals);
        }
        if (defs == null || defs.isEmpty()) {
            for (DocGen_Signer__c s : signers) {
                Map<String, Object> vals = valuesBySigner.get(s.Id);
                for (String k : vals.keySet()) {
                    if (vals.get(k) != null) {
                        merged.put(k, vals.get(k));
                    }
                }
            }
            return merged;
        }
        for (FormFieldDef def : defs) {
            DocGen_Signer__c owner = ownerOf(def, signers);
            Object v = owner == null ? null : valuesBySigner.get(owner.Id).get(def.key);
            if (v != null) {
                merged.put(def.key, v);
            }
        }
        return merged;
    }

    // The parsed form-field config of the request template (empty when none).
    private static List<FormFieldDef> loadDefsForRequest(Id requestId) {
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Signature_Request__c.sObjectType,
            new Set<String>{ 'Template__c', 'Form_Fields_Snapshot__c' }
        );
        DocGenFlsGuard.guestAssertAccessible(
            DocGen_Template__c.sObjectType,
            new Set<String>{ 'Form_Fields_Config__c' }
        );
        /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
        List<DocGen_Signature_Request__c> reqs = [
            SELECT Form_Fields_Snapshot__c, Template__r.Form_Fields_Config__c
            FROM DocGen_Signature_Request__c
            WHERE Id = :requestId
            WITH SYSTEM_MODE
            LIMIT 1
        ]; // NOPMD ApexCRUDViolation - package-internal custom object; CRUD controlled by Portwood permission sets
        if (reqs.isEmpty()) {
            return new List<FormFieldDef>();
        }
        // #539 — finalize with the configuration captured at send time, so a key renamed
        // or an input reassigned after sending still renders the signer's answer.
        return parseConfig(requestConfig(reqs[0]));
    }

    /**
     * Writes collected signer form-field values back to the base record.
     *
     * SECURITY (see class header): the writable allowlist is rebuilt from the
     * template config (writeback==true), NEVER from the guest JSON keys; each
     * field is re-checked with isUpdateable(); the DML runs USER_MODE with
     * allOrNone=false so the automation user's FLS + validation rules apply and
     * a single failure neither escalates nor strands signing. All failures are
     * logged to DocGen_Signature_Audit__c and swallowed — this method must
     * NEVER re-throw into the signing/finalize path.
     */
    public static void performWriteback(Id requestId) {
        if (requestId == null) {
            return;
        }
        try {
            // 1. Load request → Template config + Related_Record_Id__c.
            DocGenFlsGuard.assertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Template__c', 'Related_Record_Id__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            List<DocGen_Signature_Request__c> reqs = [
                SELECT Related_Record_Id__c, Form_Fields_Snapshot__c, Template__r.Form_Fields_Config__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ]; // NOPMD ApexCRUDViolation - package-internal custom object; CRUD controlled by Portwood permission sets
            if (reqs.isEmpty()) {
                return;
            }
            DocGen_Signature_Request__c req = reqs[0];
            if (String.isBlank(req.Related_Record_Id__c) || req.Template__r == null) {
                return; // capture-only template or no base record — nothing to write.
            }

            List<FormFieldDef> defs = parseConfig(requestConfig(req));
            // 2. Allowlist = config fields where writeback==true AND a base field
            //    is mapped. NEVER derived from the guest JSON keys.
            Map<String, FormFieldDef> writebackDefs = new Map<String, FormFieldDef>();
            for (FormFieldDef def : defs) {
                if (def.writeback && String.isNotBlank(def.fieldApiName)) {
                    writebackDefs.put(def.key, def);
                }
            }
            if (writebackDefs.isEmpty()) {
                return;
            }

            // #601 — every input has exactly one owning signer (ownerOf), so each
            // key has one unambiguous value on single- AND multi-signer requests.
            Map<String, Object> values = collectValues(defs, loadSignersInOrder(requestId));
            if (values.isEmpty()) {
                return;
            }

            Id recordId;
            try {
                recordId = (Id) req.Related_Record_Id__c;
            } catch (Exception badId) {
                logWritebackError(requestId, 'Invalid Related Record Id for writeback: ' + badId.getMessage());
                return;
            }
            SObjectType targetType = recordId.getSObjectType();
            Map<String, Schema.SObjectField> fieldMap = targetType.getDescribe().fields.getMap();

            SObject record = targetType.newSObject(recordId);
            Boolean anySet = false;
            for (String key : writebackDefs.keySet()) {
                FormFieldDef def = writebackDefs.get(key);
                if (!values.containsKey(key)) {
                    continue;
                }
                Schema.SObjectField sof = fieldMap.get(def.fieldApiName.toLowerCase());
                if (sof == null) {
                    logWritebackError(requestId, 'Writeback target field not found: ' + def.fieldApiName);
                    continue;
                }
                Schema.DescribeFieldResult dfr = sof.getDescribe();
                // 3. Per-field FLS re-check (defense in depth alongside USER_MODE).
                if (!dfr.isUpdateable()) {
                    logWritebackError(requestId, 'Writeback target field not updateable: ' + def.fieldApiName);
                    continue;
                }
                try {
                    Object typed = coerceForDisplayType(values.get(key), dfr.getType());
                    record.put(sof, typed);
                    anySet = true;
                } catch (Exception coerceEx) {
                    logWritebackError(
                        requestId,
                        'Writeback coercion failed for ' + def.fieldApiName + ': ' + coerceEx.getMessage()
                    );
                }
            }

            if (!anySet) {
                return;
            }

            // 4. USER_MODE + allOrNone=false: automation user's FLS + validation
            //    rules apply; partial success is allowed.
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            Database.SaveResult sr = Database.update(record, false, AccessLevel.USER_MODE);
            if (!sr.isSuccess()) {
                List<String> msgs = new List<String>();
                for (Database.Error err : sr.getErrors()) {
                    msgs.add(err.getStatusCode() + ': ' + err.getMessage());
                }
                logWritebackError(requestId, 'Writeback DML failed: ' + String.join(msgs, '; '));
            }
        } catch (Exception e) {
            // 5. NEVER re-throw into the signing/finalize path.
            logWritebackError(requestId, e.getTypeName() + ': ' + e.getMessage());
        }
    }

    /**
     * Flow-invocable entry point so an admin can route writeback through a
     * record-triggered Flow instead of the auto-subscriber. Carries only the
     * request Id; the allowlist is re-derived server-side.
     */
    @InvocableMethod(
        label='Portwood: Write Back Signer Form Fields'
        description='Writes the collected signer form-field values for a completed signature request back to its related record. The writable fields are re-derived from the template config; failures are logged, never thrown.'
        category='Document Generation'
    )
    global static void writeBackFields(List<WritebackRequest> requests) {
        if (requests == null) {
            return;
        }
        for (WritebackRequest r : requests) {
            if (r != null && String.isNotBlank(r.requestId)) {
                try {
                    performWriteback((Id) r.requestId);
                } catch (Exception e) {
                    // Defensive: performWriteback already swallows, but a bad Id
                    // cast here must not break the Flow / event batch.
                    System.debug(LoggingLevel.WARN, 'Portwood: writeBackFields skip: ' + e.getMessage());
                }
            }
        }
    }

    // ──────────────────────────────────────────────────────────────────────
    // Helpers
    // ──────────────────────────────────────────────────────────────────────

    /**
     * Coerces a raw JSON value to the form-field config `type` for capture/merge
     * (text|number|date|checkbox|picklist). Returns the cleaned value or null.
     */
    @TestVisible
    private static Object coerceByType(Object raw, String type) {
        if (raw == null) {
            return null;
        }
        String s = String.valueOf(raw).trim();
        if (String.isBlank(s)) {
            return type == 'checkbox' ? (Object) false : null;
        }
        if (type == 'number') {
            try {
                return Decimal.valueOf(s);
            } catch (Exception e) {
                throw new AuraHandledException('"' + s + '" is not a valid number.');
            }
        } else if (type == 'checkbox') {
            return s.equalsIgnoreCase('true') || s == '1' || s.equalsIgnoreCase('yes') || s.equalsIgnoreCase('on');
        } else if (type == 'date') {
            try {
                // Accept ISO yyyy-MM-dd (native HTML date input) — validate by parse.
                Date.valueOf(s);
                return s;
            } catch (Exception e) {
                throw new AuraHandledException('"' + s + '" is not a valid date.');
            }
        }
        // text | picklist | unknown — store as trimmed string.
        return s;
    }

    /**
     * Coerces a captured value to the target base-field Schema.DisplayType for
     * writeback DML. Conservative — supports the common scalar types; anything
     * unhandled falls through to the String form and lets USER_MODE DML reject
     * it (logged, not thrown).
     */
    @TestVisible
    private static Object coerceForDisplayType(Object value, Schema.DisplayType dt) {
        if (value == null) {
            return null;
        }
        String s = String.valueOf(value).trim();
        if (dt == Schema.DisplayType.DOUBLE || dt == Schema.DisplayType.CURRENCY || dt == Schema.DisplayType.PERCENT) {
            return String.isBlank(s) ? null : Decimal.valueOf(s);
        } else if (dt == Schema.DisplayType.INTEGER) {
            // INTEGER fields reject a Long assignment ("Illegal assignment from Long
            // to Integer"); coerce to Integer explicitly.
            return String.isBlank(s) ? null : Integer.valueOf(Decimal.valueOf(s).intValue());
        } else if (dt == Schema.DisplayType.LONG) {
            return String.isBlank(s) ? null : Long.valueOf(s);
        } else if (dt == Schema.DisplayType.BOOLEAN) {
            return value instanceof Boolean
                ? (Boolean) value
                : (s.equalsIgnoreCase('true') || s == '1' || s.equalsIgnoreCase('yes'));
        } else if (dt == Schema.DisplayType.DATE) {
            return String.isBlank(s) ? null : Date.valueOf(s);
        } else if (dt == Schema.DisplayType.DATETIME) {
            return String.isBlank(s) ? null : (Object) Datetime.valueOf(s.replace('T', ' '));
        }
        // STRING/TEXTAREA/PICKLIST/EMAIL/PHONE/URL/REFERENCE/etc. — string form.
        return s;
    }

    // #601 — record value → the shape the signing-page input of this type expects.
    @TestVisible
    private static Object shapeForInput(Object v, String type) {
        if (v == null) {
            return null;
        }
        if (type == 'checkbox') {
            return v instanceof Boolean ? (Boolean) v : boolVal(v);
        }
        if (type == 'date') {
            // String form, not instanceof: in Apex a Date also passes instanceof
            // Datetime, and a Date→Datetime→date() round trip shifts it by the user
            // timezone. String.valueOf gives yyyy-MM-dd for a Date and the local
            // yyyy-MM-dd HH:mm:ss for a Datetime — the first 10 chars are the date.
            try {
                String s = String.valueOf(v).trim();
                if (s.length() < 10) {
                    return null;
                }
                return String.valueOf(Date.valueOf(s.left(10)));
            } catch (Exception e) {
                return null;
            }
        }
        if (type == 'number') {
            try {
                return v instanceof Decimal ? (Decimal) v : Decimal.valueOf(String.valueOf(v).trim());
            } catch (Exception e) {
                return null;
            }
        }
        String s = String.valueOf(v);
        return String.isBlank(s) ? null : s;
    }

    private static Integer intVal(Object o) {
        if (o == null) {
            return null;
        }
        try {
            String s = String.valueOf(o).trim();
            return String.isBlank(s) ? null : Decimal.valueOf(s).intValue();
        } catch (Exception e) {
            return null;
        }
    }

    private static String normalizeType(String type) {
        if (String.isBlank(type)) {
            return 'text';
        }
        String t = type.trim().toLowerCase();
        if (t == 'text' || t == 'number' || t == 'date' || t == 'checkbox' || t == 'picklist') {
            return t;
        }
        return 'text';
    }

    private static String stringVal(Object o) {
        return o == null ? null : String.valueOf(o);
    }

    private static Boolean boolVal(Object o) {
        if (o instanceof Boolean) {
            return (Boolean) o;
        }
        return o != null && String.valueOf(o).equalsIgnoreCase('true');
    }

    /**
     * Logs a writeback failure to DocGen_Signature_Audit__c. Best-effort —
     * swallows its own errors so a logging failure can never escalate.
     */
    private static void logWritebackError(Id requestId, String message) {
        System.debug(LoggingLevel.ERROR, 'Portwood: writeback error (req ' + requestId + '): ' + message);
        // ALSO to DocGen_Error_Log__c, not only to the signature audit trail.
        // Writeback failures used to land exclusively on
        // DocGen_Signature_Audit__c.Error_Message__c, so "check the Error Log"
        // genuinely did not find them and nothing said so. The audit row stays —
        // it is the tamper-evident record for that request — but the error log
        // is where someone debugging actually looks.
        DocGenErrorLogger.warn(
            'DocGenFieldWritebackService',
            'Form-field writeback',
            'Writeback did not complete: ' + message,
            null,
            String.valueOf(requestId)
        );
        DocGenErrorLogger.flush();
        try {
            DocGen_Signature_Audit__c errAudit = new DocGen_Signature_Audit__c();
            errAudit.Signature_Request__c = requestId;
            errAudit.Signer_Name__c = 'SYSTEM (writeback)';
            errAudit.Error_Message__c = message != null ? message.left(32768) : null;
            errAudit.Signed_Date__c = System.now();
            DocGenFlsGuard.assertCreateable(
                errAudit,
                new Set<String>{ 'Signature_Request__c', 'Signer_Name__c', 'Error_Message__c', 'Signed_Date__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation, DatabaseOperationsMustUseWithSharing */
            Database.insert(new List<DocGen_Signature_Audit__c>{ errAudit }, false, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Portwood: writeback audit log failed: ' + e.getMessage());
        }
    }
}
