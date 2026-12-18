Ask a signer for a PO number, selected date, acknowledgement, or other information while they sign. These are signer inputs, separate from the Salesforce fields merged when the request is created.

#### Configure an input

1. Open the template editor and choose **Signer Inputs**.
2. Click **Add Field**.
3. Set the **Label** and **Type**: text, number, date, checkbox, or picklist. Supply choices for a picklist.
4. Under **Signer**, choose who fills the input: a signer role found in the template's signature tags, or a position in the signing order. The default is **Signer 1**, the first signer.
5. Choose **Required** if the signer must answer.
6. Set the **Merge Tag Key** or keep the generated key, then copy the tag. Keys must be unique and use letters, numbers, and underscores.
7. Choose **On Certificate** if the answer should appear on the completion certificate.
8. To pre-fill the input from Salesforce and save the signer's answer back after signing, select a **Mapped Field** on the related record and enable **Write Back**.
9. Save the intended version and test a practice signing request.

#### Assign inputs on multi-signer requests

Each input belongs to exactly one signer. Only that signer sees it, only that signer's **Required** setting applies, and its `{?key}` tag shows that signer's answer. Other signers never see or overwrite it.

To collect the same kind of answer from several signers, add one input per signer, assign each to its signer, and place each tag near that signer's signature. Placing the same tag twice shows the same answer in both places.

#### Inputs that are not placed

An input whose tag is not in the document is not shown to the signer, so an input you added but never placed does not appear. This holds whatever its **Required**, **Write Back**, and **On Certificate** settings: an unplaced input is never asked for, written back, or listed on the certificate. To collect an answer, place its tag in the document. Requests sent with a template that uses only the `{#Signatures}` loop show every input.

If an input's assigned role or position is not on a request, the input goes to the first signer.

#### Pre-fill from the record

When an input has a **Mapped Field** with **Write Back** on, the signer sees the related record's current value already filled in and can change it. The final answer is saved to the field. A blank field is left empty for the signer to fill, and clearing a pre-filled value does not blank the record field. Inputs without **Write Back** start empty, so a mapped field is never shown to an external signer unless its answer is meant to update the record. Only the value is sent to the signing page, never the field name.

The **Label** is what signers see. Changing it keeps the merge tag intact. If you change the **Merge Tag Key**, use **Save as New Version**. Portwood updates references in HTML and Canvas drafts. For a template uploaded in another format, update the tags in the source file and upload it before saving. Open signing requests keep their original field definitions, including which signer each input is assigned to.

#### Place the answer

```text
{?poNumber}
{?poNumber|N/A}
```

The second form supplies a fallback when no answer is available. Use the key copied from the editor; typing a new key into the document does not create an input. Reserve its own line or table cell for the value so it has room to render without overprinting a static label.

The signer fills these fields during signing. Answers can appear in the finished document and, when configured, on the certificate. This feature is separate from mapping an uploaded PDF's AcroForm fields or manually placing signature spots in the uploaded-PDF preparation screen.

#### Understand writeback

Writeback runs after the completed signed PDF is saved. It updates only fields explicitly mapped and enabled in the template configuration. The guest does not receive general permission to edit the related Account, Opportunity, or other base record.

Writeback works on single-signer and multi-signer requests. Each input has one assigned signer, so each mapped field receives one answer. Clearing a pre-filled value does not blank the field on the record.

Field access, supported value conversion, and validation rules still apply. A failed record update is logged; it does not undo a completed signing request. Check the related record and **Portwood Signature Audits** for writeback failures rather than treating a Signed status as proof of a successful field update.

#### Retry a failed update

Correct the mapped field, permissions, or validation issue first. The global **Write Back Signer Form Fields** action accepts only the completed request Id and re-derives the allowed fields from its configuration. It does not accept arbitrary field/value instructions from the guest.

```apex
portwoodglobal.DocGenFieldWritebackService.WritebackRequest retry =
    new portwoodglobal.DocGenFieldWritebackService.WritebackRequest();
retry.requestId = completedRequestId;
portwoodglobal.DocGenFieldWritebackService.writeBackFields(
    new List<portwoodglobal.DocGenFieldWritebackService.WritebackRequest>{retry});
```

The action returns no success DTO and logs failures instead of throwing them back into signing. Verify the target value and audit after a retry. Test an optional blank answer, required answer, invalid value, inaccessible field, validation-rule failure, and multi-signer request before enabling this in a business process.
