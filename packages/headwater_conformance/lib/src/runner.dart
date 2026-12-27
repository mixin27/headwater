import 'dart:async';

import 'checks.dart';
import 'server.dart';

/// The server did not do what the protocol says.
final class CheckFailed implements Exception {
  /// Creates the failure. [message] says what was expected.
  CheckFailed(this.message);

  /// What was expected, and what happened.
  final String message;

  @override
  String toString() => message;
}

/// One thing that is tested.
final class Check {
  /// Creates a check.
  const Check(
    this.name,
    this.about,
    this.run, {
    this.needsCrash = false,
    this.isSlow = false,
  });

  /// Its name, for `--only` and `--skip`.
  final String name;

  /// What it tests, in one sentence.
  final String about;

  /// Whether the server must be killed for it.
  final bool needsCrash;

  /// Whether it takes a minute or so.
  final bool isSlow;

  /// Throws a [CheckFailed] if the server is wrong. The server is empty before.
  final Future<void> Function(TestServer server) run;
}

/// What became of a check.
enum CheckStatus {
  /// The server is right.
  passed,

  /// The server is wrong.
  failed,

  /// It did not run.
  skipped,
}

/// The result of a check.
final class CheckResult {
  /// Creates a result.
  const CheckResult(this.check, this.status, {this.reason, this.time});

  /// What was tested.
  final Check check;

  /// What became of it.
  final CheckStatus status;

  /// Why it failed or did not run.
  final String? reason;

  /// How long it took.
  final Duration? time;
}

/// Runs [checks] one after the other, and returns their results in order. Each
/// one starts with an empty server.
///
/// [server] must be started before. Slow checks run only if [withSlow] is true.
Stream<CheckResult> runChecks(
  TestServer server, {
  Iterable<Check>? checks,
  bool withSlow = false,
}) async* {
  for (final check in checks ?? allChecks) {
    if (check.needsCrash && !server.canCrash) {
      yield CheckResult(
        check,
        CheckStatus.skipped,
        reason: 'the server cannot be killed without a command',
      );
      continue;
    }
    if (check.isSlow && !withSlow) {
      yield CheckResult(check, CheckStatus.skipped, reason: 'use --slow');
      continue;
    }
    final watch = Stopwatch()..start();
    String? problem;
    try {
      await server.perform({'do': 'reset'});
      await check.run(server).timeout(const Duration(minutes: 2));
    } on CheckFailed catch (failure) {
      problem = failure.message;
    } on TimeoutException {
      problem = 'The server did not answer in time.';
    } on Exception catch (error) {
      problem = 'The connection to the server failed: $error';
      // The next check needs a server.
      if (server.canCrash) await server.restart();
    } on Object catch (error) {
      // A field is missing or has another type.
      problem = 'The server sent something that cannot be right: $error';
    }
    yield CheckResult(
      check,
      problem == null ? CheckStatus.passed : CheckStatus.failed,
      reason: problem,
      time: watch.elapsed,
    );
  }
}
