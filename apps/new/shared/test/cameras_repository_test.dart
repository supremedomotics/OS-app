import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

Future<CamerasFailure> _failureOf(Future<Object?> f) async {
  try {
    await f;
  } on CamerasException catch (e) {
    return e.failure;
  }
  fail('expected a CamerasException');
}

void main() {
  group('with a fake transport', () {
    test('reads only v1/cameras and returns the parsed cameras', () async {
      final paths = <String>[];
      final repo = CamerasRepository((p) async {
        paths.add(p);
        return {
          'cameras': [
            {'id': 'a', 'name': 'Front door', 'roomId': 'hall', 'streamUrl': 'rtsp://u:p@h/s', 'snapshotUrl': 'http://h/snap'}
          ]
        };
      });
      final r = await repo.list();
      expect(paths, ['v1/cameras'], reason: 'never a stream, snapshot or per-camera route');
      expect(r.cameras.single, const CameraView(id: 'a', name: 'Front door', roomId: 'hall'));
    });

    test('malformed records are skipped, a malformed document is "malformed"', () async {
      final ok = CamerasRepository((_) async => {'cameras': [1, {'id': 'a', 'name': 'A'}]});
      final r = await ok.list();
      expect(r.cameras, hasLength(1));
      expect(r.skipped, 1);
      final bad = CamerasRepository((_) async => {'cameras': 'nope'});
      expect(await _failureOf(bad.list()), CamerasFailure.malformed);
      final noKey = CamerasRepository((_) async => const {});
      expect(await _failureOf(noKey.list()), CamerasFailure.malformed);
    });

    test('authorization expiry: AuthenticationException and 401 are authExpired; 403 is notPermitted', () async {
      expect(await _failureOf(CamerasRepository((_) async => throw const AuthenticationException('x')).list()),
          CamerasFailure.authExpired);
      expect(await _failureOf(CamerasRepository((_) async => throw StateError('read failed: 401 {"error":"token abc"}')).list()),
          CamerasFailure.authExpired);
      expect(await _failureOf(CamerasRepository((_) async => throw StateError('read failed: 403 {}')).list()),
          CamerasFailure.notPermitted);
    });

    test('network trouble is unreachable: no connection, 5xx, timeout, socket-style errors', () async {
      for (final e in <Object>[
        StateError('No active Hub connection (x)'),
        StateError('read failed: 503 busy'),
        StateError('not authenticated'),
        http.ClientException('connection refused'),
        Exception('boom'),
      ]) {
        expect(await _failureOf(CamerasRepository((_) async => throw e).list()), CamerasFailure.unreachable, reason: '$e');
      }
      final never = Completer<Map<String, dynamic>>();
      final slow = CamerasRepository((_) => never.future, timeout: const Duration(milliseconds: 20));
      expect(await _failureOf(slow.list()), CamerasFailure.unreachable);
    });

    test('a non-JSON-object body is malformed', () async {
      expect(await _failureOf(CamerasRepository((_) async => throw const FormatException('bad')).list()), CamerasFailure.malformed);
    });

    test('a failure carries only its classification — never the underlying message, body or address', () async {
      const leak = 'read failed: 401 {"token":"Bearer SECRET-TOKEN","url":"rtsp://u:pw@10.0.0.5/s"}';
      try {
        await CamerasRepository((_) async => throw StateError(leak)).list();
        fail('should throw');
      } on CamerasException catch (e) {
        expect(e.toString(), isNot(contains('SECRET')));
        expect(e.toString(), isNot(contains('rtsp')));
        expect(e.toString(), isNot(contains('10.0.0.5')));
      }
    });
  });

  group('typed status (HubReadException) is what classifies — not the message text', () {
    test('the status decides, whatever the message says', () async {
      expect(await _failureOf(CamerasRepository((_) async => throw HubReadException(401, 'anything')).list()), CamerasFailure.authExpired);
      expect(await _failureOf(CamerasRepository((_) async => throw HubReadException(403)).list()), CamerasFailure.notPermitted);
      expect(await _failureOf(CamerasRepository((_) async => throw HubReadException(502, '401 in the body')).list()), CamerasFailure.unreachable,
          reason: 'a 401 mentioned in a body is not a 401');
    });

    test('it is still a StateError with the transports\' old message (nothing else had to change)', () {
      final e = HubReadException(404, 'x');
      expect(e, isA<StateError>());
      expect(e.message, 'read failed: 404 x');
    });
  });

  group('through the real HttpHubTransport (the existing authenticated client)', () {
    HttpHubTransport transport(MockClient c) =>
        HttpHubTransport(baseUrl: Uri.parse('https://hub.local'), bearerToken: () => 'tok-HOME-A', client: c);

    test('sends the Home\'s bearer and parses the Hub\'s real response shape', () async {
      final seen = <http.Request>[];
      final client = MockClient((req) async {
        seen.add(req);
        if (req.url.path == '/v1/home') return http.Response('{}', 200);
        return http.Response(
            jsonEncode({
              'cameras': [
                {'id': 'cam', 'name': 'Garden', 'roomId': null, 'snapshotUrl': 'http://cam/snap', 'streamUrl': 'rtsp://u:p@cam/s'}
              ]
            }),
            200);
      });
      final t = transport(client);
      await t.authenticate();
      final r = await CamerasRepository(t.get).list();
      expect(r.cameras.single, const CameraView(id: 'cam', name: 'Garden'));
      final read = seen.last;
      expect(read.url.path, '/v1/cameras');
      expect(read.headers['authorization'], 'Bearer tok-HOME-A');
      expect(seen.where((q) => q.url.path != '/v1/home' && q.url.path != '/v1/cameras'), isEmpty,
          reason: 'no snapshot or stream address was ever requested');
    });

    test('the transport\'s real 401 / 403 / 500 / non-object responses map to the right failure', () async {
      Future<CamerasFailure> run(int status, String body) async {
        final t = transport(MockClient((req) async =>
            req.url.path == '/v1/home' ? http.Response('{}', 200) : http.Response(body, status)));
        await t.authenticate();
        return _failureOf(CamerasRepository(t.get).list());
      }

      expect(await run(401, '{"error":"expired"}'), CamerasFailure.authExpired);
      final t = transport(MockClient((req) async => req.url.path == '/v1/home' ? http.Response('{}', 200) : http.Response('no', 401)));
      await t.authenticate();
      await expectLater(t.get('v1/cameras'), throwsA(isA<HubReadException>().having((e) => e.statusCode, 'status', 401)));
      expect(await run(403, '{"error":"forbidden"}'), CamerasFailure.notPermitted);
      expect(await run(500, 'oops'), CamerasFailure.unreachable);
      expect(await run(200, '[1,2]'), CamerasFailure.malformed);
      expect(await run(200, 'not json'), CamerasFailure.malformed);
      expect(await run(200, '{"cameras":7}'), CamerasFailure.malformed);
    });
  });
}
