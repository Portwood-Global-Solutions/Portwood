/**
 * #596 — backs the template editor on a Portwood Template record page.
 *
 * The record page shows the full editor to people who can change the template and
 * a read-only summary to everyone else. Deciding that in the browser from object
 * permissions alone is not enough: DocGen_Template__c is Private, so a user can hold
 * Edit on the object and still not be able to edit THIS record. UserRecordAccess
 * answers for the record.
 *
 * Saving from the editor also writes a DocGen_Template_Version__c (every save is a
 * new version, same as the Command Hub), so a user who can update the template but
 * cannot create versions would fail on Save. They get the read-only view instead.
 */
public with sharing class DocGenTemplateRecordController {
    /**
     * What the running user may do with one template.
     *
     * @param templateId the DocGen_Template__c record shown on the page
     * @return canRead / canEdit flags; both false for a record the user cannot see
     */
    @AuraEnabled
    public static Map<String, Object> getTemplateAccess(Id templateId) {
        if (templateId == null) {
            throw new AuraHandledException('Template ID is required.');
        }
        if (templateId.getSObjectType() != DocGen_Template__c.sObjectType) {
            throw new AuraHandledException('That record is not a Portwood template.');
        }

        Boolean canRead = false;
        Boolean recordEditable = false;
        if (DocGen_Template__c.sObjectType.getDescribe().isAccessible()) {
            // UserRecordAccess has no field-level security of its own; it reports the
            // running user's sharing on the record, which is exactly the question.
            /* code-analyzer-suppress ApexCRUDViolation */
            List<UserRecordAccess> access = [
                SELECT RecordId, HasReadAccess, HasEditAccess
                FROM UserRecordAccess
                WHERE UserId = :UserInfo.getUserId() AND RecordId = :templateId
                LIMIT 1
            ];
            if (!access.isEmpty()) {
                canRead = access[0].HasReadAccess == true;
                recordEditable = access[0].HasEditAccess == true;
            }
        }

        Boolean canEdit =
            canRead &&
            recordEditable &&
            DocGen_Template__c.sObjectType.getDescribe().isUpdateable() &&
            DocGen_Template_Version__c.sObjectType.getDescribe().isCreateable();

        return new Map<String, Object>{ 'canRead' => canRead, 'canEdit' => canEdit };
    }
}
