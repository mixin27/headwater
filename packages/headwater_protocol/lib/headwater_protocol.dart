/// Connects `headwater_sync` to a server that follows the headwater sync
/// protocol.
///
/// - [HeadwaterServer] has the backend for a `SyncEngine`.
/// - [HeadwaterServer.follow] reads changes as soon as they happen.
library;

export 'src/hints.dart' show ServerHints;
export 'src/server.dart' show HeadwaterServer, ServerCapabilities;
