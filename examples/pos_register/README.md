# Register

Two shop tills that keep selling without a connection. The server is simulated.

```bash
flutter pub get
flutter run
```

Things to try:

1. Turn off **Connected**, tap a product and tap **Charge**. The sale is saved
   on the device, and the stock changes at once.
2. Tap **Cut the power**. The till starts again from its file, and the sale is
   still there. Turn **Connected** on: it is sent once, and **Till 2** sees it.
3. Open the server menu, choose **Lose the next answer**, and sell something.
   The till asks again, and the server answers from its receipts. The customer
   pays once.
4. Turn off **Connected** on one till and change the price of a product on both.
   After connecting again, the outbox asks which price to keep.
5. Turn off **Keep receipts** in the server menu and lose an answer again. The
   till cannot know whether the sale arrived, so it does not send it again. The
   outbox asks you.

`lib/shop.dart` says what a sale does, `lib/till.dart` sets up the engine, and
`lib/shop_server.dart` shows what a server has to do: remember each ID, apply a
group as a whole, and compare revisions.
