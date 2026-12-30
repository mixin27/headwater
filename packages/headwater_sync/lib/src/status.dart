part of 'engine.dart';

/// How a [SyncEngine] sends and reads.
final class SyncPolicy {
  /// Creates a policy.
  const SyncPolicy({
    this.maxRequests = 2,
    this.sendTimeout = const Duration(seconds: 30),
    this.pullTimeout = const Duration(seconds: 30),
    this.pullInterval = const Duration(minutes: 5),
    this.baseDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(minutes: 2),
    this.maxAttempts = 5,
    this.maxResolutions = 5,
    this.maxWaiting = 10000,
    this.keepFinished = const Duration(days: 7),
    this.maxEffectDelay = const Duration(minutes: 10),
  });

  /// How many requests with writes run at once.
  final int maxRequests;

  /// The most time a request with writes can take.
  final Duration sendTimeout;

  /// The most time one page can take.
  final Duration pullTimeout;

  /// How often changes are read while nothing else happens. `null` reads them
  /// only after writes, on [DataClient.revalidate] and on [SyncEngine.syncNow].
  final Duration? pullInterval;

  /// The longest wait before a second try. It doubles for each later try.
  final Duration baseDelay;

  /// The longest wait between tries.
  final Duration maxDelay;

  /// How often a write is sent if the server fails in a way that normally
  /// repeats. Then it ends as [OutboxStatus.uncertain]. Problems with the
  /// connection do not count.
  final int maxAttempts;

  /// How often a conflict of one write is settled without asking.
  final int maxResolutions;

  /// How many writes can be open. More are refused with a [CapacityFailure].
  final int maxWaiting;

  /// How long finished writes stay in the outbox, to look at them.
  final Duration keepFinished;

  /// How long the effect of an accepted write is waited for. See
  /// [SendAccepted.isEffectPending].
  final Duration maxEffectDelay;

  void _validate() {
    if (maxRequests < 1 ||
        maxAttempts < 1 ||
        maxWaiting < 1 ||
        maxResolutions < 0) {
      throw const ConfigurationFailure('Limits of a SyncPolicy are too low.');
    }
    if (sendTimeout <= Duration.zero ||
        pullTimeout <= Duration.zero ||
        baseDelay <= Duration.zero ||
        maxDelay < baseDelay ||
        (pullInterval ?? baseDelay) <= Duration.zero ||
        keepFinished.isNegative ||
        maxEffectDelay.isNegative) {
      throw const ConfigurationFailure('Times of a SyncPolicy are too short.');
    }
  }
}

/// How far a complete download of a [SyncFeed] is.
final class DownloadProgress {
  const DownloadProgress._(this.records, this.total);

  /// How many records arrived.
  final int records;

  /// How many there are, or `null` if the server did not say so. See
  /// [PullPage.total].
  final int? total;
}

/// What a [SyncEngine] has to do and what holds it up.
final class SyncStatus {
  const SyncStatus._({
    required this.counts,
    required this.isSyncing,
    required this.failure,
    required this.needsSignIn,
    required this.pulledAt,
    required this.oldestAt,
    required this.downloads,
  });

  /// How many entries there are, by status.
  final Map<OutboxStatus, int> counts;

  /// Whether requests are running.
  final bool isSyncing;

  /// Why the last request failed, or `null` if it did not.
  final DataFailure? failure;

  /// Whether writes wait until the user signs in again. Call
  /// [DataClient.revalidate] after that.
  final bool needsSignIn;

  /// When all feeds had been read last, in UTC.
  final DateTime? pulledAt;

  /// When the oldest entry that still waits was made, in UTC.
  final DateTime? oldestAt;

  /// The feeds that are being read from the start, by name: for the first time,
  /// or again because a cursor was too old.
  final Map<String, DownloadProgress> downloads;

  int _count(OutboxStatus status) => counts[status] ?? 0;

  /// How many writes are still to be sent, or being sent.
  int get unsent => _count(OutboxStatus.waiting) + _count(OutboxStatus.sending);

  /// How many writes somebody has to look at: conflicts, refused writes and
  /// writes with an unknown outcome.
  int get needsAttention =>
      _count(OutboxStatus.conflict) +
      _count(OutboxStatus.uncertain) +
      _count(OutboxStatus.rejected);

  /// Whether everything reached the server and nothing needs attention.
  bool get isDone => unsent == 0 && needsAttention == 0;
}
