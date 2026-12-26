/// Saves headwater data with Drift.
///
/// - [DriftCacheStore] keeps copies of loaded values.
/// - [DriftRecords] connects a query to your app's own tables.
library;

export 'src/cache_store.dart' show DriftCacheStore, HeadwaterDatabase;
export 'src/records.dart' show DriftRecords;
