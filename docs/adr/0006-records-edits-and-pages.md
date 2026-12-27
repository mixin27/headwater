# ADR 6: Shared records, edits and pages

Status: accepted, 2026-12-27.

## Records

- `headwater_entities` depends on core only. The client knows it through
  `EntityHost` and `EntityBinding`, so apps that do not share records do not pay
  for them.
- An entry with `entities` holds IDs. Its value is put together from the records
  and rebuilt only where one changed. Lists are split into parts of 256, so one
  change in a long list copies little.
- Functions for ID, revision, merge and patches run inside a state change. This
  is the only user code that does, so it must have no side effects.
- A record lives while a binding, a listener or an edit uses it. A change to an
  unused record is kept only while an older request is running, to win against
  its response.

Which version wins:

| | Known revisions | Unknown |
|---|---|---|
| Response against response | Higher revision | The request that started later |
| Response against a change made while it was running | Higher revision | The change. The query loads once more |
| Response against a removal | Higher revision | The removal, if made while it was running |

It loads only once more. If changes keep coming, the value stays marked as stale
instead of loading forever.

## Edits

- Edits are functions in order on top of the accepted value, never stored results.
  Taking one back means leaving it out and applying the rest again.
- Confirmed edits become part of the accepted value when nothing unconfirmed lies
  below them. Uncertain ones stay until a load that began after them is accepted.
- `results` and removing the edit happen in one step, so the old value never
  shows in between.
- An early echo names the operation (`commit(operationId:)`). It replaces that
  operation's edit, so nothing counts twice.
- Only accepted data goes to disk, never an unconfirmed edit.
- A confirmed change is saved again after one second, or when the value leaves
  memory. The copy stays marked as outdated, because other copies on disk can hold
  older versions. The feed example found this: a confirmed title was gone after
  an offline restart.

## Pages

- Each page is an ordinary query under a longer key. Caching, disk, retries,
  invalidation and scopes need nothing new.
- The pager holds a window of pages that are linked by their cursors. When a
  page ends at another cursor, the next slot moves there and shows its old items
  until the new ones arrive.
- Pages outside the window leave memory at once, but not the disk.
- A cursor that is already in the window, or three pages in a row without new
  items, end the list.
- `PagedListView` places everything relative to one anchor item with
  `CustomScrollView.center`. If the anchor leaves the window, the first visible
  item becomes the anchor, and the scroll position is corrected before layout.
- With a full window it loads only in the direction of the last scroll. Otherwise
  both ends could replace each other's pages forever. A widget test found this.

- Every pager gets its own scroll state. Two lists can contain the same items, and
  the anchor of one must not carry over to the other.

## Not solved

- `animateTo` can end at the wrong place if the anchor changes on the way.
- A change to a query on disk that is not in memory only marks it as outdated.
- Records of a list that the server no longer returns stay in other queries.
