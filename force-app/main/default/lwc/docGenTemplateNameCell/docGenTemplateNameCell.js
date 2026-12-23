import { LightningElement, api } from 'lwc';

/**
 * #796 — the Name cell of the My Templates list (see docGenTemplateDatatable).
 * The whole cell is a button; a click or Enter opens the template by firing
 * `templateopen` with the row Id.
 *
 * Keyboard: the datatable keeps the grid as one tab stop. The cell's host carries
 * data-navigation="enable", so the datatable hands it focus (and its tabindex) when
 * the user moves into the cell; delegatesFocus passes that focus on to the button.
 */
export default class DocGenTemplateNameCell extends LightningElement {
    static delegatesFocus = true;

    @api value;
    @api rowId;

    get label() {
        return this.value == null ? '' : String(this.value);
    }

    get buttonTitle() {
        return 'Open ' + this.label;
    }

    // The press is kept from the datatable, so it does not mark the cell as the
    // grid's selected cell (the dark outline). The default is left alone, so the
    // name can still be selected with the mouse and copied.
    handleMouseDown(event) {
        event.stopPropagation();
    }

    handleClick(event) {
        event.stopPropagation();
        // Dragging across the name to select it ends in a click; that should copy,
        // not open the template.
        const selection = window.getSelection ? window.getSelection() : null;
        if (selection && String(selection).length > 0 && event.detail > 0) {
            return;
        }
        this.open();
    }

    // The datatable uses Enter for its grid navigation, so a key press on the
    // button never becomes a click. Open the template here instead.
    handleKeydown(event) {
        if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            event.stopPropagation();
            this.open();
        }
    }

    open() {
        this.dispatchEvent(
            new CustomEvent('templateopen', { bubbles: true, composed: true, detail: { rowId: this.rowId } })
        );
    }
}
