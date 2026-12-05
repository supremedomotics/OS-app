import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supreme_mobile_next/main.dart';
import 'package:supreme_os_ui/supreme_os_ui.dart';

import 'support/sim_app.dart';

/// The Devices inventory as the homeowner sees it, fed by a Hub whose `/v1/devices` includes a camera
/// (contract shape: `supremeType: "camera"`, zero capabilities, as `CameraService.register` creates it).
/// Reproduces the reported "R&D → Devices: Other · 1 · Responding" and checks it is now a camera.
Map<String, dynamic> _room(String id, String name) => {
      'id': id, 'homeId': 'h1', 'name': name, 'floor': 0, 'building': null, 'area': null,
      'areaType': 'other', 'sortOrder': 0, 'icon': null, 'heroImageUrl': null, 'parentRoomId': null,
    };

Map<String, dynamic> _device(String id, String room, String name, String type,
        {List<Map<String, dynamic>> caps = const [], Map<String, dynamic> state = const {}}) =>
    {
      'id': id, 'homeId': 'h1', 'roomId': room, 'name': name, 'supremeType': type, 'manufacturer': null,
      'model': null, 'driverId': null, 'status': 'online', 'capabilities': caps, 'state': state,
      'metadata': {'streamUrl': 'rtsp://admin:S3cret@192.168.0.50:554/s'},
    };

final _devices = [
  _device('cam-rnd', 'rnd', 'R&D', 'camera'),
  _device('pendant', 'rnd', 'R&D Pendant', 'light',
      caps: [{'kind': 'onoff', 'config': {}}], state: {'onoff': {'kind': 'onoff', 'on': true}}),
];

/// Through JSON, exactly as `HttpHubTransport.get` hands it over (`jsonDecode` of the body).
Future<Map<String, dynamic>> _hub(String p) async => jsonDecode(jsonEncode(_body(p))) as Map<String, dynamic>;

Map<String, dynamic> _body(String p) => switch (p) {
      'v1/home' => {'home': {'id': 'h1', 'name': 'Test Residence'}, 'rooms': [_room('rnd', 'R&D')]},
      'v1/devices' => {'devices': _devices},
      'v1/scenes' => {'scenes': <Object?>[]},
      'v1/cameras' => {
          'cameras': [
            {'id': 'cam-rnd', 'name': 'R&D', 'roomId': 'rnd', 'snapshotUrl': null, 'streamUrl': 'rtsp://admin:S3cret@192.168.0.50:554/s'}
          ]
        },
      _ => <String, dynamic>{},
    };

class _HubApp extends SimApp {
  final frames = StreamController<Map<String, dynamic>>.broadcast();
  @override
  List<Override> get overrides => [
        ...super.overrides,
        residenceStateProvider.overrideWith((ref) {
          final s = ResidenceState(get: _hub, frames: frames.stream);
          unawaited(s.start());
          ref.onDispose(s.dispose);
          return s;
        }),
        camerasControllerProvider.overrideWith((ref) {
          final c = CamerasController(CamerasRepository(_hub));
          ref.onDispose(() => unawaited(c.dispose()));
          return c;
        }),
      ];
}

Future<void> _openDevices(WidgetTester tester, SimApp app) async {
  await app.openControl(tester);
  await tester.tap(find.byKey(const ValueKey('control-devices')));
  await app.settle(tester);
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  testWidgets('a camera from /v1/devices is listed under Cameras, in its room — not "Other · 1"', (tester) async {
    final app = _HubApp();
    addTearDown(app.frames.close);
    await app.pump(tester);
    await _openDevices(tester, app);

    expect(find.text('2 devices'), findsOneWidget);
    expect(find.byKey(const ValueKey('devices-group-cameras')), findsOneWidget);
    expect(find.text('Cameras · 1'), findsOneWidget);
    expect(find.text('Other · 1'), findsNothing);
    expect(find.byKey(const ValueKey('devices-group-other')), findsNothing);
    expect(find.text('Lighting · 1'), findsOneWidget, reason: 'the light beside it is unaffected');
    expect(find.byKey(const ValueKey('device-cam-rnd')), findsOneWidget);
  });

  testWidgets('tapping the camera opens the camera sheet (its room, no device controls), not the device sheet', (tester) async {
    final app = _HubApp();
    addTearDown(app.frames.close);
    await app.pump(tester);
    await _openDevices(tester, app);
    final row = find.byKey(const ValueKey('device-cam-rnd'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await app.settle(tester);
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byKey(const ValueKey('camera-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('device-sheet')), findsNothing);
    expect(find.text('CAMERA · R&D'), findsOneWidget);
    expect(find.text('Live view isn’t available yet.'), findsOneWidget);
    final shown = [for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? ''].join('\n');
    expect(shown, isNot(contains('S3cret')));
    expect(shown, isNot(contains('rtsp')));
  });

  testWidgets('the light in the same room still opens its device sheet with its control', (tester) async {
    final app = _HubApp();
    addTearDown(app.frames.close);
    await app.pump(tester);
    await _openDevices(tester, app);
    final row = find.byKey(const ValueKey('device-pendant')).first; // listed under "In use now" too (it is on)
    await tester.ensureVisible(row);
    await tester.tap(row);
    await app.settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('device-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('lights-switch')), findsOneWidget);
  });
}
