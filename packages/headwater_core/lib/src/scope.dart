import 'dart:convert';

import 'package:meta/meta.dart';

/// Identifies whose data a client is reading.
///
/// Data loaded under one scope is never visible under another. Two scopes are
/// the same only if all four fields are equal.
///
/// Do not put passwords, tokens or other credentials in a scope.
@immutable
final class DataScope {
  /// Creates a scope. Leave out the parts your app does not have.
  const DataScope({
    this.environment = '',
    this.tenant = '',
    this.principal = '',
    this.partition = '',
  });

  /// The backend environment, such as `production` or `staging`.
  final String environment;

  /// The organization, shop or workspace.
  final String tenant;

  /// The signed-in user or device. Empty means signed out.
  final String principal;

  /// The access level. Change it when a user's permissions change, so data
  /// loaded with the old permissions is no longer visible.
  final String partition;

  /// A stable text form, the same on every platform and in every run.
  ///
  /// It contains the scope's values, so do not log it.
  String get canonical =>
      jsonEncode([environment, tenant, principal, partition]);

  @override
  bool operator ==(Object other) =>
      other is DataScope &&
      other.environment == environment &&
      other.tenant == tenant &&
      other.principal == principal &&
      other.partition == partition;

  @override
  int get hashCode => Object.hash(environment, tenant, principal, partition);

  /// Leaves the values out, because they can identify a person.
  @override
  String toString() => 'DataScope(...)';
}
