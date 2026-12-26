import 'package:headwater_core/headwater_core.dart';
import 'package:headwater_core/testing.dart';
import 'package:test/test.dart';

void main() {
  test('scopes compare every field', () {
    const base = DataScope(environment: 'e', tenant: 't', principal: 'p');
    expect(
      base,
      const DataScope(environment: 'e', tenant: 't', principal: 'p'),
    );
    expect({
      base,
      const DataScope(environment: 'x', tenant: 't', principal: 'p'),
      const DataScope(environment: 'e', tenant: 'x', principal: 'p'),
      const DataScope(environment: 'e', tenant: 't', principal: 'x'),
      const DataScope(
        environment: 'e',
        tenant: 't',
        principal: 'p',
        partition: 'x',
      ),
    }, hasLength(5));
  });

  test('a present null differs from a missing value', () {
    expect(const Present<int?>(null), isNot(const Absent<int?>()));
    const snapshot = DataSnapshot<int?>(
      value: Present(null),
      freshness: Freshness.fresh,
      activity: FetchActivity.idle,
    );
    expect(snapshot.hasValue, isTrue);
    expect(const DataSnapshot<int?>.empty().hasValue, isFalse);
  });

  test('text forms never include private values', () {
    const secret = 'SENTINEL-42';
    final texts = [
      '${QueryKey([secret])}',
      '${const DataScope(principal: secret)}',
      '${const Present(secret)}',
      '${FetchFailure(Exception(secret), StackTrace.empty)}',
      '${DataSnapshot<String>(value: const Present(secret), freshness: Freshness.fresh, activity: FetchActivity.idle, failure: FetchFailure(Exception(secret), StackTrace.empty))}',
    ];
    for (final text in texts) {
      expect(text, isNot(contains(secret)));
    }
  });

  test('cancellation is requested once and seen by late listeners', () async {
    final controller = CancelController();
    expect(controller.signal.isCancelled, isFalse);
    controller.signal.throwIfCancelled();
    controller
      ..cancel()
      ..cancel();
    await controller.signal.whenCancelled;
    expect(
      controller.signal.throwIfCancelled,
      throwsA(isA<CancelledFailure>()),
    );
  });

  test('the fake clock runs due timers in order at their own time', () {
    final clock = FakeClock();
    final log = <String>[];
    clock.schedule(const Duration(seconds: 3), () => log.add('late'));
    clock.schedule(const Duration(seconds: 1), () {
      log.add('early ${clock.elapsed().inSeconds}');
      clock.schedule(const Duration(seconds: 1), () => log.add('chained'));
    });
    clock.schedule(const Duration(seconds: 1), () => log.add('no')).cancel();
    clock.advance(const Duration(seconds: 2));
    expect(log, ['early 1', 'chained']);
    expect(clock.activeTimers, 1);
    clock.shiftWallClock(const Duration(hours: 5));
    expect(log, hasLength(2));
    expect(clock.nowUtc(), DateTime.utc(2026, 1, 1, 5, 0, 2));
  });

  test('the fake clock reports timers that never let time pass', () {
    final clock = FakeClock();
    void again() => clock.schedule(Duration.zero, again);
    again();
    expect(() => clock.advance(Duration.zero), throwsStateError);
  });
}
