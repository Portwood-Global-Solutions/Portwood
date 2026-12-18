(() => {
const encoder = new TextEncoder();
const decoder = new TextDecoder();

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i += 1) {
    let c = i;
    for (let j = 0; j < 8; j += 1) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c;
  }
  return table;
})();

function crc32Step(crc, bytes) {
  for (let i = 0; i < bytes.length; i += 1) {
    crc = CRC_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return crc;
}

function crc32Bytes(bytes) {
  return (crc32Step(0xffffffff, bytes) ^ 0xffffffff) >>> 0;
}

const MIME_BY_EXT = {
  png: 'image/png',
  jpg: 'image/jpeg',
  jpeg: 'image/jpeg',
  gif: 'image/gif',
  bmp: 'image/bmp',
  svg: 'image/svg+xml',
  webp: 'image/webp',
  tif: 'image/tiff',
  tiff: 'image/tiff',
};

function findEocdOffset(bytes) {
  const minOffset = Math.max(0, bytes.length - 65557);
  for (let i = bytes.length - 22; i >= minOffset; i -= 1) {
    if (bytes[i] === 0x50 && bytes[i + 1] === 0x4b && bytes[i + 2] === 0x05 && bytes[i + 3] === 0x06) {
      return i;
    }
  }
  throw new Error('Invalid DOCX ZIP archive (missing central directory).');
}

function parseZip(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const eocdOffset = findEocdOffset(bytes);
  const entryCount = view.getUint16(eocdOffset + 10, true);
  const cdOffset = view.getUint32(eocdOffset + 16, true);
  const entries = new Map();
  let cursor = cdOffset;

  for (let i = 0; i < entryCount; i += 1) {
    if (cursor + 46 > bytes.length || view.getUint32(cursor, true) !== 0x02014b50) {
      throw new Error('Corrupt DOCX ZIP central directory.');
    }
    const method = view.getUint16(cursor + 10, true);
    const compressedSize = view.getUint32(cursor + 20, true);
    const nameLength = view.getUint16(cursor + 28, true);
    const extraLength = view.getUint16(cursor + 30, true);
    const commentLength = view.getUint16(cursor + 32, true);
    const localOffset = view.getUint32(cursor + 42, true);
    const name = decoder.decode(bytes.subarray(cursor + 46, cursor + 46 + nameLength));
    cursor += 46 + nameLength + extraLength + commentLength;

    if (name.endsWith('/')) continue;
    if (localOffset + 30 > bytes.length || view.getUint32(localOffset, true) !== 0x04034b50) {
      throw new Error(`Corrupt DOCX local file header for ${name}.`);
    }
    const localNameLen = view.getUint16(localOffset + 26, true);
    const localExtraLen = view.getUint16(localOffset + 28, true);
    const dataStart = localOffset + 30 + localNameLen + localExtraLen;
    if (dataStart + compressedSize > bytes.length) {
      throw new Error(`Truncated DOCX entry for ${name}.`);
    }
    entries.set(name, {
      name,
      method,
      data: bytes.subarray(dataStart, dataStart + compressedSize),
    });
  }
  return entries;
}

async function readZipEntryBytes(entry) {
  if (!entry) return null;
  if (entry.method === 0) return entry.data;
  if (entry.method === 8) {
    const stream = new Blob([entry.data]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
    const buffer = await new Response(stream).arrayBuffer();
    return new Uint8Array(buffer);
  }
  throw new Error(`Unsupported DOCX compression method (${entry.method}) for ${entry.name}.`);
}

function escapeXmlAttr(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
}

function parseXmlAttr(tag, attrName) {
  const match = new RegExp(`\\b${attrName}\\s*=\\s*("([^"]*)"|'([^']*)')`, 'i').exec(tag);
  if (!match) return '';
  return (match[2] ?? match[3] ?? '')
    .replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');
}

function parseRelationships(relsXml) {
  const list = [];
  let maxRidNum = 0;
  if (!relsXml) return { list, maxRidNum };
  const pattern = /<Relationship\b[^>]*\/?>/gi;
  let match;
  while ((match = pattern.exec(relsXml)) !== null) {
    const tag = match[0];
    const id = parseXmlAttr(tag, 'Id');
    const type = parseXmlAttr(tag, 'Type');
    const target = parseXmlAttr(tag, 'Target');
    const targetMode = parseXmlAttr(tag, 'TargetMode');
    const numMatch = /^rId(\d+)$/i.exec(id);
    if (numMatch) {
      maxRidNum = Math.max(maxRidNum, Number(numMatch[1]));
    }
    list.push({ id, type, target, targetMode });
  }
  return { list, maxRidNum };
}

function resolveWordTarget(target) {
  if (!target) return '';
  const clean = target.replace(/^\/+/, '');
  if (clean.startsWith('word/')) return clean;
  if (clean.startsWith('../')) return clean.slice(3);
  return 'word/' + clean;
}

function splitDocumentXml(docXml) {
  const openMatch = /<w:body\b[^>]*>/.exec(docXml);
  const closeIdx = docXml.lastIndexOf('</w:body>');
  if (!openMatch || closeIdx === -1) {
    throw new Error('Source DOCX is missing word/document.xml <w:body>.');
  }
  const bodyStart = openMatch.index + openMatch[0].length;
  const prefix = docXml.slice(0, bodyStart);
  const suffix = docXml.slice(closeIdx);
  const inner = docXml.slice(bodyStart, closeIdx);
  const sectMatch = /(<w:sectPr\b[\s\S]*?<\/w:sectPr>|<w:sectPr\b[^>]*\/>)\s*$/.exec(inner);
  const body = sectMatch ? inner.slice(0, sectMatch.index) : inner;
  const sectPr = sectMatch ? sectMatch[1] : '';
  return { prefix, body, sectPr, suffix };
}

function rewriteBodyIds(bodyXml, ridMap, nextDocPrId) {
  let out = bodyXml;
  if (ridMap.size > 0) {
    out = out.replace(/(r:(?:embed|id|link)\s*=\s*["'])(rId\d+)(["'])/gi, (full, before, rid, after) => {
      const mapped = ridMap.get(rid);
      return mapped ? before + mapped + after : full;
    });
  }
  out = out.replace(/(<wp:docPr\b[^>]*?\sid=["'])(\d+)(["'])/g, (_, before, _id, after) => {
    return before + String(nextDocPrId()) + after;
  });
  return out;
}

function zipPathPriority(path) {
  if (path === '[Content_Types].xml') return '0000';
  if (path === '_rels/.rels') return '0001';
  if (path.startsWith('docProps/')) return '0010' + path;
  if (path.startsWith('customXml/')) return '0020' + path;
  if (path.startsWith('word/')) return '0030' + path;
  if (path.startsWith('_rels/')) return '0040' + path;
  return '9999' + path;
}

function buildLocalHeader(nameBytes, crc, compressedSize, uncompressedSize, method) {
  const header = new Uint8Array(30 + nameBytes.length);
  const view = new DataView(header.buffer);
  view.setUint32(0, 0x04034b50, true);
  view.setUint16(4, 20, true);
  view.setUint16(6, 0x0800, true); // UTF-8 flag
  view.setUint16(8, method, true);
  view.setUint16(10, 0, true);
  view.setUint16(12, 33, true);
  view.setUint32(14, crc, true);
  view.setUint32(18, compressedSize, true);
  view.setUint32(22, uncompressedSize, true);
  view.setUint16(26, nameBytes.length, true);
  view.setUint16(28, 0, true);
  header.set(nameBytes, 30);
  return header;
}

function buildCentralHeader(nameBytes, crc, compressedSize, uncompressedSize, method, localOffset) {
  const header = new Uint8Array(46 + nameBytes.length);
  const view = new DataView(header.buffer);
  view.setUint32(0, 0x02014b50, true);
  view.setUint16(4, 0x0314, true);
  view.setUint16(6, 20, true);
  view.setUint16(8, 0x0800, true); // UTF-8 flag
  view.setUint16(10, method, true);
  view.setUint16(12, 0, true);
  view.setUint16(14, 33, true);
  view.setUint32(16, crc, true);
  view.setUint32(20, compressedSize, true);
  view.setUint32(24, uncompressedSize, true);
  view.setUint16(28, nameBytes.length, true);
  view.setUint16(30, 0, true);
  view.setUint16(32, 0, true);
  view.setUint16(34, 0, true);
  view.setUint16(36, 0, true);
  view.setUint32(38, 0x81a40000, true);
  view.setUint32(42, localOffset, true);
  header.set(nameBytes, 46);
  return header;
}

function buildEocdRecord(entryCount, cdSize, cdOffset) {
  const eocd = new Uint8Array(22);
  const view = new DataView(eocd.buffer);
  view.setUint32(0, 0x06054b50, true);
  view.setUint16(4, 0, true);
  view.setUint16(6, 0, true);
  view.setUint16(8, entryCount, true);
  view.setUint16(10, entryCount, true);
  view.setUint32(12, cdSize, true);
  view.setUint32(16, cdOffset, true);
  view.setUint16(20, 0, true);
  return eocd;
}

/**
 * Incrementally merges multiple generated .docx archives into one .docx with page breaks
 * between records while deduplicating/remapping media & external relationships.
 */
function createIncrementalDocxMerger({ sink, md5 = self.portwoodMd5, bodyStorage = null }) {
  if (typeof md5 !== 'function') {
    throw new Error('MD5 helper is required for DOCX merging.');
  }
  const pageBreakXml = '<w:p><w:r><w:br w:type="page"/></w:r></w:p>';
  const memoryBodyChunks = [];
  const shellRawEntries = new Map();
  const extraMediaEntries = new Map();
  const extraRelationships = [];
  const existingDefaultExts = new Set();
  const addedDefaultExts = new Map();
  const externalRelByKey = new Map();
  const mediaRelByDigest = new Map();

  let docPrefix = '';
  let tailSectPr = '';
  let docSuffix = '';
  let contentTypesXml = '';
  let relsXml = '';
  let maxRidNum = 0;
  let mediaCounter = 0;
  let docPrCounter = 1000;
  let documentCount = 0;
  let phase = 'ready';

  async function writeBodyChunk(text) {
    const bytes = encoder.encode(text);
    if (bodyStorage) {
      await bodyStorage.append(bytes);
    } else {
      memoryBodyChunks.push(bytes);
    }
  }

  function registerExtension(ext) {
    const cleanExt = ext.toLowerCase();
    if (!cleanExt || existingDefaultExts.has(cleanExt) || addedDefaultExts.has(cleanExt)) return;
    const mime = MIME_BY_EXT[cleanExt];
    if (mime) {
      addedDefaultExts.set(cleanExt, mime);
    }
  }

  async function initializeFromFirst(entries) {
    const docEntry = entries.get('word/document.xml');
    if (!docEntry) throw new Error('Source DOCX is missing word/document.xml.');
    const docXml = decoder.decode(await readZipEntryBytes(docEntry));
    const parts = splitDocumentXml(docXml);
    docPrefix = parts.prefix;
    tailSectPr = parts.sectPr;
    docSuffix = parts.suffix;

    const ctEntry = entries.get('[Content_Types].xml');
    contentTypesXml = ctEntry ? decoder.decode(await readZipEntryBytes(ctEntry)) : '';
    const defaultExtRe = /<Default\b[^>]*Extension=["']([^"']+)["']/gi;
    let ctMatch;
    while ((ctMatch = defaultExtRe.exec(contentTypesXml)) !== null) {
      existingDefaultExts.add(ctMatch[1].toLowerCase());
    }

    const relsEntry = entries.get('word/_rels/document.xml.rels');
    relsXml = relsEntry ? decoder.decode(await readZipEntryBytes(relsEntry)) : '';
    const parsedRels = parseRelationships(relsXml);
    maxRidNum = parsedRels.maxRidNum;
    for (const rel of parsedRels.list) {
      if (rel.targetMode === 'External') {
        externalRelByKey.set(`${rel.type}|${rel.target}`, rel.id);
      } else {
        const resolved = resolveWordTarget(rel.target);
        if (resolved.startsWith('word/media/') && entries.has(resolved)) {
          const mediaBytes = await readZipEntryBytes(entries.get(resolved));
          mediaRelByDigest.set(`${rel.type}|${md5(mediaBytes)}`, rel.id);
        }
      }
    }

    for (const [name, entry] of entries.entries()) {
      if (name === 'word/document.xml' || name === '[Content_Types].xml' || name === 'word/_rels/document.xml.rels') {
        continue;
      }
      shellRawEntries.set(name, entry);
    }

    await writeBodyChunk(parts.body);
  }

  async function appendSubsequent(entries) {
    const docEntry = entries.get('word/document.xml');
    if (!docEntry) throw new Error('Source DOCX is missing word/document.xml.');
    const docXml = decoder.decode(await readZipEntryBytes(docEntry));
    const parts = splitDocumentXml(docXml);
    const ridMap = new Map();

    const relsEntry = entries.get('word/_rels/document.xml.rels');
    if (relsEntry) {
      const subRels = parseRelationships(decoder.decode(await readZipEntryBytes(relsEntry)));
      for (const rel of subRels.list) {
        if (!rel.id) continue;
        if (rel.targetMode === 'External') {
          const key = `${rel.type}|${rel.target}`;
          if (externalRelByKey.has(key)) {
            ridMap.set(rel.id, externalRelByKey.get(key));
          } else {
            maxRidNum += 1;
            const newId = `rId${maxRidNum}`;
            externalRelByKey.set(key, newId);
            ridMap.set(rel.id, newId);
            extraRelationships.push(
              `<Relationship Id="${newId}" Type="${escapeXmlAttr(rel.type)}" Target="${escapeXmlAttr(rel.target)}" TargetMode="External"/>`
            );
          }
          continue;
        }
        const resolved = resolveWordTarget(rel.target);
        if (resolved.startsWith('word/media/') && entries.has(resolved)) {
          const mediaBytes = await readZipEntryBytes(entries.get(resolved));
          const digest = md5(mediaBytes);
          const key = `${rel.type}|${digest}`;
          if (mediaRelByDigest.has(key)) {
            ridMap.set(rel.id, mediaRelByDigest.get(key));
          } else {
            mediaCounter += 1;
            const dotIdx = resolved.lastIndexOf('.');
            const ext = dotIdx > -1 ? resolved.slice(dotIdx + 1) : 'png';
            registerExtension(ext);
            const target = `media/dg_m_${mediaCounter}.${ext}`;
            maxRidNum += 1;
            const newId = `rId${maxRidNum}`;
            mediaRelByDigest.set(key, newId);
            ridMap.set(rel.id, newId);
            extraMediaEntries.set(`word/${target}`, mediaBytes);
            extraRelationships.push(
              `<Relationship Id="${newId}" Type="${escapeXmlAttr(rel.type)}" Target="${escapeXmlAttr(target)}"/>`
            );
          }
        }
      }
    }

    const rewritten = rewriteBodyIds(parts.body, ridMap, () => {
      docPrCounter += 1;
      return docPrCounter;
    });
    await writeBodyChunk(pageBreakXml + rewritten);
  }

  async function append(bytes) {
    if (phase !== 'ready') throw new Error(`DOCX merger cannot append while ${phase}.`);
    phase = 'writing';
    try {
      const entries = parseZip(bytes);
      if (documentCount === 0) {
        await initializeFromFirst(entries);
      } else {
        await appendSubsequent(entries);
      }
      documentCount += 1;
      phase = 'ready';
      return 1;
    } catch (error) {
      phase = 'failed';
      throw error;
    }
  }

  function buildUpdatedContentTypes() {
    if (addedDefaultExts.size === 0 || !contentTypesXml) return contentTypesXml;
    const additions = Array.from(addedDefaultExts.entries())
      .map(([ext, mime]) => `<Default Extension="${escapeXmlAttr(ext)}" ContentType="${escapeXmlAttr(mime)}"/>`)
      .join('');
    const idx = contentTypesXml.lastIndexOf('</Types>');
    return idx === -1 ? contentTypesXml : contentTypesXml.slice(0, idx) + additions + contentTypesXml.slice(idx);
  }

  function buildUpdatedRels() {
    if (extraRelationships.length === 0) return relsXml;
    if (!relsXml) {
      return (
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' +
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' +
        extraRelationships.join('') +
        '</Relationships>'
      );
    }
    const idx = relsXml.lastIndexOf('</Relationships>');
    return idx === -1
      ? relsXml
      : relsXml.slice(0, idx) + extraRelationships.join('') + relsXml.slice(idx);
  }

  async function* documentXmlChunks() {
    yield encoder.encode(docPrefix);
    if (bodyStorage) {
      for await (const chunk of bodyStorage.readChunks()) {
        yield chunk;
      }
    } else {
      for (const chunk of memoryBodyChunks) {
        yield chunk;
      }
    }
    yield encoder.encode(tailSectPr + docSuffix);
  }

  async function finish() {
    if (phase !== 'ready' || documentCount === 0) {
      throw new Error('No DOCX documents were appended to merge.');
    }
    phase = 'finishing';
    try {
      const staticOutputs = new Map();
      const updatedCt = buildUpdatedContentTypes();
      if (updatedCt) staticOutputs.set('[Content_Types].xml', encoder.encode(updatedCt));
      const updatedRels = buildUpdatedRels();
      if (updatedRels) staticOutputs.set('word/_rels/document.xml.rels', encoder.encode(updatedRels));
      for (const [name, entry] of shellRawEntries.entries()) {
        staticOutputs.set(name, entry);
      }
      for (const [name, mediaBytes] of extraMediaEntries.entries()) {
        staticOutputs.set(name, mediaBytes);
      }
      staticOutputs.set('word/document.xml', { isMergedDocumentXml: true });

      const sortedNames = Array.from(staticOutputs.keys()).sort((a, b) =>
        zipPathPriority(a).localeCompare(zipPathPriority(b))
      );

      let zipOffset = 0;
      const centralHeaders = [];

      async function writeRecord(bytes) {
        await sink.write(bytes);
        zipOffset += bytes.length;
      }

      for (const name of sortedNames) {
        const nameBytes = encoder.encode(name);
        const item = staticOutputs.get(name);
        const localOffset = zipOffset;

        if (item && item.isMergedDocumentXml) {
          let crc = 0xffffffff;
          let size = 0;
          for await (const chunk of documentXmlChunks()) {
            crc = crc32Step(crc, chunk);
            size += chunk.length;
          }
          crc = (crc ^ 0xffffffff) >>> 0;
          await writeRecord(buildLocalHeader(nameBytes, crc, size, size, 0));
          for await (const chunk of documentXmlChunks()) {
            await writeRecord(chunk);
          }
          centralHeaders.push(buildCentralHeader(nameBytes, crc, size, size, 0, localOffset));
        } else if (item instanceof Uint8Array) {
          const crc = crc32Bytes(item);
          await writeRecord(buildLocalHeader(nameBytes, crc, item.length, item.length, 0));
          await writeRecord(item);
          centralHeaders.push(buildCentralHeader(nameBytes, crc, item.length, item.length, 0, localOffset));
        } else {
          // Preserve uncompressed bytes safely or inflate so central header matches raw bytes & CRC
          const rawBytes = await readZipEntryBytes(item);
          const crc = crc32Bytes(rawBytes);
          await writeRecord(buildLocalHeader(nameBytes, crc, rawBytes.length, rawBytes.length, 0));
          await writeRecord(rawBytes);
          centralHeaders.push(buildCentralHeader(nameBytes, crc, rawBytes.length, rawBytes.length, 0, localOffset));
        }
      }

      const cdOffset = zipOffset;
      let cdSize = 0;
      for (const ch of centralHeaders) {
        cdSize += ch.length;
        await writeRecord(ch);
      }
      await writeRecord(buildEocdRecord(centralHeaders.length, cdSize, cdOffset));
      if (typeof sink.durableOffset === 'function') {
        sink.durableOffset();
      }
      phase = 'finished';
      return { bytes: zipOffset, documents: documentCount };
    } catch (error) {
      phase = 'failed';
      throw error;
    }
  }

  return { append, finish };
}

self.createPortwoodDocxMerger = createIncrementalDocxMerger;
})();
