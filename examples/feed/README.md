# Feed

A long list of articles with search, paging and edits. The server is simulated,
so you need no backend.

```bash
flutter pub get
flutter run
```

Things to try:

1. Scroll. Pages load as you go, and only the nearest ones stay in memory.
2. Search for "coffee". Each search is a list of its own.
3. Open an article and change its title or its author's name. The author's other
   articles in the list change too.
4. Turn on **Refuse changes** and edit again. The change shows at once and is
   taken back when the server refuses it.
5. Turn off **Connected** and tap **Restart**. The pages you have seen are still
   there.

| File | Shows |
|---|---|
| `lib/feed.dart` | Records, queries, edits and the disk cache |
| `lib/feed_screen.dart` | A paged list built directly with widgets |
| `lib/article_cubit.dart` | The same data in a Cubit |
| `lib/feed_api.dart` | The simulated server |
