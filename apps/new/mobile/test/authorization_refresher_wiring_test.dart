import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supreme_mobile_next/data/secure_mobile_storage.dart';
import 'package:supreme_mobile_next/features/settings/paired_home_controller.dart';
import 'package:supreme_mobile_next/main.dart';
import 'package:supreme_os_core/supreme_os_core.dart';

/// § F1.1 — how the app composes the refresher: which Homes it renews, over which routes, with
/// whose credentials, and that a renewed token survives a restart. (The protocol itself is proven
/// against the real gateway in `apps/new/shared/test/live_hub_*_refresh_test.dart`.)

String _token(String mobileId, String hubId, String projectId, {int life = 300000, String sig = 'sig'}) {
  final p = base64Url
      .encode(utf8.encode(jsonEncode(
          {'mobileId': mobileId, 'hubId': hubId, 'projectId': projectId, 'iat': 0, 'exp': life})))
      .replaceAll('=', '');
  return '$p.$sig';
}

class _Discovery implements HubDiscovery {
  final Map<String, DiscoveredHub> byId;
  _Discovery(this.byId);
  @override
  Future<Uri?> discoverLan({Duration timeout = const Duration(seconds: 3)}) async =>
      byId.values.isEmpty ? null : byId.values.first.controlUri;
  @override
  Future<List<DiscoveredHub>> discoverAllLan({Duration timeout = const Duration(seconds: 3)}) async =>
      byId.values.toList();
}

DiscoveredHub _hub(String id, String ip) =>
    DiscoveredHub(identity: HubIdentity(hubId: id, displayName: id), address: ip);

void main() {
  late Ed25519MobileIdentity identity;
  late InMemoryPairedHomeAuthorizationStore store;
  late PairedHomeController homes;
  late List<http.Request> seen;
  late Map<String, DiscoveredHub> lan;

  /// A Hub answering both routes like the gateway: a challenge, then a fresh authorization.
  MockClient hubAnswering() => MockClient((req) async {
        seen.add(req);
        final hubId = req.url.path.startsWith('/v1/route/')
            ? req.url.pathSegments[2]
            : lan.entries.firstWhere((e) => e.value.address == req.url.host).key;
        if (req.url.path.endsWith('/refresh/challenge')) {
          return http.Response(
              jsonEncode({'nonce': 'N-${seen.length}', 'hubId': hubId, 'projectId': 'home-$hubId', 'expiresInMs': 60000}),
              200);
        }
        return http.Response(
            jsonEncode({
              'mobileId': 'srv-$hubId',
              'hubId': hubId,
              'projectId': 'home-$hubId',
              'token': _token('srv-$hubId', hubId, 'home-$hubId', sig: 'renewed${seen.length}'),
              'issuedAt': DateTime.now().toUtc().toIso8601String(),
            }),
            200);
      });

  Future<ProviderContainer> container(MockClient client) async {
    final c = ProviderContainer(overrides: [
      pairedHomeAuthStoreProvider.overrideWithValue(store),
      mobileIdentityProvider.overrideWithValue(identity),
      pairedHomeControllerProvider.overrideWith((ref) => homes),
      platformDiscoveryProvider.overrideWith((ref) => _Discovery(lan)),
      brokerUrlProvider.overrideWithValue(Uri.parse('https://broker.example/')),
      authorizationRefreshHttpClientProvider.overrideWithValue(client),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> addPairedHome(String hubId, {bool remote = false}) async {
    await homes.addHome(hubId: hubId, projectId: 'home-$hubId', displayName: hubId);
    if (remote) await homes.setRemoteAccessEnabled(hubId, true);
    store.putSession(
        hubId,
        AuthorizedMobileSession(MobileAuthorization(
          mobileId: 'srv-$hubId',
          hubId: hubId,
          projectId: 'home-$hubId',
          token: _token('srv-$hubId', hubId, 'home-$hubId'),
          issuedAt: DateTime.now(),
          expiresAt: DateTime.now().add(const Duration(minutes: 5)),
        )));
  }

  setUp(() async {
    identity = Ed25519MobileIdentity(InMemorySecretBytesStore());
    await identity.generateAndPersist();
    store = InMemoryPairedHomeAuthorizationStore();
    homes = PairedHomeController(InMemoryPairedHomeStore());
    seen = [];
    lan = {};
  });

  test('every paired Home is tracked, each renewed over its OWN route and into its OWN slot', () async {
    lan = {'hub-a': _hub('hub-a', '10.0.0.1'), 'hub-b': _hub('hub-b', '10.0.0.2')};
    await addPairedHome('hub-a');
    await addPairedHome('hub-b');
    final c = await container(hubAnswering());
    final r = c.read(authorizationRefresherProvider);
    final aBefore = store.sessionFor('hub-a')!.authorization.token;
    final bBefore = store.sessionFor('hub-b')!.authorization.token;

    expect((await r.refreshNow('hub-a')).renewed, isTrue);

    expect(seen.map((q) => q.url.host).toSet(), {'10.0.0.1'}, reason: 'only Home A\'s Hub was contacted');
    expect(store.sessionFor('hub-a')!.authorization.token, isNot(aBefore));
    expect(store.sessionFor('hub-b')!.authorization.token, bBefore);
    expect(store.sessionFor('hub-a')!.authorization.hubId, 'hub-a');
    expect(r.statusOf('hub-b'), isNot(RefreshStatus.noSession), reason: 'B is tracked too');
  });

  test('a Home without Remote Access is never refreshed through the broker', () async {
    await addPairedHome('hub-a'); // not on the LAN, remote OFF
    final c = await container(hubAnswering());
    final out = await c.read(authorizationRefresherProvider).refreshNow('hub-a');
    expect(out.renewed, isFalse);
    expect(out.failure, RefreshFailureKind.offline);
    expect(seen, isEmpty);
  });

  test('with Remote Access on, the broker route is used with THAT Home\'s bearer', () async {
    await addPairedHome('hub-a', remote: true); // not on the LAN
    await addPairedHome('hub-b', remote: true);
    final c = await container(hubAnswering());
    final bearerA = store.sessionFor('hub-a')!.authorization.token;
    final out = await c.read(authorizationRefresherProvider).refreshNow('hub-a');
    expect(out.renewed, isTrue, reason: '$out');
    expect(seen.map((q) => q.url.toString()), [
      'https://broker.example/v1/route/hub-a/v1/pairing/refresh/challenge',
      'https://broker.example/v1/route/hub-a/v1/pairing/refresh',
    ]);
    expect(seen.map((q) => q.headers['authorization']).toSet(), {'Bearer $bearerA'});
    // Home B's token never travelled with Home A's request
    expect(seen.any((q) => q.headers['authorization'] == 'Bearer ${store.sessionFor('hub-b')!.authorization.token}'), isFalse);
  });

  test('LAN is tried before the broker, and the LAN request carries no bearer', () async {
    lan = {'hub-a': _hub('hub-a', '10.0.0.1')};
    await addPairedHome('hub-a', remote: true);
    final c = await container(hubAnswering());
    await c.read(authorizationRefresherProvider).refreshNow('hub-a');
    expect(seen.map((q) => q.url.host).toSet(), {'10.0.0.1'});
    expect(seen.every((q) => !q.headers.containsKey('authorization')), isTrue);
  });

  test('a Home that is removed stops being renewed', () async {
    lan = {'hub-a': _hub('hub-a', '10.0.0.1')};
    await addPairedHome('hub-a');
    final c = await container(hubAnswering());
    final r = c.read(authorizationRefresherProvider);
    expect(r.statusOf('hub-a'), isNot(RefreshStatus.noSession));
    await homes.removeHome('hub-a');
    expect(r.statusOf('hub-a'), RefreshStatus.noSession);
  });

  test('a renewed token and its end survive a restart (platform secure store)', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final secure = SecurePairedHomeAuthorizationStore();
    final session = AuthorizedMobileSession(MobileAuthorization(
      mobileId: 'srv-hub-a',
      hubId: 'hub-a',
      projectId: 'home-hub-a',
      token: _token('srv-hub-a', 'hub-a', 'home-hub-a'),
      issuedAt: DateTime.utc(2026, 1, 1),
      expiresAt: DateTime.utc(2026, 1, 1, 0, 5),
    ));
    secure.putSession('hub-a', session);
    final renewed = MobileAuthorization(
      mobileId: 'srv-hub-a',
      hubId: 'hub-a',
      projectId: 'home-hub-a',
      token: _token('srv-hub-a', 'hub-a', 'home-hub-a', life: 600000),
      issuedAt: DateTime.utc(2026, 1, 1, 0, 3),
      expiresAt: DateTime.utc(2026, 1, 1, 0, 8),
    );
    session.replaceAuthorization(renewed);
    secure.putSession('hub-a', session); // exactly what the refresher does
    await Future<void>.delayed(Duration.zero);

    final afterRestart = SecurePairedHomeAuthorizationStore();
    await afterRestart.hydrate(['hub-a']);
    final back = afterRestart.sessionFor('hub-a')!.authorization;
    expect(back.token, renewed.token);
    expect(back.expiresAt, DateTime.utc(2026, 1, 1, 0, 8));
    expect(back.hubId, 'hub-a');

    // and a Home that was refused for good is gone from the store, not just from memory
    secure.clearSession('hub-a');
    await Future<void>.delayed(Duration.zero);
    final gone = SecurePairedHomeAuthorizationStore();
    await gone.hydrate(['hub-a']);
    expect(gone.sessionFor('hub-a'), isNull);
  });
}
