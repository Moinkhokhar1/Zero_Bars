# The "held for un-synced payments" amount can no longer reset

Before: the amount held by queued offline payments was stored in three places (memory, secure storage under
`local_wallet`, and SharedPreferences under `local_wallet`). `WalletEngine` wrote one copy and
`AuthProvider`/`SyncEngine`/`HomeScreen` read or deleted a different one, so they never agreed. Any wallet
refresh (every reconnect and app start) reset it to the server's value, which is always 0. The user could then
spend the same offline balance again; the server accepts the first payments and rejects the rest, so receivers
went unpaid.

Now (`lib/offline/pending_queue.dart`)
- The held amount is DERIVED from the pending-payment queue every time (the queue is what is persisted).
  It cannot drift, be reset by a refresh, or be released twice. `lockBalance`/`unlockBalance` and the
  `local_wallet` copies are gone; old copies are cleaned up on start and logout.
- `WalletEngine.checkOfflineFunds` reads the queue fresh and compares in whole cents.
- All queue changes run through `PendingQueue.exclusive`, so two rapid taps cannot both pass the funds check.
- Fixed a related data-loss race: a sync used to write its start-of-sync snapshot back to storage, which erased
  any payment created while it waited on the network. It now removes only the settled payments from the queue
  as it is at that moment (`PendingQueue.removeByIds`).
- UI: the payment sheet's online "available" and the recharge sheet no longer subtract offline holds from the
  online balance (holds come out of the offline pool). That bug was hidden while the held amount kept resetting.
  The offline "available" in the payment sheet now shows offline balance minus holds, matching the check.
