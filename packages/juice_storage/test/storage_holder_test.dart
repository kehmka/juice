import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:juice/juice.dart';
import 'package:juice_storage/src/adapters/adapters.dart';
import 'package:juice_storage/src/cache/cache_index.dart';
import 'package:juice_storage/src/storage_bloc.dart';
import 'package:juice_storage/src/storage_config.dart';
import 'package:juice_storage/src/storage_exceptions.dart';
import 'package:juice_storage/src/storage_holder.dart';
import 'package:juice_storage/src/storage_state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// ONE HOLDER (ISSUES #42, Kevin 2026-11-29). The backends are process-wide,
/// and before 3.1.0 a second `StorageBloc` was wrong without a word. These
/// run against a real SQLite file and real Hive boxes, because the defect
/// lived in what the real handles do: the five cases probed against 3.0.1
/// are each pinned here, with what happens now.
///
/// Hive is opened in a temp directory by [_DirectHive]; the shipped gateway
/// calls `Hive.initFlutter`, which needs a platform channel.
class _DirectHive implements HiveGateway {
  const _DirectHive();

  @override
  Future<void> init(String? path) async {}

  @override
  bool isAdapterRegistered(int typeId) => Hive.isAdapterRegistered(typeId);

  @override
  void registerAdapter(TypeAdapter<dynamic> adapter) =>
      Hive.registerAdapter(adapter);

  @override
  Future<int> openBox(String name) async =>
      (await HiveAdapterFactory.open<dynamic>(name)).length;
}

/// A box whose close waits for [gate], to hold a release open.
class _GatedAdapter extends HiveAdapter<dynamic> {
  _GatedAdapter(super.box, this.gate);
  final Completer<void> gate;

  @override
  Future<void> close() async {
    await gate.future;
    await super.close();
  }
}

/// A box whose close throws after closing, as a failed release step.
class _ThrowingAdapter extends HiveAdapter<dynamic> {
  _ThrowingAdapter(super.box);

  @override
  Future<void> close() async {
    await super.close();
    throw StateError('this box would not close');
  }
}

class _FailingPrefsStore extends SharedPreferencesStorePlatform {
  @override
  Future<bool> clear() async => true;

  @override
  Future<Map<String, Object>> getAll() async =>
      throw StateError('the preferences file is unreadable');

  @override
  Future<bool> remove(String key) async => true;

  @override
  Future<bool> setValue(String valueType, String key, Object value) async =>
      true;
}

class _RecordingLogger implements JuiceLogger {
  final errors = <String>[];

  @override
  void record(JuiceTelemetry e) {
    if (e.isError) errors.add(e.message);
  }

  @override
  void log(String message,
      {Level level = Level.info, Map<String, dynamic>? context}) {
    if (level == Level.error) errors.add(message);
  }

  @override
  void logError(String message, Object error, StackTrace stackTrace,
          {Map<String, dynamic>? context}) =>
      errors.add(message);
}

Matcher _storageException(List<String> parts) => isA<StorageException>()
    .having((e) => e.type, 'type', StorageErrorType.notInitialized)
    .having((e) => e.message, 'message', stringContainsInOrder(parts));

void main() {
  late Directory tempDir;
  late String databasesPath;
  late _RecordingLogger logger;
  final blocs = <StorageBloc>[];
  var run = 0;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    databasesPath = await getDatabasesPath();
    tempDir = await Directory.systemTemp.createTemp('storage_holder_test_');
    Hive.init(tempDir.path);
    CacheIndex.ensureAdapterRegistered();
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    run++;
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
    logger = _RecordingLogger();
    JuiceLoggerConfig.configureLogger(logger);
  });

  tearDown(() async {
    for (final bloc in blocs) {
      try {
        await bloc.close();
      } catch (_) {
        // A test that made a release step throw has already asserted on it;
        // the memoized close hands the same error back here.
      }
    }
    blocs.clear();
    // Every test must leave storage free, or the next one is refused.
    expect(StorageHolder.current, isNull);
    for (final name in ['a', 'b']) {
      await databaseFactory.deleteDatabase('$databasesPath/${name}_$run.db');
    }
    await Hive.deleteFromDisk();
  });

  String db(String name) => '${name}_$run.db';
  bool dbExists(String name) => File('$databasesPath/${db(name)}').existsSync();

  StorageBloc bloc(
    String name, {
    int version = 1,
    List<String> boxes = const [],
    OnDatabaseCreateFn? onCreate,
    OnDatabaseVersionChangeFn? onUpgrade,
  }) {
    final created = StorageBloc(
      config: StorageConfig(
        hiveBoxesToOpen: boxes,
        prefsKeyPrefix: '${name}_',
        sqliteDatabaseName: db(name),
        sqliteDatabaseVersion: version,
        sqliteOnCreate: onCreate ??
            (database, _) => database
                .execute('CREATE TABLE ${name}_rows (id INTEGER PRIMARY KEY)'),
        sqliteOnUpgrade: onUpgrade,
        enableBackgroundCleanup: false,
      ),
      hiveGateway: const _DirectHive(),
    );
    blocs.add(created);
    return created;
  }

  group('a second bloc is refused', () {
    test(
        'initialize throws while another bloc holds storage, names the '
        'holder, and touches no backend', () async {
      final a = bloc('a');
      await a.initialize();
      expect(StorageHolder.current, same(a));

      final b = bloc('b');
      await expectLater(
        b.initialize(),
        throwsA(_storageException([
          'Storage is already held by',
          db('a'),
          'still open',
          db('b'),
        ])),
      );

      // Before 3.1.0 this returned normally with `sqlite` ready, on a's
      // database, and b's own file was never created.
      expect(b.state.isInitialized, isFalse);
      expect(b.state.backendStatus.sqlite, BackendState.uninitialized);
      expect(b.state.lastError!.message, contains(db('a')));
      expect(dbExists('b'), isFalse);
      final refusals =
          logger.errors.where((e) => e.contains('storage: initialize refused'));
      expect(refusals, hasLength(1));
      expect(refusals.single, contains(db('a')));

      // The holder is untouched and still works.
      expect(StorageHolder.current, same(a));
      expect(await a.sqliteInsert('a_rows', {'id': 1}), 1);
    });

    test('the holder may initialize again', () async {
      final a = bloc('a');
      await a.initialize();
      await a.initialize();
      expect(a.state.backendStatus.sqlite, BackendState.ready);
      expect(logger.errors.where((e) => e.contains('refused')), isEmpty);
    });

    test(
        'the refused bloc initializes once the holder has closed, with its '
        'OWN database and prefix', () async {
      final a = bloc('a');
      await a.initialize();
      final b = bloc('b');
      await expectLater(b.initialize(), throwsA(isA<StorageException>()));

      await a.close();
      await b.initialize();

      expect(StorageHolder.current, same(b));
      expect(b.state.isInitialized, isTrue);
      expect(dbExists('b'), isTrue);
      // b's own table, from b's own onCreate. Before 3.1.0 b saw a's.
      expect(b.state.sqliteTables.keys, ['b_rows']);
      expect(await b.sqliteInsert('b_rows', {'id': 7}), 7);
      // b's own prefix. Before 3.1.0 the key was written as `a_k`.
      await b.prefsWrite('k', 'v');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('b_k'), 'v');
      expect(prefs.containsKey('a_k'), isFalse);
    });

    test('while the holder is still closing, the refusal says so', () async {
      final a = bloc('a');
      await a.initialize();
      final gate = Completer<void>();
      HiveAdapterFactory.setForTesting(
          'gated', _GatedAdapter(await Hive.openBox<dynamic>('gated'), gate));

      final closing = a.close();
      // Let the close reach the gated box: the release is under way and
      // the slot is not free yet.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(StorageHolder.current, same(a));

      final b = bloc('b');
      await expectLater(
        b.initialize(),
        throwsA(_storageException(['held by', db('a'), 'still closing'])),
      );

      gate.complete();
      await closing;
      expect(StorageHolder.current, isNull);
      await b.initialize();
      expect(b.state.backendStatus.sqlite, BackendState.ready);
    });

    test('a closed bloc cannot be initialized again', () async {
      final a = bloc('a');
      await a.initialize();
      await a.close();
      // The core refuses a send on a closed bloc before the use case runs;
      // either way nothing may make this bloc the holder again.
      await expectLater(a.initialize(), throwsA(anything));
      expect(StorageHolder.current, isNull);
      expect(() => StorageHolder.claim(a), throwsA(isA<StorageException>()));
    });
  });

  group('close releases what the holder opened', () {
    test(
        'the database, the Hive boxes storage opened, the prefs and secure '
        'adapters, and the slot', () async {
      final a = bloc('a', boxes: ['pins']);
      await a.initialize();
      await a.hiveOpenBox('extra');
      final gateway = SqliteGatewayFactory.instance!;
      expect(gateway.isOpen, isTrue);
      expect(HiveAdapterFactory.openBoxes, containsAll(['pins', 'extra']));
      expect(PrefsAdapterFactory.instance, isNotNull);

      await a.close();

      // Before 3.1.0 every one of these outlived the bloc.
      expect(gateway.isOpen, isFalse);
      expect(SqliteGatewayFactory.instance, isNull);
      expect(HiveAdapterFactory.openBoxes, isEmpty);
      expect(Hive.isBoxOpen('pins'), isFalse);
      expect(Hive.isBoxOpen('extra'), isFalse);
      expect(Hive.isBoxOpen('_juice_cache_metadata'), isFalse);
      expect(PrefsAdapterFactory.instance, isNull);
      expect(SecureAdapterFactory.instance, isNull);
      expect(StorageHolder.current, isNull);
      expect(logger.errors.where((e) => e.contains('close failed')), isEmpty);
    });

    test(
        'the next bloc at a higher version runs its migration (it never '
        'ran before 3.1.0: the gateway outlived close)', () async {
      final a = bloc('a');
      await a.initialize();
      await a.sqliteInsert('a_rows', {'id': 1});
      await a.close();

      var upgradedFrom = -1;
      final next = bloc('a', version: 2, onUpgrade: (database, from, to) async {
        upgradedFrom = from;
        await database.execute('ALTER TABLE a_rows ADD COLUMN note TEXT');
      });
      await next.initialize();

      expect(upgradedFrom, 1);
      final version = await next.sqliteQuery('PRAGMA user_version');
      expect(version.single['user_version'], 2);
      await next.sqliteInsert('a_rows', {'id': 2, 'note': 'migrated'});
      expect(await next.sqliteQuery('SELECT id FROM a_rows ORDER BY id'), [
        {'id': 1},
        {'id': 2},
      ]);
    });

    test(
        'a new bloc after a close has a working cache (before 3.1.0 a '
        'second bloc lost its cache index when the first closed)', () async {
      final a = bloc('a', boxes: ['pins']);
      await a.initialize();
      await a.close();

      final b = bloc('b', boxes: ['pins']);
      await b.initialize();
      await b.hiveWrite('pins', 'k', 'v', ttl: const Duration(hours: 1));
      expect(await b.hiveRead<String>('pins', 'k'), 'v');
    });

    test(
        'a release step that throws does not stop the others; it is '
        'logged and the first error reaches the caller', () async {
      final a = bloc('a', boxes: ['pins']);
      await a.initialize();
      HiveAdapterFactory.setForTesting(
          'bad', _ThrowingAdapter(await Hive.openBox<dynamic>('bad')));
      await a.hiveOpenBox('last');

      await expectLater(
          a.close(),
          throwsA(isA<StateError>().having(
              (e) => e.message, 'message', 'this box would not close')));

      expect(logger.errors,
          contains('storage: close failed to release Hive box "bad"'));
      // The step after the one that threw still ran.
      expect(Hive.isBoxOpen('last'), isFalse);
      expect(HiveAdapterFactory.openBoxes, isEmpty);
      expect(SqliteGatewayFactory.instance, isNull);
      expect(PrefsAdapterFactory.instance, isNull);
      // The bloc closed, and storage is free for the next one.
      expect(a.isClosed, isTrue);
      expect(StorageHolder.current, isNull);
      final b = bloc('b');
      await b.initialize();
      expect(b.state.backendStatus.sqlite, BackendState.ready);
    });

    test('a second close awaits the same release', () async {
      final a = bloc('a');
      await a.initialize();
      final first = a.close();
      final second = a.close();
      expect(second, same(first));
      await Future.wait([first, second]);
      expect(a.isClosed, isTrue);
      expect(StorageHolder.current, isNull);
    });

    test(
        'a mutation sent before close finishes first; one sent after it '
        'is told the bloc is closed', () async {
      final a = bloc('a');
      await a.initialize();

      final before = a.prefsWrite('before', 'kept');
      final closing = a.close();
      final after = a.prefsWrite('after', 'lost');
      // Listened to at once: it fails while the close is still running.
      final afterFails = expectLater(
          after, throwsA(_storageException([db('a'), 'is closed'])));

      await before;
      await closing;
      await afterFails;
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('a_before'), 'kept');
      expect(prefs.containsKey('a_after'), isFalse);
    });

    test('closing a bloc that never held storage releases nothing', () async {
      final a = bloc('a');
      await a.initialize();
      final b = bloc('b');

      await b.close();

      expect(StorageHolder.current, same(a));
      expect(SqliteGatewayFactory.instance!.isOpen, isTrue);
      expect(await a.sqliteInsert('a_rows', {'id': 1}), 1);
      await a.prefsWrite('k', 'v');
    });
  });

  group('an operation on a bloc that is not the holder fails by name', () {
    // Every event but initialization, through the helper an app calls.
    Map<String, Future<Object?> Function(StorageBloc)> operations() => {
          'hiveOpenBox': (b) => b.hiveOpenBox('pins'),
          'hiveCloseBox': (b) => b.hiveCloseBox('pins'),
          'hiveRead': (b) => b.hiveRead<String>('pins', 'k'),
          'hiveWrite': (b) => b.hiveWrite('pins', 'k', 'v'),
          'hiveDelete': (b) => b.hiveDelete('pins', 'k'),
          'hiveKeys': (b) => b.hiveKeys('pins'),
          'prefsRead': (b) => b.prefsRead<String>('k'),
          'prefsWrite': (b) => b.prefsWrite('k', 'v'),
          'prefsDelete': (b) => b.prefsDelete('k'),
          'secureRead': (b) => b.secureRead('k'),
          'secureWrite': (b) => b.secureWrite('k', 'v'),
          'secureDelete': (b) => b.secureDelete('k'),
          'secureClearAll': (b) => b.secureClearAll(),
          'sqliteQuery': (b) => b.sqliteQuery('SELECT * FROM a_rows'),
          'sqliteInsert': (b) => b.sqliteInsert('a_rows', {'id': 99}),
          'sqliteUpdate': (b) => b.sqliteUpdate('a_rows', {'id': 98}),
          'sqliteDelete': (b) => b.sqliteDelete('a_rows'),
          'sqliteRaw': (b) => b.sqliteRaw('DROP TABLE a_rows'),
          'cleanupExpiredCache': (b) => b.cleanupExpiredCache(),
          'clearAll': (b) => b.clearAll(),
        };

    test(
        'while another bloc holds storage: every operation is refused '
        'and names the holder, and the holder\'s data is untouched', () async {
      final a = bloc('a', boxes: ['pins']);
      await a.initialize();
      await a.sqliteInsert('a_rows', {'id': 1});
      await a.hiveWrite('pins', 'k', 'held');
      await a.prefsWrite('k', 'held');

      // Never initialized. Before 3.1.0 it could write to a's database.
      final b = bloc('b');
      for (final entry in operations().entries) {
        await expectLater(
          entry.value(b),
          throwsA(_storageException(
              [db('b'), 'does not hold storage', 'held by', db('a')])),
          reason: entry.key,
        );
      }

      expect(await a.sqliteQuery('SELECT id FROM a_rows'), [
        {'id': 1}
      ]);
      expect(await a.hiveRead<String>('pins', 'k'), 'held');
      expect(await a.prefsRead<String>('k'), 'held');
    });

    test('with no holder: every operation says to call initialize()', () async {
      final b = bloc('b');
      for (final entry in operations().entries) {
        await expectLater(
          entry.value(b),
          throwsA(_storageException(
              ['Storage is not initialized', 'initialize()', db('b')])),
          reason: entry.key,
        );
      }
      expect(dbExists('b'), isFalse);
    });

    test(
        'the test door makes a bloc the holder, and is refused like initialize',
        () async {
      final a = bloc('a');
      a.holdForTesting();
      expect(StorageHolder.current, same(a));
      // A holder whose backend was never opened still says which one.
      await expectLater(
          a.sqliteQuery('SELECT 1'),
          throwsA(isA<StorageException>()
              .having((e) => e.message, 'message', 'SQLite not initialized')));

      final b = bloc('b');
      expect(b.holdForTesting,
          throwsA(_storageException(['held by', db('a'), 'still open'])));
    });
  });

  group('every leg of initialize that fails is logged as an error', () {
    test('SQLite: the open throws; logged, in state, and the rest goes on',
        () async {
      final a = bloc('a',
          onCreate: (_, __) => throw StateError('the schema would not build'));
      await a.initialize();

      expect(a.state.backendStatus.sqlite, BackendState.error);
      expect(a.state.backendStatus.prefs, BackendState.ready);
      expect(a.state.isInitialized, isTrue);
      expect(
          logger.errors,
          contains(allOf(
              contains('storage: sqlite init failed'), contains(db('a')))));
    });

    test('SharedPreferences: the store cannot be read; logged and in state',
        () async {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = _FailingPrefsStore();
      final a = bloc('a');
      await a.initialize();

      expect(a.state.backendStatus.prefs, BackendState.error);
      expect(a.state.backendStatus.sqlite, BackendState.ready);
      expect(logger.errors, contains(contains('storage: prefs init failed')));
    });

    test('secure storage: not available on this platform; logged', () async {
      // No platform channel answers in a unit test, so the probe fails.
      final a = bloc('a');
      await a.initialize();

      expect(a.state.backendStatus.secure, BackendState.error);
      expect(a.state.secureStorageAvailable, isFalse);
      expect(logger.errors,
          contains(contains('storage: secure storage is not available')));
    });
  });
}
