## 0.1.0-dev.1

- Follow live values with `LiveView`, or hand events to your own code with
  `LiveFeed`. All listeners of a topic share one subscription.
- Notice missing, repeated and reordered events, and load what is missing.
  `LiveState.status` says how reliable a value is.
- Replace waiting values by newer ones, or apply every event in order, with
  limits on how many events wait.
- Share one connection between topics with `LiveSocket`.
- Connect other sources with `LiveSource.from`, `pollingSource` and
  `readServerSentEvents`.
- Count events, gaps and waiting times with `LiveHub.stats`.
