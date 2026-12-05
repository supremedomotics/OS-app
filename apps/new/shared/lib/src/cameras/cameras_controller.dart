/// The camera list of ONE Home, as a state the UI renders (§ camera foundation, phase 1).
///
/// Home isolation is structural: a controller is built over one Home's connection and is DISPOSED when
/// that Home stops being active (the composition root rebuilds it on every Home switch or sign-out).
/// A read that was still in flight at that moment finds the controller disposed and its result is
/// dropped — it can never surface in the next Home's list. Within one controller a newer refresh
/// supersedes an older one the same way (a generation number), so a slow stale read cannot overwrite
/// a fresh one.
///
/// Connection awareness (when the Home's connection is supplied): a read is only ever issued over an
/// authenticated connection. While the connection is coming up or coming back (`reconnecting`,
/// discovering, connecting) an initial load waits at most [CamerasController.reconnectGrace], then says
/// "unavailable" with a retry path; a list already on screen is kept through a reconnect. A rejected
/// authorization is its own state and is never downgraded to "unreachable" by a refresh.
library;

import 'dart:async';

import '../connection/connection_manager.dart';
import 'camera.dart';
import 'cameras_repository.dart';

enum CameraListStatus { loading, loaded, empty, error }

/// Starts a one-shot timer. Injectable so tests drive the reconnect deadline deterministically.
typedef CameraTimerFactory = Timer Function(Duration after, void Function() onFire);

class CameraListState {
  final CameraListStatus status;
  final List<CameraView> cameras;
  final CamerasFailure? failure;

  /// A refresh is in flight over a list already on screen (so the UI need not flash a spinner).
  final bool refreshing;

  const CameraListState._(this.status, this.cameras, this.failure, this.refreshing);
  const CameraListState.loading() : this._(CameraListStatus.loading, const [], null, false);
  const CameraListState.empty() : this._(CameraListStatus.empty, const [], null, false);
  const CameraListState.loaded(List<CameraView> cameras, {bool refreshing = false})
      : this._(CameraListStatus.loaded, cameras, null, refreshing);
  const CameraListState.error(CamerasFailure failure)
      : this._(CameraListStatus.error, const [], failure, false);

  CameraListState _refreshing() => CameraListState._(status, cameras, failure, true);

  CameraView? byId(String id) {
    for (final c in cameras) {
      if (c.id == id) return c;
    }
    return null;
  }

  List<CameraView> inRoom(String roomId) => [
        for (final c in cameras)
          if (c.roomId == roomId) c
      ];

  @override
  bool operator ==(Object other) =>
      other is CameraListState &&
      other.status == status &&
      other.failure == failure &&
      other.refreshing == refreshing &&
      _same(other.cameras, cameras);

  @override
  int get hashCode => Object.hash(status, failure, refreshing, cameras.length);

  static bool _same(List<CameraView> a, List<CameraView> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

class CamerasController {
  /// How long an INITIAL load waits for a connection that is still coming up before it reports
  /// "unavailable". Matches the 15 s bound of the read itself ([CamerasRepository.timeout]); the
  /// connection manager's own backoff (2 s, 4 s, 8 s …) fits several attempts inside it.
  static const defaultReconnectGrace = Duration(seconds: 15);

  final CamerasRepository _repository;
  final Duration reconnectGrace;
  final CameraTimerFactory _startTimer;
  final StreamController<CameraListState> _changes = StreamController<CameraListState>.broadcast();
  StreamSubscription<HubConnectionState>? _connectionSub;

  CameraListState _state = const CameraListState.loading();
  int _generation = 0;
  bool _disposed = false;
  bool _wasConnected = false;

  /// The Home's latest known connection state; null when this controller is not connection-aware.
  HubConnectionState? _connection;
  Timer? _grace;

  /// [connection] is the Home's connection state. With it, the first read waits for an authenticated
  /// connection and a later reconnect re-reads; a rejected authorization shows as such. Without it
  /// (a simulated residence, tests) the first read starts at once.
  CamerasController(
    this._repository, {
    Stream<HubConnectionState>? connection,
    HubConnectionState? initial,
    this.reconnectGrace = defaultReconnectGrace,
    CameraTimerFactory? startTimer,
  }) : _startTimer = startTimer ?? Timer.new {
    if (connection == null) {
      unawaited(refresh());
      return;
    }
    _connectionSub = connection.listen(_onConnection);
    if (initial != null) _onConnection(initial);
  }

  CameraListState get state => _state;
  Stream<CameraListState> get changes => _changes.stream;
  bool get isDisposed => _disposed;

  void _onConnection(HubConnectionState s) {
    if (_disposed) return;
    _connection = s;
    if (s.isConnected) {
      _cancelGrace();
      if (!_wasConnected) {
        _wasConnected = true;
        unawaited(refresh());
      }
      return;
    }
    _wasConnected = false;
    switch (s.status) {
      case ConnectionStatus.authenticationFailed:
        _cancelGrace();
        _generation++; // anything still in flight belongs to the rejected session
        _emit(const CameraListState.error(CamerasFailure.authExpired));
      case ConnectionStatus.offline:
        // Nothing is coming: an initial load says so now rather than waiting out the grace period.
        _cancelGrace();
        if (_state.status == CameraListStatus.loading) {
          _generation++;
          _emit(const CameraListState.error(CamerasFailure.unreachable));
        }
      default:
        // discovering / connecting / authenticating / reconnecting: the connection is on its way (or
        // retrying). A list on screen stays; an initial load waits, but only so long.
        if (_state.status == CameraListStatus.loading) _armGrace();
    }
  }

  void _armGrace() {
    if (_grace != null) return;
    final mine = _generation;
    _grace = _startTimer(reconnectGrace, () {
      _grace = null;
      // Superseded (a read began, a newer state arrived) or this Home is gone: nothing to say.
      if (_disposed || mine != _generation || _state.status != CameraListStatus.loading) return;
      if (_connection?.isConnected ?? false) return;
      _generation++;
      _emit(const CameraListState.error(CamerasFailure.unreachable));
    });
  }

  void _cancelGrace() {
    _grace?.cancel();
    _grace = null;
  }

  /// Re-reads the list. Safe to call at any time, any number of times: only the newest call's
  /// result is applied, and nothing is applied once disposed.
  ///
  /// With a connection to consult, no read is issued unless it is connected: a refresh while the
  /// connection is down keeps whatever specific state is showing (an authorization problem stays an
  /// authorization problem) and the read happens by itself when the connection returns. A retry from
  /// "unavailable" while the connection is still coming up simply waits again (bounded).
  ///
  /// [quiet] — a look-again with nothing to show for it (the layer was reopened): an empty or error
  /// state stays on screen until the answer replaces it, instead of flashing "Loading…".
  Future<void> refresh({bool quiet = false}) async {
    if (_disposed) return;
    final conn = _connection;
    if (_connectionSub != null && !(conn?.isConnected ?? false)) {
      _refreshWhileDisconnected(conn, quiet: quiet);
      return;
    }
    final mine = ++_generation;
    _cancelGrace();
    if (_state.status == CameraListStatus.loaded) {
      _emit(_state._refreshing());
    } else if (_state.status != CameraListStatus.loading && !quiet) {
      _emit(const CameraListState.loading());
    }
    CameraListState next;
    try {
      final parsed = await _repository.list();
      next = parsed.cameras.isEmpty
          ? const CameraListState.empty()
          : CameraListState.loaded(parsed.cameras);
    } on CamerasException catch (e) {
      next = CameraListState.error(e.failure);
    } catch (_) {
      next = const CameraListState.error(CamerasFailure.unreachable);
    }
    if (_disposed || mine != _generation) return; // superseded, or this Home is gone
    _emit(next);
  }

  void _refreshWhileDisconnected(HubConnectionState? conn, {required bool quiet}) {
    if (conn?.status == ConnectionStatus.authenticationFailed) {
      _emit(const CameraListState.error(CamerasFailure.authExpired));
      return;
    }
    if (conn?.status == ConnectionStatus.offline) {
      if (_state.status == CameraListStatus.loading) _emit(const CameraListState.error(CamerasFailure.unreachable));
      return;
    }
    // The connection is on its way. Only an "unavailable" (or an initial load that has not armed its
    // wait) turns into a fresh bounded wait; every other state is left exactly as it is.
    final unavailable = _state.status == CameraListStatus.error && _state.failure == CamerasFailure.unreachable;
    if (unavailable && !quiet) {
      _generation++;
      _emit(const CameraListState.loading());
      _armGrace();
    } else if (_state.status == CameraListStatus.loading) {
      _armGrace();
    }
  }

  void _emit(CameraListState s) {
    if (_disposed || s == _state) return;
    _state = s;
    _changes.add(s);
  }

  /// Ends this Home's list: pending reads are abandoned and the cameras are forgotten.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _cancelGrace();
    _state = const CameraListState.loading();
    await _connectionSub?.cancel();
    await _changes.close();
  }
}
