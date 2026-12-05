/// Reads the active Home's cameras through the Hub connection the app already has (§ camera
/// foundation, phase 1). It adds no networking of its own: [CamerasGet] is the authenticated
/// `HubTransport.get` of the ONE active Home (the composition root passes `ConnectionManager.get`,
/// which is rebuilt on every Home switch), so a request can only ever carry that Home's own bearer.
library;

import 'dart:async';

import '../connection/transport.dart';
import 'camera.dart';

typedef CamerasGet = Future<Map<String, dynamic>> Function(String path);

enum CamerasFailure {
  /// The Hub turned this Mobile's authorization away (401, or a rejected session). Re-pair/refresh.
  authExpired,

  /// Authorized, but not allowed to view cameras (403).
  notPermitted,

  /// No connection to the Hub right now, or it did not answer.
  unreachable,

  /// The Hub answered with something that is not a camera list.
  malformed,
}

/// A camera read that failed. Carries ONLY the classification: the underlying exception text can hold
/// a response body or an address, so it is never kept, wrapped or printed.
class CamerasException implements Exception {
  final CamerasFailure failure;
  const CamerasException(this.failure);
  @override
  String toString() => 'CamerasException(${failure.name})';
}

class CamerasRepository {
  /// The only route this repository reads. Stream and snapshot routes are not its business.
  static const listPath = 'v1/cameras';

  final CamerasGet _get;
  final Duration timeout;
  CamerasRepository(this._get, {this.timeout = const Duration(seconds: 15)});

  Future<CameraListParse> list() async {
    final Map<String, dynamic> body;
    try {
      body = await _get(listPath).timeout(timeout);
    } catch (e) {
      throw CamerasException(_classify(e));
    }
    try {
      return parseCameraList(body);
    } on CameraListFormatException {
      throw const CamerasException(CamerasFailure.malformed);
    }
  }

  // The transports throw [HubReadException] (a StateError carrying the HTTP status) for a read the Hub
  // answered with an error; only the status is read. A plain StateError from a transport that does not
  // (a test double) is still understood by its legacy `read failed: <status>` prefix, and its
  // remaining text (a response body) is dropped.
  static final _legacyStatus = RegExp(r'^read failed: (\d{3})');

  static CamerasFailure _classify(Object e) {
    if (e is AuthenticationException) return CamerasFailure.authExpired;
    if (e is StateError) {
      final code = e is HubReadException
          ? e.statusCode
          : int.tryParse(_legacyStatus.firstMatch(e.message)?.group(1) ?? '');
      if (code == 401) return CamerasFailure.authExpired;
      if (code == 403) return CamerasFailure.notPermitted;
      return CamerasFailure.unreachable;
    }
    // A body that is not a JSON object (FormatException / TypeError from the transport's decode).
    if (e is FormatException || e is TypeError) return CamerasFailure.malformed;
    return CamerasFailure.unreachable;
  }
}
