Track a request, replace an expired link, or stop an unsigned request.

#### Find the request

Open the related record and look under **Recent requests** or the sender's previous-request list. Use **Refresh requests** if someone has just completed a step. The Portwood Signature Requests app tab also lists request records.

Open a request to check signer status, delivery information, and its audit records.

![The source record shows a completed practice request with Signed status](docs/images/userguide/v3.60/signature-completed-request.png)

#### Resend

Use **Resend** for an eligible request. Unsigned signers receive new links and a fresh signing window. Their old links stop working, and email verification resets.

Tell the signer to use the newest invitation. Resending does not edit the original document or field placements.

#### Revoke

Use **Revoke** when the remaining people should no longer sign. Review the confirmation first: revocation invalidates the remaining unsigned links.

Revoke can send a branded **Signature Revoked** email to signers who have not signed. The email can be customized under **Portwood → Email Templates**. If the editor is missing that email type, your administrator can [add it after an upgrade](#upgrade-portwood). The built-in notice still sends. For uploaded-PDF requests, the default email title is **Document**.

Completed or cancelled requests do not offer the same resend/revoke actions. If the document needs changing, prepare a new request and stop the old unsigned one where appropriate.

#### Require typed signatures

An administrator can turn on **Allow Typed Signatures Only** in **Portwood → Signatures** for the whole org, or on an individual template. When enabled, signers type signatures and initials; the draw pad and its Clear button are hidden. The org setting still applies when the template setting is off. Both settings are off by default.

#### Set the consent text

Before signing, every signer ticks a box next to a consent statement. By default it reads: "I agree to sign this document electronically. I understand that my typed name constitutes my legal electronic signature, and I consent to conducting this transaction electronically."

You can replace that statement, for example with your legal team's wording:

- **For the whole org:** an administrator enters it under **Signer Consent Text** in **Portwood → Signatures** and saves. Saving needs the **Customize Application** permission; the new text reaches signing pages within a minute. An administrator can also edit it in **Setup → Custom Metadata Types → Portwood Signature Consent → Org_Default**.
- **For one template:** enter **Signer Consent Text** in the template's signature settings. It replaces the org statement for that template's requests.

Portwood uses the template's statement if it has one, then the org statement, then the built-in one. A request covering several templates uses the statement of its main template. A PDF sent without a template uses the org statement.

The statement is shown as plain text, so any HTML in it appears as typed. If the statement changes while someone is signing, they see the new statement and tick the box again before they can finish. The statement each signer agreed to is saved on their signature audit record, where it can't be changed, and printed on the certificate.

The built-in statement says "typed name". If your signers draw their signatures, consider wording that also covers a drawn signature.

#### Set expiration and reminders

An administrator sets the default in **Portwood → Signatures**. A send can override expiration within the supported **1–365 day** range. A later change to the org default does not rewrite the signing window on a request already sent.

Reminders use hour offsets such as `24, 72, 168`. They go to pending signers while the request remains valid, subject to the configured scheduled job and email setup.

#### Signing in person

Portwood Admin users can use **Sign In Person** when it is offered for a pending signer. Confirm the identity-check attestation only after doing that check. The bypass is recorded in the audit history.

#### Find the completed file

Open **Files** on the related record and inspect the signed PDF. Guided signing adds the marks and a **Certificate of Completion** with signer and verification information. The verification link supports checking the received file against the recorded document hash.

An image merged into an ordinary document is not a completed Portwood signing request and does not create the same signing audit trail.

On **Recent requests**, **Resend** and **Revoke** appear beside **View** for **Sent** and **In Progress**. Revocation still takes effect if no Org-Wide Email Address is configured. Check email status before assuming anyone received the notice. Declined recipients can also receive it if they have not signed.

#### Manage requests on a record page

In Lightning App Builder, add **Portwood Signature Requests** to a record page. A user with **Portwood Admin** can view the latest 100 requests for that record and resend or revoke active requests.

Choose **Correct email** next to an unsigned signer to replace a mistyped address. Confirm the new address before saving. Portwood replaces the signing link, resets email verification, and records the previous address, new address, acting user, and timestamp in **Portwood Signer Email Changes**. An email already delivered cannot be recalled. A later signer on a sequential request gets their new link when their turn arrives. If the signer already completed a signature field, revoke and recreate the request to avoid carrying over that person's entry.
