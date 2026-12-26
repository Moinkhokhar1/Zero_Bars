# Rejected payments no longer stay in the app's queue forever

Before: after a sync, the app removed a payment from its queue only when the server said `synced`,
`duplicate` or `expired`. If the server said `invalid_signature`, `invalid_transaction` or `forbidden`
the payment stayed queued, was re-sent on every sync, was refused every time, and its amount stayed
locked on the sender's phone permanently.

Correction to my earlier review: `insufficient_offline_balance` and `release_pending` are NOT stuck forever.
The server checks the 48-hour expiry before them, so they end as `expired` and are then removed.

Now (`lib/offline/sync_outcome.dart`, used by `sync_engine.dart`)
- settled (`synced`, `duplicate`) and `expired`: removed, funds unlocked (as before).
- permanently rejected (`invalid_signature`, `invalid_transaction`, `forbidden`): removed, funds unlocked,
  the user is told on manual sync ("N payment(s) couldn't be completed and were cancelled. Your money was
  not taken."), and the last 50 are kept under `rejected_transactions_<userId>` for a future Activity entry.
- everything else (`no_public_key`, `insufficient_offline_balance`, `release_pending`, `failed`, and any
  status the app does not know): stays queued. An unknown status is never treated as final.
- The shorter queue is saved before funds are unlocked, so an interruption can leave funds locked a bit
  longer but never unlocks one payment twice.

Note: a rejected payment means the money never left the sender, but the receiver may already have been
told "payment initiated" by SMS. Showing that to the receiver is part of the "receiver has no proof" design
issue, not this change.
