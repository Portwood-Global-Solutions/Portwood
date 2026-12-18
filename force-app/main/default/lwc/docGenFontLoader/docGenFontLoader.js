/** Load the exact Salesforce File version without routing font bytes through Apex. */
const loaded = new Map();
/**
 * #747 — Custom fonts are retired: hidden everywhere an author picks, pastes or
 * manages one. Font face data is still loaded so templates that ALREADY use a
 * custom font keep previewing and rendering exactly as before; only new use is
 * hidden. Flip to true to bring the feature back.
 */
export const CUSTOM_FONTS_ENABLED = false;

/**
 * The same menu in every document editor. While custom fonts are retired, a
 * custom face is listed only when it is one of `inUse` (the current selection),
 * so an existing selection still shows its name instead of "Choose a font".
 */
export function fontPickerOptions(builtins, faces = [], inUse = []) {
    const weights = {
        100: 'Thin',
        200: 'Extra light',
        300: 'Light',
        400: 'Regular',
        500: 'Medium',
        600: 'Semibold',
        700: 'Bold',
        800: 'Extra bold',
        900: 'Black'
    };
    return [
        ...builtins.map((font) => ({
            ...font,
            fontFamily: font.fontFamily || font.value,
            detail: font.detail || 'Built-in',
            section: font.section || 'Canvas fonts'
        })),
        ...faces
            .filter((face) => face.selectable && face.key && face.label)
            .filter((face) => CUSTOM_FONTS_ENABLED || inUse.includes('face:' + face.key))
            .map((face) => ({
                label: face.label,
                value: 'face:' + face.key,
                fontFace: face,
                detail: [weights[face.weight] || face.weight, face.style === 'italic' ? 'Italic' : '']
                    .filter(Boolean)
                    .join(' '),
                section: CUSTOM_FONTS_ENABLED ? 'Approved custom fonts' : 'Custom font in use'
            }))
    ];
}
export function loadFontFace(face) {
    if (!face?.previewUrl || !face?.previewFamily) return Promise.resolve();
    if (!/^\/sfc\/dist\/version\/download\//.test(face.previewUrl) || /[\\\r\n]/.test(face.previewUrl))
        return Promise.reject(new Error('Font previews must use Salesforce Files.'));
    if (!loaded.has(face.key)) {
        const promise = (async () => {
            const response = await fetch(face.previewUrl, { credentials: 'include' });
            if (!response.ok) throw new Error('Font File download failed (' + response.status + ').');
            const font = new FontFace(face.previewFamily, await response.arrayBuffer(), {
                weight: String(face.weight),
                style: face.style
            });
            await font.load();
            document.fonts.add(font);
        })();
        loaded.set(face.key, promise);
        promise.catch(() => loaded.delete(face.key));
    }
    return loaded.get(face.key);
}
