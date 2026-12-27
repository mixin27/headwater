/// Saves writes on the device, shows them at once, and sends each one safely
/// when there is a connection.
///
/// - [SyncEngine] keeps the records and the outbox of a client.
/// - [SyncCollection] describes a kind of record.
/// - [SyncOperation] describes a named action, and [RecordEdits] changes to
///   fields.
/// - [SyncBackend] connects your server.
library;

export 'package:headwater/headwater.dart'
    show
        AccessFailure,
        AccessProblem,
        CapacityFailure,
        ConfigurationFailure,
        DataFailure,
        DataScope,
        DurableSyncStore,
        OutboxStatus,
        QueryContext,
        RecordRef,
        RejectedFailure,
        StorageFailure,
        TransportFailure,
        TransportProblem;

export 'src/engine.dart';
