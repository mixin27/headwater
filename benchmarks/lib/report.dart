/// Collects numbers and broken limits.
class Report {
  final List<String> lines = [];
  final List<String> failures = [];

  void add(String name, Object value) => lines.add('$name: $value');

  /// Adds the middle and the slow end of [micros].
  void time(String name, List<int> micros) {
    final sorted = [...micros]..sort();
    String at(double part) =>
        '${sorted[((sorted.length - 1) * part).round()]} µs';
    add(
      name,
      'median ${at(0.5)}, 95% within ${at(0.95)}, 99% within ${at(0.99)}',
    );
  }

  void check(String name, bool isOk) {
    lines.add('${isOk ? 'ok    ' : 'FAILED'} $name');
    if (!isOk) failures.add(name);
  }
}
