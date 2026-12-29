Combine an approval letter and a schedule already stored in Salesforce Files. This Flow action creates a new File and returns its IDs, so a later step can attach it to a record or offer it to the user.

1. In a sandbox, open the bundled **Portwood: PDF Merge Demo** in Flow Builder. It ships as a draft. Debug it with two small unsigned PDFs you can read.
2. Supply **Content Version IDs** as an ordered Text collection, or **Content Version IDs (Text)** as a single value separated by spaces, commas, semicolons or line breaks. Choose one input. Use exact version IDs beginning with `068`. A document ID beginning with `069` identifies the file across revisions and cannot select the source revision.
3. Set **Document Title**. Set **Related Record ID** to link the new File there. Leave it blank for a standalone File.
4. Turn on **Pad Odd Documents** for duplex printing. Every odd-length source gets a trailing blank, including the last source. Repeating an ID repeats that PDF.
5. Branch on **Success**. Keep **Content Version ID** for that output revision and **Content Document ID** to open or link the File. Display **Error Message** on failure and connect a fault path.

![In the PDF Merge Demo, enter a name for the new File and select Add blank pages for double-sided printing.](docs/images/userguide/v3.64/merge-duplex.png)

One one-page letter followed by one two-page schedule produces three pages normally, or four with padding. Flip through the result and verify the first page of the schedule comes after the blank.

#### Check blank pages behind large drawings

Each blank page added for double-sided printing is the same paper size and orientation as the page in front of it. This includes drawings saved with a page scale, such as plans exported from CAD tools.

1. Merge a one-page drawing and another PDF with **Add blank pages for double-sided printing** selected.
2. Open the result and check the page size of the drawing and of the blank after it, for example in your PDF reader's document properties.

You are done when the blank after the drawing has the same size and orientation as the drawing.

The action accepts 2–100 source versions and checks their combined input size before reading them. The budget is at most 384 KiB synchronously and 768 KiB asynchronously. Available Apex heap can lower it. Each repeated input counts again. Encrypted or signed PDFs, XFA, and scripted/calculation forms are rejected. For a signed agreement, assemble its final contents before requesting signatures.

#### Merge drawings with hidden layers

A PDF can have layers, such as an alternate route on a floor plan, that are saved hidden. The merged File keeps each layer and whether it starts shown or hidden.

1. Open the source PDF and note which layers are shown when it first opens.
2. Merge it with the other PDFs.
3. Open the merged File and look at the same page.

The page shows the same layers as the source did. A hidden layer can still be turned on in a PDF reader's layers panel, so export a flat copy first if a layer must never be seen.

You are done when the page in the merged File shows exactly the layers the source showed when it first opened.

#### Check contents links and bookmarks

Links inside a PDF that jump to another page, and its bookmarks, keep working after the merge. They point at the same page, even though that page has a new page number in the merged File. Links to websites are not changed.

1. Merge a cover page and a guide whose contents page links to later sections.
2. Open the merged File and click each contents link.
3. Open your PDF reader's bookmarks panel and click each bookmark.

If two merged PDFs use the same name for a section, both still jump to the right page. The section in the later PDF gets a new name, with the PDF's position in the merge added to it.

You are done when every contents link and bookmark opens the page it opened in the source PDF.

For an interactive desktop download, see [Document packets](#document-packets).

The [sandbox-generated duplex packet](https://github.com/Portwood-Global-Solutions/Portwood/blob/main/docs/knowledgebase/examples/acceptance/duplex-packet.pdf) uses two one-page sources. The welcome letter is on page 1, the flattened acceptance form is on page 3, and pages 2 and 4 are blank.

If the input box in the bundled demo shows only a comma, its two sample Files are missing or unavailable to you. You can have your own Flow look up each **Content Version** with **Get Records**. Match **Content Document ID** to the File you selected and **Is Latest** to **True**, then use that version’s **Id** in your ordered list.

For a familiar first run, use the downloaded sample letter and acceptance form from the [recipe library](#recipe-library). Upload the two PDFs to Files and use their version IDs in the sample Flow.
