Check the request and delivery state before resending.

#### The invitation or code email did not arrive

1. Check the recipient's address and spam folder.
2. Check **Email Status** on the signature request.
3. Confirm this is not an internal **Preview signing in Salesforce** request; that delivery intentionally suppresses invitations, reminders, and completion emails.
4. Ask the administrator to check Salesforce Deliverability, the verified Organization-Wide Email Address, profile availability, sending-domain authentication, and email limits.

On a sequential request, later signers may not be invited until the preceding signer completes.

Changing DNS or email security policy requires your email administrator. Use the actual delivery error to decide what to change.

#### The public link says Invalid page

Ask the administrator to check **Signature Site URL**. An Experience Cloud base URL should not end with `/s`. Confirm the signing Visualforce pages are enabled on the site currently serving the links, and that its own guest user has Portwood license coverage and **Portwood Guest Signature**. With per-user licensing, check **Managed Packages** on that guest user. [Check public and authenticated signing licenses](#user-licenses)

After correcting setup, test a fresh request. Moving to another site does not transfer the old site's guest assignments automatically.

#### The page opens but the PDF says Document unavailable

For Experience Cloud, check **Administration → Preferences → Let guest users view asset files, library files, and CMS content available to the site**. Then confirm guest permissions and test again outside a signed-in Salesforce session.

Classic Salesforce Sites do not use that particular Experience Cloud preference.

#### The signer sees that the document is too large to sign online

A document sent for signature can be up to **8 MB**. Larger documents are refused when you send them, with a message that gives the document's size. A request sent before Portwood 3.66 with a larger document shows the signer that it is too large to sign online. Reduce the size or number of images in the template, for example by compressing full-page images, or split it into smaller documents, then send a new request. Uploaded PDFs have their own, lower limit of 2 MB.

#### The link expired or was already used

Open the request's status. A resend replaces unsigned signers' old links; a revoke invalidates them; a completed signer cannot sign again. Send the person the newest valid link through the intended workflow rather than copying an old invitation.

#### Continue or Review request is disabled

For uploaded PDFs, check:

- Every recipient has a name and valid email.
- Every recipient has at least one Signature field.
- Fields stay within page boundaries.
- The PDF is unlocked, unsigned, no larger than 2 MB, and no more than 50 pages.
- The request is within the 10-recipient and 100-field limits.

For template requests, also check signer roles against the template's signature tags.

#### The signed file is missing

Check whether **all** required signers finished, refresh requests, and open Files on the related record. Look at the request's completion state and Portwood Error Logs before sending a duplicate request.

#### A validation rule or Record-Triggered Flow blocks completion

When an organization's validation rule or Record-Triggered Flow Custom Error stops a signature, signer status, or signature request status from saving, the signing page shows **Your signature could not be saved:** followed by that rule's message and rolls back partial changes cleanly so the signer can retry once the blocker is fixed. Other technical save failures display a generic retry message to external signers while recording the full database error under **Signature Finalize** in **Portwood Error Logs** for administrators.
