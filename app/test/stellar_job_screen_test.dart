import 'package:clockin/core/database/app_database.dart';
import 'package:clockin/core/stellar/stellar_job.dart';
import 'package:clockin/core/stellar/stellar_job_flow.dart';
import 'package:clockin/core/stellar/stellar_wallet.dart';
import 'package:clockin/features/contracts/stellar_jobs_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Wallet extends StellarWallet {
  _Wallet(this.address);

  @override
  final String? address;
}

class _Flow extends Fake implements StellarJobFlow {
  final calls = <String>[];

  @override
  Future<void> act(String id, StellarJobAction action) async {
    calls.add('$id:${action.name}');
  }

  @override
  Future<void> refresh(String id, {bool retrySigned = false}) async {
    calls.add('$id:refresh:$retrySigned');
  }
}

Future<_Flow> _show(
  WidgetTester tester,
  StellarJobStage stage,
  String? address, {
  bool pending = false,
}) async {
  final wallet = _Wallet(address);
  addTearDown(wallet.dispose);
  final flow = _Flow();
  final job = StellarJobRecord(
    id: 'fixture',
    network: stellarTestnet,
    asset: stellarUsdc,
    issuer: stellarUsdcIssuer,
    client: 'client',
    worker: 'worker',
    amountUnits: BigInt.from(20000000),
    stage: stage,
    releaseHash: stage == StellarJobStage.released || stage == StellarJobStage.paid
        ? '1' * 64
        : null,
    payoutUnits: stage == StellarJobStage.paid ? BigInt.from(19000000) : null,
    pendingHash: pending ? '2' * 64 : null,
    pendingAction: pending ? StellarJobAction.release : null,
    updatedAt: DateTime.utc(2026),
  );
  await tester.binding.setSurfaceSize(const Size(420, 1800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stellarWalletProvider.overrideWithValue(wallet),
        stellarJobProvider(job.id).overrideWith((ref) => Stream.value(job)),
        stellarJobFlowProvider.overrideWithValue(flow),
        if (address != null)
          stellarAgreementProvider((
            id: job.id,
            wallet: address,
          )).overrideWith((ref) async => null),
      ],
      child: MaterialApp(home: StellarJobScreen(id: job.id)),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text('Job reference'), findsOneWidget);
  return flow;
}

void main() {
  for (final (stage, signer, label, action) in [
    (StellarJobStage.funded, 'worker', 'Mark work ready', 'deliver'),
    (StellarJobStage.delivered, 'client', 'Approve delivery', 'approve'),
    (StellarJobStage.approved, 'client', 'Release payment', 'release'),
  ]) {
    testWidgets('$signer can select $label', (tester) async {
      final flow = await _show(tester, stage, signer);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(flow.calls, ['fixture:$action']);
    });
  }

  for (final (address, label) in [
    ('other', 'Switch Stellar wallet'),
    (null, 'Connect Varial'),
  ]) {
    testWidgets('offers $label instead of payment', (tester) async {
      await _show(tester, StellarJobStage.approved, address);
      expect(find.text(label), findsOneWidget);
      expect(find.text('Release payment'), findsNothing);
    });
  }

  testWidgets('pending release only allows status recovery', (tester) async {
    final flow = await _show(
      tester,
      StellarJobStage.approved,
      'client',
      pending: true,
    );
    expect(find.text('Transaction pending'), findsOneWidget);
    expect(find.text('Release payment'), findsNothing);
    expect(find.text('Verified payout'), findsNothing);
    await tester.tap(find.text('Check status'));
    await tester.pumpAndSettle();
    expect(flow.calls, ['fixture:refresh:true']);
  });

  testWidgets('a release hash alone is not a receipt', (tester) async {
    await _show(tester, StellarJobStage.released, 'worker');
    expect(find.text('Verifying payout'), findsOneWidget);
    expect(find.text('Verified payout'), findsNothing);
  });

  testWidgets('paid job shows the verified worker amount', (tester) async {
    await _show(tester, StellarJobStage.paid, 'worker');
    expect(find.text('Verified payout'), findsOneWidget);
    expect(find.text('Worker received 1.9 USDC'), findsOneWidget);
  });
}
