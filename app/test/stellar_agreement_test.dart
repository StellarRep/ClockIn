import 'dart:async';
import 'dart:convert';

import 'package:clockin/core/database/app_database.dart';
import 'package:clockin/core/database/stellar_job_repository.dart';
import 'package:clockin/core/providers/app_providers.dart';
import 'package:clockin/core/stellar/stellar_job.dart';
import 'package:clockin/core/stellar/stellar_job_agreement.dart';
import 'package:clockin/core/stellar/stellar_job_flow.dart';
import 'package:clockin/core/stellar/stellar_mobile_api.dart';
import 'package:clockin/core/stellar/stellar_usdc_readiness.dart';
import 'package:clockin/core/stellar/stellar_wallet.dart';
import 'package:clockin/features/contracts/stellar_jobs_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show KeyPair, StrKey;

final _client = KeyPair.random().accountId;
final _worker = KeyPair.random().accountId;
final _stranger = KeyPair.random().accountId;
final _escrow = StrKey.encodeContractId(Uint8List(32));
const _id = 'clockin-00000000-0000-4000-8000-000000000001';
final _terms = StellarJobAgreement.create(
  title: 'Design a private logo',
  completionCriteria: 'Deliver the SVG and PNG files.\nInclude two revisions.',
  dueDate: '2028-02-29',
);

Map<String, dynamic> _job({
  StellarJobAgreement? terms,
  String stage = 'created',
}) => {
  'id': _id,
  'client': _client,
  'worker': _worker,
  'amount': '20000000',
  'network': stellarTestnet,
  'asset': stellarUsdc,
  'issuer': stellarUsdcIssuer,
  'stage': stage,
  if (stage != 'draft') ...{'escrow': _escrow, 'createHash': '1' * 64},
  if (stage == 'paid' || stage == 'released') ...{
    'fundHash': '3' * 64,
    'deliverHash': '4' * 64,
    'approveHash': '5' * 64,
    'releaseHash': '2' * 64,
  },
  if (stage == 'paid') 'payoutUnits': '19940000',
  if (terms != null) 'agreement': terms.toJson(),
};

class _Wallet extends StellarWallet {
  _Wallet(this.selected);
  String? selected;
  @override
  String? get address => selected;
  void select(String? address) {
    selected = address;
    notifyListeners();
  }
}

class _Api extends StellarMobileApi {
  _Api(this.load)
    : super(
        origin: Uri.https('clockin.example'),
        client: MockClient(
          (_) async => throw StateError('Unexpected HTTP call'),
        ),
        activeWallet: () => _client,
        signMessage: (_, _) async => 'proof',
      );
  final Future<StellarJobSnapshot> Function(String wallet) load;
  @override
  Future<StellarJobSnapshot> job(String wallet, String reference) {
    expect(reference, _id);
    return load(wallet);
  }
}

Future<void> _show(
  WidgetTester tester,
  _Wallet wallet,
  _Api api, {
  StellarJobAgreement? terms,
  String stage = 'created',
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.runAsync(db.close);
  });
  final repository = StellarJobRepository(db);
  await repository.saveSnapshot(
    StellarJobSnapshot.fromJson(_job(terms: terms, stage: stage)),
  );
  final record = await repository.get(_id);
  // Private terms are fetched for the active wallet, never serialized into the local job cache.
  expect(
    (await repository.get(_id))!.toJson().toString(),
    isNot(contains('private logo')),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        stellarWalletProvider.overrideWithValue(wallet),
        stellarMobileApiProvider.overrideWithValue(api),
        stellarJobProvider(_id).overrideWith((_) => Stream.value(record)),
      ],
      child: const MaterialApp(home: StellarJobScreen(id: _id)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test(
    'agreement dates are calendar dates in UTC and text limits are enforced',
    () {
      expect(
        StellarJobAgreement.fromJson(_terms.toJson()).toJson(),
        _terms.toJson(),
      );
      for (final date in [
        '2027-02-29',
        '2028-02-30',
        '2028-13-01',
        '2028-02-29T12:00Z',
        '0000-01-01',
      ]) {
        expect(
          () => StellarJobAgreement.create(
            title: 'Job',
            completionCriteria: 'Work',
            dueDate: date,
          ),
          throwsFormatException,
        );
      }
      expect(
        () => StellarJobAgreement.create(
          title: 'x' * 121,
          completionCriteria: 'Work',
        ),
        throwsFormatException,
      );
      expect(
        () => StellarJobAgreement.create(
          title: 'two\nlines',
          completionCriteria: 'Work',
        ),
        throwsFormatException,
      );
      expect(
        () => StellarJobAgreement.create(
          title: 'Job',
          completionCriteria: 'x' * 4001,
        ),
        throwsFormatException,
      );
      expect(
        () => StellarJobAgreement.fromJson({..._terms.toJson(), 'version': 2}),
        throwsFormatException,
      );
      expect(StellarJobSnapshot.fromJson(_job()).agreement, isNull);
      expect(
        StellarJobAgreement.create(
          title: ' Job ',
          completionCriteria: ' Work ',
        ).title,
        'Job',
      );
    },
  );

  for (final participant in [_client, _worker]) {
    testWidgets('participant $participant sees the shared agreement', (
      tester,
    ) async {
      final wallet = _Wallet(participant);
      final api = _Api((address) async {
        expect(address, participant);
        return StellarJobSnapshot.fromJson(_job(terms: _terms));
      });
      await _show(tester, wallet, api, terms: _terms);
      expect(find.text(_terms.title), findsOneWidget);
      expect(find.text(_terms.completionCriteria), findsOneWidget);
      expect(find.text('Agreed amount: 2 USDC'), findsOneWidget);
      expect(find.text('Due 2028-02-29 · end of day UTC'), findsOneWidget);
      final details = find.text('Wallets and job reference');
      await tester.scrollUntilVisible(
        details,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(find.text(_id), findsOneWidget);
      expect(find.text(_client), findsOneWidget);
      expect(find.text(_worker), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'switching or disconnecting a wallet hides previously loaded terms',
    (tester) async {
      final wallet = _Wallet(_client);
      var requests = 0;
      final api = _Api((address) async {
        expect(address, _client);
        requests++;
        return StellarJobSnapshot.fromJson(_job(terms: _terms));
      });
      await _show(tester, wallet, api, terms: _terms);
      expect(find.text(_terms.title), findsOneWidget);
      for (final other in [_stranger, null]) {
        wallet.select(other);
        await tester.pumpAndSettle();
        expect(find.text(_terms.title), findsNothing);
        expect(find.text(_terms.completionCriteria), findsNothing);
        expect(
          find.text(
            'Connect a participant wallet to view the private agreement.',
          ),
          findsOneWidget,
        );
      }
      expect(requests, 1);
    },
  );

  testWidgets('an unrelated wallet never requests private terms', (
    tester,
  ) async {
    await _show(
      tester,
      _Wallet(_stranger),
      _Api((_) async => throw StateError('Must not request terms')),
      terms: _terms,
    );
    expect(find.text(_terms.title), findsNothing);
    expect(find.text('Retry agreement'), findsNothing);
  });

  testWidgets(
    'a response arriving after a wallet switch does not expose terms',
    (tester) async {
      final response = Completer<StellarJobSnapshot>();
      final wallet = _Wallet(_client);
      await _show(tester, wallet, _Api((_) => response.future));
      wallet.select(_stranger);
      await tester.pump();
      response.complete(StellarJobSnapshot.fromJson(_job(terms: _terms)));
      await tester.pumpAndSettle();
      expect(find.text(_terms.title), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('only verified payout exposes a public Android receipt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? shared;
    const channel = MethodChannel('com.clockin.clockin/device');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'shareText') shared = call.arguments as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _show(
      tester,
      _Wallet(_worker),
      _Api(
        (_) async =>
            StellarJobSnapshot.fromJson(_job(terms: _terms, stage: 'paid')),
      ),
      stage: 'paid',
    );
    final button = find.text('Share verified receipt');
    await tester.tap(button);
    await tester.pump();
    expect(shared, contains('Stellar Testnet'));
    expect(shared, contains('1.994 USDC'));
    expect(shared, contains('0.006 USDC'));
    expect(shared, contains(_escrow));
    expect(
      shared,
      contains('https://stellar.expert/explorer/testnet/tx/${'2' * 64}'),
    );
    expect(shared, isNot(contains(_terms.title)));
    expect(shared, isNot(contains(_client)));
  });

  testWidgets('an unverified release has no receipt sharing action', (
    tester,
  ) async {
    await _show(
      tester,
      _Wallet(_worker),
      _Api((_) async => StellarJobSnapshot.fromJson(_job(stage: 'released'))),
      stage: 'released',
    );
    expect(find.text('Share verified receipt'), findsNothing);
  });

  testWidgets('draft waits for the assigned worker before escrow creation', (
    tester,
  ) async {
    var accepted = false;
    final api = _Api(
      (_) async => StellarJobSnapshot.fromJson({
        ..._job(stage: 'draft'),
        'agreement': {
          ..._terms.toJson(),
          'acceptanceRequired': true,
          if (accepted) 'acceptedAt': 123,
        },
      }),
    );
    await _show(tester, _Wallet(_client), api, terms: _terms, stage: 'draft');
    expect(find.text('Awaiting worker acceptance'), findsOneWidget);
    expect(find.text('Create escrow'), findsNothing);
    accepted = true;
    final refresh = find.text('Refresh agreement');
    await tester.scrollUntilVisible(
      refresh,
      180,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(ListView).first, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(refresh.hitTestable(), findsOneWidget);
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('Create escrow'), findsOneWidget);
  });

  testWidgets('legacy jobs have an explicit amount-only summary', (
    tester,
  ) async {
    await _show(
      tester,
      _Wallet(_worker),
      _Api((_) async => StellarJobSnapshot.fromJson(_job())),
    );
    expect(find.text('Amount-only job'), findsOneWidget);
    expect(find.text('Agreed amount: 2 USDC'), findsOneWidget);
    expect(find.text('Completion criteria'), findsNothing);
  });

  testWidgets(
    'legacy local drafts still open before they exist on the server',
    (tester) async {
      await _show(
        tester,
        _Wallet(_client),
        _Api(
          (_) async =>
              throw const StellarApiException('job_not_found', 'Missing'),
        ),
        stage: 'draft',
      );
      expect(find.text('Amount-only job'), findsOneWidget);
      expect(find.text('Create escrow'), findsOneWidget);
    },
  );

  testWidgets(
    'a network failure offers retry and does not claim terms are missing',
    (tester) async {
      var attempts = 0;
      await _show(
        tester,
        _Wallet(_worker),
        _Api((_) async {
          if (attempts++ == 0) {
            throw const StellarApiException('offline', 'Offline');
          }
          return StellarJobSnapshot.fromJson(_job(terms: _terms));
        }),
      );
      expect(find.text('Amount-only job'), findsNothing);
      await tester.tap(find.text('Retry agreement'));
      await tester.pumpAndSettle();
      expect(find.text(_terms.title), findsOneWidget);
    },
  );

  testWidgets('long terms fit a narrow screen and absent dates stay optional', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final terms = StellarJobAgreement.create(
      title: 'W' * 120,
      completionCriteria: '日本語🙂 ' * 500,
    );
    await _show(
      tester,
      _Wallet(_worker),
      _Api((_) async => StellarJobSnapshot.fromJson(_job(terms: terms))),
    );
    await tester.scrollUntilVisible(
      find.text('No due date agreed'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No due date agreed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'creating an agreement authenticates the wallet and keeps private terms out of the local cache',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final httpClient = MockClient((request) async {
        final expiresAt = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600;
        final nonce = 'a' * 43;
        Object response;
        if (request.url.path.endsWith('/auth/challenge')) {
          response = {
            'nonce': nonce,
            'expiresAt': expiresAt,
            'message':
                'Sign in to ClockIn on Stellar Testnet\nAudience: https://clockin.example\nWallet: $_client\nNetwork: stellar:testnet\nNonce: $nonce\nExpires: ${DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000, isUtc: true).toIso8601String()}',
          };
        } else if (request.url.path.endsWith('/auth/verify')) {
          response = {'token': 'b' * 43, 'expiresAt': expiresAt};
        } else {
          expect(request.method, 'POST');
          expect(request.url.path, '/mobile/v1/job');
          expect(request.headers['authorization'], 'Bearer ${'b' * 43}');
          expect(jsonDecode(request.body), {
            'id': _id,
            'worker': _worker,
            'amount': '20000000',
            'agreement': _terms.toJson(),
          });
          response = _job(terms: _terms, stage: 'draft');
        }
        return http.Response(jsonEncode(response), 200);
      });
      addTearDown(httpClient.close);
      final repository = StellarJobRepository(db);
      final flow = StellarJobFlow(
        repository: repository,
        api: StellarMobileApi(
          origin: Uri.https('clockin.example'),
          client: httpClient,
          activeWallet: () => _client,
          signMessage: (_, _) async => 'proof',
        ),
        readiness: StellarUsdcReadinessService(client: httpClient),
        activeWallet: () => _client,
        signXdr: (_, _) async =>
            throw StateError('Saving terms does not sign a payment'),
      );
      expect(
        await flow.createAgreementJob(
          id: _id,
          worker: _worker,
          amountUnits: BigInt.from(20000000),
          agreement: _terms,
        ),
        _id,
      );
      expect((await repository.get(_id))?.stage, StellarJobStage.draft);
    },
  );
}
