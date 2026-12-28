# Changelog

Format follows [Keep a Changelog](https://keepachangelog.com/); releases follow
[SemVer](https://semver.org/). Version 1.0 establishes the public API baseline;
the conformance documentation separately describes rendering limitations.

## [Unreleased]

- Add `replaceText` to `Presentation`, `Slide`, `TextFrame` and `Paragraph`. It fills
  in placeholders and renames things across a deck, including phrases PowerPoint has
  split into several runs, and keeps the formatting.
- Section, closing, quote, statement and big-number slides in Lectern decks have a title in
  PowerPoint's outline, slide navigator and accessibility check, and for screen readers.
  They were untitled there. `AuthoredLayoutEngine.finish` and `publishLayout` take the text
  that names such a slide as `title:`.
- `sectionSlide(number:)` puts the number above the title instead of over it.
- A headline of ordinary length no longer fails a Lectern deck when the design's font is
  not installed, as on an iPhone or a Mac without Office. In 121 of the 150 designs a title
  of about 90 characters did, because its two lines were counted as three.
- Japanese, Chinese and Korean lines end inside their box. Their characters were measured
  at half their width where the font does not have them, so previews ran off the slide and,
  without a system text measurement, too much text was accepted.
- Text without spaces continues on the next slide. A paragraph of Japanese or Chinese, or
  a web address, that was too long for one slide used to fail the whole Lectern deck.
- A timeline, quadrant, diagram, quote or big number with more words than its design
  holds no longer fails the whole Lectern deck. It is shown as text, on as many slides
  as it needs. In 31 of the 150 designs a quadrant or a big number failed with only a
  few words on it.
- Chart, metrics, band, diagram, timeline, quadrant, comparison and two-column builders
  take `lead:`, a sentence under the title, as bullet slides already did.
  `comparisonSlide` also takes `kicker:`. Lectern asks the model for both lines and
  dropped them on those layouts; it now shows them, or says word for word what a full
  slide had no room for.
- `calloutSlide` gives its number the room its caption leaves, `quadrantSlide` always
  keeps a line for each heading, and `titleSlide` gives a long subtitle a third row and
  keeps its kicker clear of the line above it. A design with very large titles leaves
  half of each content slide to its content.
- Process badges, pyramid levels, timeline markers and metric numbers keep the design's
  accents. One that is too pale for its background is deepened just enough to read, as
  chart series already were. In 135 of Lectern's 150 designs some of them fell back to
  black, white or plain text color.
- Line heights that a `design.md` gives in pixels, points or percent are read against the
  type size. `line 48px` used to mean forty-eight lines of space.
- Removing or replacing a link also removes its old address from the saved file, where
  it used to stay readable. `Run.setHyperlink(nil)` removes the link from a run.
- `notesText` reads the current copy of speaker notes that a file stores twice for
  compatibility, instead of the copy for older versions of PowerPoint.
- Compile Release builds much faster with Swift 6.3, which spent most of the
  build optimizing one schema table. The table is now stored as text and read on
  first use; the public API and saved files are unchanged.
- Scatter and bubble charts keep `categoryAxisTitle` on their horizontal axis
  instead of dropping it.
- `addChart` and its scatter, bubble and combo forms throw for data whose series or
  categories were emptied after it was created. Pie, doughnut and combo charts crashed.
- Chart labels that look like Excel's `_xHHHH_` escapes read the same in Edit Data
  as on the slide.
- Lectern on an iPhone: New Deck and the other sidebar buttons open the screen they
  name instead of doing it out of sight, and button labels no longer break inside
  words. `Lectern/scripts/test-phone.sh` taps through the app in a simulator.
- Lectern opens decks from Finder, the Files app and Command-O, shows any slide at
  reading size, and says which pages of an attached PDF it uses.
- Lectern shows what each generated deck cost to write, uses GPT-6.3 Astra and
  GPT-6.2 Sol, and keeps the device awake until the deck is written.
- Lectern names decks after their title and numbers repeats. A save never replaces an
  existing deck, even when two finish together.
- Lectern remembers the audience, goal, length and speaker-notes choices between
  launches, and never the prompt.
- Searching from Recent finds every saved deck, not only the twelve newest, and
  ignores accents: "resume" finds "Résumé".
- Lectern could hang when many font lookups started at once. They now take turns.
- Signed Lectern builds for the Mac use the hardened runtime.
- Lectern writes alt text on generated charts and SmartArt, naming the chart type,
  series and values or the diagram's steps, as it already did for pictures.
- Lectern no longer offers Try Again, which pays for a new generation, when a deck
  you tried to inspect won't open.
- Preview independent X and Y error bars on scatter and bubble charts and
  preserve linear trendlines alongside them.
- Author, read and preview width-scaled bubbles without altering the data.
  Default area scaling also preserves relative sizes in very small units.
- Index clip numbers across audio and video insertions instead of rescanning
  the package. Preserve existing relationship streams for clips and images.
- `addTable` throws for nonpositive dimensions and grids whose empty cells
  alone exceed the package entry size limit, before changing the slide.
- Keep percent escapes and numbers inside part names intact during slide
  import, replacing only the trailing counter when allocating a copy.
- Reuse the package name index when duplicating slides. New slides, copies
  and imports skip slots reserved by orphan relationship streams.
- Keep imported media and workbook types intact when extension defaults conflict.
  Do not reuse identical media bytes under an incompatible content type.
- Preserve undeclared workbooks, existing content types and orphan relationship
  streams when adding charts and SmartArt to an existing presentation.
- Keep SmartArt paragraph and manual line breaks in flat and hierarchical
  label reads so exported words no longer run together.
- Throw before changing a deck for empty SmartArt input or a hierarchy
  beyond the existing 64-level tree reader limit.
- Reuse decoded category and series data during Lectern inspection and avoid
  reading ChartEx values twice for outline and CSV export.
- Write native binned `clusteredColumn` histograms and recognize them on
  readback. Preserve older `histogram` tokens and the raw samples in CSV.
- Give newly authored Office ChartEx charts their own style and color parts
  so PowerPoint can open the waterfall example without requesting repair.
- Bound Office ChartEx preview allocations before decoding sparse values and
  avoid a second full read just to check for series.
- Preview percentage spellings of bar gaps, overlaps, bubble scales and
  doughnut holes without changing the integer settings written for PowerPoint.
- Stop formatting chart data labels at the first overflow beyond the
  512-label preview limit without dropping later plots.
- Respect reversed numeric axes, category and date-axis slots in classic previews
  without changing source point order, styles or exported data.
- `Sections.membershipSnapshot()` captures section IDs, names and original slide
  indices with one shared lookup for Lectern inspection and Markdown export.
- Fit linear preview trends over the observed domain, including horizontal
  bars and unsorted scatter plots. Report unsupported trendline models.
- Honor one-sided and capless error bars in classic chart previews. Report
  unsupported calculations rather than inventing a fixed magnitude.
- Chart previews honor default-true DrawingML flags written without `val`,
  including data labels, hidden axes, error-bar caps and negative bubbles.
- `Slides.indexedSnapshot(from:limit:)` and `Presentation.forEachSlidePreview`
  preserve original slide positions, including failures. Lectern reuses slide
  order for inspection and export, and shares hyperlink lookup across previews.
- Open decks faster and with lower memory: `Presentation(contentsOf:)` maps
  files with `.mappedIfSafe`, `ZipReader` slices archive payloads without
  copying, `CRC32` uses Slicing-by-8 lookup tables, `Inflate` decodes through a
  prefix lookup table with a 64-bit bit buffer, `Inflate.verify` validates
  DEFLATE streams and CRCs at open through a fixed ~64 KiB sliding window
  without allocating uncompressed buffers for untouched `DEFLATE` or `STORED`
  parts, opt-in `Presentation(data:validation: .onAccess)` + `Part.decodedData()`
  skips codecs on untouched parts altogether, and plain XML parts take a direct
  byte-level parser (`XMLFastParser`) that declines anything the `XMLParser`
  bridge would treat differently. Differential and adversarial tests check the
  parsers and codecs against `XMLParser` and Python's `zlib`. See the
  [measurements](docs/PERFORMANCE.md).
- Write smaller archives faster: `Deflate` adds lazy matching, per-block dynamic
  Huffman codes with `BTYPE=00` stored-block fallback on incompressible blocks,
  a bounded 32 KiB match-chain ring buffer, 8-byte match scanning, and 32-bit
  bit-buffer flushes, staying a pure function of its input. **Saved bytes
  change** for every deck Rostrum compresses; decoded parts do not. Untouched
  parts, `.rels` streams, `[Content_Types].xml` and carried entries retain their
  opened archive payload slices directly (including RFC 1951 stored-block media
  framing) and copy them through on save without inflating or re-deflating;
  repeated saves of rebuilt streams also reuse cached compression.
- Preview every DrawingML preset with its own outline. The 81 presets without
  an analytic outline are evaluated from generated ECMA-376 definitions
  (`Tools/preset-geometry`), with literal adjustments, preset text rectangles
  and darken/lighten path shading. Custom-geometry text uses the geometry's
  resolved `a:rect`.
- Draw shape `a:glow`, `a:softEdge` and `a:innerShdw` as SVG filters, reported
  as approximations; effect lists containing an undrawn effect stay omissions.
- Size chart bars from `c:gapWidth` and `c:overlap` instead of a fixed inset,
  and honor an edge-mode inner `c:manualLayout` for the plot rectangle.
- Expand `SVGPresetGeometry` to 75+ ECMA-376 preset shape outlines with inset
  `textFrame` bounds, add `Shape.adjustments` / `adjustment(_:)` /
  `setAdjustment(_:value:)`, and render `curvedConnector2`/`3`/`4`/`5` cubic
  Bezier paths in SVG previews and `--strict` diagnostics.
- Add hierarchical SmartArt authoring (`SmartArt.Node`, `Slide.smartArtTrees`,
  `ShapeCollection.addSmartArt(nodes:frame:colors:includeDrawing:)`) and
  `addSmartArt(items:frame:colors:layout:includeDrawing:)`, fix `.pyramid`
  width/height constraints, and honor `dsp:grpSpPr` coordinate transforms and
  `dsp:cxnSp` connectors when rendering `dsp:drawing` caches.
- Add `PatternFillPreset` (all 54 ECMA-376 pattern fills), `PatternFill`,
  `Fill.pattern`, and `Fill.group` inheritance; add `GradientFill` focal center
  read/write (`focalCenterX`/`focalCenterY`, `GradientFill.radial(stops:focalX:focalY:)`)
  and SVG `fx`/`fy` rendering; and support `Picture` blip effects (`alphaModFix`,
  `grayscl`, `biLevel`, `lum`, `duotone`) with SVG `<filter>` rendering.
- Add `BodyTextDirection` (`TextFrame.textDirection` for `horz`/`vert`/`vert270`),
  multi-column text frames (`columnCount`, `columnSpacing`), `TextCaps`
  (`Run.caps` `.small`/`.all`), `StrikethroughStyle` (`Run.strikethroughStyle`
  `.single`/`.double`), picture bullets (`Paragraph.setPictureBullet(_:)`,
  `hasPictureBullet`), and `TextFrame.shapeAutoFit` / `fitShapeToText(fonts:)`.
- Add Office 2016+ `ChartEx` (`cx:chartSpace`) read-back, authoring, outline CSV
  extraction, and SVG rendering (`ExtendedChartKind`: `.waterfall`, `.funnel`,
  `.treemap`, `.sunburst`, `.boxWhisker`, `.histogram`; `Slide.extendedCharts`,
  `Presentation.extendedCharts`, `ShapeCollection.addExtendedChart`); and render
  classic 3D charts (`c:bar3DChart`, `c:line3DChart`, `c:pie3DChart`,
  `c:area3DChart`), `c:ofPieChart`, `c:stockChart`, `c:surfaceChart`, `c:dateAx`,
  `c:trendline`, `c:errBars`, and custom `c:dLbl/c:tx` data labels in SVG.
- Add dual-payload vector SVG pictures (`ShapeCollection.addSVGPicture`,
  `Picture.svgImagePart`, `Picture.svgData` via `asvg:svgBlip`), broaden safe
  self-contained SVG validation (`<defs>`, `<style>`, `url(#id)`, embedded
  raster `data:image/*`), sniff `.bmp`, `.tiff`, and `.webp` dimensions in
  `ImageSniffer`, and support shape/run hyperlinks, slide jumps
  (`setSlideLink(to:)`), and presentation actions (`SlideAction`,
  `setActionLink(_:)`) with SVG `<a href>` wrapping.
- Apply `rotWithShape="0"` counter-rotation to image pattern fills on rotated
  shapes in SVG previews and emit per-cluster `<tspan dx dy>` GPOS mark
  attachment offsets in `SVGRichText`.
- Add write-side authoring for connectors (`ShapeCollection.addConnector`,
  `ConnectorGeometry`, `Connector.startPoint`/`endPoint`, and `Line` /
  `ReadLine` `headEnd`/`tailEnd` arrowheads), group shapes
  (`ShapeCollection.addGroup` and container-aware `GroupShape.contents`), and
  custom geometry freeform paths (`ShapeCollection.addFreeform`, `FreeformPath`,
  and `Shape.isCustomGeometry`).
- Add typed slide transitions (`SlideTransition`, `Slide.transition`) covering
  all 21 OOXML transition effect elements, speeds, and click/timed advance while
  preserving `p:sndAc`, `p:extLst`, and `p:timing`, with dedicated round-trip
  and duplication tests.
- Extend `ChartWorkbookReader` to parse parenthesized Excel range formulas
  (e.g. `(Sheet1!$A$2:$A$5)`), wire `--include-poster` into `pptx-tool extract`,
  and report orphan part counts in `pptx-tool inspect`.
- Complete DrawingML color resolution across all 6 ECMA-376 color models
  (`a:srgbClr`, `a:scrgbClr`, `a:hslClr`, `a:sysClr` with `lastClr` and
  `ST_SystemColorVal` fallbacks, `a:schemeClr`, and all ~190 `ST_PresetColorVal`
  `a:prstClr` presets including `dk*`/`lt*`/`med*` aliases and `transparent`)
  and all 26 color transforms across shapes, text, gradients, backgrounds, and
  table styles, reconciled with `--strict` SVG diagnostics.
- Extract standalone `sfnt` font binaries per `fontIndex` from TrueType
  Collections (`.ttc`) when embedding `@font-face` sources in SVG previews,
  preserving `FontLibrary.data(for:)` and honoring `OS/2` `fsType` embedding
  restrictions.
- Render `line`, `straightConnector1`, and `arc` presets on `p:sp` without
  rectangle fallback; support all 10 `a:prstDash` presets plus `a:custDash`,
  open-path arrowheads (`triangle`, `stealth`, `arrow`, `diamond`, `oval`), and
  `cmpd="dbl"` double lines on `line`/`straightConnector1`/`rect` in SVG
  previews and `--strict` diagnostics.

## [1.2.0] — 2026-11-10

- Add radar (`c:radarChart`), filled radar, and combo chart (including secondary
  value axis) SVG previews; add `Presentation.orphanPartURIs` and
  `pruneOrphanParts()`; support `m4v`/`ogg`/`flac`/`aiff` media formats and
  `includeVideoPosters` in `Presentation.outline` and `DeckExport.write`; and
  replace posters cleanly via `Picture.setMediaPoster` without orphaning prior
  poster images.
- Render scatter (`c:scatterChart`), bubble (`c:bubbleChart`), and multi-segment
  bent connectors (`bentConnector2`/`4`/`5`) in SVG previews; expand custom
  geometry (`a:arcTo`) and preset geometry coverage; harden ZIP64 archives and
  slide removal relationship cleanup; and cache encoded DEFLATE entries on
  clean parts with faster CRC-32 slicing-by-8.
- `StructuredLayout.compose` and `validate` take a `cycleReturnLabel` (default
  "Repeat cycle"; `nil` or empty omits it) for the caption under a cycle
  diagram's return path. Preflight measures the caption across the region and
  throws `LayoutError.cannotFit` when it would wrap past its one-line band,
  instead of letting a long translation overflow. Default output is unchanged,
  and omitting the caption keeps its band reserved so cell frames do not move.
- Lay out `dist` and `thaiDist` paragraph alignment by widening word spaces on
  every line, including the last, instead of falling back to left alignment.
  Previews report it as an approximation because PowerPoint also spreads
  inter-character spacing, which is not modeled. The Library Lab paragraph demo
  saves, reopens and checks both modes.
- `AuthoredLayoutEngine.finish` returns the `AuthoredFitReport` from its fitting
  pass, and report shape IDs are optional (nil for shapes without an id) rather
  than a `-1` sentinel. Lectern's authored renderer, pagination probes and
  Generated layouts Lab warn once per vertical or multi-column shape left
  unfitted instead of accepting it silently; the Fonts and fitting Lab recipe
  demonstrates a skipped `vert270` label.

- Native Mac review completes five diagnostic preview pairs while retaining exact
  pixel rejection: repeated inline JPEG-pattern captures can also differ. Shared
  fonts remain disabled. Add explicit rejected-evidence collection, a signed
  Release build option, and scalar-position support in the Office typography
  checker without changing references or tolerances. PowerPoint review and
  outstanding production measurements are recorded in the
  [native evidence report](docs/NATIVE-PERFORMANCE-FIDELITY-20261022.md).

- Native preview comparison builds once and reuses the isolated Release host across
  fresh paired processes, with one final regression run. It checks ordered
  diagnostics and build resources and reports paired stage CPU/elapsed and memory
  differences. Shared-font loading remains experimental and disabled by default.

- Measure chart preview text using registered fonts; reserve title/axis/legend
  space, wrap long categories, and diagnose labels that cannot fit. Render line
  and pie/doughnut labels, retain more category/legend entries when space allows,
  and correct fractional axes for percent-stacked bars. Chart XML and workbooks
  remain untouched. See [behavior and measurement](docs/MEASURED-CHART-LAYOUT-20261018.md).

- Correct chart preview percentage scaling and quoted units; honor chart text
  styles, render bar labels and line markers, and draw three-segment elbow
  connectors. Add explicit registered fallback faces for missing standalone
  symbols. Lectern discovers chart fonts and groups repeated preview findings,
  separating unverified native text cases from concrete limitations. Saved
  content remains unchanged. See [support and checks](docs/CHART-PREVIEW-FIDELITY.md).
- Lectern previews fall back to Zapf Dingbats for Dingbats-block symbols such
  as ✓, which Apple Symbols and Arial lack.
- Lectern's findings describe each substituted preview symbol in one sentence.

- Add measured editable `PanelLayout` cards, three-column panels and numbered
  steps. Lectern exposes all three through generation, template composition,
  recovery and the offline Generated layouts Lab. Optional `IRTable` additional
  headers, merges and cell directions reach production pagination, preserving
  connected groups and repeated headers. Existing JSON inputs keep their defaults.
  Run `Lectern/scripts/test-layouts.sh` after pulling for focused checks and a
  review pack. See [usage and support boundaries](docs/GENERATED-LAYOUTS.md).

- Table measurement reuses exact effective-style bytes and immutable cell-key
  hashes within each operation, retaining fresh font/content checks and bounded
  caches. See the [profile, preservation and Release comparison](docs/TABLE-MEASUREMENT-20261017.md).

- Measure native 90°/270° table-cell text at full font size, including merged
  anchors, without squeezing labels into split words. `TemplateTableContent.textDirections` preserves sparse source-cell
  directions through measured columns, composition, repeated headers and body
  pagination. Final shared-row rectangles are rechecked before reporting fit.
  Lectern's Templates Lab adds saved/reopened rotated tables and Inspect/export
  coverage. See [support and validation](docs/TABLE-ROTATED-TEXT-20261017.md).

- Shared rich-text layout reuses each source run's resolved font metrics when
  measuring wrapped fragments, preserving current font/content checks and exact
  output. No additional cache or font policy is introduced; see the
  [preservation and Release comparison](docs/TEXT-LAYOUT-20261017.md).
- Table continuation composition resolves its shared template style once per
  operation for native tables and captions. Fresh font/content checks and saved
  output remain unchanged; the [Release comparison](docs/TABLE-COMPOSITION-20261017.md)
  records CPU, elapsed time, memory and adverse controls.
- `TemplateTableContent.headerRowCount` repeats a complete header prefix on every
  continuation, including vertical/rectangular header merges. Width search reserves
  all header rows; merges across the header/body boundary and oversized headers
  refuse before mutation. The default remains one row with unchanged native styling.
  Lectern's Templates Lab exercises saved headers, body groups and Inspect/export
  at both slide ratios. See [usage and evidence](docs/TABLE-REPEATED-HEADERS-20261016.md).
- Record the user's PowerPoint acceptance of the delivered Calibri review pack
  against exact deck/font hashes. New cases and PDF/image export remain separate;
  see the [review record](docs/POWERPOINT-REVIEW-20261016.md).

- Shared-font preview preparation skips marker-free bytes in bounded word loads
  and reuses exact-byte key hashes. Paired Linux Release probes preserve prepared
  documents and font resources while reducing preparation CPU; normal app loading
  remains inline until the native bitmap/timing comparison passes. See the
  [measurement record](docs/PREVIEW-PREPARATION-20261016.md).
- The caller-font fidelity pack now includes connected vertical/rectangular
  merged tables, saved geometry, independent native-grid readback and Lectern
  Inspect/export checks in every aspect/font-storage profile. This extends the
  review corpus; the delivered Calibri pack has the user-reported acceptance above.

- Compose vertical and rectangular template-table merges and paginate connected
  body-row groups without splitting cells. Width search scores the same groups;
  oversized groups, merges across the header/body boundary and covered source text are refused
  before adding slides. Lectern's Templates Lab exercises saved continuations
  and production Inspect/export on both canvas ratios. Generated IR still does
  not express merged cells; native PowerPoint acceptance remains separate.
- Provider retry tests use a controlled clock and wait schedule, avoiding
  wall-clock deadline failures during CPU-heavy Lab runs. Production deadlines
  are unchanged; tests verify remaining request time and expired-wait refusal.
- `TableLayoutEngine.plan` measures existing vertical and rectangular table
  merges at full text size. Anchors expose `rowSpan`; covered cells retain their
  XML without contributing height or diagnostics. Extra required height is
  distributed deterministically across the spanned rows. The Templates Library
  Lab checks saved geometry, content and previews on both canvas ratios.
  Native PowerPoint acceptance remains separate from portable checks. See [vertical merges](docs/TABLE-VERTICAL-SPANS-20261016.md).

## [1.1.0] — 2026-10-16

- Lectern has an opt-in, bounded in-memory font transport experiment for Mac
  previews, plus `compare-preview-loading.py` for alternating Release timings
  and exact bitmap/SVG comparisons. Normal app loading remains inline pending
  native evidence; Linux preparation alone costs additional CPU. CI now also
  compiles the isolated native tests without executing them.

- `Lectern/scripts/test-preview.sh` runs a saved deck through the isolated Mac
  Release preview profiler and native thumbnail regressions, then bundles SVG
  hashes, timing/provenance records and test logs for comparison after pulling
  updates. Full SVGs remain local to avoid uploading repeated image/font data.

- `PreparedFont` snapshots bind exact font bytes and collection index to parsed
  metrics. Reuse them across explicit `FontLibrary.register` calls without
  reparsing; raw-byte registration keeps its existing behavior. Lectern uses
  these snapshots within installed-font validation/registration and starts a
  fresh file-reading session for every operation. Family/style selection,
  embedded-face priority and licensing restrictions remain unchanged. The Fonts
  and Fitting Library Lab demonstrates reuse and saved/reopened behavior.

- `Chart.rebuildMissingCachesFromWorkbook()` explicitly materializes absent
  classic chart caches from supported embedded XLSX references. All missing
  references in one chart validate before mutation; existing caches, workbook
  bytes and unrelated parts remain intact. Ordinary reads/saves stay unchanged.
  The offline Missing chart caches Lab retains category/scatter before/after
  decks and exercises production inspection/export. Native PowerPoint review
  remains pending. See [scope and preservation](docs/CHART-CACHE-REPAIR.md).

- An offline [native text/table fidelity pack](Tools/native-fidelity/README.md)
  accepts exact caller-supplied font faces and generates external/embedded-font
  profiles at 4:3 and 16:9. It retains saved decks, geometry, SVGs, diagnostics,
  input hashes and CPU/elapsed/peak-memory measurements. Portable checks run in
  CI; PowerPoint slide-view/export and Lectern Inspect acceptance stay separate.

- The fidelity collector can run each saved deck through Lectern's production
  inspection and export paths, retaining SVGs, ordered diagnostics, extracted
  content and export artifacts. It verifies unchanged inputs and repeatable
  outputs, and records CPU/elapsed/peak memory plus first-SVG completion timing.
  WebKit thumbnail timing and native visual acceptance remain separate.

- Lectern reuses identical authored pagination decisions within one render,
  including rejection reasons, while measuring fullness separately when needed.
  The bounded cache resets before new font/content checks. Fixed-input decks,
  SVGs and diagnostics remain byte-identical; long-source CPU improves about
  10% in the Linux fixture. See the [performance record](docs/CONTINUATION-PERFORMANCE-20261014.md).

- Lectern's authored comparisons use full-width continuations when only one
  column still has content. Sparse final text pages can move complete fragments
  from the preceding page after both layouts are measured. Citations try an
  unused band above the footer before spilling to source-note slides. Content,
  notes, sections and recovery annotations retain their existing safeguards.
  See the [reflow checks and performance costs](docs/CONTINUATION-REFLOW-20261014.md).

- Lectern's generation and recovery previews now reopen the saved deck and use
  Inspect's font discovery and measured preview fallback. SVGs and diagnostics
  agree across these paths without changing the deck's fonts or saved layout.

- Lectern generation and recovery now use measured column sizing and native
  table pagination. Full rows, repeated headers, notes and section membership
  survive saved-file read-back; long captions flow to source-note pages.
  Embedded template fonts register before installed-font lookup. Run
  `CompositionRegression --tables` for an offline production-path fixture.

- Font embedding validates all supplied faces before changing the package.
  Repeated identical family/style requests reuse the original parts and leave
  saved bytes unchanged; missing styles are added in order. Conflicting faces,
  ambiguous declarations, broken references and unrepresentable EOT sizes fail
  without partial writes. Font choice and metric registration remain explicit.
  See the [embedding validation and performance record](docs/FONT-EMBEDDING-20261013.md).

- Slide imports preserve presentation-owned embedded font families and styles.
  Identical faces are reused, missing styles are merged, and conflicting bytes
  or metadata refuse the import without modifying the destination. Unknown font
  payloads and extension dependencies remain intact; registration for measurement
  stays explicit. See [font import behavior](docs/IMPORTING-AND-PREVIEWING.md#embedded-fonts-during-slide-import).

- Template paragraphs now save embedded line endings as native DrawingML soft
  breaks, preventing PowerPoint from adding paragraph spacing and clipping the
  final line. Plain-text reads retain breaks and cached fields. New masters
  declare their title/body typography; legacy masters without a title style
  resolve the observed native 44 pt title fallback without changing their XML.
  The Templates Lab uses explicit 32 pt table headings on both slide ratios.
  See the [PowerPoint review record](docs/POWERPOINT-LAYOUT-20261013.md).

- General measured pagination searches around each page boundary instead of
  repeatedly copying and measuring the complete remaining input. Maximal pages,
  exact source text and ordering are preserved for deterministic monotonic fit
  predicates. Cancellation during a successful measurement now throws before
  returning pages. See the [pagination record](docs/PAGINATION-PREFIX-20261013.md).

- Measured table width searches reuse complete line-fragment advances within a
  bounded operation-local cache. Font size, face, shaping features and native
  rounding policy remain part of the identity; new operations recheck live
  content and fonts. Existing geometry, diagnostics, saved decks and SVGs are
  preserved. See the [table-shaping performance record](docs/TABLE-SHAPING-20261013.md) for CPU/time/memory scope.

- Horizontal merged cells now participate in native table measurement, measured
  column sizing and template pagination. `TemplateTableContent.merges` preserves
  grouped headers and body spans without discarding covered input text. Width
  trials reuse bounded preparations with combined-width dependencies; vertical
  spans remain unsupported by layout. The Templates Lab includes saved/reopened
  examples on both slide ratios; native PowerPoint acceptance remains separate.

- `TableLayoutEngine` plans native table row heights using resolved cell fonts,
  styles, padding and shared rich-text geometry. Template composition measures
  the cells it writes, reserves caption space and rechecks before adding a slide.
  Read-only plans report unsupported cells and overflow; repeated measurements
  are reused within a bounded operation-local cache. The Templates Library Lab
  includes a saved/reopened example. Vertical spans, vertical/rotated text,
  dynamic fields and native table autofit remain outside the supported layout scope.

- Template and authored autofit reuse paragraph styles, font selection and
  Unicode preparation within each body's shrink trials. Reuse is bounded and
  discarded after fitting; size-dependent shaping and geometry remain unchanged.

- Template planning, autofit and box growth now use the same rich-text geometry
  as rendering, including inherited faces, tabs, bullets, margins and spacing.
  Composition rechecks content before adding a slide; incompatible columns or
  stale fits fail without leaving a partial slide. Master/layout/theme parts
  remain unchanged. The Templates Library Lab saves a complete POTX-to-PPTX
  example. Paired benchmarks show faster layout selection and a higher cost for
  shrinking; native PowerPoint acceptance remains separate.

- Authored text fitting now checks complete shared rich-text geometry, including
  mixed-size runs, fields, explicit breaks, inherited styles and horizontal
  overflow. Accepted fits preserve run formatting and save normal autofit;
  failed bodies remain unchanged. Bounded operation-local reuse avoids repeated
  fitting of identical bodies. The Fonts and Fitting Library Lab includes a
  saved/reopened mixed-size example. Native autofit equivalence remains unverified.

- Render diagnostics distinguish painted ordinary shape shadows from omitted
  effects while retaining strict-mode refusal. Nested group children retain
  their own shape IDs, XML paths and part ownership, so sibling warnings do
  not merge or hide omitted effects. Supported connector strokes and suppressed
  inherited placeholders no longer produce false group warnings; malformed
  nested groups and connectors retain structured omissions.
- Portable CI and local verification require pinned oracle tools and compare
  all 36 saved PowerPoint image references. The font-aware comparison adapter
  accepts the renderer's explicit ligature controls without allowing arbitrary CSS.
- Diagnostic traversal queues children in one pass while preserving ordered
  issues and source paths. Release benchmarks now report process CPU time
  alongside elapsed time, including backward-compatible paired comparisons.
  The pull-request gate also builds the iOS simulator app.

## [1.0.0] — 2026-10-04

The first major release adds the `RostrumLayout` product for template-aware
composition, shared text measurement, fitting and pagination alongside the
PowerPoint document library. Lectern exercises both products through 34 offline
demonstrations with saved decks, inspection and export. See the
[layout guide](docs/LAYOUT-ENGINE.md), [conformance matrix](docs/CONFORMANCE.md)
and [performance ledger](docs/PERFORMANCE.md) for the supported profiles and
measured results.

- Lectern's macOS Library Lab reveals saved PowerPoint files directly in Finder,
  lists every saved demo with file/slide totals, and keeps batches running while
  inspecting results. Failed saves can be retried without rerunning the demo.
- New table cells center text vertically, including inserted rows and columns;
  imported cells retain their authored alignment.

The native glyph-placement update separates authored, measured and painted Latin
text sizes, retains explicit scalar origins without glyph stretching, and uses
live table-cell context for fitting. Repeated-style lookup and shaped-line reuse
reduce layout overhead. See the [layout engine guide](docs/LAYOUT-ENGINE.md) for
the calibrated profile, fallback boundaries, composition engines and acceptance
scope. The saved-file kerning regression now embeds its licensed test font so
Linux and Apple runs exercise the same measured profile.

- Authored image slides share a left-aligned full-width header, with pictures placed below its measured bounds. Title and closing slides use typography and theme fills instead of generated background photos. Non-list text and stat tiles explicitly suppress inherited bullets and hanging indents. PowerPoint exports of the reported 33-slide deck verified the corrected composition; original text and slide identities are retained.


The later native checkpoints add list-marker sizing/continuation corrections,
center/right alignment evidence, equivalent-metric mixed-face exact spacing,
native absent-table-style behavior, partial custom-style defaults, bounded
color/width border transitions and selected image-fill ownership/export. Lectern
has 34 offline recipes covering the saved-file, inspector and export paths.
Separate performance experiments cover ordered atom assembly, indexed cell
lookup, live text-style resolution, SVG inheritance and marker workflows;
measured fidelity costs remain explicit in the performance ledger.

### Added

- Imported-presentation previews now render bounded DrawingML custom lines and
  quadratic/cubic curves, guide coordinates and independent stroke scaling;
  basic self-contained SVG artwork, including Office SVG-only relationships;
  and saved SmartArt drawing caches with their text bounds. Unsupported content
  remains preserved and diagnosed. See the
  [import guide](docs/IMPORTING-AND-PREVIEWING.md) and
  [native/consumer acceptance record](docs/IMPORTED-FIDELITY-20261003.md).
- `FontLibrary.previewFallbackFamily` optionally selects a registered family for
  consistent measurement and drawing when a requested preview font is missing.
  It defaults to `nil`, leaves exact lookup and source font names unchanged,
  and retains missing-font reports and strict-rendering refusal. Lectern
  inspection supplies an explicit Arial fallback.
- Offline **Imported artwork and text** Library Lab demonstration with saved-file,
  reopen, preservation and preview checks.
- Bounded reuse of encoded font resources and a verified single-scalar ASCII
  shaping fast path. Five interleaved Release runs of a private 22-slide workload
  measured a warm full-deck median of 57.30 → 47.85 ms (16.5% lower) at the
  optimization checkpoint. File I/O, font registration and viewer rasterization
  are excluded; this is not a final-device or general performance claim.

- Template-aware editable metrics, timelines, processes, cycles, pyramids,
  quadrants and bands, with measured text and native shapes.
- Candidate layout scoring, bounded measurement caching and slide-size-aware
  object typography. Imported masters, layouts and themes remain intact.
- Lectern saves protected rendering snapshots for seven days. Recover an export
  or preview and save a different layout for one slide without another model call.
  Revised copies preserve the original deck, other slides, notes and comments.
- An offline mixed-content regression runner and PowerPoint export comparison
  tool in `Lectern/Tools/CompositionRegression`.

- Existing notes pages can be rendered with `renderNotesSVG` and
  `renderNotesSVGReportingProblems`, or `pptx-tool render --notes`. The bounded
  preview resolves notes geometry, master/theme and placeholder ancestry on
  detached copies, with strict refusal for known gaps. Lectern loads these
  previews on demand and retains their fidelity diagnostics.
- Bounded GPOS mark-to-base and mark-to-mark attachment, including extension
  lookups and GDEF filtering, verified against independent HarfBuzz glyph
  positions. Ligature, cursive, composition and other unsupported cases remain
  diagnosed; full complex-script layout is still incomplete.
- Measured ASCII fallback text-layout fast path: about 3% lower median render
  time on the paired large-table workloads, with byte-identical output across
  574 slide renders. No general speedup or memory-reduction claim.
- Bounded notes-master geometry reconciliation during slide import. Complete
  body/slide-image placeholder positions and sizes survive compatible master
  changes; ambiguous or broader appearance conflicts still refuse atomically.
- Pinned native notes import/save/reopen PDFs and an independent geometry/pixel
  checker, plus Lectern inspection/export coverage for shadows and kerning.
- Typed `LineCompound` / `LineDash` settings and raw compound-style inspection;
  table edits preserve unspecified settings and opaque line XML.
- Pinned native Office image/crop, typography-baseline and double-border corpora,
  retaining both passing scoped evidence and failing whole-image comparisons.

- All 74 native table-style definitions through `BuiltInTableStyle` and
  `Table.applyBuiltInStyle`, with fallback resolution for GUID-only decks and
  a pinned PowerPoint corpus covering 1,480 sampled cell fills.
- Bounded GDEF classification and OpenType lookup filtering, checked against
  35 pinned HarfBuzz cases and additional independent comparison cases.
- Staged Arabic joining/contextual substitution with owned Unicode data and
  HarfBuzz oracles; full RTL paragraph geometry and unsupported mark attachment remain
  diagnosed. Calibri single-component substitutions and wrapped legacy kerning
  tables are supported with bounded validation and local-font comparisons.
- Printable default notes-page slide-image/body geometry and inheritance from
  foreign notes-master placeholder IDs, with pinned Office PDF/PNG examples.
- Namespace-aware section editing preserves prefix aliases, markup-compatibility
  policy and inherited XML context through moves and imports.

- Table merge inspection/unmerge, row and column insertion/removal/reordering,
  frame synchronization, individual edge/diagonal borders, package-aware image
  fills, and embedded/custom table-style resolution. Overlapping merges and
  edits that split a merged region fail before changing the document.
- Shared rich-text layout for fitting and SVG: mixed runs, explicit breaks,
  fields, tabs, spacing, insets, bullets and computed autofit. Distinct font
  faces and a bounded Swift shaping implementation have pinned HarfBuzz
  kerning/ligature/cluster oracles.
- `OPCArchive` provides bounded read-only package inspection with explicit
  strict or on-access CRC validation; materialization produces an independent
  complete editable presentation. Existing initializers remain eager.
- Release benchmark executable/driver, independent table fixture, pinned
  PowerPoint reference, and fail-closed semantic/visual conformance tools.
- Modern comment text editing, reopen/delete, author/timestamp/anchor access,
  slide/shape/text anchors, and legacy comment read/create/edit/delete with
  collision-safe author/index remapping. Reply-only invalid operations refuse.
- Structured render fidelity issues with part/shape/XML locations, optional
  strict rendering, permitted font embedding in SVG, and CLI render diagnostics.
- Picture crop read/edit, isolated image replacement, source and destination
  crop rectangles, stretch/tile mappings, picture rotation/reflection and
  geometry clipping. Unsupported alternate image representations refuse edits
  atomically; unknown extensions remain intact.
- Custom table-style import preserves dependent relationship graphs, namespace
  context and opaque XML, remapping conflicting GUIDs deterministically.

### Fixed

- Imported text inherits body properties, placeholder list styles and all-caps
  before measurement. Empty paragraphs keep spacing without drawing or advancing
  list markers. Hidden shapes and groups no longer appear in previews.
- Exact line spacing no longer adds a trailing interline gap to an anchored text
  block. Four native-reference title positions moved from 9–13 pixels too high
  to within 0–1 pixel at 960×540 in the scoped acceptance deck.
- Bullet font/size alternatives inherit as groups. Automatic numbers use the
  paragraph text face, as verified in PowerPoint; character bullets retain their
  own face. Aligned markers follow their text without inheriting its underline
  or baseline shift.
- Unmeasured mixed-style runs follow viewer glyph advances, avoiding overlap
  from estimated absolute positions. Measured fallback previews resolve the
  reported iOS title/image collisions without claiming identical typography.
- Publication cleanup removes private machine paths and contact details from
  tracked records and replaces private author metadata in three test decks.
  Slide, media and relationship members are unchanged; fixture hashes and
  provenance distinguish sanitized inputs from earlier native acceptance.

- Template charts and tables inherit the content typeface; table columns and
  rows account for wrapped content without stretching short rows to fill a slide.
- Layout selection avoids inverted headline/subtitle hierarchy. Comparison
  headings remain larger than their inherited body text.
- Authored comparison cards leave more room for dense content, and text fitting
  reaches its exact readable-size floor without floating-point early rejection.

- DrawingML kerning thresholds now apply consistently to shaping, wrapping,
  fitting and SVG output without disabling ligatures.
- Single table-background outer shadows render as a diagnosed approximation;
  both 36-case LTR/RTL Office style-image suites now pass their unchanged gates.
- Solid flat centered double table borders, diagonal offsets and qualified joins;
  native style-boundary precedence now applies before direct logical-donor edges.
  Unverified compound/junction combinations remain diagnosed.
- DrawingML baseline proportions and accumulated rounding, shared by fit/render;
  native Arial/Calibri PDF baselines improve within the documented corpus.
- Active inherited theme effects now report omissions, and unsupported
  format-scheme theme overrides report unresolved inheritance.
- Operation-local text/style/geometry/media caches and a sectionless construction
  fast path reduce measured latency; whole-process memory remains unchanged.
- Lectern ignores stale/cancelled inspection callbacks and exposes preview
  diagnostics; isolated app dependencies allow all AppTests to run headlessly.

- DrawingML tint/shade use linear light, saturation clips after RGB conversion,
  and two-stop/mirrored gradients follow PowerPoint's interpolation. Public
  design color mixing retains its existing encoded-channel behavior.
- Clearing a table style now selects the correct No Style, No Grid GUID and
  removes an inline style choice. Theme image fills use theme-owned relations.
- Renderer diagnostics construct paths only when needed; render-local image
  resource and bounded table-style caches reduce repeated work.
- Shared table borders follow logical cell ownership, merged continuations and
  RTL sides. Invisible edges and dash gaps no longer reveal a losing neighbor,
  and adjacent fills no longer cover half an edge. A 42-case Office corpus
  checks ownership while reporting remaining antialias differences.

- Rejected table fills preserve the original XML and dirty state.
- Background resolution shares color transforms, color-map overrides and
  indexed theme paints with SVG, including per-slide master themes.
- Duplicated notes/comment threads are independent. Imports remap author
  identities and slide anchors, preserve source notes-master appearance,
  and refuse incompatible notes masters atomically.
- Section membership follows slide addition, deletion, move, duplicate and
  import; explicit section removal and reordering preserve metadata.
- Table bulk operations and slide iteration use operation-local snapshots.
  Media lookup uses a collision-checked content index. Saves stream atomically
  and cache unchanged part compression within a bounded compressed-byte budget.
- Atomic saves cannot overwrite directories, retain existing file permissions,
  and avoid the older Linux Foundation replacement fallback. Replaced parts
  immediately release cached payload ownership.
- OpenType layout parsing has byte-derived expansion budgets, preventing small
  aliased-offset tables from allocating unbounded ligature/coverage structures.

### Fidelity status

See [the operation-level conformance matrix](docs/CONFORMANCE.md). Full complex-script shaping, advanced text layout, table patterns/effects/
unsupported compound-border variants and whole-slide Office visual equivalence remain acceptance gaps. New inspection APIs or
passing round-trip tests do not certify those capabilities.

## [0.4.0] — 2026-08-17

The **"Measure & trust"** program (see `ROADMAP.md`): the library's two
biggest asserted qualities become measured ones. Text layout stops guessing —
real font metrics, a computed `normAutofit`, and text that provably fits its
box — and the lossless round-trip stops being unproven against foreign files,
gated by a real-deck corpus and the python-pptx oracle. Alongside it, a pass
of untrusted-input hardening: a malformed or hostile `.pptx` now throws,
clamps, or is recorded, instead of aborting the host process.

### Added

- **`renderSVGReportingProblems(slideAt:pixelWidth:)`** — the same render as
  `renderSVG`, with the inheritance diagnostics kept instead of dropped. The
  returned `SlideRenderProblems` names a broken slide → layout → master link
  (`layoutUnresolved` / `masterUnresolved`, `isEmpty` when the chain is
  sound), so a caller can tell a damaged deck apart from one rendered wrong.
  A slide with a broken chain still renders; it just comes back without what
  it would have inherited.
- **`Shape.markAsPlaceholder(type:idx:)`** — writes the `p:ph` binding onto a
  shape the caller positioned itself, so a drawn title is a *title* to
  PowerPoint: present in the outline view, the slide navigator, "reuse
  slides" and a screen reader. Costs no pixels, since an explicit `a:xfrm`
  still wins.
- **Deck extraction** — `Presentation.outline()` projects an opened deck onto
  a `Sendable` value model: per slide, the title, subtitle, body paragraphs
  with their outline level, table cells, SmartArt labels, speaker notes, an
  inventory of the images/movies/sounds it carries, and every chart flattened
  to the grid a spreadsheet would show. Groups are traversed, so text and
  pictures inside a grouped shape are no longer invisible. A slide that cannot
  be read becomes a line in `warnings` instead of failing the whole deck.
- **`DeckExport.write(_:to:)`** — unpacks a deck into a folder: one Markdown
  file of every slide's words, plus a folder per slide (only when it has
  something to put in one) holding that slide's media and one CSV per chart.
  Deterministic — neither the clock nor the destination path reaches the
  output — and additive: it overwrites only the files it wrote and never
  deletes anything. A one-way projection; it only ever reads the deck.
- `Paragraph.plainText` — the paragraph's text as it reads on the slide.
  `runs` returns only `a:r`, so a manual line break (`a:br`) welded two runs
  into one word and a field (`a:fld` — slide number, date) vanished; this
  walks the children in document order.
- `pptx-tool extract <file.pptx> <directory>` — the extraction from the
  command line, exiting non-zero when a deck only partly came out.
- Lectern opens on a **fork — Create or Inspect** — rather than straight into
  the compose form, which had asserted that writing a deck was the only thing
  the app did and left opening one with no door at all.
  - **Inspect** (⌘I, or the button) picks a `.pptx`, opens and lints and reads
    and draws it entirely off the main actor, and shows what it turned out to
    be: counts, geometry, sections, findings, a contact sheet of every slide,
    and every word in it. **Export Everything…** writes the full teardown into
    a chosen folder.
  - Nothing slow is silent: opening, validating, extracting and rendering each
    announce themselves, slide rendering drives a determinate `n of N` bar, and
    the export raises a progress overlay while it copies media. Both are
    cancellable.
  - `DeckInspector` and `SlideDigest` in LecternCore hold the whole inspection,
    so it is tested headlessly on Linux; they expose `String`/`Int` rather than
    Rostrum's `DeckOutline` because the app target links LecternCore and
    nothing below it.
  - Because the pickers are SwiftUI's rather than AppKit panels, Inspect and
    Export work on **iOS/iPadOS** too.
- **FontMetrics engine** — pure-Swift TrueType/OpenType metrics parsing
  (`head`/`hhea`/`maxp`/`hmtx`/`cmap` formats 4 + 12, `OS/2` typographic
  metrics, `.ttc` collections) with no platform text stack. `FontMetrics`
  measures string widths and line heights; `TextMeasurer` wraps text and
  computes block heights.
- **Computed autofit** — `textFrame.fitText(in:using:)` and
  `shape.fitText(using:)` measure the frame's text with real font metrics
  and write `a:normAutofit` `fontScale`/`lnSpcReduction`, stepping the
  ladder PowerPoint uses. Text that fits is now a guarantee, not a
  character-count guess.
- Real-deck corpus gate: foreign-authored `.pptx` fixtures dropped into
  `Tests/RostrumTests/Fixtures/RealDecks/` automatically enroll in
  byte-identity (every zip entry, no exemptions), determinism, and no-trap
  tests (`RealDeckCorpusTests`). Now populated with decks from PowerPoint,
  Keynote and Google Slides, so the lossless-round-trip rule is tested
  against XML Rostrum did not write. Byte identity is of each entry's
  *decompressed* payload; entry encoding (compression method, data
  descriptors, order) is a known gap tracked in ROADMAP.
  `ROSTRUM_REAL_DECKS` points the gate at decks that can't be published.
- `Presentation.documentKind` (`.presentation` / `.template` / `.slideShow`)
  — reads and sets what PowerPoint uses to tell a `.pptx` from a `.potx` from
  a `.ppsx`, which is the main part's content type rather than the file
  extension.

### Changed

- **`slides.add(layout:)` is now `slides.add(clonedFrom:)`.** The old label
  did not say what it did, which left it a near-homophone of the adder that
  binds a slide to a layout *without* copying its placeholder shapes. The new
  name states plainly that it clones them. The old spelling still compiles,
  deprecated with `renamed:`, so existing code keeps building and Xcode
  offers the fix-it.
- **Slides built by the one-call builders carry real title placeholders.**
  Every deck the builders wrote was headless: they draw the title on their
  own grid as a plain text box, and a deck of plain text boxes has no titles
  at all as far as PowerPoint is concerned — nothing in the outline view, the
  slide navigator, "reuse slides" or a screen reader. Builders now bind the
  slide to a layout that declares a title and mark the drawn title with
  `p:ph`. Identical pixels; the semantics come back.
- **`ShapeCollection.count` and its subscript stopped walking the whole
  tree.** Both routed through `all`, which builds one facade per shape, so
  reading `count` — or indexing in a loop — cost a full `p:spTree` walk every
  time and made ordinary iteration quadratic. They now count and index the
  children directly, building no facade at all for `count` and exactly one
  per subscript. No cache, so there is nothing that can go stale.
- **Opening a `.potx` or `.ppsx` no longer converts it.** A template opens as
  a template and saves as one, byte-identically; previously it was retyped to
  a presentation on open, so a template could not survive a round trip. To
  build an ordinary deck from a template, set
  `deck.documentKind = .presentation`. Found by the real-deck corpus gate.
- The python-pptx oracle runs in CI on Linux on every push, and on macOS in
  the pull-request gate (`PythonPptxOracleTests`): representative
  Rostrum-written decks must open in python-pptx before a merge.
- `RostrumError.fontCorrupt` for unparseable font files.
- **FontLibrary** — `deck.fonts.register(_:aliases:)` registers fonts under
  their `name`-table family names (parsed from the sfnt, IDs 1/16) for text
  measurement. Explicit registration only: platform font lookup would break
  cross-machine determinism.
- **Measured slide builders** — with the style's fonts registered, the
  builders that fitted text by character count (title, section, closing,
  process, quote, metrics, header wrap detection) now measure with real
  advance widths, never exceeding the configured role size. With no fonts
  registered, output is byte-identical to the previous character-count
  behavior (the ladder values are pinned by test).
- **Measured SVG rendering** — single-run paragraphs whose typeface is
  registered render with real word wrap and baseline placement in
  `renderSVG`; the rest wrap on a character-width estimate.

- **`renderSVG` wraps long text instead of truncating it.** Paragraphs
  without registered metrics used to emit one line and drop the remainder
  behind an ellipsis, so a preview silently rewrote the deck's own words
  ("Why Native Rendering Wins" rendered as "Why Native Render…"). They now
  wrap on the same estimate, bounded at 64 lines per paragraph — the
  renderer reads files it did not write, and a one-EMU-wide shape holding a
  megabyte of text must not become a line per character. The ellipsis
  appears only when that bound actually discarded text. A paragraph that
  already fit on one line emits byte-identical markup; that is per
  *paragraph*, not per shape, since `cursorY` accumulates and a wrap moves
  every paragraph after it in the same body.
- `deck.registerEmbeddedFonts()` unwraps the deck's own EOT-Lite font parts
  back to sfnt and registers them for measurement, so a deck that carries
  its typefaces can measure its own text. Explicit call — nothing registers
  implicitly, and registration never dirties a part.
- `SlideCapacity` documents the item limits of the capped builders
  (`process` 5, `smartArt` 6, `bands` 6, `pyramid` 5, `metrics` 4), which
  previously truncated silently with no way to know the cap.

- **Video and audio** — `shapes.addMedia(_:format:frame:poster:)` embeds a
  clip in `/ppt/media/` with the two relationships PowerPoint wants pointing
  at the same part (the legacy `video`/`audio` link and the modern `media`
  relationship referenced from `p14:media`), a poster frame (with none given,
  a transparent pixel over a dark solid fill — `p:pic` requires a `blipFill`,
  and a bare transparent pixel would be an invisible, unclickable shape),
  and the content type as an extension Default the way PowerPoint writes it.
  Read-back via `picture.isMedia` / `isAudio` / `mediaData`. A `p:timing`
  node is written per clip so PowerPoint actually shows play controls and
  starts it on click — without one the clip renders as a still picture with
  no controls at all. Auto-play on slide entry is a different start
  condition and is not written. Identical clips are stored once, and media
  is stored rather than re-DEFLATEd.
- **Radar and bubble charts.** `ChartKind.radar` / `.radarFilled` plot a
  category axis wrapped into a circle; `addBubbleChart(_:frame:)` takes
  `BubbleChartData`, whose points carry x, y **and** size, with a three-column
  embedded workbook to match. These are two of the four types the v0.1
  changelog wrongly claimed had shipped; combo authoring followed later in
  this same release (below), leaving stock the only one still open.
- **Chart read-back and a `replaceData` that refuses to corrupt (v0.4 M4).**
  `deck.charts` (and `chartFrame.chart`) read a chart's kind, title,
  categories and series straight from the chart XML's caches — gaps keep
  their index — so you can open a deck and ask what it plots.
  `chart.replaceData(_:)` swaps the numbers and labels **in place**: `c:f`
  formulas, series colors, axes, data labels and every element Rostrum does
  not model survive untouched, and the embedded Edit-Data workbook is
  rewritten to match. A replacement that would change the chart's structure
  (different series or category count) is refused *before anything is
  written* — `chart.replacementProblem(for:)` reports it without throwing.
  python-pptx's `replace_data` rewrites from a fresh model and is known to
  produce decks PowerPoint offers to repair on structure mismatch; this is
  the deliberate opposite. Refusals cover more than counts: a series whose
  values would be resized, a cache the write cannot target, a numeric or
  date category axis (writing text into it corrupts the axis), a multi-level
  category axis, and — the subtle one — a chart whose surviving `c:f`
  formulas do not describe the layout Rostrum's embedded workbook uses, where
  refreshing the workbook would leave Edit Data pointing at cells that no
  longer exist. Combo charts (several plot groups in one plot area) are read
  and updated as a whole, and charts nested inside groups are found.
- **Combo charts** — `shapes.addComboChart(_:frame:options:)` takes a
  `ComboChartData` of plot groups sharing one category axis, each group with its
  own kind, colors and data labels, and each drawn against the primary or a
  secondary value axis. A secondary group gets a right-hand value axis *and* the
  deleted category axis its `c:axId` pair must name — a `c:axId` pointing at an
  axis the plot area does not contain is a repair trigger no schema check
  catches. Series are numbered globally across groups, so `c:idx`/`c:order`, the
  embedded workbook's columns, the read side and `replaceData` all describe the
  same order. Refused before anything is written, via `ChartAuthoringProblem`:
  a group kind with no shared category axis (pie, doughnut, radar), no primary
  group, or two bar groups on one axis pair — PowerPoint merges those into a
  single cluster, so it would draw something other than what was asked for.
- **Data-label positions are checked per chart type.** `c:dLblPos` carries
  per-type restrictions and an illegal one makes PowerPoint offer to repair the
  file. The one-line doughnut guard became a table: pie and of-pie accept four
  tokens, doughnut/area/radar accept none, and a stacked bar has no "outside
  end". Types where no corroborated table exists (line, scatter, bubble) are
  left unrestricted rather than having a caller's intent dropped on a guess.
  *Behavior change:* a position previously emitted on an area, radar or stacked
  bar chart is now dropped — those were latent repair prompts.
- **XY chart read-back** — `chart.xySeries` reads scatter and bubble points
  (`chart.isXY` says when to reach for it): x, y and — on bubble — size, with
  cache gaps preserved as nil and each series read independently, so series of
  different lengths survive. A `c:xVal` that is text-encoded rather than
  numeric reports its labels in `xLabels` instead of silently reading every x
  as nil.
- **Adding and removing chart series** — `chart.addSeries(name:values:)` and
  `chart.removeSeries(at:)` change a chart's series list in place. A new
  series is cloned from the last existing one, so it keeps the per-kind
  children its siblings have (`c:marker`, `c:smooth`, series-level `c:dLbls`
  settings) but not their identity: `c:spPr` — including the nested one inside
  `c:marker` and `c:dLbls`, where PowerPoint stores a line or radar series'
  marker color — `c:dPt` and per-point `c:dLbl` overrides, `c:trendline` and
  `c:errBars` (per-series analysis, not series structure), and the `c:extLst`
  carrying a series id that must stay unique. PowerPoint colors the new series
  from the theme, as it does when you add one by hand. A template with no
  `c:tx` (a chart built over a headerless range) gets one synthesized, so the
  name is never silently dropped. Removal renumbers every survivor's
  `c:idx`/`c:order` and workbook formulas, and on the chart types whose legend
  lists series it shifts `c:legendEntry` indices so formatting cannot end up
  attached to the wrong series — pie-family legends enumerate categories
  instead, and are left alone. Both operations rewrite the embedded workbook.
  The same refuse-before-writing stance as `replaceData` applies, reported by
  `addSeriesProblem(name:values:)` / `removeSeriesProblem(at:)`: combo charts,
  XY charts, charts with no embedded workbook or with literal (`c:numLit`)
  data, foreign workbook layouts, a plot hiding a filtered-out series in its
  `c:extLst` (which still owns an index and a workbook column), a pie chart
  asked for a second series it would never draw (a doughnut, which draws one
  ring per series, is allowed), a stock chart pushed outside the 3–4 series
  its schema pins it to, a value count that does not match the categories, and
  removing a chart's last series.
- **Appearance read-back** — `shape.fill`, `shape.line`, `shape.hasShadow`,
  `slide.background` and `cell.fill` report what a shape actually carries
  (`ReadFill`/`ReadLine`, covering solid + alpha, theme colors, gradients,
  picture fills, patterns and explicit `noFill`). Fills and lines were
  write-only, so "open a deck and restyle only the untouched shapes" was
  impossible. A shape that inherits its appearance reads as `nil` rather
  than a guess, and every accessor is a pure read.
- **Multi-master decks** — `deck.slideMasters` exposes every master with its
  own `layouts` and `theme`, `deck.allLayouts` spans all of them, and
  `layout.master` / `slide.layout` / `slide.master` walk the chain. Until now
  only the first master's layouts were reachable, even though
  `slides.importAll(from:)` could already bring multi-master decks in.
- **Document properties** — `deck.documentProperties` reads and writes the
  OPC core set (title, author, subject, keywords, comments, category,
  contentStatus, lastModifiedBy, revision, created, modified), the Office
  extended set (application, company, manager), and user-defined custom
  properties (`docProps/custom.xml`, typed string/int/double/bool/date,
  created on first write with its content type and relationship wired up).
  Timestamps are never stamped from the wall clock — you pass the `Date` —
  so building the same deck twice still yields identical bytes.
- **Read-side shape model (v0.4 M3).** `slide.shapes` now enumerates every
  child of the shape tree — pictures, tables, charts, SmartArt, groups and
  connectors, not just `p:sp` — so opening a deck someone else authored
  finally shows you what is on the slide. Each arrives as the most specific
  `Shape` subclass (`Picture`, `TableFrame`, `ChartFrame`, `DiagramFrame`,
  `GroupShape`, `Connector`); narrow with `as?`, or filter on the cheap
  `shape.kind` (`ShapeKind`, whose catch-all cases keep it stable as Rostrum
  models more). Shape types Rostrum does not model still appear, so nothing
  is invisible. New read-back: `picture.imageData`/`imageFormat`,
  `tableFrame.table` (the full `Table` API over a parsed `a:tbl`),
  `chartFrame.chartPart`, `diagramFrame.dataPart`, `connector.startConnection`/
  `endConnection`, `group.shapes` with `convertToParentSpace(_:)` for child
  coordinates, plus `shape.shapeID` and `shape.explicitFrame`.
  `shapes.autoShapes` keeps the old `p:sp`-only view.

- **Read budgets are on by default.** `Presentation(data:)`,
  `OPCPackage.read` and `ZipReader` now default to `ZipReader.Limits.default`
  — 4 GiB of declared uncompressed bytes, far past any real deck — instead of
  `.unlimited`; pass `.unlimited` explicitly for archives you already trust.
  Bare `Inflate.inflate(_:)` with no declared size caps its output at 1 GiB.
  Untrusted input is bounded out of the box rather than by opt-in.
- **`Sections` throws where it used to trap.** `setSections` reports an
  empty, non-zero-start or non-increasing boundary list as a thrown error —
  section boundaries routinely arrive from dynamic data, and an abort the
  caller cannot catch turned a resortable input into a dead process. The
  section subscript is throwing (`try deck.sections[0]`) with the same
  contract as `Slides`, and `Theme.accent(7)` now answers its optional
  signature honestly with `nil` instead of a precondition failure.
- **`EMU` no longer traps on non-finite math.** `Int(Double)` aborts on
  NaN/infinity, and `width / 0.0` is ordinary layout code gone slightly
  wrong; the factories and scalar operators now clamp — NaN to zero,
  overflow to the same `OOXMLBounds.coordinate` ceiling the read side uses.
- **Charts refuse non-finite numbers at every write boundary.** A `nan` or
  `inf` serialized into `c:v` is an invalid `xsd:double` — the repair prompt
  this library exists to never cause. `addChart` and friends, `replaceData`
  and `addSeries` throw before anything is written; a refused edit leaves
  the deck byte-identical.
- **Document type declarations are rejected on parse.** An internal DTD
  subset is the entity-expansion vector `shouldResolveExternalEntities =
  false` does not cover, and libxml2's own ceilings differ across platforms.
  No OOXML part carries a DTD.
- A lossy open is now recorded: carried zip entries that cannot be decoded
  (corrupt directory placeholders, orphan `.rels` streams) are still dropped
  rather than failing the file, but the drop lands in
  `Presentation.readWarnings` instead of happening silently.
- Parse and inflate hot paths shed their quadratic corners: multi-chunk XML
  text runs coalesce through a buffer instead of repeated concatenation,
  DEFLATE match copies go through a raw buffer (one memcpy when
  non-overlapping), and `TextMeasurer.wrap` keeps a running advance sum
  instead of re-measuring the whole line per word — same results, measured
  by the same tests.
- `Slides` subscript is now throwing (`try deck.slides[0]`): a malformed
  deck — a `sldId` whose relationship or part is missing — used to abort
  the host process via `preconditionFailure`; opening untrusted files must
  never do that. `for`-`in` iteration now skips unresolvable entries
  instead of trapping.
- `Inflate` caps its up-front output reservation (1 MiB) instead of
  trusting the archive's declared size: a few-hundred-byte crafted zip can
  no longer force a multi-gigabyte allocation.
- ROADMAP.md corrected against the code (bubble/radar/stock/combo charts
  and the animations round-trip test had been marked shipped but were not;
  the SVG renderer's claimed TTF metrics did not exist until now) and
  extended with the v0.4 "Measure & trust" program.

### Fixed

- **A processing instruction with no data no longer kills the process on
  Linux.** `<?target?>` — the dataless spelling — is a NULL dereference
  inside libxml2 by way of swift-corelibs-foundation's `XMLParser`: SIGSEGV,
  not a throw, raised before any Rostrum code runs, so no caller could defend
  against it. Since Rostrum opens files it did not write, any `.pptx`
  carrying one was a **denial of service on untrusted input** — the same
  family as the DOCTYPE rejection and the nesting ceiling, and the same
  remedy this file already establishes: check the bytes before the parser
  sees them, because that parser traps rather than throws. Isolated to
  exactly that spelling — `<?t d?>` and `<?t ?>` parse, `<?t?>` crashes,
  comments are fine. Every dataless instruction is now given a payload before
  parsing and has it turned back into `nil` on the way out, so the node still
  knows it was the dataless spelling and still writes itself back as
  `<?target?>`; the payload is a token generated per parse rather than a
  positional count, so there is no bookkeeping to drift out of step with
  whichever instructions libxml2 reports. Comments and CDATA are stepped over
  rather than scanned into — a lookalike inside one is content, and rewriting
  it would change bytes the round trip promises to keep — and a document
  without one, which is very nearly all of them, is not copied at all.
  Root-caused in a Linux container rather than inferred from CI.
- `import FoundationNetworking` where Linux needs it: `OpenAIProvider` and
  its test were the only two places using `URLSession` without it, which
  broke the Linux build once the crash above stopped masking it.
- **An edited part no longer loses its XML comments and processing
  instructions.** The promise is that opening and saving never drops XML
  Rostrum does not model, and a comment is the plainest case of that XML —
  yet the parser dropped both constructs on the floor, so the first edit to a
  part silently deleted every comment in it. `XML.Node` gained `.comment` and
  `.processingInstruction` cases, which parse and serialize in their original
  position (before, among and after element children, and around text without
  disturbing the run either side). `XML.Document` — returned by the new
  `XML.parseDocument(_:)`, which parts now use — carries what sits outside the
  root element, so a leading `<?mso-application?>` or a producer's banner
  survives a save too.

- **Reading a hostile deck no longer aborts the host process.** A Swift
  `precondition` or an integer overflow is a crash a caller cannot catch, and a
  `.pptx` arrives from users, email and the web.

  The structural fix is `XML.Element.boundedInt(_:in:)` plus `OOXMLBounds`,
  applied where file bytes become numbers rather than at each arithmetic site —
  `ShapeTransform`'s coordinate parser covers `frame`, `childSpace`,
  `effectiveFrame`, group mapping and the SVG renderer from one place. Ids are
  bounded to the ranges the format defines (`ST_SlideId`,
  `ST_DrawingElementId`), so the `max + 1` allocators in `nextShapeID`,
  `nextSlideID`, `nextSldId`, `allocBigId`, media part numbering and media
  timing nodes can no longer overflow; an id outside the range is ignored
  rather than clamped, so one hostile value cannot pin an allocator at its
  ceiling and refuse every subsequent shape. Where a namespace is genuinely
  exhausted, the call throws.

  `SVGRenderer` is bounded throughout — it does Int arithmetic on every
  coordinate it reads (`x + inset`, `cx += cw`, `x + w / 2`) — and its colours
  are validated rather than interpolated raw, which also closes a markup
  injection through `a:srgbClr@val`. `Tables.syncFrameExtent` and
  `TextMeasurer.fitText` no longer sum or subtract unbounded file values.

  Also fixed: an `<Override>` `PartName` without a leading slash (`PackURI`
  gains `init?(parsing:)`); an `a:srgbClr@val` that is not six hex digits —
  three-digit shorthand, eight-digit ARGB and bare names like `red` all appear
  in third-party files — reached through `shape.fill`, `shape.line`,
  `slide.background`, `cell.fill`, `run.color` and `theme.color(_:)` (`Color`
  gains `init?(validating:)`); a `c:pt@idx` of `Int.max`, whose cache sizing
  computed `idx + 1`; and a chart with more than 255 `c:ser`, which tripped
  `ChartData`'s programmer-facing bound.

  **API change:** `Table.cell(_:_:)` and `Table.merge(row:column:rowSpan:columnSpan:)`
  now throw. `columnCount` reports what `a:tblGrid` declares, and a table
  written elsewhere can have a row with fewer `a:tc`, so the natural reading
  idiom used to abort the host — the same rule `Slides.subscript` follows.
  `setContents` and the bulk styling helpers (`header`, `styleBanded`,
  `cellPadding`) stay non-throwing and simply skip a cell a row does not have.

  One trap is recorded as open in ROADMAP.md rather than half-fixed:
  `Inflate`'s per-entry cap is resource amplification rather than a crash, and
  the fix is a caller-supplied budget worth designing.

  *How these were found, since it bears on how much to trust the list:* an
  adversarial audit sweep, then a second adversarial pass over the fixes
  themselves. The second pass returned 19 confirmed findings against 4
  refutations, almost all of one shape — a defect fixed at one site and left
  at its twins. That is why the bound now lives at the parse boundary instead
  of at the call sites, and why the fuzz tests corrupt every colour-bearing
  element rather than one.
- **`ChartKind` is `CaseIterable`**, and the tests that walk every kind now
  use `allCases` — a newly added kind can no longer silently skip the
  schema-order and read-back gates.
- **The round-trip rule has no exceptions any more.** `.rels` parts and
  `[Content_Types].xml` were parsed into models and rebuilt on every save, so
  a deck authored elsewhere had those streams normalized — different
  attribute order, indentation and (for content types) element order — even
  when nothing changed. Both now keep their original bytes and rebuild only
  when a relationship or content type actually changes, so opening and saving
  a foreign deck is byte-identical across **every** zip entry. The real-deck
  corpus gate no longer exempts them. `Shape.frame` and
  `rotation` reached for `p:spPr` through a get-or-create accessor — in a
  *getter* — so merely reading the frame of a chart, table or SmartArt shape
  appended a schema-invalid `<p:spPr/>` to its `p:graphicFrame`, which
  PowerPoint offers to repair. Transforms now dispatch per element kind
  (`p:spPr/a:xfrm` for shapes, pictures and connectors; `p:xfrm` for graphic
  frames; `p:grpSpPr/a:xfrm` for groups) through a read-only path, and
  `setFill` throws rather than corrupting a frame that has no `p:spPr`
  (`setLine`/`enableSoftShadow` are no-ops there). Slide rendering and shape
  enumeration likewise no longer inject `p:cSld`/`p:spTree` into a part they
  only read, and reading a table cell no longer creates an `a:txBody` in it
  (new `TableCell.existingTextFrame` is the pure-read accessor).
- **Placeholder and geometry resolution cover every shape kind.**
  `slide.effectiveFrame(of:)` resolved geometry through a `p:spPr`-only path,
  so it reported "no geometry" for charts, tables, SmartArt and groups — the
  exact kinds now enumerated — while `shape.explicitFrame` returned the real
  rectangle for the same shape. Placeholder binding (`shape.placeholder`,
  `slide.placeholders`, `slide.title`) read `p:ph` only under `p:nvSpPr`, so a
  picture or table sitting in a content placeholder was not recognized as one.
  Both now use the same per-kind dispatch as the rest of M3.
- `GroupShape.convertToParentSpace(_:)` applies the group's `flipH`/`flipV`
  (documented as not composing `@rot`, which a `Rect` cannot express).

### Lectern (the sample app)

- **The shell is a library.** The app opens on the decks you already have —
  Quick Look covers, a grid or a list, search, and drag-and-drop onto the
  shell itself — rather than on a compose form that asserted writing a deck
  was the only thing the app did. Returning to the library is one movement
  instead of three, the grid lays out once at the width it will end up, and
  thumbnails survive the trip instead of being rebuilt on every return.
- **One deck inspector, not two.** The two that had grown separately are
  reconciled into a single `DeckInspector`/`SlideDigest` pair in LecternCore,
  which is why the inspection is testable headlessly on Linux.
- **Slide counts for the whole library are read concurrently, off the main
  actor.** They were fetched one deck at a time on the main actor, so a
  library of any size stalled the UI on launch. Decks that already have a
  count are not re-read.
- **The two image caches are bounded.** Both grew for the life of the
  process; they are now LRU with a cap, pinned by tests.
- **Settings only offers providers the app can actually use.** Two were
  listed but unwired; OpenAI is now wired for real, and a stored selection
  pointing at an unwired provider migrates to the default instead of
  silently failing.
- **A file-picker failure is no longer indistinguishable from a cancel** —
  the app says what went wrong instead of quietly doing nothing.
- **Rejected drafts are written with file protection on macOS too**, matching
  what iOS already did.
- **Deleting a deck asks first.** The redesigned library deleted from a
  button that promised a confirmation it never showed.
- The app icon has dark and tinted variants, on an OS that asks for both.
- **The app-hosted tests now run in a gate.** `Lectern/AppTests` compiled but
  was executed by nothing; `scripts/verify.sh` runs it, along with a tracked
  `scripts/hooks/pre-push` and `scripts/install-hooks.sh`. Implemented
  locally rather than as a hosted-macOS CI step, so `ci.yml` is unchanged and
  no CI cost was added.
- `Export Everything…` creates the folder it exports into, and test runs no
  longer orphan saved API keys.
- Attached documents are fenced in the prompt, and the generation deadline is
  a real ceiling rather than a suggestion.
- **Cancel now stops the pipeline, not just the screen.** A cancel during
  the QA pass was swallowed by a `try?`, so the run went on to generate paid
  images and write a deck the user had stopped; cancellation now propagates,
  with a checkpoint before `illustrate` starts spending.
- **A failing image key costs the pictures, not the deck.** The pre-flight
  image-provider check used to abort the whole generation before a single
  slide was drafted; it now records the failure, continues without images,
  and says so in the result's warnings.
- **The prompts' image rules are derived from the renderer.** Three prompts
  hand-copied the image-eligible layout list; the QA editor's copy named
  five layouts and told the model to move briefs off the rest — quietly
  stripping imagery from the picture-beside-bullets slides `imagePlacement`
  renders. All three now interpolate from
  `SlideLayoutKind.imageEligibleLayoutNames`, with a test pinning agreement.
- **The cost estimate counts what the run costs.** It now includes the
  user's own prompt and the QA pass (which re-sends the whole draft as
  input); the old single-call figure under-read real spend by ~2.5–3×
  exactly when the user pasted a long brief.
- Provider traffic runs on an `.ephemeral` `URLSession`: the shared
  session's disk-backed cache would put response bodies — the generated
  deck, derived from the user's own prompt and PDF — at rest on disk.
- Image-provider endpoints are percent-encoded instead of force-unwrapped
  around a raw model-id interpolation.
- Slide previews render with JavaScript off and navigation cancelled — the
  SVG is model-derived content, and a preview is a picture, not a program.
- The contact sheet speaks slide titles to VoiceOver ("Slide 3 of 12: Why
  now"), not just positions; `DeckResult` carries `previewTitles` alongside
  `previews`.
- The main window keeps the user's frame: the launch-frame enforcement that
  scrubbed saved frames and re-centred 780×1060 on every launch is gone;
  `.defaultSize` handles genuinely new windows.
- Phase changes cross-blur instead of hard-cutting, and a finished deck
  lands with a success haptic.

## [0.3.1] — 2026-07-19

- README code snippets fixed to compile and run exactly as printed (missing
  `import Foundation`, undefined chart data, stray blank starter slide) and
  added as a CI-run example target (`swift run ReadmeSnippets`), so the
  documented code is built on every push.
- `SunflowerDeck` now says so on stderr when its images directory is missing
  instead of silently rendering palette fallbacks.

## [0.3.0] — 2026-07-19

First public release. (v0.1.0 and v0.2.0 were internal phase milestones —
foundations, then the phase-3 robustness pass — tagged before the repo
opened.)

### Rostrum (the library)

- Pure-Swift, zero-dependency `.pptx` engine: own zip container (read/write,
  hand-written inflate + deflate), prefix-preserving XML DOM, OPC packaging,
  and the PresentationML object model. macOS / iOS / Linux.
- Pristine-DOM hybrid storage: untouched parts round-trip byte-identically;
  deterministic output (fixed timestamps, sorted parts, stable attributes).
- Slides: add / **remove / move / duplicate**, layouts, placeholder
  inheritance. Shapes (178 preset geometries), fills, gradients, shadows,
  transforms.
- Text: paragraphs, runs, bullets, numbered lists, hyperlinks, tracking.
  Tables, pictures (dedup, cover-crop, alt text), speaker notes.
- Charts: bar / line / pie / area / doughnut / scatter with data labels, axis
  control, and an embedded Edit-Data workbook.
- Modern threaded comments, SmartArt creation + text extraction, deck merge,
  font embedding, native sections, footers and live fields, `.potx` templates.
- Design-authoring layer: `DeckStyle` tokens with WCAG auto-contrast, a Grid
  DSL, and one-call slide builders (title, bullets, comparison, process,
  pyramid, bands, metrics, callout, quote, chart, closing) with deterministic
  overflow protection.
- Schema tables mechanically derived from python-pptx (MIT, © Steve Canny) —
  see THIRD_PARTY_LICENSES.md.

### Lectern (the sample app)

- SwiftUI app for macOS, iPadOS, and iOS: prompt + audience/goal/length +
  150-style catalog + optional PDF grounding → a native `.pptx` generated
  through a validated intermediate representation with a one-shot repair
  loop. API keys live only in the Keychain.
