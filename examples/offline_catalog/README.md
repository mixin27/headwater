# Offline catalog

A small product list that keeps working without a connection. The server is
simulated.

```bash
flutter pub get
flutter run
```

Things to try:

1. Star a product. The star is saved on the device, and no request is made.
2. Turn off **Connected** and tap **Restart**. The saved products are still
   there.
3. Turn **Connected** on. The prices update and the star stays.
4. Tap **Change shop**. Everything saved for the first shop is removed.

`lib/catalog.dart` holds all of the headwater code. The products live in the
app's own Drift table, and the opening hours in headwater's cache table in the
same database.

After changing `lib/database.dart`, run `dart run build_runner build`.
