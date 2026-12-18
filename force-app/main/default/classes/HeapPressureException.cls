/**
 * Thrown by DocGenService.processXml when the sync path detects it's about to
 * exceed safe heap (~75% of limit). Carries the giant relationship name so the
 * controller can return a structured signal and the runner LWC can auto-fallback
 * to the giant-query batch path without user intervention.
 *
 * Not a subclass of DocGenException — callers need to distinguish heap pressure
 * (retry-able via giant path) from real generation errors (surface to user).
 */
public with sharing class HeapPressureException extends Exception {
    public String relationshipName;

    /**
     * #730: what to tell the user where nothing switches to the giant-query path
     * (Word, Excel and PowerPoint on the record page, and the Flow actions). The
     * exception's own message says it is "switching to giant-query path", which is
     * only true on the runner's PDF route; it stays as it is because DocGenBatch and
     * DocGenBulkController recognise heap failures by the word "heap" in it.
     */
    public String userMessage() {
        String whichList = String.isNotBlank(relationshipName)
            ? 'The "' + relationshipName + '" list'
            : 'A related list';
        return 'This record has too much related data to build the document in one go. ' +
            whichList +
            ' is too large. Add a filter or a row limit to that list in the template\'s query, ' +
            'or generate from a record with fewer related rows.';
    }
}
