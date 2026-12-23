import 'package:clockin/core/models/escrow_contract.dart';
import 'package:clockin/core/providers/app_providers.dart';
import 'package:clockin/core/solana/wallet_adapter.dart';
import 'package:clockin/features/contracts/create_contract_screen.dart';
import 'package:clockin/features/contracts/contracts_list_screen.dart';
import 'package:clockin/core/database/app_database.dart' show StellarJobRecord;
import 'package:clockin/core/stellar/stellar_job.dart';
import 'package:clockin/core/stellar/stellar_job_flow.dart';
import 'package:clockin/core/stellar/stellar_mobile_api.dart';
import 'package:clockin/core/stellar/stellar_wallet.dart';
import 'package:clockin/features/contracts/stellar_jobs_screen.dart';
import 'package:clockin/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Wallet extends StellarWallet {
  String? account;
  @override
  String? get address => account;
  void switchTo(String? value) {
    account = value;
    notifyListeners();
  }
}

class _SolanaWallet extends WalletNotifier {
  _SolanaWallet() : super(WalletAdapter()) {
    state = const WalletState(
      status: WalletStatus.connected,
      address: 'solana-client',
    );
  }
}

void main() {
  test('accepts only ClockIn invitation formats', () {
    final id = newStellarJobId();
    expect(stellarInviteReference(' $id '), id);
    expect(stellarInviteReference('clockin-stellar://invite/$id'), id);
    if (StellarMobileApi.configuredOrigin case final origin?) {
      expect(stellarInviteReference('${origin.resolve('/invite/$id')}'), id);
    }
    for (final bad in [
      'https://wrong.example/invite/$id',
      'clockin-stellar://invite/$id?other=1',
      'clockin-stellar://invite/other',
    ]) {
      expect(() => stellarInviteReference(bad), throwsFormatException);
    }
  });

  testWidgets('new contracts default to Stellar and can use Solana', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          draftContractsProvider.overrideWith((_) => Stream.value([])),
        ],
        child: const MaterialApp(home: AppShell()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Contracts'), findsOneWidget);
    expect(find.text('Look Up'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.text('New Contract'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(StellarJobCreateScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('New Contract'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Solana Devnet'));
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(CreateContractScreen), findsOneWidget);
    expect(find.text('Connect Solana wallet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, skip: !StellarMobileApi.isAvailable);

  testWidgets(
    'one list filters both networks and hides jobs from other wallets',
    (tester) async {
      final wallet = _Wallet()..switchTo('stellar-client');
      final job = StellarJobRecord(
        id: newStellarJobId(),
        network: stellarTestnet,
        asset: stellarUsdc,
        issuer: stellarUsdcIssuer,
        client: 'stellar-client',
        worker: 'stellar-worker',
        amountUnits: BigInt.from(20000000),
        stage: StellarJobStage.funded,
        updatedAt: DateTime.now(),
      );
      final contract = EscrowContract(
        contractId: 'ctr-demo',
        employer: 'solana-client',
        worker: 'solana-worker',
        amount: BigInt.from(500000000),
        termsHash: 'hash',
        status: ContractStatus.created,
        createdAt: DateTime.now().subtract(const Duration(days: 1)),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            walletStateProvider.overrideWith((_) => _SolanaWallet()),
            myContractsProvider.overrideWith((_) => Stream.value([contract])),
            solUsdPriceProvider.overrideWith((_) async => null),
            stellarWalletProvider.overrideWithValue(wallet),
            stellarJobsProvider.overrideWith((_) => Stream.value([job])),
          ],
          child: const MaterialApp(home: ContractsListScreen()),
        ),
      );
      await tester.pumpAndSettle();
      final stellarCard = find.text('2 USDC');
      final solanaCard = find.text('Solana Devnet');
      expect(stellarCard, findsOneWidget);
      expect(solanaCard, findsOneWidget);
      await tester.tap(find.text('Stellar'));
      await tester.pumpAndSettle();
      expect(stellarCard, findsOneWidget);
      expect(solanaCard, findsNothing);
      await tester.tap(find.text('Solana'));
      await tester.pumpAndSettle();
      expect(stellarCard, findsNothing);
      expect(solanaCard, findsOneWidget);
      await tester.tap(find.text('All'));
      wallet.switchTo('unrelated');
      await tester.pumpAndSettle();
      expect(stellarCard, findsNothing);
      expect(solanaCard, findsOneWidget);
    },
    skip: !StellarMobileApi.isAvailable,
  );

  testWidgets(
    'receipts follow the connected participant and use the net payout',
    (tester) async {
      final wallet = _Wallet()..switchTo('client-address');
      final paid = StellarJobRecord(
        id: newStellarJobId(),
        network: stellarTestnet,
        asset: stellarUsdc,
        issuer: stellarUsdcIssuer,
        client: 'client-address',
        worker: 'worker-address',
        amountUnits: BigInt.from(20000000),
        stage: StellarJobStage.paid,
        payoutUnits: BigInt.from(19940000),
        releaseHash: 'b' * 64,
        escrowAddress: 'escrow',
        updatedAt: DateTime.now(),
      );
      expect(
        escrowTotal([
          paid,
          for (final stage in StellarJobStage.values)
            paid.copyWith(id: newStellarJobId(), stage: stage),
          paid.copyWith(stage: StellarJobStage.funded, network: 'other'),
          paid.copyWith(stage: StellarJobStage.funded, issuer: 'other'),
          paid.copyWith(
            stage: StellarJobStage.funded,
            worker: 'another',
            client: 'unrelated',
          ),
        ], 'client-address'),
        BigInt.from(60000000),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stellarWalletProvider.overrideWithValue(wallet),
            stellarJobsProvider.overrideWith(
              (ref) => Stream.value([
                paid,
                paid.copyWith(
                  id: newStellarJobId(),
                  stage: StellarJobStage.funded,
                ),
              ]),
            ),
          ],
          child: const MaterialApp(home: StellarJobsScreen(receipts: true)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1.994 USDC'), findsOneWidget);
      wallet.switchTo('unrelated-address');
      await tester.pumpAndSettle();
      expect(find.text('1.994 USDC'), findsNothing);
      wallet.switchTo('worker-address');
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.994 USDC'));
      await tester.pumpAndSettle();
      expect(find.text('Protocol fee 0.006 USDC'), findsOneWidget);
    },
  );
}
