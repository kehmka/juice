# Juice Package Roadmap

The canonical catalog of Juice packages — shipped and planned — with the
boundaries and rules that keep the family coherent. Each package is a foundation
bloc that owns exactly one domain.

## Design invariants

1. **One domain per bloc.** Each bloc owns a single "truth," with an explicit
   *does-not-own* so domains never overlap.
2. **Substrate vs. features.** `juice` (core) and `juice_storage` (local truth)
   are substrate — any bloc may depend on them directly. **Two *feature* blocs
   never depend on each other**; a pairing of two feature domains becomes a
   **glue package**.
3. **Vendor seams at the edge.** Anything touching a platform/SDK exposes a
   provider interface (the `AuthProvider` pattern) so the bloc never marries a
   vendor.
4. **Standard shape.** `FeatureBloc<FeatureState>`, immutable state + `copyWith`,
   events in → state out, use cases, intent-named rebuild groups, proper
   `close()`, singleflight where concurrency bites.

## Glue packages

A glue package wires two (or more) feature domains together — adapters only, no
new domain truth. Examples in code: see `juice_auth_network`.

**Naming (locked):** `juice_<provider>_<consumer>` — the bloc whose state is
*consumed*, then the consumer. `juice_auth_network` = AuthBloc state consumed by
FetchBloc; auth-driven route guards are therefore `juice_auth_routing`.

## Catalog

Legend: ✅ shipped · 📋 planned

### Substrate
| Package | Owns | Status |
|---|---|---|
| `juice` | bloc/event/use-case/scope/`StatelessJuiceWidget` | ✅ |
| `juice_storage` | local truth (hive/secure/prefs) | ✅ |

### Foundation services
| Package | Owns | Does NOT own | Status |
|---|---|---|---|
| `juice_network` | remote request/response | local cache substrate | ✅ |
| `juice_routing` | navigation / guards | who the user is | ✅ |
| `juice_auth` | identity / session | the transport | ✅ |

### Ambient signals (small blocs others consume)
| Package | Owns | Does NOT own | Status |
|---|---|---|---|
| `juice_connectivity` | reachability / online-offline | making requests | ✅ |
| `juice_lifecycle` | app foreground/background/resume | navigation, sessions | ✅ |
| `juice_power` | charging state / charge level / OS power saver | when it's acceptable to be expensive | ✅ 0.1.0 |

### Domain services
| Package | Owns | Does NOT own | Status |
|---|---|---|---|
| `juice_permissions` | grant state machine (granted/denied/permanent) | the capability itself | ✅ |
| `juice_notifications` | local + push delivery / inbox | the permission grant | ✅ |
| `juice_location` | geolocation stream | the permission grant | ✅ |
| `juice_media` | camera/picker/upload state | storage of bytes | ✅ |
| `juice_realtime` | persistent WS/SSE streams | one-shot HTTP | ✅ |
| `juice_analytics` | event/screen tracking + consent | the vendor SDK (a sink) | ✅ |
| `juice_paging` | paged/infinite-scroll list state | the transport (a fetcher) | ✅ |
| `juice_observability` | crash capture + breadcrumbs | the vendor SDK (a reporter) | ✅ |
| `juice_llm` | on-device inference lifecycle (model acquire/load/unload, generation + embedding sessions) | prompt/RAG composition, retrieval, the runtime (behind `LlmProvider`) | ✅ 0.4.1 |

### LLM runtime providers (impls of `juice_llm`'s `LlmProvider` seam — never in core)
| Package | Runtime(s) | Deps | Status |
|---|---|---|---|
| `juice_llm` ▸ `EchoLlmProvider` | pure-Dart reference (the zero-dep default) | none | ✅ in core |
| `juice_llm_cloud` | OpenAI · Anthropic · Ollama (HTTP+SSE, **opt-in off-device**) — one shared `HttpSseLlmProvider` base | `http` | 📋 recipe now → promote |
| `juice_llm_llamacpp` | embedded llama.cpp (on-device, GGUF/Metal, no server) | `llama_cpp_dart` | ✅ 0.2.3 |

### Presentation services
| Package | Owns | Does NOT own | Status |
|---|---|---|---|
| `juice_theme` | appearance / dark mode | persistence (uses storage) | ✅ |
| `juice_i18n` | locale + translations | formatting policy | ✅ |
| `juice_forms` | field state + validation | submission transport | ✅ |
| `juice_flags` | resolved flags | the remote fetch (behind a `FlagsSource` seam) | ✅ |

### Glue packages
| Package | Bridges | Status |
|---|---|---|
| `juice_auth_network` | auth → network (token, refresh, cache isolation) | ✅ |
| `juice_auth_routing` | auth → routing guards | ✅ |
| `juice_network_connectivity` | connectivity → network (pause/resume on reachability) | ⏸ deferred |
| `juice_sync` | storage (+ injected transport/online) → offline outbox / mutation queue | ✅ |

> **Deferred: `juice_network_connectivity` — design with `juice_sync`.** It's a
> valid glue (a true state→behavior bridge: ConnectivityBloc online/offline →
> FetchBloc pause/resume), unlike the dropped `flags_network`. But offline-aware
> *reads* (this) and offline *writes* (`juice_sync`) are two halves of one
> problem — building this first would carve the offline boundary before `sync`
> is designed and likely re-cut it. Build it alongside `juice_sync`, or when a
> real app needs offline-aware fetching. Until then, gate requests on
> ConnectivityBloc state in-app.

> **Dropped: `juice_flags_network`.** A remote flag source is a vendor concern
> (LaunchDarkly / Firebase Remote Config / a plain endpoint) behind
> `juice_flags`'s `FlagsSource` seam — a provider impl, not a bridge between two
> bloc states. If flags ever need to ride `juice_network`'s `FetchBloc`
> transport specifically, *that* would justify a glue package — build it then,
> with a real consumer. Not speculatively.

> Permission→capability wiring is **not** a glue package. It's uniform and
> mechanical (watch one grant, set one flag), so it uses a generic
> `PermissionBinding` helper exported from `juice_permissions`. Capability blocs
> (notifications/location/media) expose a neutral `setPermissionStatus`; the user
> wires `PermissionBinding(permissions, JuicePermission.x, onStatus: …)`.

## Locked architectural decisions (2026-05-28)

1. **Permissions is a shared bloc.** `juice_permissions` owns grant state;
   capability blocs (location/media/notifications) react to it via a generic
   `PermissionBinding` helper (exported from `juice_permissions`), **not**
   per-capability glue packages — the wiring is uniform, so a callback helper
   beats N near-identical packages. (Revised 2026-05-28.)
2. **Sync is a feature bloc on substrate + seams (revised 2026-05-28, at build).**
   `juice_sync` owns real domain truth (the durable outbox + partitioned-FIFO
   flush state machine), so it is **not** glue. It depends only on `juice` +
   `juice_storage` (substrate) and takes the *transport* (`MutationExecutor`) and
   *online trigger* (`onlineSignal: Stream<bool>`) as **injected seams** — never
   depending on `juice_network`/`juice_connectivity` (features). The original
   "sync = glue over network+storage+connectivity" framing was wrong: a feature
   bloc can't be a feature-bloc dependency hub. This is the outbox
   `juice_network`'s SPEC deferred.
3. **Ambient signals are their own packages.** `juice_connectivity` /
   `juice_lifecycle` stay separate (single responsibility; sync, realtime, and
   network-offline all consume connectivity) rather than folding into network.
4. **Every *bespoke* cross-cutting pair is a glue package.** Rich, one-off
   integrations (auth↔network, auth↔routing) get a glue package. **Uniform,
   mechanical** bindings (permission→capability) instead use a generic helper
   (`PermissionBinding`) — minting near-identical packages is sprawl, not
   coherence. (Refined 2026-05-28.)
5. **Responsiveness is not a package — use Flutter built-ins.** Breakpoints /
   size classes / adaptive layout are already covered reactively by `MediaQuery`
   + `LayoutBuilder`. A `juice_layout` bloc would only add value for app-wide
   canonical breakpoints, context-free size-class reads, and class-change (vs
   per-pixel) rebuilds — not enough to justify shadowing the framework. It is
   **not** theming (`juice_theme` owns appearance only), but it is intentionally
   left to Flutter. Revisit only if a concrete need for non-widget-tree
   size-class reads appears. (Decided 2026-05-28.)

6. **`juice_llm` is a feature bloc on substrate + injected seams (decided
   2026-06-11).** On-device LLM inference is real domain truth — a model
   lifecycle state machine (absent → downloading → loading → ready →
   generating/streaming → cancelled/unloaded) plus generation/embedding session
   state — exactly the shape a JuiceBloc owns. The *runtime* (llama.cpp,
   MediaPipe LLM Inference, a remote OpenAI-compatible endpoint) sits behind an
   **`LlmProvider` vendor seam** (the `AuthProvider` pattern); model
   *acquisition* (GB-scale resumable download + checksum) is behind a
   **`ModelSource` seam** — a provider concern like `FlagsSource`, **not** a
   glue package onto `juice_network` (same reasoning that dropped
   `juice_flags_network`; revisit only if a real consumer needs models riding
   `FetchBloc` specifically). The bloc does **not** own prompts, RAG
   composition, or retrieval — those are app-side (or future glue) so the
   package never grows an opinion about what the model is *for*. Scope doc:
   `packages/juice_llm/SPEC.md`. Reference app: Glean's "Almanac" (on-device,
   private — the journal never leaves the device).

7. **LLM runtimes live outside core, packaged by *dependency weight* — locked
   2026-06-11.** `juice_llm` core ships only the seam + the zero-dep
   `EchoLlmProvider` (the `StaticFlagsSource` convention). Every real runtime is
   an `LlmProvider` impl that lives outside core, split on one axis:
   - **Pure-HTTP runtimes → one shared package `juice_llm_cloud`** (OpenAI,
     Anthropic, Ollama, future Gemini/Mistral…), over a common
     `HttpSseLlmProvider` base. *One* package, not per-vendor: they carry no
     vendor SDKs (raw HTTP), are byte-identical across adopters, and a new API
     is a new class not a new package. A vendor's breaking API change is
     absorbed inside the package. (Kevin chose the single shared package over
     per-vendor isolation.)
   - **Native runtimes → their own package** (`juice_llm_llamacpp`) — forced by
     native build assets; can't be a recipe or live in core. See
     `packages/juice_llm/doc/FFI_APPROACH.md`.

   **Cloud is opt-in and off-device** — providers that leave the device are a
   deliberate choice, never a default (juice_llm's identity is private/on-
   device). **Sequencing:** providers live as `example/` recipes until
   dogfooded, then promote to the packages above (same path as the
   FlagsSource recipes; don't mint published surface speculatively). **Before
   1.0:** design **tool / function calling** — it extends `LlmRequest`
   (tool defs) and `LlmChunk` (a tool-call variant), the one change most likely
   to reshape the seam; committing 1.0 without it would force a 2.0. Integration
   matrix + layout: `packages/juice_llm/doc/PROVIDERS.md`.

## Build order

**Phase 1 — signals + shared deps:** `juice_connectivity`, `juice_permissions`,
`juice_lifecycle`. ✅ **Complete.**

**Phase 2 — breadth wins:** `juice_theme`, `juice_i18n`, `juice_auth_routing`
(glue; both base blocs already exist). ✅ **Complete.**

**Phase 3 — capability tier:** `juice_notifications`, `juice_location`,
`juice_media` (each exposes `setPermissionStatus`, wired via `PermissionBinding`),
`juice_forms`, `juice_flags` (`FlagsSource` seam + local default; no network glue).

> `juice_forms` post-0.1 under consideration: first-class named field groups
> (single group rebuild key, group-level validity/reset) and an optional nested
> submit shape. v0.1 supports grouped sections by composing field rebuild groups.

**Phase 4 — hard / realtime:** `juice_network_connectivity`, `juice_realtime`,
then `juice_sync` last (concurrency / conflict resolution; needs connectivity +
storage + network mature).

**Phase 5 — intelligence:** `juice_llm` (SPEC drafted 2026-06-11), built in
dogfood lockstep with Glean's Almanac phases: **A** text synthesis over the
user's own entries (llama.cpp/GGUF on macOS — proves seam, bloc, streaming,
model lifecycle), **B** embeddings → semantic search, **C** RAG'd place context
(retrieval is app-side; the bloc only generates), **D** multimodal vision.
Primary model: **Gemma 4 E2B** (2026-03-31, Apache 2.0, natively multimodal,
QAT on-device variants) — one model carries A and D. Each phase is
independently shippable; stopping after A still ships the package story.

## Per-package workflow

Each package follows the path `juice_auth_network` set: scope → SPEC → build
adapters/use-cases with tests → juice-pure example (see the "demonstrate Juice
in full" rule) → analyze + test + dry-run clean → commit → publish → tag
`<package>-v<version>`.

## Versioning & maturity

This family is a **personal toolkit**, not a product seeking adopters. So
`1.0.0` isn't a marketing milestone — it's a promise to *future-you* that the
public API (bloc surface, events, state, seam) won't churn under an app you've
built on it. That promise is earned by **use**, not by a date or a feature
count. Versions graduate through gates, not a schedule:

**`0.1.0` — Reviewed.** Ships here on day one.
- Docs complete (README, CHANGELOG, SPEC, example), tests green, dry-run clean.
- Coherence-audited against the design invariants above.

**`0.2.x` — Maturing.** API still free to break.
- Real friction found and fixed (e.g. an additive `withConfig`, a renamed
  group) lands here while breaking is still cheap.

**`0.9.0` — Dogfooded.**
- Used in at least one real app screen.
- The vendor seam actually swapped once (real impl + a fake/second impl) — proof
  the seam isn't theoretical.
- Any API friction from real use is resolved *before* committing to it.

**`1.0.0` — Committed.**
- One full app shipped on it with no API change needed across a dev cycle.
- No known design debt; the `does-not-own` boundary held under real pressure.
- You're willing to eat a `2.0.0` to ever break it again.

The substrate three (`juice` 1.x, `juice_storage` 1.x, `juice_routing` 1.x)
cleared these gates implicitly — they're used everywhere, which is *why* they're
1.x. Everything else is honestly pre-1.0 until an app proves it.

**The dogfood app exists: Glean** (github.com/kehmka/glean — an offline-first
personal field journal using the full family). Findings flow through its
`DOGFOOD.md` (find → fix in the package → publish → drop the workaround). First
cycle landed: pick sessions + local items (`juice_media` 0.4.0), awaitable
validate/submit (`juice_forms` 0.2.0), and the macOS keychain-entitlement docs
gap (`juice_storage`).

## Concurrency semantics

Juice runs same-type use cases **`concurrent`**ly by default: when an `execute()`
suspends at an `await`, another event of that type can run during the suspension.
`emitUpdate` sets `bloc.state` **synchronously** (`StateManager.emit` →
`_state = state`), so a read-modify-write with no `await` between the read and
the emit is atomic — but a read *before* an await, written after, races.

**Primary mechanism (juice ≥ 1.5.0): per-event `EventConcurrency` modes** on the
`UseCaseBuilder`:

- **`sequential`** — same-type events queue and run one-at-a-time to completion,
  in order. Use for events that mutate shared state; the read-before-await race
  is impossible.
- **`droppable`** — a same-type event arriving while one runs is dropped.
  Use for exclusive flows; replaces a hand-rolled guard flag.
- **`restartable`** (2.0.0) — a same-type event arriving while one runs
  supersedes it and starts at once; the old run is fenced (emissions and
  navigation dropped, bindings cancelled, a `CancellableEvent` cancelled).
  Use for latest-input-wins: search, filter, select, load-by-id. Side
  effects already performed are not rolled back.
- **`concurrent`** (default) — for genuinely independent events; follow the
  read-at-emit discipline above.

Before 1.5.0 the same outcomes were hand-rolled. **Adopted so far:**

- `juice_observability` 0.2.0 — `RecordError`/`AddBreadcrumb` → `sequential`;
  deleted the bloc-side `_breadcrumbs`/`_errorCount` accumulator workaround.
- `juice_media` 0.3.0 — `AcquireMediaEvent` → `droppable`; dropped the
  `state.picking` entry guard.
- `juice_connectivity` 0.2.0 — initialize/check → `droppable`, connectivity
  changes → `sequential`; overlapping-flow tests lock in the behavior.
- `juice_analytics` 0.2.0 — log/screen/user/consent → `sequential`,
  initialize/flush → `droppable`; ordering and coalescing tests lock in the
  behavior.
- `juice_auth` 0.3.0 — initialize/login/logout/refresh/expiry → `droppable`,
  user updates → `sequential`; removed the public refresh completer in favor of
  dispatcher-owned singleflight.
- `juice_flags` 0.2.0 — initialize/refresh → `droppable`, fetched updates,
  failures, and override mutations → `sequential`; gated-source coverage proves
  refresh coalescing.
- `juice_forms` 0.3.0 — initialization → `droppable`; field mutations,
  whole-form validation, submission, and reset → `sequential`; token-guarded
  per-field async validation stays intentionally `concurrent`. A gated handler
  test proves overlapping submissions serialize and both callers complete.
- `juice_i18n` 0.2.0 — initialization → `droppable`; explicit and system
  locale events enter one bloc-owned FIFO because concurrency modes are keyed by
  exact event type. Gated-source coverage proves global request ordering and
  exclusive translation loads.
- `juice_sync` 0.2.0 — initialize → `droppable`; enqueue / retry / discard /
  online-changed → `sequential`; flush stays `concurrent` WITH its single-owner
  guard (the re-run flag is missed-wakeup semantics `droppable` would lose).
  Modes are per exact type, so Retry↔Discard on one id is a documented,
  deferred cross-type window (a bloc-owned FIFO closes it; no consumer yet).
  Gated-store coverage proves all three.
- `juice_theme` 0.2.0 — initialize → `droppable`; mode/toggle/flavor →
  `sequential`, which orders the SAVES (state was already race-free: `commit`
  emits before it awaits) at the cost that a second change's emit waits behind
  the previous save. Gated-persistence coverage pins exactly that.
- **Family complete, 2026-09-16** — the three packages the #22 list called
  "already correct" had only declared the events that NEEDED a non-default
  mode; the rest were bare (= `concurrent`, undeclared). Now every builder in
  every package is explicit: `juice_media` 0.6.0 (init → `droppable`; the
  twelve item/upload/permission mutations → `sequential`, all atomic today —
  declarative), `juice_observability` 0.5.0 (init → `droppable`; setUser /
  setContext / setEnabled → `sequential`; gated-reporter test), `juice_llm`
  0.5.0 (init → `droppable`, gated-source test; evict → `sequential`; cancel
  → `concurrent` EXPLICITLY — its own doc comment prescribed it: it must run
  during the streaming generate, and the sign-off table's `droppable` was
  wrong across requests), and juice core 1.7.2's own `ScopeLifecycleBloc`
  (start → `sequential`; end → `concurrent` with its per-scope singleflight).
- `juice_lifecycle` 0.2.0 — initialization → `droppable`, lifecycle changes →
  `sequential`; burst coverage proves provider order is retained in the
  `previous`/current phase pair.
- `juice_location` 0.2.0 — initialization and one-shot reads → `droppable`,
  tracking/position/permission mutations → `sequential`; gated-source coverage
  proves duplicate in-flight reads are coalesced.
- `juice_network` 0.13.0 — initialization → `droppable`; requests remain
  intentionally `concurrent` under request-key coalescing and the global slot
  limiter; configuration, cancellation, cache, reset, and observability events
  → `sequential`. The 72-test suite locks in coalescing and concurrency limits.
- `juice_notifications` 0.2.0 — initialization → `droppable`; initialization
  and all platform-service mutations enter one cross-event FIFO; tap and
  permission updates → `sequential`. Gated coverage proves schedule/cancel-all
  order across event types.
- `juice_paging` 0.2.0 — initialize, refresh, load-more, and retry →
  `droppable`; delegated refresh/load-more dispatches are awaited. The shared
  loading guard remains for cross-event exclusion, with gated coverage proving
  duplicate load-more coalescing and refresh/load-more non-overlap.
- `juice_permissions` 0.3.0 — initialization/settings → `droppable`, batch
  prompts → `sequential`, independent checks and keyed individual prompts stay
  intentionally `concurrent`. Gated coverage proves both parallel distinct
  permissions and serialized/coalesced exclusive flows.
- `juice_realtime` 0.2.0 — lifecycle/loss flows → `droppable`, sends,
  establishment, and messages → `sequential`; the connect/reconnect shared
  guard remains across event types. Connection epochs reject stale results and
  callbacks; gated coverage proves disconnect and user-connect supersession.
- `juice_routing` 1.3.0 — initialization → `droppable`, reset/pop mutations →
  `sequential`, visibility hooks → `concurrent`; navigation stays intentionally
  `concurrent` so requests can replace its depth-one latest-wins queue. Gated
  coverage proves latest-wins navigation and FIFO reset commands.
- `juice_storage` 2.1.0 — every builder explicitly uses `concurrent`; mutations
  and resource lifecycle enter a bloc-wide FIFO, while read-only queries remain
  genuinely concurrent. Gated coverage proves both overlapping reads and that
  a delete cannot overtake a TTL write and leave stale expiration metadata.

**Deliberately NOT adopted** — the modes are *per-event-type*, but this guard
carries extra logic, so a mode would change behavior:

- `juice_sync` — `droppable` would drop a flush trigger that must still *run* to
  set the `_pendingFlushRequest` re-check (work enqueued mid-flush).

Keep their hand-rolled guards. (The `juice_notifications` `lastTap` sentinel is a
copyWith fix, unrelated to modes.)

### Known edge-case items (0.2.x — surface under dogfooding)

Low-severity concurrency edges, deliberately deferred (not data-loss in normal
flows; require fixing only if an app hits them):

- **`juice_forms`** — `validate()`/`submit()` compute errors from a value
  snapshot; editing a field *during* that async pass can stamp a stale error.
  (Field *values* are read fresh, so no value loss.)
- **`juice_flags`** — a manual `refresh` whose fetch overlaps a live `changes()`
  stream push can apply the older fetch last (last-writer-wrong-order on the
  `_fetched` layer).
- **`juice_sync`** — `close()` during an in-flight flush disposes the store
  between the executor await and the durable delete; add a post-await
  `isClosing` guard when hardening.

## juice_storage — who holds the handles (laid down 2026-11-29)

`juice_storage` 3.0.1 keeps every backend in a process-wide static slot:
one SQLite gateway, one prefs adapter, one secure adapter, one map of Hive
boxes. Each slot's `init` returns what is already there and ignores the
new arguments, and `StorageBloc.close()` releases none of them. So a
second `StorageBloc` in a process is wrong without a word (ISSUES #42,
five cases probed against 3.0.1): it reads and writes the first bloc's
database while its state says `ready`, its migration never runs, its prefs
prefix is ignored, and its cache dies when the first bloc closes. One test
in Amoli passed for months on a closed handle because of it.

No app, example or package in the family builds a second `StorageBloc`
today (nine example apps and Amoli build one each; sibling packages test
against a mock, juice_sync has the one test on a real bloc). The stages
below go from "the second bloc is refused" to "a second bloc is useful",
each behind Kevin's ruling.

**Stage 1 — one holder. Ruled (Kevin, 2026-11-29: "one holder that throws
for now") and BUILT the same day, juice_storage 3.1.0. Not published.**

- One bloc holds storage for the process, claimed by `initialize()`.
- A second bloc's `initialize()` THROWS while the holder is live or still
  closing, and the message names the holder and its database (the shape
  of ISSUES #28). A bloc that was refused may initialize once the holder
  has closed.
- `close()` releases what the holder opened, whatever else fails: the
  SQLite database is closed, the prefs and secure adapters are cleared,
  the slot is freed. The next bloc opens with its own configuration and
  its migration runs.
- An operation on a bloc that is not the holder fails by name. Today it
  reaches the holder's database.
- Every leg of `initialize()` that fails is logged as an error. Today
  only Hive's is; the other three set a status and say nothing.

  Ruled inside this stage (Kevin, 2026-11-29, "yes to all three"):
  1. `close()` also closes the Hive boxes storage opened. They used to
     stay open for the life of the process.
  2. The package's own tests fill the static slots by hand and drive a
     bloc that was never initialized (52 factory calls in 8 files). They
     keep doing so through a test-only door, `holdForTesting()`, which
     stage 3 retires.
  3. The release is 3.1.0 with a behaviour-change note, shipped with the
     core release that carries ISSUES #27 and #28. That release is juice
     2.2.0 (versioned 2026-12-02, not published).

  As built: the slot and its rules are `lib/src/storage_holder.dart`; the
  check sits in the base class of every mutation and at the top of the
  five reads; the refusal is a `StorageException` of type `notInitialized`
  (no new enum value, which would have broken a consumer's exhaustive
  switch). The five probed cases are tests
  (`test/storage_holder_test.dart`, on a real SQLite file and real Hive
  boxes), each change proved by a mutant that fails them.

  Amoli's suite against it (2026-11-29, a scratch clone of its HEAD):
  3399 passed, 23 failed, every one of them a refused `initialize()` in
  five test files that open a bloc and never close the last one
  (`ingest_trigger`, `review_burst`, `curiosity_large_text`, `almanac`,
  `search`). The app builds one bloc and is not affected. Those five
  files were fixed in Amoli on 2026-12-02: each closes the bloc it opens.
  Its suite on 3.1.0 then ran 3522 passed, 1 failed: an HDR export
  timeout in a file that does not use storage, which passed alone twice.

**Stage 2 — `initialize()` tells the truth. Proposed, not ruled.**

`initialize()` returns normally whatever failed; a caller has to read
`backendStatus` to learn that SQLite never opened. It also opens all four
backends for every app: an app that never touches SQLite still gets a
`juice.db`. The proposal: the configuration says which backends the app
uses; one that is not named is not opened, and an operation on it fails
by name; one that is named and fails to open fails `initialize()`. To
rule: the default for a configuration that names nothing (all four, as
today, keeps 3.x compatible; "only what is named" is a 4.0.0), and
whether Hive's one retry stays as it is. Independent of stage 3.

**Stage 3 — each bloc holds its own handles. Proposed, not ruled. This is
the stage that makes a second database possible.**

The four static slots go away. The gateway and the adapters become the
bloc's own, given through the constructor in tests the way `hiveGateway`
already is, which retires the test-only door from stage 1. In `lib` that
is 30 calls to the factories across seven use-case files; the adapters
are not exported, so nothing public moves. The holder rule narrows from "any live bloc" to "a
live bloc holding the SAME resource": two blocs may be live when they
name different databases, boxes and prefixes.

What the libraries underneath allow (read in their source, 2026-11-29):

| Backend | One per | A second open of the same one |
|---|---|---|
| sqflite | file path | returns the same instance and discards the new version and callbacks; a close closes it for every holder |
| Hive | box name | returns the box already open; a close closes it for every holder |
| SharedPreferences | process | one store; only the key prefix separates two blocs |
| secure storage | options | one keychain; there is no prefix today, so two blocs share every key |

To settle in the design: Hive's directory (one `init` path per process as
used today; a box can be opened at its own path); the cache index, whose
box name is fixed (`_juice_cache_metadata`) and whose keys (`prefs:{key}`)
carry no prefix, so two blocs' expiry entries would collide; `clearAll`,
which must clear only the bloc's own resources; a prefix for secure
storage or a plain statement that it is shared.

**Stage 4 — blocs that share a resource work as one (Kevin's proposal,
2026-11-29). Not planned until something needs it. After stage 3.**

Two blocs naming the same resource with the same configuration attach to
one handle. It takes: a count of attachments (opened by the first, closed
by the last); one mutation queue per resource in place of one per bloc; a
refusal that stays for the same file at a different version or with
different callbacks; and a way for a write through one bloc to rebuild
widgets on the other. A `Reaction` cannot carry that last part: it sees
only the source's state, most writes do not change `StorageState`, and a
reaction ends when its source closes with no word to the destination. The
shared handle has to tell each attached bloc itself, which is the emit
path of about fifteen use cases. Until an app wants two storage blocs on
one database, taking the one bloc from `BlocScope` gives the same thing.

**Beside this roadmap:** `BlocScope.get` handing back a bloc that was
closed directly (seen in passing during the probe, to verify and file
against core); the tests in Amoli that stage 1 turns up are Amoli's work.

## The 2.1 wave — bloc to bloc (built 2026-11-10, published 2026-11-12)

A review of the framework in November 2026 found that Juice's guarantees
stopped at the bloc boundary: inside one bloc an event is owned, ordered,
recorded and testable, and between two blocs the family and the dogfood
app had reached for `stream.listen`, a hand-kept "what was it last time"
field and a `Timer`. Three relay primitives existed and were barely used.
This wave is the answer, built on the `bloc-to-bloc` branch in ten steps,
each behind Kevin's ruling.

**Core, juice 2.1.0** (CHANGELOG has the contracts):

- `Reaction` and `bloc.react` — `becomes`, `changes`, `edge`; a required
  `atAttach` (`skip` or `catchUp`); owned by the destination; a hop bound
  of 8 that refuses loudly; the cause carried into the telemetry of the
  run a reaction starts.
- `bloc.waitFor(predicate, timeout:)` — await a state, every exit loud.
- `sendAfter` / `cancelSend` — a delayed send the bloc owns; a key makes
  it a debounce.
- `EventConcurrency.singleflight` with `joinKey:` — a second caller joins
  the running event and gets its outcome.
- `juiceFlowTest` — several blocs in one test, idle known from the core
  and not guessed with a sleep; `virtualTime: true` and `flow.elapse` for
  anything with a timer.
- `StateRelay`, `StatusRelay` and `EventSubscription` are deprecated for
  `Reaction` and go in 3.0.0. Guide:
  `doc/guides/moving-from-relays-to-reactions.md`. `AGENTS.md` §4e teaches
  the whole of it.

**Family.** Six events return typed results (`sendForResult`): forms
validate and submit, permissions request and request-all, auth refresh,
paging refresh. Three of them are `singleflight`. Five one-shot timers
are keyed `sendAfter` calls and three periodic timers are bound streams
(connectivity, forms, auth, realtime, sync; power, storage, sync). One
`Timer` is left in a family bloc: juice_llm's stream throttle, which is a
throttle and not a delayed send. `AuthBlocRefreshStrategy` is one
`sendForResult`. Ruled and left as they are: `AuthBlocRoutingBridge` and
`PermissionBinding`.

**One consequence of a fix, caught before it shipped** (ISSUES #29):
routing now guards the initial path, and the AuthBloc guards read a
session still being restored as "signed out" — a signed-in user's cold
start landed on the login page. The three guards in juice_auth_routing
wait for the answer (`waitFor`, a `restoreTimeout` of 10 seconds by
default) and refuse the navigation loudly if it does not come; none
falls back to "signed out".

**Six defects in published packages, fixed** (ISSUES #24): the auth
login cooldown that never cleared; the auth_network refresh that waited
out 30 seconds; the sync flush that burned attempts while offline; the
routing initial path that ran no guards, and `returnTo` that was dropped;
network's ignored `maxCacheSize` and its cache key shared across
credentials.

**The gate was Amoli.** On a branch against this checkout: its fifteen
relays are reactions; its coordinator class is deleted, each job moved to
the bloc that owns it (Kevin: "remove coordinator completely" — the
review had proposed a coordinator bloc, and the port showed that most of
what a coordinator does is one bloc's own work); fourteen copies of a
model-ready wait are one `waitFor`; nine screen debounce timers are
keyed `sendAfter`; the one screen that had no bloc has one. 2,848 tests.
No raw `stream.listen` remains between two blocs there.

**Benchmarks** (`benchmarks/RESULTS.md` §18, Mac, drift toolchain): 2.1.0
costs what 2.0.0 cost — 0.72 µs a release-default send, 0.99 with every
telemetry record built. The run found one regression first: three fields
added to `JuiceTelemetry` tripled the cost of building an entry, and a
bisect showed a thirtieth stored field alone does it. The entry stores
25 now, with the facts only a few kinds carry held beside it, and
`test/bloc/telemetry_record_shape_test.dart` fails past 29. Why the step
exists is not established. **Rule: time the breakdown before adding a
stored field to the entry.**

**Versions, accepted by Kevin 2026-11-10** — juice 2.1.0; forms,
permissions and auth 0.5.0; paging 0.4.0; network 0.15.0; routing 2.1.0;
sync, connectivity and realtime 0.3.1; power 0.2.1; storage 3.0.1;
auth_network and auth_routing 0.3.0; observability 0.6.1 — and
juice_auth_routing **0.2.1** for apps on the 0.2 line (the review of
2026-11-11: routing 2.1.0 would otherwise reach them, guarding the initial
path, with the guards that read a session still restoring as "signed out").
Nine packages require `juice ^2.1.0` (the ones whose code uses the new API);
five more are republished on `^2.0.0` (network, routing, power, storage,
observability); the remaining ten published packages are untouched and are
not republished.

**Published 2026-11-12** (PR #5, CI green on the pinned 3.47.5
toolchain with the lint gate; the DevTools extension bundle rebuilt on
3.47.5; a dry run per package). Fifteen packages, each level after the
previous was indexed: juice; then storage, routing, observability,
connectivity, forms, paging, permissions, power, realtime; then auth,
network, sync; then auth_network and auth_routing 0.3.0. auth_routing
**0.2.1** followed on 2026-11-25 from its `juice_auth_routing-0.2.x`
branch (cut from the 0.2.0 tag): for those thirteen days an app on
auth_routing 0.2.0 resolved routing 2.1.0 and had the cold-start bug of
ISSUES #29. Every release is tagged `<pkg>-v<ver>`. Still not taken: the
clock-pinned phone benchmark for 2.1.0 (`benchmarks/RESULTS.md` §18).

**The review before publishing (2026-11-11).** Five independent reviewers
— core, the test harness, the family, the Amoli port, the docs — found
what the suites had not; each finding was reproduced before it was fixed
(ISSUES #36–#40):

- core: per-send state kept per instance (a reused event answered by an
  old singleflight flight; charged an old reaction chain's depth), and a
  close that one throwing hook could stop;
- the harness: three false greens (errors counted once per object for the
  whole flow; leftover virtual timers dropped; work set off after the body
  or during the close unseen), a hang the stuck rule missed, and global
  state a timed-out flow left to the next test;
- auth: a restore whose cleanup failed left the session `unknown` for
  ever — every guarded route, the login page included, refused — and a
  refused start showed the loading page for ever; the release order
  above;
- `sendForResult`'s 30-second default against waits on a person (the
  permission prompt, Amoli's photo picker);
- about twenty statements in the docs that would have frozen into the
  archives.

**Not in this wave, in the order the review ranked them:**

1. Lanes and per-key concurrency. Queues are per event type; the family
   has built a cross-type FIFO tail by hand four times and a flag three
   more (the review's count). `debounce:` / `throttle:` as a builder
   property was the review's proposal for timing; `sendAfter` is what was
   built, and it covered every debounce, backoff and delay the family and
   Amoli had. It does not express a throttle: juice_llm's is still a
   `Timer`.
2. Composition: `whenReady` (item L), a test `override`,
   dependency-ordered teardown. (The silent re-register, ISSUES #28, is
   fixed on main since 2026-11-25: replaced while no instance is live,
   refused while one is.)
3. A configured-bloc base for init-once-with-config and memoised close,
   which the family's blocs each implement by hand.
4. The family's own tests onto `juiceFlowTest` and the cards with them
   (ISSUES #30).
5. Lint rules the doctrine implies and nothing checks: a
   `StreamSubscription` or `Timer` field on a bloc, a raw `stream.listen`
   on another bloc, a sleep in a test.
6. DevTools: the causal chain a reaction now records, instance identity,
   export. State hydration (E) and per-event status (H) as specified.
7. 3.0.0 removes the three deprecated primitives.

## Tier 2 — capability (2026-09-28, in progress)

- **Benchmarks ✅ (through 2026-09-29)** — `benchmarks/` (outside
  `packages/**`; bloc and Riverpod pinned there only); `RESULTS.md` opens
  with "Where it stands" (one row per claim, machine, section, caveat);
  the deterministic rebuild-count tests run in CI. Rebuild counts: every
  idiomatic form builds 1 widget/update; Juice groups AND Riverpod's
  provider-per-cell family do it with 0 selector calls (BlocSelector /
  JuiceSelector 100, Riverpod select 101). Frame cost: groups tie every
  selector form AND Riverpod's family form (family vs groups: cells 8%
  Mac / 2% pinned phone; wide 16% one way on the Mac, 9% the other way on
  the phone, both ties normalized — a tie band, no winner). Dispatch: Juice ~3×
  bloc per event on desktops, 2.6× phone, ~1.5× with the chatter not
  built — the DEFAULT in release from juice 1.10.0 (a logger declares what
  it keeps, `LevelAwareJuiceLogger`; the default logger keeps nothing in
  release; `JuiceLoggerConfig.minLevel` is the global floor; saves about a
  third — measured, §9 and §13). Breakdown: telemetry context ~40%, async executor ~25%,
  fresh instance ~6%. The burst-slower-than-sequential number is the
  20,000-deep in-flight chain (Dart microtask depth + GC), not the
  per-event path (§12). Two telemetry costs found and fixed in 1.9.1
  (default-logger dispatch 12.54 → 6.50 µs). Harness: median + range +
  ties, TOOLCHAIN pin (3.47.5; every Mac/phone number so far is a drift
  run), clock probe + pin on phones. Open: Linux rerun on the pinned
  toolchain (regenerates §2–§4); whether the
  dispatch burst shape keeps n = 20,000 (measures Dart's depth cost) or
  reports a realistic in-flight depth — a harness rule, Kevin's call.
- Next: E (state hydration), F (`bindStream`) then `restartable`, I
  (DevTools rebuild inspector + state diff).

## Tier 1 — tooling and re-derived mechanisms (2026-09-26)  ✅ folded into juice 1.9.0

Rows B, C and G of the comparison table below, plus correction 2 (one way to
await an event's value):

- **Result events in core** — `ResultEvent` + `sendForResult` /
  `sendAndWaitResult` / `OperationResult` promoted from juice_storage
  (2.3.0 builds on them). Stricter: dropped/silent events fail loud instead
  of timing out. Not migrated, deliberately: juice_permissions'
  `requestsInFlight` (a singleflight coalescer, a different pattern) and
  juice_forms' optional `completion` completers (would change its API).
- **G · `juiceTest`** — declarative bloc tests, no sleeps, close before
  assert, per-emission group snapshots, use-case-error and in-flight-at-
  close checks. Gate met on juice_theme: its behavior tests lost every
  `settle()` and now assert groups.
- **B · juice_lint 0.2.0 on `analysis_server_plugin`** — the three rules
  ported (+ an insert-`final` quick fix), the five canary apps on the
  top-level `plugins:` form, custom_lint gone. **Finding: Flutter 3.47's
  `flutter analyze` still shows no plugin diagnostics** — its LSP client
  exits on the server's first "analysis done", before plugin results land
  (verified with `--protocol-traffic-log` and flutter_tools source). `dart
  analyze` reports them; `melos run lint:juice` now uses it.
- **C · new rules** — shipped on by default: `juice_send_in_build`,
  `juice_lease_in_build`, `juice_stale_read_across_await` (conservative
  heuristic, documented escape). Opt-in: `juice_missing_concurrency_mode` —
  precise, but 126 builders in examples/tests/core internals omit a mode,
  so the family-wide "every builder declares its mode" held only for domain
  `lib/`. Dropped: `juice_nullable_copywith_sentinel` — 13 hits, mostly
  set-once fields; no static rule tells them from clearable ones.
  Zero false positives on real family code for the shipped rules.

CI runs `melos run lint:juice` as its last step (Kevin's call, 2026-09-27).
Open from it: declare modes at the 126 sites and turn the concurrency rule
on?

## Tier 0 — robustness (2026-09-26)  ✅ juice 1.9.0

From the post-1.8.1 review: the design was ahead of the ecosystem, the
verification behind it. Five items, all shipped in juice 1.9.0 (+ juice_sync
0.2.1, juice_network 0.13.1 earlier):

1. **Close fence** — emits after close are dropped + logged
   (`emission_after_close`); events refused from the start of close
   (`isClosing`, monotonic); memoized close; retry abandons a closed bloc.
2. **Lifecycle can't wedge** — leases bound to their instance; a throwing
   close() clears its entry and fails (not hangs) FeatureScope.end(); wiring
   inside the telemetry span.
3. **`UseCaseBuilder.typed`** — event/use-case mismatch is a compile error;
   wrong bloc fails at construction.
4. **Coverage 55.8% → 94.4%, gated at 90% in CI** (`tool/coverage_check.sh`).
   The new tests found ten more bugs (scope switch, JuiceAsyncBuilder ×3,
   aviator error leak, inline navigation emit, CancellableEvent equality,
   TimeoutSupport timer) — all fixed and pinned.
5. **Web/WASM** — `logger/web.dart` re-export; pana 160/160.

Open from it: the vendored `Bloc<Event, State>` base (`bloc.dart`,
`emitter.dart`, `bloc_support.dart`, `bloc_base.dart`,
`global_bloc_resolver.dart`) — exported, unused, excluded from the gate;
deprecate or remove in 2.0.0. Relay setup errors (StateRelay/StatusRelay
init against an unregistered or closed bloc) surface only as uncaught zone
errors — decide whether that is fail-loud enough.

## The 2.0 docket (2026-09-29)

**Premise (Kevin, 2026-09-29):** Juice has no installed base today, so
"wait for a consumer" gates never open and protect nobody. This is the
cheapest moment the project will ever have to make breaking changes, and
every 1.x release that ships makes the eventual 2.0 dearer. The goal is
the best product for whoever comes later, not compatibility with people
who are not here. So: the breaking set goes out TOGETHER as juice 2.0.0,
once, with the non-breaking piece (item A) shipping first in 1.10.0.

**The true cost of 2.0 is the cascade, not the code:** every family
package pins `juice: ^1.x`. A 2.0 core means a bump-and-publish wave
across all 25 packages (constraint-only for most; sync/theme/media/obs
/llm carry code that touches the changed surfaces). Budget it as one
release day after the core is green, in dependency order, through the
hygiene gate below. pub.dev is permanent: nothing publishes until the
whole set is green locally AND in CI on the pinned toolchain.

Each item below states what changes, why it is right for a future user,
the design question only Kevin can rule on, and its gate. Nothing is
built before its ruling. Items are ordered by dependency, not priority.

### 1.10.0 first — non-breaking

**A · Telemetry cost follows the consumer.  ✅ BUILT 2026-09-29, published** (juice 1.10.0 `LevelAwareJuiceLogger`; observability 0.5.1 listener gate; release gate met — unconfigured send 1.82 µs = knob-on 1.82 µs, RESULTS §13). As specified: today the framework builds
every span pair and emission entry unless the global
`JuiceLoggerConfig.minLevel` says otherwise — and the default logger's
own filter (`logger`'s `DevelopmentFilter`: an `assert`, so it logs
NOTHING in release or profile) throws all of it away. Change: a logger
may declare the lowest level it consumes; `JuiceLoggerConfig.logs()`
consults the configured logger before the global knob; the global knob
stays as the override. `DefaultJuiceLogger` declares "all in debug,
nothing below warning otherwise" — exactly what its filter already does,
so no unconfigured app loses a printed line and every unconfigured
release build gets the knob's third for free. `DevtoolsJuiceLogger`
declares `all` only while a panel is attached (the obs 0.5.1 listener
gate, expressed the same way). A custom logger receives exactly what it
declares. Non-breaking: an optional interface, not a new abstract member
(classes `implements JuiceLogger` must not break).
— *Design question:* name and shape (an interface `LevelAwareLogger { Level
get minLevel; }` vs a `Level minLevel` getter with a default on a base
class). Profile mode: follows the filter (nothing), state it in the doc.
— *Gate:* telemetry_level tests extended (default logger: debug all /
release warning; custom logger's declaration honoured; global override
wins); breakdown row "fresh, default logger, release" equals the knob-on
row. Then publish 1.10.0.

### 2.0.0 — the breaking set

**B · `concurrency` becomes REQUIRED on `UseCaseBuilder` / `.typed`.** *Step 1 (the sweep) DONE 2026-10-07 on main, non-breaking: 121 example sites ruled (`doc/CONCURRENCY_RULINGS_2026_09.md`, signed), 60 core sites `concurrent`, 25 doc snippets, rule ON in the five canary apps, lint gate green. Finding: 8 example sites are "latest input wins" — the consumers `restartable` (#3) was waiting for. Step 2 DONE 2026-10-07 on `v2`: `concurrency:` required on all five constructors; the lint rule retired (the compiler enforces it); the five canary apps and the lint example no longer enable it; fixtures updated.*
A declared mode is doctrine (this file, "Concurrency semantics"); a
default is a decision nobody made. Today the lint rule
`juice_missing_concurrency_mode` is off by default and the family itself
has bare sites (126 by the 09-27 audit; 237 grep hits in lib/ today —
recount at start). Making the parameter required removes the need for
the lint rule in core code and makes the omission a compile error for
every future user. The family's own sites get declared in the same
change (each one a ruling: the 09-15 table method — concurrent /
sequential / droppable per event, reasons written down).
— *Design question:* required parameter (compile error, the honest
form) vs lint-on-by-default (softer, still a warning someone can
ignore). Recommendation: required. `StatefulUseCaseBuilder` and
`RelayUseCaseBuilder` (removed, see D) follow.
— *Gate:* `melos run lint:juice` reports zero missing modes across 28
packages with the rule ON (proves the sweep) BEFORE the parameter
becomes required (proves the compiler agrees); every mode ruling in the
commit message.

**C ✅ BUILT 2026-10-07 on `v2`** (send/dispatch/mode wrappers return the future through; the no-handler error stays a failed future — Kevin's ruling; five pins in `test/bloc/hop_depth_test.dart`; Mac: knob-on send 1.74 → 1.60 µs, 20k-burst 3.76 → 2.82 µs; RESULTS §14). Original: **Collapse the send hop depth** (tee-up N, pulled forward: the
ordering risk lives in consumer code, and there is none). `send` and
`dispatch` return the future through; the executor's await is the one
structural await. 4 hops → 2; ~0.2 µs of a 1.1–1.8 µs send; the burst
depth cost halves (RESULTS §12).
— *Design question:* error timing for an UN-awaited send. Today "no
handler" and "bloc closed" surface asynchronously (an `async` function
turns a throw into a failed future). Options: keep that (wrap the throw
in `Future.error` — same contract, fewer hops) or let it throw
synchronously (louder, a behaviour change). Recommendation: keep async —
a caller who does not await should not get a synchronous exception from
a fire-and-forget send.
— *Gate:* three pins (un-awaited error stays async; sequential queue
order holds; span pair closes on success AND error) + the breakdown's
hop and send rows show the drop.

**D ✅ BUILT 2026-10-07 on `v2`** (no `fix_data.yaml` — pre-wave review ruling 2026-10-13: a 1.x `UpdateEvent(newState:)` must fail to compile, never become a silent no-op; the docs show the migration). Original: **Remove the deprecated members** — `UpdateEvent.newState` (state
changes go through a use case; the parameter bypasses the pattern) and
`RelayUseCaseBuilder` (replaced by `StateRelay` / `StatusRelay`). Both
say "removed in v2.0.0" in their annotations. Tee-up D (`fix_data.yaml`)
ships in 1.10.0 FIRST so the IDE migrates the two before they disappear.
— *Design question:* none — the removal list is these two (the earlier
"three" counted the constructor parameter and its field separately).
— *Gate:* `dart analyze` clean across the family with both gone; the
examples compile; CHANGELOG names both.

**E ✅ BUILT 2026-10-07 on `v2`** (five files gone; the three interfaces `JuiceBloc` implements kept in `bloc_interfaces.dart`; coverage exclusions dropped; dependency.md's legacy section replaced — its Modular/custom-resolver examples rewritten for 2.0 in the pre-wave review — resolvers passed explicitly). Original: **Delete the vendored `Bloc<Event, State>` base** — `bloc.dart`,
`emitter.dart`, `bloc_support.dart`, `bloc_base.dart`,
`global_bloc_resolver.dart`: exported, unused, excluded from the coverage
gate. No package or example outside core imports them (verified
2026-09-29). Dead public surface is a maintenance promise the project
cannot keep and a source of confusion for a reader who finds two `Bloc`s.
— *Design question:* delete vs deprecate-then-delete. With no installed
base, deprecation protects nobody. Recommendation: delete.
— *Gate:* the exports gone, `pana` still 160/160, coverage gate
unchanged or up.

**F · `JuiceExceptionWidget` in release.** Today every build renders the
exception text and the full stack trace in the tree, with a
copy-to-clipboard button — three call sites in core (widget_support,
JuiceBuilder ×2). A store build showing a stack trace to an end user is
the wrong product. Change: in release, render a neutral error surface and
log the error (loud in the log, quiet on screen); keep the diagnostic
widget in debug/profile.
— *Design question:* one override seam (a single configurable error
builder — `JuiceUiConfig.errorBuilder`, or a parameter on the builders)
or none (the two built-in renderings only). Doctrine says one knob per
purpose; a seam lets an app brand its error surface without forking the
widget. Recommendation: one seam, default = debug diagnostic / release
neutral.
— *Gate:* widget tests for both modes; the seam exercised once in an
example app.

**G ✅ BUILT 2026-10-07 on `v2`** (both relays call `_initialize()` in the constructor; three tests re-pinned to `throwsA(StateError)`). Original: **Relay setup errors fail loud.** `StateRelay` / `StatusRelay`
initialised against an unregistered or closed bloc surface only as
uncaught zone errors today (found in the Tier 0 review). A misconfigured
relay should throw at registration, where the developer is looking, with
the bloc and relay named.
— *Design question:* throw (recommended) vs log-and-continue with the
relay inert. Doctrine: fail loudly.
— *Gate:* a test per case (unregistered, closed) pinning the throw and
its message.

**H ✅ BUILT 2026-10-07 on `v2`** (`JuiceAsyncBuilder.streamKey` + `SubscriptionKey(blocs, groups, key)` on all six forms; gate 11 → 1 listens; parent-rebuild benchmark scenario `benchmarks/lib/scenarios/parent.dart` — before: 2,366 µs [2,256–2,374] per parent rebuild of 1,000 leaves on the Mac; the after number is taken at publish time, with the rest of the benchmarks — Kevin 2026-10-07: benchmarks run before publishing, not per step). Original: **Stop re-subscribing on every parent rebuild** (tee-up J). Every
Juice widget form builds its filtered stream inside `build`, so a
parent rebuild cancels and re-listens. Behavioural, not API-breaking,
but it changes listen ordering, so it rides with 2.0 rather than a patch.
— *Design question:* none beyond "do it".
— *Gate:* a widget test counting `listen()` across N parent rebuilds
(N+1 today → 1); a parent-rebuild frame scenario in `benchmarks/` to
price it before/after.

**I ✅ DONE 2026-10-07 on `v2` — documented (Kevin's ruling: a hot restart is seconds, the registry stays simple): AGENTS §5 gotcha 10.** Original: **Re-registration on hot reload.** Builders register once at
construction, so a NEW `UseCaseBuilder` needs a hot restart (AGENTS
gotcha, from the ecosystem comparison). Decide whether 2.0 supports
re-registration or documents the restart.
— *Design question:* support (a `reassemble` hook that re-runs the
builder list — complexity in the registry) vs document. Recommendation:
document; a hot restart is seconds and the registry stays simple.
— *Gate:* if documented, the AGENTS line and the skill sync; if
supported, a test that a builder added after construction dispatches.

### Coverage to 99 (Kevin, 2026-10-07)

DONE on `v2`: CI gate 90 → 99 (`tool/coverage_check.sh 99`). Dead surface
was deleted rather than tested; the lines left uncovered are unreachable by
construction and stay in the count.

### Pre-wave review (Kevin, 2026-10-13)

"Before the family wave, do another thorough review. Make sure all juice
principles are followed without exception. Make sure code is precise and
clean." Three independent reviews (doctrine, adversarial correctness,
precision); every finding fixed on `v2` in batches — correctness (pinned in
`test/bloc/precision_review_test.dart`), dead code and naming, docs, tests,
benchmarks — one commit each, every added rule named in its commit message
and in the CHANGELOG for veto. Rulings that need Kevin's eye: `sendAndWait`
fails loud instead of timing out; `EventSubscription` initialises
synchronously (two blocs cannot subscribe to each other); `Stateful` +
`restartable` refused; no `fix_data.yaml`; a relay cannot be built inside
its own bloc's constructor (the notes example's moved to `main.dart`).

### Performance before the wave (Kevin, 2026-10-13: "we need to get faster")

Done on `main` (the `perf` branch, merged). A same-session bisect found
the review batches had cost 0.35 µs per send; the breakdown's isolating
rows found why: `Type.toString()` is 0.27 µs and a send made it four
times. Two commits: (1) no type names or stopwatch below the telemetry
floor, a `Map<Type, String>` memo above it, the emitter without factory
closures, the widgets' group filter allocation-free; (2) **the typed
telemetry record** — `JuiceLogger.record(JuiceTelemetry)`, a closed
vocabulary (41 kinds after the review), one allocation per entry,
`toMap()` for the old wire shape (BREAKING for every logger implementation; `doc/guides/upgrading-to-2.0.md`,
`packages/juice/doc/TELEMETRY.md`). Then the full run on the Mac and the
clock-pinned iPhone 17 Pro Max (RESULTS §15–§17, drift toolchain 3.44.4
against the 3.47.5 pin — the pinned Linux run still needs a pinned
machine): the sequential release-default send is 0.73 µs on the Mac and
0.63 on the phone (the last recorded befores, 3.12 / 1.93, predate the
1.10.0 knob), under bloc's 1.04 / 1.03 on the same runs and a tie with
bloc with every record built; bloc leads in burst; Riverpod's synchronous
notifier (0.42 / 0.41) is the floor for a design with no event queue;
the tuned Juice and Riverpod forms tie per frame and bloc's BlocSelector
trails them on both machines; the parent-rebuild scenario's first numbers
(Mac 2,366 → 1,962, phone 1,089). The comparison is stated in the root and
core READMEs, benchmarks/README and the upgrade guide. What remains in a
send is the shape of the design: two awaited async frames, the status
object, the broadcast add.

### Not in 2.0, on purpose

`lease linger` (K), `whenReady` (L), `progress` (H): additive, can ride
any minor. Pub package-skills (A), mason brick (M): tooling, not core.
(`restartable` and `bindStream` were pulled INTO 2.0 and are built on
`v2`.)

### Family wave (built 2026-10-13, published 2026-10-15)

**Published 2026-10-15 (Kevin: "publish the wave in order and tag as you
go"):** juice 2.0.0 first; then storage 3.0.0, routing 2.0.0, observability
0.6.0 (extension bundle rebuilt and validated), analytics, connectivity,
flags, forms, lifecycle, llm, location, media, notifications, paging,
permissions, power, realtime; then auth 0.4.0, network 0.14.0, i18n, sync,
theme; then auth_network and auth_routing 0.2.0 — each level after the
previous was indexed. All 24 tagged `<pkg>-v<ver>` at `0ded801` and the tags
pushed. Gates before: Amoli dogfood clean on the 17, CI green on the pinned
3.47.5 toolchain including the lint gate. The 40 retroactive tags for older
publishes remain local until reviewed.

Kevin: "start the family wave." Every package's versions, constraints and
notes are in `doc/guides/upgrading-to-2.0.md` ("The family wave" table)
and each package's CHANGELOG (dated 2026-10-14).

- 21 packages bumped to require `juice: ^2.0.0`: a minor bump for 0.x, a
  major for `juice_routing` (2.0.0) and `juice_storage` (3.0.0); the five
  storage consumers accept `juice_storage` `<4.0.0`; `juice_auth_network`
  and `juice_auth_routing` require their peers' wave versions (without
  that, nothing under juice 2 would resolve). `juice_llm_llamacpp` is
  untouched (depends on `juice_llm`, already in range). `juice_lint`,
  `juice_llm`, `juice_location`, `juice_observability` were already at
  their wave versions from the 2.0 branch.
- The six stream sites item F left for the wave are migrated to
  `bindStream`, mirroring location's reviewed shape exactly: keyed
  binding, no subscription field, no `isClosed` guard in the stream
  callback, bloc closes FIRST then disposes the provider, dispose failure
  logged (the old `catch (_) {}` swallowed it), uninitialised bloc closes
  cleanly, `config` before init throws a named `StateError`. Five pins per
  package (close order via the fake's listen/cancel/dispose log, second
  start replaces, stream error → `stream_binding/error` + `bloc_error` and
  the binding ends, uninitialised close, dispose throw logged).
- Cards' `version`/`requires` mirror the pubspecs (`tool/check_cards.sh`
  green); README, card and package-doc install snippets name the wave
  versions; root quick-start snippets say `juice: ^2.0.0`; the skill
  bundle re-synced.
- Not done, by design: publishing and tagging (Kevin's word); the
  pinned-toolchain benchmark run (needs a 3.47.5 machine); the
  `juice_lint` gate runs in CI.

**Post-wave review (2026-10-13, three independent reviews: migration
code, 2.0.0 docs against the real `juice-v1.10.0..HEAD` diff, publish
readiness).** Fixed: the four simple blocs keep listening after a provider
stream error (`cancelOnError: false`, the old subscription's resilience,
now logged instead of uncaught); realtime's teardown and close survive a
failing binding cancel or socket close (logged, the rest still runs);
media disposes each seam whatever the other does and guards each handle
cancel; the seven stream blocs memoize their own close tail (a second
`close()` disposed the provider twice); power's `startPolling` cancels the
previous timer; the remaining `isClosed` guards read `isClosing`. Docs:
the core CHANGELOG restructured (Breaking / Changed / Added / Fixed /
Performance), its dead-surface list split into public vs never-exported,
the missing items added (relay error type, `EventSubscription.initialize`
on closed, `sendAndWaitResult` failure scope, one close entry per bloc,
retry-kind keys, `JuiceBloc.isSuperseded`, `activeBindingCount`,
`EmissionKind`, `StreamBinding` members, the widget `error:` context, the
eight migrated blocs); the upgrade guide matched; `logging.md`'s two
loggers compile again (`record`); `use-cases.md`, `SKILL.md`, two SPECs
no longer say "concurrent by default"; `relay-use-cases.md` states the
sync-init rule; `group-rebuilds.md` stops registering `UpdateEvent`;
stale `juice_storage` snippets, the card TEMPLATE, the pub.dev-dead guide
path (now an absolute URL). Publish: `packages/juice/.pubignore` keeps
`coverage/` and `doc/api/` out of the archive; the DevTools panel's
Problems filter is level-based so every 2.0 error kind counts.

**Publish order (each level after the previous is indexed on pub.dev;
`juice_observability` through its `tool/publish.sh`, which rebuilds the
extension bundle):** 0 juice → 1 storage, routing, observability and the
juice-only packages (analytics, connectivity, flags, forms, lifecycle,
llm, location, media, notifications, paging, permissions, power,
realtime) → 2 auth, network, i18n, sync, theme → 3 auth_network,
auth_routing. Skip llm_llamacpp (unchanged, in range), lint / examples /
devtools extension (`publish_to: none`). Before: ~~date the 24 `unreleased`~~ (dated 2026-10-14),
headings, push, let CI run the lint gate; after: tag `<pkg>-v<ver>` and
push tags. The pre-existing items the review surfaced are fixed too
(Kevin 2026-10-13: "fix everything the reviews found"): a second
`Initialize…Event` after the first completed is refused loudly (seven
blocs; the first provider stays owned); realtime logs a superseded
attempt's failure; media drops stale callbacks by handle identity and
`beginUpload` refuses a live duplicate; notifications' close drains the
in-flight service operation before disposing; the example directories
keep `pubspec_overrides.yaml` out of the archives; the two app lockfiles
are refreshed; the untagged past publishes are tagged retroactively at
their version-bump commits (annotated as such; delete before `git push
--tags` if a tag should not exist).

### Sequence

1. 1.10.0: A — published 2026-09-30.
2. 2.0.0 on a branch off main: B, C, D, E, F, G, H, (I) — each behind
   its ruling, each with its gate green, CHANGELOG written as it goes
   (a "Breaking" section per item with the migration in one line).
3. Family wave: bump every `juice: ^1.x` to `^2.0.0`, run the hygiene
   gate per package, publish in dependency order, tag `<package>-v<ver>`.
   **BUILT 2026-10-13, PUBLISHED 2026-10-15** — see "Family wave" below.
4. AGENTS.md, llms.txt, every AI card's `requires`, the skill bundle:
   one sync pass (`tool/sync_skill.sh`, `tool/check_cards.sh`).

## Teed up from the BlocSignal comparison (2026-08-21)

Five items stolen with pride from `BlocSignal` (Randal Schwartz's
bloc-on-signals bridge, reviewed at v1.0.1 the week it shipped). None are
migrations — BlocSignal solves the container layer and doesn't touch the
constellation; these are the parts worth having. Ordered by value.

### 1 · DevTools telemetry + lint tooling  ✅ phases 1–3
The gap that should sting: one week old, BlocSignal ships a DevTools
extension (trace panel, state diffs, leak alerts), a lint package with
quick-fixes, and a `dart:developer` telemetry observer. Juice's graft
point already exists: every use-case execution and emission funnels
through the logger/StatusEmitter seam. **Phase 1 (cheap):** a
`JuiceDevtoolsObserver` on that seam posting `dart:developer`
`postEvent`/Timeline spans — visible in stock DevTools with zero UI work.
**Phase 2:** a real extension panel (transitions timeline, state diff,
group-rebuild inspector — the groups vocabulary makes rebuild tracing
MORE explainable than signals' auto-graph). **Phase 3:** `juice_lint`
(use-case-per-file, no-cross-feature-deps, relay-not-listener — the
AGENTS.md idioms as analyzer rules). Home: `juice_observability` for the
observer; extension packaging rules may force a dedicated package —
decide at build.

**Phase 3 SHIPPED (juice_lint 0.1.0, 2026-08-21):** three custom_lint
rules — juice_generic_event, juice_mutable_state_field,
juice_behavior_in_state — scoped to package:juice base types, verified by
an expect_lint fixture suite (example/). The const-widget gotcha is
already a compile error, so no rule for it.

### 2 · Opt-in select-style rebuilds alongside groups  ✅ 2026-09-21 (juice 1.8.0)
Turned out to ALREADY EXIST as `JuiceSelector` / `selectWith` / `bloc.select`
(found by the 2026-09-16 comparison) — exported, documented under
doc/widgets/, used once in the root example, zero tests, absent from
AGENTS.md, and listening to the RAW stream so every emission on a bloc woke
every selector regardless of group. Kevin chose keep-and-fix (option 2 of
four). Now: a `groups` parameter on both widgets and both stream forms,
filtering through the same `denyRebuild` as every Juice widget BEFORE the
value comparison — exactly the positioning written below (groups = the
vocabulary; select = a leaf optimization inside a group's blast radius).
Two latent bugs fixed on the way: the first emission was passed
unconditionally (an equal first emission rebuilt once for nothing) and the
doc claimed a replay that `bloc.stream` never does; `selectWith` skipped the
comparison whenever `previous` was null (nullable projections re-emitted
every time). Pinned by stream + widget tests; AGENTS §3 gained the bullet.
The measurement gate below still stands for PROMOTING the selector in
doctrine beyond "hot cell" — this change only made the existing widget
stricter and honest.
Signals' headline: per-value rebuild precision, auto-tracked. The honest
Juice version is selector + equality, no dependency-graph magic: a
`SelectJuiceWidget<TBloc, T>` / `.select<T>((state) => value)` that
rebuilds only when the selected value changes by `==`. **Positioning
(the one-knob-per-purpose resolution):** groups remain the canonical
bloc-driven invalidation vocabulary — cross-widget, intent-named;
`select` is a leaf-widget optimization for hot cells (list rows, tickers)
inside a group's blast radius. Additive; no change to existing widgets.
Gate: a real rebuild-storm case in an app (Amoli's person grid or well
counters are candidates), measured before and after.

### 3 · `restartable` as a fourth EventConcurrency mode  ✅ 2026-10-07 (`v2`, juice 2.0.0)
Reviewed adversarially 2026-10-13 (Kevin: 'critical … thorough, tested and efficient'): nine findings from an independent review + three of my own, all fixed and pinned (per-run fence; zone isolation for nested dispatches; no bindings for a superseded run; completed runs not superseded; guarded supersede; retry stops; tap-based sendAndWait with no leaked listener, deterministic race, loud close; per-run binding list). Built to the text below once the consumers appeared: the concurrency
sweep (B, step 1) found eight "latest input wins" sites in the example
apps. Shipped as designed — a per-run token carried in the run's zone
(`ExecutionRun`), the superseded run's context closures fenced (every
emission kind and navigation, each logged `state_emission_superseded`),
its stream bindings cancelled (via the zone token on `StreamBinding.run`),
its `CancellableEvent` cancelled, `BlocUseCase.isSuperseded` for long
loops, `sendAndWait` answering `CancelingStatus` for a superseded event
(raced against the supersede signal, not emitted), the executor's end
entry flagged `superseded: true`, `use_case_superseded` logged. Kevin's
rulings: silent fence (no CancelingStatus on the stream), cooperation via
`CancellableEvent.cancel()`. 14 tests, every path; the eight example sites
re-ruled. Original text: new same-type event supersedes the in-flight one
(typeahead, search, scrubbing). Dart can't kill an awaited future, so the
honest semantics are **emission fencing**; side effects already performed
are NOT rolled back — restartable fences state, not the world.

### 4 · `==`-dedup as an emit option  ✅ (already in core)
ALREADY SHIPPED as `emitUpdate(skipIfSame: true)` — the audit for this
item found core already had exactly the proposed design: per-call (never
bloc-wide), comparing `newState == state`, logging `state_emission_skipped`
when it fires (the type the DevTools panel already renders). What item 4
actually needed was DISCOVERABILITY, not code: it was undocumented and its
behavior untested (the prior "coverage" only mocked the parameter away).
Done 2026-08-21 — real behavior tests (test/bloc/skip_if_same_test.dart,
incl. the value-equality precondition), plus AGENTS §4c and a core README
bullet. The `skipIfUnchanged` name in this note was never real; the field
is `skipIfSame`.

### 5 · The AI skill bundle, in-repo  ✅ (2026-09-15 — see the docket, item 6)
BlocSignal ships a Claude Code plugin + skill bundle in the repo
(marketplace manifests included) — architectural idioms as an installable
skill for coding agents. Juice already wrote the content: AGENTS.md
(relays not listeners, demonstrate-in-full, one-knob-per-purpose, the
concurrency semantics doc). Packaging it as `.claude-plugin/` +
`skills/juice/` is distribution, not authorship — any consumer repo (or
future contributor's agent) installs the idioms instead of rediscovering
them. Cheapest item on this list; also the only marketing Juice has ever
needed ("a personal toolkit" — but the skill travels with the code).

## Teed up from the ecosystem comparison (2026-09-16)

Five independent deep-dives — bloc, Riverpod, signals, the rest (MobX / redux
/ stacked / rearch / get_it / commands), and developer experience — against
the same baseline; every "Juice lacks" claim adjudicated against source.
Full synthesis, rejections, and the calibration of where Juice is ahead:
`doc/ECOSYSTEM_COMPARISON_2026_09.md`; raw reports with versions and URLs in
`doc/comparison/2026-09/`. The verdict in one line: the model is not behind;
the gaps are things re-derived per package, enforcement still in prose,
tooling hosts that moved, and explanation. Kevin picks; nothing below is
built without its gate.

**Corrections to this file, free:** (1) teed-up #2 below is ALREADY BUILT as
`JuiceSelector` / `selectWith` / `bloc.select` — untested, absent from
AGENTS.md, and outside the groups vocabulary (it maps the raw stream);
keep-and-fix or deprecate. (2) "an event that returns a value" exists four
ways in the family (core `ResultEvent` with no helper; storage's
`sendForResult`/`OperationResult`; forms' and permissions' completers) — a
no-parallel-paths violation; promote storage's trio to core. (3) AGENTS
gotcha to add: builders register once at construction, so a NEW
`UseCaseBuilder` needs hot restart. (4) `JuiceExceptionWidget` has no
release-mode gate — a doctrine call.

| # | Candidate | Cost | Gate | Raised by |
|---|---|---|---|---|
| A | Skill via pub's package-skills channel (`packages/juice/skills/juice-framework/`, emitted by sync_skill.sh; installs with `dart run skills@ get` into Claude Code / Cursor / Gemini / Cline / Copilot — verified on dart.dev) | S | `skills@ get` accepts the name on a scratch consumer | dx |
| B ✅ | Port `juice_lint` to Dart's official `analysis_server_plugin` (reports via `dart analyze` — NOT Flutter 3.47's `flutter analyze`; quick fixes) — closes the CLI limitation found dogfooding | M | docket-5 sentinel proof under the new host | dx |
| C ✅ (partly) | The lint rules the gotchas imply (stale-read-across-await ×3 reports, missing-concurrency-mode ×2, send-in-build, nullable-copyWith sentinel, lease-in-build, feature-bloc-dependency, public-state-field) — after B | M | expect_lint fixture per rule reproducing a documented incident; 0 false positives across 28 packages | bloc, riverpod, signals |
| D ✅ 2026-10-07 (`v2`) | no mechanical fix by decision (2026-10-13): `UpdateEvent.newState` fails to compile; `RelayUseCaseBuilder` migrates by hand per the docs | S | ~~confirm the v2.0.0 removal list~~ two members, not three | dx |
| E | State hydration seam (`StatePersistence<TState>` + `hydrate`; storage default + fake; versioned FAIL-LOUD migration) | M | migrating theme + i18n must net-delete code | bloc, riverpod |
| F ✅ 2026-10-07 (`v2`) | `JuiceBloc.bindStream` / `unbind` / `StreamBinding` — on the BLOC, which owns the lifetime (Kevin's ruling; the family's nine sites all start from bloc helpers): cancelled at the start of close before the use cases close, keyed replacement, loud errors, refused on a closing bloc. Location and llm migrated (location's close body shrank; llm keeps one explicit cancel so the provider is never disposed under a live stream). 20 tests, every path; coverage of the new code 100%. The six remaining stream sites migrated in the family wave 2026-10-13 (connectivity, power, lifecycle, notifications, realtime, media per-item); llm's throttle is a `Timer`, not a stream — already cancelled on stop and on close, nothing for a binding to own | M | ~~migrate location + llm~~ | bloc |
| G ✅ | `juiceTest` + dogfood `BlocTester` (exists, unused, sleeps 10 ms) | M | theme + sync ports delete `settle()` calls and assert groups | bloc, dx |
| H | `WaitingStatus.progress`; `isWaitingFor<TEvent>()` / `isRunning(Type)` / `lastFailure(Type)` | S | llm model acquire; permissions' `requestsInFlight` map deletable | riverpod, others |
| I | DevTools rebuild inspector + state diff + emission rate (`widget_rebuild` event from the accept path) | M | approve the event schema, measure overhead; build with the select measurement | riverpod, signals, dx, others |
| J ✅ 2026-10-07 (`v2`, as docket item H) | Stop re-subscribing on every parent rebuild — `streamKey` on `JuiceAsyncBuilder`, keyed on bloc/groups/key; 11 → 1 listens pinned | S | ~~widget test counting `listen()`~~ done | signals |
| K | Lease `linger` window on `register` | S | a measured cold re-entry in Amoli | riverpod |
| L | `BlocScope.whenReady/allReady` + test-only `override<T>()` | S | count ordered init awaits in the example apps first | others |
| M | `juice_feature` mason brick | M | regenerate notes_app's feature to zero diff; delete on first drift | others, dx |
| N ✅ 2026-10-07 (`v2`, as docket item C) | Collapse the send hop depth: `send` and `dispatch` return the future through instead of awaiting it, leaving the executor's await (closes the span, routes errors) as the one structural await — 4 hops → 2, ~0.2 µs of a 1.1–1.8 µs knob-on send (~15–20%), and the burst depth cost scales with hops × in-flight (RESULTS §12). Changes error TIMING (an un-awaited send's "no handler" / closed-bloc error would surface synchronously unless wrapped), microtask ordering of a send's completion, and async stack-trace depth — the ordering risk lives in consumer code and cannot be tested from the framework | S | not before a consumer dispatches enough events per frame to notice, or the 2.0 dispatcher work (vendored Bloc removal) touches this code anyway; then the existing suite + three pins (un-awaited error stays async; sequential queue order; span pair closes on success and error) + the breakdown's hop and send rows as the number | benchmarks §12 |

`restartable` (#3) ✅ built on `v2` for 2.0 (the eight latest-input-wins
example sites were its consumers; `bindStream` (F), its enabler, built
alongside — both validated against bloc_concurrency's switchMap fence and
BlocSignal 1.3.0's generation token). A `lane` key for cross-type FIFO waits on a juice_sync
consumer (its Retry↔Discard window is the waiting defect).

## Work docket — cleanup while #2 and #3 wait (2026-09-02)

State at survey: 28 packages, `main` 5 commits ahead of origin, tree
clean. Items 1 and 4 above are done; #2 (select-rebuilds) stays parked on
its gate by decision, #3 (`restartable`) is built for 2.0. What remains is
integrity and distribution debt, ordered by priority.

### 1 · `juice_storage` version-integrity drift  🔴
Three commits (HiveGateway seam + one bounded retry on the stale-lock
cold boot + its pins) changed shipped behavior while the pubspec stayed
at `2.1.0` — and `2.1.0` is already on pub.dev with the OLD code. One
version number, two different packages. Amoli hit the stale-lock bug on
2026-09-01, so a consumer is waiting on this.
→ Bump to `2.2.0` (additive seam + new retry), `[2.2.0]` CHANGELOG entry,
publish. Do this BEFORE pushing so `main` is self-consistent.

### 2 · Push the unpushed commits
Five on `main` (storage seam/pins, juice_lint, item 4). Safe once #1 has
landed.

### 3 · `juice_observability 0.4.0` — ✅ published since (was: committed, unpublished)
pub.dev is at `0.3.1`; `0.4.0` is the DevTools-extension release. Publish
runs through `tool/publish.sh` (rebuilds the extension into the archive
via `.pubignore !build`). LIVE-VERIFIED 2026-09-15 against the
juice_observability example on macOS in real DevTools 2.57.0: extension
discovered from the path dep, enable prompt, then Timeline (48 events —
execution/completed pairs with ms durations, emissions with groups),
Blocs (per-bloc emission count, groups, last event, state summary),
Problems ("no problems — good") all populated from live button presses.
Two notes from the look: config.yaml says `version: 0.1.0` while the
package is 0.4.0 (DevTools shows "v0.1.0" in the panel header — align
before publish); and Problems is FRAMEWORK problems (use_case_error,
leaks, unhandled events), not the app's own reported errors — the two
recorded errors correctly show in Blocs' state summary, not Problems.

### 4 · `juice` README drift (1.7.2?)  🟡 decision
Item 4 added one line to the core README after `1.7.1` shipped, so the
pub.dev page is one line stale. Recommendation: let it ride and fold into
the next real core change rather than burn a version on a doc line.

### 5 · Dogfood `juice_lint`  ✅ 2026-09-02
Was built, `publish_to: none`, and wired into ZERO packages — none of the
three rules had ever fired on real code. Now wired into all five
`juice_examples` apps (custom_lint + juice_lint path dev deps, analyzer
plugin in analysis_options) and runnable as `melos run lint:juice` —
`flutter analyze` does not load analyzer plugins, so it is its own script.
Result: all five apps CLEAN, and all three rules proven live on real app
code by planted sentinels (a mutable field + a closure field in NotesState,
a generic event in settings_events — each tripped its rule under
`dart run custom_lint`, then reverted). Not added to the `ci` script — a CI
gate is a rule, decided separately.

What the validation established about the SURFACE (the pubspec's open
question): (a) `dart run custom_lint` is the runner — `flutter analyze`
loads the plugin (the analysis server spins the plugin isolate) but does
not report its diagnostics, custom_lint's documented CLI behavior, verified
by the same sentinel through both runners; (b) the IDE path (analysis
server + plugin, what VS Code/IntelliJ show) is UNTESTED from the CLI —
open notes_app in an IDE, plant a non-final field in NotesState, expect the
squiggle; (c) under a memory/time-restricted sandbox the plugin isolate is
SIGKILLed and `flutter analyze` reports "analysis server exited with code
-9" for every app carrying the plugin block — fine on a dev machine, a
resource note for any constrained CI runner running `melos run analyze`.
Publishing stays `none` until it has caught something real in a consumer
app; the surface is validated, the value is not yet.

### 6 · Item 5 above — the AI skill bundle  ✅ 2026-09-15
Shipped as a Claude Code plugin at the repo root: `.claude-plugin/plugin.json`
+ `marketplace.json` (CLI-validated) and `skills/juice/`. The skill is a
thin ROUTING layer (SKILL.md: trigger, workflow, which reference for which
task, the five things bloc intuition gets wrong as pointers) over copies
of the doctrine — `references/agents-guide.md` (AGENTS.md), `index.md`
(llms.txt), `packages/*.md` (all 24 AI cards), `juice/*.md` (core docs) —
produced by `tool/sync_skill.sh`, whose `--check` mode fails on drift
(`melos run skill:check`; NOT wired into `ci` — a gate is a decision).
Links inside the copies are rewritten to resolve within the bundle
(verified: 0 broken). Install: `/plugin marketplace add kehmka/juice`
then `/plugin install juice@juice`; the skill is `/juice:juice`. Untested
live: an actual install into a consumer repo and the skill's trigger rate
on real prompts — skill-creator's eval loop and description optimizer
are the follow-ups when the bundle has a first consumer.

### 7 · Versioning audit + the nine stale AI cards  ✅ 2026-09-15
Kevin's hunch ("many packages are behind in versioning") checked on five
axes across all 25 published packages: local vs pub.dev (all match), code
under lib/ changed since the version-bump commit (none — the storage
drift was a one-off), declared `juice` floor vs features actually used
(no floor is dishonest; nobody uses EntityStatuses/guardEntity/skipIfSame
yet), AI-card `version` vs pubspec, CHANGELOG top vs pubspec. Findings:
(a) ISSUES #22 is the real "behind" — see item 8; (b) NINE cards had
drifted from their package version, untracked anywhere, and the skill
bundle (item 6) had just started shipping them: juice_llm 0.1.0→0.4.1,
juice_observability 0.2.0→0.4.0 (also `requires` said 1.5.0 vs pubspec
1.7.0; the card knew nothing of DevtoolsJuiceLogger or the extension),
juice_storage 2.1.0→2.2.0 (the seam + retry), juice_media 0.4.0→0.5.0,
juice_llm_llamacpp 0.1.0→0.2.3, and one patch each on auth_network,
auth_routing, sync, theme. All nine refreshed against source (every
symbol grepped in lib/ before it went on a card; changelog-only perf
figures left out), `requires` mirrors pubspec on all nine, `updated`
2026-09-15. Minor, parked: juice_llm and juice_llm_llamacpp use
`## 0.4.1` CHANGELOG headings, the other 23 use `## [0.4.1] - date`.
Lesson banked in ISSUES #23: nothing checked card-vs-pubspec; the drift
was invisible until a human asked.

### 8 · ISSUES #22 — the concurrency-migration tail  ✅ 2026-09-15 (modes only, no FIFO — Kevin's call)
`juice_sync` and `juice_theme` predate EventConcurrency: bare builders
(silently `concurrent`), `juice: ^1.4.0`; `juice_auth_network` /
`juice_auth_routing` are the constraint-only tail. The 2026-09-15 read
sharpened the risk: sync's flush use case has a guard and re-checks
`bloc.state.pending` per item, but enqueue / discard / retry are unguarded
read-modify-writes on the queue across an await — the exact race the rule
exists for, in a durable mutation queue. Which mode each event gets is
doctrine, so the build started with a per-event table for sign-off. Reading
the code overturned two draft cells: flush stays `concurrent` WITH its guard
(the re-run flag is missed-wakeup semantics; `droppable` would drop the
trigger), and online-changed went `sequential` like every other signal in
the family. Per-type modes cannot serialize Retry against Discard; the
bloc-owned FIFO that would was judged against the same gate as
`restartable` — no consumer of juice_sync exists — and deferred, documented
in the card, CHANGELOG and builder comment. Shipped: juice_sync 0.2.0,
juice_theme 0.2.0 (with the property sequential actually has: a second
change's emit waits behind the previous save — the test pins it),
juice_auth_network 0.1.3 and juice_auth_routing 0.1.2 (floors only).

### Hygiene gate, every publish
Package tests green + `dart pub publish --dry-run`, and audit BOTH the
README and `example/lib/main.dart` — both freeze into the archive (the
1.7.0 → 1.7.1 stale-docs lesson). And the AI card: `melos run cards:check`
(`tool/check_cards.sh <pkg>`) — `doc/LLM.md`'s `version` and `requires` must
mirror the pubspec (ISSUES #23; its first run caught four real drifts,
including a card the day-before refresh had missed).
