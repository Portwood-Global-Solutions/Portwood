/**
 * #778 — one signing field for the "Portwood: Send Record PDFs for Signature" Flow action.
 *
 * MUST stay a top-level class with a global no-arg constructor and @AuraEnabled members:
 * that is what lets a subscriber Flow create it as an Apex-Defined variable (see DocGenSigner).
 *
 * Positions are PDF points (72 per inch) measured from the bottom-left corner of the page.
 * A signer who is given no Signature field gets one at the bottom of the last page.
 */
global class DocGenSignatureField {
    global DocGenSignatureField() {
    }

    /** Which signer fills this field: 1 is the first signer in the Signers collection. */
    @AuraEnabled
    global Integer signerNumber;

    /** Signature (default), Initials, Date, Date Picker or Title. */
    @AuraEnabled
    global String fieldType;

    /** Optional. 1 is the first file; Page then counts within that file. Blank: Page counts across the whole document. */
    @AuraEnabled
    global Integer fileNumber;

    /** Optional. Page number; blank means the last page. */
    @AuraEnabled
    global Integer page;

    /** Distance from the left edge of the page, in points. */
    @AuraEnabled
    global Decimal x;

    /** Distance from the bottom edge of the page, in points. */
    @AuraEnabled
    global Decimal y;

    /** Optional width in points. Defaults by field type. */
    @AuraEnabled
    global Decimal width;

    /** Optional height in points. Defaults by field type. */
    @AuraEnabled
    global Decimal height;
}
