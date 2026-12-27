import 'dart:convert';
import 'dart:developer' as developer;

import 'package:headwater/headwater.dart';

import 'recorder.dart';
import 'report.dart';

const _isRelease = bool.fromEnvironment('dart.vm.product');

/// Shows [client] in the headwater tab of DevTools.
///
/// It keeps the last [maxEvents] events. In release builds it does nothing at
/// all. [name] tells several clients apart.
///
/// Call it once, where you create the client.
DevToolsConnection connectDevTools(
  DataClient client, {
  String name = 'client',
  int maxEvents = 2000,
}) {
  if (_isRelease) return DevToolsConnection._(null);
  final recorder = DataRecorder(client, maxEvents: maxEvents)..start();
  final connection = DevToolsConnection._(recorder);
  Service.add(name, connection, recorder);
  return connection;
}

/// A client that DevTools can see.
final class DevToolsConnection {
  DevToolsConnection._(this.recorder);

  /// Records for DevTools. It is `null` in release builds.
  final DataRecorder? recorder;

  /// Hides the client from DevTools and stops recording.
  void close() {
    recorder?.stop();
    Service.remove(this);
  }
}

/// Answers DevTools through the VM service.
abstract final class Service {
  /// The version of the methods. Change it when an older tool would fail.
  static const protocol = 1;

  /// The most events in one answer.
  static const maxPage = 500;

  static final Map<int, (String, DevToolsConnection, DataRecorder)> _clients =
      {};
  static int _ids = 0;
  static bool _isRegistered = false;

  /// Lets DevTools find a client, and registers the methods once.
  static void add(
    String name,
    DevToolsConnection connection,
    DataRecorder recorder,
  ) {
    _clients[++_ids] = (name, connection, recorder);
    if (_isRegistered) return;
    _isRegistered = true;
    methods.forEach((method, answer) {
      developer.registerExtension(method, (_, parameters) async {
        try {
          return developer.ServiceExtensionResponse.result(
            jsonEncode(await answer(parameters)),
          );
        } on Object catch (error) {
          // Only the type, because a message could hold private data.
          return developer.ServiceExtensionResponse.error(
            developer.ServiceExtensionResponse.extensionError,
            '${error.runtimeType}',
          );
        }
      });
    });
  }

  /// Forgets a client.
  static void remove(DevToolsConnection connection) =>
      _clients.removeWhere((_, client) => identical(client.$2, connection));

  /// The methods by name.
  static final Map<
    String,
    Future<Map<String, Object?>> Function(Map<String, String> parameters)
  >
  methods = {
    'ext.headwater.hello': (_) async => hello(),
    'ext.headwater.events': (parameters) async => events(parameters),
    'ext.headwater.state': state,
    'ext.headwater.record': (parameters) async => record(parameters),
  };

  static DataRecorder? _find(Map<String, String> parameters) =>
      _clients[int.tryParse(parameters['client'] ?? '')]?.$3;

  /// Lists the clients.
  static Map<String, Object?> hello() {
    _clients.removeWhere((_, client) => client.$3.client.isClosed);
    return {
      'protocol': protocol,
      'clients': [
        for (final MapEntry(key: id, value: (name, _, recorder))
            in _clients.entries)
          {'id': id, 'name': name, 'isRecording': recorder.isRecording},
      ],
    };
  }

  /// Returns the events after a number.
  static Map<String, Object?> events(Map<String, String> parameters) {
    final recorder = _find(parameters);
    if (recorder == null) return const {'isGone': true};
    final after = int.tryParse(parameters['after'] ?? '') ?? 0;
    final page = recorder.after(after, limit: maxPage).toList();
    final last = page.isEmpty ? after : page.last.sequence;
    return {
      'events': [for (final event in page) event.toJson()],
      'last': last,
      'hasMore': page.isNotEmpty && last < recorder.lastSequence,
      'dropped': recorder.dropped,
      'isRecording': recorder.isRecording,
    };
  }

  /// Returns what the client holds.
  static Future<Map<String, Object?>> state(
    Map<String, String> parameters,
  ) async {
    final recorder = _find(parameters);
    if (recorder == null || recorder.client.isClosed) {
      return const {'isGone': true};
    }
    return {'parts': DataReport.partsToJson(await recorder.client.inspect())};
  }

  /// Starts, stops or clears a recording. The client itself is not changed.
  static Map<String, Object?> record(Map<String, String> parameters) {
    final recorder = _find(parameters);
    if (recorder == null) return const {'isGone': true};
    switch (parameters['action']) {
      case 'start':
        recorder.start();
      case 'stop':
        recorder.stop();
      case 'clear':
        recorder.clear();
    }
    return {'isRecording': recorder.isRecording};
  }
}
