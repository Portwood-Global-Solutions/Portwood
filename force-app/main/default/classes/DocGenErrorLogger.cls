// Inherited sharing: the logger only inserts its own rows and never queries, updates or deletes,
// so sharing does not change what it can do. It takes the caller's mode.
public inherited sharing class DocGenErrorLogger {
    @TestVisible
    private static Boolean forceFailureForTest = false;

    /**
     * log() writes one row per call. A loop that logs on every pass could reach the
     * 150-DML limit, and a LimitException cannot be caught here, so logging would break
     * the operation it records. After MAX_IMMEDIATE rows in a transaction, or when fewer
     * than dmlHeadroom DML statements are left, log() adds the entry to the warn() buffer
     * instead; the next flush() writes it with an occurrence count.
     */
    private static final Integer MAX_IMMEDIATE = 20;
    @TestVisible
    private static Integer dmlHeadroom = 10;
    private static Integer immediateCount = 0;

    public class Entry {
        public String severity = 'Error';
        public String context;
        public String operation;
        public Exception cause;
        public String message;
        public String additionalInfo;
        public Id templateId;
        public String recordId;
        public Id jobId;
        public String flowInterviewGuid;
    }

    /**
     * DEGRADATION BUFFER.
     *
     * The events worth recording most — an image that could not be resolved, a
     * chart that came back empty, a snapshot that fell back — happen INSIDE
     * per-row loops. Inserting one row per occurrence would spend the 150-DML
     * limit on diagnostics and break generation that currently works, so
     * warnings are buffered, de-duplicated and written in a single DML by
     * flush().
     *
     * Deduplicated by context+operation+message: 2,000 rows each skipping the
     * same broken image is ONE fact, and 2,000 identical log rows would bury it.
     * The occurrence count is kept and reported instead.
     */
    private static final Integer MAX_BUFFERED = 25;
    private static Map<String, Entry> buffered = new Map<String, Entry>();
    private static Map<String, Integer> bufferedCounts = new Map<String, Integer>();

    /**
     * Record a SUCCESSFUL-BUT-DEGRADED outcome: the operation continued with a
     * fallback, so the caller sees no error, but the document is not what the
     * author asked for. This is Portwood's characteristic failure — output that is
     * wrong rather than absent — and until now it left no trace at all.
     *
     * Never throws, never inserts on its own. Call flush() at the end of the
     * transaction to persist.
     */
    public static void warn(String context, String operation, String message, Id templateId, String recordId) {
        try {
            Entry e = new Entry();
            e.severity = 'Warning';
            e.context = context;
            e.operation = operation;
            e.message = message;
            e.templateId = templateId;
            e.recordId = recordId;
            buffer(e);
        } catch (Exception ignored) {
            // Diagnostics must never be able to break the thing they observe.
            String noop = ignored.getMessage(); // NOPMD UnusedLocalVariable
        }
    }

    /** Add an entry to the buffer, de-duplicated by severity, context, operation and message. */
    private static void buffer(Entry e) {
        String key = e.severity + '|' + e.context + '|' + e.operation + '|' + messageOf(e);
        if (bufferedCounts.containsKey(key)) {
            bufferedCounts.put(key, bufferedCounts.get(key) + 1);
            return;
        }
        if (buffered.size() >= MAX_BUFFERED) {
            return; // a pathological template must not turn into unbounded logging
        }
        buffered.put(key, e);
        bufferedCounts.put(key, 1);
    }

    public static void warn(String context, String operation, String message) {
        warn(context, operation, message, null, null);
    }

    /** Persist everything buffered this transaction. Safe to call more than once. */
    public static void flush() {
        try {
            if (buffered.isEmpty()) {
                return;
            }
            List<DocGen_Error_Log__c> rows = new List<DocGen_Error_Log__c>();
            for (String key : buffered.keySet()) {
                Entry e = buffered.get(key);
                Integer n = bufferedCounts.get(key);
                if (n != null && n > 1) {
                    // The count is the useful part: "1 image failed" and "every
                    // image failed" are different problems with the same message.
                    String counted = 'occurrences=' + n;
                    e.additionalInfo = String.isBlank(e.additionalInfo) ? counted : e.additionalInfo + '\n' + counted;
                }
                rows.add(buildRow(e));
            }
            buffered = new Map<String, Entry>();
            bufferedCounts = new Map<String, Integer>();
            // Security review (Checkmarx tasks 515, 516): system-mode insert on purpose. Log rows are
            // written for users who cannot create DocGen_Error_Log__c (DocGen_User, guest signers, Flows,
            // jobs), and its fields are read-only for everyone, so USER_MODE would silently drop every
            // log. buildRow sets a fixed field list from truncated values. Not DML in a loop: the whole
            // buffer goes in this one insert after the loop, and the buffer is then empty.
            /* code-analyzer-suppress ApexFlsViolation */
            Database.insert(rows, false, AccessLevel.SYSTEM_MODE); // partial success is fine
        } catch (Exception ignored) {
            String noop = ignored.getMessage(); // NOPMD UnusedLocalVariable
        }
    }

    @TestVisible
    private static Integer bufferedCount() {
        return buffered.size();
    }

    public static void log(String context, Exception cause) {
        Entry entry = new Entry();
        entry.context = context;
        entry.cause = cause;
        log(entry);
    }

    public static void logTemplatePickerFailure(Exception cause, String objectApiName, String recordId) {
        Entry entry = new Entry();
        entry.context = 'DocGenController';
        entry.operation = 'Load templates for runner';
        entry.cause = cause;
        entry.recordId = recordId;
        entry.additionalInfo = 'objectApiName=' + safeValue(objectApiName);
        log(entry);
    }

    public static void logBulkFlowFailure(Exception cause, Id templateId, String effectiveCondition, String jobLabel) {
        Entry entry = new Entry();
        entry.context = 'DocGenBulkFlowAction';
        entry.operation = 'Generate Bulk Documents';
        entry.cause = cause;
        entry.templateId = templateId;
        entry.additionalInfo =
            'jobLabel=' +
            safeValue(jobLabel) +
            '\ncondition=' +
            truncate(safeValue(effectiveCondition), 4000);
        log(entry);
    }

    public static void log(Entry entry) {
        try {
            if (forceFailureForTest) {
                throw new DocGenException('Forced logger failure');
            }
            if (entry == null) {
                return;
            }
            if (
                immediateCount >= MAX_IMMEDIATE ||
                Limits.getLimitDmlStatements() - Limits.getDmlStatements() <= dmlHeadroom
            ) {
                buffer(entry);
                return;
            }
            immediateCount++;
            // Security review (Checkmarx tasks 515, 517): system-mode insert on purpose, for the same
            // reason as flush(): most callers cannot create log rows, so USER_MODE would lose them.
            // One row per error is by design, but the cap above means a loop that logs can never
            // use more than MAX_IMMEDIATE DML statements or reach the DML limit.
            /* code-analyzer-suppress ApexFlsViolation */
            Database.insert(buildRow(entry), false, AccessLevel.SYSTEM_MODE);
        } catch (Exception ignored) {
            String noop = ignored.getMessage(); // NOPMD UnusedLocalVariable
        }
    }

    /** One place that maps an Entry onto the object, shared by log() and flush(). */
    private static DocGen_Error_Log__c buildRow(Entry entry) {
        Exception cause = entry.cause;
        String message = messageOf(entry);
        return new DocGen_Error_Log__c(
            Severity__c = normalizeSeverity(entry.severity),
            Context__c = truncate(entry.context, 255),
            Operation__c = truncate(entry.operation, 255),
            Exception_Type__c = truncate(simpleExceptionType(cause), 255),
            Message__c = truncate(message, 32768),
            Stack_Trace__c = truncate(cause == null ? null : cause.getStackTraceString(), 32768),
            Additional_Info__c = truncate(entry.additionalInfo, 32768),
            User_Id__c = truncate(String.valueOf(UserInfo.getUserId()), 18),
            Template_Id__c = truncate(idToString(entry.templateId), 18),
            Record_Id__c = truncate(entry.recordId, 18),
            Job_Id__c = truncate(idToString(entry.jobId), 18),
            Flow_Interview_Guid__c = truncate(entry.flowInterviewGuid, 255)
        );
    }

    private static String messageOf(Entry entry) {
        if (String.isNotBlank(entry.message)) {
            return entry.message;
        }
        return entry.cause == null ? null : entry.cause.getMessage();
    }

    private static String normalizeSeverity(String value) {
        if (value == 'Warning' || value == 'Info') {
            return value;
        }
        return 'Error';
    }

    private static String idToString(Id value) {
        return value == null ? null : String.valueOf(value);
    }

    private static String safeValue(String value) {
        return String.isBlank(value) ? '' : value;
    }

    private static String simpleExceptionType(Exception cause) {
        if (cause == null) {
            return null;
        }
        String typeName = cause.getTypeName();
        return typeName != null && typeName.contains('.') ? typeName.substringAfterLast('.') : typeName;
    }

    private static String truncate(String value, Integer maxLength) {
        if (value == null || maxLength == null || maxLength <= 0 || value.length() <= maxLength) {
            return value;
        }
        return value.substring(0, maxLength);
    }
}
