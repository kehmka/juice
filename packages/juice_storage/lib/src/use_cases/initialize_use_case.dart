import 'package:juice/juice.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../adapters/adapters.dart';
import '../cache/cache_index.dart';
import '../storage_bloc.dart';
import '../storage_config.dart';
import '../storage_events.dart';
import '../storage_exceptions.dart';
import '../storage_holder.dart';
import '../storage_state.dart';
import 'serialized_storage_mutation_use_case.dart';

/// Use case for initializing all storage backends.
///
/// Initialization is what makes a bloc the holder of the process's storage
/// (see [StorageHolder]). While another bloc holds it, open or still
/// closing, this FAILS before any backend is touched: the event fails with
/// a [StorageException] that names the holder, the same message is logged
/// as an error and left in `lastError`, and `isInitialized` stays false.
///
/// Runs four legs in order — Hive, SharedPreferences, SQLite, secure
/// storage — each guarded independently: a backend that fails to initialize
/// is marked [BackendState.error] with a [StorageError] in `lastError`, and
/// initialization CONTINUES to the next backend. The event succeeds and
/// `isInitialized` becomes true regardless, so callers must read
/// `backendStatus` rather than infer readiness from completion.
///
/// The Hive leg gets ONE bounded retry (300ms delay) before it is declared
/// failed — see the inline note for the stale-lock incident behind it. Watch
/// the log for `storage: hive init failed (attempt 1) — retrying once`
/// (healed) or `storage: hive init failed after retry` (the backend stays in
/// [BackendState.error] until initialization is sent again). All other legs
/// are single-attempt, and each one that fails is logged as an error too.
///
/// [hive] is the [HiveGateway] the Hive leg runs over. It defaults to the
/// shipped [HiveGatewayImpl] and exists so tests can inject a fake.
class InitializeUseCase
    extends SerializedStorageMutationUseCase<InitializeStorageEvent> {
  final StorageConfig config;
  final CacheIndex cacheIndex;
  final HiveGateway hive;

  InitializeUseCase(
      {required this.config,
      required this.cacheIndex,
      this.hive = const HiveGatewayImpl()});

  // This is the use case that claims the slot the others check.
  @override
  bool get requiresHolder => false;

  @override
  Future<void> executeMutation(InitializeStorageEvent event) async {
    try {
      StorageHolder.claim(bloc);
    } on StorageException catch (e, st) {
      JuiceLoggerConfig.logger
          .logError('storage: initialize refused. ${e.message}', e, st);
      emitFailure(
        newState: bloc.state.copyWith(
          lastError: StorageError(
            message: e.message,
            type: e.type,
            timestamp: DateTime.now(),
          ),
        ),
        groupsToRebuild: {StorageBloc.groupInit},
        error: e,
        errorStackTrace: st,
      );
      event.fail(e, st);
      return;
    }

    try {
      var status = const StorageBackendStatus();

      // 1. Initialize Hive — with ONE bounded retry. A process killed
      // mid-write (a dev kill, an OS jetsam) can leave a stale box lock
      // that fails exactly one cold boot; the app then ran a whole
      // session with hive dead and every cache/prefs consumer throwing
      // "CacheIndex not initialized" (observed 2026-09-01, first boot
      // after the process was killed mid-write). One short-delay retry heals the
      // transient class; a real failure still fails — LOUDLY, in the log
      // as well as the state.
      status = status.copyWith(hive: BackendState.initializing);
      emitUpdate(
        newState: bloc.state.copyWith(backendStatus: status),
        groupsToRebuild: {StorageBloc.groupInit},
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await hive.init(config.hivePath);

          // Register adapters
          for (final adapter in config.hiveAdapters) {
            if (!hive.isAdapterRegistered(adapter.typeId)) {
              hive.registerAdapter(adapter);
            }
          }

          // Initialize CacheIndex (uses Hive internally, must be after
          // Hive.initFlutter). Must happen before opening user boxes so
          // TTL tracking is ready.
          await cacheIndex.init();

          // Open configured boxes
          final hiveBoxes = <String, BoxInfo>{};
          for (final boxName in config.hiveBoxesToOpen) {
            hiveBoxes[boxName] = BoxInfo(
              name: boxName,
              entryCount: await hive.openBox(boxName),
            );
          }

          status = status.copyWith(hive: BackendState.ready);
          emitUpdate(
            newState: bloc.state
                .copyWith(backendStatus: status, hiveBoxes: hiveBoxes),
            groupsToRebuild: {StorageBloc.groupInit},
          );
          break;
        } catch (e, st) {
          if (attempt == 0) {
            JuiceLoggerConfig.logger.log(
                'storage: hive init failed (attempt 1) — retrying once: $e');
            await Future<void>.delayed(const Duration(milliseconds: 300));
            continue;
          }
          JuiceLoggerConfig.logger.logError(
              'storage: hive init failed after retry — the hive-backed '
              'cache is DEAD this session',
              e,
              st);
          status = status.copyWith(hive: BackendState.error);
          emitUpdate(
            newState: bloc.state.copyWith(
              backendStatus: status,
              lastError: StorageError(
                message: 'Hive initialization failed: $e',
                type: StorageErrorType.backendNotAvailable,
                timestamp: DateTime.now(),
              ),
            ),
            groupsToRebuild: {StorageBloc.groupInit},
          );
        }
      }

      // 2. Initialize SharedPreferences
      try {
        status = status.copyWith(prefs: BackendState.initializing);
        emitUpdate(
          newState: bloc.state.copyWith(backendStatus: status),
          groupsToRebuild: {StorageBloc.groupInit},
        );

        final prefs = await SharedPreferences.getInstance();
        PrefsAdapterFactory.init(
          prefs: prefs,
          keyPrefix: config.prefsKeyPrefix,
        );

        status = status.copyWith(prefs: BackendState.ready);
        emitUpdate(
          newState: bloc.state.copyWith(backendStatus: status),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      } catch (e, st) {
        JuiceLoggerConfig.logger.logError(
            'storage: prefs init failed. SharedPreferences is DEAD this '
            'session',
            e,
            st);
        status = status.copyWith(prefs: BackendState.error);
        emitUpdate(
          newState: bloc.state.copyWith(
            backendStatus: status,
            lastError: StorageError(
              message: 'SharedPreferences initialization failed: $e',
              type: StorageErrorType.backendNotAvailable,
              timestamp: DateTime.now(),
            ),
          ),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      }

      // 3. Initialize SQLite
      try {
        status = status.copyWith(sqlite: BackendState.initializing);
        emitUpdate(
          newState: bloc.state.copyWith(backendStatus: status),
          groupsToRebuild: {StorageBloc.groupInit},
        );

        final gateway = await SqliteGatewayFactory.init(
          databaseName: config.sqliteDatabaseName,
          version: config.sqliteDatabaseVersion,
          onCreate: config.sqliteOnCreate,
          onUpgrade: config.sqliteOnUpgrade,
        );

        // Get table info
        final tableNames = await gateway.getTableNames();
        final sqliteTables = <String, TableInfo>{};
        for (final name in tableNames) {
          final count = await gateway.getRowCount(name);
          sqliteTables[name] = TableInfo(name: name, rowCount: count);
        }

        status = status.copyWith(sqlite: BackendState.ready);
        emitUpdate(
          newState: bloc.state
              .copyWith(backendStatus: status, sqliteTables: sqliteTables),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      } catch (e, st) {
        JuiceLoggerConfig.logger.logError(
            'storage: sqlite init failed. The database '
            '"${config.sqliteDatabaseName}" is DEAD this session',
            e,
            st);
        status = status.copyWith(sqlite: BackendState.error);
        emitUpdate(
          newState: bloc.state.copyWith(
            backendStatus: status,
            lastError: StorageError(
              message: 'SQLite initialization failed: $e',
              type: StorageErrorType.sqliteError,
              timestamp: DateTime.now(),
            ),
          ),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      }

      // 4. Initialize Secure Storage
      try {
        status = status.copyWith(secure: BackendState.initializing);
        emitUpdate(
          newState: bloc.state.copyWith(backendStatus: status),
          groupsToRebuild: {StorageBloc.groupInit},
        );

        final isAvailable = await SecureAdapterFactory.isAvailable();
        if (isAvailable) {
          SecureAdapterFactory.init(
            iOSOptions: config.secureStorageIOS,
            androidOptions: config.secureStorageAndroid,
          );
          status = status.copyWith(secure: BackendState.ready);
        } else {
          // The probe swallows its own error, so there is no cause to
          // attach: its write-and-delete test did not complete.
          JuiceLoggerConfig.logger.log(
              'storage: secure storage is not available on this platform. '
              'Secure operations are DEAD this session',
              level: Level.error);
          status = status.copyWith(secure: BackendState.error);
        }

        emitUpdate(
          newState: bloc.state.copyWith(
            backendStatus: status,
            secureStorageAvailable: isAvailable,
          ),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      } catch (e, st) {
        JuiceLoggerConfig.logger.logError(
            'storage: secure storage init failed. Secure operations are '
            'DEAD this session',
            e,
            st);
        status = status.copyWith(secure: BackendState.error);
        emitUpdate(
          newState: bloc.state.copyWith(
            backendStatus: status,
            secureStorageAvailable: false,
            lastError: StorageError(
              message: 'Secure storage initialization failed: $e',
              type: StorageErrorType.platformNotSupported,
              timestamp: DateTime.now(),
            ),
          ),
          groupsToRebuild: {StorageBloc.groupInit},
        );
      }

      // Mark as initialized (preserve lastError if a backend failed)
      emitUpdate(
        newState: bloc.state.copyWith(isInitialized: true),
        groupsToRebuild: {StorageBloc.groupInit},
      );

      event.succeed(null);
    } catch (e, st) {
      emitFailure(
        error: e,
        errorStackTrace: st,
      );
      event.fail(
        StorageException(
          'Initialization failed',
          type: StorageErrorType.backendNotAvailable,
          cause: e,
        ),
        st,
      );
    }
  }
}
