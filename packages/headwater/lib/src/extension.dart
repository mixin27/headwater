part of 'client.dart';

/// Something that follows a [DataClient]. See [DataClient.attach].
///
/// The methods are called in the middle of a change, so they must not throw or
/// use the client.
abstract interface class ClientExtension {
  /// The client moved to another scope, or cleared the current one. Work for
  /// the old scope must have no effect from now on.
  void scopeChanged();

  /// The app returned or the connection is back. Try again after [delay] what
  /// waits for a later attempt.
  void revalidate(Duration delay);

  /// The client is closed.
  void clientClosed();
}

/// The connection between a client and a [ClientExtension].
final class ClientLink {
  ClientLink._(this._client, this._extension);

  final DataClient _client;
  final ClientExtension _extension;

  /// The client's clock.
  Clock get clock => _client._clock;

  /// The client's source of random numbers, for spreading out attempts.
  Random get random => _client._random;

  /// Returns a new random ID, like the ones the client gives to writes.
  String newId() => _client._newId();

  /// Sends a diagnostic event to the client's observers.
  ///
  /// [trace] connects events that belong together, see [newTrace]. [reason] must
  /// be a fixed word, never text from a server.
  void emit(
    DataEventKind kind, {
    String? label,
    int? trace,
    String? reason,
    int? count,
  }) => _client._emit(kind, label, trace: trace, reason: reason, count: count);

  /// Returns a number for [DataEvent.trace].
  int newTrace() => ++_client._traces;

  /// Stops following the client.
  void detach() => _client._links.remove(this);
}
