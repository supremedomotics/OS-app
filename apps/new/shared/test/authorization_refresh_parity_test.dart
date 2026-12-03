import 'dart:io';

import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

/// The Hub is the protocol authority. This reads the gateway's own source and fails if the Dart
/// client's constants, message framing or routes drift from it (the same discipline as
/// `residence_contract_parity_test.dart`). The behavioural proof is `live_hub_refresh_test.dart`.
void main() {
  final pairing = File('../../../services/gateway/src/mobile-pairing.ts');
  final routes = File('../../../services/gateway/src/routes/pairing.ts');

  test('the purpose string equals the gateway\'s', () {
    if (!pairing.existsSync()) {
      markTestSkipped('gateway source not found from this working directory');
      return;
    }
    final m = RegExp(r'MOBILE_REFRESH_PURPOSE\s*=\s*"([^"]+)"').firstMatch(pairing.readAsStringSync());
    expect(m, isNotNull, reason: 'MOBILE_REFRESH_PURPOSE not found in mobile-pairing.ts');
    expect(m!.group(1), mobileRefreshPurpose);
  });

  test('the message is the gateway\'s: purpose, hub, project, mobile, nonce, joined by \\n', () {
    if (!pairing.existsSync()) return;
    final src = pairing.readAsStringSync();
    expect(
        src.contains(r'[MOBILE_REFRESH_PURPOSE, a.hubId, a.projectId, a.mobileId, a.nonce].join("\n")'), isTrue,
        reason: 'the gateway changed the signed message — the Dart client must change with it');
  });

  test('the routes are the gateway\'s', () {
    if (!routes.existsSync()) return;
    final src = routes.readAsStringSync();
    expect(src, contains('app.post("/v1/pairing/refresh/challenge"'));
    expect(src, contains('app.post("/v1/pairing/refresh"'));
    // and the body fields the gateway reads
    expect(src, contains('mobileId?: unknown; nonce?: unknown; signatureBase64?: unknown'));
  });
}
