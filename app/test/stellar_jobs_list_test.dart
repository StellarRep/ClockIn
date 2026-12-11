import 'dart:typed_data';

import 'package:clockin/core/database/app_database.dart';
import 'package:clockin/core/stellar/stellar_job.dart';
import 'package:clockin/core/stellar/stellar_job_flow.dart';
import 'package:clockin/core/stellar/stellar_wallet.dart';
import 'package:clockin/features/contracts/stellar_jobs_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show KeyPair, StrKey;

final _client = KeyPair.random().accountId;
final _worker = KeyPair.random().accountId;
final _stranger = KeyPair.random().accountId;
final _firstEscrow = StrKey.encodeContractId(Uint8List(32));
final _secondEscrow = StrKey.encodeContractId(
  Uint8List.fromList(List.filled(32, 7)),
);
const _firstId = 'clockin-00000000-0000-4000-8000-000000000001';
const _secondId = 'clockin-00000000-0000-4000-8000-000000000002';

StellarJobRecord _record(String id, {String? escrow}) => StellarJobRecord(
  id: id,
  network: stellarTestnet,
  asset: stellarUsdc,
  issuer: stellarUsdcIssuer,
  client: _client,
  worker: _worker,
  amountUnits: BigInt.from(20000000),
  escrowAddress: escrow,
  stage: escrow == null ? StellarJobStage.draft : StellarJobStage.funded,
  createHash: escrow == null ? null : '1' * 64,
  updatedAt: DateTime.utc(2026, 12, 1),
);

class _Wallet extends StellarWallet {
  _Wallet(this.selected);
  final String? selected;
  @override
  String? get address => selected;
}

Future<void> _show(
  WidgetTester tester,
  String? wallet,
  List<StellarJobRecord> records,
) async {
  // A narrow Android phone, so long addresses must not overflow.
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        stellarWalletProvider.overrideWithValue(_Wallet(wallet)),
        stellarJobsProvider.overrideWith((_) => Stream.value(records)),
        for (final record in records)
          stellarJobProvider(
            record.id,
          ).overrideWith((_) => Stream.value(record)),
      ],
      child: const MaterialApp(home: StellarJobsScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final first = _record(_firstId, escrow: _firstEscrow);
  final second = _record(_secondId, escrow: _secondEscrow);

  test('draft and confirmed jobs get short, distinct references', () {
    expect(
      stellarJobReference(first),
      'Escrow ${_firstEscrow.substring(0, 6)}…'
      '${_firstEscrow.substring(_firstEscrow.length - 6)}',
    );
    expect(
      stellarJobReference(_record(_firstId)),
      isNot(stellarJobReference(_record(_secondId))),
    );
    expect(stellarJobReference(_record(_secondId)), 'Draft …000000000002');
    expect(shortStellarReference('short'), 'short');
    expect(stellarJobCounterparty(first, null), isNull);
    expect(stellarJobCounterparty(first, _stranger), isNull);
    expect(stellarJobCounterparty(first, _client), startsWith('Worker '));
    expect(stellarJobCounterparty(first, _worker), startsWith('Client '));
  });

  testWidgets(
    'jobs with the same amount and status are distinguishable and open the right job while disconnected',
    (tester) async {
      await _show(tester, null, [first, second]);
      final firstTile = find.byKey(const ValueKey(_firstId));
      final secondTile = find.byKey(const ValueKey(_secondId));
      for (final tile in [firstTile, secondTile]) {
        expect(
          find.descendant(of: tile, matching: find.text('2 USDC')),
          findsOneWidget,
        );
      }
      final firstText = tester
          .widget<Text>(
            find.descendant(of: firstTile, matching: find.byType(Text)).at(1),
          )
          .data!;
      final secondText = tester
          .widget<Text>(
            find.descendant(of: secondTile, matching: find.byType(Text)).at(1),
          )
          .data!;
      expect(firstText.split('\n').first, secondText.split('\n').first);
      expect(firstText, contains(stellarJobReference(first)));
      expect(secondText, contains(stellarJobReference(second)));
      expect(firstText, isNot(secondText));
      expect(firstText, isNot(contains('Worker ')));
      expect(tester.takeException(), isNull);

      await tester.tap(secondTile);
      await tester.pumpAndSettle();
      expect(find.text(_secondId), findsOneWidget);
      expect(find.text(_secondEscrow), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(firstTile);
      await tester.pumpAndSettle();
      expect(find.text(_firstId), findsOneWidget);
      expect(find.text(_firstEscrow), findsOneWidget);
    },
  );

  for (final (wallet, label, other) in [
    (_client, 'Worker', _worker),
    (_worker, 'Client', _client),
  ]) {
    testWidgets('a connected participant sees the $label wallet on each row', (
      tester,
    ) async {
      await _show(tester, wallet, [first, second]);
      final counterparty = '$label ${shortStellarReference(other)}';
      expect(find.textContaining(counterparty), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an unrelated wallet sees references but no counterparty', (
    tester,
  ) async {
    await _show(tester, _stranger, [first, second]);
    expect(find.textContaining('Worker '), findsNothing);
    expect(find.textContaining('Client '), findsNothing);
    expect(find.textContaining(stellarJobReference(first)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
