Custom fonts are retired. Portwood no longer lets you upload, approve, or choose a custom font for new work. Use the built-in PDF fonts instead.

#### What changed

- **Assets** no longer has a **Custom Fonts** tab. Where the **Portwood Font Library** component was already placed on a Lightning page, it now shows a notice instead of the font library.
- The font pickers in **Canvas** and the **HTML designer** list only the built-in fonts.
- Text pasted in a custom font's family no longer picks up that font.
- The AI prompt from **Copy AI Prompt** and **Generate with Agentforce** no longer suggests font tags.

#### Templates that already use a custom font

They keep working. A template that already uses an approved face, through the font picker or a `{%font:…}` tag in its HTML, keeps printing with that face. While you edit it, the font picker still shows that face for the text that uses it.

To move a template to a built-in font:

1. Open the template in the designer.
2. Select the text that uses the custom font and choose a built-in font. In HTML source, remove the `{%font:…}` tag from the element's `style` attribute instead.
3. Save the template and generate a test document.

You are done when the generated PDF shows the built-in font. Don't delete a face's font records while any template still uses it.

#### Choose a built-in font

| Font      | Use it for                                                         |
| --------- | ------------------------------------------------------------------ |
| Helvetica | The default. Clean sans-serif body text                            |
| Times     | Formal documents                                                   |
| Courier   | Codes, reference numbers, and aligned figures                      |
| Unicode   | International text, symbols, and CJK characters (Arial Unicode MS) |

Built-in fonts don't cover every character. Use **Unicode** for text outside Western European languages, and test the actual text in a generated PDF.

#### Fonts from a Static Resource in the Designer preview

An imported HTML template can load a font from your org's Static Resources with an `@font-face` rule. The Designer preview loads that font from the Lightning domain, so it shows correctly even when the rule uses the full `https://<your-domain>.my.salesforce.com/resource/...` address.

- The saved template keeps the address exactly as you wrote it. Only the preview changes it.
- The preview does not load font addresses that point at another org or an outside website. It shows a fallback font for those instead.
- Embedded `data:` fonts and relative `/resource/...` addresses load as before.

The preview only shows how the page looks. Check the generated PDF too, because it can use a fallback font.

#### If a template with a custom font stops generating

A template can fail if the face it uses was deleted or its `{%font:…}` tag is malformed. The error names the problem. Remove the font tag, or choose a built-in font for that text, and generate again.

Custom fonts controlled native PDF output only. They never installed fonts on a recipient's computer or embedded fonts into native Word, Excel, or PowerPoint files.
