/// A camera as the homeowner app knows it: an identity, a name and the space it is in — nothing
/// else (§ camera foundation, phase 1).
///
/// The Hub's `GET /v1/cameras` also returns each camera's `streamUrl` (an RTSP source that can carry
/// the installer's credentials) and `snapshotUrl` (an address on the camera itself). Neither is read
/// here: the parser takes three named fields out of the record and drops the rest, so nothing
/// sensitive can be held, logged, persisted or rendered by anything downstream. Playback will come
/// through the Hub's authenticated stream route, never from these two fields.
library;

import 'package:meta/meta.dart';

@immutable
class CameraView {
  final String id;
  final String name;

  /// The space the camera is installed in, or null when the Hub has not placed it.
  final String? roomId;

  const CameraView({required this.id, required this.name, this.roomId});

  static const _maxName = 120;
  static const _fallbackName = 'Camera';

  /// One camera from the Hub's record, or null when the record cannot be trusted as a camera (not an
  /// object, no usable id). Never throws on input it does not understand.
  static CameraView? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.trim().isEmpty) return null;
    final name = raw['name'];
    final room = raw['roomId'];
    return CameraView(
      id: id.trim(),
      name: _safeName(name),
      roomId: room is String && room.trim().isNotEmpty ? room.trim() : null,
    );
  }

  /// A name is shown to the homeowner, so one that is really an address (a camera named after its
  /// own stream URL, credentials and all) is replaced rather than displayed.
  static String _safeName(Object? n) {
    if (n is! String) return _fallbackName;
    final t = n.trim();
    if (t.isEmpty || t.contains('://')) return _fallbackName;
    return t.length > _maxName ? t.substring(0, _maxName) : t;
  }

  @override
  bool operator ==(Object other) =>
      other is CameraView && other.id == id && other.name == name && other.roomId == roomId;

  @override
  int get hashCode => Object.hash(id, name, roomId);

  // Deliberately fixed text: a camera's fields are never interpolated into logs or errors.
  @override
  String toString() => 'CameraView';
}

/// The cameras of one `/v1/cameras` response, and how many records were set aside as unusable.
@immutable
class CameraListParse {
  final List<CameraView> cameras;
  final int skipped;
  const CameraListParse(this.cameras, this.skipped);
}

/// Thrown when a response is not a camera list at all (as opposed to a list with some bad records,
/// which [parseCameraList] tolerates).
class CameraListFormatException implements Exception {
  const CameraListFormatException();
  @override
  String toString() => 'CameraListFormatException';
}

/// Parses `{ "cameras": [ … ] }`. Unusable records are skipped (and counted), a repeated id keeps its
/// first record, and the Hub's order is preserved.
CameraListParse parseCameraList(Object? body) {
  if (body is! Map) throw const CameraListFormatException();
  final list = body['cameras'];
  if (list is! List) throw const CameraListFormatException();
  final seen = <String>{};
  final out = <CameraView>[];
  var skipped = 0;
  for (final raw in list) {
    final c = CameraView.tryParse(raw);
    if (c == null || !seen.add(c.id)) {
      skipped++;
      continue;
    }
    out.add(c);
  }
  return CameraListParse(List.unmodifiable(out), skipped);
}
