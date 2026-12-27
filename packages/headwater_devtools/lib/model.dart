/// What a recorder gives to tools. It works without a client, so a tool in
/// another process can use it to read a report.
library;

export 'src/recorded_event.dart' show RecordedEvent;
export 'src/report.dart' show DataReport;
export 'src/summary.dart' show DataSummary, DataTrace, Spread;
