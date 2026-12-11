# Contributing to ClockIn

Thanks for taking the time to contribute. This guide covers everything you need to pick an issue, run the checks locally, and submit a focused PR.

---

## 1. Pick an issue

Browse the [open issues](https://github.com/StellarRep/ClockIn/issues) and look for ones labelled **good first issue** or **help wanted**. Leave a comment to claim it before you start, so two people don't work on the same thing.

Any contributor can pick up a roadmap issue. Suggested roles describe useful experience, not an ownership restriction. If a deployment needs access to shared infrastructure, contribute and test the deployment setup first, then arrange access for the shared instance.

If you want to propose something new, open an issue first and get a rough agreement on scope before writing code.

---

## 2. Fork, clone, and branch

```bash
git clone https://github.com/<your-fork>/ClockIn.git
cd ClockIn
git checkout -b your-github-username/short-description
```

Branch off `main` and keep the branch focused on one issue.

---

## 3. Tool versions

| Tool | Version | Notes |
|---|---|---|
| Flutter | **3.44.8** | Use [FVM](https://fvm.app/) to pin it: `fvm use 3.44.8` |
| Dart | **3.12** (bundled with Flutter 3.44.8) | |
| Node.js | **20** (Firestore rules tests) or **22.13+** (Stellar backend) | |
| Java | **21** (Firestore emulator) | |
| Stellar CLI | **27.1.0** | Required for the Stellar fixture suite; install from [developers.stellar.org](https://developers.stellar.org/docs/tools/developer-tools/cli/stellar-cli) |

The CI workflow (`.github/workflows/tests.yml`) is the authoritative source for these versions.

---

## 4. Run the checks locally

All three suites below run offline without a funded wallet or a Trustless Work API key. Run them before pushing.

### Flutter app — analyze and test

```bash
cd app
flutter pub get
flutter analyze lib/ test/
flutter test --reporter expanded
```

`flutter analyze` is scoped to `lib/` and `test/` to avoid walking generated build output. `flutter test` runs the unit, widget, Drift SQLite, encryption, chat, and Stellar job tests. Both commands should exit cleanly.

### Firestore security rules — emulator suite

```bash
cd firestore-tests
npm ci
npm install -g firebase-tools@15.34.1
firebase emulators:exec --only firestore --project clockin-rules-test \
  "node node_modules/mocha/bin/mocha.js --timeout 20000 rules.test.js"
```

This starts a local Firestore emulator and runs 33 security-rule tests. No Firebase account or internet connection is needed.

### Stellar backend — fixture suite

Requires the [Stellar CLI](https://developers.stellar.org/docs/tools/developer-tools/cli/stellar-cli) (`stellar` binary on `PATH`) and Node.js 22.13 or newer. No funded wallet or Trustless Work API key is needed.

```bash
cd stellar
npm ci
npm test
```

`npm test` runs `node --test`, which discovers every `*.test.mjs` file in the `stellar/` directory. The fixture tests cover the escrow state machine and the mobile-server routes. They use in-process stubs and do not connect to Stellar Testnet.

CI runs this suite on every PR alongside the Flutter and Firestore rules suites. The backend CI job was tracked in [issue #18](https://github.com/StellarRep/ClockIn/issues/18). Raise follow-up backend CI work there or in a new issue that links it.

---

## 5. Live wallet work (optional)

If your change touches the Stellar escrow flow or the HTTPS mobile server, you will also want to run a Testnet end-to-end check. Follow the [Android Testnet walkthrough](docs/STELLAR_ANDROID_TESTNET.md) for the full setup: two Varial wallets, a Testnet Trustless Work API key, and an HTTPS host reachable from your Android device.

---

## 6. Submit a pull request

1. Push your branch and open a PR against `main`.
2. The PR title should be a short, active-voice description of the change.
3. In the PR body, include:
   - `Closes #<issue-number>` (or `Fixes #<issue-number>`) so the issue links and closes automatically on merge.
   - A brief description of what changed and why.
   - The verification steps you ran (paste the relevant parts of the test output, or note which of the three suites above you ran and that they passed).
4. Keep the diff focused. If you spotted something unrelated worth fixing, open a separate issue or PR for it.

The CI pipeline runs all three suites (Flutter, Firestore rules, Stellar fixtures) automatically on every PR. Contributor PRs require passing checks, an up-to-date branch, approval from code owner `@adewuyito`, and resolved review conversations. New reviewable commits dismiss earlier approvals.

Changes to `main` must go through a PR. Direct pushes, force pushes, and deletion of `main` are blocked. The `@StellarRep/clockin-maintainers` team has a PR-only override for review and CI requirements. This team initially contains only `@adewuyito`. The override allows the maintainer to merge their own PR or accept a failing check. Record the reason and any follow-up work in the PR before using it.

The override does not bypass the separate PR, conversation-resolution, force-push, or deletion requirements. Repository admins can still edit the rulesets themselves. Admin access alone does not grant the configured merge override.

The configuration is tracked in [`.github/rulesets/`](.github/rulesets) and was introduced through [issue #41](https://github.com/StellarRep/ClockIn/issues/41). GitHub enforces the live repository rulesets; editing these JSON files alone does not change enforcement. When updating the rules, apply the matching configuration in GitHub and verify the live settings. The team ID and GitHub Actions integration ID are specific to this repository's configuration.

---

## 7. Code style

Follow the conventions already in the file you are editing. For Dart, `flutter analyze` is the enforcer — fix every issue it reports. For JavaScript, match the style of the surrounding module (the Stellar backend uses ES modules and no bundler).

No unrequested refactors. If you think something needs cleaning up, raise it in the issue or in a comment on the PR rather than bundling it in.

---

## Questions?

Open a [discussion](https://github.com/StellarRep/ClockIn/discussions) or comment on the relevant issue.
