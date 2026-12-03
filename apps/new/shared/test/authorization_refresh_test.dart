import 'dart:async';
import 'dart:convert';

import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

import 'support/refresh_support.dart';

/// § F1.1 — the Mobile's signed-refresh state machine, against a faithful stand-in for the Hub's
/// refresh endpoints (`FakeHub`: single-use nonces, bound message, uniform refusal, revocation).
/// The same client runs against the REAL gateway in `live_hub_refresh_test.dart` and
/// `live_hub_broker_refresh_test.dart`.

class _CountingStore extends InMemoryPairedHomeAuthorizationStore {
  int puts = 0;
  int clears = 0;
  @override
  void putSession(String hubId, AuthorizedMobileSession session) {
    puts++;
    super.putSession(hubId, session);
  }

  @override
  void clearSession(String hubId) {
    clears++;
    super.clearSession(hubId);
  }
}

class _Rig {
  final clock = ManualClock();
  late final ManualTimers timers = ManualTimers(clock);
  final secrets = InMemorySecretBytesStore();
  late final Ed25519MobileIdentity identity = Ed25519MobileIdentity(secrets);
  final store = _CountingStore();
  final hubs = <String, FakeHub>{};
  final routesFor = <String, List<AuthorizationRefreshTransport>>{};
  late MobileAuthorizationRefresher refresher;
  late MobileIdentity me;

  Future<void> init() async {
    me = await identity.generateAndPersist();
    refresher = MobileAuthorizationRefresher(
      identity: identity,
      store: store,
      transportsFor: (hubId) async => routesFor[hubId] ?? const [],
      now: clock.call,
      timer: timers.create,
    );
  }

  /// A paired Home: a Hub that knows this Mobile's key, and a stored session.
  FakeHub addHome(String hubId, {String? registeredKey, String mobileId = 'mobile-srv-1'}) {
    final hub = FakeHub(
      hubId: hubId,
      projectId: 'home-$hubId',
      mobileId: mobileId,
      publicKeyBase64: registeredKey ?? me.publicKeyBase64,
      clock: clock,
    );
    hubs[hubId] = hub;
    routesFor[hubId] = [hub.route('lan')];
    store.putSession(hubId, AuthorizedMobileSession(hub.authorization()));
    store.puts = 0;
    return hub;
  }

  AuthorizedMobileSession session(String hubId) => store.sessionFor(hubId)!;
}

void main() {
  late _Rig r;
  setUp(() async {
    r = _Rig();
    await r.init();
  });
  tearDown(() => r.refresher.dispose());

  group('protocol — what is signed and sent', () {
    test('signs the exact canonical message and the Hub accepts it', () async {
      final hub = r.addHome('hub-a');
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isTrue);
      final call = hub.submitCalls.single;
      // Built independently of the implementation, from the documented format.
      final expected = utf8.encode(
          'supremeos/mobile-authorization-refresh/v1\nhub-a\nhome-hub-a\nmobile-srv-1\n${call.nonce}');
      expect(mobileRefreshMessage(hubId: 'hub-a', projectId: 'home-hub-a', mobileId: 'mobile-srv-1', nonce: call.nonce),
          expected);
      expect(
          await Ed25519MobileIdentity.verify(
              message: expected, signatureBase64: call.sig, publicKeyBase64: r.me.publicKeyBase64),
          isTrue);
      // The id sent is the Hub's mobileId, not this device's local deviceId.
      expect(call.mobileId, 'mobile-srv-1');
      expect(call.mobileId, isNot(r.me.deviceId));
    });

    test('a field with a line break cannot be framed', () {
      expect(() => mobileRefreshMessage(hubId: 'a\nb', projectId: 'p', mobileId: 'm', nonce: 'n'),
          throwsArgumentError);
    });
  });

  group('success, persistence and expiry', () {
    test('the stored session is renewed in place and persisted with its expiry', () async {
      r.addHome('hub-a');
      final before = r.session('hub-a');
      final oldToken = before.authorization.token;
      r.clock.advance(const Duration(minutes: 3));
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isTrue);
      final after = r.session('hub-a');
      expect(identical(after, before), isTrue, reason: 'closures holding the session must see the new token');
      expect(after.authorization.token, isNot(oldToken));
      expect(after.authorization.expiresAt, r.clock.now.add(const Duration(minutes: 5)));
      expect(r.store.puts, 1);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.healthy);
    });

    test('the next renewal is scheduled at 60% of the token\'s life', () async {
      r.addHome('hub-a');
      await r.refresher.refreshNow('hub-a');
      expect(r.timers.activeDelays, [const Duration(minutes: 3)]);
    });

    test('renews automatically, again and again, each time on a fresh nonce', () async {
      final hub = r.addHome('hub-a');
      r.refresher.track('hub-a');
      await r.timers.fireNext(); // track() arms the first renewal
      for (var i = 0; i < 3; i++) {
        await r.timers.fireNext();
      }
      expect(hub.refreshesGranted, greaterThanOrEqualTo(3));
      expect(hub.submitCalls.map((c) => c.nonce).toSet().length, hub.submitCalls.length);
      expect(r.session('hub-a').authorization.isExpiredAt(r.clock.now), isFalse);
    });

    test('a session with no recorded expiry is renewed at once to learn it', () async {
      final hub = r.addHome('hub-a');
      final a = hub.authorization();
      r.store.putSession(
          'hub-a',
          AuthorizedMobileSession(MobileAuthorization(
              mobileId: a.mobileId, hubId: a.hubId, projectId: a.projectId, token: a.token, issuedAt: a.issuedAt)));
      r.refresher.track('hub-a');
      expect(r.timers.activeDelays, [Duration.zero]);
      await r.timers.fireNext();
      expect(r.session('hub-a').authorization.expiresAt, isNotNull);
    });
  });

  group('refusals are told apart', () {
    test('a stale nonce (one 401) is retried once on a FRESH challenge and succeeds', () async {
      final hub = r.addHome('hub-a')..denyNextSubmits = 1;
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isTrue);
      expect(hub.challengeCalls.length, 2);
      expect(hub.submitCalls.map((c) => c.nonce).toSet().length, 2, reason: 'a consumed nonce is never presented again');
    });

    test('two refusals on fresh nonces are final: revoked here, forgotten, never retried', () async {
      final hub = r.addHome('hub-a')..revoked = true;
      final held = r.session('hub-a');
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.denied);
      expect(held.isRevoked, isTrue);
      expect(() => held.bearerToken(), throwsA(isA<PairingException>()));
      expect(r.store.sessionFor('hub-a'), isNull);
      expect(r.store.clears, 1);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.denied);
      expect(r.timers.activeCount, 0);
      // A reconnect does not bring it back.
      final calls = hub.submitCalls.length;
      r.clock.advance(const Duration(minutes: 1));
      r.refresher.notifyReachable('hub-a');
      await settle();
      expect(hub.submitCalls.length, calls);
      expect(hub.refreshesGranted, 0);
    });

    test('an invalid signature (a key the Hub did not register) is refused, the same way', () async {
      final other = Ed25519MobileIdentity(InMemorySecretBytesStore());
      final impostor = await other.generateAndPersist();
      r.addHome('hub-a', registeredKey: impostor.publicKeyBase64);
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.denied);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.denied);
      expect(r.store.sessionFor('hub-a'), isNull);
    });

    test('a device with no Mobile key says so and sends nothing', () async {
      final hub = r.addHome('hub-a');
      final blank = MobileAuthorizationRefresher(
        identity: Ed25519MobileIdentity(InMemorySecretBytesStore()),
        store: r.store,
        transportsFor: (id) async => [hub.route('lan')],
        now: r.clock.call,
        timer: r.timers.create,
      );
      addTearDown(blank.dispose);
      final out = await blank.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.identityUnavailable);
      expect(hub.gateHits, 0);
      expect(blank.statusOf('hub-a'), RefreshStatus.identityLost);
      expect(r.store.sessionFor('hub-a'), isNotNull, reason: 'the token is left to run out, not revoked');
    });

    test('a Hub without signed refresh (404) is reported and not hammered', () async {
      r.addHome('hub-a');
      r.routesFor['hub-a'] = [_Throwing(const AuthorizationRefreshException(RefreshFailureKind.unsupported, 'x'))];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.unsupported);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.unsupported);
      expect(r.timers.activeCount, 0);
    });
  });

  group('who answered', () {
    test('a challenge naming another Hub is not signed', () async {
      final hub = r.addHome('hub-a')..lyingHubId = 'hub-evil';
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.hubMismatch);
      expect(hub.submitCalls, isEmpty, reason: 'nothing was signed');
    });

    test('a challenge naming another Home of the same Hub is not signed', () async {
      final hub = r.addHome('hub-a')..lyingProjectId = 'someone-elses-home';
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.hubMismatch);
      expect(hub.submitCalls, isEmpty);
    });

    test('an authorization for another Home is discarded, the old one kept', () async {
      final hub = r.addHome('hub-a')..tokenForHub = 'hub-b';
      final old = r.session('hub-a').authorization.token;
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.hubMismatch);
      expect(r.session('hub-a').authorization.token, old);
      expect(r.store.puts, 0);
      expect(hub.refreshesGranted, 1, reason: 'the Hub did answer; the client refused to keep it');
    });

    test('an authorization for another Mobile is discarded', () async {
      r.addHome('hub-a').tokenForMobile = 'mobile-someone-else';
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.hubMismatch);
    });

    test('routes: an impostor on the LAN is skipped and the broker answers', () async {
      final hub = r.addHome('hub-a');
      final impostor = FakeHub(
          hubId: 'hub-a', projectId: 'home-hub-a', mobileId: 'mobile-srv-1',
          publicKeyBase64: r.me.publicKeyBase64, clock: r.clock)
        ..lyingHubId = 'hub-evil';
      r.routesFor['hub-a'] = [impostor.route('lan'), hub.route('broker')];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isTrue);
      expect(impostor.submitCalls, isEmpty);
      expect(hub.submitCalls, hasLength(1));
    });
  });

  group('offline, retry, recovery', () {
    test('backs off 2,4,8,16,32 s, stops after 6 attempts, and waits for a trigger', () async {
      final hub = r.addHome('hub-a')..offline = true;
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.offline);
      final delays = <Duration>[];
      while (r.timers.activeCount > 0) {
        delays.addAll(r.timers.activeDelays);
        await r.timers.fireNext();
      }
      expect(delays.map((d) => d.inSeconds), [2, 4, 8, 16, 32]);
      expect(hub.gateHits, 6);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.waiting);
      expect(r.timers.activeCount, 0, reason: 'never retries indefinitely');
    });

    test('recovers on reconnect: the trigger starts a new bounded episode', () async {
      final hub = r.addHome('hub-a')..offline = true;
      await r.refresher.refreshNow('hub-a');
      while (r.timers.activeCount > 0) {
        await r.timers.fireNext();
      }
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.waiting);
      hub.offline = false;
      r.clock.advance(const Duration(seconds: 10));
      r.refresher.notifyReachable('hub-a');
      await settle();
      expect(hub.refreshesGranted, 1);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.healthy);
    });

    test('flapping triggers do not stack refreshes', () async {
      final hub = r.addHome('hub-a');
      r.refresher.track('hub-a');
      r.clock.advance(const Duration(minutes: 4)); // due
      for (var i = 0; i < 20; i++) {
        r.refresher.notifyReachable('hub-a');
      }
      await settle();
      expect(hub.refreshesGranted, 1);
    });

    test('a 5xx is retried; a 429 honours Retry-After when it is longer than the backoff', () async {
      final hub = r.addHome('hub-a')..serverErrorsNext = 1;
      var out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.serverError);
      expect(r.timers.activeDelays.single.inSeconds, 2);
      await r.timers.fireNext();
      expect(hub.refreshesGranted, 1);

      hub
        ..rateLimitNext = 1
        ..retryAfter = const Duration(seconds: 45);
      r.clock.advance(const Duration(minutes: 4));
      out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.rateLimited);
      expect(r.timers.activeDelays.single.inSeconds, 45);
    });

    test('an expired token still refreshes on the LAN (no bearer needed); the broker route cannot', () async {
      final hub = r.addHome('hub-a');
      r.clock.advance(const Duration(minutes: 6)); // past the end
      expect(r.session('hub-a').authorization.isExpiredAt(r.clock.now), isTrue);
      r.routesFor['hub-a'] = [
        _Throwing(const AuthorizationRefreshException(RefreshFailureKind.needsLan, 'remote needs a session')),
      ];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.needsLan);
      r.routesFor['hub-a'] = [hub.route('lan')];
      r.clock.advance(const Duration(minutes: 1));
      r.refresher.notifyReachable('hub-a');
      await settle();
      expect(hub.refreshesGranted, 1);
      expect(r.session('hub-a').authorization.isExpiredAt(r.clock.now), isFalse);
    });

    test('LAN first, the broker only when the LAN cannot be reached', () async {
      final lan = r.addHome('hub-a')..offline = true;
      final broker = FakeHub(
          hubId: 'hub-a', projectId: 'home-hub-a', mobileId: 'mobile-srv-1',
          publicKeyBase64: r.me.publicKeyBase64, clock: r.clock);
      r.routesFor['hub-a'] = [lan.route('lan'), broker.route('broker')];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isTrue);
      expect(broker.submitCalls, hasLength(1));
      lan.offline = false;
      r.clock.advance(const Duration(minutes: 4));
      await r.refresher.refreshNow('hub-a');
      expect(lan.refreshesGranted, 1);
      expect(broker.submitCalls, hasLength(1), reason: 'LAN answered; the broker was not used');
    });

    test('a verdict from the Hub is not shopped around other routes', () async {
      final hub = r.addHome('hub-a')..revoked = true;
      final second = FakeHub(
          hubId: 'hub-a', projectId: 'home-hub-a', mobileId: 'mobile-srv-1',
          publicKeyBase64: r.me.publicKeyBase64, clock: r.clock);
      r.routesFor['hub-a'] = [hub.route('lan'), second.route('broker')];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.failure, RefreshFailureKind.denied);
      expect(second.gateHits, 0);
    });
  });

  group('Homes stay apart; stale answers are dropped', () {
    test('a Home is renewed with its own Hub only, and never touches another Home', () async {
      final a = r.addHome('hub-a');
      final b = r.addHome('hub-b', mobileId: 'mobile-srv-2');
      final bToken = r.session('hub-b').authorization.token;
      await r.refresher.refreshNow('hub-a');
      expect(a.refreshesGranted, 1);
      expect(b.gateHits, 0);
      expect(r.session('hub-b').authorization.token, bToken);
      expect(r.session('hub-a').authorization.hubId, 'hub-a');
    });

    test('one Home\'s answer can never be stored as another Home\'s', () async {
      r.addHome('hub-a');
      final b = r.addHome('hub-b', mobileId: 'mobile-srv-2');
      // hub-a's routes (mistakenly or maliciously) lead to hub-b's Hub
      r.routesFor['hub-a'] = [b.route('lan')];
      final out = await r.refresher.refreshNow('hub-a');
      expect(out.renewed, isFalse);
      expect(r.session('hub-a').authorization.hubId, 'hub-a');
      expect(b.submitCalls, isEmpty);
    });

    test('re-paired while renewing: the late answer is discarded', () async {
      final hub = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final out = r.refresher.refreshNow('hub-a');
      await settle();
      final fresh = AuthorizedMobileSession(hub.authorization());
      r.store.putSession('hub-a', fresh); // pairing again swapped the session
      final freshToken = fresh.authorization.token;
      hub.holdSubmit!.complete();
      expect((await out).stale, isTrue);
      expect(identical(r.store.sessionFor('hub-a'), fresh), isTrue);
      expect(fresh.authorization.token, freshToken);
    });

    test('Home removed while renewing: nothing is stored', () async {
      final hub = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final out = r.refresher.refreshNow('hub-a');
      await settle();
      r.refresher.untrack('hub-a');
      r.store.clearSession('hub-a');
      r.store.puts = 0;
      hub.holdSubmit!.complete();
      expect((await out).stale, isTrue);
      expect(r.store.sessionFor('hub-a'), isNull);
      expect(r.store.puts, 0);
    });

    test('revoked while renewing: the answer does not resurrect it', () async {
      final hub = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final s = r.session('hub-a');
      final old = s.authorization.token;
      final out = r.refresher.refreshNow('hub-a');
      await settle();
      s.markRevoked();
      hub.holdSubmit!.complete();
      expect((await out).stale, isTrue);
      expect(s.authorization.token, old);
      expect(r.store.puts, 0);
    });

    test('switching which Homes are tracked cancels the removed one\'s timers', () async {
      r.addHome('hub-a');
      r.addHome('hub-b', mobileId: 'mobile-srv-2');
      r.refresher.syncTracked(['hub-a', 'hub-b']);
      expect(r.timers.activeCount, 2);
      r.refresher.syncTracked(['hub-b']);
      expect(r.timers.activeCount, 1);
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.noSession);
    });
  });

  group('serialization', () {
    test('ten simultaneous refreshes of one Home share ONE challenge and ONE submit', () async {
      final hub = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final futures = [for (var i = 0; i < 10; i++) r.refresher.refreshNow('hub-a')];
      await settle();
      hub.holdSubmit!.complete();
      final outs = await Future.wait(futures);
      expect(outs.every((o) => o.renewed), isTrue);
      expect(hub.challengeCalls, hasLength(1));
      expect(hub.submitCalls, hasLength(1));
      // and the next refresh, afterwards, is a new one
      hub.holdSubmit = null;
      await r.refresher.refreshNow('hub-a');
      expect(hub.submitCalls, hasLength(2));
    });

    test('different Homes refresh independently, at the same time', () async {
      final a = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final b = r.addHome('hub-b', mobileId: 'mobile-srv-2');
      final fa = r.refresher.refreshNow('hub-a');
      final fb = r.refresher.refreshNow('hub-b');
      expect((await fb).renewed, isTrue);
      expect(a.submitCalls, hasLength(1));
      a.holdSubmit!.complete();
      expect((await fa).renewed, isTrue);
      expect(b.refreshesGranted, 1);
    });
  });

  group('session timing', () {
    test('a Home whose session is read back from storage late is found, boundedly', () async {
      final hub = FakeHub(hubId: 'hub-a', projectId: 'home-hub-a', mobileId: 'mobile-srv-1',
          publicKeyBase64: r.me.publicKeyBase64, clock: r.clock);
      r.routesFor['hub-a'] = [hub.route('lan')];
      r.refresher.track('hub-a');
      expect(r.refresher.statusOf('hub-a'), RefreshStatus.noSession);
      await r.timers.fireNext();
      r.store.putSession('hub-a', AuthorizedMobileSession(hub.authorization()));
      await r.timers.fireNext();
      expect(r.refresher.statusOf('hub-a'), isNot(RefreshStatus.noSession));

      // never found: stops looking after the bound
      r.refresher.untrack('hub-a');
      r.refresher.track('hub-never');
      var fired = 0;
      while (r.timers.activeCount > 0 && fired < 50) {
        await r.timers.fireNext();
        fired++;
      }
      expect(r.timers.activeCount, 0);
      expect(fired, lessThan(50));
    });

    test('after dispose nothing fires and an in-flight answer is dropped', () async {
      final hub = r.addHome('hub-a')..holdSubmit = Completer<void>();
      final s = r.session('hub-a');
      final old = s.authorization.token;
      final out = r.refresher.refreshNow('hub-a');
      await settle();
      await r.refresher.dispose();
      hub.holdSubmit!.complete();
      expect((await out).stale, isTrue);
      expect(s.authorization.token, old);
      expect(r.timers.activeCount, 0);
    });
  });

  group('no credential leakage', () {
    test('no token, nonce, signature or key reaches print, events, or error text', () async {
      final printed = <String>[];
      final events = <String>[];
      final errors = <String>[];
      String? oldToken;
      late FakeHub hub;
      await runZoned(() async {
        hub = r.addHome('hub-a');
        oldToken = r.session('hub-a').authorization.token;
        final sub = r.refresher.events.listen((e) => events.add(e.toString()));
        // success, a refusal-then-success, offline, a mismatch, then a final denial
        await r.refresher.refreshNow('hub-a');
        hub.denyNextSubmits = 1;
        r.clock.advance(const Duration(minutes: 4));
        await r.refresher.refreshNow('hub-a');
        hub.offline = true;
        final off = await r.refresher.refreshNow('hub-a');
        errors.add(off.toString());
        hub.offline = false;
        hub.lyingHubId = 'hub-evil';
        await r.timers.fireNext();
        hub.lyingHubId = null;
        hub.revoked = true;
        r.clock.advance(const Duration(minutes: 1));
        final dead = await r.refresher.refreshNow('hub-a');
        errors.add(dead.toString());
        await settle();
        await sub.cancel();
      }, zoneSpecification: ZoneSpecification(print: (_, __, ___, line) => printed.add(line)));

      final seed = await r.secrets.read('mobile_identity_private_key_v1');
      final secrets = <String>[
        oldToken!,
        ...hub.issuedTokens,
        ...hub.submitCalls.map((c) => c.nonce),
        ...hub.submitCalls.map((c) => c.sig),
        base64Encode(seed!),
        base64Url.encode(seed),
      ];
      final everything = [...printed, ...events, ...errors].join('\n');
      for (final s in secrets) {
        expect(everything.contains(s), isFalse, reason: 'leaked a secret of length ${s.length}');
      }
      // and the exceptions the transport raises carry static text only
      for (final k in RefreshFailureKind.values) {
        final e = AuthorizationRefreshException(k, 'static');
        for (final s in secrets) {
          expect(e.toString().contains(s), isFalse);
        }
      }
    });
  });

  group('policy and token claims', () {
    test('backoff doubles from 2 s and is capped at 60 s', () {
      const p = RefreshPolicy();
      expect([1, 2, 3, 4, 5, 6, 7, 20].map((n) => p.backoff(n).inSeconds), [2, 4, 8, 16, 32, 60, 60, 60]);
    });

    test('token claims are read; garbage and silly lifetimes are not', () {
      final t = fakeToken(mobileId: 'm', hubId: 'h', projectId: 'p', iatMs: 1000, expMs: 301000);
      final c = mobileTokenClaims(t)!;
      expect([c.mobileId, c.hubId, c.projectId], ['m', 'h', 'p']);
      expect(c.lifetime, const Duration(minutes: 5));
      expect(mobileTokenLifetime(t), const Duration(minutes: 5));
      expect(mobileTokenClaims('not-a-token'), isNull);
      expect(mobileTokenClaims('a.b'), isNull);
      expect(mobileTokenClaims(fakeToken(mobileId: 'm', hubId: 'h', projectId: 'p', iatMs: 5, expMs: 5)), isNull);
      expect(mobileTokenClaims(fakeToken(mobileId: 'm', hubId: 'h', projectId: 'p', iatMs: 0, expMs: 90000000)), isNull);
    });
  });
}

class _Throwing implements AuthorizationRefreshTransport {
  final AuthorizationRefreshException e;
  _Throwing(this.e);
  @override
  String get routeLabel => 'broker';
  @override
  Future<RefreshChallenge> requestChallenge({required String mobileId}) async => throw e;
  @override
  Future<MobileAuthorization> submitRefresh(
          {required String mobileId, required String nonce, required String signatureBase64}) async =>
      throw e;
}
