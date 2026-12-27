/// Tests whether a server follows the headwater sync protocol.
///
/// Most people use the command `headwater_conformance`. To run the checks inside
/// your own tests, call [runChecks] or go through [allChecks].
library;

export 'src/checks.dart' show allChecks;
export 'src/runner.dart'
    show Check, CheckFailed, CheckResult, CheckStatus, runChecks;
export 'src/server.dart'
    show Answer, EventReader, Json, Page, StreamEvent, TestServer;
