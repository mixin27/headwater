import 'dart:async';

import 'package:headwater_core/headwater_core.dart';

import 'settle.dart';

/// One call to a [FakeSource].
final class FakeCall<T> {
  FakeCall._(this.context);

  /// What the client passed to the fetcher.
  final QueryContext context;

  final Completer<FetchResult<T>> _completer = Completer<FetchResult<T>>();

  /// Whether the client asked for this call to stop.
  bool get isCancelled => context.cancelSignal.isCancelled;

  /// Whether the call was finished.
  bool get isFinished => _completer.isCompleted;
}

/// A data source whose calls stay open until the test finishes them.
///
/// ```dart
/// final source = FakeSource<String>();
/// final query = DataQuery(key: QueryKey(['a']), fetcher: source.fetch);
/// final read = client.fetch(query);
/// await settle();
/// await source.succeed(0, 'value');
/// expect(await read, 'value');
/// ```
final class FakeSource<T> {
  /// Every call so far, in order.
  final List<FakeCall<T>> calls = [];

  /// How many calls are not finished.
  int get openCalls => calls.where((call) => !call.isFinished).length;

  /// A fetcher that returns a plain value.
  Future<T> fetch(QueryContext context) async {
    final result = await fetchWithInfo(context);
    return (result as Fetched<T>).value;
  }

  /// A fetcher that also returns caching information.
  Future<FetchResult<T>> fetchWithInfo(QueryContext context) {
    final call = FakeCall<T>._(context);
    calls.add(call);
    return call._completer.future;
  }

  /// Finishes call number [index] with [value].
  Future<void> succeed(int index, T value, {ResponseInfo? info}) =>
      finish(index, Fetched(value, info: info ?? const ResponseInfo()));

  /// Finishes call number [index] with [result].
  Future<void> finish(int index, FetchResult<T> result) {
    calls[index]._completer.complete(result);
    return settle();
  }

  /// Finishes call number [index] with [error].
  Future<void> fail(int index, [Object error = 'failed']) {
    calls[index]._completer.completeError(error, StackTrace.current);
    return settle();
  }
}
