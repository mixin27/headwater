# headwater sync protocol, version 1

How a client that works offline exchanges data with a server: it reads what
changed, and sends writes that must happen exactly once. It is JSON over HTTP, so
it can be implemented in any language.

- [schema.json](schema.json) describes every message.
- [fixtures](fixtures) holds conversations between a client and a server. An
  implementation that follows all of them is compatible.
- [IMPLEMENTING.md](IMPLEMENTING.md) helps you to write a server, and to test it
  with a command.

The words MUST and SHOULD have the meaning of RFC 2119.

## Terms

| Term | Meaning |
|---|---|
| Session | The user that a request belongs to, and the data they work with, such as one shop. The server MUST take both from the credentials, never from a parameter |
| Record | A JSON object with a `collection` and an `id` |
| Revision | A whole number that starts at 1 or higher and rises by one with each change of the record. It is sent as a string and is at most 9007199254740991 |
| Feed | An ordered list of changes to the records of some collections. A collection belongs to one feed |
| Write | One operation, or several that belong together. It has an ID that the client chose |
| Receipt | The result of a write, which the server keeps |

## Rules for all requests

The app chooses an address such as `https://example.com/sync`. The endpoints below
follow it, starting with `/v1`.

- Use HTTPS. Credentials go in a header, never in the address.
- Bodies are JSON in UTF-8 with `Content-Type: application/json`. A server MUST
  refuse another type for a `POST`. This also keeps other websites from sending
  writes with a user's cookies.
- Responses MUST have `Cache-Control: no-store`.
- Readers MUST ignore fields they do not know.
- Numbers above 9007199254740991 lose digits in many languages. Send them as
  strings.

A response without a 2xx status has this body, and nothing was done:

```json
{"error": {"code": "cursor_expired"}}
```

| Status | Code | Meaning for the client |
|---|---|---|
| 400 | `invalid_request` | The request cannot be read |
| 401 | `unauthenticated` | Sign in again |
| 403 | `forbidden` | This user may not do this |
| 404 | `not_found`, `unknown_feed` | The address or the feed is wrong |
| 405 | `method_not_allowed` | |
| 410 | `cursor_expired` | Read the feed again from the start |
| 413 | `too_large` | Send fewer writes in one request |
| 415 | `unsupported_media_type` | |
| 429 | `rate_limited` | Wait as long as `Retry-After` says |
| 503 | `unavailable` | Wait as long as `Retry-After` says |

Proxies and login pages of public networks answer too. A client MUST NOT take
an answer without such a body for a decision about a write.

## Reading changes: `GET /v1/pull`

| Parameter | |
|---|---|
| `feed` | The name of the feed |
| `cursor` | Where to go on. Left out to read from the start |
| `limit` | About how many records to return. The server can return fewer, or a few more |

```json
{
  "records": [
    {"collection": "products", "id": "7", "revision": "5", "value": {"name": "Tea"}, "writes": ["w-1"]},
    {"collection": "products", "id": "8", "revision": "3", "removed": true}
  ],
  "cursor": "b3BhcXVl",
  "hasMore": false
}
```

- Without a cursor, the server returns every record that exists, page by page.
  Then it goes on with what changed since the first page. A change made while the
  client reads MUST appear in one of the pages.
- With a cursor, it returns every record that changed since. A record SHOULD
  appear once with its newest data, not once for each change. Removed records MUST
  be included.
- The order of the records has no meaning.
- `writes` has the IDs of this user's writes that changed the record since the
  cursor. If the data already contains a write, its ID MUST be there, except in
  the pages that read from the start. Without it, a client whose answer was lost
  shows the effect twice for a while.
- The client saves the records and the cursor in one step.
- A cursor is opaque to the client. It MUST NOT skip a change that was made
  earlier but became visible later, as can happen with parallel transactions.
- If `hasMore` is true, the next cursor MUST be a different one.
- The server MUST answer with `cursor_expired` if it no longer has all changes
  since the cursor, if the cursor belongs to another session or feed, or if this
  user may see other records than before.
- A record that this user can no longer see is sent as `removed`.

## Sending writes: `POST /v1/push`

```json
{
  "writes": [
    {
      "id": "w-1",
      "operations": [
        {"name": "sell", "version": 1, "input": {"product": "7", "count": 2}}
      ],
      "bases": []
    }
  ]
}
```

- `operations` are named actions that the server knows. `version` is the version
  of the format of `input`.
- `bases` has the revision that the client knew for each record that must not have
  changed. `null` means that the record did not exist.
- A server MUST accept 50 writes, 100 operations in a write, and a body of
  1,048,576 bytes.

The server handles the writes in order. It MUST do all operations of a write or
none, and save the receipt and the changes in the same transaction. A write that
fails MUST NOT stop the ones after it.

The answer has a result for each write, in the same order:

```json
{
  "results": [
    {"id": "w-1", "status": "applied", "records": [
      {"collection": "products", "id": "7", "revision": "5", "value": {"stock": 8}}
    ]},
    {"id": "w-2", "status": "rejected", "code": "sold_out"},
    {"id": "w-3", "status": "conflict", "records": [
      {"collection": "products", "id": "8", "revision": "3", "removed": true}
    ]},
    {"id": "w-4", "status": "retry", "afterMs": 5000},
    {"id": "w-5", "status": "unknown"}
  ]
}
```

| Status | Meaning | Kept as a receipt |
|---|---|---|
| `applied` | It was done. `records` are the changed records that this user can see. `ids` has the IDs that the server gave to new records | Yes |
| `rejected` | It was refused and had no effect. `code` says why | Yes |
| `conflict` | A record is not at the revision in `bases`, and there was no effect. `records` has the current state of those that differ | Yes |
| `retry` | It had no effect because of a problem on the server. Send it again, after `afterMs` if it is there | No |
| `unknown` | The server cannot tell whether it had an effect. Send it again | No |

`ids` looks like this: `[{"collection": "products", "id": "new-1", "assigned": "812"}]`.
The changed record then has the assigned ID.

### A write that comes again

A client repeats a write with the same ID when it got no answer.

- The server MUST keep receipts for at least 30 days, and through a restart.
- If it has a receipt for the ID and this user, it MUST return that result again
  and do nothing. This also holds if two requests with the same ID run at the
  same time.
- A user who lost a permission still learns that an old write was `applied`, but
  gets only the records that they can see now.
- If the same ID comes with other operations, the result is `rejected` with
  `id_reused`.
- A client MUST NOT repeat a write whose first attempt is 30 days old.

### Codes

Codes match `[a-z][a-z0-9_]{0,63}` and never contain private data. An app uses its
own ones, except for these:

| Code | Meaning |
|---|---|
| `forbidden` | This user may not do this operation |
| `invalid_input` | The input of an operation is not valid |
| `invalid_write` | The write itself is not valid, for example without operations |
| `unsupported_operation` | The server does not know the operation or its version |
| `id_reused` | The ID belongs to another write |

### Bases

A record matches its base if the revisions are equal. `null` matches a record that
does not exist, also if it was removed. If one write changes a record several
times, all of them compare with the state before the write, and the revision rises
by one.

A revision MUST never go down, also when a removed record is created again. A
server that forgot the old revision starts with a higher one than any it forgot.

## Hearing about changes: `GET /v1/subscribe`

Optional. The parameter `feed` can be there several times. The answer is a
`text/event-stream`:

```text
event: ready
data: {}

event: changed
data: {"feeds": ["shop"]}
```

- After `ready`, the server sends `changed` for each change, or once for several.
  The client pulls after both. The events are only hints and hold no data.
- The server SHOULD send a comment line at least every 30 seconds. A client that
  hears nothing for much longer connects again.
- The server MUST end the stream when the user's access ends or changes.
- A client waits a random and growing time before it connects again.

## What a server offers: `GET /v1/capabilities`

```json
{
  "protocol": 1,
  "receiptDays": 30,
  "maxWrites": 50,
  "maxOperations": 100,
  "maxBytes": 1048576,
  "maxPageSize": 500,
  "subscribe": true,
  "feeds": ["shop"],
  "operations": [{"name": "sell", "versions": [1]}]
}
```

A client does not have to ask, because the values above are the least that every
server supports.

## Using the fixtures

A fixture describes a server's data and a list of steps. Every fixture starts with
an empty server.

| Field | Meaning |
|---|---|
| `seed` | Records that the server creates first, one change each |
| `request`, `response` | A request and the answer that a server must give. `as` is the user |
| `do` | Something that happens on the server, see below |
| `listen`, `events` | Opens a stream, or lists the events that must arrive next |

In a response, `{"$save": "a"}` accepts any text and remembers it as `a`. In a
request or a response, `{"$use": "a"}` stands for that text. `{"$any": "number"}`
and `{"$any": "boolean"}` accept any value of that type. Everything else in a
response must be equal, but the order of `records` has no meaning. `text` instead
of `body` in a request is sent as it is.

`pull-from-start` and `pull-whole-writes` expect certain pages: full ones, in the
order of collection and ID when reading from the start. A server that divides its
pages in another way can leave out these two.

| `do` | |
|---|---|
| `put`, `remove` | The server changes `record` by itself, in shop 1 or in `shop` |
| `restart` | The server stops and starts again |
| `forget` | The server drops its list of changes and all removed records. Receipts stay |
| `revoke` | The user in `user` loses all access to the feed and all permissions |

### The shop

The fixtures use a small server. It has one feed, `shop`, with the collections
`products` and `sales`. The header `Authorization: Bearer anna` signs in as Anna.

| User | Shop | |
|---|---|---|
| `anna` | 1 | Manager |
| `ben` | 1 | May not edit products, and does not see their `cost` |
| `carl` | 2 | Manager |

| Operation | Input | Effect |
|---|---|---|
| `sell` | `id`, `product`, `count` | Takes `count` from the product's `stock`, and adds the input as a record of `sales`. Refused with `no_product` or `sold_out`. `count` must be a whole number above 0 |
| `pay` | `sale`, `amount` | Changes no record. Refused with `no_money` if `amount` is 0 |
| `products.edit` | `kind`, `id`, `fields` | `create`, `change` or `remove` a product, for managers. Compares the base. An `id` that starts with `new-` is replaced by one from the server, also in the field `id` |
| `break` | | Fails with an error that nobody expected |

A write changes its records in the order of its operations, and `sell` changes the
product first.
