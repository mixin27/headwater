import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/model.dart';

/// Calls a method of the app that is looked at.
typedef ServiceCall =
    Future<Map<String, Object?>> Function(
      String method,
      Map<String, String> arguments,
    );

/// The app cannot be asked. [message] says why, for the user.
final class Unreachable implements Exception {
  const Unreachable(this.message);

  final String message;
}

/// One client in the app.
typedef ClientInfo = ({int id, String name});

/// Follows a client in another process. It only reads, apart from starting,
/// stopping and clearing the recording.
class Inspector extends ChangeNotifier {
  Inspector(this._call);

  static const interval = Duration(seconds: 1);

  /// How many events are kept here. The app keeps fewer.
  static const maxEvents = 5000;

  /// This version of the methods is understood.
  static const protocol = 1;

  final ServiceCall _call;
  Timer? _timer;
  bool _isDisposed = false;
  bool _isBusy = false;

  /// Changes when another client is chosen, to ignore late answers.
  int _generation = 0;
  int _last = 0;

  List<ClientInfo> clients = const [];
  int? selected;

  /// Why nothing can be shown, or `null`.
  String? problem = 'Connecting…';
  bool isRecording = false;

  /// How many events are gone from the app or from here.
  int dropped = 0;
  List<RecordedEvent> events = [];
  List<Inspection> parts = const [];

  void start() {
    unawaited(refresh());
    _timer = Timer.periodic(interval, (_) => refresh());
  }

  @override
  void dispose() {
    _isDisposed = true;
    _timer?.cancel();
    super.dispose();
  }

  void select(int id) {
    if (id == selected) return;
    _reset(id);
    unawaited(refresh());
  }

  void _reset(int? id) {
    _generation++;
    selected = id;
    _last = 0;
    events = [];
    parts = const [];
    dropped = 0;
    if (!_isDisposed) notifyListeners();
  }

  /// Asks for everything new. It does nothing while an answer is awaited.
  Future<void> refresh() async {
    if (_isBusy || _isDisposed) return;
    _isBusy = true;
    try {
      await _refresh();
      if (clients.isNotEmpty) problem = null;
    } on Unreachable catch (error) {
      problem = error.message;
      // After a restart, the app counts from the beginning.
      if (selected != null) _reset(null);
      clients = const [];
    } finally {
      _isBusy = false;
    }
    if (!_isDisposed) notifyListeners();
  }

  Future<void> _refresh() async {
    final hello = await _call('ext.headwater.hello', const {});
    if (hello['protocol'] != protocol) {
      throw const Unreachable(
        'The app uses another version of headwater_devtools. '
        'Update it and restart DevTools.',
      );
    }
    clients = [
      for (final client in hello['clients']! as List)
        if (client case {'id': final int id, 'name': final String name})
          (id: id, name: name),
    ];
    if (clients.isEmpty) {
      throw const Unreachable('The app has no open client.');
    }
    if (!clients.any((client) => client.id == selected)) {
      _reset(clients.last.id);
    }
    final generation = _generation;
    final arguments = {'client': '$selected'};
    final state = await _call('ext.headwater.state', arguments);
    if (generation != _generation) return;
    parts = DataReport.parseParts(state['parts']);
    while (true) {
      final page = await _call('ext.headwater.events', {
        ...arguments,
        'after': '$_last',
      });
      if (generation != _generation) return;
      if (page['isGone'] == true) return;
      _last = page['last']! as int;
      dropped = page['dropped']! as int;
      isRecording = page['isRecording']! as bool;
      events = [...events, ...DataReport.parseEvents(page['events'])];
      if (page['hasMore'] != true) break;
    }
    if (events.length > maxEvents) {
      events = events.sublist(events.length - maxEvents);
    }
  }

  Future<void> _record(String action) async {
    try {
      final answer = await _call('ext.headwater.record', {
        'client': '$selected',
        'action': action,
      });
      if (answer['isRecording'] case final bool value) isRecording = value;
    } on Unreachable catch (error) {
      problem = error.message;
    }
    if (!_isDisposed) notifyListeners();
  }

  Future<void> toggleRecording() => _record(isRecording ? 'stop' : 'start');

  Future<void> clear() async {
    await _record('clear');
    events = [];
    dropped = 0;
    if (!_isDisposed) notifyListeners();
  }

  /// What can be copied into a bug report.
  DataReport get report =>
      DataReport(parts: parts, events: events, dropped: dropped);
}
