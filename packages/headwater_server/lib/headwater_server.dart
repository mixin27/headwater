/// Answers devices that write offline with `headwater_sync`.
///
/// Create a [SyncServer] and give its `handler` to shelf. The library
/// `postgres.dart` saves in PostgreSQL, and `testing.dart` in memory.
library;

export 'src/changes.dart' show DeviceWrite, RecordChanges;
export 'src/json.dart' show Json;
export 'src/operation.dart' show ServerFeed, ServerOperation;
export 'src/record_edits.dart' show RecordEdit, RecordEditKind, recordEdits;
export 'src/server.dart' show SyncServer;
export 'src/store.dart'
    show
        AssignedId,
        ChangePage,
        ChangedRecord,
        PartitionState,
        Receipt,
        ReceiptStatus,
        RecordChange,
        SavedReceipt,
        StoreReader,
        StoreWriter,
        StoredRecord,
        SyncStore,
        UnknownOutcome,
        WriteSource;
export 'src/types.dart' show Refusal, SyncSession;
