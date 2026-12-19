import { readFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { pathToFileURL } from 'node:url';
import { StrKey } from '@stellar/stellar-sdk';
import { stellarMobileChain } from './mobile-chain.mjs';
import { actions, mobileStore } from './mobile-store.mjs';
import { isHash, usdcIssuer } from './testnet.mjs';
import { MobileApiError, walletAuth } from './wallet-auth.mjs';
import { validateAgreement } from './mobile-agreement.mjs';

const idPattern = /^clockin-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const path = '/mobile/v1';
const defaultNow = () => Math.floor(Date.now() / 1000);

function json(response, status, data) {
  response.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff',
  });
  response.end(JSON.stringify(data));
}

async function body(request) {
  if (request.headers['content-type']?.split(';')[0] !== 'application/json') {
    throw new MobileApiError(415, 'invalid_request', 'Send application/json.');
  }
  let size = 0;
  const chunks = [];
  for await (const chunk of request) {
    size += chunk.length;
    if (size > 280_000) throw new MobileApiError(413, 'invalid_request', 'The request is too large.');
    chunks.push(chunk);
  }
  try {
    const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    if (value && typeof value === 'object' && !Array.isArray(value)) return value;
  } catch {
    // Use the same response for invalid JSON and a non-object body.
  }
  throw new MobileApiError(400, 'invalid_request', 'Send a JSON object.');
}

function participant(job, wallet) {
  if (!job || (wallet !== job.client && wallet !== job.worker)) {
    throw new MobileApiError(404, 'job_not_found', 'No Stellar job was found for this wallet.');
  }
  return job;
}

function validContract(value) {
  return typeof value === 'string' && StrKey.isValidContract(value);
}

function validatePaymentTerms(worker, amount, client) {
  if (typeof worker !== 'string' || !StrKey.isValidEd25519PublicKey(worker) || worker === client ||
      typeof amount !== 'string' || !/^[1-9][0-9]{0,15}$/.test(amount) || BigInt(amount) > BigInt(Number.MAX_SAFE_INTEGER)) {
    throw new MobileApiError(400, 'invalid_job', 'Use a separate worker wallet and enter a valid USDC amount.');
  }
}

export function mobileHandler({ audience, store, chain, now = defaultNow, log = () => {} }) {
  const auth = walletAuth({ audience, now });
  const preparing = new Set();
  const requests = new Map();
  let windowEnd = 0;
  let total = 0;

  function limit(request, authentication) {
    const time = now();
    if (time >= windowEnd) {
      requests.clear();
      total = 0;
      windowEnd = time + 60;
    }
    const source = request.socket.remoteAddress;
    const key = `${source}:${authentication}`;
    const used = requests.get(key) ?? 0;
    if (total >= 600 || used >= (authentication ? 30 : 120)) {
      throw new MobileApiError(429, 'try_later', 'Too many requests. Try again in a minute.');
    }
    total++;
    requests.set(key, used + 1);
  }

  function view(job) {
    const active = store.pending(job.id);
    return {
      ...job, network: 'testnet', asset: 'USDC', issuer: usdcIssuer,
      agreement: store.getAgreement(job.id) ?? null,
      pending: active ? { hash: active.hash, action: active.action, signer: active.signer, expiresAt: active.expiresAt } : null,
    };
  }

  function transactionView(attempt) {
    return { status: attempt.state, hash: attempt.hash, job: view(store.getJob(attempt.jobId)) };
  }

  function getAttempt(hash, wallet) {
    if (!isHash(hash)) throw new MobileApiError(400, 'invalid_transaction', 'Enter a valid Stellar transaction hash.');
    const attempt = store.getAttempt(hash);
    participant(attempt && store.getJob(attempt.jobId), wallet);
    return attempt;
  }

  async function verifyPayout(job) {
    if (job.stage !== 'released') return;
    const receipt = await chain.receipt(job);
    if (receipt.status === 'verified' && receipt.hash === job.releaseHash &&
        receipt.escrow === job.escrow && receipt.worker === job.worker &&
        receipt.network === 'testnet' && receipt.asset === 'USDC' &&
        /^[1-9][0-9]*$/.test(receipt.amountBaseUnits) && BigInt(receipt.amountBaseUnits) <= BigInt(job.amount)) {
      store.recordPayout(job.id, job.releaseHash, receipt.amountBaseUnits);
    }
  }

  async function reconcile(attempt) {
    let row = attempt;
    if (row.state === 'pending') {
      const ledger = await chain.status(row.hash);
      if (ledger.status === 'confirmed') {
        if (row.action === 'create') {
          if (!validContract(ledger.escrow)) throw new Error('The create transaction did not confirm an escrow.');
          await chain.read({ ...store.getJob(row.jobId), escrow: ledger.escrow });
        }
        row = store.finish(row.hash, 'confirmed', row.action === 'create' ? ledger.escrow : null);
      } else if (ledger.status === 'failed') {
        row = store.finish(row.hash, 'failed');
      } else if (ledger.status === 'pending' &&
          ledger.oldestLedgerAt > 0 && ledger.oldestLedgerAt <= row.preparedAt &&
          ledger.latestLedgerAt > row.expiresAt) {
        // The RPC history must cover every possible inclusion ledger before
        // a missing hash can safely be replaced with a new transaction.
        row = store.finish(row.hash, 'expired');
      }
    }
    if (row.state === 'confirmed' && row.action === 'release') {
      await verifyPayout(store.getJob(row.jobId));
    }
    return transactionView(row);
  }

  async function assertStage(job, action) {
    if (action === 'create') return;
    const onchain = await chain.read(job);
    if (onchain.stage !== actions[action].before ||
        (action === 'fund' ? onchain.amountHeld !== 0n : onchain.amountHeld < BigInt(job.amount))) {
      throw new MobileApiError(409, 'escrow_changed', 'The Stellar escrow balance or status changed. Check the job before proceeding.');
    }
  }

  function preparedView(attempt) {
    return {
      xdr: attempt.unsignedXdr, hash: attempt.hash, action: attempt.action,
      expiresAt: attempt.expiresAt, feeStroops: attempt.fee,
    };
  }

  function createJob(data, wallet) {
    const { id, worker, amount } = data;
    if (typeof id !== 'string' || !idPattern.test(id)) {
      throw new MobileApiError(400, 'invalid_job', 'Provide a ClockIn job reference.');
    }
    const existing = store.getJob(id);
    if (existing) {
      participant(existing, wallet);
      if (existing.client !== wallet) {
        throw new MobileApiError(403, 'wrong_role', 'Only the client can create the agreement.');
      }
    }
    validatePaymentTerms(worker, amount, wallet);
    const agreement = validateAgreement(data.agreement);
    const job = store.createDraft({ id, client: wallet, worker, amount, agreement });
    const saved = store.getAgreement(id);
    if (job.client !== wallet || job.worker !== worker || job.amount !== amount || !saved ||
        saved.version !== agreement.version || saved.title !== agreement.title ||
        saved.completionCriteria !== agreement.completionCriteria || saved.dueDate !== agreement.dueDate) {
      throw new MobileApiError(409, 'job_changed', 'This job reference already has different agreement terms.');
    }
    return view(job);
  }

  function acceptAgreement({ id, version }, wallet) {
    const job = participant(store.getJob(typeof id === 'string' ? id : ''), wallet);
    if (job.worker !== wallet) {
      throw new MobileApiError(403, 'wrong_role', 'Only the assigned worker can accept this agreement.');
    }
    const terms = store.getAgreement(job.id);
    if (!terms?.acceptanceRequired || terms.version !== version) {
      throw new MobileApiError(409, 'agreement_changed', 'Refresh the agreement before accepting.');
    }
    store.acceptAgreement(job.id, version, wallet, now());
    return view(job);
  }

  function requireAccepted(job, action) {
    if (action !== 'fund') return;
    const terms = store.getAgreement(job.id);
    if (terms?.acceptanceRequired && terms.acceptedBy !== job.worker) {
      throw new MobileApiError(409, 'acceptance_required', 'The worker must accept the agreement before funding.');
    }
  }

  async function prepare(data, wallet) {
    const { action, id } = data;
    if (typeof id !== 'string' || !idPattern.test(id) || !Object.hasOwn(actions, action)) {
      throw new MobileApiError(400, 'invalid_request', 'Provide a ClockIn job and escrow action.');
    }
    if (data.signer !== undefined && data.signer !== wallet) {
      throw new MobileApiError(403, 'wallet_mismatch', 'The signed-in wallet does not match this request.');
    }
    const step = actions[action];
    let job = store.getJob(id);
    if (action === 'create') {
      const { worker, amount } = data;
      validatePaymentTerms(worker, amount, wallet);
      job = store.createDraft({ id, client: wallet, worker, amount });
      if (job.worker !== worker || job.amount !== amount) {
        throw new MobileApiError(409, 'job_changed', 'This job reference already has different payment terms.');
      }
    }
    participant(job, wallet);
    if (job[step.signer] !== wallet) {
      throw new MobileApiError(403, 'wrong_role', 'Connect the wallet assigned to this escrow action.');
    }
    requireAccepted(job, action);
    if (job.stage !== step.before) {
      throw new MobileApiError(409, 'wrong_stage', 'Refresh the job to see its next available action.');
    }
    if (preparing.has(wallet)) {
      throw new MobileApiError(409, 'transaction_pending', 'A Stellar action is already being prepared for this wallet.');
    }
    preparing.add(wallet);
    try {
      let active = store.pending(id) ?? store.pendingForSigner(wallet);
      if (active && (active.signedXdr || active.expiresAt <= now())) {
        await reconcile(active);
        active = store.pending(id) ?? store.pendingForSigner(wallet);
      }
      if (active) {
        if (active.jobId === id && active.action === action && active.signer === wallet &&
            !active.signedXdr && active.expiresAt > now()) return preparedView(active);
        throw new MobileApiError(409, 'transaction_pending', 'Check the existing Stellar transaction before signing again.');
      }
      job = store.getJob(id);
      if (job.stage !== step.before) {
        throw new MobileApiError(409, 'wrong_stage', 'The last Stellar transaction already confirmed. Refresh this job.');
      }
      await assertStage(job, action);
      const preparedAt = now();
      const transaction = await chain.prepare(action, job, wallet);
      if (!isHash(transaction.hash) || !Number.isSafeInteger(transaction.expiresAt) || transaction.expiresAt <= now()) {
        throw new Error('The provider did not return an unexpired transaction.');
      }
      const attempt = store.reserveAttempt({ ...transaction, jobId: id, action, signer: wallet, preparedAt });
      if (!attempt || attempt.jobId !== id || attempt.action !== action || attempt.signer !== wallet ||
          attempt.signedXdr || attempt.expiresAt <= now()) {
        throw new MobileApiError(409, 'transaction_pending', 'Refresh the job before preparing another transaction.');
      }
      return preparedView(attempt);
    } finally {
      preparing.delete(wallet);
    }
  }

  async function submit({ hash, xdr }, wallet) {
    let attempt = getAttempt(hash, wallet);
    if (attempt.signer !== wallet) {
      throw new MobileApiError(403, 'wrong_role', 'Only the wallet that prepared this transaction can submit it.');
    }
    requireAccepted(store.getJob(attempt.jobId), attempt.action);
    chain.verifySignature(xdr, attempt);
    if (attempt.state !== 'pending' || attempt.expiresAt <= now() || attempt.signedXdr) {
      const latest = await reconcile(attempt);
      if (latest.status !== 'pending' || attempt.expiresAt <= now()) return latest;
      attempt = store.getAttempt(hash);
    }
    await assertStage(store.getJob(attempt.jobId), attempt.action);
    const saved = store.saveSignature(hash, xdr);
    if (saved.state !== 'pending') return transactionView(saved);
    if (saved.signedXdr !== xdr) {
      throw new MobileApiError(409, 'transaction_pending', 'Retry the original signed Stellar transaction.');
    }
    await chain.submit(hash, saved.signedXdr);
    return transactionView(store.getAttempt(hash));
  }

  return async (request, response) => {
    try {
      const url = new URL(request.url, audience);
      const method = request.method;
      if (method === 'GET' && url.pathname === '/health/live') {
        return json(response, 200, { status: 'ok' });
      }
      if (method === 'GET' && url.pathname === '/health/ready') {
        const ready = store.isReadable();
        return json(response, ready ? 200 : 503, { status: ready ? 'ready' : 'unavailable' });
      }
      const authentication = url.pathname.startsWith(`${path}/auth/`);
      limit(request, authentication);
      const invite = url.pathname.match(/^\/invite\/(clockin-[0-9a-f-]+)$/);
      if (method === 'GET' && invite && idPattern.test(invite[1])) {
        const id = invite[1];
        response.writeHead(200, {
          'Content-Type': 'text/html; charset=utf-8',
          'Cache-Control': 'no-store',
          'Content-Security-Policy': "default-src 'none'; base-uri 'none'; frame-ancestors 'none'",
          'Referrer-Policy': 'no-referrer',
        });
        response.end(`<!doctype html><html lang="en"><meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>ClockIn Stellar Testnet invite</title><main><h1>Open your ClockIn job</h1>
          <p><a href="clockin-stellar://invite/${id}">Open in ClockIn for Android</a></p>
          <p>If ClockIn is unavailable, install the
          <a href="https://github.com/StellarRep/ClockIn/releases">Testnet build</a>
          and paste this reference in Stellar jobs.</p><p><code>${id}</code></p></main></html>`);
        return;
      }
      if (method === 'POST' && url.pathname === `${path}/auth/challenge`) {
        return json(response, 200, auth.challenge((await body(request)).wallet));
      }
      if (method === 'POST' && url.pathname === `${path}/auth/verify`) {
        return json(response, 200, auth.exchange(await body(request)));
      }
      const wallet = auth.walletFor(request.headers.authorization);
      switch (`${method} ${url.pathname}`) {
        case `POST ${path}/job`:
          return json(response, 200, createJob(await body(request), wallet));
        case `POST ${path}/agreement/accept`:
          return json(response, 200, acceptAgreement(await body(request), wallet));
        case `POST ${path}/prepare`:
          return json(response, 200, await prepare(await body(request), wallet));
        case `POST ${path}/submit`:
          return json(response, 200, await submit(await body(request), wallet));
        case `GET ${path}/tx`:
          return json(response, 200, await reconcile(getAttempt(url.searchParams.get('hash'), wallet)));
        case `GET ${path}/jobs`: {
          const after = url.searchParams.get('after') ?? '';
          if (after && !idPattern.test(after)) {
            throw new MobileApiError(400, 'invalid_cursor', 'Reload the list of Stellar jobs.');
          }
          const rows = store.listJobs(wallet, after);
          const jobs = rows.slice(0, 25).map(view);
          return json(response, 200, { jobs, next: rows.length > 25 ? jobs.at(-1).id : null });
        }
        case `GET ${path}/job`: {
          const ref = url.searchParams.get('ref');
          const job = ref && (validContract(ref) ? store.getJobByEscrow(ref) : store.getJob(ref));
          return json(response, 200, view(participant(job, wallet)));
        }
        default:
          return json(response, 404, { code: 'not_found', error: 'This mobile API route does not exist.' });
      }
    } catch (error) {
      if (error instanceof MobileApiError) {
        return json(response, error.status, { code: error.code, error: error.message });
      }
      log('stellar_request_failed');
      return json(response, 502, { code: 'stellar_unavailable', error: 'Stellar Testnet could not complete the request. Check the job before retrying.' });
    }
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {
    CLOCKIN_TRUSTLESS_WORK_API_KEY: apiKey,
    CLOCKIN_STELLAR_FACTORY: factory,
    CLOCKIN_MOBILE_ORIGIN: audience,
    CLOCKIN_MOBILE_DB: database,
    CLOCKIN_MOBILE_TLS_KEY: keyFile,
    CLOCKIN_MOBILE_TLS_CERT: certFile,
    CLOCKIN_MOBILE_PORT: port = '8443',
    CLOCKIN_MOBILE_BIND: bind = '127.0.0.1',
  } = process.env;
  if (!apiKey?.trim() || !validContract(factory) || !audience || !database || !keyFile || !certFile) {
    throw new Error('Configure the mobile origin, database, TLS files, Testnet factory, and Trustless Work key.');
  }
  const store = mobileStore(database);
  const handler = mobileHandler({
    audience, store, chain: stellarMobileChain({ apiKey: apiKey.trim(), factory }),
    log: (event) => console.error(event),
  });
  const server = createServer({ key: readFileSync(keyFile), cert: readFileSync(certFile), minVersion: 'TLSv1.2' }, handler);
  server.requestTimeout = 30_000;
  server.headersTimeout = 10_000;
  server.listen(Number(port), bind, () => console.log(`ClockIn Stellar Testnet API listening on port ${server.address().port}`));
}
