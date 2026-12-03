import 'dart:async';
import 'dart:convert';

import 'package:supreme_os_core/supreme_os_core.dart';

/// A token shaped like the Hub's (`base64url(json).signature`). The signature is not verifiable by
/// a Mobile, so tests use a marker; the payload is what the client reads.
String fakeToken({
  required String mobileId,
  required String hubId,
  required String projectId,
  required int iatMs,
  required int expMs,
  String sig = 'sig',
}) {
  final payload = base64Url.encode(utf8.encode(jsonEncode({
    'mobileId': mobileId,
    'hubId': hubId,
    'projectId': projectId,
    'iat': iatMs,
    'exp': expMs,
  }))).replaceAll('=', '');
  return '$payload.$sig';
}

class ManualClock {
  DateTime now;
  ManualClock([DateTime? start]) : now = start ?? DateTime.utc(2026, 1, 1, 12);
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

class _ManualTimer implements Timer {
  final Duration delay;
  final DateTime due;
  final void Function() cb;
  bool _active = true;
  _ManualTimer(this.delay, this.due, this.cb);
  @override
  void cancel() => _active = false;
  @override
  bool get isActive => _active;
  @override
  int get tick => 0;
}

/// Deterministic timers tied to a [ManualClock]: nothing fires until the test says so.
class ManualTimers {
  final ManualClock clock;
  final _pending = <_ManualTimer>[];
  ManualTimers(this.clock);

  Timer create(Duration delay, void Function() cb) {
    final t = _ManualTimer(delay, clock.now.add(delay), cb);
    _pending.add(t);
    return t;
  }

  List<Duration> get activeDelays =>
      [for (final t in _pending) if (t.isActive) t.delay];
  int get activeCount => activeDelays.length;

  /// Advance the clock to the earliest active timer and run it.
  Future<bool> fireNext() async {
    final live = _pending.where((t) => t.isActive).toList()
      ..sort((a, b) => a.due.compareTo(b.due));
    if (live.isEmpty) return false;
    final t = live.first;
    if (t.due.isAfter(clock.now)) clock.now = t.due;
    t._active = false;
    t.cb();
    await settle();
    return true;
  }
}

/// Let queued microtasks and zero-delay futures run.
Future<void> settle([int rounds = 30]) async {
  for (var i = 0; i < rounds; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// A Hub's refresh endpoints as the gateway implements them (`routes/pairing.ts`): single-use nonces
/// that are burned on first use, a signature over the bound message checked against the key
/// registered at pairing, a uniform refusal, revocation. Used for the state-machine tests; the
/// `live_hub_*` tests run the same client against the REAL gateway.
class FakeHub {
  final String hubId;
  final String projectId;
  final String mobileId;
  final String publicKeyBase64;
  final ManualClock clock;
  final Duration tokenLife;

  bool revoked = false;
  bool offline = false;
  int serverErrorsNext = 0;
  int denyNextSubmits = 0; // a verdict for reasons the client cannot see (e.g. a stale nonce)
  int gateHits = 0;
  int rateLimitNext = 0;
  Duration? retryAfter;

  /// Completes when set, holding the next `submit` in flight (to interleave other events).
  Completer<void>? holdSubmit;

  /// If set, challenges name this Hub/Home instead (an impostor or a mix-up).
  String? lyingHubId;
  String? lyingProjectId;

  /// If set, the issued token claims this Mobile/Hub/Home instead.
  String? tokenForMobile;
  String? tokenForHub;
  String? tokenForProject;

  final issuedTokens = <String>[];
  final issuedNonces = <String>{};
  final burnedNonces = <String>{};
  final challengeCalls = <String>[]; // mobileIds
  final submitCalls = <({String mobileId, String nonce, String sig})>[];
  int refreshesGranted = 0;
  int _n = 0;

  FakeHub({
    required this.hubId,
    required this.projectId,
    required this.mobileId,
    required this.publicKeyBase64,
    required this.clock,
    this.tokenLife = const Duration(minutes: 5),
  });

  String issueToken() {
    final iat = clock.now.millisecondsSinceEpoch;
    final t = fakeToken(
      mobileId: tokenForMobile ?? mobileId,
      hubId: tokenForHub ?? hubId,
      projectId: tokenForProject ?? projectId,
      iatMs: iat,
      expMs: iat + tokenLife.inMilliseconds,
      sig: 'sig${refreshesGranted + 1}',
    );
    issuedTokens.add(t);
    return t;
  }

  MobileAuthorization authorization() => MobileAuthorization(
        mobileId: mobileId,
        hubId: hubId,
        projectId: projectId,
        token: issueToken(),
        issuedAt: clock.now,
        expiresAt: clock.now.add(tokenLife),
      );

  /// A transport onto this Hub, labelled [label].
  AuthorizationRefreshTransport route(String label) => _Route(this, label);
}

class _Route implements AuthorizationRefreshTransport {
  final FakeHub h;
  @override
  final String routeLabel;
  _Route(this.h, this.routeLabel);

  void _gate() {
    h.gateHits++;
    if (h.offline) {
      throw const AuthorizationRefreshException(
          RefreshFailureKind.offline, 'the Hub could not be reached');
    }
    if (h.serverErrorsNext > 0) {
      h.serverErrorsNext--;
      throw const AuthorizationRefreshException(
          RefreshFailureKind.serverError, 'the Hub reported an error');
    }
    if (h.rateLimitNext > 0) {
      h.rateLimitNext--;
      throw AuthorizationRefreshException(
          RefreshFailureKind.rateLimited, 'rate limited',
          retryAfter: h.retryAfter);
    }
  }

  @override
  Future<RefreshChallenge> requestChallenge({required String mobileId}) async {
    _gate();
    h.challengeCalls.add(mobileId);
    final nonce = 'nonce-${h._n++}-${routeLabel}';
    // Like the gateway: only an authorized Mobile's nonce is remembered; others get a decoy.
    if (mobileId == h.mobileId && !h.revoked) h.issuedNonces.add(nonce);
    return RefreshChallenge(
        nonce: nonce,
        hubId: h.lyingHubId ?? h.hubId,
        projectId: h.lyingProjectId ?? h.projectId,
        validFor: const Duration(seconds: 60));
  }

  @override
  Future<MobileAuthorization> submitRefresh({
    required String mobileId,
    required String nonce,
    required String signatureBase64,
  }) async {
    _gate();
    h.submitCalls.add((mobileId: mobileId, nonce: nonce, sig: signatureBase64));
    final hold = h.holdSubmit;
    if (hold != null) await hold.future;
    // Burn the nonce first, whatever happens next — exactly as the gateway does.
    final known = h.issuedNonces.remove(nonce);
    if (known) h.burnedNonces.add(nonce);
    const denied = AuthorizationRefreshException(
        RefreshFailureKind.denied, 'the Hub did not authorize this refresh');
    if (h.denyNextSubmits > 0) {
      h.denyNextSubmits--;
      throw denied;
    }
    if (!known || mobileId != h.mobileId || h.revoked) throw denied;
    final ok = await Ed25519MobileIdentity.verify(
        message: mobileRefreshMessage(
            hubId: h.hubId,
            projectId: h.projectId,
            mobileId: mobileId,
            nonce: nonce),
        signatureBase64: signatureBase64,
        publicKeyBase64: h.publicKeyBase64);
    if (!ok) throw denied;
    h.refreshesGranted++;
    return h.authorization();
  }
}
