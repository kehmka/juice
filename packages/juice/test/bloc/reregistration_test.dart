import 'package:flutter_test/flutter_test.dart';
import 'package:juice/juice.dart';

/// REGISTERING THE SAME BLOC AGAIN (ISSUES #28). A second `register` with
/// the same lifecycle used to return without a word and drop the new
/// factory: its caller went on running against the first registration. Now
/// no factory is discarded silently. While no instance is live the new
/// registration replaces the earlier one; while one is live it throws.

class _S extends BlocState {
  const _S();
}

class _Tagged extends JuiceBloc<_S> {
  _Tagged(this.tag) : super(const _S(), const []);

  /// Which factory built this instance.
  final String tag;
}

class _SlowClose extends JuiceBloc<_S> {
  _SlowClose(this.tag) : super(const _S(), const []);
  final String tag;

  static Completer<void>? gate;

  @override
  Future<void> close() async {
    await gate?.future;
    await super.close();
  }
}

/// Its own `close` goes on working after the bloc itself has closed (a seam
/// it disposes last): the scope is still closing it.
class _SlowAfterClose extends JuiceBloc<_S> {
  _SlowAfterClose() : super(const _S(), const []);

  static Completer<void>? gate;

  @override
  Future<void> close() async {
    await super.close();
    await gate?.future;
  }
}

/// Registers itself again from inside its own factory.
class _RegistersItself extends JuiceBloc<_S> {
  _RegistersItself() : super(const _S(), const []) {
    BlocScope.register<_RegistersItself>(() => _RegistersItself());
  }
}

class _Capture implements JuiceLogger {
  final records = <JuiceTelemetry>[];

  @override
  void record(JuiceTelemetry e) => records.add(e);

  @override
  void log(String m,
      {Level level = Level.info, Map<String, dynamic>? context}) {}

  @override
  void logError(String m, Object e, StackTrace s,
      {Map<String, dynamic>? context}) {}

  Iterable<JuiceTelemetry> get registrations =>
      records.where((e) => e.kind == JuiceTelemetryKind.blocRegistered);
}

Matcher _refused(String type) => throwsA(isA<StateError>().having(
    (e) => e.message,
    'message',
    allOf(contains(type), contains('already registered'),
        contains('instance is live'))));

void main() {
  setUp(() async {
    await BlocScope.reset();
    _SlowClose.gate = null;
    _SlowAfterClose.gate = null;
  });
  tearDown(() async {
    // A test that failed before opening its gate must not hang the reset.
    final gate = _SlowClose.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    _SlowClose.gate = null;
    final after = _SlowAfterClose.gate;
    if (after != null && !after.isCompleted) after.complete();
    _SlowAfterClose.gate = null;
    LeakDetector.disable();
    JuiceLoggerConfig.configureLogger(DefaultJuiceLogger());
    await BlocScope.reset();
  });

  group('no live instance: the new registration replaces the earlier one', () {
    test('before any instance was created', () {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      BlocScope.register<_Tagged>(() => _Tagged('second'));

      expect(BlocScope.get<_Tagged>().tag, 'second',
          reason: 'was: the second factory was dropped without a word');
    });

    test('after the instance was ended through the scope', () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      final first = BlocScope.get<_Tagged>();
      await BlocScope.end<_Tagged>();

      BlocScope.register<_Tagged>(() => _Tagged('second'));
      final second = BlocScope.get<_Tagged>();

      expect(first.isClosed, isTrue);
      expect(second.tag, 'second');
      expect(second.isClosed, isFalse);
    });

    test(
        'after the instance was closed directly (bloc.close(), the scope '
        'still held it)', () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      final first = BlocScope.get<_Tagged>();
      await first.close();

      BlocScope.register<_Tagged>(() => _Tagged('second'));
      final second = BlocScope.get<_Tagged>();

      expect(second.tag, 'second');
      expect(second.isClosed, isFalse);
    });

    test('a directly closed instance is settled for leak detection', () async {
      BlocScope.enableLeakDetection();
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      final first = BlocScope.get<_Tagged>();
      expect(LeakDetector.unclosedBlocCount, 1);
      await first.close();

      BlocScope.register<_Tagged>(() => _Tagged('second'));

      expect(LeakDetector.unclosedBlocCount, 0,
          reason: 'the replaced entry held the only record of it');
    });

    test('a leased bloc, once its last lease is released', () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'),
          lifecycle: BlocLifecycle.leased);
      final lease = BlocScope.lease<_Tagged>();
      expect(lease.bloc.tag, 'first');
      lease.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(lease.bloc.isClosed, isTrue);

      BlocScope.register<_Tagged>(() => _Tagged('second'),
          lifecycle: BlocLifecycle.leased);
      final again = BlocScope.lease<_Tagged>();

      expect(again.bloc.tag, 'second',
          reason: 'a screen opened a second time gets its own factory');
      again.dispose();
    });

    test(
        'a lease on the replaced instance, released late, does not touch the '
        'new one', () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'),
          lifecycle: BlocLifecycle.leased);
      final stale = BlocScope.lease<_Tagged>();
      await BlocScope.end<_Tagged>();

      BlocScope.register<_Tagged>(() => _Tagged('second'),
          lifecycle: BlocLifecycle.leased);
      final fresh = BlocScope.lease<_Tagged>();
      stale.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(fresh.bloc.isClosed, isFalse);
      expect(BlocScope.diagnostics<_Tagged>()!.leaseCount, 1);
      fresh.dispose();
    });

    test('in a feature scope: replaced, tracked once, closed with the scope',
        () async {
      final scope = FeatureScope('checkout');
      BlocScope.register<_Tagged>(() => _Tagged('first'),
          lifecycle: BlocLifecycle.feature, scope: scope);
      BlocScope.register<_Tagged>(() => _Tagged('second'),
          lifecycle: BlocLifecycle.feature, scope: scope);
      final bloc = BlocScope.get<_Tagged>(scope: scope);

      expect(bloc.tag, 'second');
      expect(scope.managedBlocs, hasLength(1));

      await scope.end();
      expect(bloc.isClosed, isTrue);
    });

    test('into a feature scope that has ended: refused, as a first one is',
        () async {
      final scope = FeatureScope('gone');
      BlocScope.register<_Tagged>(() => _Tagged('first'),
          lifecycle: BlocLifecycle.feature, scope: scope);
      await scope.end();

      expect(
          () => BlocScope.register<_Tagged>(() => _Tagged('second'),
              lifecycle: BlocLifecycle.feature, scope: scope),
          throwsStateError);
    });

    test('another scope key is another registration, untouched', () {
      BlocScope.register<_Tagged>(() => _Tagged('global'));
      BlocScope.register<_Tagged>(() => _Tagged('a'), scope: 'a');
      BlocScope.get<_Tagged>();

      // The global one is live; the keyed one is not.
      BlocScope.register<_Tagged>(() => _Tagged('a2'), scope: 'a');

      expect(BlocScope.get<_Tagged>().tag, 'global');
      expect(BlocScope.get<_Tagged>(scope: 'a').tag, 'a2');
    });
  });

  group('a live instance: the second registration is refused', () {
    test('the error names the bloc, and the live instance stays', () {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      final live = BlocScope.get<_Tagged>();

      expect(() => BlocScope.register<_Tagged>(() => _Tagged('second')),
          _refused('_Tagged'));

      expect(identical(BlocScope.get<_Tagged>(), live), isTrue);
      expect(live.isClosed, isFalse);
    });

    test('the refused factory is not kept for later', () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      BlocScope.get<_Tagged>();
      expect(() => BlocScope.register<_Tagged>(() => _Tagged('second')),
          _refused('_Tagged'));

      await BlocScope.end<_Tagged>();

      expect(BlocScope.get<_Tagged>().tag, 'first',
          reason: 'a refused registration changes nothing');
    });

    test('a leased bloc with a lease out', () {
      BlocScope.register<_Tagged>(() => _Tagged('first'),
          lifecycle: BlocLifecycle.leased);
      final lease = BlocScope.lease<_Tagged>();

      expect(
          () => BlocScope.register<_Tagged>(() => _Tagged('second'),
              lifecycle: BlocLifecycle.leased),
          _refused('_Tagged'));
      lease.dispose();
    });

    test('while the scope is closing it, then accepted once it has closed',
        () async {
      _SlowClose.gate = Completer<void>();
      BlocScope.register<_SlowClose>(() => _SlowClose('first'));
      BlocScope.get<_SlowClose>();
      final ending = BlocScope.end<_SlowClose>();

      expect(() => BlocScope.register<_SlowClose>(() => _SlowClose('second')),
          _refused('_SlowClose'));

      _SlowClose.gate!.complete();
      await ending;
      BlocScope.register<_SlowClose>(() => _SlowClose('third'));
      expect(BlocScope.get<_SlowClose>().tag, 'third');
    });

    test(
        'while the scope still waits on its close, though the bloc itself has '
        'closed', () async {
      _SlowAfterClose.gate = Completer<void>();
      BlocScope.register<_SlowAfterClose>(() => _SlowAfterClose());
      final bloc = BlocScope.get<_SlowAfterClose>();
      final ending = BlocScope.end<_SlowAfterClose>();
      await Future<void>.delayed(Duration.zero);
      expect(bloc.isClosed, isTrue);
      expect(BlocScope.diagnostics<_SlowAfterClose>()!.isClosing, isTrue);

      expect(() => BlocScope.register<_SlowAfterClose>(() => _SlowAfterClose()),
          _refused('_SlowAfterClose'));

      _SlowAfterClose.gate!.complete();
      await ending;
      BlocScope.register<_SlowAfterClose>(() => _SlowAfterClose());
      expect(BlocScope.get<_SlowAfterClose>().isClosed, isFalse);
    });

    test('while a direct close is still running', () async {
      _SlowClose.gate = Completer<void>();
      BlocScope.register<_SlowClose>(() => _SlowClose('first'));
      final bloc = BlocScope.get<_SlowClose>();
      final closing = bloc.close();

      expect(bloc.isClosed, isFalse);
      expect(() => BlocScope.register<_SlowClose>(() => _SlowClose('second')),
          _refused('_SlowClose'));

      _SlowClose.gate!.complete();
      await closing;
    });

    test('from inside the bloc\'s own factory', () {
      BlocScope.register<_RegistersItself>(() => _RegistersItself());

      expect(() => BlocScope.get<_RegistersItself>(),
          _refused('_RegistersItself'));
    });
  });

  group('a different lifecycle', () {
    test('is refused even when no instance is live', () {
      BlocScope.register<_Tagged>(() => _Tagged('first'));

      expect(
          () => BlocScope.register<_Tagged>(() => _Tagged('second'),
              lifecycle: BlocLifecycle.leased),
          throwsA(isA<StateError>().having((e) => e.message, 'message',
              contains('cannot re-register with BlocLifecycle.leased'))));
      expect(BlocScope.get<_Tagged>().tag, 'first');
    });
  });

  group('telemetry', () {
    late _Capture log;
    setUp(() {
      log = _Capture();
      JuiceLoggerConfig.configureLogger(log);
    });

    test('a first registration carries no reason; a replacement says why',
        () async {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      BlocScope.register<_Tagged>(() => _Tagged('second'));
      final bloc = BlocScope.get<_Tagged>();
      await bloc.close();
      BlocScope.register<_Tagged>(() => _Tagged('third'));

      expect(log.registrations.map((e) => e.reason), [
        null,
        'replaced a registration that had no live instance',
        'replaced a registration whose instance had been closed',
      ]);
    });

    test('a refused registration records no registration', () {
      BlocScope.register<_Tagged>(() => _Tagged('first'));
      BlocScope.get<_Tagged>();
      expect(() => BlocScope.register<_Tagged>(() => _Tagged('second')),
          throwsStateError);

      expect(log.registrations, hasLength(1));
    });
  });
}
