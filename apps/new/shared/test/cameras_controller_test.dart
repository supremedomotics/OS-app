import 'dart:async';

import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

/// A repository whose every read the test completes by hand, so ordering is explicit.
class _Hub {
  final calls = <Completer<Map<String, dynamic>>>[];
  Future<Map<String, dynamic>> get(String path) {
    final c = Completer<Map<String, dynamic>>();
    calls.add(c);
    return c.future;
  }

  CamerasRepository get repo => CamerasRepository(get);
}

Map<String, dynamic> _cams(List<String> ids) => {
      'cameras': [for (final i in ids) {'id': i, 'name': 'Cam $i', 'roomId': 'r-$i', 'streamUrl': 'rtsp://u:p@h/$i'}]
    };

Future<void> _tick() => Future<void>.delayed(Duration.zero);

/// A timer the test fires by hand: the reconnect deadline becomes deterministic, no real waiting.
class _ManualTimer implements Timer {
  final Duration after;
  final void Function() _fire;
  bool _active = true;
  bool cancelled = false;
  _ManualTimer(this.after, this._fire);
  void fire() {
    if (!_active) return; // a cancelled/finished timer never fires, as a real one
    _active = false;
    _fire();
  }

  @override
  void cancel() {
    _active = false;
    cancelled = true;
  }

  @override
  bool get isActive => _active;
  @override
  int get tick => 0;
}

class _Clock {
  final timers = <_ManualTimer>[];
  Timer start(Duration d, void Function() f) {
    final t = _ManualTimer(d, f);
    timers.add(t);
    return t;
  }

  Iterable<_ManualTimer> get live => timers.where((t) => t.isActive);
}

const _reconnecting = HubConnectionState(ConnectionStatus.reconnecting);
const _connected = HubConnectionState(ConnectionStatus.connectedLocal);
const _authFailed = HubConnectionState(ConnectionStatus.authenticationFailed);
const _offline = HubConnectionState(ConnectionStatus.offline);


void main() {
  group('states', () {
    test('loading → loaded', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      expect(c.state.status, CameraListStatus.loading);
      hub.calls.single.complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
      expect(c.state.cameras.map((x) => x.id), ['a', 'b']);
      expect(c.state.byId('b')?.name, 'Cam b');
      expect(c.state.inRoom('r-a').map((x) => x.id), ['a']);
      await c.dispose();
    });

    test('loading → empty, and loading → error for each failure', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      hub.calls.single.complete(_cams([]));
      await _tick();
      expect(c.state.status, CameraListStatus.empty);
      await c.dispose();

      final failures = {
        StateError('read failed: 401 x'): CamerasFailure.authExpired,
        StateError('read failed: 403 x'): CamerasFailure.notPermitted,
        StateError('No active Hub connection'): CamerasFailure.unreachable,
        const FormatException('x'): CamerasFailure.malformed,
      };
      for (final e in failures.entries) {
        final h = _Hub();
        final k = CamerasController(h.repo);
        h.calls.single.completeError(e.key);
        await _tick();
        expect(k.state.status, CameraListStatus.error);
        expect(k.state.failure, e.value);
        expect(k.state.cameras, isEmpty);
        await k.dispose();
      }
    });

    test('refresh keeps the list on screen while it re-reads, then replaces it', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      final seen = <CameraListState>[];
      final sub = c.changes.listen(seen.add);
      unawaited(c.refresh());
      expect(c.state.refreshing, isTrue);
      expect(c.state.cameras.map((x) => x.id), ['a']);
      hub.calls[1].complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.refreshing, isFalse);
      expect(c.state.cameras.map((x) => x.id), ['a', 'b']);
      await sub.cancel();
      await c.dispose();
    });

    test('a failed refresh after a good list shows the error, not the stale cameras', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      unawaited(c.refresh());
      hub.calls[1].completeError(StateError('read failed: 401'));
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      expect(c.state.cameras, isEmpty);
    });

    test('retry from an error goes back through loading', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      hub.calls[0].completeError(StateError('No active Hub connection'));
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      unawaited(c.refresh());
      expect(c.state.status, CameraListStatus.loading);
      hub.calls[1].complete(_cams(['a']));
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
    });
  });

  group('cancellation and ordering', () {
    test('a slow older refresh cannot overwrite a newer one', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      unawaited(c.refresh()); // older
      unawaited(c.refresh()); // newer
      hub.calls[2].complete(_cams(['new']));
      await _tick();
      hub.calls[1].complete(_cams(['old']));
      await _tick();
      expect(c.state.cameras.map((x) => x.id), ['new']);
    });

    test('dispose abandons an in-flight read: nothing is emitted, nothing retained', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo);
      final seen = <CameraListState>[];
      c.changes.listen(seen.add);
      await c.dispose();
      hub.calls.single.complete(_cams(['a']));
      await _tick();
      expect(seen, isEmpty);
      expect(c.state.cameras, isEmpty);
      expect(c.isDisposed, isTrue);
      await c.refresh(); // harmless after dispose
      expect(hub.calls, hasLength(1), reason: 'a disposed controller makes no further request');
    });

    test('dispose is idempotent', () async {
      final c = CamerasController(_Hub().repo);
      await c.dispose();
      await c.dispose();
    });
  });

  group('Home isolation', () {
    test('a read still in flight for Home A never shows up in Home B', () async {
      final hubA = _Hub();
      final a = CamerasController(hubA.repo); // Home A is active, its read is slow
      // The user switches Homes: A's controller is disposed, B's is built.
      await a.dispose();
      final hubB = _Hub();
      final b = CamerasController(hubB.repo);
      final seenB = <CameraListState>[];
      b.changes.listen(seenB.add);
      hubB.calls.single.complete(_cams(['b1']));
      // …and only now does A's answer arrive.
      hubA.calls.single.complete(_cams(['a1', 'a2']));
      await _tick();
      expect(b.state.cameras.map((x) => x.id), ['b1']);
      expect(seenB.expand((s) => s.cameras).map((x) => x.id), isNot(contains('a1')));
      expect(a.state.cameras, isEmpty);
      await b.dispose();
    });

    test('each controller reads through its own Home\'s connection only', () async {
      final seen = <String>[];
      CamerasController make(String home) => CamerasController(CamerasRepository((p) async {
            seen.add('$home:$p');
            return _cams(['$home-cam']);
          }));
      final a = make('A');
      await _tick();
      await a.dispose();
      final b = make('B');
      await _tick();
      expect(seen, ['A:v1/cameras', 'B:v1/cameras']);
      expect(b.state.cameras.single.id, 'B-cam');
      await b.dispose();
    });
  });

  group('connection awareness', () {
    test('waits for an authenticated connection, reads once, re-reads after a reconnect', () async {
      final hub = _Hub();
      final conn = StreamController<HubConnectionState>.broadcast();
      final c = CamerasController(hub.repo, connection: conn.stream);
      conn.add(const HubConnectionState(ConnectionStatus.connectingLocal));
      await _tick();
      expect(hub.calls, isEmpty, reason: 'not connected yet: no request');
      expect(c.state.status, CameraListStatus.loading);

      conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      await _tick();
      expect(hub.calls, hasLength(1), reason: 'a repeated "connected" is one read');
      hub.calls[0].complete(_cams(['a']));
      await _tick();

      conn.add(const HubConnectionState(ConnectionStatus.reconnecting));
      conn.add(const HubConnectionState(ConnectionStatus.connectedRemote));
      await _tick();
      expect(hub.calls, hasLength(2));
      hub.calls[1].complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.cameras, hasLength(2));
      await c.dispose();
      await conn.close();
    });

    test('a rejected authorization clears the cameras, shows authExpired, and drops a late answer', () async {
      final hub = _Hub();
      final conn = StreamController<HubConnectionState>.broadcast();
      final c = CamerasController(hub.repo, connection: conn.stream);
      conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      await _tick();
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      expect(c.state.cameras, hasLength(1));

      unawaited(c.refresh());
      conn.add(const HubConnectionState(ConnectionStatus.authenticationFailed));
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      expect(c.state.failure, CamerasFailure.authExpired);
      expect(c.state.cameras, isEmpty);
      hub.calls[1].complete(_cams(['late']));
      await _tick();
      expect(c.state.status, CameraListStatus.error, reason: 'the answer of the rejected session is not applied');
      await c.dispose();
      await conn.close();
    });

    test('an initial connected state reads at once; an initial offline state is reported, not an endless spinner', () async {
      final hub = _Hub();
      final c = CamerasController(hub.repo,
          connection: const Stream.empty(), initial: const HubConnectionState(ConnectionStatus.connectedLocal));
      await _tick();
      expect(hub.calls, hasLength(1));
      await c.dispose();

      final off = CamerasController(_Hub().repo,
          connection: const Stream.empty(), initial: const HubConnectionState(ConnectionStatus.offline));
      expect(off.state.failure, CamerasFailure.unreachable);
      await off.dispose();
    });
  });

  group('M1 — an initial load does not stay "loading" while the connection is reconnecting', () {
    late _Hub hub;
    late _Clock clock;
    late StreamController<HubConnectionState> conn;
    CamerasController make({HubConnectionState? initial = _reconnecting}) =>
        CamerasController(hub.repo, connection: conn.stream, initial: initial, reconnectGrace: const Duration(seconds: 15), startTimer: clock.start);

    setUp(() {
      hub = _Hub();
      clock = _Clock();
      conn = StreamController<HubConnectionState>.broadcast();
    });
    tearDown(() => conn.close());

    test('starts reconnecting: still loading, no request, one deadline armed with the grace period', () async {
      final c = make();
      expect(c.state.status, CameraListStatus.loading);
      expect(hub.calls, isEmpty);
      expect(clock.live, hasLength(1));
      expect(clock.live.single.after, const Duration(seconds: 15));
      await c.dispose();
    });

    test('further transient states do not restart or add deadlines (the wait is bounded from the first)', () async {
      final c = make();
      conn.add(const HubConnectionState(ConnectionStatus.connectingLocal));
      conn.add(const HubConnectionState(ConnectionStatus.authenticating));
      conn.add(_reconnecting);
      await _tick();
      expect(clock.timers, hasLength(1));
      await c.dispose();
    });

    test('reconnection before the deadline: the deadline is cancelled and the cameras load normally', () async {
      final c = make();
      conn.add(_connected);
      await _tick();
      expect(clock.live, isEmpty);
      expect(clock.timers.single.cancelled, isTrue);
      expect(hub.calls, hasLength(1));
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
      clock.timers.single.fire(); // a deadline that already lost the race changes nothing
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
      await c.dispose();
    });

    test('the deadline passes without a connection: "unavailable" (unreachable, NOT an authorization error), and no request was made', () async {
      final c = make();
      final seen = <CameraListState>[];
      c.changes.listen(seen.add);
      clock.live.single.fire();
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      expect(c.state.failure, CamerasFailure.unreachable);
      expect(seen.map((s) => s.failure), isNot(contains(CamerasFailure.authExpired)));
      expect(hub.calls, isEmpty);
      await c.dispose();
    });

    test('retry after the deadline while it is still reconnecting: waits again (bounded), asks nobody; then it loads when connected', () async {
      final c = make();
      clock.live.single.fire();
      await _tick();
      expect(c.state.failure, CamerasFailure.unreachable);

      unawaited(c.refresh()); // "Try again"
      expect(c.state.status, CameraListStatus.loading);
      expect(clock.live, hasLength(1), reason: 'a fresh bounded wait');
      expect(hub.calls, isEmpty, reason: 'no request over a connection that is not there');

      conn.add(_connected);
      await _tick();
      expect(hub.calls, hasLength(1));
      hub.calls[0].complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.cameras, hasLength(2));
      await c.dispose();
    });

    test('a second retry that also times out ends in "unavailable" again (never stuck)', () async {
      final c = make();
      clock.live.single.fire();
      await _tick();
      unawaited(c.refresh());
      clock.live.single.fire();
      await _tick();
      expect(c.state.failure, CamerasFailure.unreachable);
      await c.dispose();
    });

    test('a list already on screen is kept through a reconnect (no deadline, no flash), and re-read when connected', () async {
      final c = make(initial: _connected);
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      final seen = <CameraListState>[];
      c.changes.listen(seen.add);
      conn.add(_reconnecting);
      await _tick();
      expect(clock.live, isEmpty);
      expect(c.state.cameras.map((x) => x.id), ['a']);
      expect(seen, isEmpty);
      conn.add(_connected);
      await _tick();
      expect(hub.calls, hasLength(2));
      hub.calls[1].complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.cameras, hasLength(2));
      await c.dispose();
    });

    test('authorization rejected while waiting: authExpired (distinct), deadline cancelled', () async {
      final c = make();
      conn.add(_authFailed);
      await _tick();
      expect(c.state.failure, CamerasFailure.authExpired);
      expect(clock.live, isEmpty);
      await c.dispose();
    });

    test('offline while waiting: "unavailable" at once and the deadline is cancelled', () async {
      final c = make();
      conn.add(_offline);
      await _tick();
      expect(c.state.failure, CamerasFailure.unreachable);
      expect(clock.live, isEmpty);
      await c.dispose();
    });

    test('disposal while waiting: the deadline is cancelled and nothing is ever emitted or requested', () async {
      final c = make();
      final seen = <CameraListState>[];
      c.changes.listen(seen.add);
      await c.dispose();
      expect(clock.timers.single.cancelled, isTrue);
      clock.timers.single.fire();
      conn.add(_connected);
      await _tick();
      expect(seen, isEmpty);
      expect(hub.calls, isEmpty);
      expect(c.state.cameras, isEmpty);
    });

    test('after a Home change the OLD Home\'s deadline cannot touch the new Home', () async {
      final a = make(); // Home A, waiting for its connection
      final clockB = _Clock();
      final connB = StreamController<HubConnectionState>.broadcast();
      final hubB = _Hub();
      await a.dispose(); // the switch: A's controller goes, B's is built
      final b = CamerasController(hubB.repo, connection: connB.stream, initial: _connected, startTimer: clockB.start);
      hubB.calls[0].complete(_cams(['b1']));
      await _tick();
      final seenB = <CameraListState>[];
      b.changes.listen(seenB.add);
      clock.timers.single.fire(); // A's old deadline fires late
      await _tick();
      expect(b.state.cameras.map((x) => x.id), ['b1']);
      expect(seenB, isEmpty);
      await b.dispose();
      await connB.close();
    });
  });

  group('M2 — a refresh is connection-aware and never downgrades a specific error', () {
    late _Hub hub;
    late _Clock clock;
    late StreamController<HubConnectionState> conn;
    CamerasController make(HubConnectionState initial) =>
        CamerasController(hub.repo, connection: conn.stream, initial: initial, startTimer: clock.start);

    setUp(() {
      hub = _Hub();
      clock = _Clock();
      conn = StreamController<HubConnectionState>.broadcast();
    });
    tearDown(() => conn.close());

    test('authExpired stays authExpired when a refresh is requested while disconnected, and nothing is requested', () async {
      final c = make(_authFailed);
      expect(c.state.failure, CamerasFailure.authExpired);
      final seen = <CameraListState>[];
      c.changes.listen(seen.add);
      await c.refresh();
      await c.refresh(quiet: true);
      await _tick();
      expect(c.state.failure, CamerasFailure.authExpired);
      expect(seen, isEmpty, reason: 'no loading flash, no downgrade');
      expect(hub.calls, isEmpty);
      await c.dispose();
    });

    test('authExpired also holds when the connection is merely reconnecting (e.g. while the token is being renewed)', () async {
      final c = make(_authFailed);
      conn.add(_reconnecting);
      await _tick();
      await c.refresh();
      expect(c.state.failure, CamerasFailure.authExpired);
      expect(hub.calls, isEmpty);
      await c.dispose();
    });

    test('a refresh requested while the connection is DOWN issues no API request, in any state', () async {
      // loaded
      final c = make(_connected);
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      conn.add(_reconnecting);
      await _tick();
      final before = hub.calls.length;
      await c.refresh();
      await c.refresh(quiet: true);
      expect(hub.calls.length, before);
      expect(c.state.status, CameraListStatus.loaded);
      expect(c.state.refreshing, isFalse);
      expect(c.state.cameras.map((x) => x.id), ['a']);
      await c.dispose();

      // empty
      final h2 = _Hub();
      final conn2 = StreamController<HubConnectionState>.broadcast();
      final e = CamerasController(h2.repo, connection: conn2.stream, initial: _connected);
      h2.calls[0].complete(_cams([]));
      await _tick();
      conn2.add(_offline);
      await _tick();
      await e.refresh();
      expect(h2.calls, hasLength(1));
      expect(e.state.status, CameraListStatus.empty);
      await e.dispose();
      await conn2.close();
    });

    test('a refresh works again once the connection is back (a legitimate retry is not blocked)', () async {
      final c = make(_authFailed);
      conn.add(_connected); // the token was renewed
      await _tick();
      expect(hub.calls, hasLength(1));
      hub.calls[0].complete(_cams(['a']));
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
      unawaited(c.refresh());
      await _tick();
      expect(hub.calls, hasLength(2));
      hub.calls[1].complete(_cams(['a', 'b']));
      await _tick();
      expect(c.state.cameras, hasLength(2));
      await c.dispose();
    });

    test('quiet refresh from empty or error (connected) does not flash "loading"; the plain retry does', () async {
      final c = make(_connected);
      hub.calls[0].complete(_cams([]));
      await _tick();
      final seen = <CameraListStatus>[];
      c.changes.listen((s) => seen.add(s.status));

      unawaited(c.refresh(quiet: true));
      expect(c.state.status, CameraListStatus.empty);
      hub.calls[1].complete(_cams(['a']));
      await _tick();
      expect(seen, [CameraListStatus.loaded], reason: 'straight from empty to loaded');

      unawaited(c.refresh());
      hub.calls[2].completeError(StateError('read failed: 500'));
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      seen.clear();
      unawaited(c.refresh(quiet: true)); // reopening the layer over an error
      expect(c.state.status, CameraListStatus.error, reason: 'the error stays until the answer replaces it');
      hub.calls[3].complete(_cams(['a']));
      await _tick();
      expect(seen, [CameraListStatus.loaded]);

      unawaited(c.refresh()); // the explicit "Try again" is visible work
      expect(c.state.refreshing, isTrue);
      hub.calls[4].complete(_cams(['a']));
      await _tick();
      await c.dispose();
    });

    test('Try again over an error shows "loading" while connected', () async {
      final c = make(_connected);
      hub.calls[0].completeError(StateError('read failed: 500'));
      await _tick();
      expect(c.state.status, CameraListStatus.error);
      unawaited(c.refresh());
      expect(c.state.status, CameraListStatus.loading);
      hub.calls[1].complete(_cams(['a']));
      await _tick();
      expect(c.state.status, CameraListStatus.loaded);
      await c.dispose();
    });
  });
}
