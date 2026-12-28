# Lectern

The demo application for **Rostrum** takes a prompt, optional PDF grounding,
intent parameters, and either a bundled `design.md` style or a PowerPoint
template, then produces an editable `.pptx`. Parsing, layout, rendering and file
creation run on-device. Configured text and optional image providers receive
the generation requests; API keys are stored in the system Keychain.

## Pull and rebuild

Lectern and both libraries live in this repository. LecternCore uses the local
`../` package, so rebuilding after pulling `main` adopts the library updates
without changing a separate dependency version. From a clean checkout:

```sh
git switch main
git pull --ff-only origin main
Lectern/scripts/build.sh
```

Use Xcode 26 or newer and install XcodeGen with `brew install xcodegen`. The macOS
wrapper generates the project and honors `Lectern/.signing.local` when present
to preserve the signing identity used for existing Keychain entries. The default
app output is `Lectern/.build-xcode/Build/Products/Debug/Lectern.app`; see
[the macOS app](#the-macos-app) for isolation settings. Do not replace an app while it is generating
a deck; use an isolated build directory for concurrent checks.

For production performance measurements, select Release through the same signing wrapper:

```sh
LECTERN_BUILD_CONFIGURATION=Release LECTERN_DERIVED_DATA_PATH=/absolute/isolated-build Lectern/scripts/build.sh
```

The app is then in `Build/Products/Release/Lectern.app` beneath that directory.
`LECTERN_BUILD_CONFIGURATION` accepts `Debug` (the default) or `Release`.

Current `main` includes measured table columns and row pagination in generation
and recovery, full-width one-sided comparison continuations, measured final-page
balancing, and citation placement above the footer when space is available.
Generated and recovered previews reopen the saved PPTX through Inspect's pipeline.
Operation-local reuse reduces repeated pagination work while retaining fresh font
and content checks for every new render. See the
[capability map](../docs/README.md#enhancements-since-10) and
[performance record](../docs/CONTINUATION-PERFORMANCE-20261014.md).

To exercise these updates, run the offline Library Lab, generate a dense text or
table deck, then open its saved file in Inspect and PowerPoint. The result screen
and Inspect should agree on the same machine. Check editable cells, continuation
headings, source text, notes and sections in PowerPoint's slide view as well as its
export. Recovery from saved content avoids another model request; a whole-deck
rebuild saves a new copy and may change the page count. Later manual edits and
comments remain in the original.

## Layout

```
Lectern/
├── Package.swift            # LecternCore SPM package (depends on Rostrum via ../)
├── Sources/LecternCore/     # UI-free, fully testable
│   ├── DeckIR/              # lectern.deck/1 IR + validation + repair prompt
│   ├── Export/              # deck → folder: Markdown + media + chart CSVs
│   ├── Inspection/          # deck → counts, findings, digests, previews
│   ├── LibraryLab/          # offline executable catalog + saved-file verification
│   ├── Providers/           # LLMProvider protocol, DeckGenerator, image providers, errors
│   ├── Rendering/           # DeckRenderer actor → Rostrum builders
│   └── StyleCatalog/        # design.md catalog loader
└── Tests/LecternCoreTests/  # the acceptance core, fixture-backed
```

Rostrum is a **local path dependency** (`../`).

## Library Lab

Choose **Library Lab** in the sidebar to exercise the library offline. Its 37
configurable demonstrations cover drawing, text/fonts, filling in templates, paragraph justification, standard tab stops, tables, charts, SmartArt,
notes, comments, sections, imports, layouts/themes/templates, design builders,
media, packages and extraction. **Run All** saves and reopens every example,
checks its content, renders previews and extracts its files. Use **Inspect Result**,
**Inspect Before** and **All Files** to examine the real artifacts on macOS or iOS.
No provider key is required. File checks and preview limitations are reported
separately; passing a demo is not a claim of perfect PowerPoint rendering.

Every completed **Run Demo** or **Run All** result is automatically saved as a
new PowerPoint deck in your library, including results with reported findings
or failed checks. Files are named after the demo, and a repeat run adds a number
instead of replacing an earlier deck. The saved-results summary lists every
demo deck and its slide count. On macOS, **Reveal in Finder** selects the saved
PowerPoint file and **Reveal All in Finder** selects the whole batch; no share
extension is needed. **Inspect Result** opens the saved copy. Inspecting a result
or leaving the Lab does not cancel the remaining demos; use **Cancel** to stop.
If saving fails, **Retry Save** writes the existing result directly to the library
without rerunning the demo or overwriting another file.

Newly created table cells center their text vertically, including inserted rows
and columns. Imported tables retain their authored alignment.

The tab-stop demo shows left, center, right and period-decimal fields against
visible guides, plus tab-aware Latin justification in text boxes and a table cell.
Its bounded controls change the title, guide color, numeric row count and stop
positions. The bundled regular DejaVu Sans face keeps measurements reproducible;
RTL and locale-specific decimal behavior remain outside the demonstrated profile.

The paragraph demo also reproduces two native-measured wrapping boundaries:
a 0.02-point width change moves a character between lines, including across
mixed-size runs. Its shorter fitted copies display the scale computed through
both public fit paths; they do not claim PowerPoint chose that same scale.
A fourth slide applies the same comparison to `officeZ`, with a uniform 18-point
run and fixed-width mixed 18/12-point runs. The narrower option switches the
uniform row between independently recorded native wrap boundaries. The specimens
use separate Latin letter glyphs, matching the native references, and retain
their font sizes and fitting settings through saving and reopening.

The **Templates and document properties** demo additionally exercises inherited
text fitting, native row measurement, measured columns, repeated-header table
pagination and horizontal merged cells. The **Fonts, shaping and fitting** demo checks
mixed-size authored fitting. These recipes save and reopen their decks and report
support boundaries; they do not impose their test font on applications or certify
every native PowerPoint rendering path.

The **Imported artwork and text** demo exercises custom curves, SVG artwork,
saved SmartArt drawings, inherited text and empty numbered paragraphs. It uses
redistributable bundled fonts and verifies saved/reopened content and source
preservation. See the [imported-fidelity acceptance record](../docs/IMPORTED-FIDELITY-20261003.md)
for native PowerPoint and separate iOS consumer results and their limits.

The catalog now includes **Native list markers**, **Text alignment**, **Mixed
faces and exact spacing**, and **Table defaults and border joins**. These preserve
native specimens while separate pages exercise public fitting and editing APIs.
They validate saved files, actual inspector previews and exports. Their support
bounds and independent PowerPoint/WebKit comparisons are documented in the
[layout guide](../docs/LAYOUT-ENGINE.md) and
[latest table checkpoint](../docs/LAYOUT-FIDELITY-20261004-17.md).

See the [coverage and verification record](../docs/LIBRARY-LAB-20261002.md).

## Choose a PowerPoint template

In **New Deck**, choose **Use PowerPoint template…** and select a `.potx` or `.pptx`.
Lectern validates a local snapshot and shows its filename and available masters. The snapshot is kept for the current app session; the source file stays
unchanged. Replace or remove the choice at any time before generation. A failed
replacement keeps the previous selection, and generation waits for import to finish.

The template takes precedence over the style catalog. New decks retain its theme,
fonts, slide size, masters and layouts, while replacing its example slides and
sections with generated content. The output is an editable `.pptx`. Template
bytes are used locally and are not sent to the text or image provider.

Generated content fills the selected master’s native placeholders and retains its
background artwork. Content is fitted or split across readable continuation slides;
a layout that cannot fit is reported instead of flattening the template. Remove the template to return to the selected catalog
style. For an offline sample, run **Library Lab → Templates and document properties**
and choose its `template.potx` from **All Files**.

See the [template selection verification record](../docs/TEMPLATE-SELECTION-20261002.md)
for file limits, regression coverage and native PowerPoint checks.

## Feature integration and regression checks

The inspector exposes table cells, speaker notes, section membership, modern
comment threads and replies, resolved status, and legacy comments. Wide tables
page through six columns with lazy rows. Export includes table text, notes,
sections and complete comment text alongside the original media bytes.

Preview geometry follows each slide's aspect ratio. macOS snapshots have bounded
dimensions, queue depth and completion time; cache identity includes the full SVG
and output size. SVG identities are prepared with the preview records, reused
by generation/recovery/Inspect views, and checked against exact UTF-8 bytes on
cache collisions. Bitmap caching is limited to 256 entries and 256 MiB of
accounted SVG/bitmap bytes; oversized results render without cache admission.
This budget excludes view-held images, WebKit processes and GPU overhead.
Installed font lookup validates actual families and styles,
preserves embedded faces, and reports unavailable metrics. Validation and
registration reuse one immutable `PreparedFont` parse within a session; each new
operation rereads candidate files. See the [registration measurements](../docs/FONT-REGISTRATION-20261015.md).
Generation, recovery
and inspection share the saved-deck preview pipeline. It registers Arial as an
explicit measured preview fallback so missing fonts use consistent
layout and drawing; original document font names remain unchanged. The missing
font still appears in the fidelity report. The result screen reopens the written
file, so its SVGs and diagnostics agree with Inspect on the same machine.
Preview failure leaves the saved deck available; cancellation skips remaining
preview work. Rendering limitations remain visible separately from schema findings.

The deterministic [feature pipeline fixture](Tests/LecternCoreTests/Fixtures/FeaturePipeline/README.md)
combines native/custom tables, rich text, image crops, notes, comments, sections,
duplication and import. Run the core and app checks from the repository root:

```sh
swift test --package-path Lectern --jobs 2
python3 Lectern/scripts/test-inspection-headless.py --all-app-tests --output /tmp/lectern-app-headless.json
Lectern/scripts/test-app.sh -parallel-testing-enabled NO
```

The **LecternTests** scheme uses a separate **LecternTestHost** app with isolated
defaults, library folders and diagnostics, disabled credential operations and
disabled live generation. It still exercises the production startup tasks and enables
real WebKit portrait/4:3 snapshot tests. The headless harness exercises app state
and view compilation; it does not replace native UI or WebKit checks. Normal app
launches retain their usual storage and keychain behavior. See the
[October 2 integration record](../docs/LECTERN-INTEGRATION-20261002.md) for exact
results, live inspection/export evidence and remaining limits.

For saved-deck inspection/export evidence without launching the app, run from
the repository root:

```sh
swift build --package-path Lectern -c release --product InspectionRegression
Lectern/.build/release/InspectionRegression /path/to/deck.pptx /path/to/new-evidence
```

This uses the production inspector, font discovery and exporter, retaining SVGs,
ordered diagnostics, content and export files alongside CPU/elapsed measurements.
It measures first-SVG-slot completion, not WebKit or visible-thumbnail latency.
The [native fidelity collector](../Tools/native-fidelity/README.md#lectern-inspection-and-export)
can run all four text/table profiles through it in fresh processes, check
unchanged inputs and identical repeated outputs, and record peak memory.

## How a deck gets made

```mermaid
flowchart LR
    subgraph Shell["App shell (SwiftUI, per-platform seams behind #if os)"]
        UI["Compose<br/>prompt · audience · goal<br/>length · style · PDF"]
        SET["Settings<br/>provider · model · keys"]
        KC["KeychainStore<br/>keys live only here"]
    end
    subgraph Core["LecternCore (UI-free, tested headless)"]
        GEN["DeckGenerator<br/>draft → validate → optional repair<br/>→ QA → normalize → illustrate → render"]
        IR["DeckIR lectern.deck/1<br/>structural + soft validation<br/>unknown layouts downgrade"]
        REN["DeckRenderer (actor)<br/>IR layout → Rostrum builder"]
        CAT["StyleCatalog<br/>150 bundled design.md"]
        PROV["LLMProvider<br/>OpenAI Responses<br/>optional image providers"]
    end
    R["Rostrum<br/>design-authoring builders<br/>→ native .pptx"]
    OUT[("deck.pptx<br/>opens clean in PowerPoint,<br/>Keynote, python-pptx")]

    UI --> GEN
    SET --> KC
    KC --> PROV
    GEN --> PROV
    PROV --> GEN
    GEN --> IR
    IR --> REN
    CAT --> REN
    REN --> R
    R --> OUT
```

Two invariants anchor the pipeline: **I1** — API keys exist only in the
Keychain (never UserDefaults, never logs, write-only UI); **I3** — nothing
reaches the renderer unvalidated (the IR is checked, repaired at most once,
and unknown layouts downgrade to bullets rather than crash).

## What's built and proven (headless)

`LecternCore` has fixture-backed pipeline tests. They verify deterministic
behavior without paid calls; they do not establish live provider quality or
PowerPoint acceptance for every output. The source and tests below are the
repository's executable contract; internal spec references are historical context.

- **DeckIR** (`lectern.deck/1`): `Codable` models, structural + soft validation
  (§8.3–8.4), unknown-layout downgrade (§8.5), and the one-shot repair prompt
  (§8.7). Nothing reaches the renderer unvalidated (invariant I3).
- **DeckGenerator**: draft → decode/validate → at most one repair if needed →
  optional QA revision → normalize/revalidate → optional illustrations → render.
  A failed or structurally invalid QA revision keeps the validated draft.
- **Library slide counts** read the presentation list without opening slide
  parts. Only direct entries in the presentation's own Transitional or Strict
  namespace count. An empty presentation shows zero; an unrelated document
  or conflicting slide lists leave the count unavailable. This fast count
  is not full slide validation.
- **DeckInspector / DeckExporter**: the other direction. The app opens on a
  fork — **Create** or **Inspect** — and Inspect (⌘I) takes any `.pptx`, one
  Lectern made or one that arrived by email, and shows what it is made of:
  counts, geometry, sections, schema findings, a contact sheet of every slide,
  and every word in it. **Export Everything…** then writes a folder holding a
  Markdown file of the deck's words beside a folder per slide with its images,
  movies, sounds and one CSV per chart.

  Every step of that is off the main actor and reports progress — slide
  rendering drives a real `n of N` bar — because opening a large deck and
  drawing every slide is seconds of work, not milliseconds. The extraction
  itself is Rostrum's `DeckOutline`/`DeckExport`; what lives here is the part
  with a user in front of it, and it speaks in `String` and `Int` so the app
  target never needs to link Rostrum.
- **DeckRenderer** (an `actor`, invariant I2): maps each IR layout onto Rostrum's
  design-authoring builders and applies the chosen `design.md`:

  | IR layout | Rostrum builder |
  |---|---|
  | `title` | `titleSlide` |
  | `sectionHeader` | `sectionSlide` |
  | `agenda` / `bullets` | `bulletSlide` |
  | `twoColumn` / `comparison` | `comparisonSlide` |
  | `bigNumber` | `calloutSlide` |
  | `quote` | `quoteSlide` |
  | `closing` | `closingSlide` |
  | `chart` (well-formed data) | `chartSlide` — else bullets fallback |
  | `metrics` | `metricsSlide` |
  | `bands` | `bandsSlide`, or native SmartArt when opted in |
  | `diagram` (process / cycle / pyramid) | `processSlide` / `pyramidSlide`, or SmartArt |
  | `unknown` | downgraded to bullets by validation |

  Styling is `Presentation.applyDesign(contentsOf: design.md)` — **this resolves
  OQ-1**. Sections and speaker notes flow through.
- **FixtureProvider** (tests only): replays a fixture with injectable
  failures, so the whole pipeline is exercised headlessly. The shipping app
  has **no mock path** — generation requires a real key.
- **Provider retries**: numeric `Retry-After` values round up to whole seconds.
  Nonfinite or unrepresentable durations use the existing exponential backoff,
  rather than trapping during conversion. Retry caps, cancellation and request
  deadlines are unchanged.
- **StyleCatalog**: scans a `design.md` directory into `[Style]`.

**Verified:** the fixture-driven pipeline renders a deck that opens in PowerPoint without
repair (AT-10), with the exact slide count (AT-11), the notes toggle honored
(AT-12), the repair loop recovering once then failing (AT-14), and unknown
layouts downgrading (AT-15). Run it:

```sh
cd Lectern && swift test
```

## The macOS app

Inspection keeps every original slide position, showing a numbered placeholder
when a preview fails. Contact sheets and filmstrips retain the deck's aspect
ratio, including 4:3 and portrait. macOS bitmap previews share one WebKit host
and a bounded cache whose keys include rendering dimensions. See the
[preview and performance checks](../Tools/rostrum-benchmark/README.md) for
reproducible snapshots and timing measurements.
The [pipeline profiler](../Tools/preview-profile/README.md) also records prepared
identity, geometry, lookup and admission costs and cache byte accounting.

After pulling, quit Lectern and run this from the **repository root**, using the
same saved deck as your previous profile:

```sh
bash Lectern/scripts/test-preview.sh "/path/to/your-deck.pptx"
```

It builds an isolated Release test host, profiles first and repeated thumbnails,
runs native thumbnail regressions, and prints the path to a results ZIP under
`.build/`. The ZIP contains SVG hashes, timings, provenance and test logs; full
SVGs stay in the results folder for review. See the
[runner details](../Tools/preview-profile/README.md#native-mac-bitmap-probe) for
prerequisites, output options and measurement limits.

To evaluate the experimental shared-font loading path against the normal path:

```sh
python3 Lectern/scripts/compare-preview-loading.py "/path/to/your-deck.pptx"
```

It collects alternating Release runs and requires identical standalone SVGs and
exact native bitmap pixels. The candidate is off in the normal app until native
results justify adoption. See the [comparison details](../Tools/preview-profile/README.md#compare-font-resource-loading).

The SwiftUI shell (`App/`) is a real macOS app. Its Xcode project is **generated
from `project.yml`** with [xcodegen] — `project.yml` is the checked-in source of
truth; the `.xcodeproj` is a build artifact (gitignored, like `.build/`). No
manual project bookkeeping, no merge conflicts in a pbxproj.

```sh
cd Lectern
scripts/build.sh       # generates the project as needed; honors .signing.local
scripts/test-app.sh    # app-hosted tests, with the same signing configuration
scripts/test-app.sh --build-only # compile the isolated host without running tests
```

Hosted tests refuse to start while Lectern or LecternTestHost is running. Finish
your work and close the app yourself before running them; the script never
terminates an app. Test products use `.build-xcode-tests` or the separate
`LECTERN_TEST_DERIVED_DATA_PATH` override. Production build products retain their
usual `.build-xcode` directory and `LECTERN_DERIVED_DATA_PATH` override.

## The iOS/iPadOS app

The same SwiftUI shell builds as a second target, **`Lectern-iOS`** (iPhone +
iPad, iOS/iPadOS 26+, Liquid Glass system components throughout — the same
`.glass`/`.glassProminent` styling as the Mac app). One source tree; the
platform seams live behind `#if os(...)`:

- **Settings** is a sheet opened from the sidebar (no Settings scene on iOS);
  the macOS quit-guard and window-frame plumbing compile out.
- **On an iPhone** the sidebar and the work are separate screens. Starting or
  opening a deck brings its screen to the front, and the back button returns to
  the library. `scripts/test-phone.sh` taps through this in a simulator.
- **Result actions**: Quick Look **Preview** and a **Share** sheet replace
  Open/Reveal-in-Finder. Decks are written to `Documents/Decks` and, via
  `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`, appear in the
  **Files** app.
- **Keys** live in the iOS data-protection keychain (same `KeychainStore`,
  no code change needed).
- PDF grounding reads up to 200,000 characters (about 50,000 tokens) and says which
  pages were used. It works via the document picker *and* drag-and-drop from Files
  (iPad); compact widths stack the Compose cards; the style-card favorite
  heart is always visible (no hover on touch).

```sh
cd Lectern
xcodegen generate
scripts/build-ios.sh        # simulator build — ad-hoc signed, no team needed
```

Simulator builds are **ad hoc signed with a minimal entitlements file**
(`App/Lectern-iOS-Sim.entitlements`), not unsigned: a fully unsigned app has
no `application-identifier`, and every Keychain call then fails with
`errSecMissingEntitlement (-34018)` — keys silently refuse to save. To run on
hardware, open the project in Xcode and pick your team under Signing &
Capabilities for `Lectern-iOS`, or from the CLI:

```sh
xcodebuild -scheme Lectern-iOS -destination 'platform=iOS,id=<device-udid>' \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM=<your-team-id> CODE_SIGN_STYLE=Automatic build
xcrun devicectl device install app --device <device-udid> <path>/Lectern.app
```

**Verified:** the app compiles under **Swift 6 complete strict-concurrency**,
bundles all 150 `design.md` styles as an app resource, and launches clean on
macOS, iPadOS, and iOS (simulator and hardware). The Compose → Generating →
Result → Failed state machine (`ContentView`), the `@Observable` `AppState`
driving `DeckGenerator`, the bundled **Style picker** (curated Light/Dark +
vibe filter chips), and Settings are all live — the full prompt-to-PowerPoint
round-trip has been exercised on Mac and iPad with a real key.

[xcodegen]: https://github.com/yonaskolb/XcodeGen

## The local gate

From the repo root, `./scripts/verify.sh` is the full local gate: it runs the
Rostrum and LecternCore suites, the README snippets, both app builds (macOS and
the iOS simulator), and — the part nothing else covers — the **app-hosted
tests** (`Lectern/AppTests`), which exercise `AppState` and the SwiftUI target
that `swift test` never compiles.

Linux CI builds on every push with Swift 6.0 and 6.1 and runs the package suites
on 6.1. The macOS pull-request job runs the native package suites, including
CoreText/CoreGraphics paths, and builds both macOS and iOS simulator apps.
CI does not run app-hosted tests; those remain part of the full local gate.
See the [contribution guide](../CONTRIBUTING.md#before-a-pr) for exact coverage.

Install the pre-push hook once so every `git push` runs it for you:

```sh
./scripts/install-hooks.sh   # points core.hooksPath at scripts/hooks
```

After that, `git push` runs `./scripts/verify.sh` first and refuses the push if
it fails (`--fast` skips both app builds and app-hosted tests).

## Settings, keys, and provider selection — done

Keys and provider choice are wired end-to-end (§10 / invariant I1):

- **`KeychainStore`** — API keys live *only* in the login keychain (a
  generic-password item per provider). Never UserDefaults, never logged; the
  `SecureField` is write-only, so a stored key never round-trips through the UI.
  Replacing a key updates the existing item without deleting it first; failed
  saves and removals remain visible, and access failures are distinct from a
  missing key.
- **`SettingsView`** — OpenAI text strength (Astra, Sol, Luna), reasoning effort,
  image model (Sunburst, Flare), and image quality dropdowns. Optional image
  generation has its own OpenAI key entry; it may use the same key as text. The
  field is write-only; a saved key shows a masked "saved" prompt and a green
  Keychain badge instead of ever echoing the secret.
- **`ProviderFactory`** (LecternCore, unit-tested) — the one UI-free place the
  "which provider" decision lives: a stored key for a wired provider → live;
  no key → generation is blocked with a clear message. There is **no mock
  fallback** — Lectern never fabricates a deck. `AppState` persists only the
  non-secret choice (provider/model) and reads key *presence* from the
  Keychain.

## Implemented behavior and remaining work

- Generation uses OpenAI only: Astra (`gpt-6.3-astra`), Sol (`gpt-6.2-sol`), and
  Luna (`gpt-6-luna`) through `/v1/responses`; Sunburst
  (`gpt-image-2.5-sunburst`) and Flare (`gpt-image-2.5-flare`) through the Images API.
  Defaults are Sol / medium reasoning and Flare / automatic image quality.
  Text supports low, medium, high, extra high, and maximum effort; Luna also
  supports none. Switching from Luna / none to another model selects low.
  All choices persist and apply to draft, repair, and editorial passes. A choice
  saved under an earlier model ID keeps its strength and moves to the current ID.
- Old provider/model preferences migrate to these defaults. Existing OpenAI
  Keychain entries are reused; other vendors' keys are never copied or deleted.
  Legacy provider enum values remain for decoding existing records.
- OpenAI requests use `store: false`, the existing untrusted-input contract,
  forced `emit_deck` function calls, validation and repair. Output budgets reserve
  additional room for reasoning. Higher effort can take longer and cost more.
- Image sizes preserve each requested aspect ratio, including exact 16:9 slide
  backgrounds. Style and background/panel art direction remain shared.
- Model capabilities were checked against the [OpenAI model catalog](https://developers.openai.com/api/docs/models)
  on December 26, 2026. Model availability still depends on the API project.
- Lectern appears under Open With for `.pptx`, `.potx` and `.ppsx` files on macOS
  and iOS without becoming the default app. An opened deck goes to the inspector, one
  at a time; if a deck is being written, Lectern asks you to open it again afterwards.
  A deck sent to an iPhone from Mail or AirDrop stays in Lectern's Inbox folder in
  Files, because that may be the only copy.
- `Storage/DeckLibrary.swift` and `App/AppState.swift` load, rename and delete
  saved deck files. This is a file-backed library, not a pending SwiftData store.
  A new deck's file name is its title; a second deck with that title gets a number.
- The result screen says what the text requests cost: `DeckGenerator` adds up the
  tokens OpenAI reports for the draft, repair and polish, and
  `Providers/PriceTable.swift` applies list prices. It is not a reconciliation of
  the OpenAI invoice: cached-input discounts, images and requests that failed
  before returning usage are not included. There is no estimate before a run,
  because reasoning varies too much to predict.
- Generation cancellation is available in ContentView and invalidates the
  active RunGate before cancelling its task. Tests cover stale run rejection.
- While a deck is being written, Lectern keeps an iPhone or iPad from locking and
  a Mac from idle sleep. Closing a laptop lid or switching away on iOS can still
  interrupt the request.
- Live model quality and PowerPoint fidelity still need sample-based inspection;
  fixture tests cannot substitute for those checks. See ROADMAP.md for other
  deliberate deferrals rather than treating the original M3–M5 plan as current.

## Open items

- **Style catalog source — resolved.** All 150 real `design.md` files ship in
  `App/Resources/Styles/` and are bundled into the app. Every one loads, parses,
  and renders to a PowerPoint-clean deck; the picker selects among them.
  *Provenance:* each style is an original distillation of design *principles*
  (palette, type scale, spacing, mood) observed across real-world sites — no
  copied assets, markup, or imagery. Styles may *name* commercial typefaces;
  no font files are bundled, and PowerPoint substitutes normally when a named
  face isn't installed.
- OQ-3 (final app name), OQ-5 (bundle id/signing) — owner decisions. The
  macOS target builds with a stable Development signing identity (which is
  what lets login-keychain API keys survive rebuilds — see the note in
  `project.yml`); the iOS simulator target signs ad hoc; device builds use
  Xcode automatic signing. Bundle id `com.lectern.app` on both platforms.
- For everyday use, build Release and sign it with a real identity. Another program
  running as you then cannot load code into Lectern or attach a debugger to reach
  the saved key. `codesign -d --verbose=2 <Lectern.app>` should list `runtime` in the
  flags, and `codesign -d --entitlements - <Lectern.app>` should not mention
  `get-task-allow`. A Debug build lets a debugger attach, and Xcode turns the
  hardened runtime off for ad-hoc builds.

## PowerPoint templates and layout composition

In Compose, choose **Use PowerPoint template** in the Design card and select a
`.potx`. Lectern snapshots the file, lists its masters/layout counts, and lets you
select a master or use all masters. **Use theme instead** returns to the design.md
catalog. Template generation uses the template's page size, layout geometry,
typography, colors and artwork; the selected design.md does not override it.
Exports retain the template library, including every used master and layout.

The generator supplies concise content to `RostrumLayout`. Text occupies inherited
placeholders; charts and tables are native editable objects. Generated images are
inserted only when the selected layout offers a picture placeholder. Missing picture
slots produce warnings. Metrics, diagrams, timelines, quadrants, bands and the new
card/column/numbered-step panels become measured, editable shapes and text inside
native template content regions. They are not native SmartArt objects. Wrapped text uses safe
space below its placeholder when the template allows flow. Template shrink-to-fit
settings use native font scaling without replacing inherited fonts. Neither operation
changes the template's master or layout parts. Content that still cannot fit stops
export with an error instead of overflowing the slide. Missing or unmeasured
fonts remain visible in the result's diagnostics.

Chart and table explanations and sources reserve their measured wrapped height before
layout selection; they are not squeezed into a fixed caption strip. If no layout can
fit both a readable object and its explanation, the full text continues on following
template slides. Section membership and speaker notes are retained, and the result
reports the added slides. Export failures
retain the final normalized draft in the protected diagnostics folder, using the same
seven-day retention policy as rejected drafts, so it can be replayed without another
model request.

Template selection prefers layouts with the appropriate number of content regions
and enough usable area. Table rows are measured with their cell padding before
placing captions; generated diagrams fit wholly inside picture placeholders instead
of being cropped. Imported master/layout/theme parts remain unchanged.

Theme-based generation compiles design.md into the master/theme and publishes a
subordinate layout for each authored composition. Header dividers follow the measured
title band, body text gets the remaining region, and photo backgrounds use contrasting
text including footers. Dense text, image and comparison slides continue onto additional
pages at readable sizes. Long sources flow onto source-note pages. The final fit pass
can compact spacing and reduce body type to 17pt; unsupported content that still cannot
fit produces an explicit error.

When one side of an authored comparison finishes, subsequent pages use the full
width and retain the remaining column's heading. A sparse final text page can
receive complete paragraphs from the preceding page, provided both measured pages
still fit. This changes page boundaries, not the source words or their order.
Sources that exceed the small citation box first try an unused full-width band
above the running footer. Content and image frames remain protected; sources that
still cannot fit continue onto source-note pages. Imported templates and native
table captions keep their separate composition rules.

Recovery previews show the revised slide count and layout adjustments. Recomposition
preserves other slides and existing review comments. **Rebuild the entire deck from
saved content** allows the page count to change freely in a new copy; later manual
edits and comments remain only in the original file.

Local acceptance evidence and the supplied-template test deck are recorded in
`audit/template-acceptance/`. Structural success is separate from PowerPoint visual
acceptance. To isolate a build from a running app, the macOS build and test wrappers
accept `LECTERN_DERIVED_DATA_PATH`; app-hosted tests also need a distinct bundle ID
when the original Lectern must stay running.

## Test new-deck table layout

Generation and saved-content recovery use RostrumLayout's measured column search
and row pagination for plain native tables. Every source row remains editable;
headers, column widths and speaker notes repeat across continuation pages. Captions
reserve space below the table. Sources too long to coexist with a readable table
flow onto following source-note pages. The final deck can exceed the requested
slide count; Lectern reports the expansion. A single oversized row fails explicitly.

Template fonts and artwork remain authoritative. Generation registers embedded
faces before looking up installed fonts; missing faces remain visible in the
font report. Rostrum imposes no font-family requirement on callers.

After pulling the repository's `main`, rebuild Lectern with
`Lectern/scripts/build.sh` from the repository root. Its local path dependency
includes the library changes automatically. In the app, generate a deck with a
20–30-row table, inspect the saved result, and try recovery from saved content.
Verify editable cells, full row coverage, captions and notes in PowerPoint.

For a repeatable offline run from the repository root:

```sh
swift run -c release --package-path Lectern CompositionRegression /tmp/lectern-tables --tables
# Append a design.md or POTX path to exercise your own typography and template.
```

The output contains PPTX files, saved content and a read-back manifest. The
inspector and exporter retain every continuation page. Passing structural checks
is separate from visual acceptance in PowerPoint for Mac.


## Layout variety and advanced generated tables

The generation vocabulary now has 23 layouts, including **cards** (2–4 concepts),
**threeColumn** (three pillars or alternatives), and **numberedSteps** (2–4 ordered
steps). Each uses `body.panels: [{ heading, detail }]`. Generation prompts and the
provider schema include them. Templates keep their original fonts and artwork.
The strict library panel composer refuses overflow; Lectern reflows it automatically:
four cards first try two roomier card slides, then full-width headed text and
measured continuations when needed. Exact detail text, original step numbers,
notes and sections survive. Saved-content recovery uses the same path without
another model request; the post-pull layout script includes a crowded-panel pack.

A timeline, quadrant, diagram, metrics row, quote, statement or big number cannot
continue on another slide in its design. With more words than it holds it becomes
headed text in the same way, and the result screen says so. When only the short line
above the title or the sentence below it is too much, the drawing stays and the
result screen quotes the line that had no room.

Generated tables accept optional `additionalHeaders`, rectangular `merges`, and
`textDirections`. Measured pagination repeats every header row and keeps connected
body groups together. Saved-content recovery retains these fields and remaps
source coordinates on each continuation. Existing plain table JSON is unchanged.
See [the contract and examples](../docs/GENERATED-LAYOUTS.md).

After pulling, run `Lectern/scripts/test-layouts.sh` from the repository root.
It runs focused regressions and writes an offline deck, SVGs, diagnostics and a
saved-content snapshot without model calls. Append a caller `.potx` or `design.md`
after the output directory to test your typography. In the app, use Library Lab →
**Generated layouts and advanced tables** for 4:3 and 16:9 examples.
