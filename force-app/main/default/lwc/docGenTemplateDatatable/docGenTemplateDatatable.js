import LightningDatatable from 'lightning/datatable';
import templateNameCell from './templateNameCell.html';

/**
 * #796 — the My Templates list. Its Name column uses the 'templateName' type: a
 * cell (docGenTemplateNameCell) whose whole area is a button that opens the
 * template. The cell fires a bubbling, composed `templateopen` event with the row
 * Id, and docGenAdmin listens for it on this element. A mouse click is kept from
 * the base datatable, so the cell is not drawn as the grid's selected cell.
 * Sorting, column resizing and the ▼ row actions stay with the base datatable.
 *
 * Column usage:
 *   { type: 'templateName', fieldName: 'Name', sortable: true, hideDefaultActions: true,
 *     typeAttributes: { rowId: { fieldName: 'Id' } } }
 */
export default class DocGenTemplateDatatable extends LightningDatatable {
    static customTypes = {
        templateName: {
            template: templateNameCell,
            standardCellLayout: true,
            typeAttributes: ['rowId']
        }
    };
}
