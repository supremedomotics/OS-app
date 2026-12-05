/// Cameras laid out by the space they are in — the shape the Cameras layer shows (§ camera
/// foundation). Pure: it reads only the camera list and the residence's spaces.
library;

import 'package:meta/meta.dart';

import '../semantic_model.dart';
import 'camera.dart';

@immutable
class CameraGroup {
  /// The space, or null for cameras the Hub has not placed (or placed in a space this residence does
  /// not have).
  final Space? space;
  final List<CameraView> cameras;
  const CameraGroup(this.space, this.cameras);
}

/// Groups [cameras] by space, in the residence's own space order, with the unplaced ones last. A
/// space with no cameras is not listed. With [spaceId], only that space's cameras (one group, or none).
List<CameraGroup> groupCameras(List<CameraView> cameras, List<Space> spaces, {String? spaceId}) {
  final known = {for (final s in spaces) s.id};
  final groups = <CameraGroup>[];
  for (final s in spaces) {
    if (spaceId != null && s.id != spaceId) continue;
    final here = [for (final c in cameras) if (c.roomId == s.id) c];
    if (here.isNotEmpty) groups.add(CameraGroup(s, here));
  }
  if (spaceId == null) {
    final unplaced = [for (final c in cameras) if (c.roomId == null || !known.contains(c.roomId)) c];
    if (unplaced.isNotEmpty) groups.add(CameraGroup(null, unplaced));
  }
  return groups;
}
