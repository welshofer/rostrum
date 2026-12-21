# Performance measurements

## Slide-order reads

Iteration, outline extraction and prevailing-background queries snapshot the
ordered slide targets once per operation using the existing relationship ID
index. Parts are resolved as needed. Outline warnings keep the original slide
numbers even when a relationship or part is missing. A later operation sees
edits to the slide order without requiring explicit cache invalidation.
Whole-deck SVG export, slide numbers, dates and footers use the same traversal.
They still throw at the first unreadable slide in the requested range; skipping
an opening slide does not renumber the rest.

## Lectern table extraction

Inspection and Markdown export count namespace-matched rows and grid columns
before allocating the rectangular text result. They stop each row at the grid
width. A foreign lookalike does not consume a slot; a native cell without a
text body still does. This avoids building temporary arrays of every scoped
child for first-element lookups. Both existing cell budgets still apply.

## Exported attachment names

Outline extraction assigns names case-insensitively within each slide folder.
When distinct parts share a basename, the next search resumes after the last
assigned suffix instead of trying every earlier number again. Explicitly named
files still reserve their own names, and the first free suffix is unchanged.
Sanitized basenames are limited to 80 characters and leave room for a numeric
suffix or `.md` within 255 UTF-8 bytes. An extension is kept when it fits with
a nonempty stem. This component limit does not bound the full destination path.

## Latest reconciled measurements

The 2026-11-20 archive slice and codec follow-up replaces single-byte `CRC32`
with Slicing-by-8 (`1.45 GiB/s` on 64 MiB in Release), switches
`ZipReader.rawEntryPayload` to zero-copy `Data` slices, opens file URLs with
`.mappedIfSafe` while keeping clean `STORED` (`method == 0`) parts deferred via
`verifiedStored` (rebasing public `Data` reads to `startIndex == 0`), and bounds
`Deflate`'s `prev` table to a 32 KiB ring buffer with 8-byte match scanning,
32-bit bit-buffer flushes, and RFC 1951 `BTYPE=00` stored-block fallback on
incompressible blocks (`1,048,576` B high-entropy input → `1,048,731` B,
`+0.015%`). Seven alternating fresh-process pairs (after one warmup pair) on one
Linux x86-64 host (2 vCPUs, Swift 6.1.2, Release) compare `ed52b69` with the
candidate; all eight scenarios produce byte-identical saved `.pptx` hashes
(`savedOutputSHA256`), and every sample is in the
[raw record](benchmarks/2026-11-20-zero-copy-slices-slicing-by-8-deflate.json).

| Input | Phase | Baseline CPU (ms) | Candidate CPU (ms) | CPU change | Baseline peak RSS | Candidate peak RSS |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| FromKeynote.pptx | open | 139.25 | 63.11 | -54.7% | 160.09 MiB | 101.23 MiB |
| FromKeynote.pptx | reopen | 122.24 | 50.52 | -58.7% | 160.09 MiB | 101.23 MiB |
| FromKeynote.pptx | initial-save | 25.99 | 12.91 | -50.3% | 160.09 MiB | 101.23 MiB |
| FromKeynote.pptx | unchanged-save | 19.02 | 13.47 | -29.2% | 160.09 MiB | 101.23 MiB |
| MovieAndComments.pptx | open | 75.89 | 22.52 | -70.3% | 126.30 MiB | 81.14 MiB |
| MovieAndComments.pptx | reopen | 64.87 | 11.61 | -82.1% | 126.30 MiB | 81.14 MiB |
| FromGoogleSlides.pptx | open | 18.85 | 9.80 | -48.0% | 44.78 MiB | 44.78 MiB |
| FromGoogleSlides.pptx | reopen | 16.18 | 7.55 | -53.3% | 44.78 MiB | 44.78 MiB |
| SimplePowerPoint.pptx | open | 2.01 | 1.80 | -10.7% | 44.78 MiB | 44.78 MiB |
| SimplePowerPoint.pptx | reopen | 1.28 | 1.02 | -20.5% | 44.78 MiB | 44.78 MiB |
| slides-100 | initial-save | 16.94 | 14.09 | -16.8% | 44.78 MiB | 44.78 MiB |
| slides-1000 | initial-save | 154.59 | 133.67 | -13.5% | 59.57 MiB | 57.56 MiB |
| slides-1000 | reopen | 42.04 | 37.12 | -11.7% | 59.57 MiB | 57.56 MiB |
| table-200x50 | initial-save | 102.03 | 82.21 | -19.4% | 175.91 MiB | 175.82 MiB |
| table-200x50 | one-cell-edit-save | 99.76 | 82.15 | -17.6% | 175.91 MiB | 175.82 MiB |
| table-200x50 | reopen | 12.63 | 3.79 | -70.0% | 175.91 MiB | 175.82 MiB |
| images-unique | initial-save | 6.63 | 5.88 | -11.3% | 44.78 MiB | 44.78 MiB |
| table-200x50 | render | 644.46 | 660.08 | +2.4% | 175.91 MiB | 175.82 MiB |

| Isolated file-to-file (`Presentation(contentsOf:)` + 1-slide edit + `save(to:)`) | `.strict` open (ms) | `.strict` total (ms) | `.onAccess` open (ms) | `.onAccess` total (ms) | Isolated peak RSS |
| --- | ---: | ---: | ---: | ---: | ---: |
| FromKeynote.pptx | 62.46 | 69.44 | 13.17 | 20.14 | 39.09 MiB |
| MovieAndComments.pptx | 20.66 | 25.52 | 10.79 | 16.28 | 34.08 MiB |
| FromGoogleSlides.pptx | 9.15 | 13.07 | 2.80 | 6.83 | 21.88 MiB |
| SimplePowerPoint.pptx | 1.53 | 3.39 | 1.05 | 2.94 | 18.98 MiB |

Zero-copy archive slices, `.mappedIfSafe` file reads, deferred `STORED` part
materialization, and Slicing-by-8 `CRC32` cut `.strict` open CPU by 48–70% on
multi-megabyte decks and reduce `rostrum-bench` process peak RSS (which also
holds an in-memory `serializedData()` buffer for `reopen`) by 58.86 MiB (-36.8%)
on `FromKeynote.pptx` and 45.16 MiB (-35.8%) on `MovieAndComments.pptx`; in an
isolated file-to-file open + edit + save process, peak RSS stays at 39.09 MiB
for `FromKeynote.pptx` (`21.0 MB`) and 34.08 MiB for `MovieAndComments.pptx`
(`15.9 MB`). `OPCArchive` `.onAccess` `lazy-open` drops from `9.80 ms` to
`0.29 ms` (-97.1%) on `MovieAndComments.pptx` and from `6.38 ms` to `0.44 ms`
(-93.2%) on `FromKeynote.pptx`. `Deflate` + `CRC32` changes reduce `initial-save`
CPU by 13.5–19.4% across `slides-100`, `slides-1000`, and `table-200x50`. Small
non-codec phases retained normal run-to-run drift (`images-unique` `image-import`
+8.0%, sub-millisecond `first-slide` / `traversal` on `FromGoogleSlides.pptx`,
and `table-200x50` `render` +2.4%); rendering algorithms were untouched and no
rendering speedup or native Mac measurement is claimed.

The 2026-11-19 archive read/passthrough follow-up replaces eager uncompressed
`Part` allocation during `.strict` open with streaming `Inflate.verify` (a
fixed ~64 KiB sliding window), indexes `/ppt/media/*` deduplication from
central-directory `(size, crc)`, preserves RFC 1951 stored-block media framing
(`u + u/512 + 64`), and adds opt-in `Presentation(data:validation: .onAccess)`.
Seven alternating fresh-process pairs (after one warmup pair) on one Linux
x86-64 host (2 vCPUs, Swift 6.1.2, Release) compare `fc69498` with the
candidate; every exact-output scenario sample is in the
[raw record](benchmarks/2026-11-19-streaming-verify-on-access.json).

| Input | Phase | Baseline CPU (ms) | Candidate CPU (ms) | CPU change | Baseline peak RSS | Candidate peak RSS |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| FromKeynote.pptx | open | 154.76 | 124.52 | -19.5% | 200.52 MiB | 160.08 MiB |
| FromKeynote.pptx | reopen | 126.84 | 111.54 | -12.1% | 200.52 MiB | 160.08 MiB |
| FromGoogleSlides.pptx | open | 19.93 | 17.84 | -10.5% | 47.71 MiB | 44.77 MiB |
| FromGoogleSlides.pptx | reopen | 17.46 | 15.51 | -11.1% | 47.71 MiB | 44.77 MiB |
| MovieAndComments.pptx | open | 68.69 | 68.73 | +0.1% | 126.30 MiB | 126.33 MiB |
| SimplePowerPoint.pptx | open | 2.02 | 1.96 | -2.9% | 44.77 MiB | 44.77 MiB |
| slides-1000 | reopen | 42.86 | 40.08 | -6.5% | 59.96 MiB | 59.67 MiB |
| slides-1000 | unchanged-save | 27.12 | 26.32 | -3.0% | 59.96 MiB | 59.67 MiB |
| table-200x50 | reopen | 15.06 | 11.92 | -20.8% | 175.88 MiB | 175.95 MiB |
| images-unique | reopen | 4.46 | 4.25 | -4.7% | 44.77 MiB | 44.77 MiB |
| images-unique | unchanged-save | 3.28 | 3.10 | -5.5% | 44.77 MiB | 44.77 MiB |
| table-200x50 | render | 605.33 | 608.24 | +0.5% | 175.88 MiB | 175.95 MiB |

| Real-deck open + 1-slide edit + save | `.strict` open CPU (ms) | `.onAccess` open CPU (ms) | Open change |
| --- | ---: | ---: | ---: |
| FromKeynote.pptx | 110.11 | 22.31 | -79.7% |
| FromGoogleSlides.pptx | 15.91 | 3.93 | -75.3% |
| MovieAndComments.pptx | 55.92 | 14.25 | -74.5% |
| SimplePowerPoint.pptx | 1.67 | 1.02 | -39.2% |

All seven non-Keynote paired scenarios produce byte-identical saved `.pptx`
hashes (`outputSHA256`). `FromKeynote.pptx` now preserves Keynote's `8,023,368` B
DEFLATE stream on `ppt/media/image1.jpeg` (`+656 B` of RFC 1951 stored-block
headers) instead of rewriting it `STORED`, changing its saved size from
`20,972,284` B to `20,972,940` B while keeping all 84 decoded entries identical
(verified with Python's `zipfile`) and preserving 84/84 raw compressed payloads.
Streaming `.strict` verification cuts `FromKeynote.pptx` peak RSS by 40.44 MiB
(-20.2%) and open CPU by 19.5%; `MovieAndComments.pptx` (whose 15.8 MB `.mp4` is
already `STORED` and still CRC-checked in `.strict` mode) is unchanged in
`.strict` mode and 74.5% faster to open under `.onAccess`. Few-millisecond
render controls (`1–2 ms` on single-slide decks) fluctuated +4.8% to +14.4%
across pairs while `table-200x50` render stayed flat (+0.5%); no rendering
speedup or native Mac measurement is claimed.

The 2026-11-13 open/save work replaces three inner loops and leaves rendering
algorithms alone: table-driven inflate, a direct parser for plain XML parts, and
a DEFLATE encoder with lazy matching and dynamic Huffman blocks, plus reuse of
encoded relationship streams across saves. Nine alternating fresh-process pairs
per scenario on one Linux x86-64 host (4 cores, Swift 6.1.2, Release) compare
`b445456` with the candidate. Values are median process CPU milliseconds; every
sample is in the [raw record](benchmarks/2026-11-13-open-save-codecs.json).

| Input | Phase | Baseline | Candidate | Change |
| --- | --- | ---: | ---: | ---: |
| FromKeynote.pptx | open | 417.63 | 165.01 | -60.5% |
| FromGoogleSlides.pptx | open | 37.50 | 21.85 | -41.7% |
| MovieAndComments.pptx | open | 69.76 | 68.24 | -2.2% |
| SimplePowerPoint.pptx | open | 3.65 | 2.03 | -44.3% |
| slides-1000 | reopen | 75.54 | 43.86 | -41.9% |
| slides-1000 | traversal | 79.18 | 21.38 | -73.0% |
| table-200x50 | first-slide | 241.06 | 68.08 | -71.8% |
| slides-1000 | initial-save | 94.79 | 149.67 | +57.9% |
| slides-1000 | unchanged-save | 42.47 | 25.76 | -39.3% |
| table-200x50 | initial-save | 122.75 | 93.36 | -23.9% |
| FromKeynote.pptx | unchanged-save | 14.38 | 15.32 | +6.5% |
| FromGoogleSlides.pptx | initial-save | 2.59 | 3.81 | +47.0% |
| FromGoogleSlides.pptx | warm-unchanged-save | 2.99 | 3.97 | +32.7% |
| table-200x50 | render | 597.67 | 599.19 | +0.3% |

| Saved output | Baseline bytes | Candidate bytes | Change |
| --- | ---: | ---: | ---: |
| FromGoogleSlides.pptx | 2,665,145 | 2,664,319 | -0.0% |
| FromKeynote.pptx | 20,972,997 | 20,972,284 | -0.0% |
| MovieAndComments.pptx | 15,913,827 | 15,913,323 | -0.0% |
| SimplePowerPoint.pptx | 34,006 | 33,562 | -1.3% |
| images-unique | 62,576 | 60,203 | -3.8% |
| slides-100 | 125,590 | 113,528 | -9.6% |
| slides-1000 | 1,179,214 | 1,066,388 | -9.6% |
| table-200x50 | 74,990 | 53,603 | -28.5% |

Opening is 40–60% cheaper where parts are deflated or XML-heavy, and unchanged
on the deck whose media is mostly stored. Parsing 4.3 MB of slide XML falls from
232 ms to 49 ms. The costs are real and retained above: a first save of many small
XML parts spends about 58% more CPU compressing them for a 10% smaller file,
small real decks show the same effect at millisecond scale, and several
few-millisecond phases moved in both directions between runs. Saved bytes
differ from the baseline by design; all eight outputs keep identical entry names
and decoded bytes, checked with Python's `zipfile`, so the benchmark driver's
byte-identical pairing guard was replaced by that comparison for this record.
Render time for the 10,000-cell table is unchanged, and no rendering speedup is
claimed. These are Linux measurements; no native Mac, memory or app-level result
is established, and peak RSS was not compared.

The [2026-10-22 native Mac collection](NATIVE-PERFORMANCE-FIDELITY-20261022.md)
completes five alternating diagnostic pairs and 14 native regressions on one
Release build. Three shared runs fail exact pixels in JPEG regions; repeated
inline controls also reproduce the instability. Shared fonts remain disabled.
Locked-screen offscreen timings are retained with adverse pairs and cannot
establish a product speedup. Production first-visible-slide and attributable
WebKit resource measurements remain blocked by the locked Mac.

The [generated-layout integration](GENERATED-LAYOUTS-20261017.md) preserves all
45 single-render and 450 batched production control artifacts. Seven paired
Linux Release batches on the final fixture retain −1.05% to +3.58% process CPU
changes, including a template slowdown; peak RSS remains nearly unchanged.
The initial batches, noisier single-render comparison and every adverse sample
are retained. The final paired 16:9/4:3 review decks take median 748 ms CPU,
780 ms elapsed and 48.57 MiB peak RSS in fresh processes. This is a capability
expansion, not a speedup or performance-parity claim.

The [table measurement follow-up](TABLE-MEASUREMENT-20261017.md) reuses exact
style bytes and immutable input-key hashes inside each operation. Seven paired
Linux Release runs measure 7.98% lower small-plain planning CPU (3.01% process
CPU), 7.07% lower large-plain process CPU and 19.33% lower repeated-text process
CPU. Large column-span and measured rotated controls are roughly unchanged.
Peak RSS changes remain small, with slight increases in some rotated controls.
All 388 horizontal/rotated artifacts, 1,248 detailed snapshots, 84 prior Calibri
artifacts and both accepted rotated decks plus their ten SVGs match. All controls
and individual adverse pairs remain in the report; no native Mac speedup is claimed.

The [rotated table-text expansion](TABLE-ROTATED-TEXT-20261017.md) preserves
264 existing control artifacts, 84 accepted Calibri artifacts and every existing
field in 1,248 detailed layout/shaping snapshots. Five alternating Linux Release
pairs retain mixed costs: process CPU changes range from -1.16% to +7.07%, with
small plain/span cases slower and a 2.73% slowdown for large column spans. Peak
RSS medians differ by less than 0.25 MiB. New 90°/270° cases reproduce 124 artifacts
and retain absolute planning/composition CPU, elapsed and memory measurements.
This is a capability expansion, not a general speedup or native Mac claim.

The [resolved run-metrics comparison](TEXT-LAYOUT-20261017.md) removes redundant
font lookup during wrapped-fragment measurement. Seven alternating Linux Release
pairs/batches measure 2.50–3.55% lower whole-process CPU for large merged/header
tables and 6.82% lower fitting CPU for distinct mixed text. Table phase gains are
smaller and inconsistent; fallback fitting and short shrinking retain 2.55% and
1.54% CPU slowdowns. All table, native typography, fitting, snapshot and approved
Calibri outputs match. Peak RSS differs by less than 0.4 MiB; no general memory
or native Mac speedup is established. A broader span rewrite was discarded after
mixed results; the report retains both experiments separately.

The [composition follow-up](TABLE-COMPOSITION-20261017.md) resolves the shared
table/caption template style once per composition call, retaining all fresh
validation. Seven paired Linux Release runs measure 6.99–9.72% lower composition
CPU for distinct-text plain tables and 19.93% for repeated text, with all 264
output artifacts and six Calibri review decks unchanged. Peak RSS is essentially
unchanged. Whole-process gains are smaller; one-page controls retain 1.68%/0.44%
process-CPU slowdowns. The earlier 4–5% slowdowns below did not reproduce
consistently with the exact historical binaries; both records remain available.
These results establish no native Mac or general startup improvement.

The [multi-row header comparison](TABLE-REPEATED-HEADERS-20261016.md) preserves
142 existing geometry/deck/SVG artifacts and reproduces 44 new artifacts. Existing
Linux Release phase medians range from -3.1% to +4.6%; plain-table composition
retains two 4–5% slowdowns. Peak RSS is essentially unchanged. This is a capability
expansion with measured costs, not a general speedup claim. All 35 paired controls
and 20 new-workload processes retain CPU, elapsed and memory samples.

The [shared-font preparation follow-up](PREVIEW-PREPARATION-20261016.md) measures
52.7%/55.6% lower median paired first/repeat preparation CPU on the supplied
28-slide SVG corpus. All five pairs improve and 68 prepared-document/resource
artifacts match across the four workloads. Small adverse samples are retained;
peak RSS is essentially unchanged. This optimizes an opt-in experiment, not
normal app loading, and establishes no native WebKit or visible-frame speedup.

The [font-registration record](FONT-REGISTRATION-20261015.md) removes the second
parse of faces already validated by Lectern. On five fixed Linux Release probes,
first registration CPU falls 30–40% for available fonts and second fresh
registration 44–47%; the missing-font control has no demonstrated benefit.
All 50 saved artifact entries match across 80 fresh processes. Raw CPU/elapsed
and peak RSS include small adverse control medians and separate the registration
stage from total probe work. Native Mac timing remains pending.

The [thumbnail cache record](THUMBNAIL-CACHE-20261015.md) uses the user's Mac
profile to identify unnecessary full-SVG work on bitmap cache hits. A Release
Linux isolation on those 28 SVGs reduces repeat lookup CPU from 504 ms to 10 ms,
plus 26 ms to prepare the new records. Raw samples include tiny adverse controls
and essentially unchanged process peak RSS. Cache retention now has a byte
budget as well as an entry cap. This is not a measured Mac app speedup; the
updated native probe must be rerun on the same deck.

The [production preview pipeline record](PREVIEW-PIPELINE-20261015.md) separates
font setup, layout, save/reopen and SVG costs and adds a local Mac bitmap probe.
Bounded reuse of accepted source-note page plans shows **2.30%** lower median
paired whole-process CPU on the Linux template/table workload, with identical
artifacts across 96 fresh processes. Other fixtures are controls, including
small slowdowns; native Mac measurements and first-visible-frame latency remain
pending.

The [authored pagination decision record](CONTINUATION-PERFORMANCE-20261014.md)
measures production Lectern rendering, saving and saved-deck previews on Linux.
Across ten retained alternating pairs per fixture, long-source CPU improves
**10.37%**, dense text **6.20%**, and dense cited text **7.59%**. All 176 processes
retain identical PPTX bytes, SVGs and ordered diagnostics relative to the baseline.
Peak RSS rises about 0.1 MiB on several cases and is effectively unchanged for
long sources; the small control has a 3.41% paired CPU slowdown. The record retains
all samples, elapsed times, bounds and missing-font conditions. It does not measure
native Mac font performance or establish a general memory reduction.

That optimization follows [authored continuation reflow](CONTINUATION-REFLOW-20261014.md),
which intentionally changes layouts: the asymmetric comparison fixture goes from
nine slides to four, and a moderate citation fits on one slide instead of two.
The reflow report retains its extra long-source CPU cost; the subsequent cache
comparison uses the reflow implementation as its baseline and preserves its output.

The [production table integration](LECTERN-TABLES-20261013.md) records authored
and template generation/recovery costs on both 4:3 and 16:9 canvases. Measured
columns and pagination perform more work than the former estimate, so those
correctness costs are separate from the preserving table-search optimizations.
The [font embedding record](FONT-EMBEDDING-20261013.md) likewise distinguishes
first embedding, repeated no-op embedding and conflict refusal.

The [general pagination record](PAGINATION-PREFIX-20261013.md) measures 74–90% lower
paired CPU for long paragraph fixtures and 47–79% for long continuous-text
fixtures. Later pages start their search near the previous page’s size instead
of repeatedly measuring long remaining suffixes. All 187 saved-output artifacts
match. Short controls retain observed variation/slowdowns, and there is no
general peak-memory claim. The record includes the rejected first attempt,
final raw CPU/elapsed/RSS samples and fresh callback cancellation regressions.

The [table fragment reuse record](TABLE-SHAPING-20261013.md) measures 13.24% lower
paired planning CPU and 13.02% lower composition CPU for a 1,000-row distinct-text
merged table. All five pairs improve; all 1,480 comparison artifacts preserve
geometry, ordered diagnostics, saved decks and SVGs. Small/estimated controls
include observed slowdowns, and peak RSS shows no general reduction. The record
retains all CPU, elapsed-time and memory samples and bounds the result to this
workload.

Earlier [column-search preparation](TABLE-PREPARATION-20261012.md) and
[horizontal-span work](TABLE-SPANS-20261012.md) retain their own before/after
records. Preparation is per operation; font or content changes are rechecked on
the next call. Width trials still perform width-dependent wrapping and shaping.

The [shared table layout record](TABLE-LAYOUT-20261012.md) measures actual native
cell planning and complete small-table composition. It retains the correctness
cost against the former fixed-style estimate, registered-font scaling through
10,000 cells, an independent geometry reference, memory scope and raw samples.

The [prepared fitting record](PREPARED-FITTING-20261012.md) measures 16–18% lower
paired CPU during template shrinking and 18% for distinct mixed-size authored
text, against the shared-geometry implementation. All 26 benchmark decks and
1,248 independent layout/shaping snapshots are identical. Already-fitting and
small repeated controls show no consistent gain; the record retains their
regressions, memory costs and raw samples.

The [template rich-text fitting record](TEMPLATE-FITTING-20261011.md) compares
forty layout plans or fit checks per sample. Shared geometry and operation-local
reuse reduce layout-selection CPU medians from about 59–60 ms to 37–38 ms;
shrinking increases from about 39 ms to 69–79 ms. The record retains this
correctness cost, raw paired samples, RSS and saved-output checks.

The [authored rich-text fitting record](AUTHORED-FITTING-20261011.md) measures
composition fitting separately from rendering. Bounded reuse improves repeated
bodies, while distinct text retains a measured correctness cost. Raw CPU,
elapsed, RSS and saved-output checks are retained; no general speedup is claimed.

The [October 11 diagnostic traversal pass](DIAGNOSTIC-TRAVERSAL-PERFORMANCE-20261011.md)
measures 1.77% lower process CPU median for a 10,000-cell fallback table
(14/15 faster pairs) and 4.73% for an image control (15/15), with identical
output and ordered diagnostics across 265 slides. Registered-font table timing
remains inconclusive. The benchmark now records CPU and elapsed time separately;
this result uses its own baseline and does not close cross-platform gates.

The [table-default and border-join experiment](TABLE-DEFAULT-JOINS-PERFORMANCE-20261004-17.md)
retains fidelity costs: custom native table rendering observes a 4.852% paired
slowdown, and the 2,000-cell mixed-width join workload 0.976%. Corrected absent-style
scaling cases observe 7.84–9.75% faster paired medians while intentionally drawing
different paint. An unchanged mixed-RTL control also slows down; substantial
background load prevents general causal or allocation claims.

Separate [ordinary SVG inheritance](RENDER-INHERITANCE-PERFORMANCE-20261004-15.md)
experiments measured 9.09–18.12% lower paired rendering medians for four
200-shape controls. The [Lectern marker workflow](LECTERN-MARKER-PERFORMANCE-20261004-15.md)
measured about 51% lower complete headless recipe times. These have different
baselines from each other and from [mixed-face fidelity costs](MIXED-FACE-SPACING-PERFORMANCE-20261004-16.md).
Their percentages must not be added. The linked reports retain raw measurements,
preservation checks, adverse controls and scope; no universal speedup is claimed.

## Imported-deck rendering checkpoint

The [imported-fidelity update](IMPORTED-FIDELITY-20261003.md) measured a warm
22-slide full-deck SVG median of **57.30 → 47.85 ms (16.5% lower)** across five
interleaved Release runs, with 15 warm passes per run. Both binaries include the
new artwork support. The comparison spans bounded font-resource caching, an
ASCII shaping fast path and a small marker-style correction; it predates later
font and anchoring follow-ups. It excludes file I/O, font registration and
WebKit rasterization. It does not measure startup, scrolling, memory or final
iOS performance, and its improvement must not be added to the table results below.

## Table and text-layout checkpoints

The earlier [glyph-placement checkpoint](LAYOUT-FIDELITY-20261004-9.md)
measured registered 2,000-cell table SVG rendering at **67.71 → 64.82 ms**
(4.26% lower ratio of medians; 3.90% median paired improvement), with all ten
matched pairs faster. SVG size decreased 10.36% and peak process RSS by
3.125 MiB for that workload. Rich-text fitting's small measured slowdown is
inconclusive. These results use their own baseline and cannot be accumulated
with earlier percentages. See the checkpoint for native acceptance limits.

An earlier [October 4 comparison](INTEGRATED-LAYOUT-PERFORMANCE-20261004-4-UPSTREAM.md)
compares integrated source `2953dc1` with its measured baseline `6a1f56f`.
Large fallback rendering is **3.97% slower** and registered-table rendering
**2.51% slower**, each in nine of ten matched pairs, with about 2 MiB additional
peak process RSS. Substantial background load limits attribution. This is an
explicit fidelity tradeoff; performance recovery remains open. Inherited SVG
styling removes 2.03 MB versus the first unhoisted implementation while retaining
470,000 bytes over the large-table baseline. See the October 4 section below.
The later `a47d94b` merge incorporates preview fallback work from main `40f28e5`;
its functional verification is recorded separately, and it was not retimed.

The historical [October 3 combined checkpoint](INTEGRATED-LAYOUT-PERFORMANCE-20261003-3.md)
measures **4.44% faster registered-font table rendering and 5.92% faster fitting**
against that pass's `5654d1b` baseline. Both improve in all ten matched pairs with
nonoverlapping observed ranges, including the new native-calibrated geometry.
Fallback rendering has overlapping ranges. Against the older `cf1b8a0` baseline,
registered rendering improves 5.94%; fitting's 3.73% lower median has overlapping
ranges and one slower pair. Fallback recovery remains unproven. These are local
workload results, with no general speed, memory or cross-platform claim.

The [isolated preserving change](LAYOUT-PERFORMANCE-20261003-3.md) measured larger
registered/fitting gains before the fidelity rules were integrated. It retains
three separately measured cycles and 628-slide output identity; those results
do not replace the combined checkpoint above.

The preceding [combined layout checkpoint](INTEGRATED-LAYOUT-PERFORMANCE-20261003.md)
finds **2.26% slower fallback table rendering and 3.01% slower rich-text fitting**
against `cf1b8a0`, with both slower in all ten matched pairs. Registered-font
table rendering is 0.75% faster with overlapping ranges; there is no meaningful
net speedup claim. One [bounded fast-path attempt](INTEGRATED-LAYOUT-PERFORMANCE-20261003-ATTEMPT.md)
failed to remove these regressions and was discarded. That October 3 pass
profiles and reduces common layout copying while separately measuring the
additional fidelity work.

The preceding isolated [ASCII break-opportunity scan](LAYOUT-PERFORMANCE-20261003-2.md)
measures 83.159 → 79.867 ms for registered-font 2,000-cell table rendering over
ten alternating fresh-process pairs (3.96%), with identical output across 580
slide renders. Smaller fitting/fallback changes have overlapping observed
ranges. This isolated result does not describe the combined tab-layout batch;
no broad speed, memory or cross-platform improvement is claimed.

The preceding [registered-font shaping pass](LAYOUT-PERFORMANCE-20261003.md)
measures 95.177 → 83.413 ms for 2,000-cell table rendering and 19.260 → 14.623 ms
for rich-text fitting over ten alternating fresh-process pairs. Skipping redundant
ASCII normalization improves these workloads by 12.36% and 24.08%, respectively,
with identical output across 576 slide renders. Fallback workloads show no
improvement; no memory or cross-platform speed claim is made.

The preceding [ASCII fallback layout pass](LAYOUT-PERFORMANCE-20261002.md)
measures 171.582 → 165.875 ms median large-table rendering over ten alternating
fresh-process pairs, with identical output across 574 slide renders. It establishes
a 3.33% median improvement on that workload, with no memory improvement. The
[preceding integrated checkpoint](FIDELITY-FOLLOWUP-20261002.md) and measurements
below remain historical evidence; their timings are not matched speedup baselines.

The initial measurements below are retained unchanged; see the follow-up section
for later renderer optimizations. Bulk table edits are substantially faster. The richer renderer remains slower
and whole-scenario peak memory is higher. Cold saves, image insertion and eager
opening show little change in this run; they are not advertised as speedups.

## Method

The [recorded samples](benchmarks/2026-10-01-macos.json) compare library baseline
`83c1f1962e017cc10726fa13f911bff9338c54c8` with final implementation
`e3fc99bc790d7d7c23ca2acacd8f5274d3bdf3cd`. The baseline already contains the
atomic-fill and annotation-duplication repairs; it predates the performance
changes. This is not a comparison against an unchanged release tag.

- Same arm64 Mac, macOS 27.0.1, Apple Swift 6.4
  (`swiftlang-6.4.0.34.1 clang-2100.3.34.1`), optimized release builds.
- One warmup and five measured fresh processes per scenario. The reported p95
  is the maximum of five samples, not a well-estimated population tail.
- Eight synthetic scenarios: 10/100/1,000 slides; 20×10, 100×20 and 200×50
  tables; 250 repeated and 250 unique images. Four existing foreign-producer
  decks were also exercised locally; this compact sample file retains only
  the synthetic scenarios. Their corpus hashes matched between runs.
- Both runs used `/System/Library/Fonts/Supplemental/Arial.ttf`. The final font
  SHA-256 is `525979822591a3447cfc49d943d6f7683508e25543407871c0ed8fed05fd2bd9`.
  The baseline driver did not record a font digest, so its byte identity cannot
  be independently established from that report.
  The benchmark registers this font only for the separate text-fitting phase,
  after rendering. The timed render phase does not register fonts.
- Every scenario output was reopened by python-pptx, including traversal of
  table cells. Synthetic PPTX hashes agree across all five repetitions and
  across the two revisions. That proves neither SVG equivalence nor Office
  visual conformance; see [CONFORMANCE.md](CONFORMANCE.md).

## Comparable phases

All values are milliseconds, shown as **median / observed p95**. These are
same-scenario comparisons. Rendering does more work in the final implementation:
rich text layout, authored image mappings and fidelity diagnostics.

| Scenario and phase | Baseline | Final |
| --- | ---: | ---: |
| 10,000-cell table: populate | 45.259 / 46.223 | 2.943 / 3.165 |
| 10,000-cell table: style | 89.533 / 90.085 | 16.369 / 17.031 |
| 10,000-cell table: render | 70.805 / 71.286 | 259.671 / 264.445 |
| 10,000-cell table: cold unchanged save | 18.678 / 19.038 | 18.425 / 19.882 |
| 10,000-cell table: edit one cell and save | 39.583 / 40.033 | 40.208 / 40.404 |
| 1,000 slides: traversal | 71.769 / 72.382 | 59.163 / 59.849 |
| 1,000 slides: eager reopen | 43.043 / 43.245 | 42.582 / 43.880 |
| 1,000 slides: cold unchanged save | 27.740 / 27.936 | 27.665 / 27.785 |
| 250 unique images: insertion | 29.171 / 29.893 | 29.188 / 30.501 |
| 250 unique images: import | 10.316 / 10.519 | 10.016 / 10.506 |
| 250 unique images: render | 1.426 / 1.438 | 3.827 / 4.002 |

Table population improved **15.4×**, styling **5.5×**, and 1,000-slide traversal
**1.21×** by median. Table rendering takes **3.67×** the baseline time; unique
image rendering takes **2.68×**. These regressions remain open. An intermediate
quadratic scan of accumulated SVG definitions was removed, reducing the
250-unique-image render from 12.61 ms to 3.83 ms, but not back to baseline.

The raw record includes minimum, maximum and relative spread for every phase.
Small absolute timings are noisy; the results do not support universal latency
targets or claims that every operation improved.

## New phases and memory

Warm saves reuse bounded cached compression. The 10,000-cell table's warm
unchanged save is **0.142 / 0.149 ms**, compared with its final cold unchanged
save of **18.425 / 19.882 ms**. The 1,000-slide warm save is
**13.887 / 14.074 ms**, versus cold **27.665 / 27.785 ms**. The baseline did not
record the separate warm phase. Neither comparison predicts a changed-part save.

For 1,000 slides, `OPCArchive` on-access open is **5.315 / 5.451 ms** and first
part access adds **1.603 / 1.660 ms**. This does less work than eager presentation
opening: payload validation/loading is deferred until access. Materializing an
editable `Presentation` still loads and validates the complete document.

Median process peak RSS increased from **175.08 to 199.12 MiB** for the large
table scenario, and **37.31 to 40.41 MiB** for 1,000 slides. These peaks cover
the entire sequential scenario, including rendering and the new lazy/cache
phases; they do not isolate opening or saving. Bounded caches and fewer archive
copies are architectural changes, not evidence of a net process-memory reduction.

## Reproduce and follow up

```sh
ROSTRUM_BENCH_FONT=/path/to/Arial.ttf python3 Tools/rostrum-bench/run.py --runs 5 --output /tmp/rostrum-bench.json
```

Profile rich table layout/diagnostics next, preserving their accuracy contract.
Collect phase-isolated memory measurements and Linux/iOS baselines before
setting regression thresholds. The new save/loading paths were executed on
macOS in this run; Linux runtime validation remains open. No runtime dependencies
were added to the Swift library.


## Renderer follow-up

[Raw follow-up samples](benchmarks/2026-10-01-render-followup.json) retain stage
commits, fixture/output hashes, selected sample indices and caveats. These are
warm renders in one optimized process, a different method from the fresh-process
scenario timings above; do not compare the absolute numbers across methods.

| Stage, same input/output within stage unless stated | Before median | After median |
| --- | ---: | ---: |
| Lazy diagnostic paths/image cache, 10,000 cells | 254.469 ms | 214.984 ms |
| Lazy diagnostic paths/image cache, 250 unique images | 3.372 ms | 2.577 ms |
| Bounded resolved-style cache, 10,000 No Grid cells | 271.578 ms | 216.420 ms |
| Bounded resolved-style cache, 10,000 Grid cells | 381.966 ms | 244.342 ms |
| Office border ownership, 10,000 No Grid cells | 211.565 ms | 207.397 ms |
| Office border ownership, 10,000 Grid cells | 233.825 ms | 225.452 ms |

The diagnostic-path baseline included profiling; its reported table median uses
the final five samples, so treat that percentage as directional. The style-cache
stage checks byte-identical SVG and ordered diagnostics across 888 native
style/flag cases plus large/custom merged tables. The border stage intentionally
changes SVG geometry to match Office ownership; its diagnostic hashes match.
Correcting the historical No Grid GUID and native color/style fidelity changes
render semantics, so a single cumulative speedup would be misleading.

At this checkpoint, resolved style templates are bounded per render (64 variants, approximately
1 MiB); media and diagnostic caches also live only for the current render.
They do not retain stale state across edits. No cross-platform speed claim or
net memory reduction is inferred from these warm render timings.


## October 1 integrated scenario run

[The complete final report](benchmarks/2026-10-01-final-macos.json) records
revision `2783ea38616cfd7c30ad2358c1056b9dc3f19481`, the same local Arial hash,
one warmup and five fresh-process samples for all 12 scenarios. Each output
reopened with python-pptx and table traversal. Every synthetic scenario repeats
an identical output hash. Non-table synthetic output hashes match the earlier
pass; table hashes change with the corrected No Grid GUID. Those table timings
measure the final behavior, not byte-identical work against the earlier pass.

| Final scenario / phase | Median / observed p95 |
| --- | ---: |
| 10,000 cells: populate | 2.785 / 2.838 ms |
| 10,000 cells: style | 15.467 / 16.895 ms |
| 10,000 cells: render | 217.752 / 219.974 ms |
| 10,000 cells: cold unchanged save | 19.262 / 20.589 ms |
| 10,000 cells: warm unchanged save | 0.145 / 0.151 ms |
| 1,000 slides: traversal | 58.923 / 59.365 ms |
| 1,000 slides: eager reopen | 41.556 / 42.594 ms |
| 250 unique images: render | 2.940 / 2.951 ms |

The earlier pass measured table rendering at 259.671 ms and unique-image
rendering at 3.827 ms. Final table peak process RSS is 199.375 MiB, essentially
unchanged from 199.12 MiB in that pass and still above the initial baseline's
175.08 MiB. The 1,000-slide scenario is 41.031 MiB. These results show renderer
latency improvement, not a return to the simpler baseline renderer's speed or
a process-memory reduction. Cross-platform performance and thresholds remain
open.

## October 2 matched follow-ups

The isolated follow-ups are integrated locally. Their source, executable,
input/output and log hashes remain in the linked records. These comparisons
use distinct methods and should not be combined into a single speedup figure.

- [Renderer work](ISOLATED-PERFORMANCE-20261002.md) removes repeated text-style
  serialization, paragraph DOM copying and numeric geometry round trips. Stage
  three's paired warm 10,000-cell renders improve from 161.549 to 141.646 ms
  for the banded table and from 146.847 to 131.870 ms for the grid table. Its
  fresh-process large-table scenario improves from 196.723 to 175.184 ms;
  peak RSS remains essentially unchanged (199.391 versus 199.5 MiB).
- [Image lookup](ISOLATED-FIDELITY-20261002.md) builds a bounded index only
  after sufficient measured work, retaining a cheap path for sparse/small
  relationship collections. The dense 2,000-image case improves from 22.449
  to 20.133 ms in its matched measurement. This is not a claim for every image
  workload.
- [Sectionless construction](ISOLATED-CONSTRUCTION-20261002.md) skips namespace
  and compatibility-context scans when no section extension can exist. The
  1,000-slide median falls from 310.843 to 112.877 ms (63.69%); an independent
  replication measures 311.292 to 111.809 ms. All paired saved outputs are
  byte-identical. Existing ID/URI scans remain, so construction is not claimed
  to have linear complexity.

The richer renderer remains slower than the historical simpler renderer. A
separate frozen-input historical comparison measures 70.893 versus 171.288 ms
(2.416×), with intentionally different output semantics. Neither the measured
improvements nor bounded caches establish lower whole-process memory or
cross-platform performance.


## October 2 final integrated scenario run

[The final report](benchmarks/2026-10-02-final-macos.json) measures combined code
`00a3231` after the table, line API, typography and diagnostics changes. The
[receipt](benchmarks/2026-10-02-final-verification.json) pins the source inputs,
release executable, driver and logs. No build or test jobs ran concurrently.
The same Mac/compiler/font and fresh-process method were used: one warmup plus
five measured repetitions, all 12 outputs independently reopened by python-pptx.
All five saved hashes agree in each scenario; all eight synthetic hashes match
the October 1 final checkpoint. This verifies saved PPTX determinism, not SVG
identity or whole-slide equivalence.

| Scenario / phase | Median / observed p95 |
| --- | ---: |
| 10,000 cells: populate | 2.823 / 2.870 ms |
| 10,000 cells: style | 15.550 / 16.324 ms |
| 10,000 cells: render | 169.529 / 174.626 ms |
| 10,000 cells: cold unchanged save | 18.293 / 18.491 ms |
| 10,000 cells: warm unchanged save | 0.139 / 0.159 ms |
| 1,000 slides: construction | 111.517 / 113.304 ms |
| 1,000 slides: traversal | 58.675 / 60.286 ms |
| 1,000 slides: eager reopen | 41.614 / 41.828 ms |
| 250 unique images: render | 2.954 / 3.064 ms |

The table render median is 22.15% below the previous integrated checkpoint's
217.752 ms, with a 3.95% observed min-to-max spread in the final samples. This
comparison spans correctness changes and is not a claim of identical renderer
semantics. Unique-image rendering is essentially unchanged from 2.940 ms.
The richer table renderer remains about 2.39 times the initial 70.805-ms
baseline. Median table process peak RSS is 199.578 MiB versus 199.375 MiB at the
previous checkpoint; 1,000-slide RSS is 41.0 MiB. There is no measured net memory
reduction. The current style cache retains at most 36 templates and approximately
1 MiB per render. Linux/iOS timings and regression thresholds remain open.


## October 4 native Latin fidelity tradeoff

The [latest matched comparison](INTEGRATED-LAYOUT-PERFORMANCE-20261004-4-UPSTREAM.md)
uses fresh current-main `6a1f56f` and integrated source `2953dc1`. It does **not**
establish performance recovery: large fallback rendering is 3.97% slower and
registered-table rendering 2.51% slower in the observed run; both are slower in
nine of ten pairs. Median process RSS increases by 2.01 and 2.23 MiB respectively.
Substantial variable Time Machine and WindowServer load limits attribution, and
the directional results remain explicit. No general or clean-host speedup,
lower-memory or cross-platform performance claim is made.

The native Latin policy fixes independently measured PowerPoint wrap boundaries.
Its first implementation repeated 2.5 MB of SVG style markup in the large-table
fixture. Inherited styling removes exactly 2.03 MB of that addition while
preserving effective policy and geometry, leaving 470,000 bytes over baseline.
The final pipeline keeps that bounded fidelity cost visible. The fallback-only
optimization and earlier failed experiment remain documented separately;
PERF-1 fallback recovery and clean-host confirmation remain open.
