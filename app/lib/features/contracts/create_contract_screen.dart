import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:solana/solana.dart';
import '../../core/database/app_database.dart' hide WorkerProfile, Review, EscrowContract;
import '../../core/models/escrow_contract.dart';
import '../../core/providers/app_providers.dart';
import '../../core/solana/reputation_errors.dart';
import '../../core/services/sol_price_service.dart';
import '../../core/solana/contract_service.dart';
import '../wallet_connect/connect_wallet_screen.dart';
import '../../core/theme/app_colors.dart';
import '../../core/widgets/qr_scanner_sheet.dart';
import 'contract_detail_screen.dart';

class CreateContractScreen extends ConsumerStatefulWidget {
  final String? initialWorkerAddress;

  const CreateContractScreen({
    super.key,
    this.initialWorkerAddress,
  });

  @override
  ConsumerState<CreateContractScreen> createState() => _CreateContractScreenState();
}

class _CreateContractScreenState extends ConsumerState<CreateContractScreen> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _workerController;
  late final TextEditingController _contractIdController;
  late final TextEditingController _amountController;
  late final TextEditingController _termsController;

  DateTime? _selectedDeadline;
  int _selectedPresetDays = 7;
  bool _isSubmitting = false;
  EscrowCurrency _currency = EscrowCurrency.sol;
  bool get _isToken => _currency != EscrowCurrency.sol;
  String? _errorMessage;
  bool _errorIsNetwork = false;
  int? _activeDraftId;

  static String _generateContractId() {
    final randomSuffix = (Random().nextInt(900000) + 100000).toString();
    return 'ctr-$randomSuffix';
  }

  @override
  void initState() {
    super.initState();
    _workerController = TextEditingController(text: widget.initialWorkerAddress ?? '');
    _contractIdController = TextEditingController(text: _generateContractId());
    _amountController = TextEditingController(text: '0.5');
    _termsController = TextEditingController();
    _selectedDeadline = DateTime.now().add(const Duration(days: 7));
  }

  @override
  void dispose() {
    _workerController.dispose();
    _contractIdController.dispose();
    _amountController.dispose();
    _termsController.dispose();
    super.dispose();
  }

  void _selectPresetDays(int days) {
    HapticFeedback.selectionClick();
    setState(() {
      _selectedPresetDays = days;
      if (days == 0) {
        _selectedDeadline = null;
      } else {
        _selectedDeadline = DateTime.now().add(Duration(days: days));
      }
    });
  }

  Future<void> _pickCustomDeadline() async {
    final now = DateTime.now();
    final firstDate = now.add(const Duration(hours: 1));
    final initialDate = _selectedDeadline != null && _selectedDeadline!.isAfter(firstDate)
        ? _selectedDeadline!
        : now.add(const Duration(days: 7));

    final pickedDate = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: now.add(const Duration(days: 365 * 3)),
      helpText: 'SELECT CONTRACT DEADLINE',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.light(
              primary: AppColors.primaryContainer,
              onPrimary: Colors.white,
              surface: AppColors.surfaceContainerLowest,
              onSurface: AppColors.onSurface,
            ),
          ),
          child: child!,
        );
      },
    );

    if (pickedDate != null) {
      final deadlineWithTime = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        23,
        59,
        59,
      );
      setState(() {
        _selectedPresetDays = -1;
        _selectedDeadline = deadlineWithTime;
      });
      HapticFeedback.selectionClick();
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && data!.text!.trim().isNotEmpty) {
      setState(() {
        _workerController.text = data.text!.trim();
      });
    }
  }

  Future<void> _scanWorkerAddressQr() async {
    final result = await QrScannerSheet.show(
      context,
      title: 'Scan Worker QR',
      hintText: 'Scan worker wallet address or Solana Pay code',
    );
    if (result != null && mounted) {
      if (result.solanaAddress != null) {
        setState(() {
          _workerController.text = result.solanaAddress!;
          if (result.amountSol != null && _amountController.text.trim().isEmpty) {
            _amountController.text = result.amountSol.toString();
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Scanned address: ${result.solanaAddress!.substring(0, 4)}…${result.solanaAddress!.substring(result.solanaAddress!.length - 4)}',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Unrecognized QR payload: ${result.raw}'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _handleSaveDraft() async {
    final workerAddress = _workerController.text.trim();
    final contractId = _contractIdController.text.trim();
    final amountSol = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final termsText = _termsController.text.trim();
    final deadlineUnix = _selectedDeadline != null
        ? _selectedDeadline!.millisecondsSinceEpoch ~/ 1000
        : 0;

    if (contractId.isEmpty || workerAddress.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter worker address and contract ID to save draft.')),
      );
      return;
    }

    final repo = ref.read(contractRepositoryProvider);
    final savedId = await repo.saveDraftContract(
      id: _activeDraftId,
      contractId: contractId,
      workerAddress: workerAddress,
      amountSol: amountSol,
      termsText: termsText.isNotEmpty ? termsText : null,
      deadline: BigInt.from(deadlineUnix),
      isToken: _isToken,
      tokenMint: _currency.mintAddress,
    );
    setState(() {
      _activeDraftId = savedId;
    });

    if (mounted) {
      HapticFeedback.lightImpact();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.primary,
          content: Text('Contract draft saved locally in Drift SQLite.'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  void _showDraftContractsSheet(BuildContext context, List<DraftContract> drafts) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceContainerLowest,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: AppColors.outlineVariant,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.drafts_rounded, size: 20, color: AppColors.primary),
                      const SizedBox(width: 8),
                      Text(
                        'Saved Offline Drafts',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: AppColors.onSurface,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${drafts.length} ${drafts.length == 1 ? 'draft' : 'drafts'}',
                      style: GoogleFonts.plusJakartaSans(
                        color: AppColors.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Stored locally in SQLite via Drift. Tap a draft to resume creating or delete drafts you no longer need.',
                style: GoogleFonts.plusJakartaSans(
                  fontSize: 12,
                  color: AppColors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: drafts.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final draft = drafts[index];
                    final dateStr = DateFormat.yMMMd().add_jm().format(draft.createdAt);
                    return Container(
                      decoration: BoxDecoration(
                        color: AppColors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _activeDraftId == draft.id
                              ? AppColors.primary
                              : AppColors.surfaceContainerHighest,
                        ),
                      ),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        title: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.primaryContainer.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                draft.contractId,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              draft.isToken
                                  ? (draft.amountSol == draft.amountSol.roundToDouble()
                                      ? '${draft.amountSol.toInt()} \$SKR'
                                      : '${draft.amountSol.toStringAsFixed(2)} \$SKR')
                                  : '${draft.amountSol} SOL',
                              style: GoogleFonts.jetBrainsMono(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: AppColors.onSurface,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const SizedBox(height: 4),
                            Text(
                              'Worker: ${draft.workerAddress.length > 12 ? "${draft.workerAddress.substring(0, 6)}…${draft.workerAddress.substring(draft.workerAddress.length - 6)}" : draft.workerAddress}',
                              style: GoogleFonts.jetBrainsMono(fontSize: 11),
                            ),
                            if (draft.termsText != null && draft.termsText!.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                draft.termsText!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.plusJakartaSans(
                                  fontSize: 11,
                                  color: AppColors.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 2),
                            Text(
                              dateStr,
                              style: GoogleFonts.plusJakartaSans(
                                fontSize: 10,
                                color: AppColors.outline,
                              ),
                            ),
                          ],
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, color: AppColors.error, size: 20),
                          tooltip: 'Delete draft',
                          onPressed: () async {
                            final repo = ref.read(contractRepositoryProvider);
                            await repo.deleteDraftContract(draft.id);
                            if (_activeDraftId == draft.id) {
                              setState(() {
                                _activeDraftId = null;
                              });
                            }
                            if (sheetContext.mounted) {
                              Navigator.of(sheetContext).pop();
                            }
                          },
                        ),
                        onTap: () {
                          setState(() {
                            _activeDraftId = draft.id;
                            // Drafts are only ever written by this screen, so
                            // an unrecognised mint means a corrupted row: fall
                            // back to SOL rather than leaving a currency with
                            // no mint selected, which would fail at signing.
                            final restored = EscrowCurrency.fromMintOrToken(
                              isToken: draft.isToken,
                              tokenMint: draft.tokenMint,
                            );
                            _currency = restored.isRecognised
                                ? restored
                                : EscrowCurrency.sol;
                            _contractIdController.text = draft.contractId;
                            _workerController.text = draft.workerAddress;
                            _amountController.text = draft.amountSol.toString();
                            _termsController.text = draft.termsText ?? '';
                            if (draft.deadline > BigInt.zero) {
                              _selectedDeadline = DateTime.fromMillisecondsSinceEpoch(
                                draft.deadline.toInt() * 1000,
                                isUtc: true,
                              ).toLocal();
                              _selectedPresetDays = -1;
                            } else {
                              _selectedDeadline = null;
                              _selectedPresetDays = 0;
                            }
                          });
                          Navigator.of(sheetContext).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Loaded draft "${draft.contractId}" from Drift cache.'),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String? _validateAddress(String? val, String? currentWallet) {
    if (val == null || val.trim().isEmpty) {
      return 'Worker address is required';
    }
    final trimmed = val.trim();
    try {
      Ed25519HDPublicKey.fromBase58(trimmed);
    } catch (_) {
      return 'Invalid Solana public key format';
    }
    if (currentWallet != null && trimmed.toLowerCase() == currentWallet.toLowerCase()) {
      return 'You cannot hire your own wallet address';
    }
    return null;
  }

  void _showReviewModal(BuildContext context, String currentWallet) {
    if (!_formKey.currentState!.validate()) return;

    final workerAddress = _workerController.text.trim();
    final contractId = _contractIdController.text.trim();
    final termsText = _termsController.text.trim();
    final amountSol = double.tryParse(_amountController.text.trim()) ?? 0.0;
    final termsHash = ContractService.computeTermsHash(termsText);
    final termsHashHex = termsHash.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (modalContext) => StatefulBuilder(
        builder: (ctx, setModalState) {
          return Container(
            decoration: const BoxDecoration(
              color: AppColors.surfaceContainerLowest,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            padding: EdgeInsets.fromLTRB(
              20,
              16,
              20,
              MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppColors.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Review & Lock Funds',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.onSurface,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.warningContainer.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Step 2 of 2',
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.warning,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Amount Callout
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AppColors.primaryContainer.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: AppColors.primaryContainer.withValues(alpha: 0.2),
                    ),
                  ),
                  child: Column(
                    children: [
                      Text(
                        'ESCROW AMOUNT (${_currency.symbol})',
                        style: GoogleFonts.plusJakartaSans(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _currency == EscrowCurrency.sol
                            ? '${amountSol.toStringAsFixed(2)} SOL'
                            : (amountSol == amountSol.roundToDouble()
                                ? '${amountSol.toInt()} ${_currency.symbol}'
                                : '${amountSol.toStringAsFixed(2)} ${_currency.symbol}'),
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: AppColors.onSurface,
                        ),
                      ),
                      Text(
                        _currency == EscrowCurrency.usdc
                            ? 'USD Coin • SPL Token (6 Decimals)'
                            : (_currency == EscrowCurrency.skr
                                ? 'Seeker Ecosystem SPL Token • 6 Decimals'
                                : formatSolUsd(amountSol,
                                        ref.watch(solUsdPriceProvider).valueOrNull) ??
                                    'Native SOL'),
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Review items
                _buildReviewItem('Currency', _currency.displayName),
                if (_isToken && _currency.mintAddress != null) ...[
                  const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                  _buildReviewItem(
                    'Token Mint',
                    '${_currency.mintAddress!.substring(0, 6)}…${_currency.mintAddress!.substring(_currency.mintAddress!.length - 4)}',
                    isMono: true,
                  ),
                ],
                const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                _buildReviewItem('Contract ID', contractId, isMono: true),
                const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                _buildReviewItem(
                  'Worker',
                  '${workerAddress.substring(0, 6)}…${workerAddress.substring(workerAddress.length - 6)}',
                  isMono: true,
                ),
                Consumer(
                  builder: (context, ref, _) {
                    final att = ref.watch(seekerAttestationProvider(workerAddress)).valueOrNull;
                    if (att != null && att.isAttested) {
                      return Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE8F8F0),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.shield_rounded, size: 12, color: Color(0xFF1F9D5B)),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Seeker Attested • ${att.guardianName}',
                                    style: GoogleFonts.jetBrainsMono(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: const Color(0xFF0B5E36),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),
                const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                _buildReviewItem(
                  'Terms',
                  termsText,
                  maxLines: 2,
                ),
                const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                _buildReviewItem(
                  'SHA-256 Terms Hash',
                  '${termsHashHex.substring(0, 8)}…${termsHashHex.substring(termsHashHex.length - 8)}',
                  isMono: true,
                ),
                const Divider(height: 16, color: AppColors.surfaceContainerHigh),
                _buildReviewItem(
                  'Deadline',
                  _selectedDeadline != null
                      ? '${DateFormat.yMMMd().format(_selectedDeadline!)} (${_selectedDeadline!.difference(DateTime.now()).inDays.clamp(0, 9999)}d remaining)'
                      : 'None (Flexible / Open-Ended)',
                ),

                const SizedBox(height: 20),

                if (_errorMessage != null) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _errorIsNetwork ? Icons.wifi_off_rounded : Icons.error_outline_rounded,
                          size: 18,
                          color: AppColors.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 12,
                              color: AppColors.error,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Nothing was signed or sent, so the details can be kept
                  // and signed once the connection is back.
                  if (_errorIsNetwork)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('save-draft-after-network-error'),
                        onPressed: () async {
                          await _handleSaveDraft();
                          if (modalContext.mounted) Navigator.of(modalContext).pop();
                        },
                        icon: const Icon(Icons.save_outlined, size: 18),
                        label: const Text('Save as offline draft'),
                      ),
                    ),
                  const SizedBox(height: 12),
                ],

                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    onPressed: _isSubmitting
                        ? null
                        : () async {
                            setModalState(() {
                              _isSubmitting = true;
                              _errorMessage = null;
                              _errorIsNetwork = false;
                            });
                            setState(() => _isSubmitting = true);

                            try {
                              final wallet = ref.read(walletStateProvider);
                              final walletAdapter = ref.read(walletAdapterProvider);
                              final contractRepo = ref.read(contractRepositoryProvider);

                              if (!wallet.isConnected || wallet.publicKey == null) {
                                throw Exception('Please connect your Solana wallet first.');
                              }

                              if (_isToken) {
                                final baseUnits = BigInt.from((amountSol * _currency.divisor).round());
                                await contractRepo.createAndFund(
                                  contractId: contractId,
                                  workerAddress: workerAddress,
                                  amountLamports: baseUnits,
                                  termsText: termsText,
                                  deadline: _selectedDeadline,
                                  employer: wallet.publicKey!,
                                  walletAdapter: walletAdapter,
                                  isToken: true,
                                  tokenMint: _currency.mintAddress!,
                                );
                              } else {
                                final lamports = BigInt.from((amountSol * 1e9).round());
                                await contractRepo.createAndFund(
                                  contractId: contractId,
                                  workerAddress: workerAddress,
                                  amountLamports: lamports,
                                  termsText: termsText,
                                  deadline: _selectedDeadline,
                                  employer: wallet.publicKey!,
                                  walletAdapter: walletAdapter,
                                  isToken: false,
                                );
                              }

                              if (_activeDraftId != null) {
                                await contractRepo.deleteDraftContract(_activeDraftId!);
                              }

                              if (modalContext.mounted) {
                                Navigator.of(modalContext).pop();
                              }
                              if (context.mounted) {
                                Navigator.of(context).pushReplacement(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        ContractDetailScreen(contractId: contractId),
                                  ),
                                );
                              }
                            } catch (e) {
                              final offline = e is ReputationException &&
                                  e.kind == ReputationErrorKind.network;
                              setModalState(() {
                                _isSubmitting = false;
                                _errorMessage = e.toString();
                                _errorIsNetwork = offline;
                              });
                              setState(() {
                                _isSubmitting = false;
                                _errorMessage = e.toString();
                                _errorIsNetwork = offline;
                              });
                            }
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primaryContainer,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: _isSubmitting
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.5,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            _isToken
                                ? 'Sign & Lock ${amountSol == amountSol.roundToDouble() ? amountSol.toInt() : amountSol} ${_currency.symbol}'
                                : 'Sign & Lock $amountSol SOL',
                            style: GoogleFonts.plusJakartaSans(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildReviewItem(String label, String value, {bool isMono = false, int maxLines = 1}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 13,
            color: AppColors.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            value,
            maxLines: maxLines,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            style: isMono
                ? GoogleFonts.jetBrainsMono(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurface,
                  )
                : GoogleFonts.plusJakartaSans(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.onSurface,
                  ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(walletStateProvider);
    final currentAddress = wallet.address;
    final draftsAsync = ref.watch(draftContractsProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceContainerLowest,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded, color: AppColors.onSurface),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Create Contract',
          style: GoogleFonts.plusJakartaSans(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: AppColors.onSurface,
          ),
        ),
        actions: [
          draftsAsync.when(
            data: (drafts) => drafts.isNotEmpty
                ? Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Center(
                      child: ActionChip(
                        avatar: const Icon(Icons.drafts_outlined, size: 14, color: AppColors.primary),
                        label: Text(
                          'Drafts (${drafts.length})',
                          style: GoogleFonts.plusJakartaSans(fontWeight: FontWeight.w700, fontSize: 11),
                        ),
                        backgroundColor: AppColors.surfaceContainerLow,
                        side: BorderSide(color: AppColors.primary.withValues(alpha: 0.3)),
                        onPressed: () {
                          HapticFeedback.selectionClick();
                          _showDraftContractsSheet(context, drafts);
                        },
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
            loading: () => const SizedBox.shrink(),
            error: (_, _) => const SizedBox.shrink(),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Step 1 of 2',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!wallet.isConnected)
              OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const ConnectWalletScreen(closeOnConnect: true),
                )),
                icon: const Icon(Icons.account_balance_wallet_outlined),
                label: const Text('Connect Solana wallet'),
              ),
            // Instructions Banner
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.info_outline_rounded,
                      size: 20, color: AppColors.primaryContainer),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Locked funds will stay safely inside the Solana escrow vault until you approve completion and release payment.',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 12,
                        color: AppColors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_activeDraftId != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.tertiaryContainer.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.tertiary.withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.edit_note_rounded, size: 18, color: AppColors.tertiary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Editing loaded offline draft (ID #$_activeDraftId)',
                        style: GoogleFonts.plusJakartaSans(
                          color: AppColors.onSurface,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _activeDraftId = null;
                          _contractIdController.text = _generateContractId();
                          _workerController.clear();
                          _amountController.text = '0.5';
                          _termsController.clear();
                        });
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Clear', style: TextStyle(color: AppColors.error, fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 20),

            // Worker Address Field
            Text(
              'Worker Solana Address',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            TextFormField(
              controller: _workerController,
              validator: (val) => _validateAddress(val, currentAddress),
              style: GoogleFonts.jetBrainsMono(fontSize: 13),
              decoration: InputDecoration(
                hintText: 'e.g. 4ojA…VAqq',
                hintStyle: GoogleFonts.jetBrainsMono(fontSize: 13, color: AppColors.outline),
                filled: true,
                fillColor: AppColors.surfaceContainerLowest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 20, color: AppColors.primaryContainer),
                      onPressed: _scanWorkerAddressQr,
                      tooltip: 'Scan QR code',
                    ),
                    IconButton(
                      icon: const Icon(Icons.content_paste_rounded, size: 20),
                      onPressed: _pasteFromClipboard,
                      tooltip: 'Paste address',
                    ),
                  ],
                ),
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _workerController,
              builder: (context, value, _) {
                final address = value.text.trim();
                bool isValid = false;
                try {
                  Ed25519HDPublicKey.fromBase58(address);
                  isValid = true;
                } catch (_) {
                  isValid = false;
                }
                if (!isValid) return const SizedBox.shrink();

                return Consumer(
                  builder: (context, ref, _) {
                    final attestationAsync = ref.watch(seekerAttestationProvider(address));
                    final attestation = attestationAsync.valueOrNull;
                    final isAttested = attestation?.isAttested ?? false;
                    final stakedAmt = (attestation?.stakedAmount ?? 0) >= 1.0
                        ? '${attestation!.stakedAmount.toStringAsFixed(0)} \$SKR'
                        : r'250 $SKR';

                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: isAttested ? const Color(0xFFE8F8F0) : AppColors.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isAttested
                                ? const Color(0xFF1F9D5B).withValues(alpha: 0.3)
                                : AppColors.outlineVariant.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isAttested ? Icons.shield_rounded : Icons.shield_outlined,
                              size: 16,
                              color: isAttested ? const Color(0xFF1F9D5B) : AppColors.outline,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                isAttested
                                    ? 'Seeker Attested Worker • $stakedAmt Staked (${attestation?.guardianName ?? "Guardian"})'
                                    : r'Unverified Worker • No active $SKR stake detected',
                                style: GoogleFonts.plusJakartaSans(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: isAttested ? const Color(0xFF0B5E36) : AppColors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 18),

            // Escrow Currency Selection
            Text(
              'Escrow Currency',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _buildCurrencyTab(
                    symbol: 'SOL',
                    subtitle: 'Native',
                    icon: Icons.account_balance_wallet_rounded,
                    isSelected: _currency == EscrowCurrency.sol,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _currency = EscrowCurrency.sol;
                        if (_amountController.text == '500' || _amountController.text == '50') {
                          _amountController.text = '0.5';
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildCurrencyTab(
                    symbol: 'USDC',
                    subtitle: 'USD Coin',
                    icon: Icons.attach_money_rounded,
                    isSelected: _currency == EscrowCurrency.usdc,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _currency = EscrowCurrency.usdc;
                        if (_amountController.text == '0.5' || _amountController.text == '500') {
                          _amountController.text = '50';
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildCurrencyTab(
                    symbol: r'$SKR',
                    subtitle: 'Seeker',
                    icon: Icons.shield_rounded,
                    isSelected: _currency == EscrowCurrency.skr,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _currency = EscrowCurrency.skr;
                        if (_amountController.text == '0.5' || _amountController.text == '50') {
                          _amountController.text = '500';
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),

            // Escrow Amount Field
            Text(
              'Escrow Amount (${_currency.symbol})',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            TextFormField(
              controller: _amountController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              validator: (val) {
                if (val == null || val.trim().isEmpty) return 'Amount is required';
                final num = double.tryParse(val.trim());
                if (num == null || num <= 0) {
                  return 'Enter a valid amount > 0 ${_currency.symbol}';
                }
                return null;
              },
              style: GoogleFonts.jetBrainsMono(fontSize: 15, fontWeight: FontWeight.w600),
              decoration: InputDecoration(
                prefixIcon: Icon(
                  _currency == EscrowCurrency.usdc
                      ? Icons.attach_money_rounded
                      : (_currency == EscrowCurrency.skr
                          ? Icons.shield_outlined
                          : Icons.account_balance_wallet_outlined),
                  size: 20,
                  color: _isToken ? AppColors.primary : null,
                ),
                suffixText: _currency.symbol,
                suffixStyle: GoogleFonts.jetBrainsMono(
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary,
                ),
                filled: true,
                fillColor: AppColors.surfaceContainerLowest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
              ),
            ),
            const SizedBox(height: 18),

            // Terms & Scope Field
            Text(
              'Contract Scope & Deliverables',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'This text will be SHA-256 hashed and permanently anchored on-chain.',
              style: GoogleFonts.plusJakartaSans(fontSize: 11.5, color: AppColors.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            TextFormField(
              controller: _termsController,
              maxLines: 4,
              validator: (val) {
                if (val == null || val.trim().isEmpty) return 'Contract terms are required';
                return null;
              },
              style: GoogleFonts.plusJakartaSans(fontSize: 13.5),
              decoration: InputDecoration(
                hintText: 'e.g. Design & implement Solana wallet connection in Flutter app with unit tests.',
                hintStyle: GoogleFonts.plusJakartaSans(fontSize: 13, color: AppColors.outline),
                filled: true,
                fillColor: AppColors.surfaceContainerLowest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: AppColors.outlineVariant.withValues(alpha: 0.4)),
                ),
              ),
            ),
            const SizedBox(height: 18),

            // Deadline Preset Chips & Variable Timeline
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'Contract Timeline & Deadline',
                    style: GoogleFonts.plusJakartaSans(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: _pickCustomDeadline,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.calendar_month_rounded, size: 15, color: AppColors.primary),
                        const SizedBox(width: 4),
                        Text(
                          'Pick Date',
                          style: GoogleFonts.plusJakartaSans(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  _buildPresetChip(0, 'Flexible (None)'),
                  const SizedBox(width: 8),
                  _buildPresetChip(1, '24 Hours'),
                  const SizedBox(width: 8),
                  _buildPresetChip(3, '3 Days'),
                  const SizedBox(width: 8),
                  _buildPresetChip(7, '7 Days'),
                  const SizedBox(width: 8),
                  _buildPresetChip(14, '14 Days'),
                  const SizedBox(width: 8),
                  _buildPresetChip(30, '30 Days'),
                  const SizedBox(width: 8),
                  _buildCustomDateChip(),
                ],
              ),
            ),
            const SizedBox(height: 10),
            _buildDeadlineSummaryCard(),
            const SizedBox(height: 28),

            // Continue Button
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: () => _showReviewModal(context, currentAddress ?? ''),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primaryContainer,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      'Review & Lock Funds',
                      style: GoogleFonts.plusJakartaSans(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.arrow_forward_rounded, size: 18),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                onPressed: _handleSaveDraft,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: Text(
                  _activeDraftId != null ? 'Update Offline Draft' : 'Save as Offline Draft',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  side: BorderSide(color: AppColors.primary.withValues(alpha: 0.5)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPresetChip(int days, String label) {
    final isSelected = _selectedPresetDays == days;
    return GestureDetector(
      onTap: () => _selectPresetDays(days),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primaryContainer : AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected
                ? AppColors.primaryContainer
                : AppColors.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: GoogleFonts.plusJakartaSans(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected ? Colors.white : AppColors.onSurface,
          ),
        ),
      ),
    );
  }

  Widget _buildCustomDateChip() {
    final isCustom = _selectedPresetDays == -1;
    return GestureDetector(
      onTap: _pickCustomDeadline,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: isCustom ? AppColors.primaryContainer : AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isCustom
                ? AppColors.primaryContainer
                : AppColors.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.event_available_rounded,
              size: 14,
              color: isCustom ? Colors.white : AppColors.primary,
            ),
            const SizedBox(width: 5),
            Text(
              isCustom && _selectedDeadline != null
                  ? DateFormat('MMM d, yyyy').format(_selectedDeadline!)
                  : 'Custom Date',
              style: GoogleFonts.plusJakartaSans(
                fontSize: 12,
                fontWeight: isCustom ? FontWeight.w700 : FontWeight.w500,
                color: isCustom ? Colors.white : AppColors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeadlineSummaryCard() {
    final hasDeadline = _selectedDeadline != null;
    final isCustom = _selectedPresetDays == -1;

    String headline;
    String subtext;
    IconData icon;
    Color accentColor;

    if (!hasDeadline) {
      headline = 'Open-Ended Timeline';
      subtext = 'No expiration date. Escrow funds stay locked until you approve deliverables or cancel.';
      icon = Icons.all_inclusive_rounded;
      accentColor = AppColors.primary;
    } else {
      final now = DateTime.now();
      final difference = _selectedDeadline!.difference(now);
      final daysRemaining = difference.inDays;
      final hoursRemaining = difference.inHours;
      final dateFormatted = DateFormat('EEE, MMM d, yyyy').format(_selectedDeadline!);

      if (isCustom) {
        headline = 'Target Completion: $dateFormatted';
      } else {
        headline = 'Deadline: $dateFormatted';
      }

      if (daysRemaining > 1) {
        subtext = '$daysRemaining days remaining • Deliverables due before this date.';
      } else if (hoursRemaining > 0) {
        subtext = 'Due in ~$hoursRemaining hours • Fast milestone sprint.';
      } else {
        subtext = 'Expires today at 23:59.';
      }
      icon = Icons.alarm_on_rounded;
      accentColor = AppColors.success;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accentColor.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: accentColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtext,
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 11.5,
                    color: AppColors.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          if (isCustom)
            GestureDetector(
              onTap: _pickCustomDeadline,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'Change',
                  style: GoogleFonts.plusJakartaSans(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCurrencyTab({
    required String symbol,
    required String subtitle,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primaryContainer.withValues(alpha: 0.1)
              : AppColors.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected
                ? AppColors.primary
                : AppColors.outlineVariant.withValues(alpha: 0.4),
            width: isSelected ? 1.8 : 1.0,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: isSelected ? AppColors.primary : AppColors.surfaceContainerHigh,
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: 14,
                color: isSelected ? Colors.white : AppColors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              symbol,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: isSelected ? AppColors.primary : AppColors.onSurface,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.plusJakartaSans(
                fontSize: 10,
                fontWeight: FontWeight.w500,
                color: AppColors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
