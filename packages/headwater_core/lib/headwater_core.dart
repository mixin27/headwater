/// Shared building blocks for the headwater packages.
///
/// Apps normally import `package:headwater/headwater.dart`, which re-exports
/// this library. Depend on this package directly to write an adapter.
library;

export 'src/cancellation.dart' show CancelController, CancelSignal;
export 'src/clock.dart' show Clock, SystemClock;
export 'src/codec.dart';
export 'src/entities.dart';
export 'src/failure.dart';
export 'src/inspection.dart';
export 'src/live.dart';
export 'src/observer.dart'
    show DataCause, DataEvent, DataEventKind, DataObserver;
export 'src/query_key.dart' show QueryKey;
export 'src/request.dart'
    show
        Fetched,
        FetchResult,
        Fetcher,
        MutationContext,
        NotModified,
        QueryContext,
        ResponseInfo,
        ResultFetcher,
        Validators;
export 'src/scope.dart' show DataScope;
export 'src/snapshot.dart'
    show Absent, DataSnapshot, DataValue, FetchActivity, Freshness, Present;
export 'src/storage.dart';
export 'src/sync_store.dart';
