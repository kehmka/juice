import 'package:juice/juice.dart';

import 'cache/cache_index.dart';
import 'storage_config.dart';
import 'storage_events.dart';
import 'storage_holder.dart';
import 'storage_state.dart';
import 'use_cases/use_cases.dart';
import 'adapters/hive_gateway.dart';
import 'adapters/hive_gateway_impl.dart';

/// BLoC for managing local storage operations.
///
/// Provides a unified API for multiple storage backends:
/// - **Hive** - structured local key-value with boxes
/// - **SharedPreferences** - simple key-value storage
/// - **SQLite** - relational database storage
/// - **Secure Storage** - encrypted storage for secrets
///
/// All operations flow through events and use cases. Helper methods are thin
/// wrappers around `sendAndWaitResult()` for convenience.
///
/// ## One bloc holds storage
///
/// The backends are process-wide: one SQLite database, one preferences
/// store, one secure store, one set of Hive boxes. Exactly one `StorageBloc`
/// holds them at a time. [initialize] makes a bloc the holder and THROWS
/// while another bloc holds storage; [close] releases what the holder
/// opened, so the next bloc opens with its own configuration. Every
/// operation on a bloc that is not the holder fails by name. Take the one
/// bloc from `BlocScope` wherever storage is needed.
///
/// ## Example
///
/// ```dart
/// // Setup
/// final storage = StorageBloc(config: StorageConfig(
///   hiveBoxesToOpen: ['cache', 'settings'],
///   prefsKeyPrefix: 'myapp_',
/// ));
///
/// // Initialize first
/// await storage.initialize();
///
/// // Using helper methods (recommended)
/// final theme = await storage.prefsRead<String>('theme');
/// await storage.prefsWrite('theme', 'dark');
///
/// // With TTL (auto-expires after 1 hour)
/// await storage.hiveWrite('cache', 'user_data', userData, ttl: Duration(hours: 1));
///
/// // Secure storage for secrets
/// await storage.secureWrite('auth_token', token);
/// final token = await storage.secureRead('auth_token');
/// ```
class StorageBloc extends JuiceBloc<StorageState> {
  final StorageConfig _config;
  final CacheIndex _cacheIndex;
  bool _cleanupRunning = false;
  Future<void> _storageMutationTail = Future<void>.value();

  /// For testing: allows overriding the current time.
  ///
  /// Setting this propagates to the underlying [CacheIndex], so TTL
  /// expiration checks use the same clock.
  @visibleForTesting
  DateTime Function() get clock => _cacheIndex.clock;
  set clock(DateTime Function() value) => _cacheIndex.clock = value;

  /// Creates a StorageBloc with the given configuration.
  ///
  /// Optionally accepts a [cacheIndex] and a [hiveGateway] for testing;
  /// both default to the shipped implementations.
  factory StorageBloc(
      {required StorageConfig config,
      CacheIndex? cacheIndex,
      HiveGateway? hiveGateway}) {
    final index = cacheIndex ?? CacheIndex();
    return StorageBloc._(
        config: config,
        cacheIndex: index,
        hiveGateway: hiveGateway ?? const HiveGatewayImpl());
  }

  StorageBloc._(
      {required StorageConfig config,
      required CacheIndex cacheIndex,
      required HiveGateway hiveGateway})
      : _config = config,
        _cacheIndex = cacheIndex,
        super(
          const StorageState(),
          _buildUseCases(config, cacheIndex, hiveGateway),
        );

  static List<UseCaseBuilderGenerator> _buildUseCases(
      StorageConfig config, CacheIndex cacheIndex, HiveGateway hive) {
    return [
      // Initialize
      () => UseCaseBuilder(
            typeOfEvent: InitializeStorageEvent,
            useCaseGenerator: () => InitializeUseCase(
                config: config, cacheIndex: cacheIndex, hive: hive),
            concurrency: EventConcurrency.concurrent,
          ),

      // Hive
      () => UseCaseBuilder(
            typeOfEvent: HiveOpenBoxEvent,
            useCaseGenerator: () => HiveOpenBoxUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: HiveCloseBoxEvent,
            useCaseGenerator: () => HiveCloseBoxUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: HiveReadEvent,
            useCaseGenerator: () => HiveReadUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: HiveWriteEvent,
            useCaseGenerator: () => HiveWriteUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: HiveDeleteEvent,
            useCaseGenerator: () => HiveDeleteUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: HiveKeysEvent,
            useCaseGenerator: () => HiveKeysUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),

      // Prefs
      () => UseCaseBuilder(
            typeOfEvent: PrefsReadEvent,
            useCaseGenerator: () => PrefsReadUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: PrefsWriteEvent,
            useCaseGenerator: () => PrefsWriteUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: PrefsDeleteEvent,
            useCaseGenerator: () => PrefsDeleteUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),

      // Secure
      () => UseCaseBuilder(
            typeOfEvent: SecureReadEvent,
            useCaseGenerator: () => SecureReadUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SecureWriteEvent,
            useCaseGenerator: () => SecureWriteUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SecureDeleteEvent,
            useCaseGenerator: () => SecureDeleteUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SecureDeleteAllEvent,
            useCaseGenerator: () => SecureDeleteAllUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),

      // SQLite
      () => UseCaseBuilder(
            typeOfEvent: SqliteQueryEvent,
            useCaseGenerator: () => SqliteQueryUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SqliteInsertEvent,
            useCaseGenerator: () => SqliteInsertUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SqliteUpdateEvent,
            useCaseGenerator: () => SqliteUpdateUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SqliteDeleteEvent,
            useCaseGenerator: () => SqliteDeleteUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: SqliteRawEvent,
            useCaseGenerator: () => SqliteRawUseCase(),
            concurrency: EventConcurrency.concurrent,
          ),

      // Cache management
      () => UseCaseBuilder(
            typeOfEvent: CacheCleanupEvent,
            useCaseGenerator: () => CacheCleanupUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
      () => UseCaseBuilder(
            typeOfEvent: ClearAllEvent,
            useCaseGenerator: () => ClearAllUseCase(cacheIndex: cacheIndex),
            concurrency: EventConcurrency.concurrent,
          ),
    ];
  }

  /// The storage configuration.
  StorageConfig get config => _config;

  /// The cache index for TTL metadata.
  CacheIndex get cacheIndex => _cacheIndex;

  /// Run one storage mutation at a time across every mutation event type.
  ///
  /// Mutation builders intentionally enter this queue concurrently. Enqueuing
  /// before the first await preserves their global send order. Read-only
  /// queries bypass this queue and remain genuinely concurrent.
  Future<void> runStorageMutation(
    Future<void> Function() mutation,
  ) async {
    final previous = _storageMutationTail;
    final done = Completer<void>();
    _storageMutationTail = done.future;

    try {
      await previous;
      await mutation();
    } finally {
      done.complete();
    }
  }

  // ===========================================================================
  // Rebuild Groups
  // ===========================================================================

  /// Rebuild group for initialization status.
  static const String groupInit = 'storage:init';

  /// Rebuild group for SharedPreferences changes.
  static const String groupPrefs = 'storage:prefs';

  /// Rebuild group for secure storage changes.
  static const String groupSecure = 'storage:secure';

  /// Rebuild group for cache metadata changes.
  static const String groupCache = 'storage:cache';

  /// Get rebuild group for a specific Hive box.
  static String groupHive(String boxName) => 'storage:hive:$boxName';

  /// Get rebuild group for a specific SQLite table.
  static String groupSqlite(String tableName) => 'storage:sqlite:$tableName';

  // ===========================================================================
  // Initialization
  // ===========================================================================

  /// Initialize all storage backends.
  ///
  /// This must be called before using any storage operations: an operation
  /// on a bloc that has not been initialized fails.
  /// Optionally starts background cleanup if enabled in config.
  ///
  /// Initializing makes this bloc the holder of the process's storage.
  /// While ANOTHER `StorageBloc` holds it, open or still closing, this
  /// throws a [StorageException] that names the holder, and no backend is
  /// touched. After the holder's [close] completes, this may be called
  /// again.
  ///
  /// Backends initialize independently, and a failure in one does NOT fail
  /// this call: it completes, [StorageState.isInitialized] becomes true, and
  /// the failed backend is reported as [BackendState.error] in
  /// [StorageState.backendStatus] with the cause in [StorageState.lastError].
  /// Check those before relying on a backend. Hive gets one automatic retry
  /// (see [InitializeUseCase]); beyond that, call this again to re-run
  /// initialization.
  Future<void> initialize() async {
    await sendForResult<void>(InitializeStorageEvent(
      groupsToRebuild: {groupInit},
    ));

    // Start background cleanup if enabled
    if (_config.enableBackgroundCleanup) {
      _startBackgroundCleanup();
    }
  }

  // A binding to a periodic stream: the bloc owns it, and a second start
  // replaces the first.
  void _startBackgroundCleanup() {
    bindStream<void>(
      Stream<void>.periodic(_config.cacheCleanupInterval),
      (_) async {
        if (_cleanupRunning) return;
        _cleanupRunning = true;
        try {
          await cleanupExpiredCache();
        } catch (_) {
          // Background cleanup is best-effort; errors are surfaced
          // through state.cacheStats / emitFailure inside the use case.
        } finally {
          _cleanupRunning = false;
        }
      },
      key: _cleanupKey,
    );
  }

  static const _cleanupKey = 'cacheCleanup';

  // ===========================================================================
  // Hive Helpers
  // ===========================================================================

  /// Read a value from Hive.
  ///
  /// Returns null if the key doesn't exist or has expired (TTL).
  Future<T?> hiveRead<T>(String box, String key) async {
    final value =
        await sendForResult<Object?>(HiveReadEvent(box: box, key: key));
    return value as T?;
  }

  /// Write a value to Hive with optional TTL.
  ///
  /// If [ttl] is provided, the entry will automatically expire after the duration.
  Future<void> hiveWrite<T>(
    String box,
    String key,
    T value, {
    Duration? ttl,
  }) async {
    await sendForResult<void>(HiveWriteEvent(
      box: box,
      key: key,
      value: value,
      ttl: ttl,
    ));
  }

  /// Delete a value from Hive.
  Future<void> hiveDelete(String box, String key) async {
    await sendForResult<void>(HiveDeleteEvent(box: box, key: key));
  }

  /// Open a Hive box.
  Future<void> hiveOpenBox(String box, {bool lazy = false}) async {
    await sendForResult<void>(HiveOpenBoxEvent(box: box, lazy: lazy));
  }

  /// Close a Hive box.
  Future<void> hiveCloseBox(String box) async {
    await sendForResult<void>(HiveCloseBoxEvent(box: box));
  }

  /// Get all keys from a Hive box.
  Future<List<String>> hiveKeys(String box) async {
    final keys = await sendForResult<Object?>(HiveKeysEvent(box: box));
    return keys as List<String>;
  }

  // ===========================================================================
  // SharedPreferences Helpers
  // ===========================================================================

  /// Read a value from SharedPreferences.
  ///
  /// Returns null if the key doesn't exist or has expired (TTL).
  Future<T?> prefsRead<T>(String key) async {
    final value = await sendForResult<Object?>(PrefsReadEvent(key: key));
    return value as T?;
  }

  /// Write a value to SharedPreferences with optional TTL.
  Future<void> prefsWrite<T>(String key, T value, {Duration? ttl}) async {
    await sendForResult<void>(
        PrefsWriteEvent(key: key, value: value, ttl: ttl));
  }

  /// Delete a value from SharedPreferences.
  Future<void> prefsDelete(String key) async {
    await sendForResult<void>(PrefsDeleteEvent(key: key));
  }

  // ===========================================================================
  // Secure Storage Helpers
  // ===========================================================================

  /// Read a value from secure storage.
  ///
  /// Returns null if the key doesn't exist.
  Future<String?> secureRead(String key) async {
    final value = await sendForResult<Object?>(SecureReadEvent(key: key));
    return value as String?;
  }

  /// Write a value to secure storage.
  ///
  /// Note: TTL is not supported for secure storage. Secrets require explicit deletion.
  Future<void> secureWrite(String key, String value) async {
    await sendForResult<void>(SecureWriteEvent(key: key, value: value));
  }

  /// Delete a value from secure storage.
  Future<void> secureDelete(String key) async {
    await sendForResult<void>(SecureDeleteEvent(key: key));
  }

  /// Delete all secure storage.
  Future<void> secureClearAll() async {
    await sendForResult<void>(SecureDeleteAllEvent());
  }

  // ===========================================================================
  // SQLite Helpers
  // ===========================================================================

  /// Execute a SQLite query.
  Future<List<Map<String, dynamic>>> sqliteQuery(
    String sql, [
    List<dynamic>? arguments,
  ]) async {
    final value = await sendForResult<Object?>(
      SqliteQueryEvent(sql: sql, arguments: arguments),
    );
    return value as List<Map<String, dynamic>>;
  }

  /// Insert a row into SQLite.
  ///
  /// Returns the row ID of the inserted row.
  Future<int> sqliteInsert(String table, Map<String, dynamic> values) async {
    final value = await sendForResult<Object?>(
      SqliteInsertEvent(table: table, values: values),
    );
    return value as int;
  }

  /// Update rows in SQLite.
  ///
  /// Returns the number of rows affected.
  Future<int> sqliteUpdate(
    String table,
    Map<String, dynamic> values, {
    String? where,
    List<dynamic>? whereArgs,
  }) async {
    final value = await sendForResult<Object?>(SqliteUpdateEvent(
      table: table,
      values: values,
      where: where,
      whereArgs: whereArgs,
    ));
    return value as int;
  }

  /// Delete rows from SQLite.
  ///
  /// Returns the number of rows deleted.
  Future<int> sqliteDelete(
    String table, {
    String? where,
    List<dynamic>? whereArgs,
  }) async {
    final value = await sendForResult<Object?>(SqliteDeleteEvent(
      table: table,
      where: where,
      whereArgs: whereArgs,
    ));
    return value as int;
  }

  /// Execute raw SQL.
  Future<void> sqliteRaw(String sql, [List<dynamic>? arguments]) async {
    await sendForResult<void>(SqliteRawEvent(sql: sql, arguments: arguments));
  }

  // ===========================================================================
  // Cache Management Helpers
  // ===========================================================================

  /// Run cache cleanup immediately.
  ///
  /// Returns the number of entries cleaned.
  Future<int> cleanupExpiredCache() async {
    final value = await sendForResult<Object?>(CacheCleanupEvent(runNow: true));
    return value as int? ?? 0;
  }

  /// Clear all storage (logout scenario).
  Future<void> clearAll(
      [ClearAllOptions options = const ClearAllOptions()]) async {
    await sendForResult<void>(ClearAllEvent(options: options));
  }

  /// Makes this bloc the holder of the process's storage WITHOUT opening a
  /// backend, for a test that puts its own adapters in place.
  ///
  /// Throws as [initialize] does while another bloc holds storage. [close]
  /// then releases the backends as it does for any holder.
  @visibleForTesting
  void holdForTesting() => StorageHolder.claim(this);

  /// Closes the bloc and releases the process's storage if this bloc holds
  /// it: the SQLite database and every Hive box storage opened are closed,
  /// the preferences and secure adapters are dropped, and another
  /// `StorageBloc` may then be initialized.
  ///
  /// Mutations already queued finish first. Every release step runs
  /// whatever an earlier one did; each failure is logged and the first is
  /// rethrown once the bloc has closed.
  @override
  Future<void> close() {
    // Memoized like the core's close: a second caller awaits the same
    // release instead of starting another.
    return _storageClose ??= () async {
      // Stopped here, not left to super.close(): the cache index closes
      // before that, and no cleanup may start against a closed index.
      unbind(_cleanupKey);
      await _storageMutationTail;
      try {
        await StorageHolder.release(this);
      } finally {
        await super.close();
      }
    }();
  }

  Future<void>? _storageClose;
}
