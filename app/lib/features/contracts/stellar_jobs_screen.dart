import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/database/app_database.dart';
import '../../core/stellar/stellar_job.dart';
import '../../core/stellar/stellar_job_agreement.dart';
import '../../core/stellar/stellar_job_flow.dart';
import '../../core/stellar/stellar_mobile_api.dart';
import '../../core/stellar/stellar_signing_request.dart';
import '../../core/stellar/stellar_usdc_readiness.dart';
import '../../core/stellar/stellar_wallet.dart';

String _message(Object error) => switch (error) {
  StellarApiException(:final message) ||
  StellarWalletException(:final message) => message,
  StellarReadinessBlocked(:final result) => _guidance(result),
  FormatException(:final message) => message,
  _ =>
    'ClockIn could not update this Stellar job. Check its status before retrying.',
};

String _guidance(StellarUsdcReadiness readiness) => [
  ...readiness.client.issues.map((issue) => 'Client wallet. ${issue.guidance}'),
  ...readiness.worker.issues.map((issue) => 'Worker wallet. ${issue.guidance}'),
].join('\n');

const _androidShare = MethodChannel('com.clockin.clockin/device');

Uri _transactionLink(String hash) =>
    Uri.https('stellar.expert', '/explorer/testnet/tx/$hash');

Future<void> _openTransaction(BuildContext context, String hash) async {
  final opened = await launchUrl(
    _transactionLink(hash),
    mode: LaunchMode.externalApplication,
  );
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Could not open the Stellar explorer.')),
    );
  }
}

class StellarJobCreateScreen extends ConsumerStatefulWidget {
  const StellarJobCreateScreen({super.key});

  @override
  ConsumerState<StellarJobCreateScreen> createState() =>
      _StellarJobCreateScreenState();
}

class _StellarJobCreateScreenState
    extends ConsumerState<StellarJobCreateScreen> {
  final _worker = TextEditingController();
  final _amount = TextEditingController();
  final _title = TextEditingController();
  final _criteria = TextEditingController();
  final _dueDate = TextEditingController();
  final _id = newStellarJobId();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _worker.dispose();
    _amount.dispose();
    _title.dispose();
    _criteria.dispose();
    _dueDate.dispose();
    super.dispose();
  }

  Future<void> _create(StellarWallet wallet) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (wallet.address == null) {
        await wallet.connect();
        return;
      }
      final address = wallet.address!;
      final worker = _worker.text.trim();
      final amount = parseStellarUsdc(_amount.text);
      final agreement = StellarJobAgreement.create(
        title: _title.text,
        completionCriteria: _criteria.text,
        dueDate: _dueDate.text.trim().isEmpty ? null : _dueDate.text.trim(),
      );
      if (worker == address) {
        throw const FormatException(
          'Enter a different Stellar wallet for the worker.',
        );
      }
      final result = await ref
          .read(stellarUsdcReadinessProvider)
          .check(
            clientAddress: address,
            workerAddress: worker,
            fundingUsdcUnits: amount,
          );
      if (!result.passesPreflight) throw StellarReadinessBlocked(result);
      if (!mounted) return;
      if (wallet.address != address) {
        throw const StellarWalletException(
          'The client’s Stellar wallet changed. Check the wallet and try again.',
        );
      }
      final id = await ref
          .read(stellarJobFlowProvider)
          .createAgreementJob(
            id: _id,
            worker: worker,
            amountUnits: amount,
            agreement: agreement,
          );
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => StellarJobScreen(id: id)),
      );
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(stellarWalletProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('New Stellar contract')),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('Stellar Testnet · Circle USDC'),
            const SizedBox(height: 16),
            if (wallet.address case final address?) ...[
              const Text('Client wallet'),
              SelectableText(address),
              const SizedBox(height: 16),
            ],
            TextField(
              controller: _worker,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Worker’s Stellar address',
                border: OutlineInputBorder(),
              ),
              autocorrect: false,
              enableSuggestions: false,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _amount,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'USDC amount',
                border: OutlineInputBorder(),
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _title,
              enabled: !_busy,
              maxLength: 120,
              decoration: const InputDecoration(
                labelText: 'Job title',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _criteria,
              enabled: !_busy,
              minLines: 3,
              maxLines: 7,
              maxLength: 4000,
              decoration: const InputDecoration(
                labelText: 'Completion criteria',
                helperText: 'Describe what the worker will deliver.',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _dueDate,
              enabled: !_busy,
              keyboardType: TextInputType.datetime,
              decoration: const InputDecoration(
                labelText: 'Due date in UTC (optional)',
                hintText: 'YYYY-MM-DD',
                helperText: 'Due by the end of this date in UTC.',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'These terms are shared privately with the worker and cannot be edited after saving.',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy || wallet.busy ? null : () => _create(wallet),
              child: Text(
                wallet.address == null
                    ? 'Connect Varial'
                    : 'Check wallets and continue',
              ),
            ),
            _StellarJobFeedback(busy: _busy, error: _error),
          ],
        ),
      ),
    );
  }
}

class StellarJobsScreen extends ConsumerStatefulWidget {
  const StellarJobsScreen({super.key, this.inviteReference});

  final String? inviteReference;

  @override
  ConsumerState<StellarJobsScreen> createState() => _StellarJobsScreenState();
}

class _StellarJobsScreenState extends ConsumerState<StellarJobsScreen> {
  late final _escrow = TextEditingController(text: widget.inviteReference);
  bool _busy = false;
  String? _restoreWallet;
  String? _restoreCursor;
  String? _restoreMessage;

  Future<void> _restore(StellarWallet wallet) async {
    setState(() {
      _busy = true;
      _error = null;
      _restoreMessage = null;
    });
    try {
      if (wallet.address == null) await wallet.connect();
      final address = wallet.address;
      if (address == null) return;
      final after = _restoreWallet == address ? _restoreCursor : null;
      final next = await ref
          .read(stellarJobFlowProvider)
          .restoreJobs(address, after: after);
      if (!mounted) return;
      setState(() {
        _restoreWallet = address;
        _restoreCursor = next;
        _restoreMessage = next == null
            ? 'Finished restoring jobs for this wallet.'
            : 'Page restored. More jobs are available.';
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _error;

  @override
  void dispose() {
    _escrow.dispose();
    super.dispose();
  }

  Future<void> _open(StellarWallet wallet) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (wallet.address == null) {
        await wallet.connect();
        if (wallet.address == null) return;
      }
      final id = await ref
          .read(stellarJobFlowProvider)
          .openEscrow(_escrow.text);
      if (mounted) _showJob(id);
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showJob(String id) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => StellarJobScreen(id: id)));

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(stellarWalletProvider);
    final jobs = ref.watch(stellarJobsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Stellar jobs')),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _escrow,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Job reference or escrow address',
                border: OutlineInputBorder(),
              ),
              autocorrect: false,
              enableSuggestions: false,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy || wallet.busy ? null : () => _open(wallet),
              child: Text(
                wallet.address == null
                    ? 'Connect Varial'
                    : 'Open shared escrow',
              ),
            ),
            if (widget.inviteReference == null) ...[
              TextButton(
                onPressed: _busy || wallet.busy ? null : () => _restore(wallet),
                child: Text(
                  _restoreWallet == wallet.address && _restoreCursor != null
                      ? 'Restore more jobs'
                      : 'Restore jobs for this wallet',
                ),
              ),
              if (_restoreWallet == wallet.address && _restoreMessage != null)
                Text(_restoreMessage!),
            ],
            _StellarJobFeedback(busy: _busy, error: _error),
            const SizedBox(height: 16),
            jobs.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => const Text('Could not load saved Stellar jobs.'),
              data: (records) => records.isEmpty
                  ? const Text('No Stellar jobs on this device.')
                  : Column(
                      children: [
                        for (final job in records)
                          ListTile(
                            title: Text(
                              '${formatStellarUsdc(job.amountUnits)} USDC',
                            ),
                            subtitle: Text(
                              job.pendingHash == null
                                  ? job.stage.label
                                  : 'Transaction pending',
                            ),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _showJob(job.id),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class StellarJobScreen extends ConsumerStatefulWidget {
  const StellarJobScreen({super.key, required this.id});

  final String id;

  @override
  ConsumerState<StellarJobScreen> createState() => _StellarJobScreenState();
}

class _StellarJobScreenState extends ConsumerState<StellarJobScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(stellarWalletProvider);
    final job = ref.watch(stellarJobProvider(widget.id));
    return Scaffold(
      appBar: AppBar(title: const Text('Stellar contract')),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) => job.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) =>
              const Center(child: Text('Could not load this Stellar job.')),
          data: (record) => record == null
              ? const Center(child: Text('This Stellar job is unavailable.'))
              : _details(record, wallet),
        ),
      ),
    );
  }

  Future<bool> _confirmPayment(StellarJobRecord job, BigInt feeStroops) async {
    if (!mounted) return false;
    final estimatedFee =
        job.amountUnits * BigInt.from(30) ~/ BigInt.from(10000);
    final payout = job.amountUnits - estimatedFee;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Review Stellar Testnet funding'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Fund ${formatStellarUsdc(job.amountUnits)} USDC'),
                Text(
                  'Estimated protocol fee ${formatStellarUsdc(estimatedFee)} USDC',
                ),
                const Text('Platform fee 0 USDC'),
                Text(
                  'Expected worker payout ${formatStellarUsdc(payout)} USDC',
                ),
                Text('Network fee limit ${formatStellarUsdc(feeStroops)} XLM'),
                const SizedBox(height: 8),
                const Text(
                  'The verified payout receipt shows the confirmed amounts.',
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue to Varial'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Widget _details(StellarJobRecord job, StellarWallet wallet) {
    final action = StellarJobAction.forStage(job.stage);
    final member =
        wallet.address != null &&
        (wallet.address == job.client || wallet.address == job.worker);
    final signer =
        wallet.address ==
        (action?.workerSigns == true ? job.worker : job.client);
    final busy = _busy || wallet.busy;
    final agreement = member
        ? ref.watch(
            stellarAgreementProvider((id: job.id, wallet: wallet.address!)),
          )
        : null;
    final canFund =
        agreement?.hasValue == true &&
        (agreement?.value?.acceptanceRequired != true ||
            agreement?.value?.acceptedAt != null);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Stellar Testnet'),
        Text(
          '${formatStellarUsdc(job.amountUnits)} USDC',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Semantics(
          liveRegion: true,
          child: Text(
            job.pendingHash == null ? job.stage.label : 'Transaction pending',
          ),
        ),
        const SizedBox(height: 16),
        const Text('Job reference'),
        SelectableText(job.id),
        const SizedBox(height: 12),
        _StellarAgreementCard(
          job: job,
          wallet: wallet.address,
          busy: busy,
          onAccept: (address, version) => _run(() async {
            await ref
                .read(stellarMobileApiProvider)
                .acceptAgreement(address, job.id, version);
            ref.invalidate(
              stellarAgreementProvider((id: job.id, wallet: address)),
            );
          }),
        ),
        const SizedBox(height: 16),
        const Text('Client wallet'),
        SelectableText(job.client),
        const SizedBox(height: 12),
        const Text('Worker wallet'),
        SelectableText(job.worker),
        if (member &&
            wallet.address == job.client &&
            agreement?.value != null &&
            StellarMobileApi.configuredOrigin != null)
          OutlinedButton.icon(
            onPressed: () async {
              final link = StellarMobileApi.configuredOrigin!.replace(
                path: '/invite/${job.id}',
              );
              await Clipboard.setData(ClipboardData(text: link.toString()));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Worker invitation copied.')),
                );
              }
            },
            icon: const Icon(Icons.link),
            label: const Text('Copy worker invitation'),
          ),
        if (job.escrowAddress case final escrow?) ...[
          const SizedBox(height: 12),
          const Text('Escrow address'),
          SelectableText(escrow),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: escrow));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Escrow address copied.')),
              );
            },
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Copy escrow address'),
          ),
        ],
        if (job.stage == StellarJobStage.paid &&
            job.payoutUnits != null &&
            job.releaseHash != null &&
            job.escrowAddress != null)
          _StellarPayoutReceipt(job: job),
        if (job.createHash != null || job.pendingHash != null)
          ExpansionTile(
            title: const Text('Transaction history'),
            children: [
              for (final (label, hash) in [
                ('Create escrow', job.createHash),
                ('Fund escrow', job.fundHash),
                ('Mark work ready', job.deliverHash),
                ('Approve delivery', job.approveHash),
                ('Release payment', job.releaseHash),
                ('Pending transaction', job.pendingHash),
              ])
                if (hash != null)
                  ListTile(
                    title: Text(label),
                    trailing: const Icon(Icons.open_in_new),
                    onTap: () => _openTransaction(context, hash),
                  ),
            ],
          ),
        const SizedBox(height: 16),
        if (!member)
          FilledButton(
            onPressed: busy
                ? null
                : () => _run(() async {
                    if (wallet.address != null) await wallet.disconnect();
                    await wallet.connect();
                  }),
            child: Text(
              wallet.address == null
                  ? 'Connect Varial'
                  : 'Switch Stellar wallet',
            ),
          )
        else ...[
          if (job.pendingHash == null &&
              action != null &&
              signer &&
              (action != StellarJobAction.fund || canFund))
            FilledButton(
              onPressed: busy
                  ? null
                  : () => _run(
                      () => ref
                          .read(stellarJobFlowProvider)
                          .act(
                            job.id,
                            action,
                            confirmFee: action == StellarJobAction.fund
                                ? (fee) => _confirmPayment(job, fee)
                                : null,
                          ),
                    ),
              child: Text(action.label),
            ),
          if (job.pendingHash != null || job.stage != StellarJobStage.draft)
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => _run(() async {
                      ref.invalidate(
                        stellarAgreementProvider((
                          id: job.id,
                          wallet: wallet.address!,
                        )),
                      );
                      await ref
                          .read(stellarJobFlowProvider)
                          .refresh(job.id, retrySigned: true);
                    }),
              child: const Text('Check status'),
            ),
        ],
        _StellarJobFeedback(busy: _busy, error: _error),
      ],
    );
  }
}

class _StellarAgreementCard extends ConsumerWidget {
  const _StellarAgreementCard({
    required this.job,
    required this.wallet,
    required this.busy,
    required this.onAccept,
  });

  final StellarJobRecord job;
  final String? wallet;
  final bool busy;
  final void Function(String, int) onAccept;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = wallet;
    if (address == null || (address != job.client && address != job.worker)) {
      return const Text(
        'Connect a participant wallet to view the private agreement.',
      );
    }
    final request = (id: job.id, wallet: address);
    final agreement = ref.watch(stellarAgreementProvider(request));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: agreement.when(
          loading: () => const Text('Loading shared agreement…'),
          error: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Could not load the private agreement. Reconnect and try again.',
              ),
              TextButton(
                onPressed: () =>
                    ref.invalidate(stellarAgreementProvider(request)),
                child: const Text('Retry agreement'),
              ),
            ],
          ),
          data: (terms) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                terms == null
                    ? 'Amount-only job'
                    : 'Shared agreement · version ${terms.version}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              if (terms == null)
                const Text(
                  'No written terms were saved for this job. Confirm the work details with the other participant.',
                )
              else ...[
                if (terms.acceptanceRequired)
                  Text(
                    terms.acceptedAt == null
                        ? 'Awaiting worker acceptance'
                        : 'Accepted by the worker',
                  ),
                if (terms.acceptanceRequired &&
                    terms.acceptedAt == null &&
                    address == job.worker &&
                    (job.stage == StellarJobStage.draft ||
                        job.stage == StellarJobStage.created))
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => onAccept(address, terms.version),
                    child: const Text('Accept agreement'),
                  ),
                SelectableText(
                  terms.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                const Text('Completion criteria'),
                SelectableText(terms.completionCriteria),
                const SizedBox(height: 12),
                Text(
                  terms.dueDate == null
                      ? 'No due date agreed'
                      : 'Due ${terms.dueDate} · end of day UTC',
                ),
              ],
              const SizedBox(height: 8),
              Text('Agreed amount: ${formatStellarUsdc(job.amountUnits)} USDC'),
            ],
          ),
        ),
      ),
    );
  }
}

class _StellarPayoutReceipt extends StatelessWidget {
  const _StellarPayoutReceipt({required this.job});

  final StellarJobRecord job;

  @override
  Widget build(BuildContext context) {
    final received = job.payoutUnits!;
    final fee = job.amountUnits - received;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Verified payout',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text('Worker received ${formatStellarUsdc(received)} USDC'),
            Text('Protocol fee ${formatStellarUsdc(fee)} USDC'),
            TextButton(
              onPressed: () => _openTransaction(context, job.releaseHash!),
              child: const Text('View Stellar transaction'),
            ),
            TextButton.icon(
              icon: const Icon(Icons.share_outlined),
              label: const Text('Share verified receipt'),
              onPressed: () async {
                final text = [
                  'ClockIn verified payout · Stellar Testnet',
                  'Worker received ${formatStellarUsdc(received)} USDC',
                  'Protocol fee ${formatStellarUsdc(fee)} USDC',
                  'Escrow ${job.escrowAddress}',
                  _transactionLink(job.releaseHash!).toString(),
                ].join('\n');
                try {
                  await _androidShare.invokeMethod<void>('shareText', text);
                } on PlatformException {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Could not share this receipt.'),
                      ),
                    );
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _StellarJobFeedback extends StatelessWidget {
  const _StellarJobFeedback({required this.busy, required this.error});

  final bool busy;
  final String? error;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (busy) const LinearProgressIndicator(),
      if (error case final message?) ...[
        const SizedBox(height: 8),
        Semantics(liveRegion: true, child: Text(message)),
      ],
    ],
  );
}
