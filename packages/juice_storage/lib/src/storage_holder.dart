import 'package:juice/juice.dart';

import 'adapters/adapters.dart';
import 'storage_bloc.dart';
import 'storage_exceptions.dart';
import 'storage_state.dart';

/// The one [StorageBloc] that holds this process's storage (internal).
///
/// The backends live in process-wide slots: one SQLite gateway, one prefs
/// adapter, one secure adapter, one map of Hive boxes. Before 3.1.0 any
/// number of blocs could reach them, and a second bloc was wrong without a
/// word: it read and wrote the first bloc's database while its own state
/// said `ready`, its migration never ran, its prefs prefix was ignored
/// (ISSUES #42). So exactly one bloc holds them:
///
/// - `initialize()` claims the slot. A second bloc's claim THROWS while
///   the holder is open or still closing, and the message names the holder.
/// - `close()` releases what the holder opened and frees the slot, whatever
///   else fails. The next bloc opens with its own configuration.
/// - Every operation on a bloc that is not the holder fails by name.
class StorageHolder {
  StorageHolder._();

  static StorageBloc? _holder;

  // True from the moment the holder starts releasing until the slot is
  // free: a claim in that window is refused as "still closing".
  static bool _releasing = false;

  // A bloc whose close has reached the release. It never holds again.
  static final Expando<bool> _closed = Expando<bool>('storage closed');

  /// The bloc that holds storage, or null.
  static StorageBloc? get current => _holder;

  /// Makes [bloc] the holder. A no-op when it already is.
  ///
  /// Throws a [StorageException] that names the holder when another bloc
  /// holds storage, and one that says so when [bloc] is closed.
  static void claim(StorageBloc bloc) {
    if (_closed[bloc] == true) {
      throw StorageException(
        '${describe(bloc)} is closed and cannot be initialized.',
        type: StorageErrorType.notInitialized,
      );
    }
    final holder = _holder;
    if (holder == null) {
      _holder = bloc;
      return;
    }
    if (identical(holder, bloc)) return;
    throw StorageException(
      'Storage is already held by ${describe(holder)}, which is '
      '${_releasing ? 'still closing' : 'still open'}. One StorageBloc holds '
      'storage for the process: use that bloc, or await its close() before '
      'initializing ${describe(bloc)}.',
      type: StorageErrorType.notInitialized,
    );
  }

  /// Why [bloc] may not run a storage operation, or null when it holds
  /// storage.
  static StorageException? refusalFor(StorageBloc bloc) {
    if (_closed[bloc] == true) {
      return StorageException(
        '${describe(bloc)} is closed.',
        type: StorageErrorType.notInitialized,
      );
    }
    final holder = _holder;
    if (identical(holder, bloc)) return null;
    if (holder == null) {
      return StorageException(
        'Storage is not initialized: call initialize() on '
        '${describe(bloc)} first.',
        type: StorageErrorType.notInitialized,
      );
    }
    return StorageException(
      '${describe(bloc)} does not hold storage: it is held by '
      '${describe(holder)}. One StorageBloc holds storage for the process; '
      'this operation was not run.',
      type: StorageErrorType.notInitialized,
    );
  }

  /// Closes [bloc]'s cache index and, when [bloc] is the holder, releases
  /// what it opened and frees the slot.
  ///
  /// Every step runs whatever an earlier one did. Each failure is logged;
  /// the first is rethrown after the slot is free.
  static Future<void> release(StorageBloc bloc) async {
    // Before the first await: an operation queued behind this close must
    // find the bloc closed, not run against handles being released.
    _closed[bloc] = true;
    final holding = identical(_holder, bloc);
    if (holding) _releasing = true;

    Object? firstError;
    StackTrace? firstStack;
    Future<void> step(String what, Future<void> Function() run) async {
      try {
        await run();
      } catch (error, stackTrace) {
        JuiceLoggerConfig.logger.logError(
            'storage: close failed to release $what', error, stackTrace);
        firstError ??= error;
        firstStack ??= stackTrace;
      }
    }

    try {
      // The index is the bloc's own, holder or not. It closes before the
      // slot is free: its box has one fixed name, and the next holder
      // opens that same box.
      await step('the cache index', bloc.cacheIndex.close);
      if (holding) {
        await step('the SQLite database', SqliteGatewayFactory.close);
        for (final box in HiveAdapterFactory.openBoxes.toList()) {
          await step('Hive box "$box"', () => HiveAdapterFactory.close(box));
        }
        PrefsAdapterFactory.reset();
        SecureAdapterFactory.reset();
      }
    } finally {
      if (holding) {
        _holder = null;
        _releasing = false;
      }
    }

    final error = firstError;
    if (error != null) Error.throwWithStackTrace(error, firstStack!);
  }

  /// A bloc named for a message: its identity and what it was configured
  /// to open.
  static String describe(StorageBloc bloc) {
    final id = identityHashCode(bloc).toRadixString(16);
    return 'StorageBloc#$id (database "${bloc.config.sqliteDatabaseName}", '
        'prefs prefix "${bloc.config.prefsKeyPrefix}")';
  }
}

/// The check every storage use case but initialization runs first.
mixin HeldStorage<TEvent extends ResultEvent<dynamic>>
    on BlocUseCase<StorageBloc, TEvent> {
  /// True when the bloc holds storage. Otherwise [event] has been failed
  /// with the reason, and the caller returns without touching a backend.
  bool holdsStorage(TEvent event) {
    final refusal = StorageHolder.refusalFor(bloc);
    if (refusal == null) return true;
    final stackTrace = StackTrace.current;
    emitFailure(error: refusal, errorStackTrace: stackTrace);
    event.fail(refusal, stackTrace);
    return false;
  }
}
