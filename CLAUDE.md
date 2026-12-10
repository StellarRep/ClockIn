# ClockIn — Project Context for Claude Code

ClockIn gives gig and freelance workers a **portable payment and reputation record**. Clients pay through escrow, and settled jobs build a reputation that isn't locked inside one marketplace's database. The repo lives at [StellarRep/ClockIn](https://github.com/StellarRep/ClockIn).

The project has two tracks in one repo:

| Track | State | Network |
|---|---|---|
| **Stellar: USDC work escrow (active)** | Being built in the open as a [Drips Wave](https://docs.drips.network/wave/) project. Testnet beta, then an invited pilot, then a limited Mainnet pilot. | Stellar **Testnet** |
| **Solana Mobile (finished)** | Built for the CLOCK IN hackathon (RadiantsDAO, Sept–Oct 2026). Complete and deployed. Release readiness is tracked separately in issue #39. | Solana **Devnet** |

New work goes on the Stellar track unless the user says otherwise.

## Stellar track (active)

**How it works.** A client and a worker agree on a job with one deliverable and one payout in Testnet USDC. Escrow uses [Trustless Work](https://docs.trustlesswork.com/)'s single-release Soroban escrow, not a ClockIn contract. The lifecycle has five signed actions: create, fund, mark ready (worker), approve, and release (client). A payout counts as paid only after the release verifier confirms the worker's USDC transfer on-chain.

**Where the code is:**
- `stellar/` is a Node ≥22.13 ES-module companion with no bundler. Its only runtime dependency is `@stellar/stellar-sdk`, and it shells out to the `stellar` CLI to decode XDR and compute hashes.
  - `server.mjs` + `web/` serve the browser version on loopback:8787, signed with Freighter/Varial.
  - `mobile-server.mjs` is the HTTPS API for Android (`/mobile/v1`). It handles wallet challenge sign-in (`wallet-auth.mjs`) and stores jobs in `node:sqlite` (`mobile-store.mjs`).
  - `escrow.mjs`, `mobile-chain.mjs` and `testnet.mjs` hold transaction preparation, signer and amount checks, and the Testnet constants (RPC, passphrase, USDC issuer and SAC).
  - `verify-release.mjs` checks a release transaction against the expected net payout.
  - The Trustless Work API key stays server-side in `CLOCKIN_TRUSTLESS_WORK_API_KEY`. Users sign unsigned XDR with their own wallet.
- `app/lib/core/stellar/` is the Flutter side: the WalletConnect signer (`stellar_wallet.dart`), the API client, the job model and flow, signing-request validation, and USDC trustline/balance readiness checks. The screens are `features/contracts/stellar_jobs_screen.dart`, the "Pay with Stellar USDC" option in the create form, and `features/settings/stellar_receipt_screen.dart` + `stellar_wallet_screen.dart`.
- The Stellar payment UI requires `--dart-define=CLOCKIN_WALLETCONNECT_PROJECT_ID=…` and `--dart-define=CLOCKIN_STELLAR_API_URL=…`. The separate receipt-check screen uses `--dart-define=CLOCKIN_STELLAR_RECEIPT_URL=…`.

**Docs:** `docs/STELLAR_WAVE_PLAN.md` covers the design, integration points and verification history. `docs/STELLAR_ANDROID_TESTNET.md` covers running the mobile API and the two-wallet Android walkthrough, and records the live five-transaction Testnet run. `CONTRIBUTING.md` is the contributor quickstart.

**Status (2026-12-08):**
- Issues #1–#9 are done. Android can connect a Testnet wallet, check USDC readiness, create/fund/mark-ready/approve/release, recover pending transactions after a restart, and show a verified receipt.
- A live HTTPS API run with two disposable Testnet wallets succeeded (1.994 USDC to the worker, 0.006 protocol fee).
- Issue #10, the two-phone Varial walkthrough, is still open.
- Shared version-1 agreements store the title, completion criteria, and optional UTC due date in server SQLite. Only the two authenticated participants can fetch the terms. Private terms stay out of transactions and the app's local cache. Legacy amount-only jobs remain usable.
- The current escrow assigns the client as dispute resolver. Worker acceptance and refund or dispute actions are still open work. Resolve the policy in #28 and implement it in #29 before treating this flow as protection against an uncooperative participant.

**Open work:**
- #15–#18 are small and contributor-sized.
- #20–#38 are the roadmap: Testnet beta, then refunds and disputes, then the invited pilot, then the Mainnet pilot. Each roadmap issue is tagged `<!-- clockin-roadmap-2026-12:XX -->`.
- Anyone can pick up any open issue, including the roadmap ones.

### Drips Wave conventions

- Issues are written so a contributor can finish them with their own Testnet wallets: a short problem statement, checkbox **Acceptance criteria**, and a **Starting point** that names files and test fixtures. Follow [Drips' issue guide](https://www.drips.network/blog/posts/creating-meaningful-issues).
- PRs come from forks on branches named `<github-user>/<short-description>`, include `Closes #N`, and list the checks that were run. Keep each diff to one issue, with no unrequested refactors (see `CONTRIBUTING.md`).
- The three offline suites must pass without a wallet or API key: Flutter, Firestore rules, and `npm --prefix stellar test` (which needs the `stellar` CLI on `PATH`).

## Solana Mobile track (finished)

This track was forked from [StellarRep](https://github.com/StellarRep/StellarRep) and retargeted to Solana Mobile for the CLOCK IN hackathon. It uses Flutter (Android first) and Mobile Wallet Adapter (`solana_mobile_client`, so the app holds no keys), with an Anchor program for on-chain state.

- `program/programs/reputation/src/lib.rs` (Anchor 1.2.0) has 19 instructions:
  - `register_worker`
  - native-SOL escrow
  - $SKR and USDC SPL escrow
  - bilateral disputes, where a 50/50 split needs `propose_split` plus acceptance from the other party
- Juror arbitration is built but disabled (`JURY_ENABLED = false`; `CLOCKIN_ENABLE_JURY` in the app).
- The program is deployed on Devnet at `FKicZKbepmiwj2rTnPrHNRBPAja3G5gSvi7KFkjHdEt9`, and 33 TS tests pass via `anchor test`.
- The standalone `submit_review` is removed in source, but the deployed program still has it until the next upgrade.
- App features: escrow in SOL, USDC and test-$SKR; pay-and-review in one instruction; on-chain reputation lookup; E2EE contract chat (AES-GCM in Firestore, keys derived from wallet-attested X25519); encrypted deliverables (Irys Devnet); a Seeker badge from the real mainnet $SKR Guardian stake (read-only); QR scanning; an offline Drift cache (schema v15).
- Authoritative sources:
  - `docs/STATUS.md`: what is shipped, what is switched off, and what is only planned.
  - `docs/VERIFICATION.md` and `docs/test-evidence/`: pinned results.
  - `docs/ARCHITECTURE.md`: toolchain quirks.
  - `docs/PROGRAM_SPEC.md`, `docs/SECURITY_FINDINGS.md`: program spec and known issues K1–K9.

Program build quirks:
- Build with `cargo build-sbf --arch v1`.
- `cargo build-sbf` doesn't emit an IDL. A stale `target/idl/reputation.json` makes TS tests fail on instructions that do exist, so regenerate the IDL after building.
- `anchor test` exits 0 even when tests fail.

## Checks

```bash
cd app && flutter pub get && flutter analyze lib/ test/ && flutter test   # scope analyze; bare `flutter analyze` walks build/ (~296 bogus errors)
npm --prefix stellar ci && npm --prefix stellar test                       # offline fixtures; needs `stellar` CLI on PATH
# Firestore rules: see CONTRIBUTING.md (emulator, Java 21, firebase-tools 15.34.1)
```

- CI is `.github/workflows/tests.yml`, which pins Flutter 3.44.8 and actions by SHA. Local Flutter or Node versions may be newer, so if a result differs from CI, suspect version drift first.
- A release APK falls back to the debug keystore unless `app/android/key.properties` exists. A debug-signed APK can't ship.

## Tech stack

| Layer | Choice |
|---|---|
| App | Flutter (Dart) + Riverpod, Android first. Other scaffolded platforms are incidental. |
| Stellar | `@stellar/stellar-sdk` + `stellar` CLI in `stellar/`; Trustless Work Core API (Testnet, single-release); WalletConnect to Varial/Freighter on Android; Circle Testnet USDC (`GBBD47IF…FLA5`, SAC `CBIELTK6…DAMA`) |
| Solana | `solana` Dart SDK, `solana_mobile_client` (MWA), Anchor 1.2.0 program |
| Local data | `drift` SQLite cache in the app; `node:sqlite` job store in the Stellar mobile API |
| Backend services | Firestore (chat, notifications; rules tested in `firestore-tests/`) |

## Ground rules

1. **Test networks only, unless the user explicitly decides otherwise.** Stellar work runs on **Testnet** and Solana on **Devnet**. Never wire in a mainnet secret key or ask the user for one. There is one existing exception: the read-only mainnet $SKR stake lookup for the Seeker badge (`app/lib/core/solana/skr_staking.dart`). Stellar Mainnet is a roadmap goal (#31–#35) and needs its own config isolation and review first. Don't take shortcuts toward it.
2. **Keep secrets out of the repo and the app.** The Trustless Work API key, TLS keys and mint authorities stay in server or build environments. Users sign with their own wallets.
3. **Re-check versions and URLs.** The Solana, Anchor, Stellar and Trustless Work ecosystems move quickly: the Trustless Work API has versioned routes, Testnet resets, and the factory contract ID has to be confirmed. Resolve these at build time instead of trusting this file.
4. **Small, real and working beats large and mocked.** A verified Testnet transaction is better than polished UI with nothing behind it. Only mark a payment paid after on-chain verification.
5. **Keep docs current.** If the code contradicts this file or `docs/`, follow the code and update the doc in the same change.

## Layout

```
ClockIn/
├── CLAUDE.md, CONTRIBUTING.md, README.md, LICENSE
├── .github/workflows/tests.yml   CI: Flutter, Firestore rules, Stellar fixtures
├── stellar/                      Node companion + mobile API for Trustless Work escrow (Testnet)
├── app/                          Flutter app (Solana + Stellar)
│   └── lib/core/{solana,stellar,database,providers,services}/, lib/features/
├── program/                      Anchor program (Solana Devnet)
├── firestore-tests/              Firestore rules emulator suite
├── firestore.rules
└── docs/                         STELLAR_*, STATUS, VERIFICATION, ARCHITECTURE, PROGRAM_SPEC, SECURITY_FINDINGS, ROADMAP (Solana)
```

## References

- Drips Wave: https://docs.drips.network/wave/ (maintainers: `/wave/maintainers/participating-in-a-wave/`)
- Trustless Work: https://docs.trustlesswork.com/
- Stellar docs (RPC, networks, Soroban): https://developers.stellar.org/docs
- Stellar Flutter SDK (candidate for RPC reads): https://github.com/Soneso/stellar_flutter_sdk
- Solana Mobile: https://docs.solanamobile.com/ · Anchor: https://www.anchor-lang.com/docs
