/**
 * Trigger handler for DocGen_Asset__c — stamps the immutable, human-readable
 * Asset_Key__c on insert. The key backs the {%asset:<key>} merge tag and the
 * field's unique external-id index, so it must be stable and unique.
 *
 * Keys are meant to be meaningful (e.g. "footer", "primary-logo") so a template
 * author can tell what a tag does at a glance. When the caller supplies a key we
 * canonicalize it (lowercase URL-safe slug); when it's blank we derive a slug
 * from the asset Name, falling back to a short random hex slug only if the name
 * yields no usable characters. Collisions are de-duped with a numeric suffix
 * (footer, footer-2, footer-3, ...) before the DML hits the unique index.
 *
 * normalizeKey is the single source of truth for the slug grammar — reused by
 * DocGenController.createAsset/checkAssetKey so the UI, Apex, and trigger all
 * agree on what a key looks like.
 */
public with sharing class DocGenAssetKeyHandler {
    // Max stored key length. The field allows 64; we cap slugs shorter so the
    // resulting merge tag stays comfortably typable.
    private static final Integer MAX_KEY_LENGTH = 40;

    // Length of the random hex fallback slug (only used when a name yields no
    // usable characters). 12 hex chars = 48 bits of entropy.
    private static final Integer FALLBACK_LENGTH = 12;

    /**
     * Canonicalizes a raw key (or any text) into a URL-safe slug: lowercased,
     * with every run of non-alphanumeric characters collapsed to a single
     * hyphen, leading/trailing hyphens stripped, capped at MAX_KEY_LENGTH.
     * Returns '' if nothing usable remains. This is the grammar the {%asset:<key>}
     * tag must match, so the resolver lowercases the tag key the same way.
     */
    public static String normalizeKey(String raw) {
        if (String.isBlank(raw)) {
            return '';
        }
        String slug = raw.trim().toLowerCase();
        // Collapse any run of chars that aren't a-z/0-9 into a single hyphen.
        slug = slug.replaceAll('[^a-z0-9]+', '-');
        // Strip leading/trailing hyphens.
        slug = slug.replaceAll('^-+', '').replaceAll('-+$', '');
        if (slug.length() > MAX_KEY_LENGTH) {
            slug = slug.substring(0, MAX_KEY_LENGTH).replaceAll('-+$', '');
        }
        return slug;
    }

    /**
     * Stamps Asset_Key__c on every record on insert. Called from the before-insert
     * trigger; public static so DocGenAssetTest can exercise generation/uniqueness
     * without DML round-trips.
     */
    public static void assignKeys(List<DocGen_Asset__c> assets) {
        if (assets == null || assets.isEmpty()) {
            return;
        }

        // Pass 1: the base key of every incoming row. A caller-chosen key is
        // canonicalized (createAsset already enforced uniqueness for the UI path);
        // a blank or unusable key is derived from the name, falling back to random
        // hex if the name has no alphanumerics.
        List<String> bases = new List<String>();
        List<String> suffixPatterns = new List<String>();
        for (DocGen_Asset__c asset : assets) {
            String base = normalizeKey(asset.Asset_Key__c);
            if (String.isBlank(base)) {
                base = normalizeKey(asset.Name);
            }
            if (String.isBlank(base)) {
                base = randomSlug();
            }
            bases.add(base);
            // Keys contain only a-z, 0-9 and '-', so they hold no LIKE wildcards.
            suffixPatterns.add(base + '-%');
        }

        // Reserve keys already taken by existing records + earlier rows in this
        // batch so a duplicate key gets a numeric suffix instead of failing the
        // unique index. uniquify() only ever tries base, base-2, base-3, ..., so
        // only existing keys equal to a base or starting with "base-" can collide;
        // the filter reads just those, through the field's unique index.
        // SYSTEM_MODE: the unique-index guard must see EVERY existing key, not just
        // the ones the running user has FLS to read — otherwise a hidden key would
        // collide on insert. The asset catalog is package-internal config.
        Set<String> taken = new Set<String>();
        // NOPMD ApexCRUDViolation — package-internal config read in SYSTEM_MODE; must see all keys to protect the unique index
        List<DocGen_Asset__c> existingAssets = [
            SELECT Asset_Key__c
            FROM DocGen_Asset__c
            WHERE Asset_Key__c IN :bases OR Asset_Key__c LIKE :suffixPatterns
            WITH SYSTEM_MODE
        ];
        for (DocGen_Asset__c existing : existingAssets) {
            if (String.isNotBlank(existing.Asset_Key__c)) {
                taken.add(existing.Asset_Key__c.toLowerCase());
            }
        }

        // Pass 2: suffix only on a genuine batch/catalog collision, so two inserts
        // can't share a key.
        for (Integer i = 0; i < assets.size(); i++) {
            DocGen_Asset__c asset = assets[i];
            asset.Asset_Key__c = uniquify(bases[i], taken);
            taken.add(asset.Asset_Key__c.toLowerCase());
        }
    }

    /**
     * Returns base if free, else base-2, base-3, ... — the first variant not in
     * the reserved set.
     */
    private static String uniquify(String base, Set<String> taken) {
        if (!taken.contains(base)) {
            return base;
        }
        Integer suffix = 2;
        String candidate = base + '-' + suffix;
        while (taken.contains(candidate)) {
            suffix++;
            candidate = base + '-' + suffix;
        }
        return candidate;
    }

    /**
     * Short, URL-safe random slug (0-9a-f) — fallback only, when a name yields no
     * usable characters to slugify.
     */
    private static String randomSlug() {
        Blob randomBytes = Crypto.generateAesKey(256);
        Blob hash = Crypto.generateDigest('SHA-256', randomBytes);
        return EncodingUtil.convertToHex(hash).substring(0, FALLBACK_LENGTH);
    }
}
