import 'dart:convert';

import 'package:headwater_sync/headwater_sync.dart';

/// A JSON object.
typedef Json = Map<String, Object?>;

/// An answer that repeating the request can change, although it is not known
/// what happened to the first one.
const unclear = TransportFailure(TransportProblem.interrupted);

/// Describes a write for the server.
Json writeToJson(OutboxEntry entry) => {
  'id': entry.id,
  'operations': [
    for (final OutboxOperation(:name, :version, :input) in entry.operations)
      {'name': name, 'version': version, 'input': input},
  ],
  'bases': [
    for (final MapEntry(key: ref, value: revision)
        in entry.checkedRevisions.entries)
      {
        'collection': ref.collection,
        'id': ref.id,
        'revision': revision?.toString(),
      },
  ],
};

/// Reads the answer to several writes. Those without a readable result are left
/// as unclear, so that they are sent again.
Map<String, SendResult> resultsFromJson(Object? json, Iterable<String> ids) {
  final results = <String, SendResult>{
    for (final id in ids) id: const SendFailed(unclear),
  };
  final list = (json! as Json)['results']! as List<Object?>;
  for (final item in list) {
    if (item case {'id': final String id} when results.containsKey(id)) {
      try {
        results[id] = _resultFromJson(id, item as Json);
      } on FormatException {
        // Its effect is not known. The answer to a repeat can be readable.
      } on TypeError {
        // As above.
      }
    }
  }
  return results;
}

SendResult _resultFromJson(String id, Json json) => switch (json['status']) {
  'applied' => SendAccepted(
    records: _recordsFromJson(json['records'], write: id),
    ids: {
      for (final item in json['ids'] as List<Object?>? ?? const [])
        if (item case {
          'collection': final String collection,
          'id': final String id,
          'assigned': final String assigned,
        })
          RecordRef(collection, id): assigned,
    },
  ),
  'rejected' => SendRefused(json['code']! as String),
  'conflict' => SendConflict(_recordsFromJson(json['records'])),
  'retry' => SendFailed(
    TransportFailure(
      TransportProblem.rateLimited,
      retryAfter: switch (json['afterMs']) {
        final num wait when wait > 0 => Duration(milliseconds: wait.ceil()),
        _ => null,
      },
    ),
  ),
  _ => const SendFailed(unclear),
};

/// Reads a page of changes.
PullPage pageFromJson(Object? json) {
  final page = json! as Json;
  return PullPage(
    _recordsFromJson(page['records']),
    cursor: page['cursor']! as String,
    hasMore: page['hasMore']! as bool,
  );
}

List<RemoteRecord> _recordsFromJson(Object? json, {String? write}) => [
  for (final item in json! as List<Object?>)
    _recordFromJson(item! as Json, write),
];

RemoteRecord _recordFromJson(Json json, String? write) {
  final ref = RecordRef(json['collection']! as String, json['id']! as String);
  final writes = {
    ?write,
    ...(json['writes'] as List<Object?>? ?? const []).cast<String>(),
  };
  final text = json['revision'] as String?;
  if (json['removed'] == true) {
    return RemoteRecord.removed(
      ref,
      revision: text == null ? null : _revision(text),
      writes: writes,
    );
  }
  return RemoteRecord(
    ref,
    json['value']! as Json,
    revision: _revision(text!),
    writes: writes,
  );
}

int _revision(String text) {
  final revision = int.parse(text);
  // Above this, numbers are not exact on the web.
  if (revision < 1 || revision > 9007199254740991) {
    throw const FormatException('The revision is out of range.');
  }
  return revision;
}

/// Returns the code of a refused request, or `null` if [body] did not come from
/// a server that follows the protocol.
String? errorCodeOf(String body) {
  try {
    if (jsonDecode(body) case {'error': {'code': final String code}}) {
      return code;
    }
  } on FormatException {
    // A proxy or a login page answered.
  }
  return null;
}
