/**
 * A declined or cancelled signature request is closed: no save may sign it.
 *
 * Before this check, a signer who had already filled every placement could
 * decline, then call a finalize endpoint directly (skipping the signing page)
 * and turn the declined request back into an open, signed one. In a parallel
 * request, a second signer could do the same to a request another signer had
 * declined. These tests call each finalize endpoint the way a replayed guest
 * request would, and check the refusal and that nothing changed.
 */
@IsTest
private class DocGenSignatureClosedRequestTest {
    @TestSetup
    static void setup() {
        insert new Account(Name = 'Closed Request Co');
    }

    private static Id createTaggedTemplate() {
        DocGen_Template__c tmpl = new DocGen_Template__c(
            Name = 'Closed ' + Datetime.now().getTime(),
            Type__c = 'HTML',
            Output_Format__c = 'PDF',
            Base_Object_API__c = 'Account',
            Query_Config__c = 'Name'
        );
        insert tmpl;
        String body =
            '<html><body><h1>{Name}</h1>' +
            '<p>Signature: {@Signature_Member:1:Full}</p>' +
            '<p>Date: {@Signature_Member:2:Date}</p>' +
            '</body></html>';
        ContentVersion cv = new ContentVersion(
            Title = tmpl.Name + ' Body',
            PathOnClient = 'body.html',
            VersionData = Blob.valueOf(body),
            FirstPublishLocationId = tmpl.Id
        );
        insert cv;
        insert new DocGen_Template_Version__c(
            Template__c = tmpl.Id,
            Content_Version_Id__c = cv.Id,
            Is_Active__c = true
        );
        return tmpl.Id;
    }

    /** Sends a request; the Member signer has placements, the Witness (if any) has none. */
    private static List<DocGen_Signer__c> sendRequest(Boolean withWitness) {
        Id tplId = createTaggedTemplate();
        Account a = [SELECT Id FROM Account LIMIT 1];
        String signers =
            '[{"signerName":"Member One","signerEmail":"m1@example.com","roleName":"Member"}' +
            (withWitness ? ',{"signerName":"Witness Two","signerEmail":"w2@example.com","roleName":"Witness"}' : '') +
            ']';
        DocGenSignatureSenderController.createGuidedPdfSignatureRequest(tplId, a.Id, signers, 'Parallel', null);
        List<DocGen_Signer__c> rows = [
            SELECT Id, Secure_Token__c, Signature_Request__c, Role_Name__c
            FROM DocGen_Signer__c
            WHERE Signature_Request__r.Template__c = :tplId
            ORDER BY Sort_Order__c
        ];
        for (DocGen_Signer__c s : rows) {
            s.PIN_Verified_At__c = System.now();
        }
        update rows;
        return rows;
    }

    private static void signAllPlacements(Id signerId) {
        List<DocGen_Signature_Placement__c> plcs = [
            SELECT Id
            FROM DocGen_Signature_Placement__c
            WHERE Signer__c = :signerId
        ];
        for (DocGen_Signature_Placement__c p : plcs) {
            p.Status__c = 'Signed';
            p.Signed_Value__c = 'Member One';
            p.Signed_At__c = System.now();
        }
        update plcs;
    }

    private static void decline(DocGen_Signer__c signer) {
        Map<String, Object> res = DocGenSignatureController.declineSignature(
            signer.Secure_Token__c,
            'Not agreed',
            '1.2.3.4',
            'JUnit/1.0'
        );
        System.assertEquals(true, res.get('success'), 'Decline succeeds: ' + res);
    }

    private static String statusOf(Id signerId) {
        return [SELECT Status__c FROM DocGen_Signer__c WHERE Id = :signerId].Status__c;
    }

    private static String requestStatusOf(Id requestId) {
        return [SELECT Status__c FROM DocGen_Signature_Request__c WHERE Id = :requestId].Status__c;
    }

    private static String pdfBase64() {
        return EncodingUtil.base64Encode(Blob.valueOf('%PDF-1.4 composited test'));
    }

    @IsTest
    static void declinedSignerCannotFinalizeWithSaveSignature() {
        DocGen_Signer__c member = sendRequest(false)[0];
        signAllPlacements(member.Id);
        decline(member);

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.saveSignature(
                member.Secure_Token__c,
                'Member One',
                true,
                '1.2.3.4',
                'JUnit',
                '{}'
            );
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('You have declined this signature request.', message, 'Save is refused after a decline');
        System.assertEquals('Declined', statusOf(member.Id), 'Signer stays Declined');
        System.assertEquals('Declined', requestStatusOf(member.Signature_Request__c), 'Request stays Declined');
    }

    @IsTest
    static void otherSignerCannotReopenDeclinedRequest() {
        List<DocGen_Signer__c> rows = sendRequest(true);
        DocGen_Signer__c member = rows[0];
        DocGen_Signer__c witness = rows[1];
        decline(member);

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.saveSignature(
                witness.Secure_Token__c,
                'Witness Two',
                true,
                '1.2.3.4',
                'JUnit',
                '{}'
            );
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('This signature request is no longer active.', message, 'Second signer is refused');
        System.assertNotEquals('Signed', statusOf(witness.Id), 'Second signer is not marked Signed');
        System.assertEquals('Declined', requestStatusOf(witness.Signature_Request__c), 'Request stays Declined');
    }

    @IsTest
    static void cancelledRequestCannotBeSigned() {
        DocGen_Signer__c member = sendRequest(false)[0];
        signAllPlacements(member.Id);
        // Revoke wipes tokens; set the statuses directly so the token still resolves
        // and the status check itself is what refuses the save.
        update new DocGen_Signature_Request__c(Id = member.Signature_Request__c, Status__c = 'Cancelled');
        update new DocGen_Signer__c(Id = member.Id, Status__c = 'Cancelled');

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.saveSignature(
                member.Secure_Token__c,
                'Member One',
                true,
                '1.2.3.4',
                'JUnit',
                '{}'
            );
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('This signature request is no longer active.', message, 'Cancelled request is refused');
        System.assertEquals('Cancelled', requestStatusOf(member.Signature_Request__c), 'Request stays Cancelled');
    }

    @IsTest
    static void declinedRequestBlocksPlacementSigning() {
        DocGen_Signer__c member = sendRequest(false)[0];
        DocGen_Signature_Placement__c plc = [
            SELECT Id
            FROM DocGen_Signature_Placement__c
            WHERE Signer__c = :member.Id AND Placement_Type__c = 'Full'
            LIMIT 1
        ];
        decline(member);

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.signPlacement(member.Secure_Token__c, plc.Id, 'Member One');
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('You have declined this signature request.', message, 'Placement signing is refused');
        System.assertEquals(
            'Pending',
            [SELECT Status__c FROM DocGen_Signature_Placement__c WHERE Id = :plc.Id].Status__c,
            'Placement stays Pending'
        );
    }

    @IsTest
    static void declinedRequestBlocksCompositedSave() {
        DocGen_Signer__c member = sendRequest(false)[0];
        signAllPlacements(member.Id);
        decline(member);

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.saveCompositedSignedPdf(
                member.Secure_Token__c,
                pdfBase64(),
                true,
                '1.2.3.4',
                'JUnit',
                '{}'
            );
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('You have declined this signature request.', message, 'Composited save is refused');
        System.assertEquals('Declined', requestStatusOf(member.Signature_Request__c), 'Request stays Declined');
    }

    @IsTest
    static void declinedRequestBlocksPdfSignatureSave() {
        DocGen_Signer__c member = sendRequest(false)[0];
        signAllPlacements(member.Id);
        decline(member);

        Test.startTest();
        String message;
        try {
            DocGenSignatureController.savePdfSignature(
                member.Secure_Token__c,
                'Member One',
                true,
                '1.2.3.4',
                'JUnit',
                '{}'
            );
        } catch (AuraHandledException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals('You have declined this signature request.', message, 'PDF signature save is refused');
        System.assertEquals('Declined', requestStatusOf(member.Signature_Request__c), 'Request stays Declined');
    }

    @IsTest
    static void openRequestStillSigns() {
        DocGen_Signer__c member = sendRequest(false)[0];
        signAllPlacements(member.Id);

        Test.startTest();
        DocGenSignatureController.SaveSignatureResult res = DocGenSignatureController.saveSignature(
            member.Secure_Token__c,
            'Member One',
            true,
            '1.2.3.4',
            'JUnit',
            '{}'
        );
        Test.stopTest();

        System.assertEquals(true, res.success, 'An open request still signs: ' + res.message);
        System.assertEquals('Signed', statusOf(member.Id), 'Signer is Signed');
    }
}
