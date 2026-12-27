part of 'client.dart';

/// Changes the value of one query while a write is on its way.
///
/// Use it in [DataMutation.edits], for what you expect, and in
/// [DataMutation.results], for what the server answered. It does nothing while
/// the query has no value.
///
/// ```dart
/// QueryEdit(cart, (cart) => cart.copyWith(note: 'No sugar'))
/// ```
final class QueryEdit<T> implements LocalEdit {
  /// Creates a change. [update] returns the new value and must not modify the
  /// old one. It must only depend on its argument, because it can run again.
  const QueryEdit(this.query, this.update);

  /// The query to change.
  final DataQuery<T> query;

  /// Returns the changed value.
  final T Function(T value) update;

  static DataValue<T> Function(DataValue<T>) _lift<T>(T Function(T) update) =>
      (value) => value is Present<T> ? Present(update(value.value)) : value;

  _Entry<T>? _entry(DataClient client, _Session session) {
    final entry = session.entries[query.key];
    return entry == null ? null : client._typed(entry, query);
  }

  void _check(DataClient client, _Session session) {
    final value = _entry(client, session)?.shown;
    if (value is Present<T>) update(value.value);
    if (session.edits[query.key] is! EditStack<T>?) {
      throw const ConfigurationFailure(
        'Two writes change the same query as different types.',
      );
    }
  }

  void _begin(_Session session, String operationId) {
    final edits = (session.edits[query.key] ??= EditStack<T>()) as EditStack<T>;
    edits.add(operationId, _lift(update));
    session.entries[query.key]?.editsChanged();
  }

  void _settle(
    DataClient client,
    _Session session,
    String operationId,
    EditResult result,
  ) {
    final edits = session.edits[query.key];
    if (edits == null) return;
    if (result == EditResult.rejected) {
      edits.remove(operationId);
    } else {
      edits.settle(
        operationId,
        confirmed: result == EditResult.confirmed,
        at: ++client._now,
      );
    }
    final entry = session.entries[query.key];
    if (entry != null) return entry.editsChanged();
    // Whatever loads later already contains the write.
    edits.removeSettled();
    if (edits.isEmpty) session.edits.remove(query.key);
  }

  void _commit(DataClient client, _Session session, String operationId) {
    final entry = _entry(client, session);
    if (entry != null) return entry.commit(operationId, update);
    client._disk?.invalidate(session.scope, KeySelection(query.key));
  }
}
