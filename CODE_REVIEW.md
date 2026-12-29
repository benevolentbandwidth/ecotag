# EcoTag — VLM Orchestration Layer Code Review

**Reviewer:** Senior ML Engineer / System Architect  
**Date:** 2026-04-26  
**Scope:** VLM integration, API orchestration, emissions logic, type safety, cost efficiency

---

## Summary

EcoTag is a well-structured application with a clear data flow and meaningful schema enforcement. The strongest parts are the strict JSON Schema mode for VLM output and the tiered semantic caching system. The areas that need the most attention are: (1) prompt design gaps that invite hallucination, (2) absent retry/rate-limit handling on the API call, (◊3) a silent emissions fallback that can corrupt results, and (4) the synonym resolution gap between VLM output and the materials table.

---

## 1. VLM Prompting & Extraction

### 1.1 System Prompt Analysis

**Current prompt (from `backend/ai/gpt.js`):**
```
You are an expert at reading clothing care/composition tags.
Step 1: Read ALL visible text on the tag exactly as printed and put it in the "ocr_text" field.
Step 2: Using the ocr_text you just extracted, you MUST populate the structured fields below. Do NOT return null or [] if the information is present in the ocr_text.
...
```

**Critique:**

The two-step chain-of-thought approach (`ocr_text` first → structured fields second) is sound and a genuine hallucination reducer. Forcing the model to commit raw text before parsing it creates an implicit consistency check. That said, four issues remain:

**Issue 1 — Prompt allows laundry symbols to contaminate structured fields.**  
There is no instruction to ignore care symbols, washing-machine pictograms, or brand/certification logos. The model may interpret a 30°C washing symbol as `machine_wash_warm` when the tag actually calls for cold. Add an explicit instruction:
```
Ignore all pictographic laundry care symbols and icons. Extract care instructions ONLY from printed text (e.g., "Machine wash cold", "Do not tumble dry").
```

**Issue 2 — Fiber name normalization is underdetermined.**  
The prompt says `"80%SILK" → {fiber:"Silk",pct:80}` but does not instruct the model to normalize multi-lingual or trade-name synonyms. A tag reading "POLIÉSTER", "BAUMWOLLE", or "TENCEL™ Lyocell" will return non-canonical names that silently fall through to the `cotton` default in `emissions.js:32`.

Add a normalization table to the prompt:
```
Normalize fiber names to English canonical forms:
• Baumwolle / Coton / Algodón / Algodão → Cotton
• Polyester / Poliéster / Polyéster → Polyester
• Polyamide / Polyamid / Poliamide → Nylon
• Viscose / Rayon → Viscose
• TENCEL / Lyocell → Lyocell
• Elastane / Spandex / Elasthan → Elastane
• Laine / Wolle / Lana → Wool
```

**Issue 3 — No explicit instructions for multi-language tags.**  
Many garment tags contain the same composition repeated in 3–5 languages. Without guidance, the model may aggregate fibers from multiple language blocks, producing percentages that sum to 200%+. Add:
```
If fiber compositions are repeated in multiple languages, extract them ONCE from the English block. If no English block exists, use the first block. Do not sum duplicates.
```

**Issue 4 — Hallucination guard for "total must equal 100%".**  
The prompt does not tell the model to verify percentage totals. Add a chain-of-thought validation step:
```
Step 3: Verify that the pct values in materials sum to 100 (±2 for rounding). If they do not, re-read the tag and adjust. If they still cannot sum to 100, set materials to [].
```

---

### 1.2 Structured Output — JSON Schema Enforcement

**Strength:** Using `response_format: { type: "json_schema", strict: true }` is the right call. The schema is well-formed: all required fields present, `additionalProperties: false`, care keys as enums.

**Issue — `fiber` is a free-text `string`, not an enum.**  
The schema enforces care instruction values as enums but leaves `fiber` as a free-text field. This is the main entry point for synonym drift. Combine with the prompt-level normalization above, or add an enum of accepted fiber names to the schema itself:

```javascript
fiber: {
  type: "string",
  enum: [
    "Cotton", "Organic Cotton", "Polyester", "Recycled Polyester",
    "Nylon", "Wool", "Merino", "Cashmere", "Silk", "Linen",
    "Viscose", "Lyocell", "Modal", "Acrylic", "Elastane",
    "Spandex", "Pima Cotton", "Tencel"
  ]
}
```

Strict JSON Schema mode will reject responses that deviate from the enum, forcing the model to pick the closest canonical name rather than emitting a free-form string.

**Issue — `pct` has no range constraint.**  
A `pct` of `200` or `-5` is schema-valid. Add:
```javascript
pct: { type: "number", minimum: 0, maximum: 100 }
```

---

### 1.3 Visual Noise Handling

The prompt has no strategy for images that contain multiple visual regions beyond the tag (e.g., a photo of a tag still attached to a shirt, showing fabric texture and a brand label alongside the composition tag). Suggested addition:
```
Focus exclusively on the care/composition label. Ignore: brand labels, size tags, price tags, QR codes, barcodes, country-of-origin stamps on packaging (not the garment label), and wash-cycle pictograms.
```

---

## 2. API Orchestration & Resilience

### 2.1 Missing Retry Logic

**File:** `backend/ai/gpt.js` — the `tagExtractor` function wraps a single `openai.chat.completions.create` call with no retry.

**File:** `backend/api/tag.js:84-90` — a VLM failure catches the error and immediately returns HTTP 502 to the client.

This means a single transient OpenAI timeout (common at ~10–30s for vision calls) results in a user-facing error. Add exponential backoff for retryable errors (429, 503, timeout) before surfacing a 502:

```javascript
// backend/ai/gpt.js
const MAX_RETRIES = 3;
const RETRYABLE = new Set([429, 503, 408]);

export async function tagExtractor(dataUrl) {
  let lastErr;
  for (let attempt = 0; attempt < MAX_RETRIES; attempt++) {
    try {
      const response = await openai.chat.completions.create({ ... });
      return JSON.parse(response.choices[0].message.content);
    } catch (err) {
      lastErr = err;
      const status = err?.status ?? err?.response?.status;
      if (!RETRYABLE.has(status)) throw err; // Non-retryable: propagate immediately
      const delay = Math.min(500 * 2 ** attempt, 8000);
      await new Promise(r => setTimeout(r, delay));
    }
  }
  throw lastErr;
}
```

The OpenAI Node SDK v4+ also exposes `maxRetries` on the client constructor as a convenience, but using it loses per-error-type control.

### 2.2 No Rate-Limit Awareness

The backend has no request queuing or concurrency limiter. Under load (multiple simultaneous uploads), all requests fire immediately against the OpenAI API. This produces correlated 429s that a naive retry loop cannot resolve because all retries backoff in sync.

For a production deployment, introduce a per-instance concurrency cap (e.g., `p-limit` for Node) or a Redis-backed queue. For the current single-server topology, a simple semaphore is sufficient:

```javascript
// backend/ai/gpt.js — at module level
import pLimit from 'p-limit';
const limit = pLimit(5); // max 5 concurrent VLM calls

export async function tagExtractor(dataUrl) {
  return limit(() => _tagExtractorInner(dataUrl));
}
```

### 2.3 Image Detail Level is Always "high"

`backend/api/tag.js` always sends `detail: "high"` to the OpenAI vision API. High detail tiles images into up to 2048×2048 chunks, consuming significantly more tokens than `detail: "low"` or `"auto"`. Clothing tag text is typically high-contrast and small; `detail: "auto"` (which scales based on image size) or even `detail: "low"` with a pre-scaled 512px image likely yields the same extraction quality at 4–8× lower token cost. See §4 for more.

### 2.4 `finally` Cleanup Race Condition

**File:** `backend/api/tag.js` — the `finally` block calls `fs.unlinkSync` synchronously, which blocks the event loop. Use `fs.promises.unlink` with a caught error:

```javascript
} finally {
  if (filePath) {
    fs.promises.unlink(filePath).catch(() => {}); // non-blocking, swallow ENOENT
  }
}
```

---

## 3. Data Integrity & Logic

### 3.1 Silent Emissions Fallback Corrupts Results

**File:** `backend/api/tag.js:120-138` — when `estimateEmissions(parsed)` throws, the catch block calls `withFallbackCareForEmissions(parsed)` and retries. The problem is that this fallback silently substitutes `machine_wash_cold` for any null `washing` value, which then flows back into the response as if the tag actually specified cold washing:

```javascript
// Returned to client with no indication it's a fallback:
return res.json({ parsed, emissions, ... });
```

A consumer cannot distinguish a real `machine_wash_cold` result from a defaulted one. Either:
1. Add a `"assumptions_applied": true` field to the response to signal substitution, or
2. Only fall back on specific, known-safe error types (e.g., `TypeError` from a `null` care value), and propagate genuine calculation errors as 500s.

### 3.2 Synonym Resolution Gap

**File:** `backend/ai/emissions.js:32` — fiber lookup:
```javascript
const key = fiber.toLowerCase();
const entry = MATERIALS[key] || MATERIALS["cotton"];
```

The materials table contains `"nylon"` and `"polyamide"` as separate entries with the same emission factor (`15.0`). However, the VLM system prompt uses the example `{fiber:"Silk"}` with a capitalized convention, and the schema allows any string. If the model returns `"Polyamide"` for a tag that reads "NYLON 6", the `key = "polyamide"` lookup succeeds correctly — but if the model returns `"Nylon 6"` (with the numeric grade), it silently falls through to cotton.

The `withFallbackCareForEmissions` fallback in `tag.js` addresses care fields only. There is no equivalent normalization for material fiber names before they reach the emissions calculator.

**Recommended fix:** Add a thin normalization layer between VLM output and emissions input:

```javascript
// backend/ai/synonyms.js
const FIBER_SYNONYMS = new Map([
  ["polyamide", "nylon"],
  ["nylon 6", "nylon"],
  ["nylon 6,6", "nylon"],
  ["lycra", "elastane"],
  ["spandex", "elastane"],
  ["rayon", "viscose"],
  ["tencel", "lyocell"],
  ["lyocell", "lyocell"],
  ["modal", "modal"],
  ["merino wool", "merino"],
  ["lambswool", "wool"],
  ["pima", "pima cotton"],
  ["supima", "pima cotton"],
  ["organic cotton", "organic cotton"],
  ["recycled polyester", "recycled polyester"],
  ["repreve", "recycled polyester"],
]);

export function normalizeFiber(fiber) {
  const key = fiber.toLowerCase().trim();
  return FIBER_SYNONYMS.get(key) ?? key;
}
```

Apply this in `estimateEmissions` before the `MATERIALS[key]` lookup.

### 3.3 Percentage Sum Validation Missing

`emissions.js` does not validate that `materials[].pct` sums to 100. If the VLM returns `[{fiber:"Cotton", pct:60}, {fiber:"Polyester", pct:60}]` due to a multi-language tag duplication, `matFactor` will be computed at 120% of its correct value. Add:

```javascript
const totalPct = parsed.materials.reduce((s, m) => s + m.pct, 0);
if (Math.abs(totalPct - 100) > 5) {
  // Normalize proportionally rather than silently compute wrong values
  parsed.materials = parsed.materials.map(m => ({
    ...m,
    pct: (m.pct / totalPct) * 100,
  }));
}
```

### 3.4 Care Lookup Bug — Wrong Data Source

**File:** `backend/ai/emissions.js` — drying, ironing, and dry-cleaning are all looked up against the `WASHING` table:

```javascript
if (parsed.care.drying && WASHING[parsed.care.drying]) { ... }
if (parsed.care.ironing && WASHING[parsed.care.ironing]) { ... }
if (parsed.care.dry_cleaning && WASHING[parsed.care.dry_cleaning]) { ... }
```

This is correct if `washing.json` contains all care action types (which it does — `tumble_dry_*`, `iron_*`, and `dry_clean` are all in that file). However, the variable name `WASHING` for the combined care table is misleading and will confuse future contributors. Rename the imported constant:

```javascript
// Before:
import WASHING from "../co2_data/washing.json" assert { type: "json" };

// After:
import CARE_FACTORS from "../co2_data/washing.json" assert { type: "json" };
```

### 3.5 Fixed 0.35 kg Weight for All Garments

The weight assumption is hardcoded via `GARMENTS["_default"]`. A denim jacket (~800g) and a cotton t-shirt (~150g) both emit the same lifecycle carbon under this model. This is a known simplification, but if garment-type data is available from the VLM (e.g., "DENIM JACKET" in `ocr_text`), basic heuristic weight assignment would improve accuracy substantially. At minimum, document this assumption in the API response:

```javascript
assumptions: {
  weight_kg: weight,
  weight_source: "default_fixed_estimate",   // Add this
  origin: parsed.country || "unknown",
  washes_lifetime: washes,
}
```

---

## 4. Efficiency & Cost Management

### 4.1 Always-High Image Detail

Sending `detail: "high"` for every image is the single largest cost lever. OpenAI's high-detail mode tiles the image and can use 1,000–4,000 tokens per image. For a clothing tag photo (dense text, small area, high contrast), `detail: "low"` uses a fixed 85 tokens.

**Recommended approach:** Pre-scale images server-side before sending:
```javascript
// backend/api/tag.js — before calling tagExtractor
import sharp from 'sharp';

const MAX_SIDE = 768; // px — sufficient for tag text
const resized = await sharp(imageBuffer)
  .resize(MAX_SIDE, MAX_SIDE, { fit: 'inside', withoutEnlargement: true })
  .jpeg({ quality: 85 })
  .toBuffer();
const b64 = resized.toString('base64');
const dataUrl = `data:image/jpeg;base64,${b64}`;
```

Then pass `detail: "auto"` and let OpenAI tile only if the image actually needs it (it won't, at 768px). This alone can reduce vision token cost by 80–95% with no measurable accuracy loss for tag extraction.

`sharp` is a fast native module with no meaningful startup overhead; it would replace the non-existent preprocessing currently done in the Node backend.

### 4.2 Prompt Verbosity

The system prompt is ~400 tokens. For a high-volume use case, this is a prime candidate for **OpenAI's prompt caching** (available on GPT-4o). Prompt caching requires the cacheable prefix to be ≥1,024 tokens, so combine the system prompt with the static JSON schema description into a single large system message to hit the threshold and cache the full prefix.

### 4.3 CLIP Embedding on Every Cache Miss

**File:** `backend/cache/embedding.js` — `runClipExtraction` loads the `Xenova/clip-vit-base-patch32` model lazily on first call. Model loading can take 2–10 seconds in WASM environments. Subsequent calls are fast (model is cached in memory), but the first request after a cold start will be very slow.

**Fix:** Eagerly load the CLIP extractor at server startup:
```javascript
// backend/server.js or app.js
import { getClipExtractor } from './cache/embedding.js';
await getClipExtractor(config.semanticClipModel); // warm the model at boot
```

### 4.4 `@xenova/transformers` for a Tag-Matching Task

CLIP embeddings are designed for cross-modal image-text similarity. For a same-modality image-to-image tag cache, a perceptual hash (pHash) or the existing fingerprinting approach is simpler, faster, and produces fewer false positives for tag images (which have a specific, predictable visual structure). The fingerprint path in `embedding.js` is already implemented — consider making it the default rather than a fallback, and reserving CLIP for cases where fingerprint similarity is ambiguous.

---

## 5. Maintainability & Type Safety

### 5.1 Backend Lacks TypeScript

The entire `backend/` directory is plain JavaScript. The mobile client has strict TypeScript types in `mobile/src/types/api.ts`, but the backend that produces those responses has no compile-time type checking. The Python codebase has Pydantic-style dataclasses. The Node.js backend is the odd one out.

**Recommendation:** Convert `backend/ai/` and `backend/api/` to TypeScript, or at minimum add JSDoc type annotations and `@ts-check` at the top of critical files (`gpt.js`, `emissions.js`, `tag.js`). The mobile `ParsedTag` and `TagEmissions` interfaces already exist and should be the source of truth — colocate or import them as shared types.

### 5.2 `response.choices[0].message.content` is Never Null-Checked

**File:** `backend/ai/gpt.js`:
```javascript
return JSON.parse(response.choices[0].message.content);
```

`message.content` can be `null` when the model is using tool calls or when a safety filter triggers a content block (refusal). Add:
```javascript
const content = response.choices[0]?.message?.content;
if (!content) {
  throw new Error(`VLM returned no content. finish_reason: ${response.choices[0]?.finish_reason}`);
}
return JSON.parse(content);
```

### 5.3 Python Schema / Node Schema Divergence

The Python `TagRecord` dataclass (`code/schemas.py`) and the TypeScript `ParsedTag` interface (`mobile/src/types/api.ts`) are structurally different from each other and from the JSON Schema in `gpt.js`. The Python schema has `garment_type`, `weight_g`, `dye_hint`, and `printed` fields that do not exist in the Node backend. The TypeScript schema has `ocr_text` missing. There is no single source-of-truth schema.

**Recommendation:** Define the canonical schema in one place (e.g., a JSON Schema file at `shared/schemas/tag.schema.json`) and generate both TypeScript types and Python dataclasses from it. Tools like `json-schema-to-typescript` and `datamodel-code-generator` can automate this.

### 5.4 Dependency Observations

- `express: "^5.2.1"` — Express v5 is still in RC/beta as of mid-2025. Pin to `"~5.2.1"` or use `"^4.21.x"` for production stability. Express 5 has breaking changes in async error handling that may not be fully documented for all middleware (including `multer v2`).
- `@xenova/transformers: "^2.17.2"` — Transformers.js has moved to `@huggingface/transformers` for v3+. The `@xenova` namespace is unmaintained. If CLIP stays in the architecture, migrate to the `@huggingface/transformers` package.
- `axios: "^1.13.5"` — Axios is imported in `package.json` but not visibly used in the backend code paths reviewed; native `fetch` is used instead in some places. Audit and remove if unused to reduce bundle size.
- No lockfile issues observed; `package-lock.json` appears present.

### 5.5 No Input Size Limits on Image Upload

**File:** `backend/api/tag.js` — `multer` is configured but the maximum file size is not set:
```javascript
const upload = multer({ dest: os.tmpdir() });
```

An attacker or misbehaving client can upload a 100MB image, which will be:
1. Written to disk (tmpdir)
2. Read into memory as a Buffer
3. Base64-encoded (33% larger)
4. Sent to OpenAI

Set an explicit limit:
```javascript
const upload = multer({
  dest: os.tmpdir(),
  limits: { fileSize: 10 * 1024 * 1024 }, // 10 MB max
});
```

---

## Quick-Win Priority List

| Priority | File | Change |
|---|---|---|
| High | `backend/ai/gpt.js` | Add retry logic with exponential backoff for 429/503 |
| High | `backend/ai/gpt.js` | Add `fiber` enum to JSON Schema; add `pct` min/max |
| High | `backend/ai/gpt.js` | Add multi-language dedup and percentage-sum instructions to prompt |
| High | `backend/ai/emissions.js` | Add synonym normalization layer before MATERIALS lookup |
| High | `backend/api/tag.js` | Add `limits.fileSize` to multer config |
| Medium | `backend/api/tag.js` | Add `sharp` resize to 768px before VLM call; switch to `detail: "auto"` |
| Medium | `backend/ai/emissions.js` | Add pct-sum validation and proportional normalization |
| Medium | `backend/ai/emissions.js` | Rename `WASHING` → `CARE_FACTORS`; document `weight_source` in assumptions |
| Medium | `backend/api/tag.js` | Change `finally` cleanup to non-blocking `fs.promises.unlink` |
| Low | `backend/` | Add `@ts-check` / migrate to TypeScript |
| Low | `backend/server.js` | Eagerly load CLIP extractor at startup |
| Low | `package.json` | Replace `@xenova/transformers` with `@huggingface/transformers` v3 |
| Low | `shared/` | Consolidate Python, Node, and TS schemas into single source-of-truth |
