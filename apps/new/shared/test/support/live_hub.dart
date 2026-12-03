import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

/// A real gateway (and, for [startBroker], a real Tunnel Broker) as a child process — see
/// `services/gateway/tools/test-hub.ts` / `test-hub-broker.ts`. Nothing on the Hub side is faked;
/// the device layer is the gateway's built-in mock backend. Null when its dependencies are not
/// installed (`pnpm install && pnpm -r build`) — the caller then skips, loudly.
class LiveHub {
  final Process process;
  final Map<String, dynamic> info;
  LiveHub(this.process, this.info);

  Uri get hubBase => Uri.parse('${info['hubBase'] ?? info['baseUrl']}/');
  Uri get brokerBase => Uri.parse('${info['brokerBase']}/');
  String? get hubId => info['hubId'] as String?;
  String get ownerEmail => (info['ownerLogin'] as Map)['email'] as String;
  String get ownerPassword => (info['ownerLogin'] as Map)['password'] as String;

  static Future<LiveHub?> start({required bool broker}) async {
    final dir = Directory('../../../services/gateway');
    final tsx = File('${dir.path}/node_modules/.bin/tsx');
    if (!tsx.existsSync()) return null;
    final p = await Process.start(
        tsx.absolute.path, [broker ? 'tools/test-hub-broker.ts' : 'tools/test-hub.ts'],
        workingDirectory: dir.absolute.path);
    unawaited(p.stderr.drain<void>());
    final line = await p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .firstWhere((l) => l.startsWith('{'))
        .timeout(const Duration(seconds: 90));
    return LiveHub(p, jsonDecode(line) as Map<String, dynamic>);
  }

  Future<void> stop() async {
    process.kill(ProcessSignal.sigterm);
    await process.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -1;
    });
  }

  /// The owner (installer) side: sign in, mint a pairing code.
  Future<String> ownerToken(http.Client c) async {
    final r = await c.post(hubBase.resolve('v1/auth/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'email': ownerEmail, 'password': ownerPassword}));
    expect(r.statusCode, 200);
    return (jsonDecode(r.body) as Map)['accessToken'] as String;
  }

  Future<String> mintPairingCode(http.Client c, String ownerToken) async {
    final r = await c.post(hubBase.resolve('v1/pairing/codes'),
        headers: {'authorization': 'Bearer $ownerToken'});
    expect(r.statusCode, 200);
    return (jsonDecode(r.body) as Map)['code'] as String;
  }

  Future<void> revoke(http.Client c, String ownerToken, String mobileId) async {
    final r = await c.post(hubBase.resolve('v1/pairing/mobiles/$mobileId/revoke'),
        headers: {'authorization': 'Bearer $ownerToken'});
    expect(r.statusCode, 200);
  }

  /// The full real pairing ceremony with the production client classes.
  Future<MobileAuthorization> pair(http.Client c, Ed25519MobileIdentity identity) async {
    final owner = await ownerToken(c);
    final code = await mintPairingCode(c, owner);
    return PairingClient(
            identity: identity,
            transport: HttpPairingTransport(baseUrl: hubBase, client: c))
        .pairUsingCode(code);
  }
}
