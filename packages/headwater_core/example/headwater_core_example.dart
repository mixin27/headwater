import 'package:headwater_core/headwater_core.dart';

void main() {
  final a = QueryKey([
    'products',
    {'category': 'drinks', 'page': 2},
  ]);
  final b = QueryKey([
    'products',
    {'page': 2, 'category': 'drinks'},
  ]);

  print(a == b); // true
  print(a.startsWith(QueryKey(['products']))); // true
}
