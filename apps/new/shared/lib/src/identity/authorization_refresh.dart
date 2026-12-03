/// § F1.1 — the Mobile half of the Hub's signed authorization refresh
/// (`services/gateway/src/routes/pairing.ts`, commit `e8c2b0e`). A paired Mobile's bearer token is
/// short-lived (5 minutes); to renew it the Mobile proves it still holds the Ed25519 key it
/// registered at pairing by signing a server-issued, single-use nonce. `mobileId` is not a secret
/// (it is readable in every token), so it authenticates nothing by itself.
///
///   1. `POST /v1/pairing/refresh/challenge {mobileId}` → `{nonce, hubId, projectId, expiresInMs}`
///   2. `POST /v1/pairing/refresh {mobileId, nonce, signatureBase64}` → a fresh authorization
///      where the signature is Ed25519 over [mobileRefreshMessage].
///
/// The Hub's refusals are deliberately uniform (a revoked Mobile, a wrong key, and an expired nonce
/// are all the same 401 — it is not an oracle), so this client cannot tell them apart either. It
/// treats ONE 401 as "maybe a stale nonce" and retries once with a fresh challenge; a second 401 is
/// final: the Mobile is no longer authorized for that Home and must be paired again.
///
/// Nothing in this file logs, and no message it builds contains a token, nonce, signature or key.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'mobile_identity.dart';
import 'paired_home_authorization.dart';
import 'pairing.dart';

/// Domain-separation string — must equal `MOBILE_REFRESH_PURPOSE` in
/// `services/gateway/src/mobile-pairing.ts`. A signature made for pairing can never be replayed as
/// a refresh and vice versa.
const mobileRefreshPurpose = 'supremeos/mobile-authorization-refresh/v1';

/// The exact bytes the gateway verifies (`mobileRefreshMessage` there): purpose, Hub, Home
/// (project), Mobile and nonce, joined by `\n`, UTF-8. Refuses a field containing a line break —
/// the gateway refuses those ids too, and a line break would make the framing ambiguous.
List<int> mobileRefreshMessage({
  required String hubId,
  required String projectId,
  required String mobileId,
  required String nonce,
}) {
  for (final field in [hubId, projectId, mobileId, nonce]) {
    if (field.contains('\n') || field.contains('\r')) {
      throw ArgumentError('a refresh message field contains a line break');
    }
  }
  return utf8.encode(
      [mobileRefreshPurpose, hubId, projectId, mobileId, nonce].join('\n'));
}

/// Why a refresh attempt did not produce a new authorization.
enum RefreshFailureKind {
  /// The Hub could not be reached on this route (no network, timeout, broker says `hub_offline`).
  offline,

  /// HTTP 429 — back off (and honour `Retry-After`).
  rateLimited,

  /// HTTP 5xx from the Hub or broker.
  serverError,

  /// 401 twice, each on a FRESH nonce: the Hub no longer authorizes this Mobile for this Home
  /// (revoked, forgotten, or its key is not the one registered). Final — re-pair.
  denied,

  /// The challenge or the answer named another Hub or Home, or the token was for another
  /// Mobile/Home. Nothing was signed with it / nothing was kept.
  hubMismatch,

  /// The response was not what the protocol says (bad shape, unreadable token).
  malformedResponse,

  /// The route needs a bearer the Mobile no longer has (the broker only forwards a still-valid
  /// token). A refresh can still succeed on the local network.
  needsLan,

  /// This Hub does not offer the signed refresh (HTTP 404/405).
  unsupported,

  /// This device has no Mobile identity key to sign with.
  identityUnavailable,
}

/// A failed refresh. [message] is static text — never a token, nonce, signature or response body.
class AuthorizationRefreshException implements Exception {
  final RefreshFailureKind kind;
  final String message;
  final Duration? retryAfter;
  const AuthorizationRefreshException(this.kind, this.message, {this.retryAfter});
  @override
  String toString() => 'AuthorizationRefreshException(${kind.name}): $message';
}

class RefreshChallenge {
  final String nonce;
  final String hubId;
  final String projectId;
  final Duration validFor;
  const RefreshChallenge(
      {required this.nonce,
      required this.hubId,
      required this.projectId,
      required this.validFor});
}

/// One way to reach a Hub's refresh routes: directly on the LAN, or through the Tunnel Broker's
/// `/v1/route/:hubId/*` forward. Pairing has its own transport ([PairingTransport]) for the same
/// reason this exists: the call authenticates itself with a signature, not a session.
abstract class AuthorizationRefreshTransport {
  /// `lan` or `broker` — diagnostics only.
  String get routeLabel;

  Future<RefreshChallenge> requestChallenge({required String mobileId});

  Future<MobileAuthorization> submitRefresh({
    required String mobileId,
    required String nonce,
    required String signatureBase64,
  });
}

/// The real HTTP implementation, against the gateway's own routes. [route] turns an API path
/// (`/v1/pairing/refresh`) into the URL for THIS route to the Hub: `lanBase.resolve(path)` for the
/// LAN, `RemoteHubConfig.routeUri(...)` for the broker. [headers] is the broker's bearer (the broker
/// only forwards for a still-valid token); on the LAN it is omitted — the signature is the credential.
class HttpAuthorizationRefreshTransport implements AuthorizationRefreshTransport {
  @override
  final String routeLabel;
  final Uri Function(String path) route;
  final Map<String, String> Function()? headers;
  final http.Client _client;
  final Duration timeout;
  final DateTime Function() _now;

  HttpAuthorizationRefreshTransport({
    required this.route,
    required this.routeLabel,
    this.headers,
    http.Client? client,
    this.timeout = const Duration(seconds: 10),
    DateTime Function()? now,
  })  : _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  Future<http.Response> _post(String path, Map<String, Object?> body) async {
    final Map<String, String> extra;
    try {
      extra = headers?.call() ?? const {};
    } catch (_) {
      // The bearer closure refuses an expired/revoked session. Nothing was sent.
      throw const AuthorizationRefreshException(RefreshFailureKind.needsLan,
          'the remote route needs a valid session; try again on the home network');
    }
    try {
      return await _client
          .post(route(path),
              headers: {...extra, 'content-type': 'application/json'},
              body: jsonEncode(body))
          .timeout(timeout);
    } catch (_) {
      // Socket, DNS, TLS, timeout: all "could not reach the Hub on this route". The exception
      // text is dropped on purpose (it can carry the URL and the platform's own detail).
      throw const AuthorizationRefreshException(
          RefreshFailureKind.offline, 'the Hub could not be reached');
    }
  }

  AuthorizationRefreshException _failure(http.Response res) {
    final code = res.statusCode;
    if (code == 401) {
      return const AuthorizationRefreshException(
          RefreshFailureKind.denied, 'the Hub did not authorize this refresh');
    }
    if (code == 403) {
      // Only the broker answers 403 here: it refused the bearer it was shown.
      return const AuthorizationRefreshException(RefreshFailureKind.needsLan,
          'the remote route refused this session; try again on the home network');
    }
    if (code == 404 || code == 405) {
      return const AuthorizationRefreshException(RefreshFailureKind.unsupported,
          'this Hub does not support signed authorization refresh');
    }
    if (code == 429) {
      final secs = int.tryParse(res.headers['retry-after'] ?? '');
      return AuthorizationRefreshException(
          RefreshFailureKind.rateLimited, 'the Hub is rate limiting refreshes',
          retryAfter: secs == null || secs < 0
              ? null
              : Duration(seconds: secs > 300 ? 300 : secs));
    }
    if (code == 503) {
      return const AuthorizationRefreshException(
          RefreshFailureKind.offline, 'the Hub is not reachable right now');
    }
    if (code >= 500) {
      return const AuthorizationRefreshException(
          RefreshFailureKind.serverError, 'the Hub reported an error');
    }
    return const AuthorizationRefreshException(
        RefreshFailureKind.malformedResponse, 'the Hub refused the request');
  }

  Map<String, dynamic> _json(http.Response res) {
    try {
      final j = jsonDecode(res.body);
      if (j is Map<String, dynamic>) return j;
    } catch (_) {}
    throw const AuthorizationRefreshException(
        RefreshFailureKind.malformedResponse, 'the Hub answered with something unexpected');
  }

  static bool _id(Object? v) =>
      v is String && v.isNotEmpty && v.length <= 200 && !v.contains('\n') && !v.contains('\r');

  @override
  Future<RefreshChallenge> requestChallenge({required String mobileId}) async {
    final res = await _post('/v1/pairing/refresh/challenge', {'mobileId': mobileId});
    if (res.statusCode != 200) throw _failure(res);
    final j = _json(res);
    final nonce = j['nonce'];
    final hubId = j['hubId'];
    final projectId = j['projectId'];
    final ms = j['expiresInMs'];
    if (!_id(nonce) || !_id(hubId) || !_id(projectId) || ms is! num || ms <= 0) {
      throw const AuthorizationRefreshException(
          RefreshFailureKind.malformedResponse, 'the Hub sent an unusable challenge');
    }
    return RefreshChallenge(
        nonce: nonce as String,
        hubId: hubId as String,
        projectId: projectId as String,
        validFor: Duration(milliseconds: ms.round()));
  }

  @override
  Future<MobileAuthorization> submitRefresh({
    required String mobileId,
    required String nonce,
    required String signatureBase64,
  }) async {
    final res = await _post('/v1/pairing/refresh',
        {'mobileId': mobileId, 'nonce': nonce, 'signatureBase64': signatureBase64});
    if (res.statusCode != 200) throw _failure(res);
    final j = _json(res);
    final token = j['token'];
    final claims = token is String ? mobileTokenClaims(token) : null;
    if (!_id(j['mobileId']) ||
        !_id(j['hubId']) ||
        !_id(j['projectId']) ||
        token is! String ||
        claims == null ||
        j['issuedAt'] is! String) {
      throw const AuthorizationRefreshException(
          RefreshFailureKind.malformedResponse, 'the Hub sent an unusable authorization');
    }
    final issued = DateTime.tryParse(j['issuedAt'] as String);
    if (issued == null) {
      throw const AuthorizationRefreshException(
          RefreshFailureKind.malformedResponse, 'the Hub sent an unusable authorization');
    }
    return MobileAuthorization(
      mobileId: j['mobileId'] as String,
      hubId: j['hubId'] as String,
      projectId: j['projectId'] as String,
      token: token,
      issuedAt: issued,
      // Anchored to OUR clock at receipt (see [MobileTokenClaims.lifetime]).
      expiresAt: _now().add(claims.lifetime),
    );
  }
}

// ── The renewal service ─────────────────────────────────────────────────────────────────────

/// How renewal behaves. The defaults suit the Hub's 5-minute token.
class RefreshPolicy {
  /// Renew once this share of the token's life has passed (0.6 → at 3 min of 5).
  final double renewAtFraction;

  /// Attempts in one episode before waiting for a trigger (network change, reconnect, resume).
  final int maxAttempts;
  final Duration backoffBase;
  final Duration backoffMax;

  /// A trigger within this long of the previous attempt finishing is ignored (connectivity flaps).
  final Duration minTriggerGap;

  /// How long to wait for a Home's session to appear (it is read back from secure storage after
  /// start-up) before leaving it to the next trigger, and how many times to look.
  final Duration sessionWait;
  final int sessionWaitTries;

  const RefreshPolicy({
    this.renewAtFraction = 0.6,
    this.maxAttempts = 6,
    this.backoffBase = const Duration(seconds: 2),
    this.backoffMax = const Duration(seconds: 60),
    this.minTriggerGap = const Duration(seconds: 5),
    this.sessionWait = const Duration(seconds: 1),
    this.sessionWaitTries = 10,
  });

  Duration backoff(int failures) {
    final shift = failures <= 1 ? 0 : (failures - 1).clamp(0, 10);
    final d = backoffBase * (1 << shift);
    return d > backoffMax ? backoffMax : d;
  }
}

/// Where a Home's authorization stands.
enum RefreshStatus {
  /// No session for this Home (yet).
  noSession,

  /// Holding a good token; the next renewal is scheduled.
  healthy,

  /// A refresh is in flight.
  renewing,

  /// The last attempt failed for a transient reason; another is scheduled.
  retrying,

  /// Attempts for this episode are used up (or the route cannot work from here); nothing is
  /// scheduled until a trigger — reconnect, network change, app resume.
  waiting,

  /// The token is past its end. A refresh is still tried (it works on the LAN without a bearer).
  expired,

  /// The Hub no longer authorizes this Mobile for this Home. Final: pair again.
  denied,

  /// This device has no key to sign with. Final: pair again.
  identityLost,

  /// The Hub does not offer signed refresh.
  unsupported,
}

class RefreshEvent {
  final String hubId;
  final RefreshStatus status;
  final RefreshFailureKind? failure;

  /// Consecutive failed attempts in this episode.
  final int failures;
  const RefreshEvent(this.hubId, this.status, {this.failure, this.failures = 0});
  @override
  String toString() => 'RefreshEvent($hubId, ${status.name}, ${failure?.name}, $failures)';
}

/// What one [MobileAuthorizationRefresher.refreshNow] did.
class RefreshOutcome {
  final bool renewed;

  /// The result no longer applied (the Home was removed, re-paired, or revoked while the request
  /// was in flight) and was thrown away — nothing was stored.
  final bool stale;
  final RefreshFailureKind? failure;
  const RefreshOutcome({this.renewed = false, this.stale = false, this.failure});
  @override
  String toString() => 'RefreshOutcome(renewed: $renewed, stale: $stale, ${failure?.name})';
}

typedef RefreshTimerFactory = Timer Function(Duration delay, void Function() callback);

class _Home {
  final String hubId;
  int epoch = 0;
  Future<RefreshOutcome>? inFlight;
  Timer? timer;
  int failures = 0;
  int sessionLooks = 0;
  Duration? pendingRetryAfter;
  DateTime? lastFinished;
  RefreshStatus status = RefreshStatus.noSession;
  _Home(this.hubId);
}

/// Keeps every tracked paired Home's authorization fresh. One instance per app; per-Home state is
/// keyed by `hubId`, and every result is checked against the exact session object that started it
/// before it is stored, so Home A's answer can never land in Home B's slot, and a result that
/// arrives after the Home was removed, re-paired or revoked is discarded.
///
/// It does not build any new store or auth system: it renews the [AuthorizedMobileSession] that
/// [PairedHomeAuthorizationStore] already holds — in place, so every `bearerToken` closure
/// already handed to a transport or event stream sees the new token — and persists through the
/// store's existing `putSession` (the platform secure store in the app).
class MobileAuthorizationRefresher {
  final Ed25519MobileIdentity identity;
  final PairedHomeAuthorizationStore store;

  /// The routes to try for a Home, best first (LAN, then the broker when that Home has Remote
  /// Access on). Called afresh for every attempt, so discovery results are never stale.
  final Future<List<AuthorizationRefreshTransport>> Function(String hubId) transportsFor;
  final RefreshPolicy policy;

  /// Called after a renewed authorization has been stored (never for a discarded one). The app uses
  /// it to wake a connection that was waiting on a token.
  final void Function(String hubId)? onRenewed;
  final DateTime Function() _now;
  final RefreshTimerFactory _timer;

  final _homes = <String, _Home>{};
  final _events = StreamController<RefreshEvent>.broadcast();
  bool _disposed = false;

  MobileAuthorizationRefresher({
    required this.identity,
    required this.store,
    required this.transportsFor,
    this.policy = const RefreshPolicy(),
    this.onRenewed,
    DateTime Function()? now,
    RefreshTimerFactory? timer,
  })  : _now = now ?? DateTime.now,
        _timer = timer ?? Timer.new;

  Stream<RefreshEvent> get events => _events.stream;

  RefreshStatus statusOf(String hubId) =>
      _homes[hubId]?.status ?? RefreshStatus.noSession;

  _Home _home(String hubId) => _homes.putIfAbsent(hubId, () => _Home(hubId));

  /// Start keeping [hubId]'s authorization fresh. Idempotent.
  void track(String hubId) {
    if (_disposed) return;
    final h = _home(hubId);
    if (h.status == RefreshStatus.denied ||
        h.status == RefreshStatus.identityLost ||
        h.status == RefreshStatus.unsupported) {
      // Final states — unless the Home has since been paired again (a live session is back).
      final s = store.sessionFor(hubId);
      if (s == null || s.isRevoked) return;
      h.failures = 0;
      h.sessionLooks = 0;
    } else if (h.timer != null || h.inFlight != null) {
      return;
    }
    _arm(h);
  }

  /// Stop, and invalidate anything in flight for [hubId] (the Home was removed, or is being
  /// re-paired).
  void untrack(String hubId) {
    final h = _homes.remove(hubId);
    if (h == null) return;
    h.epoch++;
    h.timer?.cancel();
    h.timer = null;
  }

  /// The set of Homes to track: tracks new ones and untracks the rest.
  void syncTracked(Iterable<String> hubIds) {
    final want = hubIds.toSet();
    for (final id in _homes.keys.toList()) {
      if (!want.contains(id)) untrack(id);
    }
    for (final id in want) {
      track(id);
    }
  }

  /// A Home's connection came (back) up, the network changed, or the app resumed: try now if a
  /// renewal is due or a previous episode gave up. Never starts a second concurrent refresh.
  void notifyReachable([String? hubId]) {
    if (_disposed) return;
    final targets = hubId == null
        ? _homes.values.toList()
        : [if (_homes[hubId] != null) _homes[hubId]!];
    for (final h in targets) {
      if (h.inFlight != null) continue;
      final last = h.lastFinished;
      if (last != null && _now().difference(last) < policy.minTriggerGap) continue;
      if (h.status == RefreshStatus.denied ||
          h.status == RefreshStatus.identityLost ||
          h.status == RefreshStatus.unsupported) {
        continue;
      }
      final due = h.status == RefreshStatus.waiting ||
          h.status == RefreshStatus.expired ||
          h.status == RefreshStatus.noSession ||
          h.status == RefreshStatus.retrying ||
          _isDue(h);
      if (!due) continue;
      h.failures = 0;
      h.sessionLooks = 0;
      h.timer?.cancel();
      h.timer = null;
      unawaited(refreshNow(h.hubId));
    }
  }

  bool _isDue(_Home h) {
    final s = store.sessionFor(h.hubId);
    if (s == null || s.isRevoked) return false;
    final exp = s.authorization.expiresAt;
    if (exp == null) return true;
    final remaining = exp.difference(_now());
    return remaining <= Duration.zero ||
        remaining <= _lifetimeOf(s) * (1 - policy.renewAtFraction);
  }

  /// The token's whole life: what the Hub put in it; if unreadable, what is left.
  Duration _lifetimeOf(AuthorizedMobileSession s) =>
      mobileTokenLifetime(s.authorization.token) ??
      (s.authorization.expiresAt?.difference(_now()) ?? Duration.zero);

  /// Refresh [hubId] now. Concurrent calls for one Home share ONE in-flight refresh. Failures are
  /// returned, not thrown; retry/backoff follows automatically and is bounded.
  Future<RefreshOutcome> refreshNow(String hubId) {
    if (_disposed) return Future.value(const RefreshOutcome());
    final h = _home(hubId);
    final running = h.inFlight;
    if (running != null) return running;
    h.timer?.cancel();
    h.timer = null;
    final f = _cycle(h);
    h.inFlight = f;
    unawaited(f.then((_) {
      if (identical(h.inFlight, f)) h.inFlight = null;
    }));
    return f;
  }

  Future<RefreshOutcome> _cycle(_Home h) async {
    final epoch = h.epoch;
    final session = store.sessionFor(h.hubId);
    if (session == null || session.isRevoked) {
      h.lastFinished = _now();
      _after(h, epoch, const RefreshOutcome(stale: true), noSession: true);
      return const RefreshOutcome(stale: true);
    }
    _set(h, epoch, RefreshStatus.renewing);
    RefreshOutcome outcome;
    try {
      outcome = await _attempt(h, epoch, session);
    } catch (_) {
      outcome = const RefreshOutcome(failure: RefreshFailureKind.malformedResponse);
    }
    h.lastFinished = _now();
    _after(h, epoch, outcome, session: session);
    return outcome;
  }

  Future<RefreshOutcome> _attempt(_Home h, int epoch, AuthorizedMobileSession session) async {
    final auth = session.authorization;
    if (auth.hubId != h.hubId) {
      return const RefreshOutcome(failure: RefreshFailureKind.hubMismatch);
    }

    final me = await _loadIdentity();
    if (me == null) {
      return const RefreshOutcome(failure: RefreshFailureKind.identityUnavailable);
    }

    final List<AuthorizationRefreshTransport> routes;
    try {
      routes = await transportsFor(h.hubId);
    } catch (_) {
      return const RefreshOutcome(failure: RefreshFailureKind.offline);
    }
    if (routes.isEmpty) return const RefreshOutcome(failure: RefreshFailureKind.offline);

    RefreshFailureKind? worst;
    for (final route in routes) {
      if (_stale(h, epoch, session)) return const RefreshOutcome(stale: true);
      try {
        final next = await _viaRoute(route, auth);
        if (_stale(h, epoch, session)) return const RefreshOutcome(stale: true);
        session.replaceAuthorization(next);
        store.putSession(h.hubId, session);
        try {
          onRenewed?.call(h.hubId);
        } catch (_) {
          // a listener's failure must not undo a renewal that has been stored
        }
        return const RefreshOutcome(renewed: true);
      } on AuthorizationRefreshException catch (e) {
        worst = _worse(worst, e.kind);
        if (e.kind == RefreshFailureKind.rateLimited && e.retryAfter != null) {
          h.pendingRetryAfter = e.retryAfter;
        }
        // denied is a verdict from the Hub itself: do not shop it around other routes.
        if (e.kind == RefreshFailureKind.denied ||
            e.kind == RefreshFailureKind.identityUnavailable) {
          break;
        }
      }
    }
    if (_stale(h, epoch, session)) return const RefreshOutcome(stale: true);
    return RefreshOutcome(failure: worst ?? RefreshFailureKind.offline);
  }

  /// One route: challenge → verify who answered → sign → submit. A first 401 may only mean the
  /// nonce went stale (slow link, 60 s life) so it is tried ONCE more on a fresh challenge; a
  /// consumed nonce is never presented again.
  Future<MobileAuthorization> _viaRoute(
      AuthorizationRefreshTransport route, MobileAuthorization auth) async {
    AuthorizationRefreshException? first;
    for (var round = 0; round < 2; round++) {
      final challenge = await route.requestChallenge(mobileId: auth.mobileId);
      if (challenge.hubId != auth.hubId || challenge.projectId != auth.projectId) {
        throw const AuthorizationRefreshException(RefreshFailureKind.hubMismatch,
            'the challenge came from a different Hub or Home');
      }
      final String signature;
      try {
        signature = await identity.sign(mobileRefreshMessage(
            hubId: auth.hubId,
            projectId: auth.projectId,
            mobileId: auth.mobileId,
            nonce: challenge.nonce));
      } catch (_) {
        throw const AuthorizationRefreshException(RefreshFailureKind.identityUnavailable,
            'this device cannot sign: no Mobile identity is loaded');
      }
      try {
        final next = await route.submitRefresh(
            mobileId: auth.mobileId,
            nonce: challenge.nonce,
            signatureBase64: signature);
        return _checked(next, auth);
      } on AuthorizationRefreshException catch (e) {
        if (e.kind != RefreshFailureKind.denied) rethrow;
        first = e;
      }
    }
    throw first!;
  }

  /// The Hub's answer must be for THIS Mobile, Hub and Home — in its fields AND in the token's own
  /// claims — or it is discarded.
  MobileAuthorization _checked(MobileAuthorization next, MobileAuthorization auth) {
    final claims = mobileTokenClaims(next.token);
    if (next.mobileId != auth.mobileId ||
        next.hubId != auth.hubId ||
        next.projectId != auth.projectId ||
        claims == null ||
        claims.mobileId != auth.mobileId ||
        claims.hubId != auth.hubId ||
        claims.projectId != auth.projectId) {
      throw const AuthorizationRefreshException(RefreshFailureKind.hubMismatch,
          'the authorization is not for this Mobile and Home');
    }
    return next;
  }

  Future<MobileIdentity?> _loadIdentity() async {
    try {
      return await identity.load();
    } catch (_) {
      return null;
    }
  }

  bool _stale(_Home h, int epoch, AuthorizedMobileSession session) =>
      _disposed ||
      h.epoch != epoch ||
      _homes[h.hubId] != h ||
      !identical(store.sessionFor(h.hubId), session) ||
      session.isRevoked;

  /// Which failure to report when several routes failed: a verdict beats a fault beats silence.
  static RefreshFailureKind _worse(RefreshFailureKind? a, RefreshFailureKind b) {
    if (a == null) return b;
    int rank(RefreshFailureKind k) => switch (k) {
          RefreshFailureKind.denied => 8,
          RefreshFailureKind.identityUnavailable => 7,
          RefreshFailureKind.hubMismatch => 6,
          RefreshFailureKind.unsupported => 5,
          RefreshFailureKind.malformedResponse => 4,
          RefreshFailureKind.serverError => 3,
          RefreshFailureKind.rateLimited => 3,
          RefreshFailureKind.needsLan => 2,
          RefreshFailureKind.offline => 1,
        };
    return rank(b) > rank(a) ? b : a;
  }

  // ── what to do after an attempt ──────────────────────────────────────────────────────────

  void _after(_Home h, int epoch, RefreshOutcome o,
      {bool noSession = false, AuthorizedMobileSession? session}) {
    if (_disposed || h.epoch != epoch || _homes[h.hubId] != h) return; // untracked meanwhile
    if (noSession) {
      h.status = RefreshStatus.noSession;
      _emit(h);
      _lookForSessionLater(h);
      return;
    }
    if (o.renewed) {
      h.failures = 0;
      h.pendingRetryAfter = null;
      _arm(h);
      return;
    }
    if (o.stale) {
      // The session changed under us: whoever replaced it owns what happens next.
      h.failures = 0;
      _arm(h);
      return;
    }
    final failure = o.failure!;
    switch (failure) {
      case RefreshFailureKind.denied:
        // Final. Stop for good, make the session unusable here, and forget it so a restart does
        // not bring it back: the Hub no longer authorizes this Mobile for this Home.
        // Only the session that was actually refused: a Home paired again in the meantime has a
        // new session, and that one must survive.
        if (session != null && identical(store.sessionFor(h.hubId), session)) {
          session.markRevoked();
          store.clearSession(h.hubId);
        }
        h.status = RefreshStatus.denied;
        _emit(h, failure);
        return;
      case RefreshFailureKind.identityUnavailable:
        h.status = RefreshStatus.identityLost;
        _emit(h, failure);
        return;
      case RefreshFailureKind.unsupported:
        h.status = RefreshStatus.unsupported;
        _emit(h, failure);
        return;
      default:
        break;
    }
    h.failures++;
    if (h.failures >= policy.maxAttempts) {
      h.status = _expiredNow(h) ? RefreshStatus.expired : RefreshStatus.waiting;
      _emit(h, failure);
      return; // bounded: a trigger starts the next episode
    }
    var wait = policy.backoff(h.failures);
    final ra = h.pendingRetryAfter;
    if (ra != null && ra > wait) wait = ra;
    h.pendingRetryAfter = null;
    h.status = RefreshStatus.retrying;
    _emit(h, failure);
    _schedule(h, wait);
  }

  bool _expiredNow(_Home h) {
    final s = store.sessionFor(h.hubId);
    return s != null && s.authorization.isExpiredAt(_now());
  }

  /// Schedule the next renewal from the current session's expiry.
  void _arm(_Home h) {
    final s = store.sessionFor(h.hubId);
    if (s == null || s.isRevoked) {
      h.status = RefreshStatus.noSession;
      _emit(h);
      _lookForSessionLater(h);
      return;
    }
    final exp = s.authorization.expiresAt;
    if (exp == null) {
      // Expiry unknown (paired before it was recorded): renew once now to learn it.
      h.status = RefreshStatus.retrying;
      _emit(h);
      _schedule(h, Duration.zero);
      return;
    }
    final remaining = exp.difference(_now());
    if (remaining <= Duration.zero) {
      h.status = RefreshStatus.expired;
      _emit(h);
      _schedule(h, Duration.zero);
      return;
    }
    h.status = RefreshStatus.healthy;
    _emit(h);
    _schedule(h, remaining * policy.renewAtFraction);
  }

  void _lookForSessionLater(_Home h) {
    if (h.sessionLooks >= policy.sessionWaitTries) {
      h.status = RefreshStatus.waiting;
      return; // left to the next trigger
    }
    h.sessionLooks++;
    _schedule(h, policy.sessionWait, quiet: true);
  }

  void _schedule(_Home h, Duration delay, {bool quiet = false}) {
    h.timer?.cancel();
    final epoch = h.epoch;
    h.timer = _timer(delay, () {
      h.timer = null;
      if (_disposed || h.epoch != epoch || _homes[h.hubId] != h) return;
      unawaited(refreshNow(h.hubId));
    });
  }

  void _set(_Home h, int epoch, RefreshStatus s) {
    if (h.epoch != epoch) return;
    h.status = s;
    _emit(h);
  }

  void _emit(_Home h, [RefreshFailureKind? failure]) {
    if (_events.isClosed) return;
    _events.add(RefreshEvent(h.hubId, h.status, failure: failure, failures: h.failures));
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final h in _homes.values) {
      h.epoch++;
      h.timer?.cancel();
      h.timer = null;
    }
    _homes.clear();
    await _events.close();
  }
}
