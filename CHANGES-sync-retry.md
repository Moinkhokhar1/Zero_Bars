# Queued payments now keep retrying until they are sent

Before: `NetworkMonitor` synced only when the connection flipped offline -> online. If that single attempt
failed (a sleeping Render server needs longer than the 10s timeout, a brief outage, any error) the payments
stayed queued until the connection flipped again, possibly never. It also did not sync a queue left from a
previous run when the app started already online, or a payment queued while the phone had internet but the
server was unreachable.

Now
- `lib/offline/sync_scheduler.dart` decides when to sync: immediately after reconnecting; at startup or when a
  payment is queued while online; after a failure, retries at 5s, 15s, 45s, 2m, then every 5m (+-20% jitter so
  phones do not all retry together after an outage); if a sync worked but some payments remain queued (for
  example not enough offline balance yet), look again in 5 minutes instead of every few seconds.
- `SyncEngine` marks results `retry: true` for network/server/timeouts, `retry: false` for 401/403 (sign in
  again), and `empty: true` when nothing was queued. Only one sync runs at a time, so the background monitor and
  the Sync button never send the same payments twice.
- Sync and key-registration requests wait up to 60s / 45s instead of 10s. Settlement is idempotent, so if a
  request times out after the server finished, the retry gets `duplicate` and cleans up.
- The "Sync failed" message is now "Couldn't reach the server. Your payments are safe on your phone and we'll
  keep trying."

Not changed: the 5-second DNS check against google.com (battery) and the hardcoded server URL.
