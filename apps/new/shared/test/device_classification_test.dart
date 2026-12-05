import 'dart:async';

import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

/// Device discovery → classification → room, through the REAL client pipeline (`ResidenceState`
/// hydration from `/v1/home` + `/v1/devices`, then `inventoryOf`/`functionOf`), and the camera list
/// through `CamerasRepository`.
///
/// Fixture shapes follow the Hub contracts exactly: `Room`/`Device` in
/// `packages/domain-model/src/entities.ts` (capabilities `[{kind, config}]`, state keyed by kind),
/// `CameraList` in `packages/supreme-contracts/src/phase3.ts`, and a camera device as the gateway's
/// `CameraService.register` creates it (`supremeType: "camera"`, zero capabilities, source URLs in
/// `metadata`). The capability/type COMBINATIONS are the ones real drivers emit (Casambi
/// `capabilitiesFromUnit`, commissioning `inferType`, the installer kind overrides). Ids and room
/// placement other than R&D are synthetic: no live Hub response was available to this work.

Map<String, dynamic> _room(String id, String name, int floor) => {
      'id': id, 'homeId': 'h1', 'name': name, 'floor': floor, 'building': null, 'area': null,
      'areaType': 'other', 'sortOrder': 0, 'icon': null, 'heroImageUrl': null, 'parentRoomId': null,
    };

Map<String, dynamic> _device(String id, String? room, String name, String type,
        {List<Map<String, dynamic>> caps = const [],
        Map<String, dynamic> state = const {},
        String status = 'online',
        Map<String, dynamic> metadata = const {}}) =>
    {
      'id': id, 'homeId': 'h1', 'roomId': room, 'name': name, 'supremeType': type,
      'manufacturer': null, 'model': null, 'driverId': null, 'status': status,
      'capabilities': caps, 'state': state, 'metadata': metadata,
    };

Map<String, dynamic> _cap(String kind, [Map<String, dynamic> config = const {}]) => {'kind': kind, 'config': config};

const _secret = 'rtsp://admin:S3cret@192.168.0.50:554/stream1';

/// The six cameras the user's Hub reports, by name. Only the R&D camera's room is known (R&D).
final _cameraNames = ['Sample Room', 'Living', 'Main Entry', 'Workstation', 'R&D', 'Entry Passage'];
String _camRoom(String name) => switch (name) {
      'R&D' => 'rnd',
      'Living' => 'living',
      'Main Entry' || 'Entry Passage' => 'entry',
      'Workstation' => 'office',
      _ => 'sample',
    };

final _rooms = [
  _room('living', 'Living', 0), _room('entry', 'Entry', 0), _room('office', 'Workstation', 1),
  _room('rnd', 'R&D', 1), _room('sample', 'Sample Room', 1),
];

final _devices = <Map<String, dynamic>>[
  // Cameras: as CameraService.register creates them.
  for (final (i, n) in _cameraNames.indexed)
    _device('cam-$i', _camRoom(n), n, 'camera', metadata: {'streamUrl': _secret, 'snapshotUrl': 'http://192.168.0.50/snap.jpg'}),
  // Lighting: installer "light" override (onoff), commissioning inferType dimmer/color_light, a
  // Casambi LED controller (brightness + color).
  _device('l-onoff', 'rnd', 'R&D Pendant', 'light', caps: [_cap('onoff')], state: {'onoff': {'kind': 'onoff', 'on': true}}),
  _device('l-dim', 'living', 'Living Dimmer', 'dimmer', caps: [_cap('brightness')], state: {'brightness': {'kind': 'brightness', 'on': true, 'level': 40}}),
  _device('l-led', 'living', 'Cove LED', 'color_light',
      caps: [_cap('brightness'), _cap('color')],
      state: {'brightness': {'kind': 'brightness', 'on': false, 'level': 0}, 'color': {'kind': 'color', 'on': false, 'level': 0, 'hue': null, 'saturation': null, 'kelvin': 2700}}),
  // A switching actuator with no lighting evidence (commissioning inferType → "switch").
  _device('sw', 'rnd', 'Socket', 'switch', caps: [_cap('onoff')], state: {'onoff': {'kind': 'onoff', 'on': false}}),
  // Climate: an AC with declared modes; a thermostat with no mode list.
  _device('ac', 'office', 'Office AC', 'thermostat',
      caps: [_cap('temperature', {'modes': ['off', 'cool', 'heat', 'auto', 'fan_only'], 'temperatureRange': {'min': 16, 'max': 30, 'step': 0.5}})],
      state: {'temperature': {'kind': 'temperature', 'ambientC': 24.5, 'targetC': 22, 'mode': 'cool'}}),
  _device('tstat', 'living', 'Floor heating', 'thermostat',
      caps: [_cap('temperature')], state: {'temperature': {'kind': 'temperature', 'ambientC': 21, 'targetC': 21, 'mode': 'heat'}}),
  // Curtains & blinds: KNX position without motion feedback (moving null); one with feedback.
  _device('curtain', 'living', 'Living Curtain', 'cover', caps: [_cap('position')], state: {'position': {'kind': 'position', 'position': 100, 'moving': null}}),
  _device('blind', 'office', 'Office Blind', 'cover', caps: [_cap('position')], state: {'position': {'kind': 'position', 'position': 30, 'moving': false}}),
  // A cover-typed device with no position capability (a motor on an on/off relay): no evidence.
  _device('motor', 'entry', 'Gate motor', 'cover', caps: [_cap('onoff')], state: {'onoff': {'kind': 'onoff', 'on': false}}),
  // Unknown or unsupported.
  _device('fan', 'office', 'Ceiling fan', 'fan', caps: [_cap('fan')]),
  _device('kp', 'entry', 'Entry keypad', 'keypad'),
  _device('weird', 'entry', 'Unknown thing', 'something_new'),
];

Future<ResidenceSnapshot> _hydrate(List<Map<String, dynamic>> devices, {List<Map<String, dynamic>>? rooms}) async {
  Future<Map<String, dynamic>> get(String path) async => switch (path) {
        'v1/home' => {'home': {'id': 'h1', 'name': 'Test Residence'}, 'rooms': rooms ?? _rooms},
        'v1/devices' => {'devices': devices},
        'v1/scenes' => {'scenes': <Object?>[]},
        _ => <String, dynamic>{},
      };
  final frames = StreamController<Map<String, dynamic>>();
  final s = ResidenceState(get: get, frames: frames.stream);
  await s.start();
  final snap = s.snapshot;
  await s.dispose();
  await frames.close();
  return snap;
}

void main() {
  late ResidenceSnapshot snap;
  setUp(() async => snap = await _hydrate(_devices));

  DeviceFunction fn(String id) => functionOf(snap.devices[id]!);

  group('cameras', () {
    test('every camera device is classified as a camera — never Other — with its identity and room intact', () {
      for (final (i, n) in _cameraNames.indexed) {
        final d = snap.devices['cam-$i']!;
        expect(fn('cam-$i'), DeviceFunction.cameras, reason: n);
        expect(d.name, n);
        expect(d.roomId, _camRoom(n));
        expect(d.capabilities, isEmpty, reason: 'a camera declares no controls');
      }
      final inv = inventoryOf(snap);
      final cams = inv.madeOf.singleWhere((g) => g.function == DeviceFunction.cameras);
      expect(cams.count, 6);
      expect(inv.madeOf.singleWhere((g) => g.function == DeviceFunction.other).floors
          .expand((f) => f.rooms).expand((r) => r.devices).map((e) => e.device.supremeType), isNot(contains('camera')));
    });

    test('the R&D camera is under the R&D room, in the R&D-scoped inventory too', () {
      final inv = inventoryOf(snap);
      final cams = inv.madeOf.singleWhere((g) => g.function == DeviceFunction.cameras);
      final rnd = cams.floors.expand((f) => f.rooms).singleWhere((r) => r.space?.id == 'rnd');
      expect(rnd.space!.name, 'R&D');
      expect(rnd.devices.map((e) => e.device.name), ['R&D']);
      final scoped = inventoryOf(snap, spaceId: 'rnd');
      expect(scoped.madeOf.map((g) => '${g.function.heading} · ${g.count}'), ['Lighting · 1', 'Cameras · 1', 'Other · 1'],
          reason: 'the R&D room holds a light, a camera and a socket — the camera is NOT "Other · 1"');
    });

    test('a camera is listed with reachability only: never "in use", offline needs attention', () async {
      expect(deviceStateSentence(snap.devices['cam-4']!), 'Responding');
      expect(deviceInUse(snap.devices['cam-4']!), isFalse);
      final off = await _hydrate([_device('c', 'rnd', 'R&D', 'camera', status: 'offline')]);
      final inv = inventoryOf(off);
      expect(inv.attention.single.function, DeviceFunction.cameras);
      expect(inv.attention.single.sentence, 'Not responding');
      expect(inv.inUse, isEmpty);
    });

    test('nothing of a camera\'s stream or snapshot address enters the client device model', () {
      final d = snap.devices['cam-4']!;
      final everything = [d.id, d.name, d.roomId, d.supremeType, d.capabilities, d.state].join('|');
      expect(everything, isNot(contains('S3cret')));
      expect(everything, isNot(contains('rtsp')));
      expect(everything, isNot(contains('192.168.0.50')));
    });

    test('the type is matched exactly as the contract defines it (no name heuristics)', () async {
      final s = await _hydrate([
        _device('a', 'rnd', 'Camera at the door', 'switch', caps: [_cap('onoff')]), // named like a camera
        _device('b', 'rnd', 'X', 'Camera'), // not a contract value
      ]);
      expect(functionOf(s.devices['a']!), DeviceFunction.other);
      expect(functionOf(s.devices['b']!), DeviceFunction.other);
    });

    test('/v1/cameras with all six cameras: all parsed, R&D in R&D, no URL retained', () async {
      final body = {
        'cameras': [
          for (final (i, n) in _cameraNames.indexed)
            {'id': 'cam-$i', 'name': n, 'roomId': _camRoom(n), 'snapshotUrl': 'http://192.168.0.50/snap.jpg', 'streamUrl': _secret},
        ]
      };
      final r = await CamerasRepository((p) async => body).list();
      expect(r.cameras.map((c) => c.name), _cameraNames);
      expect(r.skipped, 0);
      final groups = groupCameras(r.cameras, snap.spaces);
      expect(groups.singleWhere((g) => g.space?.id == 'rnd').cameras.single.name, 'R&D');
      expect(groups.expand((g) => g.cameras), hasLength(6));
      expect(r.cameras.map((c) => c.toString()).join(), isNot(contains('rtsp')));
      // The same identity on both routes: a camera view id IS the device id.
      expect(r.cameras.map((c) => c.id).toSet(), {for (final (i, _) in _cameraNames.indexed) 'cam-$i'});
    });
  });

  group('lighting', () {
    test('a typed on/off light, a dimmer and an LED controller (brightness + colour) are Lighting', () {
      expect(fn('l-onoff'), DeviceFunction.lighting);
      expect(fn('l-dim'), DeviceFunction.lighting);
      expect(fn('l-led'), DeviceFunction.lighting);
    });

    test('their capabilities are preserved: dimming only where brightness is declared', () {
      final onoff = RoomLights.of([snap.devices['l-onoff']!], const [])!;
      expect(onoff.dimmable, isFalse);
      expect(onoff.toggle().single.command['capability'], 'onoff');
      final dim = RoomLights.of([snap.devices['l-dim']!], const [])!;
      expect(dim.dimmable, isTrue);
      expect(dim.toggle().single.command['capability'], 'brightness');
      expect(snap.devices['l-led']!.capabilities.keys, containsAll(['brightness', 'color']));
      expect(deviceStateSentence(snap.devices['l-dim']!), 'On · 40%');
    });

    test('a switching actuator with no lighting evidence is NOT assumed to be a light', () {
      expect(fn('sw'), DeviceFunction.other);
    });
  });

  group('climate', () {
    test('an AC and a thermostat are Climate, with their declared modes and range only', () {
      expect(fn('ac'), DeviceFunction.climate);
      expect(fn('tstat'), DeviceFunction.climate);
      final ac = RoomClimate.allOf([snap.devices['ac']!], const []).single;
      expect(ac.modes, ['off', 'cool', 'heat', 'auto', 'fan_only']);
      expect(ac.minC, 16);
      expect(ac.maxC, 30);
      final t = RoomClimate.allOf([snap.devices['tstat']!], const []).single;
      expect(t.modes, isEmpty, reason: 'no mode list declared → no mode control is offered');
      expect(deviceStateSentence(snap.devices['ac']!), '24.5° · set to 22.0°');
    });

    test('a fan (no temperature capability) is not Climate', () {
      expect(fn('fan'), DeviceFunction.other);
    });
  });

  group('curtains and blinds', () {
    test('a curtain and a blind declaring position are Shades, with position feedback', () {
      expect(fn('curtain'), DeviceFunction.shades);
      expect(fn('blind'), DeviceFunction.shades);
      expect(deviceStateSentence(snap.devices['curtain']!), 'Open');
      expect(deviceStateSentence(snap.devices['blind']!), '30% open');
    });

    test('motion "unknown" (null) is not reported as settled travel; open/close/stop/set are the contract actions', () {
      final s = RoomShades.of([snap.devices['curtain']!], const [])!;
      expect(s.moving, isFalse);
      expect(deviceInUse(snap.devices['curtain']!), isFalse);
    });

    test('a cover-typed motor on an on/off relay (no position) is not assumed to be a curtain', () {
      expect(fn('motor'), DeviceFunction.other);
    });
  });

  group('unknown, counts and isolation', () {
    test('unknown types, keypads and fans stay Other; a record with no id is dropped safely', () async {
      expect(fn('weird'), DeviceFunction.other);
      expect(fn('kp'), DeviceFunction.other);
      final s = await _hydrate([
        {'name': 'no id', 'supremeType': 'light'},
        _device('ok', 'rnd', 'OK', 'light', caps: [_cap('onoff')]),
      ]);
      expect(s.devices.keys, ['ok']);
    });

    test('every device is in exactly one group, and the counts add up to the total', () {
      final inv = inventoryOf(snap);
      final listed = [
        for (final g in inv.madeOf)
          for (final f in g.floors)
            for (final r in f.rooms) ...r.devices.map((e) => e.device.id)
      ];
      expect(listed.toSet().length, listed.length, reason: 'no device twice');
      expect(listed.length, inv.total);
      expect(inv.total, _devices.length);
      expect({for (final g in inv.madeOf) g.function.heading: g.count},
          {'Lighting': 3, 'Shades': 2, 'Climate': 2, 'Cameras': 6, 'Other': 5});
    });

    test('a repeated device record (refresh/reconnect duplicate) is one device', () async {
      final s = await _hydrate([..._devices, _devices.first]);
      expect(s.devices.length, _devices.length);
      expect(inventoryOf(s).madeOf.singleWhere((g) => g.function == DeviceFunction.cameras).count, 6);
    });

    test('another Home\'s devices are a different snapshot entirely (nothing carried over)', () async {
      final other = await _hydrate([_device('x', 'r', 'Other home light', 'light', caps: [_cap('onoff')])],
          rooms: [_room('r', 'Room', 0)]);
      expect(other.devices.keys, ['x']);
      expect(inventoryOf(other).madeOf.map((g) => g.function), [DeviceFunction.lighting]);
    });
  });
}
