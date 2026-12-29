/**
 * #780 — the drawing marks a signer adds on the signing page (pen, box, circle,
 * arrow, line, text, highlight, stamp), and the switches that turn the tools on.
 *
 * Marks travel as JSON in PDF points (user space, bottom-left origin), the same
 * coordinates signature placements use, so zoom and page rotation never move them:
 *
 *   {"v":1,
 *    "pages":{"1":[x0,y0,x1,y1]},              page box of every page that has marks
 *    "marks":[{"t":"pen","p":1,"c":"red","w":2,"pts":[x,y,x,y,...]},
 *             {"t":"text","p":1,"c":"blue","fs":12,"r":0,"pts":[x,y],"s":"Check"},
 *             {"t":"stamp","p":1,"c":"green","fs":14,"r":0,"pts":[x,y],"s":"Approved"}]}
 *
 * The browser draws the marks into the PDF it signs (or into the markup PDF saved on
 * decline); the server keeps a checked copy on the signer for the audit trail and the
 * certificate. Nothing here trusts the browser: every value is checked and the JSON is
 * rebuilt from the checked values, so unknown keys never reach the database.
 *
 * Inherited sharing: no queries or DML, only parsing.
 */
public inherited sharing class DocGenSignerMarkup {
    public static final Integer MAX_JSON_CHARS = 102400; // 100 KB
    public static final Integer MAX_MARKS = 500;
    public static final Integer MAX_TEXT = 500;
    public static final Integer MAX_POINTS = 2000; // x,y pairs in one pen stroke
    public static final Integer MAX_PAGE = 2000;
    public static final Decimal MAX_PAGE_SIDE = 20000; // same bound Prepare PDF uses
    public static final Decimal EDGE_TOLERANCE = 1; // points; a stroke may touch the edge

    public static final Set<String> TOOLS = new Set<String>{
        'pen',
        'box',
        'circle',
        'arrow',
        'line',
        'text',
        'highlight',
        'stamp'
    };
    public static final Set<String> COLORS = new Set<String>{ 'red', 'blue', 'green', 'black' };
    /** Predefined stamps only: no image uploads in v1. */
    public static final List<String> STAMPS = new List<String>{
        'Approved',
        'Approved with changes',
        'Revise',
        'Rejected'
    };
    private static final Set<String> TWO_POINT_TOOLS = new Set<String>{ 'box', 'circle', 'arrow', 'line', 'highlight' };
    private static final Set<String> ANCHORED_TOOLS = new Set<String>{ 'text', 'stamp' };
    private static final Set<Integer> ROTATIONS = new Set<Integer>{ 0, 90, 180, 270 };

    /** A message the signer can act on; the page shows it as it is. */
    public class MarkupException extends Exception {
    }

    /**
     * Drawing shows when ANY switch is on, the same way as the #776 comment box: the
     * org-wide switch turns it on for every signing page; while it is off, a template or a
     * request can turn it on for its own signing pages. All three are unchecked by default,
     * so nothing changes on upgrade. Resolved live, so flipping a switch also reaches
     * requests that already went out.
     */
    public static Boolean isEnabled(Boolean templateEnabled, Boolean requestEnabled) {
        DocGen_Settings__c settings = DocGen_Settings__c.getOrgDefaults();
        Boolean orgAllows = settings != null && settings.Signature_Allow_Drawing__c == true;
        return orgAllows || templateEnabled == true || requestEnabled == true;
    }

    /**
     * Checks markup JSON and returns it rebuilt from the checked values, or null when it
     * holds no marks. Throws MarkupException with a message for the signer.
     */
    public static String normalize(String markupJson) {
        if (String.isBlank(markupJson)) {
            return null;
        }
        if (markupJson.length() > MAX_JSON_CHARS) {
            throw new MarkupException('Your drawing is too large to save. Remove some marks and try again.');
        }
        Map<String, Object> root;
        try {
            root = (Map<String, Object>) JSON.deserializeUntyped(markupJson);
        } catch (Exception ex) {
            throw new MarkupException('Your drawing marks could not be read. Reload the page and try again.');
        }
        if (root == null) {
            return null;
        }
        Object rawMarks = root.get('marks');
        if (rawMarks == null) {
            return null;
        }
        if (!(rawMarks instanceof List<Object>)) {
            throw invalid();
        }
        List<Object> marks = (List<Object>) rawMarks;
        if (marks.isEmpty()) {
            return null;
        }
        if (marks.size() > MAX_MARKS) {
            throw new MarkupException('You can add at most ' + MAX_MARKS + ' marks. Remove some marks and try again.');
        }
        Map<Integer, List<Decimal>> boxes = readPages(root.get('pages'));

        List<Object> cleanMarks = new List<Object>();
        Set<Integer> usedPages = new Set<Integer>();
        for (Object item : marks) {
            Map<String, Object> mark = asMap(item);
            Map<String, Object> clean = readMark(mark, boxes);
            usedPages.add((Integer) clean.get('p'));
            cleanMarks.add(clean);
        }
        Map<String, Object> cleanPages = new Map<String, Object>();
        for (Integer page : usedPages) {
            cleanPages.put(String.valueOf(page), boxes.get(page));
        }
        return JSON.serialize(new Map<String, Object>{ 'v' => 1, 'pages' => cleanPages, 'marks' => cleanMarks });
    }

    /** Number of marks in checked markup JSON (0 when blank or unreadable). */
    public static Integer countMarks(String markupJson) {
        List<Object> marks = storedMarks(markupJson);
        return marks.size();
    }

    /**
     * One certificate line for a signer's marks, e.g.
     * "3 marks on pages 1, 4. Stamp: Approved". Null when there are none. Only counts,
     * page numbers and the predefined stamp labels: free text never reaches the
     * certificate, so nothing a signer typed has to be escaped there.
     */
    public static String summary(String markupJson) {
        List<Object> marks = storedMarks(markupJson);
        if (marks.isEmpty()) {
            return null;
        }
        Set<Integer> pages = new Set<Integer>();
        List<String> stampLabels = new List<String>();
        for (Object item : marks) {
            if (!(item instanceof Map<String, Object>)) {
                continue;
            }
            Map<String, Object> mark = (Map<String, Object>) item;
            Object page = mark.get('p');
            if (page instanceof Integer) {
                pages.add((Integer) page);
            } else if (page instanceof Decimal) {
                pages.add(((Decimal) page).intValue());
            }
            Object label = mark.get('s');
            if ('stamp'.equals(mark.get('t')) && label instanceof String && STAMPS.contains((String) label)) {
                if (!stampLabels.contains((String) label)) {
                    stampLabels.add((String) label);
                }
            }
        }
        List<Integer> sortedPages = new List<Integer>(pages);
        sortedPages.sort();
        List<String> pageText = new List<String>();
        for (Integer page : sortedPages) {
            pageText.add(String.valueOf(page));
        }
        String line =
            marks.size() +
            (marks.size() == 1 ? ' mark' : ' marks') +
            (sortedPages.size() == 1 ? ' on page ' : ' on pages ') +
            String.join(pageText, ', ');
        if (!stampLabels.isEmpty()) {
            line += '. ' + (stampLabels.size() == 1 ? 'Stamp: ' : 'Stamps: ') + String.join(stampLabels, ', ');
        }
        return line;
    }

    private static List<Object> storedMarks(String markupJson) {
        if (String.isBlank(markupJson)) {
            return new List<Object>();
        }
        try {
            Object root = JSON.deserializeUntyped(markupJson);
            if (root instanceof Map<String, Object>) {
                Object marks = ((Map<String, Object>) root).get('marks');
                if (marks instanceof List<Object>) {
                    return (List<Object>) marks;
                }
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'Portwood: stored markup unreadable: ' + ex.getMessage());
        }
        return new List<Object>();
    }

    private static Map<Integer, List<Decimal>> readPages(Object rawPages) {
        Map<String, Object> pages = asMap(rawPages);
        Map<Integer, List<Decimal>> boxes = new Map<Integer, List<Decimal>>();
        for (String key : pages.keySet()) {
            Integer page;
            try {
                page = Integer.valueOf(key);
            } catch (Exception ex) {
                throw invalid();
            }
            if (page == null || page < 1 || page > MAX_PAGE) {
                throw invalid();
            }
            List<Decimal> box = numbers(pages.get(key), 4, 4);
            Decimal width = box[2] - box[0];
            Decimal height = box[3] - box[1];
            if (width <= 0 || height <= 0 || width > MAX_PAGE_SIDE || height > MAX_PAGE_SIDE) {
                throw invalid();
            }
            for (Decimal value : box) {
                if (value.abs() > MAX_PAGE_SIDE * 2) {
                    throw invalid();
                }
            }
            boxes.put(page, box);
        }
        return boxes;
    }

    private static Map<String, Object> readMark(Map<String, Object> mark, Map<Integer, List<Decimal>> boxes) {
        String tool = stringValue(mark.get('t'));
        if (!TOOLS.contains(tool)) {
            throw invalid();
        }
        Integer page = integerValue(mark.get('p'));
        if (page == null || !boxes.containsKey(page)) {
            throw new MarkupException(
                'A drawing mark is on a page that is not in this document. Reload the page and try again.'
            );
        }
        String color = stringValue(mark.get('c'));
        if (!COLORS.contains(color)) {
            throw invalid();
        }
        List<Decimal> box = boxes.get(page);

        Map<String, Object> clean = new Map<String, Object>{ 't' => tool, 'p' => page, 'c' => color };
        List<Decimal> points;
        if (tool == 'pen') {
            points = numbers(mark.get('pts'), 4, MAX_POINTS * 2);
        } else if (TWO_POINT_TOOLS.contains(tool)) {
            points = numbers(mark.get('pts'), 4, 4);
        } else {
            points = numbers(mark.get('pts'), 2, 2);
        }
        if (Math.mod(points.size(), 2) != 0) {
            throw invalid();
        }
        for (Integer i = 0; i < points.size(); i += 2) {
            if (
                points[i] < box[0] - EDGE_TOLERANCE ||
                points[i] > box[2] + EDGE_TOLERANCE ||
                points[i + 1] < box[1] - EDGE_TOLERANCE ||
                points[i + 1] > box[3] + EDGE_TOLERANCE
            ) {
                throw new MarkupException(
                    'A drawing mark is outside the page. Undo it or reload the page and try again.'
                );
            }
        }
        clean.put('pts', points);

        if (ANCHORED_TOOLS.contains(tool)) {
            Decimal size = decimalValue(mark.get('fs'));
            if (size == null || size < 4 || size > 400) {
                throw invalid();
            }
            clean.put('fs', size.setScale(2, System.RoundingMode.HALF_UP));
            Integer rotation = integerValue(mark.get('r'));
            if (rotation == null) {
                rotation = 0;
            }
            if (!ROTATIONS.contains(rotation)) {
                throw invalid();
            }
            clean.put('r', rotation);
            String label = mark.get('s') instanceof String ? (String) mark.get('s') : null;
            if (tool == 'stamp') {
                if (label == null || !STAMPS.contains(label)) {
                    throw new MarkupException('Choose one of the listed stamps.');
                }
            } else {
                if (String.isBlank(label)) {
                    throw new MarkupException('A text note is empty. Type a note or undo it.');
                }
                if (label.length() > MAX_TEXT) {
                    throw new MarkupException('A text note can be at most ' + MAX_TEXT + ' characters.');
                }
            }
            clean.put('s', label);
        } else {
            Decimal width = decimalValue(mark.get('w'));
            if (width == null || width < 0.25 || width > 60) {
                throw invalid();
            }
            clean.put('w', width.setScale(2, System.RoundingMode.HALF_UP));
        }
        return clean;
    }

    private static List<Decimal> numbers(Object raw, Integer minCount, Integer maxCount) {
        if (!(raw instanceof List<Object>)) {
            throw invalid();
        }
        List<Object> values = (List<Object>) raw;
        if (values.size() < minCount || values.size() > maxCount) {
            throw invalid();
        }
        List<Decimal> result = new List<Decimal>();
        for (Object value : values) {
            Decimal parsed = decimalValue(value);
            if (parsed == null) {
                throw invalid();
            }
            result.add(parsed.setScale(2, System.RoundingMode.HALF_UP));
        }
        return result;
    }

    private static Map<String, Object> asMap(Object raw) {
        if (raw instanceof Map<String, Object>) {
            return (Map<String, Object>) raw;
        }
        throw invalid();
    }

    private static String stringValue(Object raw) {
        return raw instanceof String ? (String) raw : null;
    }

    private static Decimal decimalValue(Object raw) {
        if (raw instanceof Decimal) {
            return (Decimal) raw;
        }
        if (raw instanceof Integer) {
            return Decimal.valueOf((Integer) raw);
        }
        if (raw instanceof Long) {
            return Decimal.valueOf((Long) raw);
        }
        if (raw instanceof Double) {
            return Decimal.valueOf((Double) raw);
        }
        return null;
    }

    private static Integer integerValue(Object raw) {
        Decimal parsed = decimalValue(raw);
        if (parsed == null || parsed != parsed.setScale(0, System.RoundingMode.DOWN)) {
            return null;
        }
        return parsed.intValue();
    }

    private static MarkupException invalid() {
        return new MarkupException('Your drawing marks could not be saved. Reload the page and try again.');
    }
}
