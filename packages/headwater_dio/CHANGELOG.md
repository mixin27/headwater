## 0.1.0-dev.2

- Read with another method and a body: `fetchQuery` takes `method` and `data`.

## 0.1.0-dev.1

- Load query values with `fetchQuery`, including conditional requests and
  `Cache-Control`.
- Send writes with `sendMutation`, including an operation ID.
- Turn Dio errors into headwater failures with `describeDioException`.
