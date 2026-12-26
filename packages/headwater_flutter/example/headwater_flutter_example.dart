import 'package:flutter/widgets.dart';
import 'package:headwater_flutter/headwater_flutter.dart';

void main() =>
    runApp(DataClientScope(create: DataClient.new, child: const TimeView()));

/// Loads the time from a simulated server every five seconds.
final time = DataQuery<DateTime>(
  key: QueryKey(['time']),
  fetcher: (context) =>
      Future.delayed(const Duration(milliseconds: 500), DateTime.now),
);

/// Shows the time.
class TimeView extends StatelessWidget {
  /// Creates the view.
  const TimeView({super.key});

  @override
  Widget build(BuildContext context) => QueryBuilder(
    query: time,
    pollInterval: const Duration(seconds: 5),
    builder: (context, snapshot) => Center(
      child: Text(
        snapshot.isLoading ? 'Loading' : '${snapshot.valueOrNull}',
        textDirection: TextDirection.ltr,
      ),
    ),
  );
}
