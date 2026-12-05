import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supreme_os_ui/supreme_os_ui.dart';

import '../../main.dart';
import '../_shared/layer_parts.dart';

/// Cameras — the residence's cameras by room (§ camera foundation, phase 2). A layer, like Devices:
/// reached from Control and from a space, never a destination of its own and never a separate CCTV app.
///
/// What is shown is exactly what the Hub reports about each camera: its name and its space. There is
/// NO picture and NO live view yet — each camera is a neutral plate, drawn here, because the Hub's
/// snapshot and stream addresses are never read by this app (they can carry the installer's
/// credentials, and playback will arrive through the Hub's authenticated stream route). The sheet
/// says so plainly instead of pretending.

/// Opens the cameras as a layer. [spaceId] scopes it to one space. [stacked] when opened from inside
/// another layer (Control), so the layer beneath cannot show through.
Future<void> openCameras(BuildContext context, {String? spaceId, bool stacked = false}) {
  final profile = SurfaceScope.of(context);
  return showSupremeLayer<void>(
    context,
    presentation: shellNavigationFor(profile).controlPresentation,
    fold: profile.fold,
    semanticLabel: 'Cameras',
    stacked: stacked,
    builder: (_) => CamerasLayerBody(spaceId: spaceId),
  );
}

Future<void> openCameraSheet(BuildContext context, String cameraId) {
  final profile = SurfaceScope.of(context);
  return showSupremeLayer<void>(
    context,
    presentation: shellNavigationFor(profile).controlPresentation,
    fold: profile.fold,
    semanticLabel: 'Camera',
    stacked: true, // always opened from the list
    builder: (_) => CameraSheetBody(cameraId: cameraId),
  );
}

/// What a Cameras entry (in Control or on a room page) says about the list right now, in the
/// homeowner's words — never a status code or an exception. [attention] marks a state that needs the
/// homeowner's notice (the entry then speaks in the brass accent, like "not responding" elsewhere).
class CameraEntrySummary {
  final String line;
  final bool attention;
  const CameraEntrySummary(this.line, {this.attention = false});
}

/// [spaceId] scopes the count to one room.
CameraEntrySummary cameraEntrySummary(CameraListState s, {String? spaceId}) {
  switch (s.status) {
    case CameraListStatus.loading:
      return const CameraEntrySummary('Checking…');
    case CameraListStatus.loaded:
      final n = spaceId == null ? s.cameras.length : s.inRoom(spaceId).length;
      return CameraEntrySummary(n == 0 ? 'No cameras yet' : camerasCountWords(n));
    case CameraListStatus.empty:
      return const CameraEntrySummary('No cameras yet');
    case CameraListStatus.error:
      return switch (s.failure!) {
        CamerasFailure.authExpired => const CameraEntrySummary('Access needs renewing', attention: true),
        CamerasFailure.notPermitted => const CameraEntrySummary('Not available to you', attention: true),
        CamerasFailure.unreachable || CamerasFailure.malformed =>
          const CameraEntrySummary('Unavailable right now', attention: true),
      };
  }
}

/// Whether the entry is drawn. In Control for the whole residence it is ALWAYS there, so cameras can be
/// reached (and their status understood) even when the first read failed. On a room page it is drawn
/// only when it has something to say about THAT room: its cameras, or a problem reading them — never
/// a "no cameras" line on every room, and never a flash while the first read is still under way.
bool cameraEntryVisible(CameraListState s, {String? spaceId}) {
  if (spaceId == null) return true;
  if (s.status == CameraListStatus.error) return true;
  return s.status == CameraListStatus.loaded && s.inRoom(spaceId).isNotEmpty;
}

String camerasCountWords(int n) => '$n ${n == 1 ? 'camera' : 'cameras'}';

/// What went wrong, in the homeowner's words. Never an exception, an address or a status code.
String cameraFailureWords(CamerasFailure f) => switch (f) {
      CamerasFailure.authExpired => 'This phone’s access to the residence needs to be renewed.',
      CamerasFailure.notPermitted => 'You don’t have access to this residence’s cameras.',
      CamerasFailure.unreachable => 'Cameras aren’t available right now.',
      CamerasFailure.malformed => 'The residence sent its cameras in a form this app can’t read.',
    };

// ── the list ──────────────────────────────────────────────────────────────────────────────

class CamerasLayerBody extends ConsumerStatefulWidget {
  final String? spaceId;
  const CamerasLayerBody({super.key, this.spaceId});
  @override
  ConsumerState<CamerasLayerBody> createState() => _CamerasLayerBodyState();
}

class _CamerasLayerBodyState extends ConsumerState<CamerasLayerBody> {
  @override
  void initState() {
    super.initState();
    // Opening the layer is a reason to look again — unless the very first read is still under way. Quiet:
    // an empty or error state stays as it is until the answer replaces it (no "Loading…" flash), and a
    // refresh while the connection is down keeps the specific state showing (see CamerasController).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final c = ref.read(camerasControllerProvider);
      if (c.state.status != CameraListStatus.loading) c.refresh(quiet: true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(cameraListProvider).valueOrNull ?? const CameraListState.loading();
    final snap = ref.watch(residenceViewProvider).valueOrNull?.snapshot;
    final spaces = snap?.spaces ?? const <Space>[];
    final space = widget.spaceId == null ? null : snap?.space(widget.spaceId!);
    final scoped = widget.spaceId != null;

    final shown = scoped ? list.inRoom(widget.spaceId!) : list.cameras;
    final groups = groupCameras(list.cameras, spaces, spaceId: widget.spaceId);
    final rooms = groups.where((g) => g.space != null).length;

    String? subtitle;
    if (list.status == CameraListStatus.loaded && shown.isNotEmpty) {
      subtitle = camerasCountWords(shown.length) +
          (!scoped && rooms > 0 ? ' · $rooms ${rooms == 1 ? 'room' : 'rooms'}' : '');
    }

    return LayerFrame(
      frameKey: const ValueKey('cameras-layer'),
      kicker: space?.name ?? 'Residence',
      title: space == null ? 'Cameras' : '${space.name} cameras',
      subtitle: subtitle,
      child: switch (list.status) {
        CameraListStatus.loading => layerSay('Loading…'),
        CameraListStatus.error => _Problem(failure: list.failure!, onRetry: () => ref.read(camerasControllerProvider).refresh()),
        CameraListStatus.empty => layerSay(
            scoped ? 'No cameras are installed in this space.' : 'No cameras are part of this residence yet.'),
        CameraListStatus.loaded => shown.isEmpty
            ? layerSay(scoped ? 'No cameras are installed in this space.' : 'No cameras are part of this residence yet.')
            : ListView(
                key: const ValueKey('cameras-list'),
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  for (final g in groups) ...[
                    // A single space's own page needs no heading naming itself.
                    if (!scoped) _Heading(g),
                    _Grid(cameras: g.cameras),
                  ],
                ],
              ),
      },
    );
  }
}

class _Problem extends StatelessWidget {
  final CamerasFailure failure;
  final VoidCallback onRetry;
  const _Problem({required this.failure, required this.onRetry});
  @override
  Widget build(BuildContext context) => Column(
        key: const ValueKey('cameras-error'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          layerSay(cameraFailureWords(failure)),
          const SizedBox(height: 8),
          // Renewing access happens in Settings; a retry cannot fix it, so it is not offered then.
          if (failure != CamerasFailure.authExpired && failure != CamerasFailure.notPermitted)
            SupremeAct('Try again', key: const ValueKey('cameras-retry'), fontSize: 16, onTap: onRetry),
        ],
      );
}

class _Heading extends StatelessWidget {
  final CameraGroup group;
  const _Heading(this.group);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 22, bottom: 10),
        child: Row(children: [
          Expanded(
            child: Text(
                (group.space?.name ?? 'Not placed in a space').toUpperCase(),
                key: ValueKey('cameras-group-${group.space?.id ?? 'unplaced'}'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: layerText.body.copyWith(fontSize: 11, letterSpacing: 2.2, color: const Color(0x66F7F4EE))),
          ),
          Text('${group.cameras.length}', style: layerText.body.copyWith(fontSize: 12, color: SupremeColorScheme.text3)),
        ]),
      );
}

/// Two columns from a phone's width up (the Layer's own content width, ~340 dp on a 390 dp phone, so a
/// camera overview shows several at a glance instead of one huge plate each), three on a wide layer,
/// one only on a very narrow one — by the room the layer actually has, not by device sniffing.
class _Grid extends StatelessWidget {
  final List<CameraView> cameras;
  const _Grid({required this.cameras});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const gap = 14.0;
        final w = box.maxWidth;
        final cols = w >= 900 ? 3 : (w >= 330 ? 2 : 1);
        final cell = (w - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: gap, children: [
          for (final c in cameras) SizedBox(width: cell, child: CameraCard(camera: c)),
        ]);
      });
}

/// A camera's card: a neutral plate where its picture will be, then its name. The room is the
/// heading above the card, so the card does not repeat it.
class CameraCard extends StatelessWidget {
  final CameraView camera;
  const CameraCard({super.key, required this.camera});

  @override
  Widget build(BuildContext context) => SupremeTappable(
        key: ValueKey('camera-${camera.id}'),
        onTap: () => openCameraSheet(context, camera.id),
        semanticLabel: camera.name,
        radius: 8,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const CameraPlate(),
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 10, 2, 4),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(camera.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: layerText.body.copyWith(fontSize: 16)),
                ]),
              ),
              const SizedBox(width: 10, height: 16, child: CustomPaint(painter: ChevronMark())),
            ]),
          ),
        ]),
      );
}

/// The neutral stand-in for a camera's picture: the surface colour, a hairline, the camera glyph.
/// Drawn here — nothing is fetched to fill it.
class CameraPlate extends StatelessWidget {
  final double aspect;
  const CameraPlate({super.key, this.aspect = 16 / 9});
  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: aspect,
        child: Container(
          key: const ValueKey('camera-plate'),
          decoration: BoxDecoration(
            color: SupremeColorScheme.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: SupremeColorScheme.rule),
          ),
          child: const Center(child: SupremeGlyph('photo_camera', size: 32, color: SupremeColorScheme.text3)),
        ),
      );
}

// ── the camera sheet ──────────────────────────────────────────────────────────────────────

class CameraSheetBody extends ConsumerWidget {
  final String cameraId;
  const CameraSheetBody({super.key, required this.cameraId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(cameraListProvider).valueOrNull ?? const CameraListState.loading();
    final snap = ref.watch(residenceViewProvider).valueOrNull?.snapshot;
    final camera = list.byId(cameraId);

    if (camera == null) {
      return LayerFrame(
        frameKey: const ValueKey('camera-sheet'),
        kicker: 'Camera',
        title: 'Camera',
        child: layerSay(list.status == CameraListStatus.loading
            ? 'Loading…'
            : list.status == CameraListStatus.error
                ? cameraFailureWords(list.failure!)
                : 'This camera is no longer part of the residence.'),
      );
    }

    final place = camera.roomId == null ? null : snap?.space(camera.roomId!)?.name;
    return LayerFrame(
      frameKey: const ValueKey('camera-sheet'),
      kicker: ['Camera', if (place != null) place].join(' · '),
      title: camera.name,
      child: ListView(
        key: const ValueKey('camera-sheet-list'),
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const Padding(padding: EdgeInsets.only(top: 12), child: CameraPlate()),
          layerKicker('Live view'),
          layerSay('Live view isn’t available yet.'),
          layerKicker('Information'),
          layerInfoRow('Where', place ?? 'Not placed in a space'),
        ],
      ),
    );
  }
}
