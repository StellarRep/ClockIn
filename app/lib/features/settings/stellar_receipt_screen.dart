import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class StellarReceiptScreen extends StatefulWidget {
  const StellarReceiptScreen({super.key, required this.endpoint, this.client});

  static const configuredUrl = String.fromEnvironment(
    'CLOCKIN_STELLAR_RECEIPT_URL',
  );

  static Uri? get configuredEndpoint {
    final url = Uri.tryParse(configuredUrl);
    if (url == null ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      return null;
    }
    final localDebug =
        kDebugMode &&
        url.scheme == 'http' &&
        (url.host == '127.0.0.1' || url.host == 'localhost');
    if (url.host.isEmpty || (url.scheme != 'https' && !localDebug)) return null;
    return url.resolve('/api/receipt');
  }

  final Uri endpoint;
  final http.Client? client;

  @override
  State<StellarReceiptScreen> createState() => _StellarReceiptScreenState();
}

class _StellarReceiptScreenState extends State<StellarReceiptScreen> {
  final _reference = TextEditingController();
  late final http.Client _client;
  bool _loading = false;
  String? _status;
  _ReceiptReference? _verified;

  @override
  void initState() {
    super.initState();
    _client = widget.client ?? http.Client();
  }

  @override
  void dispose() {
    if (widget.client == null) _client.close();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _status = null;
      _verified = null;
    });

    String? status;
    _ReceiptReference? verified;
    try {
      final reference = _ReceiptReference.parse(_reference.text);
      final response = await _client
          .post(
            widget.endpoint,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(reference.toJson()),
          )
          .timeout(const Duration(seconds: 20));

      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic>) {
        status = 'ClockIn returned an invalid result.';
      } else if (response.statusCode != 200) {
        final error = data['error'];
        status = error is String && error.length <= 300
            ? error
            : 'ClockIn could not verify this receipt.';
      } else if (data['status'] == 'verified' && reference.matches(data)) {
        verified = reference;
      } else {
        status = switch (data['status']) {
          'unconfirmed' => 'Stellar has yet to confirm this release.',
          'failed' => 'The Stellar release failed.',
          _ => 'The verified payout details did not match this receipt.',
        };
      }
    } on FormatException catch (error) {
      status = error.message;
    } catch (_) {
      status = 'Could not reach ClockIn. Check its connection and try again.';
    }

    if (!mounted) return;
    setState(() {
      _status = status;
      _verified = verified;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final receipt = _verified;
    return Scaffold(
      appBar: AppBar(title: const Text('Stellar receipt')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Stellar Testnet'),
          const SizedBox(height: 12),
          TextField(
            controller: _reference,
            enabled: !_loading,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'Receipt reference',
              hintText: 'Paste the receipt from ClockIn',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {
              _status = null;
              _verified = null;
            }),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _loading ? null : _verify,
            child: Text(_loading ? 'Checking Stellar…' : 'Verify receipt'),
          ),
          if (_status case final message?) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(message)),
          ],
          if (receipt != null) ...[
            const SizedBox(height: 20),
            Semantics(
              liveRegion: true,
              child: Text(
                'Verified ${receipt.displayAmount} USDC',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            ),
            const SizedBox(height: 12),
            const Text('Escrow contract'),
            SelectableText(receipt.escrow),
            const SizedBox(height: 12),
            const Text('Worker'),
            SelectableText(receipt.worker),
            const SizedBox(height: 12),
            const Text('Release transaction'),
            SelectableText(receipt.hash),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copy Stellar Explorer link'),
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(
                    text:
                        'https://stellar.expert/explorer/testnet/tx/${receipt.hash}',
                  ),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Stellar Explorer link copied'),
                    ),
                  );
                }
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _ReceiptReference {
  const _ReceiptReference(this.hash, this.escrow, this.worker, this.amount);

  final String hash;
  final String escrow;
  final String worker;
  final String amount;

  factory _ReceiptReference.parse(String text) {
    Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      throw const FormatException('Paste a receipt reference from ClockIn.');
    }
    if (data
        case {
          'hash': final String hash,
          'escrow': final String escrow,
          'worker': final String worker,
          'amount': final String amount,
        }
        when RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) &&
            RegExp(r'^C[A-Z2-7]{55}$').hasMatch(escrow) &&
            RegExp(r'^G[A-Z2-7]{55}$').hasMatch(worker) &&
            RegExp(r'^[1-9][0-9]{0,38}$').hasMatch(amount)) {
      return _ReceiptReference(hash, escrow, worker, amount);
    }
    throw const FormatException(
      'This receipt reference is missing valid Stellar payout details.',
    );
  }

  Map<String, String> toJson() => {
    'hash': hash,
    'escrow': escrow,
    'worker': worker,
    'amount': amount,
  };

  bool matches(Map<String, dynamic> data) =>
      data['network'] == 'testnet' &&
      data['asset'] == 'USDC' &&
      data['hash'] == hash &&
      data['escrow'] == escrow &&
      data['worker'] == worker &&
      data['amountBaseUnits'] == amount;

  String get displayAmount {
    final units = amount.padLeft(8, '0');
    final whole = units.substring(0, units.length - 7);
    final fraction = units
        .substring(units.length - 7)
        .replaceFirst(RegExp(r'0+$'), '');
    return fraction.isEmpty ? whole : '$whole.$fraction';
  }
}
