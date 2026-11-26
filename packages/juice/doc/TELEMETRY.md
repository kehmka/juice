# Telemetry — the reference (juice 2.0.0)

Everything the framework reports, how it reaches your logger, what it costs,
and how to consume it. The vocabulary is closed and typed: every entry is a
`JuiceTelemetry` with a `JuiceTelemetryKind`, handed to
`JuiceLogger.record`. Free-form lines — yours, through `BlocUseCase.log` /
`logState` / `logError`, and the family packages' — travel as a message plus
an optional context map through `log` / `logError`. The core framework
itself emits no free-form line.

## 1. The logger

```dart
abstract class JuiceLogger {
  void record(JuiceTelemetry entry);                              // the framework's telemetry
  void log(String message,
      {Level level = Level.info, Map<String, dynamic>? context});  // free-form
  void logError(String message, Object error, StackTrace stackTrace,
      {Map<String, dynamic>? context});                           // free-form errors
}
```

Configure one process-wide: `JuiceLoggerConfig.configureLogger(myLogger)`.
The default is `DefaultJuiceLogger` (the `logger` package's pretty printer).

The `record` of the smallest complete logger forwards telemetry to its own
free-form path:

```dart
class MyLogger implements JuiceLogger {
  @override
  void record(JuiceTelemetry e) => e.isError
      ? logError(e.message, e.error!, e.stackTrace ?? StackTrace.empty,
          context: e.toMap())
      : log(e.message, level: e.level, context: e.toMap());

  @override
  void log(String message,
      {Level level = Level.info, Map<String, dynamic>? context}) { /* … */ }

  @override
  void logError(String message, Object error, StackTrace stackTrace,
      {Map<String, dynamic>? context}) { /* … */ }
}
```

A logger that wants structure switches on `entry.kind` and reads the typed
fields; it never needs `toMap()`. `record` is called synchronously on the
thread that produced the entry, and a throw from it is not caught.

### The contract

- **Values are live objects.** `state` is the emitted state, `groups` the
  caller's set, `error` the error. Nothing is stringified by the framework.
  Decide whether an entry is kept before touching them.
- **Never retain an entry.** It pins the state it names. Copy what you keep
  as strings or primitives.
- **Every error kind carries `error`** (and a `stackTrace` where one
  exists), so `e.error!` on an `isError` entry is safe. A failure emission
  also carries `error` and `stackTrace` but is not an error entry: it is a
  `stateEmitted` at info.

## 2. What is built, and when

The framework builds an entry only if `JuiceLoggerConfig.logs(level)` is
true — at or above the global floor `JuiceLoggerConfig.minLevel`, AND at or
above what the configured logger declares it keeps, if it implements
`LevelAwareJuiceLogger`:

```dart
abstract interface class LevelAwareJuiceLogger implements JuiceLogger {
  Level get minLevel;   // read on every gated entry; may change at run time
}
```

`DefaultJuiceLogger` declares exactly what its filter keeps: everything in
debug builds, nothing in profile and release. So an unconfigured app pays
for no chatter in release. `DefaultJuiceLogger(logger: myLogger)` with a
caller-supplied `Logger` declares everything (its filter is unknown) and
formats eagerly. `DevtoolsJuiceLogger` (`juice_observability`) declares
everything while a DevTools listener is attached and whatever its inner
logger declares otherwise. A logger that only `implements JuiceLogger` is
treated as keeping everything — implement the interface, or set the global
floor.

**Recorded whatever the floor says:** every error kind, `emissionAfterClose`,
`eventIgnored`, `leasedBlocGot`, `streamBindingRefused`, and a `stateEmitted`
whose `status` is `failure`. Every other kind is gated at its level.

### Cost

A chatter entry is one object allocation with its fields set (two for a
relay's, a subscription's or a reaction's entry, whose wiring facts are held
beside it — RESULTS §18 has why); the type names
come from a memo (`Map<Type, String>`). On the benchmark Mac
(`benchmarks/RESULTS.md` §16–§17b) a send is 0.66 µs with the chatter built
and consumed by a silent logger and 0.44 µs with it not built (the release
default); the three entries a send produces are priced alone in §17b,
against the context maps they replace. A logger that prints pays for its own
formatting — `DefaultJuiceLogger` formats lazily, so a line its filter drops
costs nothing.

## 3. The vocabulary

Every kind, its wire form (`type` · `action` — the keys `toMap()` emits and
`DevtoolsJuiceLogger` posts as `juice:<type>`), its level, the fields set,
and when it is recorded. Fields not listed are null. `message` is a constant
per kind: the facts are the fields.

### The use-case span

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `useCaseStarted` | `use_case_execution` | info | `useCase`, `event`, `executionId`; `causeExecutionId`, `hopDepth` when a reaction sent the event | a use case is about to execute; opens the span |
| `useCaseCompleted` | `use_case_completed` | info | `useCase`, `event`, `executionId`, `elapsedMicros`, `superseded` | the use case returned, or a superseded `restartable` run ended on a `CancelledException` (the `waitFor` it was parked in, or its own throw); closes the span |
| `useCaseFailed` | `use_case_error` | error | `useCase`, `event`, `executionId`, `elapsedMicros`*, `superseded`, `error`, `stackTrace` | the use case threw, or its generator did (then `useCase` is the builder's name and no start was recorded); closes the span |
| `sequentialRunFailed` | `sequential_run_error` | error | `event`, `error`, `stackTrace` | a `sequential` run's failure escaped the executor (an `onError` override that throws); the queue goes on; no span |
| `useCaseSuperseded` | `use_case_superseded` | info | `event`, `cancellable` | a `restartable` run was superseded by a newer same-type event |
| `eventDropped` | `event_dropped` | info | `event`, `reason`; for a delayed send also `bloc`, and `key` when it had one | an event was dropped before any use case ran for it: a `droppable` builder had an earlier one of its type still running, or a `sendAfter` was replaced by a later one with its key (`sendAfter: replaced by a later <Event>`) or cancelled (`sendAfter: cancelled`). Not an error |
| `joinKeyFailed` | `join_key_error` | error | `event`, `error`, `stackTrace` | a `singleflight` builder's `joinKey` threw for an event: the event is not run, and its send's future fails with that error (2.1.0) |
| `eventJoined` | `event_joined` | info | `bloc`, `event`, `key` (the join key as text, when the builder has a `joinKey`) | an event joined the `singleflight` run already in flight for its type (and key) instead of running: it is answered with that run's outcome. Not an error |
| `supersedeFailed` | `supersede_error` | error | `event`, `error`, `stackTrace` | superseding threw (a throwing `cancel()`, logger or binding cancel); the new run still starts |

\* `elapsedMicros` is set when the span was being timed — the chatter was on
when the use case started — whether or not a start entry was recorded.

`executionId` is process-unique and monotonic, so a consumer pairs a start
with its end even when same-type events overlap under `concurrent`. A thrown
use-case error produces TWO entries: `useCaseFailed` (the span's close) and
`blocError` (the bloc's `onError` hook). Span consumers key on the first,
error counters on the second.

One throw is not an error: a `CancelledException` out of a run that was
superseded closes its span as `useCaseCompleted` flagged `superseded`, with
no `useCaseFailed`, no `blocError` and no error-handler call. Any other
throw from a superseded run is a `useCaseFailed` flagged `superseded`.

### Emissions

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `stateEmitted` | `state_emission` | info (never gated when `status` is `failure`) | `status`, `state`, `bloc`, `groups`, `event`, `executionId`; `error`, `stackTrace` on a failure | a status is being put on the stream |
| `emissionSkipped` | `state_emission_skipped` | info | `bloc`, `event`, `executionId` | `emitUpdate(skipIfSame: true)` found `newState == state` |
| `emissionSuperseded` | `state_emission_superseded` | info | `bloc`, `event`, `executionId`, `status` (`update`, `waiting`, `failure`, `cancel`, `event` or `navigate`) | the restartable fence dropped an emission or navigation of a superseded run |
| `emissionAfterClose` | `emission_after_close` | warning | `status`, `bloc`, `event`, `executionId`†; `error` on a failure | an in-flight use case emitted after its bloc closed; the emit was dropped |

`executionId` is the id of the run that made the emission — the one on its
`use_case_execution` span — so an emission pairs with its run even when two
events of one type overlap. It is absent on an emission no run made
(`seedState`).

† Set when the dropped emit was a status. A re-emitted event
(`emitEvent`) dropped after close carries none.

`status` is an `EmissionKind`; its `wire` string is what `toMap()` emits.
`groups` is the set the caller passed (`null` means every widget). The
event accumulates the groups of every emit made for it: the first emit
adopts the caller's set, later emits merge into a new one.

### The bloc's lifecycle

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `eventIgnored` | `bloc_lifecycle` · `event_ignored` | warning | `bloc`, `event`, `reason` (`bloc is closed` / `bloc is closing`; for a delayed send `sendAfter: bloc is closed` / `sendAfter: bloc is closing` / `sendAfter: discarded, the bloc closed`), `key` for a delayed send that had one | `send` or `sendAfter` on a closed or closing bloc: the event is refused. Or a close found a `sendAfter` still pending: its event is discarded, never sent early |
| `blocCloseStarted` | `bloc_lifecycle` · `close` | info | `bloc`, `bindingCount` | `close()` started; one entry per bloc |
| `blocRegistered` | `bloc_lifecycle` · `register` | info | `bloc`, `lifecycle`, `scope` (the key, `global` when none) | `BlocScope.register` registered a type. `reason` is set when it replaced an earlier registration that had no live instance (a second registration while an instance is live throws and records nothing) |
| `blocCreated` | `bloc_lifecycle` · `create` | info | `bloc`, `lifecycle` | the scope ran a factory |
| `leaseAcquired` | `bloc_lifecycle` · `lease_acquire` | info | `bloc`, `leaseCount` | a lease was taken |
| `leaseReleased` | `bloc_lifecycle` · `lease_release` | info | `bloc`, `leaseCount` | a lease was released |
| `staleLeaseReleased` | `bloc_lifecycle` · `lease_release_stale` | info | `bloc` | a lease on an instance the scope has since replaced was released; ignored |
| `leasedBlocGot` | `bloc_lifecycle` · `get_on_leased` | warning | `bloc` | `BlocScope.get` on a bloc registered `leased` (debug builds assert instead) |
| `featureScopeEnded` | `bloc_lifecycle` · `end_feature` | info | `scope` (the scope's name), `blocCount` | a feature scope ended its blocs |
| `allBlocsEnded` | `bloc_lifecycle` · `end_all` | info | — | `BlocScope.endAll` closed every bloc |
| `blocCloseFailed` | `bloc_close_error` | error | `bloc`, `error`, `stackTrace`; `reason` for a hook | a bloc's `close()` threw — the scope still cleared its entry and rethrows; or (`reason: 'a close hook threw'`) one of the hooks a close runs for another bloc — a reaction's end, a pending wait — threw, and the close went on |

### Errors

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `blocError` | `bloc_error` | error | `bloc`, `state`, `error`, `stackTrace` | `JuiceBloc.onError`: a use-case error, a stream-binding error, `addError` |
| `errorHandlerFailed` | `error_handler_error` | error | `bloc`, `error`, `stackTrace` | the configured `BlocErrorHandler` threw |
| `unhandledEvent` | `unhandled_event` | error | `bloc`, `event`, `error`, `stackTrace` | an event no use case handles was sent |
| `aviatorFailed` | `aviator_error` | error | `aviator`, `error`, `stackTrace` | a navigation threw |

### Stream bindings

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `streamBindingStarted` | `stream_binding` · `bind` | info | `bloc`, `key` | `bindStream` listened |
| `streamBindingDone` | `stream_binding` · `done` | info | `bloc`, `key` | the bound stream ended |
| `streamBindingRefused` | `stream_binding` · `refused` | warning (never gated) | `bloc`, `key`, `reason` (`bloc is closed` / `bloc is closing`) | `bindStream` on a closing or closed bloc returned an inert binding |
| `streamBindingSuperseded` | `stream_binding` · `refused` | info | `bloc`, `key`, `reason` (`run superseded`) | `bindStream` from a superseded restartable run returned an inert binding |
| `streamBindingError` | `stream_binding` · `error` | error | `bloc`, `key`, `error`, `stackTrace` | the stream errored and the binding has no `onError` of its own; the bloc's `onError` runs and the binding is cancelled unless `cancelOnError: false` |
| `streamBindingCallbackFailed` | `stream_binding` · `callback_error` | error | `bloc`, `key`, `callback` (`onData` / `onError` / `onDone`), `error`, `stackTrace` | a binding callback threw; the bloc's `onError` runs; an `onData` throw leaves the binding active |
| `streamBindingCancelFailed` | `stream_binding` · `cancel_error` | error | `bloc`, `key`, `site` (`at unbind` / `at close` / `at supersede` / `on error`), `error`, `stackTrace` | a subscription's cancel threw; logged, never uncaught |

### Builders and relays

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `retryScheduled` | `retry_scheduled` | info | `bloc`, `attempt`, `error` | `RetryableUseCaseBuilder` will retry after its backoff |
| `retryExhausted` | `retry_exhausted` | info | `bloc`, `attempt` (attempts made), `error` | out of attempts; the final failure is emitted |
| `retryAbandoned` | `retry_abandoned` | info | `bloc`, `attempt` | the bloc closed during a backoff |
| `eventSubscriptionInitialized` | `event_subscription` · `initialize` | info | `sourceBloc`, `sourceEvent`, `localEvent` | an `EventSubscription` subscribed to its source |
| `eventSubscriptionTriggered` | `event_subscription` · `trigger` | info | `sourceBloc`, `sourceEvent`, `localEvent` | a source event was forwarded as a local one |
| `eventSubscriptionClosed` | `event_subscription` · `close` | info | `sourceBloc`, `sourceEvent` | the subscription closed |
| `eventSubscriptionFailed` | `event_subscription` · `error` | error | `site` (`initialize` / `transform` / `stream`), `sourceBloc`, `sourceEvent`, `localEvent`, `error`, `stackTrace` | the subscription failed at that step; an `initialize` failure is also thrown to the constructor's caller |
| `relayFailed` | `relay_error` | error | `relay` (`StateRelay` / `StatusRelay`), `site` (`initialize` / `transform` / `stream`), `sourceBloc`, `destBloc`, `error`, `stackTrace` | the relay failed at that step; an `initialize` failure is also thrown |
| `leakDetectionEnabled` | `leak_detection` · `enable` | info | — | `BlocScope.enableLeakDetection` (debug builds only: it runs inside an `assert`) |

### Reactions

| kind | type · action | level | fields | when |
|---|---|---|---|---|
| `reactionFired` | `reaction` · `fire` | info | `sourceBloc`, `destBloc`, `reaction` (`becomes` / `changes` / `edge`), `event`, `hopDepth`, `causeExecutionId`; `reason` (`attach`) on a catch-up fire | a reaction's event is being sent to its destination |
| `reactionRefused` | `reaction` · `refused` | error | `sourceBloc`, `destBloc`, `reaction`, `hopDepth`, `error`, `stackTrace` | the hop would be deeper than `Reaction.maxHops`; nothing was sent, the reaction stays attached |
| `reactionEnded` | `reaction` · `end` | info | `sourceBloc`, `destBloc`, `reaction`, `reason` (`source closed`) | the reaction's source closed |
| `reactionFailed` | `reaction` · `error` | error | `sourceBloc`, `destBloc`, `reaction`, `site` (`predicate` / `select` / `edge` / `send`), `error`, `stackTrace` | the reaction's own callback threw; nothing was sent, the reaction stays attached |

A chain across blocs is followed by two fields. `causeExecutionId` is the
`executionId` of the run whose emission the reaction observed: it is on the
hop's `reactionFired` entry and on the `useCaseStarted` entry of the run
that hop causes, so run → hop → run links by id. It is absent when no run
made that emission (a catch-up fire, a seeded state). `hopDepth` is how many
reactions deep the chain is — 1 for the first — and a hop past
`Reaction.maxHops` (8) is refused. An event sent by anything other than a
reaction starts a new chain: a use case that calls another bloc's `send`
itself carries no cause.

A reaction that ends because its destination closed, or at `cancel()`,
records nothing.

## 4. The DevTools wire

`DevtoolsJuiceLogger` posts every recorded entry as a VM extension event
`juice:<type>` whose payload is `toMap()` without `type`, plus `message` and
`level`, plus `stackTrace` when the entry has one (an `error` field crosses
as its string), every value clipped to 512 characters. Free-form `log` lines
post only when their context carries a `type`; free-form `logError` lines
always post, as `juice:<type>` when typed and `juice:error` otherwise. The
`juice_observability` DevTools extension consumes that stream.

## 5. Testing against telemetry

`juiceTest` counts `useCaseFailed`, `sequentialRunFailed` and the three
binding-error kinds into its `errors:` expectation, and fails a test on
`emissionAfterClose` or a span left open at close. For your own assertions,
a recording logger is a dozen lines:

```dart
class RecordingLogger implements JuiceLogger {
  final entries = <JuiceTelemetry>[];
  @override
  void record(JuiceTelemetry e) => entries.add(e);
  @override
  void log(String m, {Level level = Level.info, Map<String, dynamic>? context}) {}
  @override
  void logError(String m, Object e, StackTrace s, {Map<String, dynamic>? context}) {}
}

final spans = log.entries.where((e) => e.kind == JuiceTelemetryKind.useCaseCompleted);
```

## 6. Coming from 1.x

Every entry used to be `log(message, context: {'type': …, …})` or
`logError(…, context: {'type': …})`. In 2.0.0 it is `record(entry)`;
`entry.toMap()` is that map — the same keys, including `streamBindings` and
`blocsEnded` — and `entry.level` that level. What changed on the wire:

- `message` is a constant per kind; the facts that used to be interpolated
  (the emission's status, a refusal's reason, the callback that threw) are
  fields.
- Two entries have their own `type` instead of sharing one: a sequential
  run's escaped failure is `sequential_run_error` (was `use_case_error`
  without an `executionId`), a failed supersede is `supersede_error` (was
  `use_case_superseded` · `error`).
- `lifecycle` is the enum's name (`leased`), not `BlocLifecycle.leased`.
- New: `sequential_run_error`, `supersede_error`, `retry_scheduled`,
  `retry_exhausted`, `relay_error`, `event_subscription` · `error`,
  `bloc_lifecycle` · `get_on_leased`; the fields `site`, `relay`, `destBloc`.
- Gone: the duplicate `use_case_error` line without an `executionId` (the
  error still reaches `bloc_error`); the second `bloc_lifecycle` · `close`
  entry the scope logged beside the bloc's own; the free-form lines the
  framework used to print (`Retrying operation`, `Retry exhausted`, the
  dispatcher's fallback warning, `BlocScope.get` on a leased bloc,
  `Closing StatefulUseCase`, `Disposing all blocs`, and
  `BlocErrorHandler`'s debug `Bloc Error:` prints) — each is now a kind, or
  nothing.

[upgrading-to-2.0.md](https://github.com/kehmka/juice/blob/main/doc/guides/upgrading-to-2.0.md) (in the repository) has the logger migration in full.
