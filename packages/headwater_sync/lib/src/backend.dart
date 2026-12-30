part of 'engine.dart';

/// Connects a [SyncEngine] to your server.
///
/// The functions can throw the same failures as any fetcher or write, such as
/// [TransportFailure] and [RejectedFailure]. Everything else counts as a write
/// that may have had an effect.
final class SyncBackend {
  /// Creates a backend that sends writes one by one.
  const SyncBackend({
    required Future<SendResult> Function(
      OutboxEntry entry,
      MutationContext context,
    )
    this.send,
    this.pull,
    this.lookUp,
    this.remembersFor,
    this.acceptsGroups = false,
  }) : sendAll = null,
       maxBatch = 1;

  /// Creates a backend that sends up to [maxBatch] writes in one request.
  ///
  /// [sendAll] returns a result for each entry ID. An entry without one may have
  /// had an effect. The server must handle the entries in order and separately,
  /// so that one refusal does not stop the others.
  const SyncBackend.batched({
    required Future<Map<String, SendResult>> Function(
      List<OutboxEntry> entries,
      MutationContext context,
    )
    this.sendAll,
    this.maxBatch = 50,
    this.pull,
    this.lookUp,
    this.remembersFor,
    this.acceptsGroups = false,
  }) : send = null;

  /// Sends one write.
  final Future<SendResult> Function(OutboxEntry entry, MutationContext context)?
  send;

  /// Sends several writes.
  final Future<Map<String, SendResult>> Function(
    List<OutboxEntry> entries,
    MutationContext context,
  )?
  sendAll;

  /// How many writes [sendAll] takes.
  final int maxBatch;

  /// Reads changes of a [SyncFeed] after `cursor`, or from the start if it is
  /// `null`.
  final Future<PullPage> Function(
    String feed,
    String? cursor,
    QueryContext context,
  )?
  pull;

  /// Asks what became of a write whose answer was lost. Return its result, or
  /// `null` if it certainly never arrived. Useful if a server knows a sale by its
  /// ID, but would add it twice.
  final Future<SendResult?> Function(OutboxEntry entry, QueryContext context)?
  lookUp;

  /// How long the server recognizes an entry ID and answers a repeated write
  /// without doing it twice.
  ///
  /// `null` means that it does not. A write whose answer is lost is then not sent
  /// again, and ends as [OutboxStatus.uncertain] unless [lookUp] can tell.
  /// Never set this if your server does not save the ID together with the change.
  final Duration? remembersFor;

  /// Whether the server does all operations of an entry or none. Without it,
  /// [SyncEngine.addGroup] refuses groups.
  final bool acceptsGroups;
}

/// What the server said about a write.
sealed class SendResult {
  const SendResult();
}

/// The server accepted the write.
final class SendAccepted extends SendResult {
  /// Creates a result.
  ///
  /// [records] are the changed records as the server has them now. Return them
  /// if you can, so that later edits of the same records are not taken for
  /// conflicts. Otherwise the next pull brings them.
  ///
  /// [ids] are the IDs the server gave to new records, by the reference that the
  /// app used. Operations need [SyncOperation.withIds] for that.
  ///
  /// Set [isEffectPending] if the server has the write, but changes its records
  /// only later. See there.
  const SendAccepted({
    this.records = const [],
    this.ids = const {},
    this.isEffectPending = false,
  });

  /// The changed records.
  final List<RemoteRecord> records;

  /// The IDs the server gave to new records.
  final Map<RecordRef, String> ids;

  /// Whether the changed records come later than this answer.
  ///
  /// The preview of the write then stays on each of its records until one
  /// arrives that names the write in [RemoteRecord.writes] or
  /// [RemoteRecord.effectsOf]. So use this only if your changes name them. After
  /// [SyncPolicy.maxEffectDelay], the next complete read ends it in any case.
  ///
  /// Without this, the next complete read counts as having the effect.
  final bool isEffectPending;
}

/// The server refused the write, and it had no effect.
final class SendRefused extends SendResult {
  /// Creates a result. [code] says why, without private data.
  const SendRefused([this.code = 'rejected']);

  /// Why.
  final String code;
}

/// The server refused the whole request, and not because of this write, for
/// example because the app is too old. The write had no effect.
///
/// It stays and is sent again. If all writes of the request have this result,
/// all sending waits, longer each time, and [SyncStatus.failure] is a
/// [RejectedFailure] with the [code].
final class SendPostponed extends SendResult {
  /// Creates a result. [code] says why, without private data.
  const SendPostponed(this.code, {this.retryAfter});

  /// Why.
  final String code;

  /// How long to wait at least.
  final Duration? retryAfter;
}

/// The server did a part of the write, or nobody can tell what it did, and
/// sending it again would not help.
///
/// The write becomes [OutboxStatus.uncertain] at once and stays on screen until
/// somebody calls [SyncEngine.settle].
final class SendUncertain extends SendResult {
  /// Creates a result. [code] says why, without private data.
  const SendUncertain([this.code = 'uncertain']);

  /// Why.
  final String code;
}

/// A record is not as the write expected, and the write had no effect.
final class SendConflict extends SendResult {
  /// Creates a result with the [records] as the server has them now.
  const SendConflict(this.records);

  /// The records that differ.
  final List<RemoteRecord> records;
}

/// This write failed, but others of the same request may not have.
///
/// If all writes of a request report that there is no connection, or that the
/// server requires signing in, that counts as a failure of the request. None of
/// them then waits by itself, and `ClientConfig.onUnauthenticated` is called.
final class SendFailed extends SendResult {
  /// Creates a result.
  const SendFailed(this.failure);

  /// What went wrong.
  final SourceFailure failure;
}

/// Changes that a server lists in order, such as those of one shop.
final class SyncFeed {
  /// Creates a feed that brings the records of [collections].
  const SyncFeed(this.name, {required this.collections, this.version = 1});

  /// Identifies the feed for [SyncBackend.pull].
  final String name;

  /// The names of its collections. A collection belongs to one feed only.
  final Set<String> collections;

  /// Raise it if the feed contains something else than before, for example
  /// because the app understands more collections. Everything is then read again.
  final int version;
}

/// A part of the changes of a [SyncFeed].
final class PullPage {
  /// Creates a page.
  ///
  /// [cursor] says where to go on, and must change with each page. [hasMore] says
  /// whether there is more to read now. [total] is for [SyncStatus.downloads].
  const PullPage(
    this.records, {
    required String this.cursor,
    this.hasMore = false,
    this.total,
  }) : isExpired = false;

  /// Says that the server no longer knows the cursor. Everything is read again,
  /// while the old records stay on screen.
  const PullPage.expired()
    : records = const [],
      cursor = null,
      hasMore = false,
      total = null,
      isExpired = true;

  /// The changed records, oldest change first.
  final List<RemoteRecord> records;

  /// Where to go on.
  final String? cursor;

  /// Whether there is more.
  final bool hasMore;

  /// How many records all pages of a complete download have together, if the
  /// server says so. It is enough if one page has it.
  final int? total;

  /// Whether the cursor is too old.
  final bool isExpired;
}
