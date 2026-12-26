import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor;
import 'package:drift_flutter/drift_flutter.dart';
import 'package:headwater_flutter/headwater_flutter.dart';
import 'package:material_ui/material_ui.dart';

import 'catalog.dart';
import 'database.dart';
import 'shop_api.dart';

void main() => runApp(
  CatalogApp(
    api: ShopApi(),
    open: () => driftDatabase(name: 'offline_catalog'),
  ),
);

class CatalogApp extends StatefulWidget {
  const CatalogApp({required this.api, required this.open, super.key});

  final ShopApi api;
  final QueryExecutor Function() open;

  @override
  State<CatalogApp> createState() => _CatalogAppState();
}

class _CatalogAppState extends State<CatalogApp> {
  late Catalog? _catalog = Catalog(widget.open(), widget.api);

  /// Closes everything and starts from the saved file, like a new launch.
  Future<void> _restart() async {
    final old = _catalog!;
    setState(() => _catalog = null);
    await old.close();
    if (!mounted) return;
    setState(() => _catalog = Catalog(widget.open(), widget.api));
  }

  @override
  void dispose() {
    unawaited(_catalog?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalog = _catalog;
    return MaterialApp(
      title: 'Offline catalog',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: catalog == null
          ? const Scaffold()
          : DataClientScope.value(
              client: catalog.client,
              child: CatalogScreen(catalog: catalog, onRestart: _restart),
            ),
    );
  }
}

class CatalogScreen extends StatefulWidget {
  const CatalogScreen({
    required this.catalog,
    required this.onRestart,
    super.key,
  });

  final Catalog catalog;
  final VoidCallback onRestart;

  @override
  State<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends State<CatalogScreen> {
  Catalog get _catalog => widget.catalog;

  void _setOnline(bool online) {
    setState(() => _catalog.api.online = online);
    if (online) _catalog.client.revalidate(spread: Duration.zero);
  }

  Future<void> _refresh() async {
    try {
      await _catalog.client.refresh(_catalog.products);
    } on DataFailure {
      // The screen already shows it.
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Catalog'),
      actions: [
        IconButton(
          tooltip: 'Change shop',
          icon: const Icon(Icons.storefront),
          onPressed: () => _catalog.changeShop(
            _catalog.client.scope.tenant == '7' ? '8' : '7',
          ),
        ),
        IconButton(
          tooltip: 'Restart',
          icon: const Icon(Icons.restart_alt),
          onPressed: widget.onRestart,
        ),
      ],
    ),
    body: Column(
      children: [
        SwitchListTile(
          title: const Text('Connected'),
          value: _catalog.api.online,
          onChanged: _setOnline,
        ),
        QueryBuilder(
          query: _catalog.openingHours,
          builder: (context, snapshot) => ListTile(
            leading: const Icon(Icons.schedule),
            title: Text(snapshot.valueOrNull ?? 'Opening hours unknown'),
          ),
        ),
        const Divider(),
        Expanded(
          child: QueryBuilder(
            query: _catalog.products,
            builder: (context, snapshot) => Column(
              children: [
                StatusLine(snapshot),
                Expanded(
                  child: switch (snapshot.valueOrNull) {
                    null when snapshot.isLoading => const Center(
                      child: CircularProgressIndicator(),
                    ),
                    null => Center(
                      child: FilledButton(
                        onPressed: _refresh,
                        child: const Text('Try again'),
                      ),
                    ),
                    final products => RefreshIndicator(
                      onRefresh: _refresh,
                      child: ListView(
                        children: [
                          for (final product in products)
                            ProductTile(
                              product,
                              key: ValueKey(product.id),
                              onFavorite: () =>
                                  _catalog.database.toggleFavorite(product),
                            ),
                        ],
                      ),
                    ),
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// Says how current the list is, without hiding it.
class StatusLine extends StatelessWidget {
  const StatusLine(this.snapshot, {super.key});

  final DataSnapshot<Object?> snapshot;

  @override
  Widget build(BuildContext context) => Text(switch (snapshot) {
    DataSnapshot(isLoading: true) => 'Loading',
    DataSnapshot(isRefreshing: true) => 'Updating',
    DataSnapshot(hasValue: true, failure: != null) =>
      'No connection. Showing saved products',
    DataSnapshot(failure: != null) => 'No connection and nothing saved',
    _ => 'Up to date',
  });
}

class ProductTile extends StatelessWidget {
  const ProductTile(this.product, {required this.onFavorite, super.key});

  final Product product;
  final VoidCallback onFavorite;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(product.name),
    subtitle: Text('${product.price} Ks'),
    trailing: IconButton(
      tooltip: product.isFavorite ? 'Remove favorite' : 'Add favorite',
      icon: Icon(product.isFavorite ? Icons.star : Icons.star_border),
      onPressed: onFavorite,
    ),
  );
}
