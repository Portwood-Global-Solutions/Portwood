/**
 * Row rendering for large-dataset (Giant Query) Excel and PowerPoint output.
 *
 * The server (DocGenService.generateOfficePartsGiantQuery) returns the merged
 * workbook or deck with the giant loop's row replaced by a placeholder, plus that
 * row with its loop tags removed. For Excel the row is already the FIRST output
 * row: row number, cell refs and formulas remapped against the final sheet
 * layout. Every later record is that row filled down k rows, which is all this
 * module has to do: renumber the row and its cells, and shift the formulas'
 * relative row references by k the way Excel's fill-down does.
 *
 * Kept free of LWC imports so it can be exercised directly.
 */

const EXCEL_MAX_ROW = 1048576;

// #639 parity: a worksheet cell whose whole text is one unformatted numeric merge
// value becomes a numeric cell. The server wraps such values in these
// private-use characters; the renderer does the same per row.
export const XL_NUM_OPEN = '\uE000';
export const XL_NUM_CLOSE = '\uE001';

// A1 reference or range, not preceded by a name/number character or a sheet
// qualifier. Mirrors DocGenService.XL_FORMULA_REF without lookbehind: the
// preceding character (or start) is captured in group 1 and written back.
const XL_FORMULA_REF =
    /(^|[^A-Za-z0-9_.!$\\])(\$?)([A-Z]{1,3})(\$?)([0-9]{1,7})(?::(\$?)([A-Z]{1,3})(\$?)([0-9]{1,7}))?(?![A-Za-z0-9_(![])/g;
// Whole-row range (8:8, $1:$7). Mirrors DocGenService.XL_FORMULA_ROW_RANGE.
const XL_FORMULA_ROW_RANGE = /(^|[^A-Za-z0-9_.!$\\:])(\$?)([0-9]{1,7}):(\$?)([0-9]{1,7})(?![A-Za-z0-9_(!.[:])/g;
const XL_NUMBER_LITERAL = /^-?[0-9]+(?:\.[0-9]+)?(?:E[-+]?[0-9]+)?$/;
// Characters XML 1.0 forbids; a single one makes Excel/PowerPoint reject the file.
// eslint-disable-next-line no-control-regex
const XML_INVALID_CHARS = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\uFFFE\uFFFF]/g;

function shiftRow(row, absolute, rowShift) {
    if (absolute) {
        return row;
    }
    const shifted = row + rowShift;
    return shifted >= 1 && shifted <= EXCEL_MAX_ROW ? shifted : row;
}

function shiftSegment(segment, rowShift) {
    if (!segment) {
        return segment;
    }
    let out = segment;
    if (out.includes(':')) {
        out = out.replace(XL_FORMULA_ROW_RANGE, (match, pre, abs1, row1, abs2, row2) => {
            const from = Number(row1);
            const to = Number(row2);
            if (from < 1 || to < 1 || from > EXCEL_MAX_ROW || to > EXCEL_MAX_ROW) {
                return match;
            }
            return `${pre}${abs1}${shiftRow(from, abs1 === '$', rowShift)}:${abs2}${shiftRow(to, abs2 === '$', rowShift)}`;
        });
    }
    return out.replace(XL_FORMULA_REF, (match, pre, c1, col1, r1, row1, c2, col2, r2, row2) => {
        const start = Number(row1);
        if (start < 1 || start > EXCEL_MAX_ROW) {
            return match;
        }
        let ref = `${pre}${c1}${col1}${r1}${shiftRow(start, r1 === '$', rowShift)}`;
        if (col2 !== undefined) {
            ref += `:${c2}${col2}${r2}${shiftRow(Number(row2), r2 === '$', rowShift)}`;
        }
        return ref;
    });
}

function unescapeXml(text) {
    return text
        .replace(/&lt;/g, '<')
        .replace(/&gt;/g, '>')
        .replace(/&quot;/g, '"')
        .replace(/&apos;/g, "'")
        .replace(/&amp;/g, '&');
}

function escapeXmlText(text) {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

/**
 * Shifts every relative row reference in one formula by rowShift rows: Excel's
 * fill-down. String literals, quoted sheet names and [table column] references
 * are copied verbatim, as DocGenService.rewriteExcelFormulaRefs does.
 * @param {string} formula XML-escaped formula text (the content of <f>)
 * @param {number} rowShift Rows to move down
 * @returns {string} XML-escaped formula
 */
export function shiftExcelFormulaRows(formula, rowShift) {
    if (!formula || !rowShift) {
        return formula;
    }
    const plain = unescapeXml(formula);
    const out = [];
    const n = plain.length;
    let i = 0;
    let segStart = 0;
    while (i < n) {
        const ch = plain[i];
        if (ch === '[') {
            out.push(shiftSegment(plain.substring(segStart, i), rowShift));
            let depth = 0;
            let k = i;
            while (k < n) {
                const bc = plain[k];
                if (bc === "'" && depth > 0) {
                    k += 2;
                    continue;
                }
                if (bc === '[') {
                    depth++;
                } else if (bc === ']') {
                    depth--;
                    if (depth === 0) {
                        break;
                    }
                }
                k++;
            }
            const end = Math.min(k + 1, n);
            out.push(plain.substring(i, end));
            i = end;
            segStart = i;
            continue;
        }
        if (ch === '"' || ch === "'") {
            out.push(shiftSegment(plain.substring(segStart, i), rowShift));
            let j = i + 1;
            while (j < n) {
                if (plain[j] === ch) {
                    if (j + 1 < n && plain[j + 1] === ch) {
                        j += 2;
                        continue;
                    }
                    break;
                }
                j++;
            }
            const end = Math.min(j + 1, n);
            out.push(plain.substring(i, end));
            i = end;
            segStart = i;
            continue;
        }
        i++;
    }
    out.push(shiftSegment(plain.substring(segStart), rowShift));
    return escapeXmlText(out.join(''));
}

/**
 * Record k's copy of the server-prepared first row: row and cell numbers set
 * to startRow + k, formulas filled down k rows.
 * @param {string} rowXml giantLoopBodyXml (one <row>, first output row)
 * @param {number} startRow giantStartRow
 * @param {number} k Zero-based record index
 * @returns {string}
 */
export function cloneExcelRow(rowXml, startRow, k) {
    const rowNumber = startRow + k;
    let xml = rowXml
        .replace(/(<row\b[^>]*?\sr=")\d+(")/, `$1${rowNumber}$2`)
        .replace(/(<c\b[^>]*?\sr="[A-Z]+)\d+(")/g, `$1${rowNumber}$2`);
    if (k > 0 && xml.includes('<f')) {
        xml = xml.replace(
            /(<f(?:\s[^>]*)?>)([^<]*)(<\/f>)/g,
            (match, open, text, close) => open + shiftExcelFormulaRows(text, k) + close
        );
    }
    return xml;
}

/**
 * Turns each inline-string cell whose whole text is one marked number into a
 * numeric cell, and strips any marker left in mixed text. Mirrors
 * DocGenService.finalizeExcelNumericCells.
 * @param {string} xml
 * @returns {string}
 */
export function finalizeExcelNumericCells(xml) {
    if (!xml || !xml.includes(XL_NUM_OPEN)) {
        return xml;
    }
    return xml
        .replace(
            /(<c\b[^>]*?) t="inlineStr"([^>]*)><is><t(?:\s[^>]*)?>\uE000([^\uE000\uE001<]*)\uE001<\/t><\/is><\/c>/g,
            (match, before, after, num) => (XL_NUMBER_LITERAL.test(num) ? `${before}${after}><v>${num}</v></c>` : match)
        )
        .split(XL_NUM_OPEN)
        .join('')
        .split(XL_NUM_CLOSE)
        .join('');
}

/** Removes characters XML 1.0 does not allow. */
export function stripInvalidXmlChars(value) {
    return value.replace(XML_INVALID_CHARS, '');
}
