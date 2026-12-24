@IsTest
private class DocGenPdfAttachmentsTest {
    /**
     * A Standard User holding DocGen_Admin. The namespaced package build gives the
     * running test user no access to new fields, and a permission set assigned
     * mid-test only applies inside System.runAs, so every test runs as this user.
     */
    private static User adminUser() {
        User u;
        // Setup DML (User, PermissionSetAssignment) runs in its own context to avoid MIXED_DML_OPERATION.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
            u = new User(
                Alias = 'dgpdfatt',
                Email = 'dgpdfatt@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'PdfAttachments',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                UserName = 'dgpdfatt_' + System.currentTimeMillis() + '@example.com.docgen'
            );
            insert u;
            PermissionSet ps = [SELECT Id FROM PermissionSet WHERE Name = 'DocGen_Admin' LIMIT 1];
            insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        }
        return u;
    }

    private static DocGen_Template__c template() {
        DocGen_Template__c record = new DocGen_Template__c(
            Name = 'PDF Attachment Test',
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert record;
        return record;
    }

    private static ContentVersion source(String name, Blob bytes) {
        ContentVersion file = new ContentVersion(Title = name, PathOnClient = name + '.pdf', VersionData = bytes);
        insert file;
        return [SELECT Id, ContentDocumentId FROM ContentVersion WHERE Id = :file.Id WITH USER_MODE];
    }

    private static Map<String, Object> entry(Id versionId, String placement) {
        return new Map<String, Object>{ 'versionId' => versionId, 'placement' => placement };
    }

    @IsTest
    static void readsSavedConfigurationAndUsesPinnedVersions() {
        System.runAs(adminUser()) {
            Id templateId = template().Id;
            ContentVersion cover = source('Cover', DocGenPdfMergeFixtures.classic());
            ContentVersion finalSheet = source('Back Sheet', DocGenPdfMergeFixtures.generation());
            String saved = DocGenController.saveTemplatePdfAttachments(
                templateId,
                JSON.serialize(
                    new List<Map<String, Object>>{ entry(finalSheet.Id, 'after'), entry(cover.Id, 'before') }
                )
            );
            System.assert(saved.contains('Back Sheet'));
            System.assertEquals(saved, DocGenController.getTemplatePdfAttachments(templateId));
            insert new ContentVersion(
                Title = 'New Cover Version',
                PathOnClient = 'Cover.pdf',
                ContentDocumentId = cover.ContentDocumentId,
                VersionData = DocGenPdfMergeFixtures.generation()
            );

            Test.startTest();
            Blob combined = DocGenPdfAttachments.includeInPdf(templateId, DocGenPdfMergeFixtures.generation());
            Test.stopTest();

            DocGenPdfDocument doc = new DocGenPdfDocument(combined);
            List<DocGenPdfDocument.Value> pages = doc.pageList;
            System.assertEquals(4, pages.size(), 'Original two-page cover, primary page, and back page');
            System.assertEquals(true, doc.resolve(pages[0]).entries.containsKey('Annots'));
            System.assertEquals(true, doc.resolve(pages[1]).entries.containsKey('Annots'));
            System.assertEquals(false, doc.resolve(pages[2]).entries.containsKey('Annots'));
            System.assertEquals(false, doc.resolve(pages[3]).entries.containsKey('Annots'));
        }
    }

    @IsTest
    static void rejectsDeletedAttachmentWithItsNameAndLeavesEmptyTemplateUnchanged() {
        System.runAs(adminUser()) {
            Id templateId = template().Id;
            ContentVersion cover = source('Expired Cover', DocGenPdfMergeFixtures.classic());
            Blob primary = DocGenPdfMergeFixtures.generation();
            System.assertEquals(primary, DocGenPdfAttachments.includeInPdf(templateId, primary));
            DocGenPdfAttachments.save(
                templateId,
                JSON.serialize(new List<Map<String, Object>>{ entry(cover.Id, 'before') })
            );
            delete new ContentDocument(Id = cover.ContentDocumentId);
            try {
                DocGenPdfAttachments.includeInPdf(templateId, primary);
                System.assert(false, 'A required missing file must prevent output');
            } catch (DocGenException e) {
                System.assert(e.getMessage().contains('Expired Cover'), e.getMessage());
                System.assert(e.getMessage().contains('missing or inaccessible'), e.getMessage());
            }
        }
    }

    /**
     * A Standard User whose only Portwood access is a customer-made permission set: read and
     * View All on DocGen_Template__c, but no access to Pdf_Attachments__c (the #555 upgrade case).
     */
    private static User userWithoutAttachmentField() {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' WITH USER_MODE LIMIT 1];
            String uniq = 'dgpdfup' + System.currentTimeMillis();
            u = new User(
                Alias = 'dgpdfup',
                Email = uniq + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'PdfAttachmentsUpgrade',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                UserName = uniq + '@example.com.docgen'
            );
            Database.insert(u, AccessLevel.SYSTEM_MODE);
            PermissionSet custom = new PermissionSet(Name = 'Pdf_Attachment_Upgrade_Test', Label = 'Upgrade Test');
            Database.insert(custom, AccessLevel.SYSTEM_MODE);
            Database.insert(
                new ObjectPermissions(
                    ParentId = custom.Id,
                    SobjectType = DocGen_Template__c.SObjectType.getDescribe().getName(),
                    PermissionsRead = true,
                    PermissionsViewAllRecords = true
                ),
                AccessLevel.SYSTEM_MODE
            );
            Database.insert(
                new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = custom.Id),
                AccessLevel.SYSTEM_MODE
            );
        }
        return u;
    }

    // Checkmarx task 563 (#555): generation reads the attachment setting in system mode, so a
    // user without access to Pdf_Attachments__c still gets the attached pages. The editor read
    // is USER_MODE, so the same user cannot read the setting there.
    @IsTest
    static void generationIncludesAttachmentsWithoutFieldAccessButEditorRefuses() {
        User upgradeUser = userWithoutAttachmentField();
        Id templateId;
        System.runAs(adminUser()) {
            templateId = template().Id;
            ContentVersion cover = source('Upgrade Cover', DocGenPdfMergeFixtures.classic());
            DocGenPdfAttachments.save(
                templateId,
                JSON.serialize(new List<Map<String, Object>>{ entry(cover.Id, 'before') })
            );
            // The user generating still needs access to each attached file.
            Database.insert(
                new ContentDocumentLink(
                    ContentDocumentId = cover.ContentDocumentId,
                    LinkedEntityId = upgradeUser.Id,
                    ShareType = 'V'
                ),
                AccessLevel.USER_MODE
            );
        }

        Boolean configured;
        Blob combined;
        String editorError;
        System.runAs(upgradeUser) {
            configured = DocGenPdfAttachments.isConfigured(templateId);
            Test.startTest();
            combined = DocGenPdfAttachments.includeInPdf(templateId, DocGenPdfMergeFixtures.generation());
            Test.stopTest();
            try {
                DocGenPdfAttachments.read(templateId);
            } catch (Exception e) {
                editorError = e.getMessage();
            }
        }

        System.assertEquals(true, configured, 'generation sees the attachment setting');
        System.assertEquals(
            3,
            new DocGenPdfDocument(combined).pageList.size(),
            'two-page cover before the one-page generated PDF'
        );
        System.assertNotEquals(null, editorError, 'the USER_MODE editor read is refused without field access');
    }
}
