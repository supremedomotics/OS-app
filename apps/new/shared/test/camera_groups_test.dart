import 'package:supreme_os_core/supreme_os_core.dart';
import 'package:test/test.dart';

CameraView _c(String id, String? room) => CameraView(id: id, name: 'Cam $id', roomId: room);

void main() {
  const spaces = [Space(id: 'living', name: 'Living Room'), Space(id: 'kitchen', name: 'Kitchen'), Space(id: 'study', name: 'Study')];

  test('groups follow the residence\'s space order, empty spaces are not listed, unplaced come last', () {
    final g = groupCameras([_c('a', 'kitchen'), _c('b', null), _c('c', 'living'), _c('d', 'kitchen')], spaces);
    expect(g.map((x) => x.space?.id), ['living', 'kitchen', null]);
    expect(g[1].cameras.map((c) => c.id), ['a', 'd']);
    expect(g.last.cameras.map((c) => c.id), ['b']);
  });

  test('a camera in a space this residence does not have is treated as unplaced, never dropped', () {
    final g = groupCameras([_c('a', 'ghost-room')], spaces);
    expect(g.single.space, isNull);
    expect(g.single.cameras.single.id, 'a');
  });

  test('scoped to one space: only that space, no unplaced group', () {
    final g = groupCameras([_c('a', 'kitchen'), _c('b', null), _c('c', 'living')], spaces, spaceId: 'kitchen');
    expect(g.single.space?.id, 'kitchen');
    expect(g.single.cameras.map((c) => c.id), ['a']);
    expect(groupCameras([_c('b', null)], spaces, spaceId: 'study'), isEmpty);
  });

  test('no cameras, no groups', () => expect(groupCameras(const [], spaces), isEmpty));
}
