/**
 * #796 — column widths for the My Templates list.
 *
 * The table always reaches the right edge of its box, like a Salesforce list view.
 * Every column gets an explicit width: when lightning-datatable is left to size a
 * column itself, it measures its own width once and does not catch up when the zoom
 * or window changes, which left an empty grey band beside the table.
 *
 * - With no widths dragged by the user, the columns grow or shrink in proportion to
 *   their initialWidth when there is room (down to 90% of it), and the list scrolls
 *   sideways at those widths when there is not.
 * - Widths the user dragged keep their proportions as the box changes.
 * - The fill column (Description) takes whatever is left. Once the user has sized
 *   the fill column itself, it keeps that width and the fixed-width column (the ▼
 *   actions) takes the space left instead, back to its own width when there is none.
 *
 * @param {Object[]} columns     datatable columns; one may carry fixedWidth.
 * @param {string}   fillField   fieldName of the column that fills the space.
 * @param {number}   available   width inside the box, in px.
 * @param {Object}   [userLayout] { widths, at, fillSet }: the widths the user left,
 *                                the box width then, and whether the fill column was
 *                                the one dragged last.
 * @param {Object}   options     { minWidth, fillWidth }: the datatable's minimum
 *                                column width, and the fill column's normal width.
 * @returns {number[]} one width per column (the fixed column's is its fixedWidth).
 */
export function templateColumnWidths(columns, fillField, available, userLayout, options) {
    const { minWidth, fillWidth } = options;
    const fixed = columns.findIndex((column) => column.fixedWidth);
    const fixedBase = fixed >= 0 ? columns[fixed].fixedWidth : 0;
    const fill = columns.findIndex((column) => column.fieldName === fillField);
    const sized = columns.map((column, index) => index).filter((index) => index !== fixed);
    const rest = sized.filter((index) => index !== fill);
    const room = available - fixedBase;
    const base = columns.map((column) => column.initialWidth || fillWidth);

    let widths = base;
    const hasUserLayout =
        Boolean(userLayout) && Array.isArray(userLayout.widths) && userLayout.widths.length === columns.length;
    if (hasUserLayout) {
        const ratio = userLayout.at > 0 ? available / userLayout.at : 1;
        widths = userLayout.widths.map((width) => Math.max(minWidth, Math.floor(width * ratio)));
    } else {
        const total = sized.reduce((sum, index) => sum + base[index], 0);
        if (room >= total * 0.9) {
            widths = base.map((width) => Math.max(minWidth, Math.floor((width * room) / total)));
        }
    }

    const others = rest.reduce((sum, index) => sum + widths[index], 0);
    const result = widths.slice();
    let fixedWidth = fixedBase;
    if (hasUserLayout && userLayout.fillSet) {
        fixedWidth += Math.max(0, room - others - widths[fill]);
    } else if (fill >= 0) {
        result[fill] = Math.max(widths[fill], Math.max(minWidth, room - others));
    }
    if (fixed >= 0) {
        result[fixed] = fixedWidth;
    }
    return result;
}

/**
 * The column a user drag changed: the one, other than the fixed column, whose width
 * moved by more than a pixel from what was applied. When several moved (the datatable
 * can nudge a neighbour), the largest change wins. -1 when nothing moved.
 */
export function draggedColumn(columns, before, after) {
    let dragged = -1;
    let biggest = 1;
    after.forEach((width, index) => {
        if (columns[index].fixedWidth || typeof before[index] !== 'number') {
            return;
        }
        const change = Math.abs(width - before[index]);
        if (change > biggest) {
            biggest = change;
            dragged = index;
        }
    });
    return dragged;
}
