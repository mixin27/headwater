/// Shows the work of headwater in TraceLens.
///
/// ```dart
/// final lens = TraceLens.local();
/// final client = DataClient(
///   config: ClientConfig(observers: [TraceLensObserver(lens)]),
/// );
/// ```
library;

export 'src/observer.dart' show TraceLensObserver;
