part of 'client.dart';

/// Describes the parts of [client] for tools.
Future<List<Inspection>> _inspect(DataClient client) async {
  const limit = 500;
  final queries = <Map<String, Object>>[];
  var total = 0;
  final sessions = [client._session, ...client._parked.values];
  for (final session in sessions) {
    final isParked = !identical(session, client._session);
    for (final entry in session.entries.values) {
      total++;
      if (queries.length < limit) {
        queries.add(entry.describe(isParked: isParked));
      }
    }
  }
  final requests = <Map<String, Object>>[
    for (final session in sessions) ...[
      for (final entry in session.entries.values)
        if (entry.job case final job?)
          {'kind': 'read', ...job.execution.describe(entry.query.label)},
      for (final item in session.work) ...item.describe(),
    ],
  ];
  final parts = [
    Inspection(
      'queries',
      facts: {
        'inMemory': total,
        'unused': client._inactive.length,
        'maxUnused': client.config.maxInactiveQueries,
      },
      items: queries,
    ),
    Inspection(
      'requests',
      facts: {
        'readsRunning': client._reads.running.length,
        'readsWaiting': client._reads.waiting.length,
        'writesRunning': client._writes.running.length,
        'writesWaiting': client._writes.waiting.length,
      },
      items: requests,
    ),
    Inspection('limits', items: client._reads.describe()),
  ];
  // Copies, because these can take a moment and the client goes on.
  final others = <Object?>[
    client.config.entities,
    for (final link in client._links) link._extension,
  ];
  for (final other in others) {
    if (other is! Inspectable) continue;
    try {
      parts.add(await other.inspect());
    } on Object {
      // A part that cannot be read must not hide the others.
    }
  }
  return parts;
}
