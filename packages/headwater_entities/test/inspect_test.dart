import 'package:headwater/headwater.dart';
import 'package:headwater_entities/headwater_entities.dart';
import 'package:test/test.dart';

void main() {
  test('says how many records there are and how many are edited', () async {
    final notes = EntityType<String>('notes', id: (note) => note[0]);
    final store = EntityStore();
    final client = DataClient(config: ClientConfig(entities: store));
    final list = DataQuery<List<String>>(
      key: QueryKey(['notes']),
      entities: notes.list,
      fetcher: (_) => ['a1', 'b1', 'c1'],
    );
    await client.fetch(list);
    final write = client.mutate(
      DataMutation<String, void>(
        send: (_, context) => context.cancelSignal.whenCancelled,
        edits: (note) => [notes.put(note)],
      ),
      'b2',
    );
    final part = store.inspect();
    expect(part.name, 'records');
    expect(part.facts, {'inMemory': 3});
    expect(part.items, [
      {'label': 'notes', 'records': 3, 'edited': 1},
    ]);
    expect(await client.inspect(), hasLength(4));
    await client.close();
    await write.outcome;
    expect(store.inspect().items, isEmpty);
  });
}
