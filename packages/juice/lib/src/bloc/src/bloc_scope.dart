import 'package:flutter/foundation.dart';
import 'juice_bloc.dart';
import 'bloc_state.dart';
import 'juice_logger.dart';
import 'lifecycle/lifecycle.dart';
import 'package:logger/web.dart' show Level;

import 'telemetry.dart';
import 'core/type_names.dart';

/// Manages bloc registration, resolution, and lifecycle.
///
/// BlocScope provides lifecycle-aware management of bloc instances:
/// - **permanent**: Lives for entire app lifetime
/// - **feature**: Lives until FeatureScope ends
/// - **leased**: Lives while widgets hold leases
///
/// ## Registration
///
/// ```dart
/// // App-level blocs (registered at startup)
/// BlocScope.register<AuthBloc>(() => AuthBloc(),
///     lifecycle: BlocLifecycle.permanent);
///
/// // Feature-level blocs
/// final scope = FeatureScope('checkout');
/// BlocScope.register<CartBloc>(() => CartBloc(),
///     lifecycle: BlocLifecycle.feature, scope: scope);
///
/// // Widget-level blocs (can also be registered by widgets)
/// BlocScope.register<FormBloc>(() => FormBloc(),
///     lifecycle: BlocLifecycle.leased);
/// ```
///
/// ## Resolution
///
/// ```dart
/// // For permanent/feature blocs
/// final auth = BlocScope.get<AuthBloc>();
///
/// // For leased blocs (required)
/// final lease = BlocScope.lease<FormBloc>();
/// // ... use lease.bloc ...
/// lease.dispose(); // Release when done
/// ```
class BlocScope {
  BlocScope._();

  /// All registered bloc entries, keyed by BlocId.
  static final Map<BlocId, BlocEntry> _entries = {};

  // ============================================================
  // Leak Detection
  // ============================================================

  /// Enable leak detection for debugging.
  ///
  /// When enabled, tracks all bloc creations and lease acquisitions
  /// with stack traces for identifying memory leaks.
  ///
  /// Should be called early in app startup:
  /// ```dart
  /// void main() {
  ///   BlocScope.enableLeakDetection();
  ///   runApp(MyApp());
  /// }
  /// ```
  ///
  /// Only works in debug mode (asserts).
  static void enableLeakDetection() {
    LeakDetector.enable();
  }

  /// Check for memory leaks and print a report.
  ///
  /// Returns true if leaks were found.
  static bool checkForLeaks() {
    return LeakDetector.checkForLeaks();
  }

  // ============================================================
  // Registration
  // ============================================================

  /// Register a bloc factory with lifecycle behavior.
  ///
  /// [factory] creates new bloc instances when needed.
  /// [lifecycle] determines when the bloc is disposed.
  /// [scope] optional scope key for multiple instances of same type.
  ///
  /// ## Registering the same bloc again
  ///
  /// A registration outlives the instance it creates, so the same BlocId
  /// can be registered again later. No factory is ever discarded silently:
  ///
  /// - While **no instance is live** (none was created yet, it was ended, or
  ///   it was closed), the new registration REPLACES the earlier one: its
  ///   factory is the one the next [get] or [lease] runs.
  /// - While an instance **is live** (created and not closed, or still
  ///   closing), it throws [StateError]: the new factory could not take
  ///   effect. End the bloc first ([end]), or register it once.
  /// - With a **different lifecycle** it always throws [StateError].
  static void register<T extends JuiceBloc<BlocState>>(
    T Function() factory, {
    BlocLifecycle lifecycle = BlocLifecycle.permanent,
    Object? scope,
  }) {
    final id = BlocId(T, scope ?? BlocId.globalScope);

    // Set when this registration replaces an earlier one (ISSUES #28: the
    // second factory used to be dropped without a word, and its caller went
    // on running against the first).
    String? replaced;
    final existing = _entries[id];
    if (existing != null) {
      if (existing.lifecycle != lifecycle) {
        throw StateError(
          'Bloc $T (scope: $scope) already registered with '
          '${existing.lifecycle}, cannot re-register with $lifecycle',
        );
      }
      final held = existing.instance;
      if (existing.constructing ||
          existing.isClosing ||
          (held != null && !held.isClosed)) {
        throw StateError(
          'Bloc $T (scope: $scope) is already registered and its instance is '
          'live (or still closing). A second registration is refused: its '
          'factory could not take effect and would be discarded. End the '
          'bloc first (BlocScope.end<$T>()), or register it once. A '
          'registration made while no instance is live replaces the earlier '
          'one.',
        );
      }
      if (held != null) {
        // Closed with bloc.close(), not through the scope, which still held
        // it. It is settled for leak detection here; its entry goes below.
        LeakDetector.trackBlocClose(id);
        replaced = 'replaced a registration whose instance had been closed';
      } else {
        replaced = 'replaced a registration that had no live instance';
      }
    }

    // Track in FeatureScope if applicable
    if (scope is FeatureScope) {
      scope.track(T);
    }

    _entries[id] = BlocEntry<T>(
      factory: factory,
      lifecycle: lifecycle,
    );

    if (JuiceLoggerConfig.logs(Level.info)) {
      JuiceLoggerConfig.logger.record(JuiceTelemetry(
        JuiceTelemetryKind.blocRegistered,
        bloc: typeName(T),
        lifecycle: lifecycle,
        scope: scope?.toString() ?? 'global',
        reason: replaced,
      ));
    }
  }

  /// Check if a bloc type is registered.
  static bool isRegistered<T extends JuiceBloc<BlocState>>({Object? scope}) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    return _entries.containsKey(id);
  }

  /// Validate that a registration matches expected lifecycle.
  ///
  /// Throws [StateError] if the lifecycle doesn't match.
  /// Used by widgets to catch misconfiguration early.
  static void validateRegistration<T extends JuiceBloc<BlocState>>({
    Object? scope,
    required BlocLifecycle expectedLifecycle,
  }) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null) {
      throw StateError('Bloc $T (scope: $scope) not registered');
    }

    if (entry.lifecycle != expectedLifecycle) {
      // Log warning but don't throw - allows flexibility
      assert(() {
        debugPrint(
          'BlocScope: Widget expects $T with $expectedLifecycle, '
          'but registered with ${entry.lifecycle}',
        );
        return true;
      }());
    }
  }

  // ============================================================
  // Resolution
  // ============================================================

  /// Get a bloc instance (creates lazily if needed).
  ///
  /// For [BlocLifecycle.permanent] and [BlocLifecycle.feature] blocs,
  /// this is the standard way to access blocs.
  ///
  /// For [BlocLifecycle.leased] blocs, use [lease] instead.
  /// In debug mode, calling get() on a leased bloc throws an error.
  static T get<T extends JuiceBloc<BlocState>>({Object? scope}) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null) {
      throw StateError('Bloc $T (scope: $scope) not registered');
    }

    // Warn/throw for leased blocs
    if (entry.lifecycle == BlocLifecycle.leased) {
      assert(() {
        throw StateError(
          'Bloc $T is leased - use BlocScope.lease<$T>() instead of get()',
        );
      }());
      // In release mode, log warning and continue
      JuiceLoggerConfig.logger.record(
          JuiceTelemetry(JuiceTelemetryKind.leasedBlocGot, bloc: typeName(T)));
    }

    return _getOrCreate<T>(id, entry as BlocEntry<T>);
  }

  /// Acquire a lease on a bloc.
  ///
  /// Returns a [BlocLease] that provides access to the bloc.
  /// The bloc will not be auto-disposed while any lease is held.
  ///
  /// MUST be called in initState(), released in dispose().
  /// NEVER call in build().
  static BlocLease<T> lease<T extends JuiceBloc<BlocState>>({Object? scope}) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null) {
      throw StateError('Bloc $T (scope: $scope) not registered');
    }

    final typedEntry = entry as BlocEntry<T>;
    final bloc = _getOrCreate<T>(id, typedEntry);

    typedEntry.leaseCount++;

    // Track lease for leak detection
    LeakDetector.trackLeaseAcquire(id);

    if (JuiceLoggerConfig.logs(Level.info)) {
      JuiceLoggerConfig.logger.record(JuiceTelemetry(
        JuiceTelemetryKind.leaseAcquired,
        bloc: typeName(T),
        leaseCount: typedEntry.leaseCount,
      ));
    }

    return BlocLease<T>(
      bloc,
      () => _releaseLease<T>(id, bloc),
    );
  }

  /// Acquire a lease asynchronously, waiting if bloc is closing.
  ///
  /// Use this when you need to acquire a lease and the bloc might
  /// be in the process of closing.
  static Future<BlocLease<T>> leaseAsync<T extends JuiceBloc<BlocState>>({
    Object? scope,
  }) async {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null) {
      throw StateError('Bloc $T (scope: $scope) not registered');
    }

    // Wait for any in-progress close to complete. Only the WAIT matters
    // here: a close that threw has already been reported by _closeEntry and
    // left the entry clean, so a fresh instance can be leased.
    if (entry.closingFuture != null) {
      try {
        await entry.closingFuture;
      } catch (_) {}
    }

    return lease<T>(scope: scope);
  }

  /// Access an existing bloc instance without creating or taking ownership.
  ///
  /// **INTERNAL USE ONLY** - This is for framework internals (widgets/tests)
  /// when ownership is already held elsewhere (e.g., by a lease holder).
  /// Never use this in application code.
  ///
  /// Unlike [get], this doesn't throw for leased blocs.
  /// Unlike [lease], this doesn't increment the lease count.
  ///
  /// Throws [StateError] if the bloc is not registered or has no instance.
  @internal
  static T peekExisting<T extends JuiceBloc<BlocState>>({Object? scope}) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null) {
      throw StateError('Bloc $T (scope: $scope) not registered');
    }

    if (entry.instance == null) {
      throw StateError(
        'Bloc $T (scope: $scope) has no active instance. '
        'peekExisting requires the bloc to already exist.',
      );
    }

    return entry.instance as T;
  }

  /// Access an existing bloc instance, returning null if not present.
  ///
  /// **INTERNAL USE ONLY** - This is for framework internals when ownership
  /// is already held elsewhere. Never use this in application code.
  ///
  /// Returns null if the bloc is not registered or has no instance.
  @internal
  static T? maybePeekExisting<T extends JuiceBloc<BlocState>>({Object? scope}) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];

    if (entry == null || entry.instance == null) {
      return null;
    }

    return entry.instance as T;
  }

  static T _getOrCreate<T extends JuiceBloc<BlocState>>(
    BlocId id,
    BlocEntry<T> entry,
  ) {
    // If closing, we have a problem - sync get can't wait
    if (entry.isClosing) {
      throw StateError(
        'Bloc ${id.type} is closing. Use leaseAsync() to wait for close.',
      );
    }

    // Create instance if needed
    if (entry.instance == null) {
      if (entry.constructing) {
        throw StateError(
            'Bloc ${id.type} resolved while its own factory is still running '
            '— a relay or lease of ${id.type} inside its constructor. Create '
            'relays after construction (an initial event\'s use case).');
      }
      entry.constructing = true;
      try {
        entry.instance = entry.factory();
      } finally {
        entry.constructing = false;
      }
      entry.createdAt = DateTime.now();

      // Track bloc creation for leak detection
      LeakDetector.trackBlocCreation(id);

      if (JuiceLoggerConfig.logs(Level.info)) {
        JuiceLoggerConfig.logger.record(JuiceTelemetry(
          JuiceTelemetryKind.blocCreated,
          bloc: typeName(id.type),
          lifecycle: entry.lifecycle,
        ));
      }
    }

    return entry.instance!;
  }

  static void _releaseLease<T extends JuiceBloc<BlocState>>(
    BlocId id,
    T leasedInstance,
  ) {
    // The lease is settled for leak detection whatever happens next — a
    // lease released during or after its bloc's close is not a leak.
    LeakDetector.trackLeaseRelease(id);

    final entry = _entries[id];
    if (entry == null) return;

    // Don't decrement if already closing
    if (entry.isClosing) return;

    // A lease taken on an instance that has since been ended (end<T>(),
    // endFeature) and REPLACED must not touch the new instance's count:
    // _closeEntry zeroed it, and decrementing it here would auto-close a
    // bloc other widgets are still leasing.
    if (!identical(entry.instance, leasedInstance)) {
      if (JuiceLoggerConfig.logs(Level.info)) {
        JuiceLoggerConfig.logger.record(JuiceTelemetry(
          JuiceTelemetryKind.staleLeaseReleased,
          bloc: typeName(id.type),
        ));
      }
      return;
    }

    entry.leaseCount--;

    if (JuiceLoggerConfig.logs(Level.info)) {
      JuiceLoggerConfig.logger.record(JuiceTelemetry(
        JuiceTelemetryKind.leaseReleased,
        bloc: typeName(id.type),
        leaseCount: entry.leaseCount,
      ));
    }

    // Auto-dispose leased blocs when last lease releases
    if (entry.lifecycle == BlocLifecycle.leased && entry.leaseCount <= 0) {
      _closeEntry(id);
    }
  }

  // ============================================================
  // Disposal
  // ============================================================

  /// End a specific bloc instance.
  ///
  /// For [BlocLifecycle.feature] blocs, prefer using [FeatureScope.end].
  static Future<void> end<T extends JuiceBloc<BlocState>>({
    Object? scope,
  }) async {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    await _closeEntry(id);
  }

  /// End all blocs associated with a FeatureScope.
  static Future<void> endFeature(FeatureScope scope) async {
    final futures = <Future<void>>[];

    for (final id in scope.managedBlocs) {
      futures.add(_closeEntry(id));
    }

    await Future.wait(futures);

    if (JuiceLoggerConfig.logs(Level.info)) {
      JuiceLoggerConfig.logger.record(JuiceTelemetry(
        JuiceTelemetryKind.featureScopeEnded,
        scope: scope.name,
        blocCount: scope.managedBlocs.length,
      ));
    }
  }

  /// Dispose all blocs (app shutdown).
  ///
  /// In debug mode, checks for leaked leases and un-ended feature scopes.
  ///
  /// Every registration is gone afterwards, even when a bloc's `close`
  /// threw. Every close is still run to its end, each failure is recorded
  /// (`bloc_close_error`), and the first error reaches the caller.
  static Future<void> endAll() async {
    // Check for leaks before closing
    FeatureScope.debugCheckLeaks();

    // Leak detection in debug mode — BEFORE closing, while the lease counts
    // and instances are still the live ones (_closeEntry zeroes and clears
    // them).
    assert(() {
      final leaks = <String>[];

      for (final entry in _entries.entries) {
        final data = entry.value;

        if (data.lifecycle == BlocLifecycle.leased && data.leaseCount > 0) {
          leaks.add(
            'LEAK: ${entry.key.type} has ${data.leaseCount} unreleased leases',
          );
        }

        if (data.lifecycle == BlocLifecycle.feature && data.instance != null) {
          leaks.add(
            'LEAK: Feature bloc ${entry.key.type} was not ended before shutdown',
          );
        }
      }

      if (leaks.isNotEmpty) {
        debugPrint('=== BlocScope Leak Detection ===');
        for (final leak in leaks) {
          debugPrint(leak);
        }
        debugPrint('================================');
      }

      return true;
    }());

    // Close all blocs
    final futures = <Future<void>>[];
    for (final entry in _entries.entries) {
      if (entry.value.instance != null) {
        futures.add(_closeEntry(entry.key));
      }
    }
    try {
      // Waits for every close, then fails with the first error.
      await Future.wait(futures);
    } finally {
      // A close that threw must not leave the registry as it was: the app
      // is shutting down, and a registration left behind would hand a later
      // `get` a fresh instance of a bloc that was meant to be gone.
      _entries.clear();
    }

    if (JuiceLoggerConfig.logs(Level.info)) {
      JuiceLoggerConfig.logger
          .record(JuiceTelemetry(JuiceTelemetryKind.allBlocsEnded));
    }
  }

  static Future<void> _closeEntry(BlocId id) async {
    final entry = _entries[id];
    if (entry == null || entry.instance == null) return;

    // Already closing? Wait for it.
    if (entry.closingFuture != null) {
      await entry.closingFuture;
      return;
    }

    // Start close
    final bloc = entry.instance!;
    entry.closingFuture = Future.sync(bloc.close);

    try {
      await entry.closingFuture;
    } catch (e, st) {
      // Reported, then rethrown to the caller — but the entry is still
      // cleared below: a close() that throws must not leave closingFuture
      // set, or every later get/lease throws "is closing" and the bloc can
      // never be recreated.
      JuiceLoggerConfig.logger.record(JuiceTelemetry(
        JuiceTelemetryKind.blocCloseFailed,
        bloc: typeName(id.type),
        error: e,
        stackTrace: st,
      ));
      rethrow;
    } finally {
      // Track bloc close for leak detection
      LeakDetector.trackBlocClose(id);

      entry.instance = null;
      entry.closingFuture = null;
      entry.leaseCount = 0;
      entry.createdAt = null;
    }
  }

  // ============================================================
  // Diagnostics
  // ============================================================

  /// Dump all registered blocs and their state (debug only).
  static void debugDump() {
    assert(() {
      debugPrint('=== BlocScope Debug Dump ===');
      for (final entry in _entries.entries) {
        final id = entry.key;
        final data = entry.value;
        debugPrint('''
  ${id.type} (scope: ${id.scopeKey})
    lifecycle: ${data.lifecycle}
    instance: ${data.instance != null ? 'active' : 'null'}
    leaseCount: ${data.leaseCount}
    isClosing: ${data.isClosing}
    createdAt: ${data.createdAt}
''');
      }
      debugPrint('=== End Dump ===');
      return true;
    }());
  }

  /// Get diagnostic info for a specific bloc.
  static BlocDiagnostics? diagnostics<T extends JuiceBloc<BlocState>>({
    Object? scope,
  }) {
    final id = BlocId(T, scope ?? BlocId.globalScope);
    final entry = _entries[id];
    if (entry == null) return null;

    return BlocDiagnostics(
      type: T,
      scope: scope,
      lifecycle: entry.lifecycle,
      isActive: entry.instance != null,
      leaseCount: entry.leaseCount,
      isClosing: entry.isClosing,
      createdAt: entry.createdAt,
    );
  }

  /// Whether anything is registered, in any scope. A test flow asks before
  /// it starts: it resets the scope when it ends.
  @internal
  static bool get hasRegistrations => _entries.isNotEmpty;

  /// Clear all registrations (for testing).
  ///
  /// Every registration is gone afterwards, even when a bloc's `close`
  /// threw — the error still reaches the caller, but a reset that left
  /// registrations behind would fail every test after this one.
  @visibleForTesting
  static Future<void> reset() async {
    try {
      await endAll();
    } finally {
      _entries.clear();
      FeatureScope.resetTracking();
      // ignore: invalid_use_of_visible_for_testing_member
      LeakDetector.reset();
    }
  }
}
