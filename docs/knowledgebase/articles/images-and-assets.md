Upload a logo once and reuse it across templates.

#### Add a shared image

1. Open **Portwood → Assets**.
2. Add an image, give it a clear name, and choose a stable asset key such as `company-logo`.
3. Upload the image file and save it.
4. Use the asset's copy or insert controls when placing it in a template.

An asset key is a reusable name. `{%asset:company-logo}` points to that image without tying your template to an org-specific file ID.

#### Put it in a document

- **Canvas:** Choose **Image**, place a block, and choose the asset. Resize it on the page.
- **HTML designer:** Use the Images/Assets panel to insert it.
- **Word or hand-authored HTML:** Use an image tag, for example `{%asset:company-logo:160x}`. Leaving one dimension blank preserves the image's proportions.

Keep logos small enough for their intended print size. A very large photograph can increase file size without improving a small printed logo.

#### Keep a large photo together on one PDF page

A standalone photo that fits on a fresh page but not in the remaining space on the current page can be clipped by Salesforce's PDF renderer; later content can disappear too. Changing the image's file size does not fix this layout problem.

In the HTML Designer's **Images** panel, use **Copy photo block** for a standalone photo, then paste the copied markup between existing blocks in **Code** view. For hand-authored HTML, wrap a sized image tag in its own block:

```html
<div style="page-break-inside: avoid">{%asset:site-photo:500x}</div>
```

Replace the example asset key and width with your own. A direct `<img>` with a relative Salesforce File URL can use the same wrapper. Keep each photo small enough to fit within the printable page area, including margins and any running header/footer. Do not wrap small inline logos or images inside tables automatically, and do not put this block inside a paragraph. Generate the actual PDF and check that all photos and the text after them are present. Existing templates do not change until you edit them.

#### Use a picture stored on a record

Portwood also supports image fields and attached record images through image merge tags. Use the template's copy-paste tag tools to get the correct form for your data. Include the image field in the query when the tag reads a field.

Use the [image tag reference](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/reference/merge-tags.md#77-images) for numbered attached images, field images, and exact sizing.

#### Replace a shared logo

Update the asset's image, then generate a document using it. Because templates refer to the key, you do not need to replace the tag in every template. Check headers, footers, and emails too if they use that asset.

#### Deactivate or reactivate an image

Each asset has an **Active / Inactive** status, shown in the asset list. Deactivating an asset stops it from rendering: a template that still uses its tag shows a missing-image placeholder instead of the picture. This is a safe, reversible alternative to deleting.

- To deactivate, open the asset's row menu and choose **Deactivate**.
- To bring it back, open the row menu again and choose **Activate**. The asset returns to its most recent image version, so any template using the tag renders it again.

Deleting an asset, by contrast, cannot be undone. Prefer Deactivate when you might want the image back.

Email images need publicly accessible links. Document images and email images have different access requirements; see [Brand the signing experience](#brands-and-emails) before putting a private Salesforce file URL in an email.

**You are done when:** The image appears in a real generated PDF at the intended size. An image visible only in the browser preview is not enough.

For images embedded in a Salesforce rich-text value, download and save-to-record both handle full Salesforce File URLs belonging to the generating org. An image pointing to another domain’s Salesforce File download path is omitted. Test the actual File as a reader who can access it.
