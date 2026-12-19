import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { Account, Keypair, Networks, Operation, StrKey, TransactionBuilder } from '@stellar/stellar-sdk';
import { verifySignedTransaction } from './mobile-chain.mjs';
import { mobileHandler } from './mobile-server.mjs';
import { mobileStore } from './mobile-store.mjs';
import { walletAuth, walletMessageHash } from './wallet-auth.mjs';
import { DatabaseSync } from 'node:sqlite';

const audience = 'https://clockin.example';
const client = Keypair.random();
const worker = Keypair.random();
const stranger = Keypair.random();
const escrow = StrKey.encodeContract(Buffer.alloc(32, 7));
const sign = (wallet, message) => Buffer.from(wallet.sign(walletMessageHash(message))).toString('base64');

test('wallet proof is audience-bound, expires and is consumed exactly once', () => {
  let time = 1_800_000_000;
  const auth = walletAuth({ audience, now: () => time });
  const challenge = auth.challenge(client.publicKey());
  const proof = { nonce: challenge.nonce, wallet: client.publicKey(), signature: sign(client, challenge.message) };
  assert.match(challenge.message, /Audience: https:\/\/clockin\.example/);
  assert.match(challenge.message, /Network: stellar:testnet/);
  assert.throws(() => auth.exchange({ ...proof, wallet: worker.publicKey() }), { code: 'invalid_wallet_proof' });
  assert.throws(() => auth.exchange({ ...proof, signature: sign(worker, challenge.message) }), { code: 'invalid_wallet_proof' });
  assert.throws(() => auth.exchange({ ...proof, signature: sign(client, challenge.message.replace('stellar:testnet', 'stellar:pubnet')) }),
    { code: 'invalid_wallet_proof' });
  const session = auth.exchange(proof);
  assert.equal(auth.walletFor('Bearer ' + session.token), client.publicKey());
  assert.throws(() => auth.exchange(proof), { code: 'invalid_wallet_proof' });
  const late = auth.challenge(client.publicKey());
  time += 901;
  assert.throws(() => auth.exchange({ ...proof, nonce: late.nonce, signature: sign(client, late.message) }), { code: 'invalid_wallet_proof' });
  assert.throws(() => auth.walletFor('Bearer ' + session.token), { code: 'session_required' });
});

function signedXdr(prepared, keypair) {
  const tx = TransactionBuilder.fromXDR(prepared.xdr, Networks.TESTNET);
  tx.sign(keypair);
  return tx.toXDR();
}

async function fixture(t) {
  const directory = await mkdtemp(join(tmpdir(), 'clockin-mobile-'));
  const database = join(directory, 'mobile.sqlite');
  let store = mobileStore(database);
  let time = Math.floor(Date.now() / 1000);
  let stage = 'draft';
  let seq = 0;
  let submits = 0;
  let failSubmit = false;
  let checkedPayout = false;
  const confirmed = new Set();
  const prepared = new Map();
  const preparedJobs = [];
  const chain = {
    async read() { return { stage, amountHeld: stage === 'created' ? 0n : 20_000_000n }; },
    async prepare(action, job, signer) {
      preparedJobs.push({ ...job });
      const tx = new TransactionBuilder(new Account(signer, String(++seq)), { networkPassphrase: Networks.TESTNET, fee: '100' })
        .addOperation(Operation.manageData({ name: 'clockin', value: action }))
        .setTimebounds(0, time + 60)
        .build();
      const hash = Buffer.from(tx.hash()).toString('hex');
      prepared.set(hash, action);
      return { hash, xdr: tx.toXDR(), fee: 100, expiresAt: time + 60 };
    },
    verifySignature: verifySignedTransaction,
    async submit() {
      submits++;
      if (failSubmit) {
        failSubmit = false;
        throw new Error('Connection dropped while the ledger accepted the envelope.');
      }
    },
    async status(hash) {
      if (!confirmed.has(hash)) return { status: 'pending', oldestLedgerAt: time - 3600, latestLedgerAt: time };
      stage = { create: 'created', fund: 'funded', deliver: 'delivered', approve: 'approved', release: 'released' }[prepared.get(hash)];
      return { status: 'confirmed', escrow: prepared.get(hash) === 'create' ? escrow : null };
    },
    async receipt(job) {
      return checkedPayout
        ? { status: 'verified', network: 'testnet', asset: 'USDC', hash: job.releaseHash, escrow, worker: worker.publicKey(), amountBaseUnits: '19940000' }
        : { status: 'unconfirmed' };
    },
  };
  let handler = mobileHandler({ audience, store, chain, now: () => time });
  const server = createServer((req, res) => handler(req, res));
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    store.close();
    await rm(directory, { recursive: true, force: true });
  });
  const origin = `http://127.0.0.1:${server.address().port}/mobile/v1`;
  const call = async (route, { token, ...options } = {}) => {
    const response = await fetch(origin + route, {
      method: options.body ? 'POST' : 'GET',
      headers: {
        ...(options.body ? { 'Content-Type': 'application/json' } : {}),
        ...(token ? { Authorization: 'Bearer ' + token } : {}),
      },
      body: options.body ? JSON.stringify(options.body) : undefined,
    });
    return { code: response.status, data: await response.json() };
  };
  async function login(wallet) {
    const address = wallet.publicKey();
    const challenge = await call('/auth/challenge', { body: { wallet: address } });
    assert.equal(challenge.code, 200);
    const session = await call('/auth/verify', {
      body: { wallet: address, nonce: challenge.data.nonce, signature: sign(wallet, challenge.data.message) },
    });
    assert.equal(session.code, 200);
    return session.data.token;
  }
  return {
    call, login,
    origin: new URL(origin).origin,
    confirm: (hash) => confirmed.add(hash),
    checkPayout: () => { checkedPayout = true; },
    advanceTime: (seconds) => { time += seconds; },
    loseSubmitResponse: () => { failSubmit = true; },
    submissions: () => submits,
    preparedJobs,
    restart() {
      store.close();
      store = mobileStore(database);
      handler = mobileHandler({ audience, store, chain, now: () => time });
    },
  };
}

async function runAction(api, id, action, token, wallet, extra = {}) {
  const prepared = await api.call('/prepare', { token, body: { id, action, ...extra } });
  assert.equal(prepared.code, 200, JSON.stringify(prepared.data));
  const { hash } = prepared.data;
  const sent = await api.call('/submit', { token, body: { hash, xdr: signedXdr(prepared.data, wallet) } });
  assert.equal(sent.code, 200, JSON.stringify(sent.data));
  assert.equal(sent.data.status, 'pending');
  api.confirm(hash);
  const status = await api.call('/tx?hash=' + hash, { token });
  assert.equal(status.code, 200, JSON.stringify(status.data));
  assert.equal(status.data.status, 'confirmed');
  return { hash, job: status.data.job };
}

test('both wallet roles can finish a job and payout stays unverified until verified', async (t) => {
  const api = await fixture(t);
  const token = await api.login(client);
  const workerToken = await api.login(worker);
  const strangerToken = await api.login(stranger);
  const id = 'clockin-' + randomUUID();
  const terms = { worker: worker.publicKey(), amount: '20000000' };
  const { data: challenge } = await api.call('/auth/challenge', { body: { wallet: worker.publicKey() } });
  const proof = { wallet: worker.publicKey(), nonce: challenge.nonce, signature: sign(worker, challenge.message) };
  const exchanges = await Promise.all([api.call('/auth/verify', { body: proof }), api.call('/auth/verify', { body: proof })]);
  assert.deepEqual(exchanges.map((response) => response.code).sort(), [200, 401]);
  const unauthenticated = await api.call('/prepare', { body: { id, action: 'create', ...terms } });
  assert.equal(unauthenticated.code, 401);
  const created = await runAction(api, id, 'create', token, client, terms);
  assert.equal(created.job.escrow, escrow);
  assert.equal(created.job.stage, 'created');
  assert.equal((await api.call('/job?ref=' + escrow, { token: strangerToken })).code, 404);
  const workerJob = await api.call('/job?ref=' + escrow, { token: workerToken });
  assert.equal(workerJob.data.client, client.publicKey());

  assert.equal((await api.call('/prepare', { token: workerToken, body: { id, action: 'fund' } })).code, 403);
  assert.equal((await runAction(api, id, 'fund', token, client)).job.stage, 'funded');
  assert.equal((await api.call('/prepare', { token, body: { id, action: 'fund' } })).data.code, 'wrong_stage');
  assert.equal((await api.call('/prepare', { token, body: { id, action: 'deliver' } })).code, 403);
  assert.equal((await runAction(api, id, 'deliver', workerToken, worker)).job.stage, 'delivered');
  assert.equal((await runAction(api, id, 'approve', token, client)).job.stage, 'approved');
  const released = await runAction(api, id, 'release', token, client);
  assert.equal(released.job.stage, 'released');
  assert.equal(released.job.payoutUnits, null);
  api.checkPayout();
  const payout = await api.call('/tx?hash=' + released.hash, { token: workerToken });
  assert.equal(payout.data.job.stage, 'paid');
  assert.equal(payout.data.job.payoutUnits, '19940000');
  assert.equal((await api.call('/prepare', { token, body: { id, action: 'release' } })).data.code, 'wrong_stage');
  api.restart();
  const restored = await api.call('/jobs', { token: await api.login(worker) });
  assert.deepEqual(restored.data, { jobs: [payout.data.job], next: null });
  const unrelated = await api.call('/jobs', { token: await api.login(stranger) });
  assert.deepEqual(unrelated.data, { jobs: [], next: null });
  assert.equal((await api.call('/jobs?after=invalid', { token: await api.login(client) })).code, 400);
});

test('private agreement is identical for both participants and survives a restart', async (t) => {
  const api = await fixture(t);
  let token = await api.login(client);
  let workerToken = await api.login(worker);
  const strangerToken = await api.login(stranger);
  const id = 'clockin-' + randomUUID();
  const agreement = { version: 1, title: 'Design a private logo', completionCriteria: 'Deliver SVG and PNG files.\nInclude two revisions.', dueDate: '2027-02-28' };
  const job = { id, worker: worker.publicKey(), amount: '20000000', agreement };
  assert.equal((await api.call('/job', { body: job })).code, 401);
  const created = await api.call('/job', { token, body: job });
  assert.equal(created.code, 200);
  const waiting = { ...agreement, acceptanceRequired: true, acceptedAt: null, acceptedBy: null };
  assert.deepEqual(created.data.agreement, waiting);
  assert.deepEqual((await api.call('/job', { token, body: job })).data, created.data);
  for (const field of ['title', 'completionCriteria', 'dueDate', 'version']) {
    const changed = { ...agreement, [field]: { title: 'Other work', completionCriteria: 'Different delivery', dueDate: null, version: 2 }[field] };
    assert.equal((await api.call('/job', { token, body: { ...job, agreement: changed } })).code, field === 'version' ? 400 : 409);
  }
  assert.equal((await api.call('/job', { token: workerToken, body: job })).code, 403);
  const hidden = await api.call('/job', { token: strangerToken, body: job });
  assert.equal(hidden.code, 404);
  assert.ok(!JSON.stringify(hidden.data).includes(agreement.title));
  const confirmed = await runAction(api, id, 'create', token, client, { worker: job.worker, amount: job.amount });
  assert.deepEqual(confirmed.job.agreement, waiting);
  assert.ok(!JSON.stringify(api.preparedJobs).includes(agreement.title));
  assert.ok(!JSON.stringify(api.preparedJobs).includes(agreement.completionCriteria));
  for (const reference of [id, escrow]) {
    const left = await api.call('/job?ref=' + reference, { token });
    const right = await api.call('/job?ref=' + reference, { token: workerToken });
    assert.deepEqual(right.data, left.data);
    assert.equal((await api.call('/job?ref=' + reference, { token: strangerToken })).code, 404);
    assert.equal((await api.call('/job?ref=' + reference)).code, 401);
  }
  assert.equal((await api.call('/tx?hash=' + confirmed.hash, { token: strangerToken })).code, 404);
  api.restart();
  token = await api.login(client);
  workerToken = await api.login(worker);
  const recovered = await api.call('/job?ref=' + escrow, { token: workerToken });
  assert.deepEqual(recovered.data.agreement, waiting);
  assert.deepEqual((await api.call('/job?ref=' + escrow, { token })).data, recovered.data);
  const fund = { id, action: 'fund' };
  assert.equal((await api.call('/prepare', { token, body: fund })).data.code, 'acceptance_required');
  const accept = { id, version: 1 };
  assert.equal((await api.call('/agreement/accept', { token, body: accept })).code, 403);
  assert.equal((await api.call('/agreement/accept', {
    token: workerToken, body: { ...accept, version: 2 },
  })).data.code, 'agreement_changed');
  const accepted = await api.call('/agreement/accept', { token: workerToken, body: accept });
  assert.equal(accepted.code, 200);
  assert.equal(accepted.data.agreement.acceptedBy, worker.publicKey());
  api.advanceTime(1);
  assert.deepEqual((await api.call('/agreement/accept', { token: workerToken, body: accept })).data, accepted.data);
  assert.equal((await api.call('/prepare', { token, body: fund })).code, 200);
  assert.equal(recovered.data.amount, job.amount);
});

test('agreement validation rejects invalid text and dates without creating a job', async (t) => {
  const api = await fixture(t);
  const token = await api.login(client);
  const id = 'clockin-' + randomUUID();
  const base = { version: 1, title: 'Title', completionCriteria: 'Deliver the work', dueDate: null };
  for (const agreement of [null, { ...base, version: 2 }, { ...base, title: ' ' },
    { ...base, title: 'x'.repeat(121) }, { ...base, title: 'two\nlines' },
    { ...base, completionCriteria: '' }, { ...base, completionCriteria: 'x'.repeat(4001) },
    { ...base, dueDate: '2027-02-29' }, { ...base, dueDate: '2028-02-30' },
    { ...base, dueDate: '2028-02-29T23:59:00Z' }, { ...base, dueDate: 123 }]) {
    const result = await api.call('/job', { token, body: { id, worker: worker.publicKey(), amount: '20000000', agreement } });
    assert.equal(result.code, 400);
    assert.equal(result.data.code, 'invalid_agreement');
    assert.equal((await api.call('/job?ref=' + id, { token })).code, 404);
  }
  const result = await api.call('/job', { token, body: { id, worker: worker.publicKey(), amount: '20000000',
    agreement: { ...base, title: ' Titre 日本語 ', completionCriteria: 'x'.repeat(4000), dueDate: '2028-02-29' } } });
  assert.equal(result.code, 200);
  assert.equal(result.data.agreement.title, 'Titre 日本語');
  assert.equal(result.data.agreement.completionCriteria.length, 4000);
});

test('pre-agreement databases retain amount-only jobs across repeated upgrades', async (t) => {
  const directory = await mkdtemp(join(tmpdir(), 'clockin-legacy-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const file = join(directory, 'legacy.sqlite');
  let store = mobileStore(file);
  const job = { id: 'clockin-' + randomUUID(), client: client.publicKey(), worker: worker.publicKey(), amount: '12345678' };
  store.createDraft(job);
  store.close();
  const old = new DatabaseSync(file);
  old.exec('DROP TABLE job_agreements');
  old.close();
  for (let restart = 0; restart < 2; restart++) {
    store = mobileStore(file);
    assert.equal(store.getJob(job.id).amount, job.amount);
    assert.equal(store.getAgreement(job.id), undefined);
    store.close();
  }
});

test('signature replay only resends the recorded envelope after loss of the first response', async (t) => {
  const api = await fixture(t);
  let token = await api.login(client);
  const id = 'clockin-' + randomUUID();
  const body = { id, action: 'create', worker: worker.publicKey(), amount: '20000000' };
  const prepared = await api.call('/prepare', { token, body });
  assert.equal(prepared.code, 200);
  const { hash } = prepared.data;
  const wrong = await api.call('/submit', { token, body: { hash, xdr: signedXdr(prepared.data, stranger) } });
  assert.equal(wrong.data.code, 'invalid_transaction');
  assert.equal(api.submissions(), 0);

  const signed = signedXdr(prepared.data, client);
  api.loseSubmitResponse();
  const uncertain = await api.call('/submit', { token, body: { hash, xdr: signed } });
  assert.equal(uncertain.code, 502);
  api.restart();
  token = await api.login(client);
  const retry = await api.call('/submit', { token, body: { hash, xdr: signed } });
  assert.equal(retry.data.status, 'pending');
  assert.equal(api.submissions(), 2);
  api.confirm(hash);
  const status = await api.call('/submit', { token, body: { hash, xdr: signed } });
  assert.equal(status.data.status, 'confirmed');
  assert.equal(status.data.job.escrow, escrow);
  assert.equal(api.submissions(), 2);
});

test('only a ledger-confirmed expiry permits preparing a new transaction', async (t) => {
  const api = await fixture(t);
  const token = await api.login(client);
  const id = 'clockin-' + randomUUID();
  const body = { id, action: 'create', worker: worker.publicKey(), amount: '20000000' };
  const first = await api.call('/prepare', { token, body });
  const same = await api.call('/prepare', { token, body });
  assert.equal(same.data.hash, first.data.hash);
  api.advanceTime(61);
  const expired = await api.call('/tx?hash=' + first.data.hash, { token });
  assert.equal(expired.data.status, 'expired');
  const second = await api.call('/prepare', { token, body });
  assert.equal(second.code, 200);
  assert.notEqual(second.data.hash, first.data.hash);
});

test('health and public invite expose no private job data and sign-in is limited', async (t) => {
  const api = await fixture(t);
  assert.deepEqual(await api.call('/../..' + '/health/live'), { code: 200, data: { status: 'ok' } });
  assert.deepEqual(await api.call('/../..' + '/health/ready'), { code: 200, data: { status: 'ready' } });
  const id = 'clockin-' + randomUUID();
  const invite = await fetch(api.origin + '/invite/' + id);
  assert.equal(invite.status, 200);
  assert.match(await invite.text(), new RegExp('clockin-stellar://invite/' + id));
  const invalid = await fetch(api.origin + '/invite/not-a-job');
  assert.equal(invalid.status, 401);
  for (let index = 0; index < 30; index++) {
    assert.equal((await api.call('/auth/challenge', { body: { wallet: client.publicKey() } })).code, 200);
  }
  assert.equal((await api.call('/auth/challenge', { body: { wallet: client.publicKey() } })).code, 429);
  api.advanceTime(60);
  assert.equal((await api.call('/auth/challenge', { body: { wallet: client.publicKey() } })).code, 200);
});
