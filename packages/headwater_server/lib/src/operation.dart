import 'dart:async';

import 'changes.dart';
import 'json.dart';
import 'store.dart';
import 'types.dart';

/// What a device can ask the server to do. `I` is the checked input.
final class ServerOperation<S extends SyncSession, Db, I> {
  /// Creates an operation.
  const ServerOperation({
    required this.parse,
    required this.run,
    this.mayRun,
    this.versions = const {1},
  });

  /// The versions of the input that [parse] can read.
  final Set<int> versions;

  /// Checks the input and returns it in the form that [run] needs. If it throws,
  /// the write is refused with `invalid_input`.
  final I Function(Json input, int version) parse;

  /// Whether this user may do this. Without it, every session may.
  final FutureOr<bool> Function(S session, I input)? mayRun;

  /// Applies the operation. If it throws, nothing of the write is kept and the
  /// device tries again later. It can run again, so send emails and the like
  /// only after the change is saved.
  final FutureOr<void> Function(I input, DeviceWrite<S, Db> write) run;

  /// Used by `SyncServer`. Checks the input and the permission, and returns what
  /// applies the operation.
  Future<FutureOr<void> Function(DeviceWrite<S, Db> write)> prepare(
    S session,
    Json input,
    int version,
  ) async {
    final I parsed;
    try {
      parsed = parse(input, version);
    } on Refusal {
      rethrow;
    } on Object {
      throw Refusal('invalid_input');
    }
    if (mayRun case final mayRun? when !await mayRun(session, parsed)) {
      throw Refusal('forbidden');
    }
    return (DeviceWrite<S, Db> write) => run(parsed, write);
  }
}

/// An ordered list of changes that devices follow.
final class ServerFeed<S extends SyncSession> {
  /// Creates a feed.
  const ServerFeed({required this.collections, this.mayRead, this.view});

  /// What it contains. A collection belongs to one feed.
  final Set<String> collections;

  /// Whether this user may read it. Without it, every session may.
  final bool Function(S session)? mayRead;

  /// Returns what this user sees of a record, or `null` to hide it. `value` is
  /// its data. Return a changed copy, and leave `value` as it is.
  ///
  /// It must depend only on its arguments. If the answer changes for another
  /// reason, such as a new role, change [SyncSession.access] too.
  ///
  /// Devices learn that a hidden record exists and was changed, but not more.
  /// Use another partition if that is too much.
  final Json? Function(StoredRecord record, Json value, S session)? view;
}
