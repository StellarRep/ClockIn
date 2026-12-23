import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/stellar/stellar_wallet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class StellarPairingHelp extends ConsumerWidget {
  const StellarPairingHelp({super.key, required this.uri});

  final Uri uri;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(stellarWalletProvider);
    final deadline = wallet.pairingDeadline;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (deadline != null)
          StreamBuilder(
            stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
            builder: (context, _) {
              final remaining = deadline
                  .difference(DateTime.now())
                  .inSeconds
                  .clamp(0, 180);
              final seconds = (remaining % 60).toString().padLeft(2, '0');
              return Text(
                'Waiting for Varial · ${remaining ~/ 60}:$seconds',
                style: Theme.of(context).textTheme.titleMedium,
              );
            },
          ),
        Wrap(
          children: [
            FilledButton(
              onPressed: () async {
                try {
                  await wallet.reopenPairing();
                } catch (_) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Could not open Varial. Try the pairing link.',
                        ),
                      ),
                    );
                  }
                }
              },
              child: const Text('Open Varial'),
            ),
            TextButton(
              onPressed: wallet.cancelPairing,
              child: const Text('Cancel pairing'),
            ),
          ],
        ),
        const Text('Keep this link private. Paste it only into Varial.'),
        const Text(
          'If Varial opens without a prompt, copy the pairing link. '
          'In Varial, open the QR scanner and paste the link.',
        ),
        TextButton.icon(
          icon: const Icon(Icons.copy_outlined),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: uri.toString()));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Pairing link copied for Varial.'),
                ),
              );
            }
          },
          label: const Text('Copy pairing link'),
        ),
      ],
    );
  }
}
