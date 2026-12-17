/**
 * Slide splitting for large-dataset (Giant Query) PowerPoint output.
 *
 * A slide does not grow. Every record row injected into one slide table runs off
 * the bottom of the slide, and PowerPoint stops drawing the slide at all somewhere
 * between 950 and 1,000 three-column rows: the file opens, and the slide is blank.
 * So the slide that holds the loop is repeated as often as the records need. Each
 * copy keeps everything else on the slide (title, logo, the table's heading rows)
 * and takes the next records that fit. Rows below the loop, such as a total, go on
 * the last copy only.
 *
 * Heights are estimated, because only PowerPoint can measure text. The estimate
 * leans high, so a slide is more likely to end a row early than to overflow.
 *
 * Kept free of LWC imports so it can be exercised directly.
 */

const EMU_PER_POINT = 12700;
const DEFAULT_SLIDE_HEIGHT = 6858000;
const DEFAULT_FONT_POINTS = 18;
const LINE_HEIGHT = 1.2;
const AVERAGE_CHAR_WIDTH = 0.55; // of the font size; wide scripts take a full em
const DEFAULT_MARGIN_X = 91440;
const DEFAULT_MARGIN_Y = 45720;
const BOTTOM_MARGIN = 228600; // 0.25"
const FOOTER_ZONE = 0.75; // a shape starting below this share of the slide is a footer
const INHERITED_FOOTER_HEIGHT = 0.08; // footer placeholders that take their position from the layout

const SLIDE_PATH = /^ppt\/slides\/slide(\d+)\.xml$/;
const PRESENTATION = 'ppt/presentation.xml';
const PRESENTATION_RELS = 'ppt/_rels/presentation.xml.rels';
const CONTENT_TYPES = '[Content_Types].xml';
const SLIDE_REL_TYPE = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide';
const SLIDE_CONTENT_TYPE = 'application/vnd.openxmlformats-officedocument.presentationml.slide+xml';

function attr(tag, name) {
    const match = new RegExp(`\\s${name}="([^"]*)"`).exec(tag || '');
    return match ? match[1] : null;
}

function numberAttr(tag, name, fallback) {
    const value = Number(attr(tag, name));
    return attr(tag, name) !== null && Number.isFinite(value) ? value : fallback;
}

/** Offset and size of the first <a:off>/<a:ext> pair in a shape, or null when inherited. */
function shapeBox(shapeXml) {
    const off = /<a:off\b[^>]*>/.exec(shapeXml);
    const ext = /<a:ext\s[^>]*\bcx="[^>]*>/.exec(shapeXml);
    if (!off || !ext) {
        return null;
    }
    return {
        y: numberAttr(off[0], 'y', 0),
        width: numberAttr(ext[0], 'cx', 0),
        height: numberAttr(ext[0], 'cy', 0)
    };
}

/** Lines a run of text wraps to in a box widthEmu wide. */
function lineCount(text, widthEmu, fontPoints) {
    const limit = Math.max(widthEmu / EMU_PER_POINT / fontPoints, 1); // in ems
    const plain = text.replace(/&(?:#\d+|#x[0-9a-fA-F]+|\w+);/g, 'x');
    let lines = 1;
    let used = 0;
    for (const word of plain.match(/\S+\s*|\s+/g) || []) {
        let size = 0;
        for (const ch of word) {
            size += ch.codePointAt(0) >= 0x2e80 ? 1 : AVERAGE_CHAR_WIDTH;
        }
        if (used > 0 && used + size > limit) {
            lines++;
            used = 0;
        }
        if (size > limit) {
            lines += Math.ceil(size / limit) - 1;
            used = size % limit;
        } else {
            used += size;
        }
    }
    return lines;
}

function largestFont(xml, fallback) {
    let size = 0;
    for (const match of xml.matchAll(/<a:(?:rPr|endParaRPr|defRPr)\b[^>]*\ssz="(\d+)"/g)) {
        size = Math.max(size, Number(match[1]) / 100);
    }
    return size || fallback;
}

/** Height in EMU of the paragraphs in xml, wrapped to widthEmu. */
function textHeight(xml, widthEmu, fallbackFont) {
    let height = 0;
    const paragraphs = xml.match(/<a:p\b(?![A-Za-z])[\s\S]*?<\/a:p>/g) || [xml];
    for (const paragraph of paragraphs) {
        const font = largestFont(paragraph, fallbackFont);
        const text = (paragraph.match(/<a:t(?:\s[^>]*)?>[^<]*<\/a:t>|<a:br\b/g) || [])
            .map((part) => (part.startsWith('<a:br') ? '\n' : part.replace(/<[^>]*>/g, '')))
            .join('');
        for (const line of text.split('\n')) {
            height += lineCount(line, widthEmu, font) * font * LINE_HEIGHT * EMU_PER_POINT;
        }
    }
    return height;
}

/** Height PowerPoint will give a table row: its set height, or taller when a cell's text wraps. */
function tableRowHeight(rowXml, columnWidths) {
    let height = numberAttr(/<a:tr\b[^>]*>/.exec(rowXml)[0], 'h', 0);
    let column = 0;
    for (const cell of rowXml.match(/<a:tc\b(?![A-Za-z])[\s\S]*?<\/a:tc>/g) || []) {
        const open = /<a:tc\b[^>]*>/.exec(cell)[0];
        const props = (/<a:tcPr\b[^>]*>/.exec(cell) || [''])[0];
        const span = numberAttr(open, 'gridSpan', 1);
        const width =
            columnWidths.slice(column, column + span).reduce((sum, w) => sum + w, 0) -
            numberAttr(props, 'marL', DEFAULT_MARGIN_X) -
            numberAttr(props, 'marR', DEFAULT_MARGIN_X);
        column++; // a spanned cell is followed by its hMerge cells, so columns stay in step
        if (attr(open, 'hMerge') === '1' || attr(open, 'vMerge') === '1' || attr(open, 'rowSpan')) {
            continue;
        }
        height = Math.max(
            height,
            textHeight(cell, width, DEFAULT_FONT_POINTS) +
                numberAttr(props, 'marT', DEFAULT_MARGIN_Y) +
                numberAttr(props, 'marB', DEFAULT_MARGIN_Y)
        );
    }
    return height;
}

/** Lowest point content starting at `top` may reach: above the slide's footer, or the bottom margin. */
function bottomLimit(slideXml, slideHeight, top) {
    let limit = slideHeight - BOTTOM_MARGIN;
    for (const shape of slideXml.match(/<p:(sp|pic|graphicFrame|cxnSp)\b(?![A-Za-z])[\s\S]*?<\/p:\1>/g) || []) {
        const box = shapeBox(shape);
        if (box) {
            if (box.y > top && box.y >= slideHeight * FOOTER_ZONE) {
                limit = Math.min(limit, box.y);
            }
        } else if (/<p:ph\b[^>]*\stype="(?:ftr|sldNum|dt)"/.test(shape)) {
            limit = Math.min(limit, slideHeight * (1 - INHERITED_FOOTER_HEIGHT));
        }
    }
    return limit;
}

/**
 * Groups items so each group's total height fits `available`. `reserve` is kept
 * free on the last page for what follows the loop. A page always takes at least
 * one item, so an oversized row cannot stall the split.
 */
function paginate(heights, available, reserve) {
    const pages = [];
    let start = 0;
    let used = 0;
    for (let i = 0; i < heights.length; i++) {
        if (i > start && used + heights[i] > available) {
            pages.push([start, i]);
            start = i;
            used = 0;
        }
        used += heights[i];
    }
    if (reserve > 0 && used + reserve > available && heights.length - start > 1) {
        // Take the last row along, so the total is never alone on a slide.
        const split = heights.length - 1;
        pages.push([start, split]);
        start = split;
    }
    pages.push([start, heights.length]);
    return pages;
}

function tablePages(slideXml, placeholderAt, placeholder, rows, slideHeight) {
    const frameStart = slideXml.lastIndexOf('<p:graphicFrame', placeholderAt);
    const tableStart = slideXml.lastIndexOf('<a:tbl>', placeholderAt);
    const tableEnd = slideXml.indexOf('</a:tbl>', placeholderAt);
    const box = shapeBox(slideXml.substring(frameStart, tableStart)) || { y: slideHeight / 4 };
    const beforeLoop = slideXml.substring(tableStart, placeholderAt);
    const afterLoop = slideXml.substring(placeholderAt + placeholder.length, tableEnd);
    const columnWidths = (beforeLoop.match(/<a:gridCol\b[^>]*>/g) || []).map((col) => numberAttr(col, 'w', 0));
    const totalHeight = (xml) =>
        (xml.match(/<a:tr\b[\s\S]*?<\/a:tr>/g) || []).reduce((sum, row) => sum + tableRowHeight(row, columnWidths), 0);
    const available = bottomLimit(slideXml, slideHeight, box.y) - box.y - totalHeight(beforeLoop);
    const pages = paginate(
        rows.map((row) => tableRowHeight(row, columnWidths)),
        available,
        totalHeight(afterLoop)
    );
    return pages.map(([from, to], index) => {
        const isLast = index === pages.length - 1;
        return (
            slideXml.substring(0, placeholderAt) +
            rows.slice(from, to).join('') +
            (isLast ? slideXml.substring(placeholderAt + placeholder.length) : slideXml.substring(tableEnd))
        );
    });
}

function textPages(slideXml, placeholderAt, placeholder, spans, slideHeight) {
    const shapeStart = Math.max(
        slideXml.lastIndexOf('<p:sp>', placeholderAt),
        slideXml.lastIndexOf('<p:sp ', placeholderAt)
    );
    const shape = slideXml.substring(shapeStart, slideXml.indexOf('</p:sp>', placeholderAt));
    const box = shapeBox(shape) || { y: slideHeight / 4, width: slideHeight };
    const width = box.width - 2 * DEFAULT_MARGIN_X;
    const fallbackFont = largestFont(shape, DEFAULT_FONT_POINTS);
    const before = slideXml.substring(0, placeholderAt);
    const after = slideXml.substring(placeholderAt + placeholder.length);
    const bodyStart = shape.indexOf('<p:txBody>');
    const shapeAt = placeholderAt - shapeStart;
    const available = bottomLimit(slideXml, slideHeight, box.y) - box.y - 2 * DEFAULT_MARGIN_Y;
    // Measured with the text around the loop, which every copy repeats. Wrapping
    // depends on the neighbouring records, so each page is measured as a whole.
    const fits = (from, to) =>
        textHeight(
            shape.substring(bodyStart, shapeAt) +
                spans.slice(from, to).join('') +
                shape.substring(shapeAt + placeholder.length),
            width,
            fallbackFont
        ) <= available;
    const pages = [];
    let from = 0;
    let guess = 1;
    while (from < spans.length) {
        // Grow from the last page's size, then close in on the most that fits.
        let low = 1;
        let high = Math.max(guess, 1);
        while (from + high < spans.length && fits(from, from + high)) {
            low = high;
            high *= 2;
        }
        high = Math.min(high, spans.length - from);
        if (fits(from, from + high)) {
            low = high;
        }
        while (low + 1 < high) {
            const middle = Math.floor((low + high) / 2);
            if (fits(from, from + middle)) {
                low = middle;
            } else {
                high = middle;
            }
        }
        pages.push(before + spans.slice(from, from + low).join('') + after);
        from += low;
        guess = low;
    }
    return pages;
}

/** Package path a relationship points at, given the part that owns it. */
function targetPath(ownerPath, target) {
    if (target.startsWith('/')) {
        return target.slice(1);
    }
    const folders = ownerPath.split('/').slice(0, -1);
    for (const step of target.split('/')) {
        if (step === '..') {
            folders.pop();
        } else if (step !== '.') {
            folders.push(step);
        }
    }
    return folders.join('/');
}

function relsPathOf(partPath) {
    const cut = partPath.lastIndexOf('/') + 1;
    return `${partPath.slice(0, cut)}_rels/${partPath.slice(cut)}.rels`;
}

/**
 * Relationships for a copied part. Notes and comments stay with the original.
 * Layouts, pictures, media and links are shared. Anything else (a chart, SmartArt,
 * an embedded object) is copied, because PowerPoint refuses to open a deck in which
 * two slides point at the same chart. A copied chart leaves its workbook behind: it
 * draws from the values stored in the chart, and the deck does not carry the
 * workbook once per slide.
 * @param {Object} pkg `parts`, `binaries` (path → base64) and `overrides` (content types to add)
 * @param {Map<string,string>} copied Original path → copy, for one slide
 */
function copyRelationships(pkg, ownerPath, suffix, copied) {
    const isChart = /\/charts\/[^/]+$/.test(ownerPath);
    return pkg.parts[relsPathOf(ownerPath)].replace(/<Relationship\b[^>]*?(?:\/>|>\s*<\/Relationship>)/g, (rel) => {
        const type = (attr(rel, 'Type') || '').split('/').pop();
        if (type === 'notesSlide' || type === 'comments' || (isChart && type === 'package')) {
            return '';
        }
        if (
            attr(rel, 'TargetMode') === 'External' ||
            ['slideLayout', 'slide', 'image', 'media', 'video', 'audio', 'hyperlink'].includes(type)
        ) {
            return rel;
        }
        const path = targetPath(ownerPath, attr(rel, 'Target') || '');
        if (!copied.has(path)) {
            const isXml = pkg.parts[path] !== undefined;
            if (!isXml && pkg.binaries[path] === undefined) {
                return rel;
            }
            const copyPath = path.replace(/(\.[^./]+)$/, `_${suffix}$1`);
            copied.set(path, copyPath);
            if (isXml) {
                pkg.parts[copyPath] = /\/charts\/[^/]+$/.test(path)
                    ? pkg.parts[path].replace(/<c:externalData\b[^>]*?(?:\/>|>[\s\S]*?<\/c:externalData>)/g, '')
                    : pkg.parts[path];
            } else {
                pkg.binaries[copyPath] = pkg.binaries[path];
            }
            if (pkg.parts[relsPathOf(path)] !== undefined) {
                pkg.parts[relsPathOf(copyPath)] = copyRelationships(pkg, path, suffix, copied);
            }
            const override = (pkg.parts[CONTENT_TYPES].match(/<Override\b[^>]*>/g) || []).find(
                (entry) => attr(entry, 'PartName') === `/${path}`
            );
            if (override) {
                pkg.overrides.push(
                    `<Override PartName="/${copyPath}" ContentType="${attr(override, 'ContentType')}"/>`
                );
            }
        }
        return rel.replace(/\sTarget="[^"]*"/, () => ` Target="/${copied.get(path)}"`);
    });
}

function withoutCommentLink(slideXml) {
    return slideXml.replace(/<p:ext\b[^>]*uri="\{6950BFC3-D8DA-4A85-94F7-54DA5524770B\}"[^>]*>[\s\S]*?<\/p:ext>/g, '');
}

/**
 * Injects the rendered records into the deck, repeating the loop's slide until
 * every record has a place. Updates parts in place.
 * @param {Object<string,string>} parts Package path → XML for the merged deck
 * @param {string} entryName The slide that holds the placeholder
 * @param {string} placeholder Token where the loop stood
 * @param {string[]} rows One rendered table row or text span per record, in order
 * @param {Object<string,string>} [binaries] Package path → base64 for embedded files; updated in place
 * @returns {number} Slides the records take
 */
export function spreadRowsAcrossSlides(parts, entryName, placeholder, rows, binaries = {}) {
    const slideXml = parts[entryName];
    const at = slideXml.indexOf(placeholder);
    const presentation = parts[PRESENTATION];
    const slideSize = (/<p:sldSz\b[^>]*>/.exec(presentation || '') || [''])[0];
    const slideHeight = numberAttr(slideSize, 'cy', DEFAULT_SLIDE_HEIGHT);
    const tableOpen = slideXml.lastIndexOf('<a:tbl>', at);
    const inTable = tableOpen > slideXml.lastIndexOf('</a:tbl>', at);
    const areRows = /^\s*<a:tr\b/.test(rows[0] || '');
    let pages;
    if (rows.length && inTable === areRows) {
        pages = (inTable ? tablePages : textPages)(slideXml, at, placeholder, rows, slideHeight);
    } else {
        // Nothing to place, or a loop inside one table cell, which has no row to break at.
        pages = [slideXml.replace(placeholder, () => rows.join(''))];
    }

    parts[entryName] = pages[0];
    if (pages.length === 1) {
        return 1;
    }

    const presentationRels = parts[PRESENTATION_RELS];
    const contentTypes = parts[CONTENT_TYPES];
    const fileName = entryName.split('/').pop();
    const originalRel = ((presentationRels || '').match(/<Relationship\b[^>]*>/g) || []).find((rel) =>
        (attr(rel, 'Target') || '').endsWith(`slides/${fileName}`)
    );
    const originalEntry =
        originalRel &&
        ((presentation || '').match(/<p:sldId\b[^>]*>/g) || []).find(
            (entry) => attr(entry, 'r:id') === attr(originalRel, 'Id')
        );
    if (!originalEntry || !contentTypes) {
        throw new Error(
            'The PowerPoint template has no slide list to add slides to. Open it in PowerPoint and save it again.'
        );
    }

    let slideNumber = 0;
    for (const path of Object.keys(parts)) {
        const match = SLIDE_PATH.exec(path);
        if (match) {
            slideNumber = Math.max(slideNumber, Number(match[1]));
        }
    }
    let slideId = 255;
    for (const match of presentation.matchAll(/<p:sldId\b[^>]*?\sid="(\d+)"/g)) {
        slideId = Math.max(slideId, Number(match[1]));
    }
    let relNumber = 0;
    for (const match of presentationRels.matchAll(/\sId="rId(\d+)"/g)) {
        relNumber = Math.max(relNumber, Number(match[1]));
    }

    const pkg = { parts, binaries, overrides: [] };
    let entries = '';
    let sectionEntries = '';
    let rels = '';
    for (let i = 1; i < pages.length; i++) {
        slideNumber++;
        slideId++;
        relNumber++;
        const name = `slide${slideNumber}.xml`;
        const path = `ppt/slides/${name}`;
        parts[path] = withoutCommentLink(pages[i]);
        if (parts[relsPathOf(entryName)] !== undefined) {
            parts[relsPathOf(path)] = copyRelationships(pkg, entryName, slideNumber, new Map());
        }
        entries += `<p:sldId id="${slideId}" r:id="rId${relNumber}"/>`;
        sectionEntries += `<p14:sldId id="${slideId}"/>`;
        rels += `<Relationship Id="rId${relNumber}" Type="${SLIDE_REL_TYPE}" Target="slides/${name}"/>`;
        pkg.overrides.push(`<Override PartName="/${path}" ContentType="${SLIDE_CONTENT_TYPE}"/>`);
    }

    // The copies follow the original, and stay in its section when the deck has sections.
    const originalId = attr(originalEntry, 'id');
    const entryEnd = originalEntry.endsWith('/>') ? originalEntry : `${originalEntry}</p:sldId>`;
    parts[PRESENTATION] = presentation
        .replace(entryEnd, (entry) => entry + entries)
        .replace(new RegExp(`<p14:sldId\\b[^>]*\\sid="${originalId}"[^>]*/>`), (entry) => entry + sectionEntries);
    parts[PRESENTATION_RELS] = presentationRels.replace('</Relationships>', `${rels}</Relationships>`);
    parts[CONTENT_TYPES] = contentTypes.replace('</Types>', `${pkg.overrides.join('')}</Types>`);
    return pages.length;
}
