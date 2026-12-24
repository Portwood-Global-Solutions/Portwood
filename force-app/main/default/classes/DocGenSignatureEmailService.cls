/**
 * Sends Portwood signature-flow emails. As of #193 all message rendering is
 * delegated to DocGenEmailTemplateService (record-driven, admin-brandable,
 * built-in-default fallback). This class keeps the send-side concerns:
 * recipient/OWA/reply-to wiring, sequential-signing logic, delivery-status
 * write-back, and best-effort error logging.
 */
// Security review (Checkmarx 566): the class follows its caller's sharing. Only the
// private RequestStore below runs without sharing, for the request-scoped reads and
// the Email_Status__c write that the guest signer (saveCompositedSignedPdf) and the
// Automated Process user (DocGenSignaturePdfTrigger) need: neither can see
// DocGen_Signature_Request__c through sharing, so a with sharing read returns no rows
// and the emails silently fail. The capability there is the validated signing token
// upstream, or the platform event, not record sharing.
public inherited sharing class DocGenSignatureEmailService {
    private static final RequestStore STORE = new RequestStore();

    /**
     * Data wrapper for each signer email to send.
     */
    public class SignerEmail {
        public String signerName;
        public String signerEmail;
        public String roleName;
        public String signatureUrl;
        public Id contactId;

        public SignerEmail(String signerName, String signerEmail, String roleName, String signatureUrl, Id contactId) {
            this.signerName = signerName;
            this.signerEmail = signerEmail;
            this.roleName = roleName;
            this.signatureUrl = signatureUrl;
            this.contactId = contactId;
        }
    }

    // =========================================================================
    // Signer request / reminder emails (T1 / T2)
    // =========================================================================

    public static void sendSignatureRequestEmails(List<SignerEmail> signers, String documentTitle) {
        sendSignatureRequestEmails(signers, documentTitle, null, null);
    }

    public static void sendSignatureRequestEmails(List<SignerEmail> signers, String documentTitle, Id requestId) {
        sendSignatureRequestEmails(signers, documentTitle, requestId, null);
    }

    /**
     * Sends signature request emails. messageOverride (optional) replaces the
     * {Message} token for this send only — the send-time custom message — and
     * never touches the branded chrome or the signing button.
     */
    public static void sendSignatureRequestEmails(
        List<SignerEmail> signers,
        String documentTitle,
        Id requestId,
        String messageOverride
    ) {
        sendSignatureRequestEmails(signers, documentTitle, requestId, messageOverride, null);
    }

    /**
     * Adds an optional per-send subjectOverride (merge-token aware) on top of the
     * messageOverride — the send-time "subject + message" customization.
     */
    public static void sendSignatureRequestEmails(
        List<SignerEmail> signers,
        String documentTitle,
        Id requestId,
        String messageOverride,
        String subjectOverride
    ) {
        sendRequestLikeEmails(
            signers,
            documentTitle,
            requestId,
            messageOverride,
            DocGenEmailTemplateService.TYPE_REQUEST,
            subjectOverride
        );
    }

    /** Reminder variant — same recipients/branding, the reminder template. */
    public static void sendSignatureReminderEmails(List<SignerEmail> signers, String documentTitle, Id requestId) {
        sendRequestLikeEmails(signers, documentTitle, requestId, null, DocGenEmailTemplateService.TYPE_REMINDER, null);
    }

    /**
     * #208 — the request's document template's Default_Email_Message__c, or null.
     * FLS-guard + SYSTEM_MODE (internal config read; USER_MODE on a new packaged
     * field breaks the namespaced build and guest senders lack template read).
     */
    @TestVisible
    private static String templateDefaultMessage(Id requestId) {
        if (requestId == null) {
            return null;
        }
        List<DocGen_Signature_Request__c> reqs = STORE.templateDefaults(requestId);
        if (reqs.isEmpty() || reqs[0].Template__c == null) {
            return null;
        }
        return reqs[0].Template__r.Default_Email_Message__c;
    }

    /**
     * The request's stamped Expires_At__c, or null (legacy request / no requestId).
     * FLS-guard + SYSTEM_MODE (internal config read; USER_MODE on a new packaged
     * field breaks the namespaced build and guest senders lack request read).
     */
    private static Datetime requestExpiresAt(Id requestId) {
        if (requestId == null) {
            return null;
        }
        List<DocGen_Signature_Request__c> reqs = STORE.expiry(requestId);
        return reqs.isEmpty() ? null : reqs[0].Expires_At__c;
    }

    // Internal previews never deliver invitations, reminders, or completion notices.
    private static Boolean isInternalPreview(Id requestId) {
        if (requestId == null)
            return false;
        List<DocGen_Signature_Request__c> rows = STORE.previewFlag(requestId);
        return !rows.isEmpty() && rows[0].PDF_Internal_Preview__c == true;
    }

    private static void sendRequestLikeEmails(
        List<SignerEmail> signers,
        String documentTitle,
        Id requestId,
        String messageOverride,
        String templateType,
        String subjectOverride
    ) {
        if (signers == null || signers.isEmpty() || isInternalPreview(requestId)) {
            return;
        }

        DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
        // #369 — the request's template's Brand, if any, supplies its own OWA
        // ahead of the org default; getBrand() already excludes inactive brands.
        Id brandId = DocGenBrandResolver.resolveBrandForRequest(requestId);
        DocGen_Brand__c activeBrand = DocGenBrandResolver.getBrand(brandId);
        String owaId = (activeBrand != null && String.isNotBlank(activeBrand.OWA_Id__c))
            ? activeBrand.OWA_Id__c
            : (settings == null ? null : settings.Signature_OWA_Id__c);
        // OWA is required for signature emails — guest users cannot send without one,
        // and consistent branding requires all emails come from the same address.
        if (String.isBlank(owaId)) {
            String errMsg = 'Emails not sent — no Org-Wide Email Address configured. Set one in Portwood > Signatures settings.';
            System.debug(LoggingLevel.ERROR, 'Portwood: ' + errMsg);
            updateEmailStatus(requestId, errMsg);
            return;
        }

        // Sender identity for the {SenderName} token and Reply-To. Resolve from the
        // request CREATOR, not UserInfo — this method also runs from
        // DocGenSignaturePdfTrigger as the Automated Process user (sequential signing,
        // #379), whose non-routable noreply@<orgId> address makes Messaging.sendEmail
        // reject the whole message on Reply-To. The running user is only the fallback
        // when there is no request context (or the creator has no email).
        String senderName = UserInfo.getName();
        String senderEmail = UserInfo.getUserEmail();
        if (requestId != null) {
            try {
                User creator = STORE.user(STORE.creatorOf(requestId).CreatedById);
                if (String.isNotBlank(creator.Email)) {
                    senderName = creator.Name;
                    senderEmail = creator.Email;
                }
            } catch (Exception resolveEx) {
                System.debug(
                    LoggingLevel.WARN,
                    'Portwood: could not resolve request creator for Reply-To: ' + resolveEx.getMessage()
                );
            }
        }
        // {ExpirationHours} reflects the request's actual signing window (stamped
        // Expires_At__c, or the legacy 48h when no requestId / no stamp).
        String expirationHours = String.valueOf(DocGenSignatureExpiry.effectiveHours(requestExpiresAt(requestId)));

        String defaultMessage = DocGenEmailTemplateService.defaultMessage(templateType);
        // #208 — when the sender supplied no message, a Default_Email_Message__c on
        // the request's document template beats the generic type default. A send-time
        // override (handled inside render) still wins over both.
        if (String.isBlank(messageOverride)) {
            String tplDefault = templateDefaultMessage(requestId);
            if (String.isNotBlank(tplDefault)) {
                defaultMessage = tplDefault;
            }
        }

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        for (SignerEmail signer : signers) {
            Map<String, String> tokens = new Map<String, String>{
                'SignerName' => signer.signerName,
                'SignerEmail' => signer.signerEmail,
                'RoleName' => signer.roleName,
                'DocumentTitle' => documentTitle,
                'SenderName' => senderName,
                'SignatureUrl' => signer.signatureUrl,
                'ExpirationHours' => expirationHours,
                'Message' => defaultMessage
            };
            DocGenEmailTemplateService.RenderedEmail rendered = DocGenEmailTemplateService.render(
                templateType,
                tokens,
                messageOverride,
                brandId
            );

            String subject = String.isNotBlank(subjectOverride)
                ? DocGenEmailTemplateService.renderSubject(subjectOverride, tokens)
                : rendered.subject;

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setSubject(subject);
            email.setHtmlBody(rendered.htmlBody);
            if (String.isNotBlank(rendered.plainBody)) {
                email.setPlainTextBody(rendered.plainBody);
            }
            email.setSaveAsActivity(false);
            email.setOrgWideEmailAddressId(owaId);

            // Reply-to the creating user so signer replies reach a human, not the OWA.
            // Never set a non-routable noreply@<orgId> address (the Automated Process
            // user's, when this runs from the platform-event trigger) — Messaging.sendEmail
            // rejects the whole message with INVALID_EMAIL_ADDRESS (#379).
            if (String.isNotBlank(senderEmail) && !senderEmail.startsWithIgnoreCase('noreply@')) {
                email.setReplyTo(senderEmail);
            }

            // Use Contact as recipient if available (enables activity tracking).
            if (signer.contactId != null) {
                email.setTargetObjectId(signer.contactId);
                email.setTreatTargetObjectAsRecipient(true);
            } else {
                email.setToAddresses(new List<String>{ signer.signerEmail });
            }

            emails.add(email);
        }

        if (!emails.isEmpty()) {
            // Security review (Checkmarx 565): recipients are this request's own signers, set
            // when the request was created; the body is the admin's email template with merge
            // values escaped; mail goes only through a configured Org-Wide Email Address and
            // never for internal previews. Internal senders are checked by the calling
            // controllers; guest and Automated Process sends are authorised by the validated
            // signing token or the platform event, not by a Portwood permission.
            List<Messaging.SendEmailResult> results = Messaging.sendEmail(emails, false);
            List<String> statusParts = new List<String>();
            Boolean anyFailed = false;
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    statusParts.add(signers[i].signerEmail + ': Sent');
                } else {
                    anyFailed = true;
                    for (Messaging.SendEmailError err : results[i].getErrors()) {
                        String errDetail = err.getMessage() + ' (code: ' + err.getStatusCode() + ')';
                        statusParts.add(signers[i].signerEmail + ': FAILED — ' + errDetail);
                        System.debug(
                            LoggingLevel.ERROR,
                            'Portwood: Signature email failed for ' + signers[i].signerEmail + ': ' + errDetail
                        );
                    }
                }
            }
            String statusMsg = String.join(statusParts, '\n');
            if (anyFailed) {
                statusMsg =
                    'EMAIL DELIVERY ERRORS\n' +
                    statusMsg +
                    '\n\nCheck: (1) Org-Wide Email Address is set to "All Profiles" (2) Email Deliverability is "All Email" (3) Daily email limit not exceeded';
            }
            updateEmailStatus(requestId, statusMsg);
        }
    }

    // =========================================================================
    // Sender Notifications (T4 / T5 / T6)
    // =========================================================================

    /** Notifies the sender that a signer has completed their signature. */
    public static void sendSignerCompletedNotification(Id requestId, DocGen_Signer__c signer) {
        sendSenderNotification(
            requestId,
            DocGenEmailTemplateService.TYPE_SIGNER_COMPLETED,
            new Map<String, String>{
                'SignerName' => signer.Signer_Name__c,
                'RoleName' => signer.Role_Name__c,
                'RequestId' => String.valueOf(requestId)
            }
        );
    }

    /** Notifies the sender that all signers have completed. */
    public static void sendAllSignedNotification(Id requestId) {
        sendAllSignedNotification(requestId, null, null);
    }

    /**
     * All-signed sender notification with the finalized PDF attached. signedPdf
     * null (or over the attachment cap) sends the plain notification.
     */
    public static void sendAllSignedNotification(Id requestId, Blob signedPdf, String fileName) {
        sendSenderNotification(
            requestId,
            DocGenEmailTemplateService.TYPE_ALL_SIGNED,
            new Map<String, String>{ 'RequestId' => String.valueOf(requestId) },
            buildPdfAttachment(signedPdf, fileName)
        );
    }

    // Revoke path only (internal sender): a file the sender cannot see, or a value that is
    // not a ContentVersion Id, reads as "Document".
    @TestVisible
    private static String getDocumentTitle(String sourceDocumentId) {
        Id contentVersionId;
        try {
            contentVersionId = String.isBlank(sourceDocumentId) ? null : Id.valueOf(sourceDocumentId);
        } catch (StringException e) {
            contentVersionId = null;
        }
        if (contentVersionId == null || contentVersionId.getSobjectType() != ContentVersion.sObjectType)
            return 'Document';
        List<ContentVersion> cvs = [
            SELECT Title
            FROM ContentVersion
            WHERE Id = :contentVersionId
            WITH USER_MODE
            LIMIT 1
        ];
        return !cvs.isEmpty() && String.isNotBlank(cvs[0].Title) ? cvs[0].Title : 'Document';
    }
    /**
     * Notifies every signer who had not signed when the request was revoked. Called only
     * from the @AuraEnabled cancelSignatureRequest, so it runs as the internal sender and
     * its reads use USER_MODE (Checkmarx 567-569).
     */
    public static void sendSignerRevokedEmails(Id requestId) {
        if (isInternalPreview(requestId)) {
            return;
        }
        try {
            List<DocGen_Signature_Request__c> reqs = [
                SELECT
                    Id,
                    Template__r.Name,
                    Source_Document_Id__c,
                    CreatedById,
                    (
                        SELECT Signer_Name__c, Signer_Email__c, Role_Name__c
                        FROM Signers__r
                        WHERE Status__c != 'Signed'
                    )
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH USER_MODE
                LIMIT 1
            ];
            if (reqs.isEmpty() || reqs[0].Signers__r == null || reqs[0].Signers__r.isEmpty()) {
                return;
            }
            DocGen_Signature_Request__c req = reqs[0];

            DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
            Id brandId = DocGenBrandResolver.resolveBrandForRequest(requestId);
            DocGen_Brand__c activeBrand = DocGenBrandResolver.getBrand(brandId);
            String owaId = (activeBrand != null && String.isNotBlank(activeBrand.OWA_Id__c))
                ? activeBrand.OWA_Id__c
                : (settings == null ? null : settings.Signature_OWA_Id__c);
            if (String.isBlank(owaId)) {
                updateEmailStatus(requestId, 'Revocation emails not sent — no Org-Wide Email Address configured.');
                return;
            }

            String senderName = UserInfo.getName();
            String senderEmail = UserInfo.getUserEmail();
            List<User> creators = [SELECT Name, Email FROM User WHERE Id = :req.CreatedById WITH USER_MODE LIMIT 1];
            if (!creators.isEmpty() && String.isNotBlank(creators[0].Name))
                senderName = creators[0].Name;
            if (!creators.isEmpty() && String.isNotBlank(creators[0].Email))
                senderEmail = creators[0].Email;

            // No template (an uploaded PDF request): use the source file's title.
            String documentTitle = req.Template__r != null ? req.Template__r.Name : null;
            if (String.isBlank(documentTitle)) {
                documentTitle = getDocumentTitle(req.Source_Document_Id__c);
            }

            List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
            for (DocGen_Signer__c signer : req.Signers__r) {
                if (String.isBlank(signer.Signer_Email__c))
                    continue;
                DocGenEmailTemplateService.RenderedEmail rendered = DocGenEmailTemplateService.render(
                    DocGenEmailTemplateService.TYPE_REVOKED,
                    new Map<String, String>{
                        'SignerName' => signer.Signer_Name__c,
                        'SenderName' => senderName,
                        'DocumentTitle' => documentTitle,
                        'RoleName' => signer.Role_Name__c,
                        'RequestId' => String.valueOf(requestId),
                        'Message' => 'This signature request has been revoked. No further action is required.'
                    },
                    null,
                    brandId
                );
                Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
                email.setToAddresses(new List<String>{ signer.Signer_Email__c });
                email.setSubject(rendered.subject);
                email.setHtmlBody(rendered.htmlBody);
                if (String.isNotBlank(rendered.plainBody))
                    email.setPlainTextBody(rendered.plainBody);
                email.setSaveAsActivity(false);
                email.setOrgWideEmailAddressId(owaId);
                if (String.isNotBlank(senderEmail) && !senderEmail.startsWithIgnoreCase('noreply@')) {
                    email.setReplyTo(senderEmail);
                }
                emails.add(email);
            }
            if (!emails.isEmpty())
                Messaging.sendEmail(emails, false);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: signer revocation emails failed: ' + e.getMessage());
            logSignatureEmailFailure('sendSignerRevokedEmails', requestId, e);
        }
    }
    /** Notifies the sender that a signer has declined. */
    public static void sendDeclineNotification(Id requestId, DocGen_Signer__c signer, String reason) {
        sendSenderNotification(
            requestId,
            DocGenEmailTemplateService.TYPE_DECLINED,
            new Map<String, String>{
                'SignerName' => signer.Signer_Name__c,
                'RoleName' => signer.Role_Name__c,
                'RequestId' => String.valueOf(requestId),
                'Message' => String.isNotBlank(reason) ? ('Reason: ' + reason) : ''
            }
        );
    }

    /**
     * Sends a notification email to the user who created the signature request,
     * rendered from the template for the given type.
     */
    private static void sendSenderNotification(Id requestId, String templateType, Map<String, String> tokens) {
        sendSenderNotification(requestId, templateType, tokens, null);
    }

    private static void sendSenderNotification(
        Id requestId,
        String templateType,
        Map<String, String> tokens,
        Messaging.EmailFileAttachment attachment
    ) {
        if (isInternalPreview(requestId))
            return;
        try {
            User sender = STORE.user(STORE.creatorOf(requestId).CreatedById);
            if (String.isBlank(sender.Email)) {
                return;
            }

            // #369 — the request's template's Brand, if any, supplies its own
            // identity/OWA ahead of the org default.
            Id brandId = DocGenBrandResolver.resolveBrandForRequest(requestId);
            DocGen_Brand__c activeBrand = DocGenBrandResolver.getBrand(brandId);
            DocGenEmailTemplateService.RenderedEmail rendered = DocGenEmailTemplateService.render(
                templateType,
                tokens,
                null,
                brandId
            );

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setToAddresses(new List<String>{ sender.Email });
            email.setSubject(rendered.subject);
            email.setHtmlBody(rendered.htmlBody);
            if (String.isNotBlank(rendered.plainBody)) {
                email.setPlainTextBody(rendered.plainBody);
            }
            email.setSaveAsActivity(false);
            if (attachment != null) {
                email.setFileAttachments(new List<Messaging.EmailFileAttachment>{ attachment });
            }

            DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
            String owaId = (activeBrand != null && String.isNotBlank(activeBrand.OWA_Id__c))
                ? activeBrand.OWA_Id__c
                : (settings == null ? null : settings.Signature_OWA_Id__c);
            if (String.isNotBlank(owaId)) {
                email.setOrgWideEmailAddressId(owaId);
            }

            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ email }, false);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: Sender notification failed: ' + e.getMessage());
            logSignatureEmailFailure('sendSenderNotification', requestId, e);
        }
    }

    // =========================================================================
    // Signer completion confirmation (T7)
    // =========================================================================

    /**
     * Sends a completion confirmation to the SIGNERS themselves once everyone has
     * signed. Branded like the request email. Best-effort: a missing OWA or a send
     * error is surfaced to Email_Status__c / the error log, never thrown, so it
     * can't block the finalize that calls it.
     */
    public static void sendSignerCompletionEmails(Id requestId) {
        sendSignerCompletionEmails(requestId, null, null);
    }

    /**
     * Completion confirmation with the finalized PDF attached. One attachment
     * instance is reused across every signer's message (the Blob rides along by
     * reference — no per-recipient heap copies). signedPdf null (or over the
     * attachment cap) sends the plain confirmation.
     */
    public static void sendSignerCompletionEmails(Id requestId, Blob signedPdf, String fileName) {
        if (isInternalPreview(requestId))
            return;
        Messaging.EmailFileAttachment attachment = buildPdfAttachment(signedPdf, fileName);
        try {
            DocGen_Signature_Request__c req = STORE.completionRequest(requestId);
            if (req.Signers__r == null || req.Signers__r.isEmpty()) {
                return;
            }

            // #369 — the request's template's Brand, if any, supplies its own
            // identity/OWA ahead of the org default.
            Id brandId = DocGenBrandResolver.resolveBrandForRequest(requestId);
            DocGen_Brand__c activeBrand = DocGenBrandResolver.getBrand(brandId);
            DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
            String owaId = (activeBrand != null && String.isNotBlank(activeBrand.OWA_Id__c))
                ? activeBrand.OWA_Id__c
                : (settings == null ? null : settings.Signature_OWA_Id__c);
            if (String.isBlank(owaId)) {
                // Guest/async sends require an OWA; surface the reason instead of failing silently.
                updateEmailStatus(
                    requestId,
                    'Signer completion emails not sent — no Org-Wide Email Address configured. Set one in Portwood > Signatures settings.'
                );
                return;
            }

            // Resolve a friendly document name (best-effort, guarded).
            String docTitle = 'your document';
            if (req.Template__c != null) {
                List<DocGen_Template__c> tpls = STORE.templateName(req.Template__c);
                if (!tpls.isEmpty() && String.isNotBlank(tpls[0].Name)) {
                    docTitle = tpls[0].Name;
                }
            }

            List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
            for (DocGen_Signer__c s : req.Signers__r) {
                if (String.isBlank(s.Signer_Email__c)) {
                    continue;
                }
                DocGenEmailTemplateService.RenderedEmail rendered = DocGenEmailTemplateService.render(
                    DocGenEmailTemplateService.TYPE_COMPLETION,
                    new Map<String, String>{ 'SignerName' => s.Signer_Name__c, 'DocumentTitle' => docTitle },
                    null,
                    brandId
                );
                Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
                email.setToAddresses(new List<String>{ s.Signer_Email__c });
                email.setSubject(rendered.subject);
                email.setHtmlBody(rendered.htmlBody);
                if (String.isNotBlank(rendered.plainBody)) {
                    email.setPlainTextBody(rendered.plainBody);
                }
                email.setSaveAsActivity(false);
                email.setOrgWideEmailAddressId(owaId);
                if (attachment != null) {
                    email.setFileAttachments(new List<Messaging.EmailFileAttachment>{ attachment });
                }
                emails.add(email);
            }
            if (!emails.isEmpty()) {
                Messaging.sendEmail(emails, false);
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: Signer completion emails failed: ' + e.getMessage());
            logSignatureEmailFailure('sendSignerCompletionEmails', requestId, e);
        }
    }

    /**
     * Shared PDF attachment for completion emails. Returns null when there is no
     * PDF or it exceeds the email attachment cap (the notification still goes out
     * plain — the signed document is always on the related record regardless).
     */
    private static final Integer MAX_ATTACHMENT_BYTES = 20 * 1024 * 1024;

    private static Messaging.EmailFileAttachment buildPdfAttachment(Blob pdf, String fileName) {
        if (pdf == null) {
            return null;
        }
        if (pdf.size() > MAX_ATTACHMENT_BYTES) {
            System.debug(
                LoggingLevel.WARN,
                'Portwood: signed PDF (' + pdf.size() + ' bytes) exceeds the email attachment cap — sending without it.'
            );
            return null;
        }
        Messaging.EmailFileAttachment att = new Messaging.EmailFileAttachment();
        String name = String.isNotBlank(fileName) ? fileName : 'Signed Document';
        att.setFileName(name.endsWith('.pdf') ? name : name + '.pdf');
        att.setContentType('application/pdf');
        att.setBody(pdf);
        return att;
    }

    // =========================================================================
    // Shared helpers
    // =========================================================================

    /**
     * Records a swallowed signature-email failure to DocGen_Error_Log__c so admins can
     * see it on the Error Log tab instead of only in a debug log. Best-effort.
     */
    private static void logSignatureEmailFailure(String operation, Id requestId, Exception cause) {
        DocGenErrorLogger.Entry entry = new DocGenErrorLogger.Entry();
        entry.severity = 'Warning';
        entry.context = 'Signature Email';
        entry.operation = operation;
        entry.recordId = requestId == null ? null : String.valueOf(requestId);
        entry.cause = cause;
        DocGenErrorLogger.log(entry);
    }

    /**
     * Updates the Email_Status__c field on a signature request with delivery status.
     * Helps admins diagnose email delivery issues without checking debug logs.
     */
    private static void updateEmailStatus(Id requestId, String status) {
        if (requestId == null || String.isBlank(status)) {
            return;
        }
        try {
            DocGen_Signature_Request__c req = new DocGen_Signature_Request__c(Id = requestId);
            req.Email_Status__c = status.left(1000);
            STORE.writeEmailStatus(req);
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Portwood: Could not update email status: ' + e.getMessage());
        }
    }

    // Security review (Checkmarx 566, 570, 571, 572, 573): the only without sharing code in
    // this class. These emails are also sent in the guest signer's transaction and as the
    // Automated Process user (platform-event trigger), who cannot see the request through
    // sharing and hold no Portwood permission set. Each method reads or writes by one
    // request, template or user Id that the caller already holds; nothing here takes a
    // filter from user input. The status write sets only Email_Status__c on that request,
    // once per Messaging.sendEmail call (at most 10 per transaction), after the signer loop.
    private without sharing class RequestStore {
        List<DocGen_Signature_Request__c> templateDefaults(Id requestId) {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Template__c' }
            );
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Template__c.sObjectType,
                new Set<String>{ 'Default_Email_Message__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT Template__c, Template__r.Default_Email_Message__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }

        List<DocGen_Signature_Request__c> expiry(Id requestId) {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Expires_At__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT Expires_At__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }

        List<DocGen_Signature_Request__c> previewFlag(Id requestId) {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'PDF_Internal_Preview__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT PDF_Internal_Preview__c
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }

        DocGen_Signature_Request__c creatorOf(Id requestId) {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'CreatedById' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT CreatedById
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ]; // NOPMD
        }

        User user(Id userId) {
            DocGenFlsGuard.guestAssertAccessible(User.sObjectType, new Set<String>{ 'Name', 'Email' });
            /* code-analyzer-suppress ApexFlsViolation */
            return [SELECT Name, Email FROM User WHERE Id = :userId WITH SYSTEM_MODE LIMIT 1]; // NOPMD
        }

        DocGen_Signature_Request__c completionRequest(Id requestId) {
            DocGenFlsGuard.guestAssertAccessible(
                DocGen_Signature_Request__c.sObjectType,
                new Set<String>{ 'Template__c' }
            );
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT
                    Template__c,
                    (
                        SELECT Signer_Name__c, Signer_Email__c
                        FROM Signers__r
                        WHERE Status__c = 'Signed'
                    )
                FROM DocGen_Signature_Request__c
                WHERE Id = :requestId
                WITH SYSTEM_MODE
                LIMIT 1
            ]; // NOPMD
        }

        List<DocGen_Template__c> templateName(Id templateId) {
            DocGenFlsGuard.guestAssertAccessible(DocGen_Template__c.sObjectType, new Set<String>{ 'Name' });
            /* code-analyzer-suppress ApexFlsViolation */
            return [
                SELECT Name
                FROM DocGen_Template__c
                WHERE Id = :templateId
                WITH SYSTEM_MODE
                LIMIT 1
            ];
        }

        void writeEmailStatus(DocGen_Signature_Request__c req) {
            // v2.0.1 — per-field FLS enforcement (Checkmarx "FLS Update").
            DocGenFlsGuard.guestAssertUpdateable(req, new Set<String>{ 'Email_Status__c' });
            /* code-analyzer-suppress ApexFlsViolation */
            Database.update(req, false, AccessLevel.SYSTEM_MODE);
        }
    }
}
