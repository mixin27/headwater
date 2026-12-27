/// Records what a [DataClient] does, for DevTools, logs and command line tools.
///
/// ```dart
/// final client = DataClient();
/// connectDevTools(client); // does nothing in release builds
/// ```
library;

import 'package:headwater/headwater.dart';

export 'model.dart';
export 'src/connection.dart' show DevToolsConnection, connectDevTools;
export 'src/recorder.dart' show DataRecorder;
