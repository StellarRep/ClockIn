# Deploy ClockIn on Stellar Testnet

Use one Linux VM, one API process, and local persistent disk. Record the operator,
hosting cost, public origin, commit, and Testnet factory verification date in issue #20.

1. Create an unprivileged system account named `clockin`. Install the official
   Node.js 22.22.3 release and Stellar CLI 27.1.0 at the paths in
   `clockin-testnet.service`. Verify distribution checksums and record the
   versions. Install the SQLite command-line client.
2. Check out a specific commit under a release directory in `/opt/clockin`.
   Run the pinned runtime's `npm ci --omit=dev` in its `stellar` directory.
   Point `/opt/clockin/current` at that release.
3. Install the service unit in `/etc/systemd/system`. Use
   `testnet.env.example` to create `/etc/clockin/testnet.env` with mode 0600.
   Set the verified Testnet factory and inject the Testnet provider key into
   that file through your secret store. Give the service read access to the TLS
   certificate and private key. Obtain a certificate trusted by Android for
   the designated public hostname. Restrict the TLS key to the service account
   and administrators. Renew it before expiry and restart the service after
   deploying the renewed files or rotating the API key.
4. Open the HTTPS port and start the unit with
   `sudo systemctl enable --now clockin-testnet`. Set the Android API URL
   and `CLOCKIN_MOBILE_ORIGIN` to exactly the same public HTTPS origin and
   port. The wallet challenge must display that origin and Stellar Testnet.
5. Check `GET /health/live` and `GET /health/ready` over public TLS. Readiness
   checks the database without signing or reaching an upstream provider.
   Monitor HTTPS checks, certificate expiry, disk use, systemd restarts, and
   spikes in the journal's `stellar_request_failed` event. Record the alert
   recipient and verify each alert on the shared host. Keep job and wallet
   data and transaction envelopes out of monitoring logs.

Direct HTTPS uses the socket IP for rate limits. Each fixed minute allows 30
sign-in requests and 120 other requests per source, with 600 requests globally.
Retry a 429 after one minute. Request bodies are limited to 280 KB. A proxy
shares a source bucket across all clients unless the deployment explicitly
provides its own trusted rate limiting. Health checks are outside those buckets.

## Backup and restore

Set a retention and recovery target with the operator before rollout. Create
backups regularly using SQLite's online backup command on the live database.
Run under the service account with a restrictive umask and a private backup
directory. Use a fresh absolute destination path each time.

```sh
umask 077
sqlite3 /var/lib/clockin/testnet.sqlite ".backup '/var/lib/clockin/backups/testnet-2026-12-19.sqlite'"
sqlite3 /var/lib/clockin/backups/testnet-2026-12-19.sqlite 'PRAGMA quick_check;'
```

Store an encrypted off-host copy with restricted access. Backups contain private
agreements and may contain pending signed envelopes. Stop the old writer before
restoring and keep the current database and its sidecars together in a private
recovery directory. Verify the restored database, install it at the configured
path owned by `clockin` with mode 0600, and start one writer. Sign-in sessions
expire on restart. Ask both participants to reopen the same job and reconcile
the pending hash using **Check status**. Check the public ledger for known
hashes submitted after the backup, and escalate a missing local attempt for
operator review before preparing a replacement. An older snapshot can lack
jobs or attempts created since it was taken.

For a stalled transaction, inspect its public hash in Stellar Expert, confirm
the relevant network, and use **Check status** with the original job. An upstream
timeout does not establish that the transaction failed. For a code rollback, stop
the unit and repoint the release symlink while retaining the latest database.
Check schema compatibility before restarting. Restoring data is a separate
incident decision.

Rehearse restart, restore, and provider unavailability with a pending Testnet
job using the [Android walkthrough](../../docs/STELLAR_ANDROID_TESTNET.md). Record
the deployment commit, public HTTPS origin, healthy responses, and the original
transaction hash in #20 after the shared environment passes these checks.
