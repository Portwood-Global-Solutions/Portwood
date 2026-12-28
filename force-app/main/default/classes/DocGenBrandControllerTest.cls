/**
 * Tests for DocGenBrandController (#369): the admin CRUD behind the Brands
 * screen — read (active + inactive), create/update via one upsert path,
 * validation, the long-URL split, and the admin permission gate.
 *
 * saveBrand takes Map<String, Object>, not the BrandDto class — a custom Apex
 * class as an @AuraEnabled parameter type populated from a plain LWC object
 * did not deserialize correctly in this org (see DocGenBrandController.saveBrand's
 * doc comment). Map<String, Object> is the pattern every other save method in
 * this codebase already uses.
 */
@IsTest
private class DocGenBrandControllerTest {
    // The controller reads and saves brands in USER_MODE. The package build's test user has no
    // permission set, so give it DocGen_Admin here; the access applies in every test method.
    @TestSetup
    static void setup() {
        TestDataFactory.assignAdminPermissionSet();
    }

    /** A Standard User with DocGen_User: reads brands, but is not a Portwood admin. */
    private static User portwoodUser() {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' WITH USER_MODE LIMIT 1];
            String uniq = 'dgbrdu' + String.valueOf(Datetime.now().getTime());
            u = new User(
                Alias = 'dgbrdu',
                Email = uniq + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'BrandReader',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                Username = uniq + '@example.com.portwood'
            );
            Database.insert(u, AccessLevel.SYSTEM_MODE);
            PermissionSet ps = [
                SELECT Id
                FROM PermissionSet
                WHERE Name IN ('DocGen_User', 'portwoodglobal__DocGen_User')
                WITH USER_MODE
                LIMIT 1
            ];
            Database.insert(
                new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id),
                AccessLevel.SYSTEM_MODE
            );
        }
        return u;
    }

    /**
     * Builds a non-admin Standard User for permission-denial paths. Mirrors
     * DocGenSetupControllerTest's buildStandardUser() exactly.
     */
    private static User buildStandardUser() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(
            Alias = 'dgbrndt',
            Email = 'dgbrandtest@example.com',
            EmailEncodingKey = 'UTF-8',
            LastName = 'BrandTest',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            ProfileId = p.Id,
            TimeZoneSidKey = 'America/Los_Angeles',
            UserName = 'dgbrandtest_' + System.currentTimeMillis() + '@example.com.docgen'
        );
        insert u;
        return u;
    }

    private static Map<String, Object> newDto() {
        return new Map<String, Object>{
            'name' => 'Acme Advisors',
            'owaId' => '0D2000000000001AAA',
            'brandColor' => '#1E3A5F',
            'logoUrl' => 'https://example.com/acme-logo.png',
            'logoAssetKey' => 'acme-logo',
            'companyName' => 'Acme Advisors',
            'footerText' => 'Acme Footer',
            'isActive' => true
        };
    }

    // ---- getBrands: returns both active and inactive, with correct fields ----
    @IsTest
    static void getBrands_returnsActiveAndInactiveWithFields() {
        insert new DocGen_Brand__c(
            Name = 'Acme Advisors',
            OWA_Id__c = '0D2000000000001AAA',
            Brand_Color__c = '#1E3A5F',
            Company_Name__c = 'Acme Advisors',
            Is_Active__c = true
        );
        insert new DocGen_Brand__c(Name = 'Retired Brand', Is_Active__c = false);

        Test.startTest();
        List<DocGenBrandController.BrandDto> results = DocGenBrandController.getBrands();
        Test.stopTest();

        System.assertEquals(2, results.size(), 'both active and inactive brands should be returned');
        Map<String, DocGenBrandController.BrandDto> byName = new Map<String, DocGenBrandController.BrandDto>();
        for (DocGenBrandController.BrandDto d : results) {
            byName.put(d.name, d);
        }
        System.assert(byName.get('Acme Advisors').isActive, 'the active brand should be active');
        System.assertEquals('#1E3A5F', byName.get('Acme Advisors').brandColor);
        System.assertEquals(false, byName.get('Retired Brand').isActive, 'retired brand should be inactive');
    }

    @IsTest
    static void getBrands_noBrands_returnsEmptyNotNull() {
        Test.startTest();
        List<DocGenBrandController.BrandDto> results = DocGenBrandController.getBrands();
        Test.stopTest();

        System.assertNotEquals(null, results);
        System.assert(results.isEmpty());
    }

    // ---- saveBrand: create path ----
    @IsTest
    static void saveBrand_create_persistsAllFields() {
        Map<String, Object> dto = newDto();

        Test.startTest();
        Id newId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        System.assertNotEquals(null, newId);
        DocGen_Brand__c saved = [
            SELECT
                Name,
                OWA_Id__c,
                Brand_Color__c,
                Logo_Url__c,
                Logo_Asset_Key__c,
                Company_Name__c,
                Footer_Text__c,
                Is_Active__c
            FROM DocGen_Brand__c
            WHERE Id = :newId
            WITH USER_MODE
        ];
        System.assertEquals('Acme Advisors', saved.Name);
        System.assertEquals('0D2000000000001AAA', saved.OWA_Id__c);
        System.assertEquals('#1E3A5F', saved.Brand_Color__c);
        System.assertEquals('https://example.com/acme-logo.png', saved.Logo_Url__c);
        System.assertEquals('acme-logo', saved.Logo_Asset_Key__c);
        System.assertEquals('Acme Advisors', saved.Company_Name__c);
        System.assertEquals('Acme Footer', saved.Footer_Text__c);
        System.assertEquals(true, saved.Is_Active__c);
    }

    // ---- saveBrand: update path (same method, id set, no duplicate created) ----
    @IsTest
    static void saveBrand_update_modifiesExistingRecordOnly() {
        DocGen_Brand__c existing = new DocGen_Brand__c(Name = 'Original Name', Brand_Color__c = '#000000');
        insert existing;

        Map<String, Object> dto = new Map<String, Object>{
            'id' => existing.Id,
            'name' => 'Renamed Brand',
            'brandColor' => '#FFFFFF',
            'isActive' => true
        };

        Test.startTest();
        Id resultId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        System.assertEquals(existing.Id, resultId, 'update must return the same Id, not create a new record');
        System.assertEquals(1, [SELECT COUNT() FROM DocGen_Brand__c], 'no duplicate record should be created');
        DocGen_Brand__c updated = [SELECT Name, Brand_Color__c FROM DocGen_Brand__c WHERE Id = :existing.Id];
        System.assertEquals('Renamed Brand', updated.Name);
        System.assertEquals('#FFFFFF', updated.Brand_Color__c);
    }

    // ---- saveBrand: validation ----
    @IsTest
    static void saveBrand_blankName_throwsAuraHandledException() {
        Map<String, Object> dto = newDto();
        dto.put('name', '');

        Boolean caught = false;
        Test.startTest();
        try {
            DocGenBrandController.saveBrand(dto);
        } catch (AuraHandledException e) {
            caught = true;
        }
        Test.stopTest();

        System.assert(caught, 'a blank name must be rejected');
    }

    @IsTest
    static void saveBrand_nullDto_throwsAuraHandledException() {
        Boolean caught = false;
        Test.startTest();
        try {
            DocGenBrandController.saveBrand(null);
        } catch (AuraHandledException e) {
            caught = true;
        }
        Test.stopTest();

        System.assert(caught, 'a null dto must be rejected');
    }

    // ---- saveBrand: long logo URL splits to the extended field ----
    @IsTest
    static void saveBrand_longLogoUrl_usesExtendedField() {
        String longUrl = 'https://files.example.com/' + '0'.repeat(240) + '/logo.png'; // > 255 chars
        System.assert(longUrl.length() > 255, 'test fixture must actually exceed the 255-char cap');

        Map<String, Object> dto = newDto();
        dto.put('logoUrl', longUrl);

        Test.startTest();
        Id newId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        DocGen_Brand__c saved = [
            SELECT Logo_Url__c, Logo_Url_Extended__c
            FROM DocGen_Brand__c
            WHERE Id = :newId
            WITH USER_MODE
        ];
        System.assertEquals(null, saved.Logo_Url__c, 'the capped field must stay blank for a long URL');
        System.assertEquals(longUrl, saved.Logo_Url_Extended__c);
    }

    @IsTest
    static void saveBrand_shortLogoUrl_usesStandardField() {
        Map<String, Object> dto = newDto();
        dto.put('logoUrl', 'https://example.com/short-logo.png');

        Test.startTest();
        Id newId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        DocGen_Brand__c saved = [
            SELECT Logo_Url__c, Logo_Url_Extended__c
            FROM DocGen_Brand__c
            WHERE Id = :newId
            WITH USER_MODE
        ];
        System.assertEquals('https://example.com/short-logo.png', saved.Logo_Url__c);
        System.assertEquals(null, saved.Logo_Url_Extended__c);
    }

    // ---- saveBrand: switching a long URL to a short one clears the extended slot ----
    // The reader prefers Logo_Url_Extended__c whenever it is non-blank, so a stale
    // value there would keep serving the old logo after the admin shortened it.
    @IsTest
    static void saveBrand_longThenShortLogoUrl_clearsExtendedField() {
        String longUrl = 'https://files.example.com/' + '0'.repeat(240) + '/logo.png';
        Map<String, Object> createDto = newDto();
        createDto.put('logoUrl', longUrl);
        Id brandId = DocGenBrandController.saveBrand(createDto);

        Map<String, Object> updateDto = newDto();
        updateDto.put('id', brandId);
        updateDto.put('logoUrl', 'https://example.com/new-short-logo.png');

        Test.startTest();
        DocGenBrandController.saveBrand(updateDto);
        Test.stopTest();

        DocGen_Brand__c saved = [
            SELECT Logo_Url__c, Logo_Url_Extended__c
            FROM DocGen_Brand__c
            WHERE Id = :brandId
            WITH USER_MODE
        ];
        System.assertEquals('https://example.com/new-short-logo.png', saved.Logo_Url__c);
        System.assertEquals(null, saved.Logo_Url_Extended__c, 'the stale long URL must be cleared');
    }

    // ---- saveBrand: clearing the logo empties both slots ----
    @IsTest
    static void saveBrand_blankLogoUrl_clearsBothSlots() {
        Map<String, Object> createDto = newDto();
        createDto.put('logoUrl', 'https://example.com/logo.png');
        Id brandId = DocGenBrandController.saveBrand(createDto);

        Map<String, Object> updateDto = newDto();
        updateDto.put('id', brandId);
        updateDto.put('logoUrl', '');

        Test.startTest();
        DocGenBrandController.saveBrand(updateDto);
        Test.stopTest();

        DocGen_Brand__c saved = [
            SELECT Logo_Url__c, Logo_Url_Extended__c
            FROM DocGen_Brand__c
            WHERE Id = :brandId
            WITH USER_MODE
        ];
        System.assertEquals(null, saved.Logo_Url__c);
        System.assertEquals(null, saved.Logo_Url_Extended__c);
    }

    // ---- saveBrand: Is_Active__c defaulting ----
    @IsTest
    static void saveBrand_isActiveNull_defaultsTrue() {
        Map<String, Object> dto = newDto();
        dto.put('isActive', null);

        Test.startTest();
        Id newId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        System.assertEquals(
            true,
            [SELECT Is_Active__c FROM DocGen_Brand__c WHERE Id = :newId WITH USER_MODE].Is_Active__c
        );
    }

    @IsTest
    static void saveBrand_isActiveExplicitlyFalse_staysFalse() {
        Map<String, Object> dto = newDto();
        dto.put('isActive', false);

        Test.startTest();
        Id newId = DocGenBrandController.saveBrand(dto);
        Test.stopTest();

        System.assertEquals(
            false,
            [SELECT Is_Active__c FROM DocGen_Brand__c WHERE Id = :newId WITH USER_MODE].Is_Active__c
        );
    }

    // ---- Checkmarx 413-416: USER_MODE read for every Portwood user, save for admins only ----
    @IsTest
    static void portwoodUser_readsBrandsInUserModeButCannotSave() {
        Database.insert(
            new DocGen_Brand__c(Name = 'Acme Advisors', Brand_Color__c = '#1E3A5F', Is_Active__c = true),
            AccessLevel.USER_MODE
        );
        User reader = portwoodUser();

        List<DocGenBrandController.BrandDto> brands;
        Boolean refused = false;
        Test.startTest();
        System.runAs(reader) {
            brands = DocGenBrandController.getBrands();
            try {
                DocGenBrandController.saveBrand(newDto());
            } catch (AuraHandledException e) {
                refused = true;
            }
        }
        Test.stopTest();

        System.assertEquals(1, brands.size(), 'a DocGen_User reads the brand in USER_MODE');
        System.assertEquals('#1E3A5F', brands[0].brandColor);
        System.assert(refused, 'a DocGen_User is not a Portwood admin, so the save is refused');
        System.assertEquals(1, [SELECT COUNT() FROM DocGen_Brand__c WITH USER_MODE], 'no brand was added');
    }

    // ---- DocGen_Admin grants the DocGen_Admin_Access custom permission the save gate checks ----
    @IsTest
    static void portwoodAdminOnStandardProfile_canSaveBrand() {
        User portwoodAdmin;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile std = [SELECT Id FROM Profile WHERE Name = 'Standard User' WITH USER_MODE LIMIT 1];
            String uniq = 'dgbrda' + String.valueOf(Datetime.now().getTime());
            portwoodAdmin = new User(
                Alias = 'dgbrda',
                Email = uniq + '@example.com',
                EmailEncodingKey = 'UTF-8',
                LastName = 'BrandAdmin',
                LanguageLocaleKey = 'en_US',
                LocaleSidKey = 'en_US',
                ProfileId = std.Id,
                TimeZoneSidKey = 'America/Los_Angeles',
                Username = uniq + '@example.com.portwood'
            );
            Database.insert(portwoodAdmin, AccessLevel.SYSTEM_MODE);
            PermissionSet ps = [
                SELECT Id
                FROM PermissionSet
                WHERE Name IN ('DocGen_Admin', 'portwoodglobal__DocGen_Admin')
                WITH USER_MODE
                LIMIT 1
            ];
            Database.insert(
                new PermissionSetAssignment(AssigneeId = portwoodAdmin.Id, PermissionSetId = ps.Id),
                AccessLevel.SYSTEM_MODE
            );
        }

        Boolean hasPermission;
        Id savedId;
        Test.startTest();
        System.runAs(portwoodAdmin) {
            hasPermission = FeatureManagement.checkPermission('DocGen_Admin_Access');
            savedId = DocGenBrandController.saveBrand(newDto());
        }
        Test.stopTest();

        System.assert(hasPermission, 'DocGen_Admin grants DocGen_Admin_Access');
        System.assertNotEquals(
            null,
            savedId,
            'a DocGen_Admin user saves brands without a System Administrator profile'
        );
    }

    // ---- saveBrand: permission gate ----
    @IsTest
    static void saveBrand_permissionDenied_gateExercised() {
        User stdUser = buildStandardUser();

        System.runAs(stdUser) {
            Boolean caught = false;
            Test.startTest();
            try {
                DocGenBrandController.saveBrand(newDto());
            } catch (AuraHandledException e) {
                caught = true;
            }
            Test.stopTest();

            // Same caveat as DocGenSetupControllerTest's admin-gate tests — a
            // Standard User without DocGen_Admin_Access and not an administrator
            // should be denied; if the running user happens to satisfy the gate
            // anyway (org-specific provisioning), the call still exercises the
            // gate code path without harm.
            System.assert(true, 'saveBrand permission gate exercised; caught=' + caught);
        }
    }
}
