# headwater_devtools

See what [headwater](https://pub.dev/packages/headwater) does in your app: why
data was loaded, what is in memory, and what waits to be sent.

```yaml
dependencies:
  headwater_devtools: ^0.1.0-dev.1
```

```dart
import 'package:headwater/headwater.dart';
import 'package:headwater_devtools/headwater_devtools.dart';

final client = DataClient();

void setUpClient() {
  connectDevTools(client);
}
```

Run your app, open DevTools and choose **headwater_devtools**. DevTools asks once
whether you want to enable it. In release builds `connectDevTools` does nothing,
and the code that answers DevTools is not in your app.

## What it shows

| Tab | Answers |
|---|---|
| Requests | Why was this loaded? Did it wait, share a request, or try again? Which request needed it? |
| Queries | How old is a value? Does it come from memory, disk or the network? Who uses it? |
| Records | How many shared records are in memory? |
| Live | Are messages missing? How many wait, and for how long? |
| Sync | How many writes wait? Which ones need a decision? |
| Events | What happened, in order? |

Records, Live and Sync appear if your app uses `headwater_entities`,
`headwater_realtime` or `headwater_sync`. Give your queries a `label` to tell
them apart.

You can start, stop and clear the recording, and copy a report. Nothing else can
be changed from DevTools.

## Without DevTools

Print a report in a command line tool, or save one with a bug report:

```dart
Future<void> printReport(DataClient client) async {
  final recorder = DataRecorder(client)..start();
  await client.fetch(
    DataQuery<int>(
      key: QueryKey(['answer']),
      label: 'answer',
      fetcher: (_) => 42,
    ),
  );
  final report = await recorder.report();
  print(report.toText()); // or toJsonText()
  recorder.stop();
}
```

A `DataRecorder` also works in release builds, if you start it. It keeps the last
2,000 events, or as many as you say, and counts those it drops. With
`sampling: 0.01` it records one request in a hundred, but that one completely.
Nothing leaves the device unless your code sends it.

## Private data

Reports, events and DevTools never contain keys, scopes, values, headers, IDs or
error text. Queries and requests have numbers that mean nothing elsewhere.

They do contain what you name in code: labels, types, and names of record types,
operations and feeds. Do not build a label from user data.

## Good to know

- "Saved" is an estimate. It is the share of reads that did not start a request.
- Times are measured in the app. They do not include drawing.
- Numbers cover only the events that are still in the recording.

## Compatibility

Platforms, versions, maturity and upgrades are described in
[Compatibility](https://github.com/mixin27/headwater/blob/main/COMPATIBILITY.md).
