import 'dart:async';

/// Runs work outside any database transaction of the caller.
///
/// Drift finds the current transaction through the zone. A client can be used
/// inside a transaction of the app, but its work can outlive that transaction
/// and must not be undone with it.
final class OuterZone {
  final Zone _zone = Zone.current;

  /// Runs [action] in the zone this object was created in.
  Future<R> run<R>(Future<R> Function() action) {
    // Created here, because an error does not reach listeners in another error
    // zone.
    final done = Completer<R>();
    _zone.run(() {
      Future.sync(action).then(done.complete, onError: done.completeError);
    });
    return done.future;
  }

  /// Listens to [source] in the zone this object was created in.
  Stream<void> listen(Stream<Object?> Function() source) {
    late final StreamController<void> controller;
    StreamSubscription<Object?>? subscription;
    controller = StreamController(
      onListen: () => subscription = _zone.run(
        () => source().listen(
          (_) => controller.add(null),
          onDone: controller.close,
        ),
      ),
      onCancel: () => subscription?.cancel(),
    );
    return controller.stream;
  }
}
