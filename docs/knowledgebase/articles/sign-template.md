Generate a document from Salesforce information and send it for signature.

**Before you start:** The template is active, includes signature positions, and generates the expected PDF. External delivery needs the [signing-site and email setup](#setup-signatures).

Your team’s licensed senders can send public invitations. Your admin licenses the public site’s guest user once for that site. If the recipient signs while logged in to a portal or Salesforce, your organization needs a site license. [Check who needs a license](#user-licenses)

#### Prepare the template once

In Canvas, add a **Signature** block and configure the role and type. In Word or HTML, reserve space and use a signature tag:

```text
Customer signature
{@Signature_Customer:1:Full}

Date signed
{@Signature_Customer:1:Date}
```

The role **Customer** must match the signer's role in the request. Keep each signature on its own line or in its own table cell with room around it.

Signing tags can also live inside a shared snippet, such as one closing signature block reused across agreements. Each tag becomes a field at its own position. Check **Signature Placements Detected** when you select the template in Signature Sender. [Reuse a signature block](#shared-content)

Use `Initials` for initials, `DatePick` for a date the signer chooses, and `Title` for a plain-text title or role the signer enters. Use `:inline` as a final suffix when you intentionally want a compact mark instead of the default signature card.

In **Edit Template**, set a default signing order, signed document title, or link expiration for single-template requests. The sender can change any of these when preparing a request. Leave the title blank to use the template name, or leave expiration blank to use the organization setting.

#### Send a request

1. Open the Salesforce record and find **Portwood Signature Sender**.
2. Click **New signature request → Portwood template**.
3. Choose the template, or several compatible templates for a packet.
4. Add each signer from Contacts or enter their name and email.
5. Match each person's **Role** to the template's signature role.
6. Choose the signing order.
7. Check expiration, verification, optional message, and other send settings.
8. Review and send.

| Order          | Use it when…                                      |
| -------------- | ------------------------------------------------- |
| **Single**     | Exactly one person signs                          |
| **Parallel**   | Everyone can receive an invitation at once        |
| **Sequential** | One person must finish before the next is invited |

These choices apply to template requests. The uploaded-PDF preparation path uses sequential signing.

#### Send several documents together

A signature packet gives the signer one session for the selected templates. Review the complete packet, including every role and signing spot. Completion produces a combined signed PDF with its completion certificate.

#### Check the first request

In a test org, verify the signer sees the correct values and only their own signing fields. After completion, open the signed PDF and check its marks and certificate.

A normal **Generate** action produces an unsigned document. Completing a signing request is what produces the signed document and signing audit history.

Use [Signer Inputs](#signer-inputs) when the signer must supply values in addition to their signature.

The record-page picker filters on active templates for the current base object. If a template is missing, check its base object and active status before editing the signer roles.
