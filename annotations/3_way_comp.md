# Three-way Comparison: gpt5 vs gem-25-pro vs gem-3-pro-prev

## Detection coverage (76 source images)

| Run | Detected | Missed | Notes |
| --- | --- | --- | --- |
| **gpt5** | 63/76 (82.9%) | 13 | The only one to miss `IMG_8584.JPG` (a 3-fiber wool/nylon/cotton blend) |
| **gem-25-pro** | 64/76 (84.2%) | 12 | |
| **gem-3-pro-prev** | 64/76 (84.2%) | 12 | Identical detection set to gem-25-pro |

**12 source images are missed by all three** — these are almost certainly unreadable crops (`IMG_8539`, `_8573`, `_8594`, `_8603`, `_8607`, `_8609`, `_8611`, `_8616`, `_8620`, `_8627`, `_8629`, `_8690`), not model failures.

## Field-by-field (63 files common to all three)

| Field | Best | Note |
| --- | --- | --- |
| **Detection** | gem-25-pro / gem-3-pro-prev (tie) | gpt5 misses IMG_8584 |
| **Country** | gem-25-pro | 20 nulls vs 23 for the others; only 1 disagreement (`"Viet Nam"` vs `"Vietnam"` in [IMG_8600.JPG.ann](gpt5/IMG_8600.JPG.ann)) |
| **Care: washing** | **gpt5 ≈ gem-3-pro-prev** | The big finding — gem-25-pro is the outlier in **11 of 11** disagreements, labeling `machine_wash_gentle` where both other models say `machine_wash_cold`. 2-vs-1 signal against gem-25-pro. |
| **Care: drying** | tie (34/35 agree) | |
| **Care: ironing** | **gpt5 ≈ gem-3-pro-prev** | Same pattern: gem-25-pro alone says `iron_low` on [IMG_8601.JPG.ann](gpt5/IMG_8601.JPG.ann) where the others say `iron_medium`. |
| **Care: dry_cleaning** | tie (all three agree on the 11 non-null) | |
| **Materials** | tie | All three have similar pct-sum sanity (~89–91% sum to 95–105%). gem-25-pro and gem-3-pro-prev have identical totals (125 entries); gpt5 has 122. The same ~5 multi-section tags trip all three. |
| **Emissions mean** | n/a (derived) | gem-3-pro-prev: 10.69, gpt5: 10.28, gem-25-pro: 9.89 |
| **OCR length** | tie (mean 155 chars across all three) | |

## Outliers worth knowing

| File | Outcome | Who's right? |
|---|---|---|
| **IMG_8615.JPG** (cashmere) | gpt5 & gem-3-pro-prev: 53.03 kg ("100% CASHMERE"); gem-25-pro: 2.28 kg (missed materials) | **2-vs-1 against gem-25-pro** — it missed the materials line |
| **IMG_8702.JPG** (multi-section) | gpt5: 13.74 (body only); gem-25-pro & gem-3-pro-prev: 39.99 (all sections) | Both interpretations defensible; gpt5 is the outlier here, but its pct-sum (100%) is sounder than the others' 300% |
| **IMG_8584.JPG** | gem-25-pro & gem-3-pro-prev detected; gpt5 didn't | gpt5 miss |

## Takeaway

- **gem-3-pro-prev looks the strongest overall**: it shares gem-25-pro's detection advantage (one more file than gpt5) while tracking gpt5's care-label outputs, which appear more accurate based on the consistent 2-vs-1 signal against gem-25-pro.
- **gem-25-pro has a systematic gentle-vs-cold bias** on washing labels — present in ~17% of detected tags. This is the single most actionable finding.
- **gpt5's main weakness is detection** (one extra miss) and its handling of multi-section tags (picks one section instead of aggregating).
- **All three are essentially tied on OCR fidelity and country extraction**, with gem-25-pro slightly ahead on country coverage.

If you can only pick one: **gem-3-pro-prev**. If you want to validate the care-label bias against ground truth, the 11 `machine_wash_cold` / `machine_wash_gentle` files plus [IMG_8601.JPG.ann](gpt5/IMG_8601.JPG.ann) are the priority set to inspect.
