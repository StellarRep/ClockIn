# ClockIn Stellar Testnet on Android

Use two separate Varial accounts on Stellar Testnet. Use two Android phones
or switch between the client and worker accounts on one phone. Both accounts need test XLM and a
trustline for Circle’s Testnet USDC. The client also needs enough test USDC to
fund the job. [Trustless Work Testnet token setup](https://docs.trustlesswork.com/trustless-work/introduction/stellar-and-soroban-the-backbone-of-trustless-work/testnet-tokens)

## Full Orbit hosted API

The shared Stellar Testnet API is available at [`https://18.175.135.251:8443`](https://18.175.135.251:8443/health/ready).
It runs the Full Orbit code from commit `a987a05`. To use this host, skip local
server setup and pass this exact origin as `CLOCKIN_STELLAR_API_URL` when building
Android. The Lightsail public IP can change if the instance is stopped and
started. The deployment checks certificate renewal twice a day.

Two disposable Testnet wallets signed in through the hosted API, saved and
accepted a shared agreement, restored the job by wallet, and confirmed every
escrow action. The ledger verified that the worker received **1.994 USDC**
from a **2 USDC** escrow with a **0.006 USDC** protocol fee.

[Hosted Testnet escrow](https://stellar.expert/explorer/testnet/contract/CCYQPOMQWPZZCIFWSX5Q77ONHKMM3IV6WNODT5FE2OIAY3GYWSYQJO4B)

| Action | Hosted Testnet transaction |
| --- | --- |
| Create | [`7d4e98cd`](https://stellar.expert/explorer/testnet/tx/7d4e98cdb1b5bf6b86fa469789fb506f271fc66845162165bd7891f9c620b4a5) |
| Fund | [`9b938fc4`](https://stellar.expert/explorer/testnet/tx/9b938fc4e678700ca3a0bea63072d06e710567a29920c5ce28d0b8b9daa515e6) |
| Deliver | [`1dcd5365`](https://stellar.expert/explorer/testnet/tx/1dcd536588f91fe4a955e08b27d87bebe5f405d16feea281d0542a4fcad021cf) |
| Approve | [`cd9b5b2d`](https://stellar.expert/explorer/testnet/tx/cd9b5b2dab271ab787a090d940c3b7cbf989c3b4fc2e024516ff724e4493cc63) |
| Release | [`b11ac88e`](https://stellar.expert/explorer/testnet/tx/b11ac88e5074114a90f86bce6b679f200f3bc76d6f095a5505d23bb30f865294) |

The smoke test exercised the deployed API. The physical two-wallet Android run is tracked in [#10](https://github.com/StellarRep/ClockIn/issues/10).

## Configure the escrow API

Run Node.js 22.13 or newer and install the Stellar CLI on the host. Use a
Testnet Trustless Work API key, a persistent writable directory for the SQLite
database, and a TLS certificate trusted by the Android phone for the HTTPS
host. The API uses a single server process and binds to loopback by default.
The WalletConnect Project ID belongs in the Android build. Set the Trustless
Work API key in the server environment.

```sh
npm --prefix stellar ci
export CLOCKIN_MOBILE_ORIGIN=https://YOUR_TESTNET_API_HOST:8443
export CLOCKIN_MOBILE_DB=/absolute/path/clockin-stellar.sqlite
export CLOCKIN_MOBILE_TLS_KEY=/absolute/path/tls-key.pem
export CLOCKIN_MOBILE_TLS_CERT=/absolute/path/tls-fullchain.pem
export CLOCKIN_MOBILE_PORT=8443
export CLOCKIN_STELLAR_FACTORY=CDHAZ2RTE2MDHYQQ7NATF5IVKIFVGLX6FHJ66OPK6MUXBSTRRXFXJ6QB
# Set CLOCKIN_TRUSTLESS_WORK_API_KEY in the server environment.
npm --prefix stellar run start:mobile
```

Include the port in the origin if Android calls it directly. The listed
factory matched the provider’s unsigned Testnet create transaction during
development. Confirm its value with Trustless Work when configuring a new
Testnet deployment. Put the payment API on a development host reachable
from the test phones. For direct access, set CLOCKIN_MOBILE_BIND to that host’s
reachable interface. The job database must persist across server restarts
so outstanding signed transactions can be checked and retried.
Wallets sign a fresh sign-in challenge after a server restart.

For a terminal-only TLS check, start the server with a certificate whose
subject alternative name includes localhost, set the origin to
https://localhost:8443, and use its issuing CA explicitly.

```sh
curl --cacert /absolute/path/dev-ca.pem \
  --header 'Content-Type: application/json' \
  --data '{"wallet":"G_REPLACE_WITH_A_TESTNET_PUBLIC_ADDRESS"}' \
  https://localhost:8443/mobile/v1/auth/challenge
```

## Build and run Android

```sh
cd app
flutter run \
  --dart-define=CLOCKIN_WALLETCONNECT_PROJECT_ID=YOUR_PROJECT_ID \
  --dart-define=CLOCKIN_STELLAR_API_URL=https://YOUR_TESTNET_API_HOST:8443
```

On the **Contracts** tab, tap **New Contract**. Stellar Testnet is the default. Select **Solana Devnet** there to create a Solana contract. Existing contracts stay on the network where they were created. If Varial opens without a prompt, return to ClockIn and use **Open Varial** or paste the private pairing link in Varial’s scanner before the countdown ends.

1. On the client’s phone, open **Contracts → New Contract → Continue** and connect Varial on Testnet. Enter the worker address, proposed amount, job title, completion criteria, and optional due date in UTC. Check both wallets and save the shared agreement. Saving signs in to the API but does not sign a payment.
2. On the client's phone, tap **Share invite** or **Copy worker invitation** and send the link to the worker. The worker opens it in ClockIn, connects the assigned Varial Testnet wallet, reviews the terms, and taps **Accept agreement**.
3. On the client's phone, tap **Refresh agreement**. After acceptance appears, tap **Create escrow** and sign the Stellar transaction. Wait for **Escrow created · Not funded**. Tap **Fund escrow**, review the proposed fees, and sign in Varial. Wait for **Funded**. On the worker's phone, tap **Check status**, deliver the work through the agreed channel, and tap **Mark work ready**.
4. On the client’s phone, tap **Check status** to load the confirmed delivery. Tap **Approve delivery**, then **Release payment** after approval confirms. Check the **Verified payout** section and open the Stellar explorer link to confirm the net USDC transfer and any fee.
5. Repeat on a separate test job and decline a signature. Confirm ClockIn still shows the last confirmed stage. For recovery, close ClockIn with a pending transaction, reconnect the same wallet, reopen the saved job, and tap **Check status**. Confirm the transaction keeps the same hash and the payment occurs once.

## Shared agreement data

The mobile API accepts authenticated `POST /mobile/v1/job` requests with
`id`, `worker`, integer base-unit `amount`, and an `agreement` object containing
`version: 1`, `title`, `completionCriteria`, and nullable `dueDate`.
The client is the wallet that signed in, never an address supplied in the body.
Creating a draft stores the job and its agreement together without preparing a
Stellar transaction. An exact retry with the same reference is idempotent.
Changed terms for an existing reference return `409 job_changed`.

Titles are required, single-line text of at most 120 UTF-16 code units.
Completion criteria are required and allow at most 4000 UTF-16 code units.
Both are trimmed. The optional due date is a valid `YYYY-MM-DD` calendar date,
due at the end of that date in UTC. It does not trigger an automatic payment or
refund. Version 1 is immutable. Worker acceptance and policy binding remain
separate work under #25 and #28.

Private terms live in the server's `job_agreements` SQLite table. The table is
created automatically on startup without changing existing jobs or attempts.
Both participants receive the same agreement through authenticated job and
transaction responses. Other wallets receive `404 job_not_found` without terms.
Terms are excluded from the transaction builder and the on-chain description.
The API host can read its SQLite storage; the terms are not end-to-end encrypted.

The Android app fetches terms for the connected participant and does not store
them in its local job cache. Switching to an unrelated wallet or disconnecting
hides the terms. Offline requests show an error and retry action. Existing jobs
without written terms display an amount-only summary and retain their settlement
flow. Deploy the updated mobile API before distributing the updated Android app.

## Record the device run

Add the Android and Varial versions for both phones, the escrow address, five
public transaction links from the job’s history, the worker’s verified
payout, and the results of the decline and restart checks to
[issue #10](https://github.com/StellarRep/ClockIn/issues/10).
Record the public wallet addresses and transaction references only.

## Live HTTPS API smoke test

Two disposable Stellar Testnet wallets executed all five actions through
ClockIn’s authenticated HTTPS API. The release verifier confirmed a worker
payout of 1.994 USDC from 2 USDC held in escrow, with a separate 0.006 USDC
protocol fee. The Varial and Android walkthrough is tracked in issue #10.

[Testnet escrow](https://stellar.expert/explorer/testnet/contract/CBX73LUUWBJP4YUG67N4G5Q72RRLDL6MN3FY42ZUDQPU6W5VVNNZQ7V2)

| Action | Stellar Testnet transaction |
| --- | --- |
| Create | [a1402aed](https://stellar.expert/explorer/testnet/tx/a1402aed1837478c0db2e11737f42b97a23bbc9e6a8f3d544e3c03b6ac60dc9c) |
| Fund | [fea2abcd](https://stellar.expert/explorer/testnet/tx/fea2abcdffdfa18f0b43e371f71195deca4278bdca4dc0360345f3ac158b4979) |
| Mark ready | [096de03c](https://stellar.expert/explorer/testnet/tx/096de03c6d51626bf137b9540bd9e964847cdcef36f9c918e320232312ad5114) |
| Approve | [3732335c](https://stellar.expert/explorer/testnet/tx/3732335c41a0734eca837ba49e386c8b764cad7bc961d7c7a192dabd734235a9) |
| Release | [f72c48ca](https://stellar.expert/explorer/testnet/tx/f72c48cac23992eb78f20396d08655c1551a6bce0cd88f2414332b71f37e4036) |

### Worker invitations and acceptance

For a new agreement, save the private terms and copy the worker invitation
from the job. The HTTPS page lets the worker open ClockIn or copy the job
reference into **Contracts → Open Stellar invitation**. The link shares the reference only. The
worker connects the assigned Testnet wallet to read and accept the agreement.

Acceptance applies to the saved version. To change saved terms, create a new
agreement and share its new invitation. The original job and any existing
balance stay tied to the original terms. Jobs saved before the acceptance
feature can continue under their original flow. The API checks acceptance
before preparing and submitting a funding operation. Someone using the
escrow contract outside ClockIn can deposit without this API check. If an
unexpected deposit changes the on-chain balance, ClockIn blocks further
funding and shows that the escrow changed. Keep the reference and contact the
operator to reconcile the existing deposit before proceeding.

### Restore jobs after reinstalling

In **Contracts**, connect the same Testnet wallet. Tap **Open Stellar invitation** and paste the saved
job reference or escrow address. If the reference is lost, use
**Restore jobs from wallet** and load additional pages if needed.
Choose the saved job and tap **Check status** to reconcile the original
hash and receipt. Recovery requires the shared API to retain the original
job records. A restored job can check an existing transaction but does
not carry any signed envelope that was saved only on the old device.
