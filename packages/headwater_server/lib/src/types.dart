/// The user that a request belongs to, and the data they work with.
///
/// Extend it to add what your operations need, such as a role.
class SyncSession {
  /// Creates a session. Take all values from checked credentials.
  const SyncSession({
    required this.partition,
    required this.principal,
    this.access,
  });

  /// Whose data this is, for example a shop. Sessions with the same partition
  /// share their records.
  final String partition;

  /// The user. Writes are recognized for each user separately.
  final String principal;

  /// Changes when this user may see other records or fields than before, for
  /// example the name of their role. Their devices then read everything again.
  final String? access;
}

/// Thrown to refuse a write. The device shows [code].
final class Refusal implements Exception {
  /// Creates a refusal. [code] is a fixed word such as `sold_out`, never text
  /// about a person. Anything else is sent as `rejected`.
  Refusal(String code) : code = _form.hasMatch(code) ? code : 'rejected';

  static final _form = RegExp(r'^[a-z][a-z0-9_]{0,63}$');

  /// Why the write was refused.
  final String code;

  @override
  String toString() => 'Refusal: $code';
}
