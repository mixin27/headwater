/// Lets queued asynchronous work finish.
///
/// It does not wait for timers, so use it with a `FakeClock`. It also works
/// where real timers are slow, such as in Node.js.
Future<void> settle() async {
  for (var i = 0; i < 50; i++) {
    await null;
  }
}
