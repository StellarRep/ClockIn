import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../database/app_database.dart';
import '../database/stellar_job_repository.dart';
import '../providers/app_providers.dart';
import 'stellar_job.dart';
import 'stellar_job_agreement.dart';
import 'stellar_mobile_api.dart';
import 'stellar_signing_request.dart';
import 'stellar_usdc_readiness.dart';
import 'stellar_wallet.dart';

final stellarJobRepositoryProvider = Provider<StellarJobRepository>(
  (ref) => StellarJobRepository(ref.watch(databaseProvider)),
);
final stellarJobsProvider = StreamProvider<List<StellarJobRecord>>(
  (ref) => ref.watch(stellarJobRepositoryProvider).watchAll(),
);
final stellarJobProvider = StreamProvider.family<StellarJobRecord?, String>(
  (ref, id) => ref.watch(stellarJobRepositoryProvider).watch(id),
);
final stellarAgreementProvider = FutureProvider.autoDispose
    .family<StellarJobAgreement?, ({String id, String wallet})>((
      ref,
      request,
    ) async {
      final repository = ref.watch(stellarJobRepositoryProvider);
      final api = ref.watch(stellarMobileApiProvider);
      final local = await repository.get(request.id);
      late StellarJobSnapshot job;
      try {
        job = await api.job(request.wallet, request.id);
      } on StellarApiException catch (error) {
        if (error.code == 'job_not_found' &&
            local?.stage == StellarJobStage.draft) {
          return null;
        }
        rethrow;
      }
      if (job.id != request.id ||
          local == null ||
          job.client != local.client ||
          job.worker != local.worker ||
          job.amountUnits != local.amountUnits) {
        throw const FormatException(
          'The shared agreement does not match this job.',
        );
      }
      return job.agreement;
    });
final stellarJobFlowProvider = Provider<StellarJobFlow>((ref) {
  final wallet = ref.watch(stellarWalletProvider);
  return StellarJobFlow(
    repository: ref.watch(stellarJobRepositoryProvider),
    api: ref.watch(stellarMobileApiProvider),
    readiness: ref.watch(stellarUsdcReadinessProvider),
    activeWallet: () => wallet.address,
    signXdr: (xdr, address) => wallet.signTransaction(xdr, address: address),
  );
});

class StellarReadinessBlocked implements Exception {
  const StellarReadinessBlocked(this.result);

  final StellarUsdcReadiness result;
}

class StellarJobFlow {
  StellarJobFlow({
    required this._repository,
    required this._api,
    required this._readiness,
    required this._activeWallet,
    required this._signXdr,
  });

  final StellarJobRepository _repository;
  final StellarMobileApi _api;
  final StellarUsdcReadinessService _readiness;
  final String? Function() _activeWallet;
  final Future<String> Function(String, String) _signXdr;
  final _busyJobs = <String>{};

  Future<String> createAgreementJob({
    required String id,
    required String worker,
    required BigInt amountUnits,
    required StellarJobAgreement agreement,
  }) async {
    final wallet = _wallet();
    final snapshot = await _api.createJob(
      wallet: wallet,
      id: id,
      worker: worker,
      amountUnits: amountUnits,
      agreement: agreement,
    );
    if (_wallet() != wallet ||
        snapshot.id != id ||
        snapshot.client != wallet ||
        snapshot.worker != worker ||
        snapshot.amountUnits != amountUnits ||
        snapshot.stage != StellarJobStage.draft ||
        snapshot.agreement == null ||
        snapshot.agreement!.title != agreement.title ||
        snapshot.agreement!.completionCriteria !=
            agreement.completionCriteria ||
        snapshot.agreement!.dueDate != agreement.dueDate) {
      throw const FormatException(
        'The saved agreement does not match the proposed job.',
      );
    }
    await _repository.saveSnapshot(snapshot);
    return id;
  }

  Future<String?> restoreJobs(String wallet, {String? after}) async {
    if (_wallet() != wallet) {
      throw const StellarWalletException(
        'Connect the wallet that owns these jobs.',
      );
    }
    final page = await _api.listJobs(wallet, after: after);
    if (_wallet() != wallet) {
      throw const StellarWalletException(
        'The active Stellar wallet changed. Try again.',
      );
    }
    for (final job in page.jobs) {
      await _repository.saveSnapshot(job);
    }
    return page.next;
  }

  Future<String> openEscrow(String escrow) async {
    final reference = escrow.trim();
    final isJob = isStellarJobId(reference);
    if (!isJob && !isStellarContractId(reference)) {
      throw const FormatException(
        'Enter the ClockIn job reference or Stellar escrow address shared by the client.',
      );
    }
    final job = await _api.job(_wallet(), reference);
    if (isJob ? job.id != reference : job.escrowAddress != reference) {
      throw const FormatException(
        'The server returned a different Stellar escrow.',
      );
    }
    await _repository.saveSnapshot(job);
    return job.id;
  }

  Future<void> act(
    String id,
    StellarJobAction action, {
    Future<bool> Function(BigInt feeStroops)? confirmFee,
  }) => _serialized(id, () async {
    final job = await _job(id);
    final address = _wallet(job);
    if (job.pendingHash != null) {
      await _recover(job, address, retry: true);
      return;
    }
    if (job.stage != action.requiredStage ||
        address != (action.workerSigns ? job.worker : job.client)) {
      throw const StellarWalletException(
        'Connect the wallet assigned to the next step on this job.',
      );
    }
    final prepared = await _api.prepare(
      wallet: address,
      jobId: job.id,
      action: action,
      worker: job.worker,
      amountUnits: job.amountUnits,
    );
    if (action == StellarJobAction.create || action == StellarJobAction.fund) {
      final result = await _readiness.check(
        clientAddress: job.client,
        workerAddress: job.worker,
        fundingUsdcUnits: job.amountUnits,
        clientFeeStroops: prepared.feeStroops,
      );
      if (!result.passesPreflight) throw StellarReadinessBlocked(result);
    }
    if (confirmFee != null) {
      final expiry = prepared.expiresAt;
      if (expiry == null) {
        throw const StellarApiException(
          'quote_unavailable',
          'The funding quote is unavailable. Check status before trying again.',
        );
      }
      if (!await confirmFee(prepared.feeStroops)) return;
      if (DateTime.now().millisecondsSinceEpoch ~/ 1000 >= expiry) {
        throw const StellarApiException(
          'transaction_expired',
          'This fee quote expired. Check status before signing again.',
        );
      }
    }
    if (_wallet(job) != address) {
      throw const StellarWalletException(
        'The active Stellar wallet changed. Try again.',
      );
    }
    final signed = await _signXdr(prepared.xdr, address);
    final saved = await _repository.savePending(
      id: id,
      action: action,
      hash: prepared.hash,
      signedXdr: signed,
    );
    if (!saved) {
      throw const StellarApiException(
        'transaction_pending',
        'The job changed while signing. Check its current status.',
      );
    }
    var outcome = await _api.submit(address, prepared.hash, signed);
    await _apply(id, prepared.hash, outcome);
    for (
      var check = 0;
      check < 3 && outcome.status == StellarTransactionStatus.pending;
      check++
    ) {
      await Future<void>.delayed(const Duration(seconds: 2));
      outcome = await _api.status(address, prepared.hash);
      await _apply(id, prepared.hash, outcome);
    }
  });

  Future<void> refresh(
    String id, {
    bool retrySigned = false,
  }) => _serialized(id, () async {
    final job = await _job(id);
    final wallet = _wallet(job);
    if (job.pendingHash != null) {
      await _recover(job, wallet, retry: retrySigned);
      return;
    }
    late StellarJobSnapshot snapshot;
    try {
      snapshot = await _api.job(wallet, id);
    } on StellarApiException catch (error) {
      if (job.stage == StellarJobStage.draft && error.code == 'job_not_found') {
        return;
      }
      rethrow;
    }
    if (snapshot.id != id) {
      throw const FormatException(
        'The server returned a different Stellar job.',
      );
    }
    await _repository.saveSnapshot(snapshot);
    final hash =
        snapshot.pending?.hash ??
        (snapshot.stage == StellarJobStage.released
            ? snapshot.transactionHashes[StellarJobAction.release]
            : null);
    if (hash != null) await _apply(id, hash, await _api.status(wallet, hash));
  });

  Future<void> _recover(
    StellarJobRecord job,
    String address, {
    required bool retry,
  }) async {
    final hash = job.pendingHash!;
    var outcome = await _api.status(address, hash);
    final action = job.pendingAction;
    final walletThatSigned = action?.workerSigns == true
        ? job.worker
        : job.client;
    if (outcome.status == StellarTransactionStatus.pending &&
        retry &&
        action != null &&
        address == walletThatSigned &&
        job.pendingSignedXdr != null) {
      outcome = await _api.submit(address, hash, job.pendingSignedXdr!);
    }
    await _apply(job.id, hash, outcome);
  }

  Future<void> _apply(
    String id,
    String hash,
    StellarActionResult outcome,
  ) async {
    if (outcome.job.id != id) {
      throw const FormatException(
        'The server returned a different Stellar job.',
      );
    }
    await _repository.saveSnapshot(outcome.job);
    if (outcome.status == StellarTransactionStatus.pending) return;
    await _repository.clearPending(id, hash);
    if (outcome.status == StellarTransactionStatus.failed) {
      throw const StellarApiException(
        'transaction_failed',
        'Stellar rejected this transaction. You can sign a new one.',
      );
    }
    if (outcome.status == StellarTransactionStatus.expired) {
      throw const StellarApiException(
        'transaction_expired',
        'The Stellar transaction expired. You can sign a new one.',
      );
    }
  }

  Future<StellarJobRecord> _job(String id) async =>
      await _repository.get(id) ??
      (throw const StellarApiException(
        'job_not_found',
        'This Stellar job is unavailable.',
      ));

  String _wallet([StellarJobRecord? job]) {
    final wallet = _activeWallet();
    if (wallet == null ||
        (job != null && wallet != job.client && wallet != job.worker)) {
      throw const StellarWalletException(
        'Connect a Stellar Testnet wallet assigned to this job.',
      );
    }
    return wallet;
  }

  Future<void> _serialized(String id, Future<void> Function() run) async {
    if (!_busyJobs.add(id)) {
      throw const StellarApiException(
        'transaction_pending',
        'An action is already running for this job.',
      );
    }
    try {
      await run();
    } finally {
      _busyJobs.remove(id);
    }
  }
}
