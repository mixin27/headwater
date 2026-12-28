# Market

500 made-up stocks whose prices change up to 1,000 times a second. The server
runs inside the app, so you need no backend. It sends JSON messages over a
connection that you can break.

```bash
flutter pub get
flutter run
```

Things to try:

1. Scroll while prices change. A row rebuilds only when its own price does.
2. Set **Lost messages** to 0.1%. The status changes to "Loading what is missing"
   for a moment, and then every price is right again. With 1%, something is
   missing almost all the time.
3. Tap **Break connection**. The old prices stay, marked as out of date, until
   the app is connected and has loaded what it missed.
4. Turn off **Server answers** and lose messages. After a few attempts the status
   says that prices may be wrong. Newer prices still show.
5. Set the trades to 0 and compare the total volume with the server's. It adds up
   every trade, so one trade that is lost or counted twice would make it wrong.

| File | Shows |
|---|---|
| `lib/market.dart` | Two topics that share a connection, and how they load |
| `lib/market_screen.dart` | A list that is sorted again only while it rests |
| `lib/market_server.dart` | The simulated server and its faults |
