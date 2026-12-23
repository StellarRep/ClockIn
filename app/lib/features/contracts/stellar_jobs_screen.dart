import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/database/app_database.dart';
import '../stellar_ui.dart';
import '../settings/stellar_receipt_screen.dart';
import '../../core/stellar/stellar_job.dart';
import '../../core/stellar/stellar_job_agreement.dart';
import '../../core/stellar/stellar_job_flow.dart';
import '../../core/stellar/stellar_mobile_api.dart';
import '../../core/stellar/stellar_signing_request.dart';
import '../../core/stellar/stellar_usdc_readiness.dart';
import '../../core/stellar/stellar_wallet.dart';
import '../stellar_pairing_help.dart';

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
      appBar: const StellarHeader('New job'),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Payment details',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            if (wallet.address case final address?) ...[
              const Text('Client wallet'),
              SelectableText(address),
              const SizedBox(height: 16),
            ],
            TextField(
              controller: _worker,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: 'Worker’s Stellar address',
                suffixIcon: IconButton(
                  tooltip: 'Paste address',
                  icon: const Icon(Icons.content_paste),
                  onPressed: _busy
                      ? null
                      : () async {
                          final value = await Clipboard.getData(
                            Clipboard.kTextPlain,
                          );
                          if (mounted && !_busy && value?.text != null) {
                            _worker.text = value!.text!.trim();
                          }
                        },
                ),
                border: const OutlineInputBorder(),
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
                suffixText: 'USDC',
                border: OutlineInputBorder(),
              ),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Job agreement',
              style: Theme.of(context).textTheme.titleMedium,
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
              readOnly: true,
              onTap: () async {
                final now = DateTime.now().toUtc();
                final date = await showDatePicker(
                  context: context,
                  firstDate: DateTime(now.year, now.month, now.day),
                  lastDate: DateTime(now.year + 100),
                  initialDate:
                      DateTime.tryParse(_dueDate.text) ??
                      DateTime(now.year, now.month, now.day),
                );
                if (mounted && date != null) {
                  setState(
                    () =>
                        _dueDate.text = date.toIso8601String().substring(0, 10),
                  );
                }
              },
              decoration: InputDecoration(
                suffixIcon: _dueDate.text.isEmpty
                    ? const Icon(Icons.calendar_today_outlined)
                    : IconButton(
                        tooltip: 'Clear date',
                        onPressed: _busy
                            ? null
                            : () => setState(_dueDate.clear),
                        icon: const Icon(Icons.close),
                      ),
                labelText: 'Due date in UTC (optional)',
                hintText: 'YYYY-MM-DD',
                helperText: 'Due by the end of this date in UTC.',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Saving locks the terms and shares them with the worker. You’ll fund the escrow separately after the worker accepts.',
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _busy || wallet.busy ? null : () => _create(wallet),
              child: Text(
                wallet.address == null ? 'Connect Varial' : 'Save agreement',
              ),
            ),
            _StellarJobFeedback(
              busy: _busy,
              error: _error,
              pairingUri: wallet.pairingUri,
            ),
          ],
        ),
      ),
    );
  }
}

class StellarJobsScreen extends ConsumerStatefulWidget {
  const StellarJobsScreen({
    super.key,
    this.inviteReference,
    this.onWallet,
    this.receipts = false,
  });
  final VoidCallback? onWallet;
  final bool receipts;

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
      final reference = stellarInviteReference(_escrow.text);
      if (wallet.address == null) {
        await wallet.connect();
        if (wallet.address == null || !mounted) return;
      }
      final id = await ref.read(stellarJobFlowProvider).openEscrow(reference);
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
    final invite = widget.inviteReference != null;
    final receipts = widget.receipts;
    final endpoint = StellarReceiptScreen.configuredEndpoint;
    return Scaffold(
      appBar: StellarHeader(
        invite
            ? 'Invitation'
            : receipts
            ? 'Receipts'
            : 'ClockIn',
      ),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) {
          final address = wallet.address;
          final busy = _busy || wallet.busy;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              if (!invite && address == null)
                StellarPanel(
                  title: receipts ? 'Payment receipts' : 'Work with USDC',
                  description: receipts
                      ? 'Connect the wallet you used for a job to see verified payouts and fees.'
                      : 'Hire a worker or get paid through escrow. Use test funds only. Switch Varial to Testnet before connecting.',
                  action: FilledButton.icon(
                    onPressed: busy ? null : () => _connect(wallet),
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                    label: const Text('Connect Varial'),
                  ),
                )
              else if (!invite && address != null)
                Consumer(
                  builder: (context, ref, _) {
                    final jobs = ref.watch(stellarJobsProvider);
                    final total = escrowTotal(jobs.valueOrNull ?? [], address);
                    return StellarPanel(
                      title: receipts
                          ? 'Verified payouts'
                          : jobs.hasValue
                          ? '${formatStellarUsdc(total)} USDC'
                          : 'Your jobs',
                      description: receipts
                          ? 'Varial  ·  ${shortAddress(address)}'
                          : 'In escrow · Saved jobs for ${shortAddress(address)}',
                      action: receipts
                          ? null
                          : FilledButton.icon(
                              onPressed: busy ? null : () => _newJob(context),
                              icon: const Icon(Icons.add),
                              label: const Text('New job'),
                            ),
                    );
                  },
                ),
              if (receipts && endpoint != null)
                TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => StellarReceiptScreen(endpoint: endpoint),
                    ),
                  ),
                  child: const Text('Verify a receipt'),
                ),
              if (!receipts && wallet.pairingUri == null) ...[
                if (!invite &&
                    address == null &&
                    wallet.pairingUri == null) ...[
                  const SizedBox(height: 20),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.work_outline_rounded),
                      title: const Text('Hire a worker'),
                      subtitle: const Text('Set the terms and USDC amount'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: busy ? null : () => _newJob(context),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (invite) ...[
                  Text(
                    'Review a shared job',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Use the Stellar Testnet wallet the client invited. Opening the job does not accept the terms.',
                  ),
                  const SizedBox(height: 20),
                  ..._inviteFields(wallet, busy),
                ] else
                  Card(
                    child: ExpansionTile(
                      shape: const Border(),
                      leading: const Icon(Icons.mail_outline_rounded),
                      title: const Text('Open invitation'),
                      subtitle: const Text('Join a job as a worker'),
                      childrenPadding: const EdgeInsets.all(16),
                      children: _inviteFields(wallet, busy),
                    ),
                  ),
              ],
              _StellarJobFeedback(
                busy: busy,
                error: _error,
                pairingUri: wallet.pairingUri,
              ),
              if (!invite && address != null) ...[
                const SizedBox(height: 20),
                Text(
                  receipts ? 'Payment history' : 'Saved on this device',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                _WalletJobs(
                  address: address,
                  receipts: receipts,
                  onOpen: _showJob,
                ),
                TextButton.icon(
                  onPressed: busy ? null : () => _restore(wallet),
                  icon: const Icon(Icons.sync),
                  label: Text(
                    _restoreWallet == address && _restoreCursor != null
                        ? 'Restore more jobs'
                        : 'Restore jobs from wallet',
                  ),
                ),
                if (_restoreWallet == address && _restoreMessage != null)
                  Text(_restoreMessage!),
              ],
              if (!invite && address == null && widget.onWallet != null)
                TextButton(
                  onPressed: widget.onWallet,
                  child: const Text('How to set up Varial'),
                ),
            ],
          );
        },
      ),
    );
  }

  void _newJob(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const StellarJobCreateScreen()),
  );

  Future<void> _connect(StellarWallet wallet) async {
    setState(() => _error = null);
    try {
      await wallet.connect();
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    }
  }

  List<Widget> _inviteFields(StellarWallet wallet, bool busy) => [
    TextField(
      controller: _escrow,
      enabled: !busy,
      decoration: const InputDecoration(
        labelText: 'Invitation link or job ID',
        helperText: 'You can also paste an escrow address.',
        helperMaxLines: 2,
      ),
      autocorrect: false,
      enableSuggestions: false,
    ),
    const SizedBox(height: 12),
    ElevatedButton(
      onPressed: busy ? null : () => _open(wallet),
      child: Text(wallet.address == null ? 'Connect and open job' : 'Open job'),
    ),
  ];
}

String stellarInviteReference(String input) {
  final value = input.trim();
  if (isStellarJobId(value) || isStellarContractId(value)) return value;
  final uri = Uri.tryParse(value);
  final origin = StellarMobileApi.configuredOrigin;
  if (uri != null &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      uri.userInfo.isEmpty) {
    final parts = uri.pathSegments;
    final web =
        origin != null &&
        uri.scheme == origin.scheme &&
        uri.authority == origin.authority &&
        parts.length == 2 &&
        parts.first == 'invite';
    final native =
        uri.scheme == 'clockin-stellar' &&
        uri.authority == 'invite' &&
        parts.length == 1;
    if ((web || native) && isStellarJobId(parts.last)) return parts.last;
  }
  throw const FormatException(
    'Paste a ClockIn invitation, job ID or Stellar escrow address.',
  );
}

BigInt escrowTotal(Iterable<StellarJobRecord> records, String address) =>
    records
        .where(
          (job) =>
              _belongsTo(job, address) &&
              const {
                StellarJobStage.funded,
                StellarJobStage.delivered,
                StellarJobStage.approved,
              }.contains(job.stage),
        )
        .fold<BigInt>(BigInt.zero, (total, job) => total + job.amountUnits);

bool _belongsTo(StellarJobRecord job, String address) =>
    job.network == stellarTestnet &&
    job.asset == stellarUsdc &&
    job.issuer == stellarUsdcIssuer &&
    (job.client == address || job.worker == address);

class _WalletJobs extends ConsumerWidget {
  const _WalletJobs({
    required this.address,
    required this.receipts,
    required this.onOpen,
  });
  final String address;
  final bool receipts;
  final ValueChanged<String> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(stellarJobsProvider)
      .when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Text('Could not load saved jobs.'),
        data: (records) {
          final jobs = records.where(
            (job) =>
                _belongsTo(job, address) && (!receipts || _hasReceipt(job)),
          );
          if (jobs.isEmpty) {
            return Text(
              receipts
                  ? 'Verified payments will appear here after release.'
                  : 'No saved jobs for this wallet. Create a job, open an invitation or restore previous jobs.',
            );
          }
          return Column(
            children: [
              for (final job in jobs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Card(
                    child: ListTile(
                      leading: Icon(
                        receipts
                            ? Icons.verified_outlined
                            : job.client == address
                            ? Icons.north_east
                            : Icons.south_west,
                      ),
                      title: Text(
                        '${formatStellarUsdc(receipts ? job.payoutUnits! : job.amountUnits)} USDC',
                      ),
                      subtitle: Text(
                        '${job.client == address ? "Client" : "Worker"} · ${job.pendingHash == null ? job.stage.label : "Pending"}\n${job.id.substring(0, 16)}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => receipts
                          ? Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => Scaffold(
                                  appBar: const StellarHeader('Receipt'),
                                  body: ListView(
                                    padding: const EdgeInsets.all(16),
                                    children: [
                                      _StellarPayoutReceipt(job: job),
                                      const SizedBox(height: 16),
                                      const Text('Worker address'),
                                      SelectableText(job.worker),
                                      const SizedBox(height: 16),
                                      const Text('Escrow address'),
                                      SelectableText(job.escrowAddress!),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : onOpen(job.id),
                    ),
                  ),
                ),
            ],
          );
        },
      );
}

bool _hasReceipt(StellarJobRecord job) =>
    job.stage == StellarJobStage.paid &&
    job.payoutUnits != null &&
    job.releaseHash != null &&
    job.escrowAddress != null;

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
      appBar: const StellarHeader('Job details'),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) => job.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) =>
              const Center(child: Text('Could not load this Stellar job.')),
          data: (record) => record == null
              ? const Center(child: Text('This Stellar job is unavailable.'))
              : Consumer(
                  builder: (context, detailRef, _) =>
                      _details(record, wallet, detailRef),
                ),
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
            scrollable: true,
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

  Widget _details(
    StellarJobRecord job,
    StellarWallet wallet,
    WidgetRef detailRef,
  ) {
    final action = StellarJobAction.forStage(job.stage);
    final member =
        wallet.address != null &&
        (wallet.address == job.client || wallet.address == job.worker);
    final signer =
        wallet.address ==
        (action?.workerSigns == true ? job.worker : job.client);
    final busy = _busy || wallet.busy;
    final agreement = member
        ? detailRef.watch(
            stellarAgreementProvider((id: job.id, wallet: wallet.address!)),
          )
        : null;
    // Legacy drafts have no agreement. Only a completed lookup can establish that.
    final canFund =
        agreement is AsyncData<StellarJobAgreement?> &&
        !agreement.isLoading &&
        !agreement.hasError &&
        (agreement.value?.acceptanceRequired != true ||
            agreement.value?.acceptedAt != null);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Semantics(
          liveRegion: true,
          child: StellarPanel(
            title: '${formatStellarUsdc(job.amountUnits)} USDC',
            description: [
              if (member) wallet.address == job.client ? 'Client' : 'Worker',
              if (job.pendingHash != null)
                'Transaction pending'
              else if (job.stage == StellarJobStage.created)
                'Escrow created · Not funded'
              else if (job.stage == StellarJobStage.draft)
                'Agreement · Not funded'
              else
                job.stage.label,
            ].join(' · '),
          ),
        ),
        const SizedBox(height: 16),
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
        if (member &&
            job.pendingHash == null &&
            action != null &&
            !(job.stage == StellarJobStage.draft &&
                agreement?.valueOrNull == null))
          _EscrowStep(job: job, action: action, signer: signer, ready: canFund),
        if (member &&
            (job.stage == StellarJobStage.draft ||
                job.stage == StellarJobStage.created) &&
            wallet.address == job.client &&
            agreement?.valueOrNull != null &&
            StellarMobileApi.configuredOrigin != null)
          _InvitationActions(id: job.id),
        if (_hasReceipt(job)) _StellarPayoutReceipt(job: job),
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
              ((action != StellarJobAction.fund &&
                      action != StellarJobAction.create) ||
                  canFund))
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
          if (job.stage == StellarJobStage.draft && job.pendingHash == null)
            TextButton.icon(
              onPressed: busy
                  ? null
                  : () => ref.invalidate(
                      stellarAgreementProvider((
                        id: job.id,
                        wallet: wallet.address!,
                      )),
                    ),
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh agreement'),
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
        _StellarJobFeedback(
          busy: _busy,
          error: _error,
          pairingUri: wallet.pairingUri,
        ),
        const SizedBox(height: 12),
        ExpansionTile(
          title: const Text('Wallets and job reference'),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          childrenPadding: const EdgeInsets.all(16),
          children: [
            const Text('Job reference'),
            SelectableText(job.id),
            const SizedBox(height: 12),
            const Text('Client wallet'),
            SelectableText(job.client),
            const SizedBox(height: 12),
            const Text('Worker wallet'),
            SelectableText(job.worker),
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
          ],
        ),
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
            const SizedBox(height: 12),
            StellarPanel(
              title: '${formatStellarUsdc(received)} USDC',
              description:
                  'Paid to ${shortAddress(job.worker)} · Verified on Stellar Testnet',
            ),
            const SizedBox(height: 14),
            Text('Funded ${formatStellarUsdc(job.amountUnits)} USDC'),
            Text('Worker received ${formatStellarUsdc(received)} USDC'),
            Text('Protocol fee ${formatStellarUsdc(fee)} USDC'),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: job.releaseHash!));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Transaction ID copied.')),
                  );
                }
              },
              icon: const Icon(Icons.copy),
              label: Text(shortAddress(job.releaseHash!)),
            ),
            TextButton(
              onPressed: () => _openTransaction(context, job.releaseHash!),
              child: const Text('View on Stellar Expert'),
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
  const _StellarJobFeedback({
    required this.busy,
    required this.error,
    required this.pairingUri,
  });

  final bool busy;
  final String? error;
  final Uri? pairingUri;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (busy) const LinearProgressIndicator(),
      if (pairingUri case final uri?) StellarPairingHelp(uri: uri),
      if (error case final message?) ...[
        const SizedBox(height: 8),
        Semantics(liveRegion: true, child: Text(message)),
      ],
    ],
  );
}

class _InvitationActions extends StatelessWidget {
  const _InvitationActions({required this.id});
  final String id;
  @override
  Widget build(BuildContext context) {
    final link = StellarMobileApi.configuredOrigin!
        .replace(path: '/invite/$id')
        .toString();
    return Wrap(
      spacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: () async {
            try {
              await _androidShare.invokeMethod<void>('shareText', link);
            } on PlatformException {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Could not share. Copy the invitation instead.',
                    ),
                  ),
                );
              }
            }
          },
          icon: const Icon(Icons.share_outlined),
          label: const Text('Share invite'),
        ),
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: link));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Worker invitation copied.')),
              );
            }
          },
          icon: const Icon(Icons.link),
          label: const Text('Copy worker invitation'),
        ),
      ],
    );
  }
}

class _EscrowStep extends StatelessWidget {
  const _EscrowStep({
    required this.job,
    required this.action,
    required this.signer,
    required this.ready,
  });
  final StellarJobRecord job;
  final StellarJobAction action;
  final bool signer;
  final bool ready;
  @override
  Widget build(BuildContext context) {
    final fee = job.amountUnits * BigInt.from(30) ~/ BigInt.from(10000);
    final message = switch (action) {
      StellarJobAction.create || StellarJobAction.fund when !ready =>
        'Confirm the agreement before funding. Wait for funds before starting work.',
      StellarJobAction.create =>
        'Step 1 of 2 · The client creates the escrow, then signs again to fund it in Varial.',
      StellarJobAction.fund =>
        'Step 2 of 2 · The client funds the escrow in Varial. Network fees are separate in XLM.',
      StellarJobAction.deliver =>
        signer
            ? 'Funds are in escrow. Mark the work ready after you deliver it.'
            : 'Funds are in escrow. Waiting for delivery.',
      StellarJobAction.approve =>
        'Step 1 of 2 · The client reviews and approves the delivery before releasing payment.',
      StellarJobAction.release =>
        'Step 2 of 2 · Delivery approved. Funds are still held. Release is final.',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Trustless Work · Soroban',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(message),
            const SizedBox(height: 12),
            Text('Worker · ${shortAddress(job.worker)}'),
            Text('Client · ${shortAddress(job.client)}'),
            const Divider(height: 24),
            Text('Estimated fee · ${formatStellarUsdc(fee)} USDC'),
            Text(
              'Expected payout · ${formatStellarUsdc(job.amountUnits - fee)} USDC',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }
}
