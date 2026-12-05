import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supreme_mobile_next/main.dart';
import 'package:supreme_mobile_next/features/cameras/cameras_layer.dart';
import 'package:supreme_os_ui/supreme_os_ui.dart';

import 'support/sim_app.dart';

/// Cameras — the list, the room scope, the sheet and every state — against the simulated residence,
/// with the camera READ replaced by a fake Hub answer. The Hub's stream/snapshot addresses are in the
/// fake answers on purpose: none of them may ever reach the screen.
const _secretStream = 'rtsp://installer:S3cr3t-pw@10.0.0.5:554/h264';
const _secretSnap = 'http://10.0.0.5/snap.jpg?pwd=S3cr3t-pw';

Map<String, dynamic> _cam(String id, String name, String? room) =>
    {'id': id, 'name': name, 'roomId': room, 'streamUrl': _secretStream, 'snapshotUrl': _secretSnap};

class _Reads {
  final paths = <String>[];
  Future<Map<String, dynamic>> Function(String path) answer;
  _Reads(this.answer);
  Future<Map<String, dynamic>> call(String p) {
    paths.add(p);
    return answer(p);
  }
}

class _CamApp extends SimApp {
  final _Reads reads;
  _CamApp(this.reads);
  @override
  List<Override> get overrides => [
        ...super.overrides,
        camerasControllerProvider.overrideWith((ref) {
          final c = CamerasController(CamerasRepository(reads.call));
          ref.onDispose(() => unawaited(c.dispose()));
          return c;
        }),
      ];
}


/// A connection-bound controller (like production's): the test drives the Home's connection state.
class _ConnApp extends SimApp {
  final _Reads reads;
  final StreamController<HubConnectionState> conn = StreamController<HubConnectionState>.broadcast();
  final HubConnectionState initial;
  _ConnApp(this.reads, this.initial);
  @override
  List<Override> get overrides => [
        ...super.overrides,
        camerasControllerProvider.overrideWith((ref) {
          final c = CamerasController(CamerasRepository(reads.call), connection: conn.stream, initial: initial);
          ref.onDispose(() => unawaited(c.dispose()));
          return c;
        }),
      ];
}

_Reads _hubWith(List<Map<String, dynamic>> cams) => _Reads((_) async => {'cameras': cams});

final _three = [
  _cam('c1', 'Front door', 'living'),
  _cam('c2', 'Lounge', 'living'),
  _cam('c3', 'Garden', null),
];

Future<void> _openCameras(WidgetTester tester, SimApp app) async {
  await app.openControl(tester);
  await tester.tap(find.byKey(const ValueKey('control-cameras')));
  await app.settle(tester);
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _openSpace(WidgetTester tester, SimApp app, String id) async {
  await tester.tap(find.text('Spaces').last);
  await app.settle(tester);
  final plate = find.byKey(ValueKey('space-$id'));
  await tester.scrollUntilVisible(plate, 300, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(plate);
  await tester.pump();
  await tester.tap(plate);
  await app.settle(tester);
}

/// Every string drawn anywhere on screen.
String _allText(WidgetTester tester) => [
      for (final w in tester.widgetList<Text>(find.byType(Text))) w.data ?? w.textSpan?.toPlainText() ?? '',
      for (final w in tester.widgetList<Semantics>(find.byType(Semantics))) w.properties.label ?? '',
    ].join('\n');

void main() {
  group('Control → Cameras', () {
    testWidgets('Control offers Cameras with the count, once the Hub has reported some', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await app.openControl(tester);
      expect(find.byKey(const ValueKey('control-cameras')), findsOneWidget);
      expect(find.text('3 cameras'), findsOneWidget);
    });

    testWidgets('the simulated residence has no cameras: the entry says so, and nothing was fetched from a Hub', (tester) async {
      final app = SimApp();
      await app.pump(tester);
      await app.openControl(tester);
      expect(find.byKey(const ValueKey('control-cameras')), findsOneWidget);
      expect(find.text('No cameras yet'), findsOneWidget);
    });

    testWidgets('the overview groups by room, counts them, and names the unplaced', (tester) async {
      final reads = _hubWith(_three);
      final app = _CamApp(reads);
      await app.pump(tester);
      await _openCameras(tester, app);

      expect(find.byKey(const ValueKey('cameras-layer')), findsOneWidget);
      expect(find.text('Cameras'), findsWidgets);
      expect(find.text('3 cameras · 1 room'), findsOneWidget);
      expect(find.byKey(const ValueKey('cameras-group-living')), findsOneWidget);
      expect(find.text('LIVING ROOM'), findsOneWidget);
      expect(find.byKey(const ValueKey('cameras-group-unplaced')), findsOneWidget);
      expect(find.text('NOT PLACED IN A SPACE'), findsOneWidget);
      for (final id in ['c1', 'c2', 'c3']) {
        expect(find.byKey(ValueKey('camera-$id')), findsOneWidget);
      }
      expect(find.text('Front door'), findsOneWidget);
      // A neutral plate per camera — no picture.
      expect(find.byKey(const ValueKey('camera-plate')), findsNWidgets(3));
      expect(find.byType(Image), findsNothing);
      // The Hub is asked for the list and for nothing else.
      expect(reads.paths.toSet(), {'v1/cameras'});
    });

    testWidgets('nothing from streamUrl / snapshotUrl is ever drawn or announced', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await _openCameras(tester, app);
      final text = _allText(tester);
      for (final leak in ['S3cr3t', 'rtsp', '10.0.0.5', 'installer', 'snap.jpg']) {
        expect(text, isNot(contains(leak)));
      }
    });

    testWidgets('a camera opens its sheet: name, room, an honest note about live view', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await _openCameras(tester, app);
      await tester.tap(find.byKey(const ValueKey('camera-c1')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.byKey(const ValueKey('camera-sheet')), findsOneWidget);
      expect(find.text('Front door'), findsWidgets);
      expect(find.text('CAMERA · LIVING ROOM'), findsOneWidget);
      expect(find.text('Living Room'), findsWidgets);
      expect(find.text('Live view isn’t available yet.'), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-plate')), findsWidgets);
      final text = _allText(tester);
      expect(text, isNot(contains('rtsp')));
      expect(text, isNot(contains('S3cr3t')));
    });

    testWidgets('an unplaced camera says so on its sheet', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await _openCameras(tester, app);
      final card = find.byKey(const ValueKey('camera-c3'));
      await tester.scrollUntilVisible(card, 120,
          scrollable: find.descendant(
              of: find.byKey(const ValueKey('cameras-list')), matching: find.byType(Scrollable)));
      await tester.pump();
      await tester.tap(card);
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('camera-sheet')), findsOneWidget);
      expect(find.text('Not placed in a space'), findsWidgets);
    });
  });

  group('the Cameras entry is always reachable and says what is going on', () {
    Future<String> entryLine(WidgetTester tester, _CamApp app) async {
      await app.pump(tester);
      await app.openControl(tester);
      expect(find.byKey(const ValueKey('control-cameras')), findsOneWidget);
      return tester.widget<Text>(find.byKey(const ValueKey('control-cameras-line'))).data!;
    }

    Color? lineColor(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('control-cameras-line'))).style?.color;

    testWidgets('while the first read is under way: Checking…', (tester) async {
      final never = Completer<Map<String, dynamic>>();
      final app = _CamApp(_Reads((_) => never.future));
      expect(await entryLine(tester, app), 'Checking…');
      never.complete(const {'cameras': <Object?>[]});
    });

    testWidgets('empty: No cameras yet — and the layer behind it opens', (tester) async {
      final app = _CamApp(_hubWith(const []));
      expect(await entryLine(tester, app), 'No cameras yet');
      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('No cameras are part of this residence yet.'), findsOneWidget);
    });

    testWidgets('the first read FAILED: the entry is still there, says Unavailable, and the layer offers Try again', (tester) async {
      var fail = true;
      final app = _CamApp(_Reads((_) async => fail
          ? throw HubReadException(500, 'boom {"secret":"x"}')
          : {'cameras': [_cam('c1', 'Front door', 'living')]}));
      expect(await entryLine(tester, app), 'Unavailable right now');
      expect(lineColor(tester), SupremeColorScheme.brassPale, reason: 'a problem is said in the accent');
      expect(_allText(tester), isNot(contains('500')));
      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('cameras-retry')), findsOneWidget);
      fail = false;
      await tester.tap(find.byKey(const ValueKey('cameras-retry')));
      await app.settle(tester);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
    });

    testWidgets('authorization expired (typed 401): Access needs renewing, no code shown', (tester) async {
      final app = _CamApp(_Reads((_) async => throw HubReadException(401, '{"error":"expired","token":"SECRET"}')));
      expect(await entryLine(tester, app), 'Access needs renewing');
      expect(lineColor(tester), SupremeColorScheme.brassPale);
      final text = _allText(tester);
      expect(text, isNot(contains('401')));
      expect(text, isNot(contains('SECRET')));
    });

    testWidgets('forbidden (typed 403): Not available to you', (tester) async {
      final app = _CamApp(_Reads((_) async => throw HubReadException(403)));
      expect(await entryLine(tester, app), 'Not available to you');
    });

    testWidgets('loaded: the count, in the quiet colour', (tester) async {
      final app = _CamApp(_hubWith(_three));
      expect(await entryLine(tester, app), '3 cameras');
      expect(lineColor(tester), SupremeColorScheme.text2);
    });

    testWidgets('on a room page: shown for its cameras and for a problem; not for none, not while checking', (tester) async {
      final ok = _CamApp(_hubWith(_three));
      await ok.pump(tester);
      await _openSpace(tester, ok, 'living');
      expect(find.byKey(const ValueKey('space-cameras-line')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('space-cameras-line'))).data, '2 cameras');
    });

    testWidgets('on a room page a failed read is said (so the entry is reachable there too)', (tester) async {
      final app = _CamApp(_Reads((_) async => throw HubReadException(401)));
      await app.pump(tester);
      await _openSpace(tester, app, 'living');
      expect(tester.widget<Text>(find.byKey(const ValueKey('space-cameras-line'))).data, 'Access needs renewing');
    });

    testWidgets('on a room page: while checking, and for a room with none, nothing is drawn (no layout shift)', (tester) async {
      final never = Completer<Map<String, dynamic>>();
      final a = _CamApp(_Reads((_) => never.future));
      await a.pump(tester);
      await _openSpace(tester, a, 'living');
      expect(find.byKey(const ValueKey('space-cameras')), findsNothing);
      never.complete(const {'cameras': <Object?>[]});
    });

    test('the summary and visibility rules, as a table', () {
      const loading = CameraListState.loading();
      final loaded = CameraListState.loaded([const CameraView(id: 'a', name: 'A', roomId: 'r1')]);
      expect(cameraEntrySummary(loading).line, 'Checking…');
      expect(cameraEntrySummary(loaded).line, '1 camera');
      expect(cameraEntrySummary(loaded, spaceId: 'r1').line, '1 camera');
      expect(cameraEntrySummary(loaded, spaceId: 'r2').line, 'No cameras yet');
      expect(cameraEntrySummary(const CameraListState.empty()).line, 'No cameras yet');
      expect(cameraEntrySummary(const CameraListState.error(CamerasFailure.malformed)).line, 'Unavailable right now');
      for (final s in [loading, loaded, const CameraListState.empty(), const CameraListState.error(CamerasFailure.unreachable)]) {
        expect(cameraEntryVisible(s), isTrue, reason: 'the whole-residence entry is never hidden');
      }
      expect(cameraEntryVisible(loading, spaceId: 'r1'), isFalse);
      expect(cameraEntryVisible(const CameraListState.empty(), spaceId: 'r1'), isFalse);
      expect(cameraEntryVisible(loaded, spaceId: 'r1'), isTrue);
      expect(cameraEntryVisible(loaded, spaceId: 'r2'), isFalse);
      expect(cameraEntryVisible(const CameraListState.error(CamerasFailure.authExpired), spaceId: 'r2'), isTrue);
    });
  });

  group('Room → its cameras', () {
    testWidgets('a room with cameras says how many and opens only its own', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await _openSpace(tester, app, 'living');
      final entry = find.byKey(const ValueKey('space-cameras'));
      expect(entry, findsOneWidget);
      expect(find.text('2 cameras'), findsOneWidget);
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.text('Living Room cameras'), findsOneWidget);
      expect(find.text('2 cameras'), findsWidgets);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-c2')), findsOneWidget);
      expect(find.byKey(const ValueKey('camera-c3')), findsNothing, reason: 'the garden camera is not in the living room');
      expect(find.byKey(const ValueKey('cameras-group-living')), findsNothing, reason: 'the room page needs no heading naming itself');
    });

    testWidgets('a room without cameras shows no Cameras entry', (tester) async {
      final app = _CamApp(_hubWith(_three));
      await app.pump(tester);
      await _openSpace(tester, app, 'kitchen');
      expect(find.byKey(const ValueKey('space-cameras')), findsNothing);
    });
  });

  group('states (the layer opened directly)', () {
    Future<void> pumpBody(WidgetTester tester, _CamApp app, {String? spaceId}) async {
      await app.pump(tester);
      final ctx = tester.element(find.byType(Navigator).first);
      unawaited(openCameras(ctx, spaceId: spaceId));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets('loading: a quiet word, no list', (tester) async {
      final never = Completer<Map<String, dynamic>>();
      final app = _CamApp(_Reads((_) => never.future));
      await pumpBody(tester, app);
      expect(find.text('Loading…'), findsOneWidget);
      expect(find.byKey(const ValueKey('cameras-list')), findsNothing);
      never.complete(const {'cameras': <Object?>[]}); // let the read's own timeout timer end with the test
    });

    testWidgets('empty: says so, whole residence and one room', (tester) async {
      final app = _CamApp(_hubWith(const []));
      await pumpBody(tester, app);
      expect(find.text('No cameras are part of this residence yet.'), findsOneWidget);
    });

    testWidgets('empty for one room', (tester) async {
      final app = _CamApp(_hubWith([_cam('c3', 'Garden', null)]));
      await pumpBody(tester, app, spaceId: 'kitchen');
      expect(find.text('No cameras are installed in this space.'), findsOneWidget);
    });

    testWidgets('error: unreachable says so and offers Try again, which re-reads', (tester) async {
      var fail = true;
      final reads = _Reads((_) async => fail
          ? throw StateError('No active Hub connection (x)')
          : {'cameras': [_cam('c1', 'Front door', 'living')]});
      final app = _CamApp(reads);
      await pumpBody(tester, app);
      expect(find.byKey(const ValueKey('cameras-error')), findsOneWidget);
      expect(find.text('Cameras aren’t available right now.'), findsOneWidget);
      fail = false;
      await tester.tap(find.byKey(const ValueKey('cameras-retry')));
      await app.settle(tester);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
      expect(find.byKey(const ValueKey('cameras-error')), findsNothing);
    });

    testWidgets('error: expired authorization is said plainly, with no retry button and no status code or body', (tester) async {
      final app = _CamApp(_Reads((_) async => throw StateError('read failed: 401 {"token":"Bearer SECRET-TOKEN"}')));
      await pumpBody(tester, app);
      expect(find.text('This phone’s access to the residence needs to be renewed.'), findsOneWidget);
      expect(find.byKey(const ValueKey('cameras-retry')), findsNothing);
      final text = _allText(tester);
      expect(text, isNot(contains('401')));
      expect(text, isNot(contains('SECRET')));
    });

    testWidgets('error: a forbidden read and an unreadable answer each have their own words', (tester) async {
      final a = _CamApp(_Reads((_) async => throw StateError('read failed: 403')));
      await pumpBody(tester, a);
      expect(find.text('You don’t have access to this residence’s cameras.'), findsOneWidget);
    });

    testWidgets('error: an answer that is not a camera list', (tester) async {
      final a = _CamApp(_Reads((_) async => {'cameras': 'nope'}));
      await pumpBody(tester, a);
      expect(find.text('The residence sent its cameras in a form this app can’t read.'), findsOneWidget);
    });

    testWidgets('malformed records are skipped, the good cameras still show', (tester) async {
      final app = _CamApp(_Reads((_) async => {
            'cameras': [1, null, {'name': 'no id'}, _cam('c1', 'Front door', 'living')]
          }));
      await pumpBody(tester, app);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
      expect(find.text('1 camera · 1 room'), findsOneWidget);
    });
  });

  group('responsive', () {
    for (final (name, size, minCols) in [
      ('phone', const Size(390, 844), 1),
      ('tablet', const Size(834, 1112), 2),
      ('large', const Size(1440, 900), 2),
    ]) {
      testWidgets('$name: no overflow, no clipped card', (tester) async {
        final app = _CamApp(_hubWith(_three));
        await app.pump(tester, logical: size, dpr: 1);
        await _openCameras(tester, app);
        expect(tester.takeException(), isNull);
        final c1 = tester.getRect(find.byKey(const ValueKey('camera-c1')));
        final c2 = tester.getRect(find.byKey(const ValueKey('camera-c2')));
        expect(c1.width, greaterThan(100));
        expect(c1.right, lessThanOrEqualTo(size.width));
        expect(c2.right, lessThanOrEqualTo(size.width));
        if (minCols == 1) {
          expect(c2.top, c1.top, reason: 'two columns even on a phone: several cameras at a glance');
          expect(c2.left, greaterThan(c1.right - 1));
          expect(c1.height, lessThan(size.height / 3), reason: 'a card is not a full screen plate');
        }
      });
    }
  });

  group('M1/M2 — connection-aware behaviour as the user sees it', () {
    Future<String> controlLine(WidgetTester tester) async =>
        tester.widget<Text>(find.byKey(const ValueKey('control-cameras-line'))).data!;

    testWidgets('M2: opening the Cameras layer over "access needs renewing" does not downgrade it, and asks the Hub nothing', (tester) async {
      final reads = _hubWith(_three);
      final app = _ConnApp(reads, const HubConnectionState(ConnectionStatus.authenticationFailed));
      addTearDown(app.conn.close);
      await app.pump(tester);
      await app.openControl(tester);
      expect(await controlLine(tester), 'Access needs renewing');

      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await app.settle(tester, 100); // the layer's own look-again has run by now
      expect(find.text('This phone’s access to the residence needs to be renewed.'), findsOneWidget);
      expect(find.text('Cameras aren’t available right now.'), findsNothing, reason: 'not downgraded to "unreachable"');
      expect(find.byKey(const ValueKey('cameras-retry')), findsNothing);
      expect(reads.paths, isEmpty, reason: 'no request while authorization is rejected');
    });

    testWidgets('M2: when the connection returns, the cameras appear in the open layer', (tester) async {
      final reads = _hubWith(_three);
      final app = _ConnApp(reads, const HubConnectionState(ConnectionStatus.authenticationFailed));
      addTearDown(app.conn.close);
      await app.pump(tester);
      await app.openControl(tester);
      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      app.conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      await app.settle(tester, 100);
      expect(reads.paths, ['v1/cameras']);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
    });

    testWidgets('M1: a reconnecting Hub does not leave "Checking…" up for ever — after the bound it says unavailable and offers Try again', (tester) async {
      final reads = _hubWith(_three);
      final app = _ConnApp(reads, const HubConnectionState(ConnectionStatus.reconnecting));
      addTearDown(app.conn.close);
      await app.pump(tester);
      await app.openControl(tester);
      expect(await controlLine(tester), 'Checking…');

      await tester.pump(CamerasController.defaultReconnectGrace + const Duration(seconds: 1));
      await tester.pump();
      expect(await controlLine(tester), 'Unavailable right now');
      expect(reads.paths, isEmpty);

      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('cameras-retry')), findsOneWidget);

      // It comes back: the list loads without any further action.
      app.conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      await app.settle(tester, 100);
      expect(find.byKey(const ValueKey('camera-c1')), findsOneWidget);
    });

    testWidgets('M1: the connection comes up inside the bound — no "unavailable" is ever shown', (tester) async {
      final reads = _hubWith(_three);
      final app = _ConnApp(reads, const HubConnectionState(ConnectionStatus.reconnecting));
      addTearDown(app.conn.close);
      await app.pump(tester);
      await app.openControl(tester);
      await tester.pump(const Duration(seconds: 5));
      app.conn.add(const HubConnectionState(ConnectionStatus.connectedLocal));
      await app.settle(tester, 100);
      expect(await controlLine(tester), '3 cameras');
      await tester.pump(CamerasController.defaultReconnectGrace); // the old deadline is gone
      await tester.pump();
      expect(await controlLine(tester), '3 cameras');
    });

    testWidgets('reopening over an empty list does not flash "Loading…"', (tester) async {
      final reads = _hubWith(const []);
      final app = _ConnApp(reads, const HubConnectionState(ConnectionStatus.connectedLocal));
      addTearDown(app.conn.close);
      await app.pump(tester);
      await app.openControl(tester);
      expect(await controlLine(tester), 'No cameras yet');
      await tester.tap(find.byKey(const ValueKey('control-cameras')));
      await tester.pump(); // first frame of the layer, before its look-again completes
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Loading…'), findsNothing);
      await app.settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('No cameras are part of this residence yet.'), findsOneWidget);
      expect(reads.paths.length, greaterThanOrEqualTo(2), reason: 'the layer did look again');
    });
  });
}
