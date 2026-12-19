import { DatabaseSync } from 'node:sqlite';

export const actions = Object.freeze({
  create: { before: 'draft', after: 'created', signer: 'client', column: 'createHash' },
  fund: { before: 'created', after: 'funded', signer: 'client', column: 'fundHash' },
  deliver: { before: 'funded', after: 'delivered', signer: 'worker', column: 'deliverHash' },
  approve: { before: 'delivered', after: 'approved', signer: 'client', column: 'approveHash' },
  release: { before: 'approved', after: 'released', signer: 'client', column: 'releaseHash' },
});

export function mobileStore(filename) {
  const db = new DatabaseSync(filename);
  db.exec(`
    PRAGMA foreign_keys = ON;
    PRAGMA busy_timeout = 5000;
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS jobs (
      id TEXT PRIMARY KEY, client TEXT NOT NULL, worker TEXT NOT NULL,
      amount TEXT NOT NULL, escrow TEXT UNIQUE, stage TEXT NOT NULL DEFAULT 'draft',
      createHash TEXT, fundHash TEXT, deliverHash TEXT, approveHash TEXT, releaseHash TEXT,
      payoutUnits TEXT
    ) STRICT;
    CREATE TABLE IF NOT EXISTS job_agreements (
      jobId TEXT PRIMARY KEY REFERENCES jobs(id), version INTEGER NOT NULL CHECK (version = 1),
      title TEXT NOT NULL, completionCriteria TEXT NOT NULL, dueDate TEXT
    ) STRICT;
    CREATE TABLE IF NOT EXISTS agreement_acceptance (
      jobId TEXT PRIMARY KEY REFERENCES job_agreements(jobId),
      version INTEGER NOT NULL, acceptedBy TEXT, acceptedAt INTEGER
    ) STRICT;
    CREATE TABLE IF NOT EXISTS attempts (
      hash TEXT PRIMARY KEY, jobId TEXT NOT NULL REFERENCES jobs(id),
      action TEXT NOT NULL, signer TEXT NOT NULL, unsignedXdr TEXT NOT NULL,
      fee INTEGER NOT NULL, expiresAt INTEGER NOT NULL, preparedAt INTEGER NOT NULL,
      signedXdr TEXT, state TEXT NOT NULL DEFAULT 'pending'
    ) STRICT;
    CREATE UNIQUE INDEX IF NOT EXISTS one_pending_per_job
      ON attempts(jobId) WHERE state = 'pending';
    CREATE UNIQUE INDEX IF NOT EXISTS one_pending_per_wallet
      ON attempts(signer) WHERE state = 'pending';
  `);

  function atomic(update) {
    db.exec('BEGIN IMMEDIATE');
    try {
      const value = update();
      db.exec('COMMIT');
      return value;
    } catch (error) {
      db.exec('ROLLBACK');
      throw error;
    }
  }

  const byId = db.prepare('SELECT * FROM jobs WHERE id = ?');
  const byParticipant = db.prepare(`
    SELECT * FROM jobs
    WHERE id > ? AND (client = ? OR worker = ?)
    ORDER BY id LIMIT 26
  `);
  const byEscrow = db.prepare('SELECT * FROM jobs WHERE escrow = ?');
  const byHash = db.prepare('SELECT * FROM attempts WHERE hash = ?');
  const pending = db.prepare("SELECT * FROM attempts WHERE jobId = ? AND state = 'pending'");
  const pendingForSigner = db.prepare("SELECT * FROM attempts WHERE signer = ? AND state = 'pending'");
  const create = db.prepare('INSERT OR IGNORE INTO jobs (id, client, worker, amount) VALUES (?, ?, ?, ?)');
  const agreementByJob = db.prepare('SELECT version, title, completionCriteria, dueDate FROM job_agreements WHERE jobId = ?');
  const createAgreement = db.prepare('INSERT INTO job_agreements (jobId, version, title, completionCriteria, dueDate) VALUES (?, ?, ?, ?, ?)');
  const acceptanceByJob = db.prepare(
    'SELECT version, acceptedBy, acceptedAt FROM agreement_acceptance WHERE jobId = ?');
  const requireAcceptance = db.prepare('INSERT INTO agreement_acceptance (jobId, version) VALUES (?, ?)');
  const accept = db.prepare(`
    UPDATE agreement_acceptance SET acceptedBy = ?, acceptedAt = ?
    WHERE jobId = ? AND version = ? AND acceptedAt IS NULL
  `);
  const reserve = db.prepare(`
    INSERT INTO attempts (hash, jobId, action, signer, unsignedXdr, fee, expiresAt, preparedAt)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
  `);

  return {
    close: () => db.close(),
    isReadable() {
      try {
        db.prepare('SELECT id FROM jobs LIMIT 1').get();
        return true;
      } catch {
        return false;
      }
    },
    getJob: (id) => byId.get(id),
    listJobs: (wallet, after) => byParticipant.all(after, wallet, wallet),
    getJobByEscrow: (escrow) => byEscrow.get(escrow),
    getAgreement(id) {
      const agreement = agreementByJob.get(id);
      if (!agreement) return undefined;
      const acceptance = acceptanceByJob.get(id);
      return { ...agreement, acceptanceRequired: !!acceptance,
        acceptedBy: acceptance?.acceptedBy ?? null, acceptedAt: acceptance?.acceptedAt ?? null };
    },
    acceptAgreement(id, version, worker, time) {
      accept.run(worker, time, id, version);
      return acceptanceByJob.get(id);
    },
    getAttempt: (hash) => byHash.get(hash),
    pending: (id) => pending.get(id),
    pendingForSigner: (wallet) => pendingForSigner.get(wallet),

    createDraft({ id, client, worker, amount, agreement }) {
      return atomic(() => {
        const result = create.run(id, client, worker, amount);
        if (result.changes === 1 && agreement) {
          createAgreement.run(id, agreement.version, agreement.title, agreement.completionCriteria, agreement.dueDate);
          requireAcceptance.run(id, agreement.version);
        }
        return byId.get(id);
      });
    },

    reserveAttempt({ hash, jobId, action, signer, xdr, fee, expiresAt, preparedAt }) {
      return atomic(() => {
        const job = byId.get(jobId);
        if (job?.stage !== actions[action].before) return null;
        const other = pending.get(jobId) ?? pendingForSigner.get(signer);
        if (other) return other;
        // An expired or failed envelope with the same hash must never be
        // signed again. A new attempt needs a new eligible envelope.
        if (byHash.get(hash)) return null;
        reserve.run(hash, jobId, action, signer, xdr, fee, expiresAt, preparedAt);
        return byHash.get(hash);
      });
    },

    saveSignature(hash, signedXdr) {
      db.prepare("UPDATE attempts SET signedXdr = ? WHERE hash = ? AND state = 'pending' AND signedXdr IS NULL")
        .run(signedXdr, hash);
      return byHash.get(hash);
    },

    finish(hash, state, escrow) {
      return atomic(() => {
        const attempt = byHash.get(hash);
        if (attempt?.state !== 'pending') return attempt;
        if (state === 'confirmed') {
          const step = actions[attempt.action];
          const result = db.prepare(`
            UPDATE jobs SET stage = ?, ${step.column} = ?, escrow = COALESCE(?, escrow)
            WHERE id = ? AND stage = ?
          `).run(step.after, hash, escrow ?? null, attempt.jobId, step.before);
          if (result.changes !== 1) throw new Error('Stellar job changed during confirmation.');
        }
        db.prepare('UPDATE attempts SET state = ?, signedXdr = NULL WHERE hash = ?').run(state, hash);
        return byHash.get(hash);
      });
    },

    recordPayout(id, hash, payoutUnits) {
      db.prepare(`
        UPDATE jobs SET stage = 'paid', payoutUnits = ?
        WHERE id = ? AND stage = 'released' AND releaseHash = ?
      `).run(payoutUnits, id, hash);
      return byId.get(id);
    },
  };
}
