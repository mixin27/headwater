import 'package:drift/drift.dart';
import 'package:headwater_core/headwater_core.dart';

import 'outer_zone.dart';

/// Connects a query to tables in your app's Drift database.
///
/// Pass it as the `owner` of a query. Loaded values are saved to your tables,
/// and the query shows what the tables contain, including changes your app
/// makes itself.
///
/// ```dart
/// final products = DataQuery<List<Product>>(
///   key: QueryKey(['products']),
///   fetcher: (context) => api.products(),
///   owner: DriftRecords(
///     database,
///     updates: TableUpdateQuery.onTable(database.products),
///     read: (scope) => database.productsOf(scope.tenant),
///     save: (scope, products) => database.replaceProducts(scope.tenant, products),
///   ),
/// );
/// ```
///
/// Keep each user's rows apart by the fields of the scope. The client never
/// deletes your rows.
final class DriftRecords<T> implements RecordOwner<T> {
  /// Creates an owner.
  DriftRecords(
    this.database, {
    required this.updates,
    required Future<T?> Function(DataScope scope) read,
    required Future<void> Function(DataScope scope, T value) save,
  }) : _read = read,
       _save = save;

  /// The database that holds the tables.
  final GeneratedDatabase database;

  /// Which tables [read] uses.
  ///
  /// Drift reports changes made through [database]. After a change through
  /// another connection, call `database.notifyUpdates`.
  final TableUpdateQuery updates;

  final Future<T?> Function(DataScope scope) _read;
  final Future<void> Function(DataScope scope, T value) _save;
  final OuterZone _outer = OuterZone();

  /// Reads the value. If `read` returns `null`, there is no value.
  ///
  /// For a list, return `null` instead of an empty one if you want to show a
  /// loading state before the first load. An empty list that was loaded is
  /// still shown as empty.
  @override
  Future<DataValue<T>> read(DataScope scope) => _outer.run(() async {
    final value = await _read(scope);
    return value == null ? Absent<T>() : Present(value);
  });

  /// Runs `save` in a transaction, so all of the value is saved or nothing.
  @override
  Future<void> save(DataScope scope, T value) =>
      _outer.run(() => database.transaction(() => _save(scope, value)));

  @override
  Stream<void> changes(DataScope scope) =>
      _outer.listen(() => database.tableUpdates(updates));
}
