import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('inspect shows what a topic received and what is missing', () async {
    final h = Harness();
    final topic = ListTopic(h);
    await topic.start(2);
    topic.send([3, 4, 9]);
    await settle();
    final part = h.hub.inspect();
    expect(part.name, 'live');
    expect(part.facts['topics'], 1);
    expect(
      part.items.single,
      allOf(
        containsPair('label', 'list'),
        containsPair('listeners', 1),
        containsPair('received', 3),
        containsPair('gaps', 1),
        containsPair('waiting', 3),
      ),
    );
  });
}
