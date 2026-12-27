import 'scope.dart';
import 'snapshot.dart';

/// A change that a write shows on this device before the server answers.
abstract interface class LocalEdit {}

/// How a write with [LocalEdit]s ended.
enum EditResult {
  /// The server accepted it.
  confirmed,

  /// It had no effect.
  rejected,

  /// It may or may not have had an effect.
  uncertain,
}

/// Says where the shared records are inside a value of type [T].
abstract interface class EntityShape<T> {
  /// Describes a larger value that holds this one.
  ///
  /// ```dart
  /// products.list.inside<SearchResult>(
  ///   (result) => result.items,
  ///   (result, items) => result.copyWith(items: items),
  /// )
  /// ```
  ///
  /// Both functions must only depend on their arguments.
  EntityShape<W> inside<W>(
    T Function(W whole) get,
    W Function(W whole, T part) set,
  );
}

/// Keeps the records that several queries share. A client uses one of these.
///
/// All methods run synchronously, so a change and its effect on every query
/// happen in one step.
abstract interface class EntityHost {
  /// Starts to serve a client, beginning with [scope].
  void open(DataScope scope);

  /// Connects a query. [onChanged] is called after its value changed for a
  /// reason other than its own calls. With `reload`, the value is uncertain and
  /// must be loaded again.
  EntityBinding<T> bind<T>(
    DataScope scope,
    EntityShape<T> shape,
    void Function({required bool reload}) onChanged,
  );

  /// Shows [edits] until [settle] is called with the same [operationId].
  ///
  /// Throws what an edit throws, and then none of them is shown.
  void begin(DataScope scope, String operationId, List<LocalEdit> edits);

  /// Ends the edits of a write. [results] are what the server accepted, if it
  /// said so.
  void settle(
    DataScope scope,
    String operationId,
    EditResult result,
    List<LocalEdit> results,
  );

  /// Moves to [scope]. With [purge], everything of the old one is removed.
  void changeScope(DataScope scope, {required bool purge});

  /// Removes everything. It can be opened again.
  void close();
}

/// The connection between one query and the shared records in its value.
abstract interface class EntityBinding<T> {
  /// The current value, with edits.
  DataValue<T> get value;

  /// The current value without edits that are not confirmed.
  DataValue<T> get accepted;

  /// The IDs of the unanswered writes that affect [value].
  Set<String> get pendingWrites;

  /// Says that a request is about to read from the source. What it returns can
  /// be older than anything that changes from now on.
  void loadStarted();

  /// Says that the request is over, or that its result will not be used.
  void loadEnded();

  /// Takes a loaded value. Returns whether some of it may be older than what is
  /// known here, so that it should be loaded again.
  ///
  /// Throws if a record cannot be read, and then nothing changes.
  bool accept(T loaded);

  /// Takes a value from disk that was current at [validatedAt]. Returns the
  /// same as [accept].
  bool restore(T saved, DateTime validatedAt);

  /// Forgets the value.
  void clear();

  /// Ends the connection.
  void close();
}

/// Changes that lie on top of accepted data, in the order they were made.
///
/// Removing one leaves the others in place, so a refused write does not undo a
/// later one. Points in time are numbers that only grow.
final class EditStack<T> {
  final List<_Edit<T>> _edits = [];

  /// Whether there is nothing to apply.
  bool get isEmpty => _edits.isEmpty;

  /// The writes without a definite answer.
  Iterable<String> get pending =>
      _edits.where((edit) => !edit.isConfirmed).map((edit) => edit.operationId);

  /// Whether a write is still running.
  bool get isActive => _edits.any((edit) => edit.settledAt == null);

  /// Whether there is a change by [operationId].
  bool contains(String operationId) =>
      _edits.any((edit) => edit.operationId == operationId);

  /// Adds a change on top.
  void add(
    String operationId,
    DataValue<T> Function(DataValue<T> value) change,
  ) => _edits.add(_Edit(operationId, change));

  /// Removes the changes of a write.
  void remove(String operationId) =>
      _edits.removeWhere((edit) => edit.operationId == operationId);

  /// Marks the changes of a write as answered. They stay until [fold] or
  /// [accept] takes them.
  void settle(String operationId, {required bool confirmed, required int at}) {
    for (final edit in _edits) {
      if (edit.operationId != operationId) continue;
      edit
        ..isConfirmed = confirmed
        ..settledAt = at;
    }
  }

  /// Removes the changes that a load already contains, because it started after
  /// they were answered.
  void accept(int startedAt) => _edits.removeWhere((edit) {
    final settledAt = edit.settledAt;
    return settledAt != null && settledAt <= startedAt;
  });

  /// Removes every change that was answered.
  void removeSettled() => _edits.removeWhere((edit) => edit.settledAt != null);

  /// Makes confirmed changes part of [base], as long as nothing unconfirmed
  /// lies below them.
  DataValue<T> fold(DataValue<T> base) {
    var result = base;
    while (_edits.isNotEmpty && _edits.first.isConfirmed) {
      result = _edits.removeAt(0).apply(result);
    }
    return result;
  }

  /// Returns [base] with the changes that the server confirmed.
  DataValue<T> applyConfirmed(DataValue<T> base) => _edits
      .where((edit) => edit.isConfirmed)
      .fold(base, (value, edit) => edit.apply(value));

  /// Returns [base] with all changes.
  DataValue<T> apply(DataValue<T> base) =>
      _edits.fold(base, (value, edit) => edit.apply(value));
}

final class _Edit<T> {
  _Edit(this.operationId, this.change);

  final String operationId;
  final DataValue<T> Function(DataValue<T> value) change;
  bool isConfirmed = false;
  int? settledAt;

  /// A change that no longer fits new data is skipped.
  DataValue<T> apply(DataValue<T> value) {
    try {
      return change(value);
    } on Object {
      return value;
    }
  }
}
