import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supreme_mobile_next/main.dart';
import 'package:supreme_os_core/supreme_os_core.dart';

/// The REAL provider wiring (`activeHomeIdProvider` → `connectionManagerProvider` →
/// `camerasControllerProvider` → `cameraListProvider`) with a fake Hub per Home underneath.
class _HomeHub implements HubTransport {
  final String home;
  final List<Completer<Map<String, dynamic>>> reads;
  Object? failWith;

  /// A Hub that is found but whose connection cannot be established (the manager goes `reconnecting`).
  final bool unreachable;

  /// A Hub that turns this phone's authorization away (the manager goes `authenticationFailed`).
  final bool rejected;
  _HomeHub(this.home, this.reads, {this.unreachable = false, this.rejected = false});
  bool _up = false;
  @override
  bool get isConnected => _up;
  @override
  Future<void> connect() async {}
  @override
  Future<void> authenticate() async {
    if (rejected) throw const AuthenticationException('rejected');
    if (unreachable) throw StateError('cannot connect');
    _up = true;
  }
  @override
  Future<void> disconnect() async => _up = false;
  @override
  Future<Map<String, dynamic>> get(String path) {
    if (failWith != null) return Future.error(failWith!);
    final c = Completer<Map<String, dynamic>>();
    reads.add(c);
    return c.future;
  }

  @override
  Future<HubBytes> getBytes(String path, {String? ifNoneMatch}) => throw UnimplementedError();
  @override
  Future<Map<String, dynamic>> sendCommand(String path, Map<String, dynamic> body) => throw UnimplementedError();
  @override
  Stream<Map<String, dynamic>> events() => const Stream.empty();
}

class _Discovery implements HubDiscovery {
  final Set<String> known;
  final String scoped;
  _Discovery(this.known, this.scoped);
  @override
  Future<Uri?> discoverLan({Duration timeout = const Duration(seconds: 3)}) async =>
      known.contains(scoped) ? Uri.parse('https://hub-$scoped.local') : null;
  @override
  Future<List<DiscoveredHub>> discoverAllLan({Duration timeout = const Duration(seconds: 3)}) async => const [];
}

Future<void> _pump([int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, dynamic> _cams(String home, List<String> ids) => {
      'cameras': [for (final i in ids) {'id': '$home-$i', 'name': '$home $i', 'roomId': null, 'streamUrl': 'rtsp://u:p@h/$i'}]
    };

void main() {
  late Map<String, List<Completer<Map<String, dynamic>>>> reads;
  late Map<String, _HomeHub> hubs;
  late ProviderContainer container;
  var unreachableHomes = <String>{};
  var rejectedHomes = <String>{};
  var grace = const Duration(milliseconds: 40);

  setUp(() {
    reads = {'A': [], 'B': []};
    hubs = {};
    unreachableHomes = {};
    rejectedHomes = {};
    container = ProviderContainer(overrides: [
      cameraReconnectGraceProvider.overrideWith((ref) => grace),
      simulatedResidenceProvider.overrideWithValue(null),
      connectionManagerProvider.overrideWith((ref) {
        final home = ref.watch(activeHomeIdProvider) ?? '__none__';
        final m = ConnectionManager(
          discovery: _Discovery({'A', 'B'}, home),
          makeLanTransport: (_) => hubs[home] = _HomeHub(home, reads[home] ?? [], unreachable: unreachableHomes.contains(home), rejected: rejectedHomes.contains(home)),
        );
        ref.onDispose(m.dispose);
        unawaited(m.start());
        return m;
      }),
    ]);
    addTearDown(container.dispose);
  });

  Future<CameraListState> list() async {
    await _pump();
    return container.read(cameraListProvider).valueOrNull ?? const CameraListState.loading();
  }

  test('loads the active Home\'s cameras once connected, keeping only id/name/room', () async {
    container.read(activeHomeIdProvider.notifier).state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    expect(reads['A'], hasLength(1));
    reads['A']![0].complete(_cams('A', ['1', '2']));
    final s = await list();
    expect(s.status, CameraListStatus.loaded);
    expect(s.cameras.map((c) => c.id), ['A-1', 'A-2']);
    expect(s.cameras.map((c) => c.toString()).join(), isNot(contains('rtsp')));
  });

  test('switching Home: A\'s late answer never appears under B, and A\'s cameras are forgotten', () async {
    final home = container.read(activeHomeIdProvider.notifier);
    home.state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    final aRead = reads['A']![0]; // A's read is still in flight

    home.state = 'B';
    await _pump();
    expect(reads['B'], hasLength(1));
    reads['B']![0].complete(_cams('B', ['x']));
    aRead.complete(_cams('A', ['leaked']));
    final s = await list();
    expect(s.cameras.map((c) => c.id), ['B-x']);
    expect(s.cameras.map((c) => c.id), isNot(contains('A-leaked')));
  });

  test('after the switch the old Home\'s loaded cameras are gone before the new Home answers', () async {
    final home = container.read(activeHomeIdProvider.notifier);
    home.state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    reads['A']![0].complete(_cams('A', ['1']));
    expect((await list()).cameras, hasLength(1));
    home.state = 'B';
    final s = await list();
    expect(s.cameras.map((c) => c.id), isNot(contains('A-1')));
    expect(s.status, CameraListStatus.loading);
  });

  test('sign-out (no active Home) clears the cameras and reads nothing', () async {
    final home = container.read(activeHomeIdProvider.notifier);
    home.state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    reads['A']![0].complete(_cams('A', ['1']));
    expect((await list()).cameras, hasLength(1));
    final before = reads['A']!.length + reads['B']!.length;
    home.state = null;
    final s = await list();
    expect(s.cameras, isEmpty);
    expect(s.status, CameraListStatus.error);
    expect(reads['A']!.length + reads['B']!.length, before, reason: 'no request without a Home');
  });

  test('an expired authorization (401 from the Hub) is reported as authExpired', () async {
    container.read(activeHomeIdProvider.notifier).state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    reads['A']![0].completeError(StateError('read failed: 401 {"error":"expired"}'));
    final s = await list();
    expect(s.status, CameraListStatus.error);
    expect(s.failure, CamerasFailure.authExpired);
  });

  test('refresh through the provider supersedes an older read', () async {
    container.read(activeHomeIdProvider.notifier).state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    final ctl = container.read(camerasControllerProvider);
    unawaited(ctl.refresh());
    await _pump();
    expect(reads['A'], hasLength(2));
    reads['A']![1].complete(_cams('A', ['new']));
    await _pump();
    reads['A']![0].complete(_cams('A', ['old']));
    final s = await list();
    expect(s.cameras.map((c) => c.id), ['A-new']);
  });

  test('disposing the container disposes the controller: no leak, no late emission', () async {
    container.read(activeHomeIdProvider.notifier).state = 'A';
    container.listen(cameraListProvider, (_, __) {});
    await _pump();
    final ctl = container.read(camerasControllerProvider);
    container.dispose();
    expect(ctl.isDisposed, isTrue);
    reads['A']![0].complete(_cams('A', ['late']));
    await _pump();
    expect(ctl.state.cameras, isEmpty);
  });

  group('M1/M2 through the real wiring (a Hub that is found but cannot be connected)', () {
    Future<void> pastGrace() => Future<void>.delayed(grace + const Duration(milliseconds: 60));

    test('M1: an initial load does not stay loading while the manager is reconnecting; it says unavailable (not auth)', () async {
      unreachableHomes = {'A'};
      container.read(activeHomeIdProvider.notifier).state = 'A';
      container.listen(cameraListProvider, (_, __) {});
      await _pump();
      expect(container.read(connectionManagerProvider).current.status, ConnectionStatus.reconnecting);
      expect((await list()).status, CameraListStatus.loading);
      await pastGrace();
      final s = await list();
      expect(s.status, CameraListStatus.error);
      expect(s.failure, CamerasFailure.unreachable);
      expect(reads['A'], isEmpty, reason: 'no camera request over a connection that never came up');
    });

    test('M1: a switch to another Home during the wait — the old Home\'s deadline cannot touch the new one', () async {
      unreachableHomes = {'A'};
      final home = container.read(activeHomeIdProvider.notifier);
      home.state = 'A';
      container.listen(cameraListProvider, (_, __) {});
      await _pump();
      home.state = 'B'; // B connects fine
      await _pump();
      reads['B']![0].complete(_cams('B', ['b1']));
      await _pump();
      expect((await list()).cameras.map((c) => c.id), ['B-b1']);
      await pastGrace(); // A's deadline (if it were still alive) would fire now
      final s = await list();
      expect(s.status, CameraListStatus.loaded);
      expect(s.cameras.map((c) => c.id), ['B-b1']);
    });

    test('M2: authExpired (a real rejection by the Hub) is not downgraded by a refresh — the layer-open path — and no read is made', () async {
      rejectedHomes = {'A'};
      container.read(activeHomeIdProvider.notifier).state = 'A';
      container.listen(cameraListProvider, (_, __) {});
      await _pump();
      expect(container.read(connectionManagerProvider).current.status, ConnectionStatus.authenticationFailed);
      expect((await list()).failure, CamerasFailure.authExpired);
      final ctl = container.read(camerasControllerProvider);
      await ctl.refresh(quiet: true); // what opening the Cameras layer does
      await ctl.refresh(); // and the plain retry
      final s = await list();
      expect(s.status, CameraListStatus.error);
      expect(s.failure, CamerasFailure.authExpired, reason: 'not replaced by "unreachable"');
      expect(reads['A'], isEmpty, reason: 'no camera request while authorization is rejected');
    });

    test('M2: once connected, a refresh reads again', () async {
      container.read(activeHomeIdProvider.notifier).state = 'A';
      container.listen(cameraListProvider, (_, __) {});
      await _pump();
      reads['A']![0].complete(_cams('A', ['1']));
      await _pump();
      final ctl = container.read(camerasControllerProvider);
      unawaited(ctl.refresh(quiet: true));
      await _pump();
      expect(reads['A'], hasLength(2));
      reads['A']![1].complete(_cams('A', ['1', '2']));
      expect((await list()).cameras, hasLength(2));
    });
  });
}
