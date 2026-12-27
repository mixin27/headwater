import 'package:drift/drift.dart';

const Duration _longestWait = Duration(seconds: 5);

/// Runs [action] again while another connection, such as one of a background
/// task, holds the database. [action] can say that its errors are final. So
/// is a transaction that could not be rolled back, because its changes may
/// still be there.
Future<R> whenFree<R>(
  Future<R> Function(void Function(bool isFinal) setFinal) action,
) async {
  final waiting = Stopwatch()..start();
  var delay = const Duration(milliseconds: 5);
  while (true) {
    var isFinal = false;
    try {
      return await action((value) => isFinal = value);
    } on Object catch (error) {
      if (isFinal ||
          error is CouldNotRollBackException ||
          waiting.elapsed > _longestWait ||
          !'$error'.contains('database is locked')) {
        rethrow;
      }
    }
    await Future<void>.delayed(delay);
    if (delay < const Duration(milliseconds: 100)) delay *= 2;
  }
}
