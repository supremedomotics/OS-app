import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

import 'support/refresh_support.dart';

/// The HTTP half of the signed refresh: what goes on the wire, and how every answer is classified.
/// The classification is the whole point — a client that cannot tell "revoked" from "offline" from
/// "rate limited" either retries a dead credential forever or gives up a live one.
void main() {
  final now = DateTime.utc(2026, 1, 1, 12);
  final lan = Uri.parse('http://192.168.0.10:7272/');
  final token = fakeToken(
      mobileId: 'm1', hubId: 'hub-a', projectId: 'home-a', iatMs: 1000, expMs: 301000);

  HttpAuthorizationRefreshTransport lanWith(MockClient c,
          {Map<String, String> Function()? headers}) =>
      HttpAuthorizationRefreshTransport(
          route: (p) => lan.resolve(p), routeLabel: 'lan', client: c, now: () => now, headers: headers);

  http.Response json(int code, Object body, {Map<String, String>? headers}) =>
      http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json', ...?headers});

  group('what is sent', () {
    test('challenge: POST {mobileId} to the refresh/challenge route, no credential on the LAN', () async {
      late http.Request seen;
      final t = lanWith(MockClient((req) async {
        seen = req;
        return json(200, {'nonce': 'N1', 'hubId': 'hub-a', 'projectId': 'home-a', 'expiresInMs': 60000});
      }));
      final c = await t.requestChallenge(mobileId: 'm1');
      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'http://192.168.0.10:7272/v1/pairing/refresh/challenge');
      expect(jsonDecode(seen.body), {'mobileId': 'm1'});
      expect(seen.headers.containsKey('authorization'), isFalse);
      expect([c.nonce, c.hubId, c.projectId, c.validFor], ['N1', 'hub-a', 'home-a', const Duration(seconds: 60)]);
    });

    test('submit: exactly mobileId, nonce and the signature — no key material', () async {
      late http.Request seen;
      final t = lanWith(MockClient((req) async {
        seen = req;
        return json(200, {
          'mobileId': 'm1', 'hubId': 'hub-a', 'projectId': 'home-a', 'token': token,
          'issuedAt': '2026-01-01T12:00:00.000Z',
        });
      }));
      final a = await t.submitRefresh(mobileId: 'm1', nonce: 'N1', signatureBase64: 'SIG');
      expect(seen.url.path, '/v1/pairing/refresh');
      expect((jsonDecode(seen.body) as Map).keys.toSet(), {'mobileId', 'nonce', 'signatureBase64'});
      expect(jsonDecode(seen.body), {'mobileId': 'm1', 'nonce': 'N1', 'signatureBase64': 'SIG'});
      expect(a.token, token);
      // anchored to OUR clock plus the token's own lifetime (exp - iat = 5 min)
      expect(a.expiresAt, now.add(const Duration(minutes: 5)));
    });

    test('through the Tunnel Broker: the /v1/route/<hub>/ forward, with the bearer', () async {
      final cfg = RemoteHubConfig(
          brokerUrl: Uri.parse('https://broker.example/'), hubId: 'hub-a', bearerToken: () => 'BEARER-1');
      late http.Request seen;
      final t = HttpAuthorizationRefreshTransport(
        routeLabel: 'broker',
        route: (p) => cfg.routeUri(p.substring(1)),
        headers: () => {'authorization': 'Bearer ${cfg.bearerToken()}'},
        client: MockClient((req) async {
          seen = req;
          return json(200, {'nonce': 'N1', 'hubId': 'hub-a', 'projectId': 'home-a', 'expiresInMs': 60000});
        }),
      );
      await t.requestChallenge(mobileId: 'm1');
      expect(seen.url.toString(), 'https://broker.example/v1/route/hub-a/v1/pairing/refresh/challenge');
      expect(seen.headers['authorization'], 'Bearer BEARER-1');
    });

    test('a bearer that cannot be produced (expired) means nothing is sent: needs the LAN', () async {
      var sent = false;
      final t = lanWith(MockClient((req) async {
        sent = true;
        return json(200, {});
      }), headers: () => throw const PairingException('authorization expired'));
      await expectLater(t.requestChallenge(mobileId: 'm1'),
          throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.needsLan)));
      expect(sent, isFalse);
    });
  });

  group('every answer is classified', () {
    final cases = <int, RefreshFailureKind>{
      401: RefreshFailureKind.denied,
      403: RefreshFailureKind.needsLan,
      404: RefreshFailureKind.unsupported,
      405: RefreshFailureKind.unsupported,
      429: RefreshFailureKind.rateLimited,
      503: RefreshFailureKind.offline,
      500: RefreshFailureKind.serverError,
      502: RefreshFailureKind.serverError,
      422: RefreshFailureKind.malformedResponse,
    };
    for (final e in cases.entries) {
      test('HTTP ${e.key} → ${e.value.name}, on both calls, never echoing the body', () async {
        final t = lanWith(MockClient((_) async => http.Response('{"message":"SECRET-BODY-TEXT"}', e.key)));
        for (final call in [
          () => t.requestChallenge(mobileId: 'm1'),
          () => t.submitRefresh(mobileId: 'm1', nonce: 'N', signatureBase64: 'S'),
        ]) {
          try {
            await call();
            fail('should have thrown');
          } on AuthorizationRefreshException catch (x) {
            expect(x.kind, e.value);
            expect(x.toString(), isNot(contains('SECRET-BODY-TEXT')));
          }
        }
      });
    }

    test('429 carries Retry-After, capped at five minutes', () async {
      Future<AuthorizationRefreshException> hit(String ra) async {
        final t = lanWith(MockClient((_) async => http.Response('', 429, headers: {'retry-after': ra})));
        try {
          await t.requestChallenge(mobileId: 'm1');
        } on AuthorizationRefreshException catch (e) {
          return e;
        }
        throw StateError('no throw');
      }

      expect((await hit('30')).retryAfter, const Duration(seconds: 30));
      expect((await hit('99999')).retryAfter, const Duration(seconds: 300));
      expect((await hit('soon')).retryAfter, isNull);
    });

    test('no network, a socket error and a timeout are all "offline", without the platform\'s text', () async {
      for (final boom in <Object>[
        http.ClientException('Failed host lookup: secret.internal.example'),
        TimeoutException('slow'),
        StateError('anything'),
      ]) {
        final t = lanWith(MockClient((_) async => throw boom));
        try {
          await t.requestChallenge(mobileId: 'm1');
          fail('should have thrown');
        } on AuthorizationRefreshException catch (e) {
          expect(e.kind, RefreshFailureKind.offline);
          expect(e.toString(), isNot(contains('secret.internal')));
        }
      }
    });
  });

  group('a 200 that is not the protocol is refused', () {
    Future<void> badChallenge(Object body) async {
      final t = lanWith(MockClient((_) async => body is String ? http.Response(body, 200) : json(200, body)));
      await expectLater(t.requestChallenge(mobileId: 'm1'),
          throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.malformedResponse)));
    }

    const good = {'nonce': 'N', 'hubId': 'h', 'projectId': 'p', 'expiresInMs': 60000};
    test('challenge', () async {
      await badChallenge('not json');
      await badChallenge(<String, Object?>{...good, 'nonce': ''});
      await badChallenge(<String, Object?>{...good, 'nonce': 'a\nb'});
      await badChallenge(<String, Object?>{...good, 'hubId': 5});
      await badChallenge(<String, Object?>{...good, 'expiresInMs': -1});
      await badChallenge(<String, Object?>{...good}..remove('projectId'));
    });

    test('authorization', () async {
      Future<void> bad(Map<String, Object?> patch) async {
        final base = <String, Object?>{
          'mobileId': 'm1', 'hubId': 'hub-a', 'projectId': 'home-a', 'token': token,
          'issuedAt': '2026-01-01T12:00:00.000Z',
        };
        final t = lanWith(MockClient((_) async => json(200, {...base, ...patch})));
        await expectLater(t.submitRefresh(mobileId: 'm1', nonce: 'N', signatureBase64: 'S'),
            throwsA(isA<AuthorizationRefreshException>().having((e) => e.kind, 'kind', RefreshFailureKind.malformedResponse)));
      }

      await bad({'token': 'not-a-token'});
      await bad({'token': 'abc.def'});
      await bad({'issuedAt': 'yesterday-ish'});
      await bad({'mobileId': ''});
      await bad({'token': null});
    });
  });

  test('pairing now records when the token ends (so renewal can be scheduled)', () async {
    final t = HttpPairingTransport(
      baseUrl: lan,
      client: MockClient((_) async => json(200, {
            'mobileId': 'm1', 'hubId': 'hub-a', 'projectId': 'home-a',
            'token': fakeToken(mobileId: 'm1', hubId: 'hub-a', projectId: 'home-a', iatMs: 0, expMs: 300000),
            'issuedAt': '2026-01-01T12:00:00.000Z',
          })),
    );
    final before = DateTime.now();
    final a = await t.submitSignedChallenge(challengeId: 'c', signatureBase64: 's');
    expect(a.expiresAt, isNotNull);
    expect(a.expiresAt!.difference(before).inSeconds, inInclusiveRange(299, 301));
  });
}
