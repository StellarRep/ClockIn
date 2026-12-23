import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart' show StrKey;

import 'stellar_job.dart';

final stellarUsdcReadinessProvider = Provider<StellarUsdcReadinessService>((
  ref,
) {
  final client = http.Client();
  ref.onDispose(client.close);
  return StellarUsdcReadinessService(client: client);
});

enum StellarReadinessIssue {
  invalidAddress('Enter a valid Stellar public address.'),
  unfundedAccount('Activate this account with test XLM on Stellar Testnet.'),
  missingUsdcTrustline('Add a trustline for Circle’s USDC on Stellar Testnet.'),
  unauthorizedUsdcTrustline(
    'Use a wallet with an authorized Testnet USDC trustline.',
  ),
  insufficientUsdc('Add Testnet USDC or free USDC reserved by open offers.'),
  insufficientXlm(
    'Add test XLM to cover the account reserve and transaction fees.',
  ),
  insufficientUsdcCapacity(
    'Increase the USDC trustline limit or free space for the payout.',
  ),
  serviceUnavailable(
    'Stellar Testnet data is temporarily unavailable. Try again.',
  );

  const StellarReadinessIssue(this.guidance);

  final String guidance;
}

class StellarAccountReadiness {
  StellarAccountReadiness(
    Iterable<StellarReadinessIssue> issues, {
    this.spendableUsdcUnits,
    this.spendableXlmStroops,
    this.checkedFeeStroops,
  }) : issues = List.unmodifiable(issues);

  final List<StellarReadinessIssue> issues;
  final BigInt? spendableUsdcUnits;
  final BigInt? spendableXlmStroops;
  final BigInt? checkedFeeStroops;
}

class StellarUsdcReadiness {
  const StellarUsdcReadiness({
    required this.client,
    required this.worker,
    required this.usedNetworkMinimumFee,
  });

  final StellarAccountReadiness client;
  final StellarAccountReadiness worker;

  /// True when no prepared fee was supplied and only the network minimum was checked.
  final bool usedNetworkMinimumFee;

  /// This is an account snapshot. Recheck with the prepared transaction fee
  /// before signing a Soroban transaction.
  bool get passesPreflight => client.issues.isEmpty && worker.issues.isEmpty;
}

class StellarUsdcReadinessService {
  StellarUsdcReadinessService({
    required this._client,
    this._timeout = const Duration(seconds: 10),
  });

  // The same Circle Testnet issuer used by stellar/testnet.mjs.
  static const usdcIssuer = stellarUsdcIssuer;
  static const _horizonHost = 'horizon-testnet.stellar.org';
  static final _amountPattern = RegExp(r'^\d{1,19}(?:\.\d{1,7})?$');
  static final _maximumUnits = (BigInt.one << 63) - BigInt.one;

  final http.Client _client;
  final Duration _timeout;

  /// Amounts are integer ten-millionths of one token. Supply the resource and
  /// inclusion fees together when a Soroban transaction has been prepared.
  Future<StellarUsdcReadiness> check({
    required String clientAddress,
    required String workerAddress,
    required BigInt fundingUsdcUnits,
    BigInt? workerPayoutUsdcUnits,
    BigInt? clientFeeStroops,
  }) async {
    _validatePositive(fundingUsdcUnits, 'fundingUsdcUnits');
    final payout = workerPayoutUsdcUnits ?? fundingUsdcUnits;
    _validatePositive(payout, 'workerPayoutUsdcUnits');
    if (clientFeeStroops != null) {
      _validatePositive(clientFeeStroops, 'clientFeeStroops');
    }

    final (client, worker) = await (
      walletSnapshot(
        clientAddress,
        fundingUsdcUnits: fundingUsdcUnits,
        clientFeeStroops: clientFeeStroops,
      ),
      _checkAccount(workerAddress.trim(), (_, trustline) {
        final issues = _trustlineIssues(trustline);
        if (issues.isEmpty && trustline != null) {
          final receivable =
              _amount(trustline['limit']) -
              _amount(trustline['balance']) -
              _amount(trustline['buying_liabilities']);
          if (receivable < payout) {
            issues.add(StellarReadinessIssue.insufficientUsdcCapacity);
          }
        }
        return StellarAccountReadiness(issues);
      }),
    ).wait;
    return StellarUsdcReadiness(
      client: client,
      worker: worker,
      usedNetworkMinimumFee: clientFeeStroops == null,
    );
  }

  Future<StellarAccountReadiness> walletSnapshot(
    String clientAddress, {
    BigInt? fundingUsdcUnits,
    BigInt? clientFeeStroops,
  }) => _checkAccount(clientAddress.trim(), (account, trustline) async {
    final issues = _trustlineIssues(trustline);
    BigInt? spendableUsdc;
    if (issues.isEmpty && trustline != null) {
      spendableUsdc = _availableBalance(trustline);
      if (fundingUsdcUnits != null && spendableUsdc < fundingUsdcUnits) {
        issues.add(StellarReadinessIssue.insufficientUsdc);
      }
    }

    final ledger = await _latestLedger();
    final baseReserve = _positiveLedgerValue(ledger, 'base_reserve_in_stroops');
    final baseFee = _positiveLedgerValue(ledger, 'base_fee_in_stroops');
    final fee = clientFeeStroops != null && clientFeeStroops > baseFee
        ? clientFeeStroops
        : baseFee;
    final reserveCount =
        2 +
        _count(account, 'subentry_count') +
        _count(account, 'num_sponsoring') -
        _count(account, 'num_sponsored');
    if (reserveCount < 0) {
      throw const FormatException('Invalid reserve count.');
    }
    final native = _balance(
      account,
      (balance) => balance['asset_type'] == 'native',
    );
    if (native == null) {
      throw const FormatException('Native balance is missing.');
    }
    final spendableXlm = _nonNegative(
      _amount(native['balance']) -
          _amount(native['selling_liabilities']) -
          baseReserve * BigInt.from(reserveCount),
    );
    if (spendableXlm < fee) {
      issues.add(StellarReadinessIssue.insufficientXlm);
    }
    return StellarAccountReadiness(
      issues,
      spendableUsdcUnits: spendableUsdc,
      spendableXlmStroops: spendableXlm,
      checkedFeeStroops: fee,
    );
  });

  Future<StellarAccountReadiness> _checkAccount(
    String address,
    FutureOr<StellarAccountReadiness> Function(
      Map<String, dynamic> account,
      Map<String, dynamic>? trustline,
    )
    evaluate,
  ) async {
    if (!StrKey.isValidStellarAccountId(address)) {
      return StellarAccountReadiness([StellarReadinessIssue.invalidAddress]);
    }
    try {
      final response = await _get('/accounts/$address');
      if (response.statusCode == 404) {
        return StellarAccountReadiness([StellarReadinessIssue.unfundedAccount]);
      }
      final account = _json(response);
      if (account['account_id'] != address) {
        throw const FormatException('Horizon returned a different account.');
      }
      final trustline = _balance(
        account,
        (balance) =>
            balance['asset_type'] == 'credit_alphanum4' &&
            balance['asset_code'] == 'USDC' &&
            balance['asset_issuer'] == usdcIssuer,
      );
      return await evaluate(account, trustline);
    } on Exception {
      return StellarAccountReadiness([
        StellarReadinessIssue.serviceUnavailable,
      ]);
    }
  }

  Future<Map<String, dynamic>> _latestLedger() async {
    final response = await _get('/ledgers', {'order': 'desc', 'limit': '1'});
    return switch (_json(response)) {
      {'_embedded': {'records': [Map<String, dynamic> ledger]}} => ledger,
      _ => throw const FormatException('Horizon ledger is missing.'),
    };
  }

  Future<http.Response> _get(String path, [Map<String, String>? query]) =>
      _client
          .get(
            Uri.https(_horizonHost, path, query),
            headers: {'Accept': 'application/json'},
          )
          .timeout(_timeout);

  static Map<String, dynamic> _json(http.Response response) {
    if (response.statusCode != 200) {
      throw const FormatException('Horizon request failed.');
    }
    final body = jsonDecode(response.body);
    if (body is Map<String, dynamic>) return body;
    throw const FormatException('Invalid Horizon response.');
  }

  static Map<String, dynamic>? _balance(
    Map<String, dynamic> account,
    bool Function(Map<String, dynamic>) matches,
  ) {
    final balances = account['balances'];
    if (balances is! List ||
        balances.any((item) => item is! Map<String, dynamic>)) {
      throw const FormatException('Horizon balances are missing or malformed.');
    }
    return balances.cast<Map<String, dynamic>>().where(matches).firstOrNull;
  }

  static List<StellarReadinessIssue> _trustlineIssues(
    Map<String, dynamic>? trustline,
  ) {
    if (trustline == null) return [StellarReadinessIssue.missingUsdcTrustline];
    return switch (trustline['is_authorized']) {
      true => [],
      false => [StellarReadinessIssue.unauthorizedUsdcTrustline],
      _ => throw const FormatException('Trustline authorization is missing.'),
    };
  }

  static BigInt _availableBalance(Map<String, dynamic> balance) => _nonNegative(
    _amount(balance['balance']) - _amount(balance['selling_liabilities']),
  );

  static BigInt _nonNegative(BigInt value) =>
      value.isNegative ? BigInt.zero : value;

  static BigInt _amount(Object? value) {
    if (value is! String || !_amountPattern.hasMatch(value)) {
      throw const FormatException('Invalid Horizon balance amount.');
    }
    final parts = value.split('.');
    final fraction = parts.length == 2
        ? parts.last.padRight(7, '0')
        : '0000000';
    final units = BigInt.parse('${parts.first}$fraction');
    if (units > _maximumUnits) {
      throw const FormatException('Horizon amount is too large.');
    }
    return units;
  }

  static int _count(Map<String, dynamic> fields, String name) {
    final value = fields[name];
    if (value is int && value >= 0 && value <= 0xffffffff) return value;
    throw const FormatException('Invalid Horizon ledger field.');
  }

  static BigInt _positiveLedgerValue(Map<String, dynamic> fields, String name) {
    final value = _count(fields, name);
    if (value > 0) return BigInt.from(value);
    throw const FormatException('Invalid Horizon ledger fee or reserve.');
  }

  static void _validatePositive(BigInt value, String name) {
    if (value <= BigInt.zero || value > _maximumUnits) {
      throw ArgumentError.value(
        value,
        name,
        'Enter a positive Stellar amount.',
      );
    }
  }
}
