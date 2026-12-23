import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../core/models/escrow_contract.dart';
import '../../core/providers/app_providers.dart';
import '../../core/services/sol_price_service.dart';
import '../../core/database/app_database.dart' show StellarJobRecord;
import '../../core/stellar/stellar_job.dart';
import '../../core/stellar/stellar_job_flow.dart';
import '../../core/stellar/stellar_mobile_api.dart';
import '../../core/stellar/stellar_signing_request.dart';
import '../../core/stellar/stellar_wallet.dart';
import '../settings/stellar_wallet_screen.dart';
import '../stellar_ui.dart';
import 'stellar_jobs_screen.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/app_header.dart';
import '../../core/widgets/qr_scanner_sheet.dart';
import 'contract_detail_screen.dart';
import 'create_contract_screen.dart';

enum ContractFilter { all, stellar, solana }

enum ContractRole { all, client, worker }

class ContractsListScreen extends ConsumerStatefulWidget {
  const ContractsListScreen({super.key});

  @override
  ConsumerState<ContractsListScreen> createState() =>
      _ContractsListScreenState();
}

class _ContractsListScreenState extends ConsumerState<ContractsListScreen> {
  ContractFilter _filter = ContractFilter.all;

  ContractRole _role = ContractRole.all;
  bool _restoring = false;
  String? _restoreWallet;
  String? _restoreCursor;

  void _newContract() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StellarMobileApi.isAvailable
            ? const _NewContractScreen()
            : const CreateContractScreen(),
      ),
    );
  }

  Future<void> _restoreStellarJobs(StellarWallet wallet) async {
    final address = wallet.address;
    if (_restoring || address == null || wallet.busy) return;
    setState(() => _restoring = true);
    try {
      final cursor = await ref
          .read(stellarJobFlowProvider)
          .restoreJobs(
            address,
            after: _restoreWallet == address ? _restoreCursor : null,
          );
      if (!mounted || wallet.address != address) return;
      _restoreWallet = address;
      _restoreCursor = cursor;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cursor == null
                ? 'Finished restoring Stellar contracts.'
                : 'Page restored. More Stellar contracts are available.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      final message = switch (error) {
        StellarApiException(:final message) ||
        StellarWalletException(:final message) => message,
        _ => 'Could not restore Stellar contracts. Try again.',
      };
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _scanContractOrCounterpartyQr() async {
    final result = await QrScannerSheet.show(
      context,
      title: 'Scan Contract or Worker',
      hintText: 'Align contract share QR or worker address',
    );
    if (result != null && mounted) {
      if (result.contractId != null) {
        if (result.deliverableCiphertext != null &&
            result.deliverableIv != null &&
            result.deliverableHash != null) {
          final deliverableRepo = ref.read(deliverableRepositoryProvider);
          final contractRepo = ref.read(contractRepositoryProvider);
          final contract = await contractRepo.getContract(result.contractId!);
          final workerAddr = contract?.worker ?? '';
          await deliverableRepo.saveReceivedSubmission(
            contractId: result.contractId!,
            submitterAddress: workerAddr,
            encryptedPayload: result.deliverableCiphertext!,
            iv: result.deliverableIv!,
            plaintextHash: result.deliverableHash!,
            authTag: result.deliverableAuthTag ?? '',
            arweaveTxId: result.deliverableTxId,
            completionNote: result.deliverableNote,
          );
        }

        if (mounted) {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => ContractDetailScreen(
                contractId: result.contractId!,
                initialDecryptionKey: result.deliverableKey,
                autoOpenReview: result.deliverableKey != null,
              ),
            ),
          );
        }
      } else if (result.solanaAddress != null) {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CreateContractScreen(
              initialWorkerAddress: result.solanaAddress,
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Unrecognized QR: ${result.raw}'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(walletStateProvider);
    final solana = ref.watch(myContractsProvider);
    final solanaAddress = wallet.isConnected ? wallet.address : null;
    final stellar = StellarMobileApi.isAvailable
        ? ref.watch(stellarWalletProvider)
        : null;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppHeader(
        showSolanaBranding: !StellarMobileApi.isAvailable,
        address: solanaAddress,
        onCopyAddress: solanaAddress == null
            ? null
            : () async {
                await Clipboard.setData(ClipboardData(text: solanaAddress));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Address copied.')),
                  );
                }
              },
      ),
      body: stellar == null
          ? _buildContractList(solana, solanaAddress)
          : ListenableBuilder(
              listenable: stellar,
              builder: (context, _) => Consumer(
                builder: (context, ref, _) {
                  final jobs = stellar.address == null
                      ? null
                      : ref.watch(stellarJobsProvider);
                  return _buildContractList(
                    solana,
                    solanaAddress,
                    stellar: stellar,
                    jobs: jobs,
                  );
                },
              ),
            ),
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.small(
            heroTag: 'scan_contract_qr',
            onPressed: _scanContractOrCounterpartyQr,
            backgroundColor: AppColors.surfaceContainerLowest,
            foregroundColor: AppColors.primaryContainer,
            elevation: 3,
            tooltip: 'Scan QR code',
            child: const Icon(Icons.qr_code_scanner_rounded, size: 20),
          ),
          const SizedBox(width: 12),
          FloatingActionButton.extended(
            heroTag: 'create_contract_fab',
            onPressed: _newContract,
            backgroundColor: AppColors.primaryContainer,
            foregroundColor: Colors.white,
            elevation: 4,
            icon: const Icon(Icons.add_rounded, size: 22),
            label: Text(
              'New Contract',
              style: GoogleFonts.plusJakartaSans(
                fontWeight: FontWeight.w700,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContractList(
    AsyncValue<List<EscrowContract>> solana,
    String? solanaAddress, {
    StellarWallet? stellar,
    AsyncValue<List<StellarJobRecord>>? jobs,
  }) {
    final showSolana = _filter != ContractFilter.stellar;
    final showStellar = stellar != null && _filter != ContractFilter.solana;
    final stellarAddress = stellar?.address;
    bool matchesRole(bool client) => switch (_role) {
      ContractRole.all => true,
      ContractRole.client => client,
      ContractRole.worker => !client,
    };

    final rows = <({DateTime date, Widget card})>[
      if (showSolana && solanaAddress != null && !solana.isLoading)
        for (final contract in solana.valueOrNull ?? const <EscrowContract>[])
          if ((contract.isEmployer(solanaAddress) ||
                  contract.isWorker(solanaAddress)) &&
              matchesRole(contract.isEmployer(solanaAddress)))
            (
              date: contract.createdAt,
              card: _buildContractCard(context, contract, solanaAddress),
            ),
      if (showStellar && stellarAddress != null)
        for (final job in jobs?.valueOrNull ?? const <StellarJobRecord>[])
          if (job.network == stellarTestnet &&
              job.asset == stellarUsdc &&
              job.issuer == stellarUsdcIssuer &&
              (job.client == stellarAddress || job.worker == stellarAddress) &&
              matchesRole(job.client == stellarAddress))
            (date: job.updatedAt, card: _stellarCard(job, stellarAddress)),
    ]..sort((a, b) => b.date.compareTo(a.date));

    final loading =
        (showSolana && solana.isLoading) ||
        (showStellar && jobs?.isLoading == true);
    final hasError =
        (showSolana && solana.hasError) ||
        (showStellar && jobs?.hasError == true);
    return RefreshIndicator(
      onRefresh: () async {
        if (showStellar && stellarAddress != null) {
          ref.invalidate(stellarJobsProvider);
        }
        if (showSolana) {
          ref.invalidate(myContractsProvider);
          await ref
              .read(myContractsProvider.future)
              .then<void>((_) {}, onError: (Object _) {});
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 104),
        children: [
          Text(
            'My Contracts',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          if (stellar != null)
            Wrap(
              spacing: 8,
              children: [
                for (final (filter, label) in [
                  (ContractFilter.all, 'All'),
                  (ContractFilter.stellar, 'Stellar'),
                  (ContractFilter.solana, 'Solana'),
                ])
                  ChoiceChip(
                    label: Text(label),
                    selected: _filter == filter,
                    onSelected: (_) => setState(() => _filter = filter),
                  ),
              ],
            ),
          Row(
            children: [
              const Text('Role'),
              const SizedBox(width: 12),
              DropdownButton<ContractRole>(
                value: _role,
                items: const [
                  DropdownMenuItem(
                    value: ContractRole.all,
                    child: Text('Any role'),
                  ),
                  DropdownMenuItem(
                    value: ContractRole.client,
                    child: Text('As client'),
                  ),
                  DropdownMenuItem(
                    value: ContractRole.worker,
                    child: Text('As worker'),
                  ),
                ],
                onChanged: (role) {
                  if (role != null) setState(() => _role = role);
                },
              ),
            ],
          ),
          if (showStellar)
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          const StellarJobsScreen(inviteReference: ''),
                    ),
                  ),
                  icon: const Icon(Icons.mail_outline),
                  label: const Text('Open Stellar invitation'),
                ),
                if (stellarAddress == null)
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const StellarWalletScreen(),
                      ),
                    ),
                    child: const Text('Connect Varial'),
                  )
                else
                  TextButton(
                    onPressed: _restoring || stellar.busy
                        ? null
                        : () => _restoreStellarJobs(stellar),
                    child: Text(
                      _restoring
                          ? 'Restoring…'
                          : _restoreWallet == stellarAddress &&
                                _restoreCursor != null
                          ? 'Restore more Stellar contracts'
                          : 'Restore Stellar contracts',
                    ),
                  ),
              ],
            ),
          if (loading) const LinearProgressIndicator(),
          if (showSolana && solana.hasError)
            const Text('Could not load Solana contracts. Pull down to retry.'),
          if (showStellar && jobs?.hasError == true)
            const Text('Could not load Stellar contracts. Pull down to retry.'),
          if (rows.isEmpty && !loading && !hasError)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'No contracts to show. Create a contract or connect the wallet you used for an existing one.',
              ),
            ),
          for (final row in rows) row.card,
        ],
      ),
    );
  }

  Widget _stellarCard(StellarJobRecord job, String address) {
    final amount = job.stage == StellarJobStage.paid
        ? job.payoutUnits ?? job.amountUnits
        : job.amountUnits;
    final status = job.pendingHash == null
        ? job.stage.label
        : 'Transaction pending';
    final counterparty = job.client == address ? job.worker : job.client;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.handshake_outlined),
        title: Text('${formatStellarUsdc(amount)} USDC'),
        subtitle: Text(
          'Stellar Testnet · ${job.client == address ? "Client" : "Worker"}\n$status · ${shortAddress(counterparty)}',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => StellarJobScreen(id: job.id)),
        ),
      ),
    );
  }

  Widget _buildContractCard(
    BuildContext context,
    EscrowContract contract,
    String? currentWallet,
  ) {
    final isEmployer = contract.isEmployer(currentWallet);
    final counterpartyRole = isEmployer ? 'Worker' : 'Employer';
    final counterpartyAddress = isEmployer
        ? contract.shortWorker
        : contract.shortEmployer;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) =>
                    ContractDetailScreen(contractId: contract.contractId),
              ),
            );
          },
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: AppColors.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Solana Devnet',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                // Top Row: Role + Status Badges + Escrow ID
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        // Role Badge
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isEmployer
                                ? AppColors.primaryContainer.withValues(
                                    alpha: 0.12,
                                  )
                                : AppColors.success.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            isEmployer ? 'EMPLOYER' : 'WORKER',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: isEmployer
                                  ? AppColors.primary
                                  : AppColors.success,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        // Status Badge
                        _buildStatusBadge(contract.status),
                        if (contract.isToken) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: _currencyColor(
                                contract.currency,
                              ).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              contract.currencySymbol,
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _currencyColor(contract.currency),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Text(
                      '#${contract.contractId}',
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 11,
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // Counterparty & Title Row
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // Geometric Avatar
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: AppColors.primaryContainer,
                      child: Text(
                        (isEmployer ? contract.worker : contract.employer)
                            .substring(0, 2)
                            .toUpperCase(),
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '$counterpartyRole: ',
                                style: GoogleFonts.plusJakartaSans(
                                  fontSize: 12,
                                  color: AppColors.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                counterpartyAddress,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.onSurface,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            contract.termsText ?? 'P2P Contract Agreement',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.onSurface,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Amount
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          // Unverified mints show a short raw count here; the
                          // full "base units (unverified token)" text is too
                          // wide for the row and is shown on the detail screen.
                          contract.isUnknownMint
                              ? '${contract.amount} units'
                              : contract.formattedAmount,
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: _currencyColor(contract.currency),
                          ),
                        ),
                        Text(
                          contract.isToken
                              ? contract.currency.subtitle
                              : formatSolUsd(
                                      contract.amountUi,
                                      ref
                                          .watch(solUsdPriceProvider)
                                          .valueOrNull,
                                      fractionDigits: 1,
                                    ) ??
                                    contract.currency.subtitle,
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 10.5,
                            color: AppColors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),

                const SizedBox(height: 12),
                const Divider(height: 1, color: AppColors.surfaceContainerHigh),
                const SizedBox(height: 10),

                // Meta Row: Date & Arrow
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Icon(
                          contract.deadline != null
                              ? Icons.schedule_rounded
                              : Icons.calendar_today_rounded,
                          size: 14,
                          color:
                              contract.deadline != null &&
                                  DateTime.now().isAfter(contract.deadline!) &&
                                  contract.status != ContractStatus.completed &&
                                  contract.status != ContractStatus.cancelled
                              ? AppColors.warning
                              : AppColors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          contract.deadline != null
                              ? (contract.status == ContractStatus.completed ||
                                        contract.status ==
                                            ContractStatus.cancelled
                                    ? 'Deadline: ${_formatDate(contract.deadline!)}'
                                    : DateTime.now().isAfter(contract.deadline!)
                                    ? 'Due: ${_formatDate(contract.deadline!)} (Overdue)'
                                    : 'Due: ${_formatDate(contract.deadline!)} (${contract.deadline!.difference(DateTime.now()).inDays}d left)')
                              : 'Created: ${_formatDate(contract.createdAt)} • Flexible',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 11.5,
                            color:
                                contract.deadline != null &&
                                    DateTime.now().isAfter(
                                      contract.deadline!,
                                    ) &&
                                    contract.status !=
                                        ContractStatus.completed &&
                                    contract.status != ContractStatus.cancelled
                                ? AppColors.warning
                                : AppColors.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 20,
                      color: AppColors.outlineVariant,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(ContractStatus status) {
    Color bg;
    Color fg;
    String label;
    IconData? icon;

    switch (status) {
      case ContractStatus.created:
        bg = AppColors.surfaceContainerHigh;
        fg = AppColors.onSurfaceVariant;
        label = 'CREATED';
        break;
      case ContractStatus.funded:
        bg = AppColors.warning.withValues(alpha: 0.15);
        fg = AppColors.warning;
        label = 'FUNDED';
        icon = Icons.lock_rounded;
        break;
      case ContractStatus.inProgress:
        bg = AppColors.primaryContainer.withValues(alpha: 0.15);
        fg = AppColors.primaryContainer;
        label = 'IN PROGRESS';
        icon = Icons.trending_up_rounded;
        break;
      case ContractStatus.completed:
        bg = AppColors.success.withValues(alpha: 0.15);
        fg = AppColors.success;
        label = 'COMPLETED';
        icon = Icons.check_circle_rounded;
        break;
      case ContractStatus.disputed:
        bg = AppColors.error.withValues(alpha: 0.15);
        fg = AppColors.error;
        label = 'DISPUTED';
        icon = Icons.warning_amber_rounded;
        break;
      case ContractStatus.cancelled:
        bg = AppColors.surfaceContainerHighest;
        fg = AppColors.outline;
        label = 'CANCELLED';
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 10, color: fg),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: GoogleFonts.plusJakartaSans(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: fg,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime dt) {
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  /// Accent colour for a contract's currency. Unverified mints use the error
  /// colour so they never visually pass for a recognised token.
  Color _currencyColor(EscrowCurrency currency) {
    switch (currency) {
      case EscrowCurrency.sol:
        return AppColors.onSurface;
      case EscrowCurrency.usdc:
        return const Color(0xFF2775CA);
      case EscrowCurrency.skr:
        return const Color(0xFF6750A4);
      case EscrowCurrency.unknown:
        return AppColors.error;
    }
  }

  /// Compact figure for the summary card: "1.2k" above 1000, else up to two
  /// decimals with trailing zeros trimmed.
}

class _NewContractScreen extends StatefulWidget {
  const _NewContractScreen();

  @override
  State<_NewContractScreen> createState() => _NewContractScreenState();
}

class _NewContractScreenState extends State<_NewContractScreen> {
  bool _stellar = true;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('New contract')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Payment network', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('Choose where this contract will hold and release payment.'),
        const SizedBox(height: 16),
        for (final (stellar, label, description) in [
          (true, 'Stellar Testnet', 'USDC · Varial'),
          (false, 'Solana Devnet', 'SOL, USDC, SKR · Mobile Wallet Adapter'),
        ])
          Card(
            child: ListTile(
              selected: _stellar == stellar,
              title: Text(label),
              subtitle: Text(description),
              trailing: Icon(
                _stellar == stellar
                    ? Icons.radio_button_checked
                    : Icons.radio_button_off,
              ),
              onTap: () => setState(() => _stellar = stellar),
            ),
          ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => Navigator.of(context).pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => _stellar
                  ? const StellarJobCreateScreen()
                  : const CreateContractScreen(),
            ),
          ),
          child: const Text('Continue'),
        ),
      ],
    ),
  );
}
