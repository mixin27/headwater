import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_testing/headwater_testing.dart';
import 'package:headwater_testing/store_contract.dart';
import 'package:test/test.dart';

void main() {
  QueryContext context(CancelSignal signal) =>
      QueryContext(scope: const DataScope(), cancelSignal: signal);

  test('calls stay open until the test finishes them', () async {
    final source = FakeSource<int>();
    final cancel = CancelController();
    final first = source.fetch(context(cancel.signal));
    final second = source.fetchWithInfo(context(cancel.signal));
    expect(source.openCalls, 2);
    await source.succeed(0, 1);
    expect(await first, 1);
    expect(source.openCalls, 1);
    cancel.cancel();
    expect(source.calls[1].isCancelled, isTrue);
    final failed = expectLater(second, throwsStateError);
    await source.fail(1, StateError('x'));
    await failed;
  });

  testCacheStore(MemoryCacheStore.new);

  test('the observer keeps and counts events', () {
    final observer = RecordingObserver()
      ..onEvent(
        const DataEvent(kind: DataEventKind.cacheHit, timestamp: Duration.zero),
      );
    expect(observer.kinds, [DataEventKind.cacheHit]);
    expect(observer.count(DataEventKind.evicted), 0);
  });
}
