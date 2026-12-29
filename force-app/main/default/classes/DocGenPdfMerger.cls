/**
 * Native PDF page merger. Supports classic and streamed cross-reference tables,
 * compressed objects, inherited page resources and nonzero object generations.
 * Binary page/image streams remain byte-for-byte intact. No external processing.
 */
global with sharing class DocGenPdfMerger {
    global class DocGenPdfMergeException extends Exception {
    }

    private class OutputObject {
        Integer objNum;
        DocGenPdfDocument.Value value;
        String streamHex;
        OutputObject(Integer objNum, DocGenPdfDocument.Value value, String streamHex) {
            this.objNum = objNum;
            this.value = value;
            this.streamHex = streamHex;
        }
    }

    private class Packet {
        Integer next = 3;
        Integer count = 0;
        List<OutputObject> objects = new List<OutputObject>();
        List<DocGenPdfDocument.Value> kids = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> fields = new List<DocGenPdfDocument.Value>();
        DocGenPdfDocument.Value resources = DocGenPdfDocument.dictValue();
        Map<String, Integer> fonts = new Map<String, Integer>();
        Boolean needAppearances = false;
        Map<String, Integer> outputRefs = new Map<String, Integer>{ '@1' => 1, '@2' => 2 };
        // Optional content (PDF layers) collected from every part (#658).
        List<DocGenPdfDocument.Value> ocgs = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> ocOff = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> ocOrder = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> ocLocked = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> ocRbGroups = new List<DocGenPdfDocument.Value>();
        List<DocGenPdfDocument.Value> ocAutoStates = new List<DocGenPdfDocument.Value>();
        // Named destinations (hex of the packet name -> destination) and bookmarks (#659).
        Map<String, DocGenPdfDocument.Value> dests = new Map<String, DocGenPdfDocument.Value>();
        Integer outlineRoot;
        DocGenPdfDocument.Value outlineFirst;
        DocGenPdfDocument.Value outlineLastRef;
        DocGenPdfDocument.Value outlineLast;
        Integer outlineCount = 0;
    }

    global static Blob mergePdfs(List<Blob> pdfs, Boolean padOddDocuments) {
        if (pdfs == null || pdfs.isEmpty())
            throw new DocGenPdfMergeException('No PDFs supplied to merge.');
        if (pdfs.size() == 1 && padOddDocuments != true)
            return pdfs[0];
        Packet packet = new Packet();
        for (Integer i = 0; i < pdfs.size(); i++) {
            addPart(packet, pdfs[i], padOddDocuments == true, i + 1);
        }
        return finish(packet);
    }

    public static Blob mergeAroundPdf(List<Id> before, Blob primary, List<Id> after) {
        Packet packet = new Packet();
        appendVersions(packet, before, false, 0);
        addPart(packet, primary, false, before.size() + 1);
        appendVersions(packet, after, false, before.size() + 1);
        return finish(packet);
    }

    /** Exact versions, in caller order. Duplicate IDs intentionally repeat pages. */
    global static Blob mergePdfCvs(List<Id> partCvIds, Boolean padOddDocuments) {
        if (partCvIds == null || partCvIds.isEmpty())
            throw new DocGenPdfMergeException('No PDFs supplied to merge.');
        Packet packet = new Packet();
        appendVersions(packet, partCvIds, padOddDocuments, 0);
        return finish(packet);
    }

    private static void appendVersions(Packet packet, List<Id> partCvIds, Boolean padOddDocuments, Integer offset) {
        // Bound query count for bulk packets, while releasing each chunk before
        // loading the next. Flow performs metadata/aggregate-size checks first.
        for (Integer start = 0; start < partCvIds.size(); start += 40) {
            List<Id> chunk = new List<Id>();
            for (Integer i = start; i < Math.min(start + 40, partCvIds.size()); i++)
                chunk.add(partCvIds[i]);
            Map<Id, ContentVersion> loaded = new Map<Id, ContentVersion>(
                [SELECT Id, VersionData FROM ContentVersion WHERE Id IN :chunk WITH USER_MODE]
            );
            for (Integer i = 0; i < chunk.size(); i++) {
                ContentVersion cv = loaded.get(chunk[i]);
                if (cv == null)
                    throw new DocGenPdfMergeException('A source ContentVersion is missing or inaccessible.');
                addPart(packet, cv.VersionData, padOddDocuments == true, offset + start + i + 1);
            }
        }
    }

    private static void addPart(Packet packet, Blob input, Boolean pad, Integer partNumber) {
        try {
            addPartCore(packet, input, pad, partNumber);
        } catch (DocGenPdfDocument.PdfException e) {
            throw new DocGenPdfMergeException(e.getMessage());
        }
    }

    private static void addPartCore(Packet packet, Blob input, Boolean pad, Integer partNumber) {
        DocGenPdfDocument doc = new DocGenPdfDocument(input);
        DocGenPdfDocument.Value form = doc.resolve(doc.catalog.entries.get('AcroForm'));
        if (form != null && form.kind != 'dict')
            throw new DocGenPdfMergeException('Invalid PDF form dictionary.');
        if (form != null && form.entries.containsKey('XFA')) {
            throw new DocGenPdfMergeException('XFA forms cannot be merged. Export a standard PDF copy first.');
        }
        if (doc.catalog.entries.containsKey('Perms')) {
            throw new DocGenPdfMergeException('Certified PDFs cannot be merged while preserving their certification.');
        }
        Set<String> fontPrograms = new Set<String>();
        for (DocGenPdfDocument.PdfObject obj : doc.objects.values()) {
            if (obj.value.kind != 'dict')
                continue;
            if (DocGenPdfDocument.name(obj.value.entries.get('FT')) == 'Sig' && obj.value.entries.containsKey('V')) {
                throw new DocGenPdfMergeException(
                    'Digitally signed PDFs cannot be merged while preserving their signatures.'
                );
            }
            for (String key : new List<String>{ 'FontFile', 'FontFile2', 'FontFile3' }) {
                DocGenPdfDocument.Value ref = obj.value.entries.get(key);
                if (ref != null && ref.kind == 'ref')
                    fontPrograms.add(ref.key);
            }
        }

        Map<String, Integer> remap = new Map<String, Integer>();
        Set<String> dropped = new Set<String>();
        List<String> keys = new List<String>(doc.objects.keySet());
        keys.sort();
        Map<String, Integer> identity = new Map<String, Integer>();
        for (String key : keys)
            identity.put(key, Integer.valueOf(key.split(' ')[0]));
        for (String key : keys) {
            DocGenPdfDocument.PdfObject obj = doc.objects.get(key);
            String type = obj.value.kind == 'dict' ? DocGenPdfDocument.name(obj.value.entries.get('Type')) : null;
            if (type == 'Catalog' || type == 'ObjStm' || type == 'XRef')
                continue;
            if (fontPrograms.contains(key) && obj.streamHex != null) {
                String fingerprint = EncodingUtil.convertToHex(
                    Crypto.generateDigest(
                        'SHA-256',
                        Blob.valueOf(DocGenPdfDocument.write(obj.value, identity) + '~' + obj.streamHex)
                    )
                );
                if (packet.fonts.containsKey(fingerprint)) {
                    remap.put(key, packet.fonts.get(fingerprint));
                    dropped.add(key);
                    continue;
                }
                packet.fonts.put(fingerprint, packet.next);
            }
            remap.put(key, packet.next);
            packet.outputRefs.put('@' + packet.next, packet.next++);
        }

        // Keep each original page tree below the packet root. This preserves all
        // inherited Resources, MediaBox, CropBox and Rotate values.
        Map<String, DocGenPdfDocument.Value> lastAttributes = new Map<String, DocGenPdfDocument.Value>();
        if (pad && Math.mod(doc.pageList.size(), 2) == 1) {
            for (String attribute : new List<String>{ 'MediaBox', 'CropBox', 'Rotate' }) {
                DocGenPdfDocument.Value inheritedValue = inherited(
                    doc,
                    doc.pageList[doc.pageList.size() - 1],
                    attribute
                );
                if (inheritedValue != null)
                    lastAttributes.put(attribute, inheritedValue);
            }
            // #660: /UserUnit scales every box on the page (MediaBox [0 0 396 306] with
            // UserUnit 2 is 11 x 8.5 in). Without it the blank used the same numbers at
            // the default unit and came out half as wide and half as tall. UserUnit is
            // not inherited, so read it from the last page itself.
            DocGenPdfDocument.Value lastPage = doc.resolve(doc.pageList[doc.pageList.size() - 1]);
            if (lastPage != null && lastPage.kind == 'dict') {
                DocGenPdfDocument.Value userUnit = doc.resolve(lastPage.entries.get('UserUnit'));
                if (userUnit != null && userUnit.kind == 'numeric')
                    lastAttributes.put('UserUnit', userUnit);
            }
        }
        DocGenPdfDocument.Value pageRoot = doc.resolve(doc.pages);
        pageRoot.entries.put('Parent', outputRef(1));
        packet.kids.add(outputRef(remap.get(doc.pages.key)));
        packet.count += doc.pageList.size();
        if (form != null)
            mergeForm(packet, doc, form, partNumber);
        mergeOptionalContent(packet, doc, remap);
        mergeNamedDestinations(packet, doc, remap, partNumber);
        mergeOutlines(packet, doc, remap);

        for (String key : keys) {
            if (!remap.containsKey(key) || dropped.contains(key))
                continue;
            DocGenPdfDocument.PdfObject obj = doc.objects.get(key);
            remapValues(obj.value, remap, 0);
            if (obj.streamHex != null)
                obj.value.entries.put('Length', DocGenPdfDocument.numberValue(obj.streamHex.length() / 2));
            packet.objects.add(new OutputObject(remap.get(key), obj.value, obj.streamHex));
        }
        if (pad && Math.mod(doc.pageList.size(), 2) == 1) {
            // Resolve and copy the inherited box before discarding the source.
            DocGenPdfDocument.Value blank = DocGenPdfDocument.dictValue();
            blank.entries.put('Type', DocGenPdfDocument.nameValue('Page'));
            blank.entries.put('Parent', outputRef(1));
            blank.entries.put('MediaBox', defaultBox());
            blank.entries.putAll(lastAttributes);
            blank.entries.put('Resources', DocGenPdfDocument.dictValue());
            Integer objNum = packet.next++;
            packet.outputRefs.put('@' + objNum, objNum);
            packet.objects.add(new OutputObject(objNum, blank, null));
            packet.kids.add(outputRef(objNum));
            packet.count++;
        }
    }

    private static DocGenPdfDocument.Value inherited(DocGenPdfDocument doc, DocGenPdfDocument.Value page, String key) {
        Set<String> seen = new Set<String>();
        while (page != null && page.kind == 'ref' && !seen.contains(page.key)) {
            seen.add(page.key);
            DocGenPdfDocument.Value value = doc.resolve(page);
            if (value.entries.containsKey(key))
                return doc.resolve(value.entries.get(key));
            page = value.entries.get('Parent');
        }
        return null;
    }

    private static void mergeForm(
        Packet packet,
        DocGenPdfDocument doc,
        DocGenPdfDocument.Value form,
        Integer partNumber
    ) {
        DocGenPdfDocument.Value sourceFields = doc.resolve(form.entries.get('Fields'));
        DocGenPdfDocument.Value needsAppearance = doc.resolve(form.entries.get('NeedAppearances'));
        if (needsAppearance != null && needsAppearance.text == 'true')
            packet.needAppearances = true;
        if (sourceFields == null)
            return;
        if (sourceFields.kind != 'array')
            throw new DocGenPdfMergeException('Invalid PDF form fields.');
        DocGenPdfDocument.Value order = doc.resolve(form.entries.get('CO'));
        if (order != null && order.kind == 'array' && !order.items.isEmpty()) {
            throw new DocGenPdfMergeException('PDF forms with calculations must be flattened before merging.');
        }
        Map<String, String> resourceNames = new Map<String, String>();
        DocGenPdfDocument.Value dr = doc.resolve(form.entries.get('DR'));
        if (dr != null) {
            if (dr.kind != 'dict')
                throw new DocGenPdfMergeException('Invalid PDF form resources.');
            for (String category : dr.entries.keySet()) {
                DocGenPdfDocument.Value resources = doc.resolve(dr.entries.get(category));
                if (resources.kind != 'dict')
                    throw new DocGenPdfMergeException('Unsupported PDF form resource category.');
                if (!packet.resources.entries.containsKey(category))
                    packet.resources.entries.put(category, DocGenPdfDocument.dictValue());
                for (String name : resources.entries.keySet()) {
                    String renamed = 'D' + partNumber + '_' + name;
                    resourceNames.put(name, renamed);
                    packet.resources.entries.get(category).entries.put(renamed, resources.entries.get(name));
                }
            }
        }
        // Namespacing prevents unrelated forms' identically named fields being
        // treated as one field. Preserve values, widget appearances and parents.
        Integer groupNumber = packet.next++;
        packet.outputRefs.put('@' + groupNumber, groupNumber);
        DocGenPdfDocument.Value fieldGroup = DocGenPdfDocument.dictValue();
        fieldGroup.entries.put('T', new DocGenPdfDocument.Value('string', '(Document_' + partNumber + ')'));
        fieldGroup.entries.put('Kids', sourceFields);
        for (String key : new List<String>{ 'DA', 'Q' }) {
            if (form.entries.containsKey(key))
                fieldGroup.entries.put(key, doc.resolve(form.entries.get(key)));
        }
        for (DocGenPdfDocument.Value field : sourceFields.items) {
            DocGenPdfDocument.Value resolved = doc.resolve(field);
            if (resolved == null || resolved.kind != 'dict')
                throw new DocGenPdfMergeException('Invalid PDF form field.');
            resolved.entries.put('Parent', outputRef(groupNumber));
        }
        for (DocGenPdfDocument.PdfObject obj : doc.objects.values()) {
            if (obj.value.kind != 'dict')
                continue;
            if (obj.value.entries.containsKey('DA')) {
                obj.value.entries.put(
                    'DA',
                    DocGenPdfDocument.renameAppearance(doc.resolve(obj.value.entries.get('DA')), resourceNames)
                );
            }
            // Field scripts refer to source field names. Do not silently change
            // their meaning by grouping names under a document prefix.
            if (obj.value.entries.containsKey('AA')) {
                throw new DocGenPdfMergeException('PDF forms with field scripts must be flattened before merging.');
            }
        }
        if (fieldGroup.entries.containsKey('DA'))
            fieldGroup.entries.put(
                'DA',
                DocGenPdfDocument.renameAppearance(fieldGroup.entries.get('DA'), resourceNames)
            );
        packet.fields.add(outputRef(groupNumber));
        // References in this fieldGroup share source Value instances and are remapped
        // when the source objects are imported immediately after this method.
        packet.objects.add(new OutputObject(groupNumber, fieldGroup, null));
    }

    /**
     * #658: the packet gets a new catalog, so each part's /OCProperties (its PDF
     * layers and which of them are off by default) used to be dropped. Content
     * still marked as belonging to a layer was then drawn by every reader, so a
     * layer saved hidden became visible. Collect each part's layers and default
     * view here; finish() writes them into the packet catalog.
     */
    private static void mergeOptionalContent(Packet packet, DocGenPdfDocument doc, Map<String, Integer> remap) {
        DocGenPdfDocument.Value props = doc.resolve(doc.catalog.entries.get('OCProperties'));
        if (props == null || props.kind != 'dict')
            return;
        List<DocGenPdfDocument.Value> partOcgs = remappedRefs(doc, props.entries.get('OCGs'), remap);
        if (partOcgs.isEmpty())
            return;
        packet.ocgs.addAll(partOcgs);
        DocGenPdfDocument.Value config = doc.resolve(props.entries.get('D'));
        if (config == null || config.kind != 'dict')
            return; // No default configuration: every layer starts on.
        // The packet's default view starts with every layer on, so a part whose
        // base state is OFF lists every layer it did not turn on as off.
        List<DocGenPdfDocument.Value> partOn = remappedRefs(doc, config.entries.get('ON'), remap);
        List<DocGenPdfDocument.Value> partOff = remappedRefs(doc, config.entries.get('OFF'), remap);
        if (DocGenPdfDocument.name(doc.resolve(config.entries.get('BaseState'))) == 'OFF') {
            Set<String> turnedOn = new Set<String>();
            for (DocGenPdfDocument.Value ref : partOn)
                turnedOn.add(ref.key);
            for (DocGenPdfDocument.Value ref : partOcgs) {
                if (!turnedOn.contains(ref.key))
                    packet.ocOff.add(ref);
            }
        } else {
            packet.ocOff.addAll(partOff);
        }
        packet.ocLocked.addAll(remappedRefs(doc, config.entries.get('Locked'), remap));
        for (String key : new List<String>{ 'Order', 'RBGroups', 'AS' }) {
            DocGenPdfDocument.Value arr = copyRemapped(doc.resolve(config.entries.get(key)), remap, 0);
            if (arr == null || arr.kind != 'array')
                continue;
            if (key == 'Order')
                packet.ocOrder.addAll(arr.items);
            else if (key == 'RBGroups')
                packet.ocRbGroups.addAll(arr.items);
            else
                packet.ocAutoStates.addAll(arr.items);
        }
    }

    /**
     * #659: the packet gets a new catalog, so each part's named destinations
     * (/Names /Dests and the older /Dests dictionary) used to be dropped. A link or
     * bookmark that jumps by name then went nowhere, while links that point at a
     * page directly kept working. Collect each part's destinations into one packet
     * name tree. A name already used by an earlier part is renamed for this part,
     * and this part's links and bookmarks are pointed at the new name.
     */
    private static void mergeNamedDestinations(
        Packet packet,
        DocGenPdfDocument doc,
        Map<String, Integer> remap,
        Integer partNumber
    ) {
        // Keys: 'n:' + hex for names from the /Dests dictionary, 's:' + hex for the
        // /Names tree. The two are separate namespaces in a PDF.
        Map<String, DocGenPdfDocument.Value> partDests = new Map<String, DocGenPdfDocument.Value>();
        DocGenPdfDocument.Value destDict = doc.destsDictionary;
        if (destDict != null && destDict.kind == 'dict') {
            for (String name : destDict.entries.keySet())
                partDests.put('n:' + DocGenPdfDocument.toHex(name), destDict.entries.get(name));
        }
        collectNameTree(doc, doc.destsNameTree, partDests, 0);
        if (partDests.isEmpty())
            return;

        List<String> partKeys = new List<String>(partDests.keySet());
        partKeys.sort();
        Map<String, String> renamed = new Map<String, String>();
        for (String partKey : partKeys) {
            DocGenPdfDocument.Value dest = copyRemapped(partDests.get(partKey), remap, 0);
            if (dest == null)
                continue;
            String base = DocGenPdfDocument.fromHex(partKey.substring(2));
            String candidate = base;
            Integer suffix = 1;
            while (packet.dests.containsKey(DocGenPdfDocument.toHex(candidate))) {
                candidate = base + '-' + partNumber + (suffix > 1 ? '-' + suffix : '');
                suffix++;
            }
            packet.dests.put(DocGenPdfDocument.toHex(candidate), dest);
            renamed.put(partKey, candidate);
        }
        for (DocGenPdfDocument.PdfObject obj : doc.objects.values())
            renameDestinationUses(obj.value, renamed, 0);
    }

    private static void collectNameTree(
        DocGenPdfDocument doc,
        DocGenPdfDocument.Value node,
        Map<String, DocGenPdfDocument.Value> out,
        Integer depth
    ) {
        if (node == null || node.kind != 'dict' || depth > 32)
            return;
        DocGenPdfDocument.Value pairs = doc.resolve(node.entries.get('Names'));
        if (pairs != null && pairs.kind == 'array') {
            for (Integer i = 0; i + 1 < pairs.items.size(); i += 2) {
                DocGenPdfDocument.Value key = doc.resolve(pairs.items[i]);
                if (key != null && key.kind == 'string')
                    out.put('s:' + DocGenPdfDocument.toHex(DocGenPdfDocument.stringText(key)), pairs.items[i + 1]);
            }
        }
        DocGenPdfDocument.Value kids = doc.resolve(node.entries.get('Kids'));
        if (kids != null && kids.kind == 'array') {
            for (DocGenPdfDocument.Value kid : kids.items)
                collectNameTree(doc, doc.resolve(kid), out, depth + 1);
        }
    }

    /**
     * Points a part's named jumps (/Dest on links and bookmarks, /D of GoTo
     * actions) at the destination's packet name. Every name is written as a
     * string, because the packet keeps a single /Names tree.
     */
    private static void renameDestinationUses(DocGenPdfDocument.Value v, Map<String, String> renamed, Integer depth) {
        if (v == null || depth > 32)
            return;
        if (v.kind == 'array') {
            for (DocGenPdfDocument.Value child : v.items)
                renameDestinationUses(child, renamed, depth + 1);
            return;
        }
        if (v.kind != 'dict')
            return;
        renameDestinationEntry(v, 'Dest', renamed);
        if (DocGenPdfDocument.name(v.entries.get('S')) == 'GoTo')
            renameDestinationEntry(v, 'D', renamed);
        for (DocGenPdfDocument.Value child : v.entries.values())
            renameDestinationUses(child, renamed, depth + 1);
    }

    private static void renameDestinationEntry(DocGenPdfDocument.Value v, String entry, Map<String, String> renamed) {
        DocGenPdfDocument.Value target = v.entries.get(entry);
        String partKey;
        if (target != null && target.kind == 'string')
            partKey = 's:' + DocGenPdfDocument.toHex(DocGenPdfDocument.stringText(target));
        else if (target != null && target.kind == 'name')
            partKey = 'n:' + DocGenPdfDocument.toHex(DocGenPdfDocument.name(target));
        if (partKey != null && renamed.containsKey(partKey))
            v.entries.put(
                entry,
                new DocGenPdfDocument.Value('string', '<' + DocGenPdfDocument.toHex(renamed.get(partKey)) + '>')
            );
    }

    /**
     * #659: each part's bookmarks (/Outlines) used to be dropped with its catalog.
     * The bookmark items themselves are copied with the other objects; this chains
     * each part's top-level bookmarks, in part order, under one packet outline.
     */
    private static void mergeOutlines(Packet packet, DocGenPdfDocument doc, Map<String, Integer> remap) {
        DocGenPdfDocument.Value outlines = doc.outlines;
        if (outlines == null || outlines.kind != 'dict')
            return;
        DocGenPdfDocument.Value ref = outlines.entries.get('First');
        Set<String> seen = new Set<String>();
        Integer topLevel = 0;
        while (ref != null && ref.kind == 'ref' && remap.containsKey(ref.key) && !seen.contains(ref.key)) {
            seen.add(ref.key);
            DocGenPdfDocument.Value item = doc.resolve(ref);
            if (item == null || item.kind != 'dict')
                break;
            DocGenPdfDocument.Value next = item.entries.get('Next');
            if (packet.outlineRoot == null) {
                packet.outlineRoot = packet.next++;
                packet.outputRefs.put('@' + packet.outlineRoot, packet.outlineRoot);
            }
            DocGenPdfDocument.Value itemRef = outputRef(remap.get(ref.key));
            item.entries.put('Parent', outputRef(packet.outlineRoot));
            item.entries.remove('Next');
            item.entries.remove('Prev');
            if (packet.outlineLast == null) {
                packet.outlineFirst = itemRef;
            } else {
                packet.outlineLast.entries.put('Next', itemRef);
                item.entries.put('Prev', packet.outlineLastRef);
            }
            packet.outlineLast = item;
            packet.outlineLastRef = itemRef;
            topLevel++;
            ref = next;
        }
        if (topLevel == 0)
            return;
        DocGenPdfDocument.Value count = doc.resolve(outlines.entries.get('Count'));
        Integer open = count != null &&
            count.kind == 'numeric' &&
            Pattern.matches('[0-9]+', count.text)
            ? Integer.valueOf(count.text)
            : 0;
        packet.outlineCount += Math.max(open, topLevel);
    }

    /** References from a source array, renumbered for the packet. Unknown references are skipped. */
    private static List<DocGenPdfDocument.Value> remappedRefs(
        DocGenPdfDocument doc,
        DocGenPdfDocument.Value source,
        Map<String, Integer> remap
    ) {
        List<DocGenPdfDocument.Value> refs = new List<DocGenPdfDocument.Value>();
        DocGenPdfDocument.Value arr = doc.resolve(source);
        if (arr == null || arr.kind != 'array')
            return refs;
        for (DocGenPdfDocument.Value item : arr.items) {
            DocGenPdfDocument.Value ref = copyRemapped(item, remap, 0);
            if (ref != null && ref.kind == 'ref')
                refs.add(ref);
        }
        return refs;
    }

    /**
     * Copy of a catalog-level value with its references renumbered for the packet.
     * The source catalog is not imported, so these values are not remapped with the
     * other objects. A reference to an object the part does not contain is dropped
     * rather than failing the whole merge.
     */
    private static DocGenPdfDocument.Value copyRemapped(
        DocGenPdfDocument.Value v,
        Map<String, Integer> remap,
        Integer depth
    ) {
        if (v == null || depth > 32)
            return null;
        if (v.kind == 'ref') {
            if (v.key.startsWith('@'))
                return DocGenPdfDocument.reference(v.key);
            return remap.containsKey(v.key) ? DocGenPdfDocument.reference('@' + remap.get(v.key)) : null;
        }
        if (v.kind == 'array') {
            List<DocGenPdfDocument.Value> items = new List<DocGenPdfDocument.Value>();
            for (DocGenPdfDocument.Value child : v.items) {
                DocGenPdfDocument.Value copied = copyRemapped(child, remap, depth + 1);
                if (copied != null)
                    items.add(copied);
            }
            return DocGenPdfDocument.arrayValue(items);
        }
        if (v.kind == 'dict') {
            DocGenPdfDocument.Value dict = DocGenPdfDocument.dictValue();
            for (String key : v.entries.keySet()) {
                DocGenPdfDocument.Value copied = copyRemapped(v.entries.get(key), remap, depth + 1);
                if (copied != null)
                    dict.entries.put(key, copied);
            }
            return dict;
        }
        return v;
    }

    private static void remapValues(DocGenPdfDocument.Value v, Map<String, Integer> remap, Integer depth) {
        if (depth > 128)
            throw new DocGenPdfMergeException('PDF object nesting is too deep.');
        if (v.kind == 'ref') {
            if (v.key.startsWith('@'))
                return;
            if (!remap.containsKey(v.key))
                throw new DocGenPdfMergeException('Unsupported PDF reference ' + v.key + '.');
            v.key = '@' + remap.get(v.key);
        } else if (v.kind == 'dict') {
            for (DocGenPdfDocument.Value child : v.entries.values())
                remapValues(child, remap, depth + 1);
        } else if (v.kind == 'array') {
            for (DocGenPdfDocument.Value child : v.items)
                remapValues(child, remap, depth + 1);
        }
    }

    private static Blob finish(Packet packet) {
        DocGenPdfDocument.Value pages = DocGenPdfDocument.dictValue();
        pages.entries.put('Type', DocGenPdfDocument.nameValue('Pages'));
        pages.entries.put('Kids', DocGenPdfDocument.arrayValue(packet.kids));
        pages.entries.put('Count', DocGenPdfDocument.numberValue(packet.count));
        DocGenPdfDocument.Value catalog = DocGenPdfDocument.dictValue();
        catalog.entries.put('Type', DocGenPdfDocument.nameValue('Catalog'));
        catalog.entries.put('Pages', outputRef(1));
        if (!packet.fields.isEmpty()) {
            DocGenPdfDocument.Value form = DocGenPdfDocument.dictValue();
            form.entries.put('Fields', DocGenPdfDocument.arrayValue(packet.fields));
            form.entries.put('DR', packet.resources);
            form.entries.put(
                'NeedAppearances',
                new DocGenPdfDocument.Value('bool', packet.needAppearances ? 'true' : 'false')
            );
            catalog.entries.put('AcroForm', form);
        }
        if (!packet.ocgs.isEmpty()) {
            // #658: keep every part's layers and their default on/off state.
            DocGenPdfDocument.Value config = DocGenPdfDocument.dictValue();
            config.entries.put('BaseState', DocGenPdfDocument.nameValue('ON'));
            config.entries.put('OFF', DocGenPdfDocument.arrayValue(packet.ocOff));
            config.entries.put('Order', DocGenPdfDocument.arrayValue(packet.ocOrder));
            if (!packet.ocLocked.isEmpty())
                config.entries.put('Locked', DocGenPdfDocument.arrayValue(packet.ocLocked));
            if (!packet.ocRbGroups.isEmpty())
                config.entries.put('RBGroups', DocGenPdfDocument.arrayValue(packet.ocRbGroups));
            if (!packet.ocAutoStates.isEmpty())
                config.entries.put('AS', DocGenPdfDocument.arrayValue(packet.ocAutoStates));
            DocGenPdfDocument.Value props = DocGenPdfDocument.dictValue();
            props.entries.put('OCGs', DocGenPdfDocument.arrayValue(packet.ocgs));
            props.entries.put('D', config);
            catalog.entries.put('OCProperties', props);
        }
        if (!packet.dests.isEmpty()) {
            // #659: one name tree for every part's named destinations, keys in byte order.
            List<String> hexNames = new List<String>(packet.dests.keySet());
            hexNames.sort();
            List<DocGenPdfDocument.Value> pairs = new List<DocGenPdfDocument.Value>();
            for (String hexName : hexNames) {
                pairs.add(new DocGenPdfDocument.Value('string', '<' + hexName + '>'));
                pairs.add(packet.dests.get(hexName));
            }
            DocGenPdfDocument.Value tree = DocGenPdfDocument.dictValue();
            tree.entries.put('Names', DocGenPdfDocument.arrayValue(pairs));
            DocGenPdfDocument.Value nameDict = DocGenPdfDocument.dictValue();
            nameDict.entries.put('Dests', tree);
            catalog.entries.put('Names', nameDict);
        }
        if (packet.outlineFirst != null) {
            // #659: every part's bookmarks, in part order.
            DocGenPdfDocument.Value root = DocGenPdfDocument.dictValue();
            root.entries.put('Type', DocGenPdfDocument.nameValue('Outlines'));
            root.entries.put('First', packet.outlineFirst);
            root.entries.put('Last', packet.outlineLastRef);
            root.entries.put('Count', DocGenPdfDocument.numberValue(packet.outlineCount));
            packet.objects.add(new OutputObject(packet.outlineRoot, root, null));
            catalog.entries.put('Outlines', outputRef(packet.outlineRoot));
        }
        packet.objects.add(new OutputObject(1, pages, null));
        packet.objects.add(new OutputObject(2, catalog, null));
        List<String> hex = new List<String>{ '255044462d312e370a25e2e3cfd30a' };
        Integer offset = hex[0].length() / 2;
        Map<Integer, Integer> offsets = new Map<Integer, Integer>();
        for (Integer i = 0; i < packet.objects.size(); i++) {
            OutputObject obj = packet.objects[i];
            offsets.put(obj.objNum, offset);
            String body = obj.objNum + ' 0 obj\n' + DocGenPdfDocument.write(obj.value, packet.outputRefs);
            if (obj.streamHex != null)
                body += '\nstream\n';
            String prefix = DocGenPdfDocument.toHex(body);
            String suffix = obj.streamHex != null ? '\nendstream\nendobj\n' : '\nendobj\n';
            hex.add(prefix);
            offset += prefix.length() / 2;
            if (obj.streamHex != null) {
                hex.add(obj.streamHex);
                offset += obj.streamHex.length() / 2;
            }
            hex.add(DocGenPdfDocument.toHex(suffix));
            offset += suffix.length();
            packet.objects[i] = null;
        }
        String xref = 'xref\n0 ' + packet.next + '\n0000000000 65535 f \n';
        for (Integer i = 1; i < packet.next; i++) {
            xref += offsets.containsKey(i)
                ? String.valueOf(offsets.get(i)).leftPad(10, '0') + ' 00000 n \n'
                : '0000000000 00000 f \n';
        }
        xref += 'trailer\n<< /Size ' + packet.next + ' /Root 2 0 R >>\nstartxref\n' + offset + '\n%%EOF\n';
        hex.add(DocGenPdfDocument.toHex(xref));
        String joined = String.join(hex, '');
        hex = null;
        return EncodingUtil.convertFromHex(joined);
    }

    private static DocGenPdfDocument.Value outputRef(Integer n) {
        return DocGenPdfDocument.reference('@' + n);
    }
    private static DocGenPdfDocument.Value defaultBox() {
        return DocGenPdfDocument.arrayValue(
            new List<DocGenPdfDocument.Value>{
                DocGenPdfDocument.numberValue(0),
                DocGenPdfDocument.numberValue(0),
                DocGenPdfDocument.numberValue(612),
                DocGenPdfDocument.numberValue(792)
            }
        );
    }

    global static Integer pageCount(Blob pdf) {
        return new DocGenPdfDocument(pdf).pageList.size();
    }

    @TestVisible
    private static Integer blankPageCount(Blob pdf) {
        DocGenPdfDocument doc = new DocGenPdfDocument(pdf);
        Integer count = 0;
        for (DocGenPdfDocument.Value page : doc.pageList) {
            if (!doc.resolve(page).entries.containsKey('Contents'))
                count++;
        }
        return count;
    }
}
