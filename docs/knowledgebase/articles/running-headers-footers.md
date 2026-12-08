Show page numbers in a header or footer that also has a logo, several formatted lines, or other HTML. Portwood keeps the band's layout and fills in the page numbers on every page.

#### The simple footer

In **Footer HTML**, enter:

```html
Page {PageNumber} of {TotalPages}
```

A plain-text footer like this prints centred in small grey text. The tags work in any letter case, so `{pagenumber}` is the same as `{PageNumber}`. `{PageTotal}` is another name for `{TotalPages}`.

#### The rich footer

Put the page-number tags straight into your formatted HTML. Portwood keeps the layout, colours, fonts and images, and replaces each tag with the page number.

1. Put the following HTML in the template's **Footer HTML** field.
2. Save a new active version and generate a multi-page PDF.

```html
<div style="text-align:center;font-family:Helvetica,Arial,sans-serif;line-height:1.3;">
    <div style="font-size:9pt;">Page {PageNumber} of {TotalPages}</div>
    <div style="font-size:7pt;color:#7d7d7d;">Northstar Bikes | 317-555-0142 | hello@example.com</div>
</div>
```

The same works in a header. For example, a table with a logo in the left cell and `Page {PageNumber} of {TotalPages}` in a right-aligned cell keeps both on every page.

Generate a document long enough to cross a page. Check that both footer lines stay visible and that `Page 1 of 4` advances all the way to `Page 4 of 4` in a four-page file.

#### Use your own counter spans

You can also place the numbers with CSS. This gives you a class name to style the number on its own.

1. Put these rules inside the main template body's `<head><style>…</style></head>`.
2. Use `<span class="pw-page-number"></span>` and `<span class="pw-total-pages"></span>` where the numbers should appear.

```css
.pw-page-number:before {
    content: counter(page);
}
.pw-total-pages:before {
    content: counter(pages);
}
```

```html
<div style="text-align:center;font-family:Helvetica,Arial,sans-serif;line-height:1.3;">
    <div style="font-size:9pt;">Page <span class="pw-page-number"></span> of <span class="pw-total-pages"></span></div>
    <div style="font-size:7pt;color:#7d7d7d;">Northstar Bikes | 317-555-0142 | hello@example.com</div>
</div>
```

Footers built this way before the tags kept their formatting still work unchanged.

#### Make room for it

Set enough top/bottom margin for the actual logo, line height, and number of lines. Choose one owner for page size and margins. Imported `@page` rules, the designer's page setup, and header/footer controls can otherwise compete.

Page numbers are PDF layout counters, not record fields or row numbers. In the body, `{PageNumber}` prints the page that text lands on. A packet assembled from separately rendered PDFs can retain numbering from each original document; test whether that meets your requirement for the final packet.

#### When something still looks wrong

| Symptom                             | Check                                                                                 |
| ----------------------------------- | ------------------------------------------------------------------------------------- |
| The tag prints as text              | Check the spelling: `{PageNumber}`, `{TotalPages}` or `{PageTotal}`, in any case      |
| `&#123;PageNumber&#125;` is literal | That spelling prints the tag text on purpose; use real braces for a page number       |
| Footer overlaps the body            | Increase the bottom margin and reduce oversized content                               |
| Page number is blank                | For counter spans, keep the CSS in the main body stylesheet and check the class names |
| Header image is missing             | Confirm image access and dimensions in the actual render path                         |

This recipe adapts Dave's [two-line footer answer in Portwood Community](https://portwoodcommunity.slack.com/archives/C0B37JT11RA/p1792162191491549). You can compare the layout with the [finished service schedule](#css-print-lab).
