@Tags(['live-hub'])
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

import 'support/live_hub.dart';

/// § F1.1 — the Dart refresh client against the REAL gateway (the protocol authority), on the LAN
/// route. The Hub's code is `services/gateway/src/routes/pairing.ts`; the client side is the
/// production `PairingClient`, `HttpPairingTransport`, `HttpAuthorizationRefreshTransport`,
/// `MobileAuthorizationRefresher` and `Ed25519MobileIdentity` — nothing on either side of the wire
/// is faked. Run: `dart test -t live-hub test/live_hub_refresh_test.dart` (needs `pnpm install &&
/// pnpm -r build`; skips loudly otherwise).
void main() {
  LiveHub? hub;
  late http.Client client;

  setUpAll(() async {
    client = http.Client();
    hub = await LiveHub.start(broker: false);
    if (hub == null) {
      // ignore: avoid_print
      print('SKIPPED: services/gateway dependencies are not installed (pnpm install && pnpm -r build).');
    }
  });
  tearDownAll(() async {
    client.close();
    await hub?.stop();
  });

  // A fresh Mobile, paired for real, with its own refresher (real timers unless [policy] says
  // otherwise) over the LAN route.
  Future<({
    Ed25519MobileIdentity identity,
    MobileAuthorization auth,
    InMemoryPairedHomeAuthorizationStore store,
    MobileAuthorizationRefresher refresher,
    HttpAuthorizationRefreshTransport lan,
  })> pairedMobile({RefreshPolicy policy = const RefreshPolicy()}) async {
    final identity = Ed25519MobileIdentity(InMemorySecretBytesStore());
    final auth = await hub!.pair(client, identity);
    final store = InMemoryPairedHomeAuthorizationStore()
      ..putSession(auth.hubId, AuthorizedMobileSession(auth));
    final lan = HttpAuthorizationRefreshTransport(
        routeLabel: 'lan', route: (p) => hub!.hubBase.resolve(p.substring(1)), client: client);
    final refresher = MobileAuthorizationRefresher(
        identity: identity, store: store, transportsFor: (_) async => [lan], policy: policy);
    addTearDown(refresher.dispose);
    return (identity: identity, auth: auth, store: store, refresher: refresher, lan: lan);
  }

  Future<int> homeStatus(String token) async =>
      (await client.get(hub!.hubBase.resolve('v1/home'), headers: {'authorization': 'Bearer $token'})).statusCode;

  test('pairing now records the real token\'s end (5 minutes)', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    expect(m.auth.expiresAt, isNotNull);
    final left = m.auth.expiresAt!.difference(DateTime.now());
    expect(left.inSeconds, inInclusiveRange(290, 301));
  });

  test('a real signed refresh: new token, same Mobile/Hub/Home, works on the API', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final session = m.store.sessionFor(m.auth.hubId)!;
    final old = session.authorization.token;
    final out = await m.refresher.refreshNow(m.auth.hubId);
    expect(out.renewed, isTrue, reason: '$out');
    final now = session.authorization;
    expect(now.token, isNot(old));
    expect([now.mobileId, now.hubId, now.projectId], [m.auth.mobileId, m.auth.hubId, m.auth.projectId]);
    expect(await homeStatus(now.token), 200);
    expect(m.refresher.statusOf(m.auth.hubId), RefreshStatus.healthy);
  });

  test('the Hub burns a nonce on first use: replaying a signed refresh is refused', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final c = await m.lan.requestChallenge(mobileId: m.auth.mobileId);
    expect(c.hubId, m.auth.hubId);
    final sig = await m.identity.sign(mobileRefreshMessage(
        hubId: c.hubId, projectId: c.projectId, mobileId: m.auth.mobileId, nonce: c.nonce));
    final ok = await m.lan.submitRefresh(mobileId: m.auth.mobileId, nonce: c.nonce, signatureBase64: sig);
    expect(ok.token, isNotEmpty);
    await expectLater(m.lan.submitRefresh(mobileId: m.auth.mobileId, nonce: c.nonce, signatureBase64: sig),
        throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.denied)));
  });

  test('a signature over the wrong message (here: another Home\'s id) is refused by the Hub', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final c = await m.lan.requestChallenge(mobileId: m.auth.mobileId);
    final sig = await m.identity.sign(mobileRefreshMessage(
        hubId: c.hubId, projectId: 'some-other-home', mobileId: m.auth.mobileId, nonce: c.nonce));
    await expectLater(m.lan.submitRefresh(mobileId: m.auth.mobileId, nonce: c.nonce, signatureBase64: sig),
        throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.denied)));
  });

  test('another device that merely knows the mobileId cannot refresh it', () async {
    if (hub == null) return;
    final victim = await pairedMobile();
    final thief = Ed25519MobileIdentity(InMemorySecretBytesStore());
    await thief.generateAndPersist();
    final store = InMemoryPairedHomeAuthorizationStore()
      ..putSession(victim.auth.hubId, AuthorizedMobileSession(victim.auth)); // it even holds the token
    final r = MobileAuthorizationRefresher(
        identity: thief, store: store, transportsFor: (_) async => [victim.lan]);
    addTearDown(r.dispose);
    final out = await r.refreshNow(victim.auth.hubId);
    expect(out.failure, RefreshFailureKind.denied);
    // and the victim is unaffected
    expect((await victim.refresher.refreshNow(victim.auth.hubId)).renewed, isTrue);
  });

  test('the old unsigned shape (mobileId alone) is refused by the Hub', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final r = await client.post(hub!.hubBase.resolve('v1/pairing/refresh'),
        headers: {'content-type': 'application/json'}, body: jsonEncode({'mobileId': m.auth.mobileId}));
    expect(r.statusCode, 401);
    expect(r.body, isNot(contains('token')));
  });

  test('renews by itself on a timer, then stops when told to', () async {
    if (hub == null) return;
    // renew almost at once (a real timer), so the schedule really runs against the real Hub
    final m = await pairedMobile(policy: const RefreshPolicy(renewAtFraction: 0.0001));
    final session = m.store.sessionFor(m.auth.hubId)!;
    final old = session.authorization.token;
    final renewed = Completer<void>();
    final sub = m.refresher.events.listen((e) {
      if (e.status == RefreshStatus.healthy && session.authorization.token != old && !renewed.isCompleted) {
        renewed.complete();
      }
    });
    m.refresher.track(m.auth.hubId);
    await renewed.future.timeout(const Duration(seconds: 20));
    m.refresher.untrack(m.auth.hubId); // stop before it renews again
    await sub.cancel();
    expect(session.authorization.token, isNot(old));
    expect(await homeStatus(session.authorization.token), 200);
  });

  test('revoked on the Hub: refresh is refused for good and the session is dropped', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final session = m.store.sessionFor(m.auth.hubId)!;
    final owner = await hub!.ownerToken(client);
    await hub!.revoke(client, owner, m.auth.mobileId);
    final out = await m.refresher.refreshNow(m.auth.hubId);
    expect(out.failure, RefreshFailureKind.denied);
    expect(session.isRevoked, isTrue);
    expect(m.store.sessionFor(m.auth.hubId), isNull);
    expect(m.refresher.statusOf(m.auth.hubId), RefreshStatus.denied);
    // and a trigger does not start it again
    m.refresher.notifyReachable(m.auth.hubId);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(m.refresher.statusOf(m.auth.hubId), RefreshStatus.denied);
  });

  test('revoked between asking for a nonce and answering: refused', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final c = await m.lan.requestChallenge(mobileId: m.auth.mobileId);
    await hub!.revoke(client, await hub!.ownerToken(client), m.auth.mobileId);
    final sig = await m.identity.sign(mobileRefreshMessage(
        hubId: c.hubId, projectId: c.projectId, mobileId: m.auth.mobileId, nonce: c.nonce));
    await expectLater(m.lan.submitRefresh(mobileId: m.auth.mobileId, nonce: c.nonce, signatureBase64: sig),
        throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.denied)));
  });

  test('two Mobiles on one Hub are renewed independently', () async {
    if (hub == null) return;
    final a = await pairedMobile();
    final b = await pairedMobile();
    expect(a.auth.mobileId, isNot(b.auth.mobileId));
    final bToken = b.store.sessionFor(b.auth.hubId)!.authorization.token;
    expect((await a.refresher.refreshNow(a.auth.hubId)).renewed, isTrue);
    expect(b.store.sessionFor(b.auth.hubId)!.authorization.token, bToken);
  });

  test('a Hub that is not there is "offline", and the refresher keeps what it has', () async {
    if (hub == null) return;
    final m = await pairedMobile();
    final dead = HttpAuthorizationRefreshTransport(
        routeLabel: 'lan', route: (p) => Uri.parse('http://127.0.0.1:1/').resolve(p.substring(1)), client: client);
    final r = MobileAuthorizationRefresher(
        identity: m.identity, store: m.store, transportsFor: (_) async => [dead]);
    addTearDown(r.dispose);
    final token = m.store.sessionFor(m.auth.hubId)!.authorization.token;
    final out = await r.refreshNow(m.auth.hubId);
    expect(out.failure, RefreshFailureKind.offline);
    expect(m.store.sessionFor(m.auth.hubId)!.authorization.token, token);
    r.untrack(m.auth.hubId);
  });
}
