import 'package:clockin/core/database/app_database.dart';
import 'package:clockin/core/stellar/stellar_job.dart';
import 'package:clockin/core/stellar/stellar_job_flow.dart';
import 'package:clockin/core/stellar/stellar_wallet.dart';
import 'package:clockin/features/contracts/stellar_jobs_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show KeyPair, StrKey;

final _client = KeyPair.random().accountId;
final _worker = KeyPair.random().accountId;
final _escrow = StrKey.encodeContractId(Uint8List(32));
const _id = 'clockin-00000000-0000-4000-8000-000000000001';
final _releaseHash = 'a' * 64;
const _channel = MethodChannel('com.clockin.clockin/device');

StellarJobRecord _job({required bool verified}) => StellarJobRecord(
  id: _id,
  network: stellarTestnet,
  asset: stellarUsdc,
  issuer: stellarUsdcIssuer,
  client: _client,
  worker: _worker,
  amountUnits: BigInt.from(20000000),
  escrowAddress: _escrow,
  stage: verified ? StellarJobStage.paid : StellarJobStage.released,
  createHash: '1' * 64,
  fundHash: '2' * 64,
  deliverHash: '3' * 64,
  approveHash: '4' * 64,
  releaseHash: _releaseHash,
  payoutUnits: verified ? BigInt.from(19940000) : null,
  updatedAt: DateTime.utc(2026, 12, 1),
);

class _Wallet extends StellarWallet {
  @override
  String? get address => null;
}

Future<void> _show(WidgetTester tester, StellarJobRecord job) async {
  tester.view.physicalSize = const Size(800, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stellarWalletProvider.overrideWithValue(_Wallet()),
        stellarJobProvider(_id).overrideWith((_) => Stream.value(job)),
      ],
      child: const MaterialApp(home: StellarJobScreen(id: _id)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('the shared receipt holds the public payout details only', () {
    final text = stellarReceiptShareText(_job(verified: true));
    expect(text, contains('Network: Stellar Testnet'));
    expect(text, contains('Worker received: 1.994 USDC'));
    expect(text, contains('Protocol fee: 0.006 USDC'));
    expect(text, contains('Escrow: $_escrow'));
    expect(
      text,
      contains(
        'Release transaction: https://stellar.expert/explorer/testnet/tx/$_releaseHash',
      ),
    );
    for (final private in [_client, _worker, '1' * 64, 'agreement']) {
      expect(text, isNot(contains(private)));
    }
  });

  testWidgets('a verified payout offers to share its receipt', (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );
    final job = _job(verified: true);
    await _show(tester, job);
    expect(find.text('Verified payout'), findsOneWidget);
    await tester.tap(find.text('Share receipt'));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(calls.single.method, 'shareText');
    expect(calls.single.arguments['text'], stellarReceiptShareText(job));
    expect(find.text('Receipt copied. Paste it to share.'), findsNothing);
  });

  testWidgets('without a share sheet the receipt is copied instead', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? copied;
    // Android found no app to share with.
    messenger.setMockMethodCallHandler(_channel, (_) async => false);
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_channel, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final job = _job(verified: true);
    await _show(tester, job);
    await tester.tap(find.text('Share receipt'));
    await tester.pumpAndSettle();
    expect(copied, stellarReceiptShareText(job));
    expect(find.text('Receipt copied. Paste it to share.'), findsOneWidget);
  });

  testWidgets('an unverified release has no receipt to share', (tester) async {
    await _show(tester, _job(verified: false));
    expect(find.text('Verifying payout'), findsOneWidget);
    expect(find.text('Verified payout'), findsNothing);
    expect(find.text('Share receipt'), findsNothing);
  });
}
