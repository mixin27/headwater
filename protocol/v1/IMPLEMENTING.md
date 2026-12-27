# Writing a server in another language

This page and the [protocol](README.md) are all you need. You do not have to read
the code of the servers for [Node.js](../../server/node) or
[Dart](../../packages/headwater_server).

## An order that works

1. **Tables.** You need these, all with the partition, such as the shop, in their
   key:

   | Table | Holds |
   |---|---|
   | Partitions | The position of the last change, the oldest position from which all changes are still there, the highest revision that was forgotten, and a random text, the epoch |
   | Records | Collection, ID, revision and value. A removed record stays, without a value |
   | Changes | For each position: which records changed, by which write of which user. Not the data |
   | Receipts | For each user and ID of a write: a digest of its operations, and the result |

2. **`push`.** Handle each write in a transaction of its own:

   1. Lock the partition. Everything below happens under this lock.
   2. Look for the receipt. If it is there, compare the digest, and answer with the
      result or `id_reused`.
   3. Compare the bases. Run the operations.
   4. If the write is refused, undo what it did, for example with a savepoint.
   5. Save the records with their new revisions, one position with all changes, and
      the receipt. A refusal or conflict also gets a receipt.
   6. Commit. If the connection ends now, answer `unknown`.

3. **`pull`.** Read everything for a page at one moment, for example with the
   isolation level `REPEATABLE READ`.
   - The cursor holds a position. While it still reads from the start, it also holds
     the last record. Put a digest of the feed, the epoch, the user and their access
     into it, and refuse a cursor with another one.
   - With a cursor, take the next positions, and return the records in them as they
     are now. Do not stop in the middle of a position.
   - Look for `writes` in all changes after the cursor, not only in those of this
     page. The data can already contain later ones.
4. **`subscribe`.** Listen for changes before you send `ready`.
5. **Cleaning up.** Drop old changes and removed records under the lock, and
   remember the oldest position and the highest revision.

## Common mistakes

| Mistake | What happens |
|---|---|
| Positions from a sequence, without a lock | A transaction with a lower position becomes visible later. Readers skip it for good |
| Looking for the receipt before the lock | Two copies of a sale both find none |
| No receipt for a refusal | A copy that arrives late is accepted, after the user was told that it failed |
| A digest of the text as it came | The same write with another order of fields is refused. Sort the fields first |
| An error at the commit counts as a failure | It may have been saved. The answer has to be `unknown` |
| Checking access before the receipt | A user who lost access hears that a sale was refused, although it was made |
| Keeping results as they were shown | A user who lost access still sees prices in them. Filter them in each answer |

## Testing it

Write the [shop](README.md#the-shop) with your server, and let it take actions at
`POST /control`. The body is JSON, and the answer has the status 200 when the
action is done.

| Body | |
|---|---|
| `{"do": "reset"}` | Deletes everything, also receipts, and gives back all access. Old cursors are not valid any longer |
| `{"do": "put", "record": {…}}`, `{"do": "remove", "record": {…}}` | Changes a record in shop 1, or in the shop in `"shop"` |
| `{"do": "forget"}` | Drops the list of changes and all removed records. Receipts stay |
| `{"do": "revoke", "user": "ben"}` | The user loses all access, until the next `reset` |
| `{"do": "restart"}` | Ends all streams, as if the server had started again. Only needed if the checks do not start the server |

**Never offer this in a real server.** Keep it in your tests, and let the shop
listen only on `127.0.0.1`.

Then run the checks. You need the [Dart SDK](https://dart.dev/get-dart) for them:

```bash
git clone https://github.com/mixin27/headwater.git
cd headwater/packages/headwater_conformance
dart run headwater_conformance --url http://127.0.0.1:8080/sync -- /path/to/your-shop
```

The command must be the server itself, because it is killed. Its data has to
survive that. See the
[README](../../packages/headwater_conformance/README.md) for the options, and for
what the checks cannot see.
