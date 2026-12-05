import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

/// § camera foundation — a camera keeps an id, a name and a room. The Hub's stream and snapshot
/// addresses (which can carry credentials) are never read.
void main() {
  group('CameraView.tryParse', () {
    test('keeps exactly id, name and roomId', () {
      final c = CameraView.tryParse({'id': 'cam-1', 'name': 'Driveway', 'roomId': 'garage'})!;
      expect(c.id, 'cam-1');
      expect(c.name, 'Driveway');
      expect(c.roomId, 'garage');
    });

    test('drops streamUrl and snapshotUrl — nothing of them survives anywhere on the model', () {
      const secret = 'rtsp://installer:S3cr3t-pw@10.0.0.5:554/h264?token=abc';
      const snap = 'http://10.0.0.5/snap.jpg?user=installer&pwd=S3cr3t-pw';
      final c = CameraView.tryParse({
        'id': 'cam-1',
        'name': 'Driveway',
        'roomId': 'garage',
        'streamUrl': secret,
        'snapshotUrl': snap,
        'extra': {'auth': 'S3cr3t-pw'},
      })!;
      final everything = [c.id, c.name, c.roomId, c.toString(), c.hashCode.toString()].join('|');
      expect(everything, isNot(contains('S3cr3t')));
      expect(everything, isNot(contains('rtsp')));
      expect(everything, isNot(contains('10.0.0.5')));
      expect(c, const CameraView(id: 'cam-1', name: 'Driveway', roomId: 'garage'));
    });

    test('a name that is really an address (credentials and all) is not displayed', () {
      final c = CameraView.tryParse({'id': 'c', 'name': 'rtsp://u:p@10.0.0.5/s'})!;
      expect(c.name, 'Camera');
      expect(c.toString(), isNot(contains('10.0.0.5')));
    });

    test('a missing or non-string name falls back, an over-long one is cut', () {
      expect(CameraView.tryParse({'id': 'c'})!.name, 'Camera');
      expect(CameraView.tryParse({'id': 'c', 'name': 7})!.name, 'Camera');
      expect(CameraView.tryParse({'id': 'c', 'name': '  '})!.name, 'Camera');
      expect(CameraView.tryParse({'id': 'c', 'name': 'x' * 500})!.name.length, 120);
    });

    test('no room: null, absent, empty or the wrong type are all "not placed"', () {
      expect(CameraView.tryParse({'id': 'c', 'name': 'n', 'roomId': null})!.roomId, isNull);
      expect(CameraView.tryParse({'id': 'c', 'name': 'n'})!.roomId, isNull);
      expect(CameraView.tryParse({'id': 'c', 'name': 'n', 'roomId': ''})!.roomId, isNull);
      expect(CameraView.tryParse({'id': 'c', 'name': 'n', 'roomId': 4})!.roomId, isNull);
    });

    test('a record that cannot be a camera is rejected without throwing', () {
      for (final bad in <Object?>[null, 'cam', 3, <Object?>[], const {}, {'id': ''}, {'id': 9}, {'id': '  '}, {'name': 'x'}]) {
        expect(CameraView.tryParse(bad), isNull, reason: '$bad');
      }
    });
  });

  group('parseCameraList', () {
    test('parses a list, in the Hub order', () {
      final r = parseCameraList({
        'cameras': [
          {'id': 'b', 'name': 'B', 'roomId': 'r1'},
          {'id': 'a', 'name': 'A', 'roomId': null},
        ]
      });
      expect(r.cameras.map((c) => c.id), ['b', 'a']);
      expect(r.skipped, 0);
    });

    test('skips malformed records and a repeated id, keeps the good ones, and counts what it set aside', () {
      final r = parseCameraList({
        'cameras': [
          {'id': 'a', 'name': 'A'},
          'junk',
          null,
          {'name': 'no id'},
          {'id': 'a', 'name': 'duplicate'},
          {'id': 'c', 'name': 'C'},
        ]
      });
      expect(r.cameras.map((c) => c.id), ['a', 'c']);
      expect(r.cameras.first.name, 'A', reason: 'the first record of an id wins');
      expect(r.skipped, 4);
    });

    test('an empty list is valid (no cameras), not a format error', () {
      expect(parseCameraList({'cameras': []}).cameras, isEmpty);
    });

    test('anything that is not a camera list throws the format exception', () {
      for (final bad in <Object?>[null, 'x', 1, <Object?>[], const {}, {'cameras': null}, {'cameras': 'no'}, {'cameras': {}}]) {
        expect(() => parseCameraList(bad), throwsA(isA<CameraListFormatException>()), reason: '$bad');
      }
    });

    test('the parsed list cannot be modified by a caller', () {
      final r = parseCameraList({'cameras': [{'id': 'a', 'name': 'A'}]});
      expect(() => r.cameras.add(const CameraView(id: 'z', name: 'Z')), throwsUnsupportedError);
    });
  });
}
