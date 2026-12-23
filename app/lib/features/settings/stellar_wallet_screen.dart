import '../../core/stellar/stellar_usdc_readiness.dart';
import '../../core/stellar/stellar_job.dart';
import 'package:flutter/services.dart';
import '../stellar_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/stellar/stellar_signing_request.dart';
import '../../core/stellar/stellar_wallet.dart';
import '../stellar_pairing_help.dart';

final _snapshot = FutureProvider.autoDispose
    .family<StellarAccountReadiness, String>(
      (ref, address) =>
          ref.watch(stellarUsdcReadinessProvider).walletSnapshot(address),
    );

class StellarWalletScreen extends ConsumerStatefulWidget {
  const StellarWalletScreen({super.key, this.onJobs});
  final VoidCallback? onJobs;

  @override
  ConsumerState<StellarWalletScreen> createState() =>
      _StellarWalletScreenState();
}

class _StellarWalletScreenState extends ConsumerState<StellarWalletScreen> {
  String? _message;

  Future<void> _run(Future<void> Function() operation) async {
    setState(() => _message = null);
    try {
      await operation();
    } on StellarWalletException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Could not reach Varial. Check your connection and try again.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(stellarWalletProvider);
    return Scaffold(
      appBar: const StellarHeader('Wallet'),
      body: ListenableBuilder(
        listenable: wallet,
        builder: (context, _) {
          final address = wallet.address;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (address != null)
                _Balance(address: address)
              else
                StellarPanel(
                  title: 'Connect your wallet',
                  description:
                      'Select Testnet in Varial, then approve the connection. You’ll review and sign each transaction in Varial.',
                  action: FilledButton.icon(
                    onPressed: wallet.busy ? null : () => _run(wallet.connect),
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                    label: const Text('Connect Varial'),
                  ),
                ),
              if (address != null) ...[
                const SizedBox(height: 20),
                Text(
                  'Public address',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                SelectableText(address),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: address));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Stellar address copied.'),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy address'),
                ),
                const SizedBox(height: 16),
                if (widget.onJobs != null)
                  ElevatedButton(
                    onPressed: widget.onJobs,
                    child: const Text('View jobs'),
                  ),
                TextButton(
                  onPressed: wallet.busy ? null : () => _run(wallet.disconnect),
                  child: const Text('Disconnect'),
                ),
              ],
              if (wallet.busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                const Text('Waiting for Varial.'),
                if (wallet.pairingUri case final uri?)
                  StellarPairingHelp(uri: uri),
              ],
              if (_message case final message?) ...[
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(message)),
              ],
              const SizedBox(height: 20),
              Text(
                'Before you start',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              const Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.science_outlined),
                      title: Text('Test funds only'),
                      subtitle: Text(
                        'Testnet USDC and XLM have no real monetary value.',
                      ),
                    ),
                    Divider(),
                    ListTile(
                      leading: Icon(Icons.toll_outlined),
                      title: Text('USDC and XLM'),
                      subtitle: Text(
                        'Enable Circle USDC in both wallets. Keep XLM available for network fees.',
                      ),
                    ),
                    Divider(),
                    ListTile(
                      leading: Icon(Icons.lock_outline),
                      title: Text('Wallet approval'),
                      subtitle: Text(
                        'ClockIn may ask you to sign a message to access private jobs. Never share your secret key.',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Balance extends ConsumerWidget {
  const _Balance({required this.address});
  final String address;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _snapshot(address);
    final state = ref.watch(provider);
    final account = state.valueOrNull;
    final amount = account?.spendableUsdcUnits;
    final xlm = account?.spendableXlmStroops;
    return StellarPanel(
      title: amount == null
          ? 'Varial connected'
          : '${formatStellarUsdc(amount)} USDC',
      description: [
        if (amount != null) 'Available · Varial connected',
        if (xlm != null) '${formatStellarUsdc(xlm)} XLM above reserve',
        if (account != null && account.issues.isEmpty)
          'USDC trustline authorized',
        if (account != null)
          for (final issue in account.issues) issue.guidance,
        if (state.isLoading) 'Checking Stellar Testnet…',
        if (state.hasError) 'Could not load balance.',
      ].join('\n'),
      action: FilledButton.icon(
        onPressed: () => ref.invalidate(provider),
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh balance'),
      ),
    );
  }
}
