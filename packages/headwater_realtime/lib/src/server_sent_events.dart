import 'dart:async';
import 'dart:convert';

/// One message of a `text/event-stream` response.
final class ServerSentEvent {
  /// Creates a message.
  const ServerSentEvent(this.data, {this.event = 'message', this.id});

  /// The text. Several `data` lines are joined with line breaks.
  final String data;

  /// The kind of message.
  final String event;

  /// The last ID that the server sent, if any.
  final String? id;
}

/// Reads the messages of a `text/event-stream` response from its bytes.
///
/// It works with the response stream of any HTTP client. Comments, which servers
/// send to keep the connection alive, are returned as messages with an empty
/// [ServerSentEvent.event].
///
/// Fails with a [FormatException] if one message is longer than [maxLength]
/// characters.
Stream<ServerSentEvent> readServerSentEvents(
  Stream<List<int>> bytes, {
  int maxLength = 1024 * 1024,
}) async* {
  final data = StringBuffer();
  var hasData = false;
  var event = '';
  String? id;
  await for (final line in _lines(utf8.decoder.bind(bytes), maxLength)) {
    if (line.isEmpty) {
      if (hasData) {
        yield ServerSentEvent(
          data.toString(),
          event: event.isEmpty ? 'message' : event,
          id: id,
        );
      }
      data.clear();
      hasData = false;
      event = '';
      continue;
    }
    if (line.startsWith(':')) {
      yield ServerSentEvent(line.substring(1).trim(), event: '', id: id);
      continue;
    }
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'data':
        if (hasData) data.write('\n');
        data.write(value);
        hasData = true;
        if (data.length > maxLength) {
          throw const FormatException('A message is too long.');
        }
      case 'event':
        event = value;
      case 'id' when !value.contains('\u0000'):
        id = value;
    }
  }
}

/// Splits text into lines that end with CR, LF or both, without keeping more
/// than [maxLength] characters of an unfinished one.
Stream<String> _lines(Stream<String> parts, int maxLength) async* {
  var rest = StringBuffer();
  var isFirst = true;
  var endedWithReturn = false;
  await for (var part in parts) {
    if (part.isEmpty) continue;
    if (isFirst && part.startsWith('\uFEFF')) part = part.substring(1);
    isFirst = false;
    if (endedWithReturn && part.startsWith('\n')) part = part.substring(1);
    if (part.isEmpty) {
      endedWithReturn = false;
      continue;
    }
    endedWithReturn = part.endsWith('\r');
    var start = 0;
    for (final end in _lineEnd.allMatches(part)) {
      rest.write(part.substring(start, end.start));
      yield rest.toString();
      rest = StringBuffer();
      start = end.end;
    }
    rest.write(part.substring(start));
    if (rest.length > maxLength) {
      throw const FormatException('A line is too long.');
    }
  }
}

final _lineEnd = RegExp('\r\n|\r|\n');
