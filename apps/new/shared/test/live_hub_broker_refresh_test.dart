@Tags(['live-hub'])
@TestOn('vm')
library;

import 'package:http/http.dart' as http;
import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

import 'support/live_hub.dart';

/// § F1.1 — the refresh through the REAL Tunnel Broker (`services/gateway/tools/test-hub-broker.ts`):
/// the Hub dials out with its device credential, the broker runs its default authorizer (a token
/// this Hub signed, unexpired, for this Hub) and forwards `/v1/route/:hubId/*` over the tunnel to the
/// gateway. Pairing happens on the LAN (as in the product); the refresh goes through the broker.
void main() {
  LiveHub? hub;
  late http.Client client;

  setUpAll(() async {
    client = http.Client();
    hub = await LiveHub.start(broker: true);
    if (hub == null) {
      // ignore: avoid_print
      print('SKIPPED: services/gateway dependencies are not installed (pnpm install && pnpm -r build).');
    }
  });
  tearDownAll(() async {
    client.close();
    await hub?.stop();
  });

  Future<({
    Ed25519MobileIdentity identity,
    MobileAuthorization auth,
    InMemoryPairedHomeAuthorizationStore store,
    MobileAuthorizationRefresher refresher,
  })> pairedViaBroker({bool lanReachable = false}) async {
    final identity = Ed25519MobileIdentity(InMemorySecretBytesStore());
    final auth = await hub!.pair(client, identity);
    final store = InMemoryPairedHomeAuthorizationStore()
      ..putSession(auth.hubId, AuthorizedMobileSession(auth));
    final cfg = RemoteHubConfig(
        brokerUrl: hub!.brokerBase,
        hubId: auth.hubId,
        bearerToken: () => store.sessionFor(auth.hubId)!.bearerToken());
    final broker = HttpAuthorizationRefreshTransport(
      routeLabel: 'broker',
      route: (p) => cfg.routeUri(p.substring(1)),
      headers: () => {'authorization': 'Bearer ${cfg.bearerToken()}'},
      client: client,
    );
    final refresher = MobileAuthorizationRefresher(
        identity: identity, store: store, transportsFor: (_) async => [broker]);
    addTearDown(refresher.dispose);
    return (identity: identity, auth: auth, store: store, refresher: refresher);
  }

  Future<int> brokerHome(String hubId, String token) async => (await client.get(
          hub!.brokerBase.resolve('v1/route/$hubId/v1/home'),
          headers: {'authorization': 'Bearer $token'}))
      .statusCode;

  test('a signed refresh through the broker returns a token the broker accepts', () async {
    if (hub == null) return;
    final m = await pairedViaBroker();
    final session = m.store.sessionFor(m.auth.hubId)!;
    final old = session.authorization.token;
    final out = await m.refresher.refreshNow(m.auth.hubId);
    expect(out.renewed, isTrue, reason: '$out');
    expect(session.authorization.token, isNot(old));
    expect(await brokerHome(m.auth.hubId, session.authorization.token), 200);
    expect(m.refresher.statusOf(m.auth.hubId), RefreshStatus.healthy);
  });

  test('revoked: the Hub\'s refusal comes back through the broker as final', () async {
    if (hub == null) return;
    final m = await pairedViaBroker();
    final session = m.store.sessionFor(m.auth.hubId)!;
    // the broker only checks signature + expiry, so the revoked Mobile's token still reaches the Hub
    await hub!.revoke(client, await hub!.ownerToken(client), m.auth.mobileId);
    final out = await m.refresher.refreshNow(m.auth.hubId);
    expect(out.failure, RefreshFailureKind.denied);
    expect(session.isRevoked, isTrue);
    expect(m.store.sessionFor(m.auth.hubId), isNull);
  });

  test('a token the broker refuses (as an expired one would be) is "needs the LAN", not revoked', () async {
    if (hub == null) return;
    final m = await pairedViaBroker();
    final session = m.store.sessionFor(m.auth.hubId)!;
    final a = session.authorization;
    // keep the real payload, corrupt the signature: the broker answers 403 exactly as it does for
    // an expired token
    session.replaceAuthorization(MobileAuthorization(
        mobileId: a.mobileId,
        hubId: a.hubId,
        projectId: a.projectId,
        token: '${a.token.split('.').first}.${'AAAA' * 20}',
        issuedAt: a.issuedAt,
        expiresAt: a.expiresAt));
    final out = await m.refresher.refreshNow(m.auth.hubId);
    expect(out.failure, RefreshFailureKind.needsLan);
    expect(session.isRevoked, isFalse);
    expect(m.store.sessionFor(m.auth.hubId), isNotNull);
  });

  test('LAN first, broker as the fallback, against the real Hub', () async {
    if (hub == null) return;
    final identity = Ed25519MobileIdentity(InMemorySecretBytesStore());
    final auth = await hub!.pair(client, identity);
    final store = InMemoryPairedHomeAuthorizationStore()
      ..putSession(auth.hubId, AuthorizedMobileSession(auth));
    final cfg = RemoteHubConfig(
        brokerUrl: hub!.brokerBase,
        hubId: auth.hubId,
        bearerToken: () => store.sessionFor(auth.hubId)!.bearerToken());
    final lanDown = HttpAuthorizationRefreshTransport(
        routeLabel: 'lan', route: (p) => Uri.parse('http://127.0.0.1:1/').resolve(p.substring(1)), client: client);
    final broker = HttpAuthorizationRefreshTransport(
      routeLabel: 'broker',
      route: (p) => cfg.routeUri(p.substring(1)),
      headers: () => {'authorization': 'Bearer ${cfg.bearerToken()}'},
      client: client,
    );
    final r = MobileAuthorizationRefresher(
        identity: identity, store: store, transportsFor: (_) async => [lanDown, broker]);
    addTearDown(r.dispose);
    expect((await r.refreshNow(auth.hubId)).renewed, isTrue);
  });
}
