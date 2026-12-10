import 'dart:math';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart' show StrKey;

import 'stellar_job_agreement.dart';

const stellarUsdcIssuer =
    'GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5';
const stellarUsdcContract =
    'CBIELTK6YBZJU5UP2WWQEUCYKLPU6AUNZ2BQ4WWFEIE3USCIHMXQDAMA';
const stellarTestnet = 'testnet';
const stellarUsdc = 'USDC';

final _unitsPerUsdc = BigInt.from(10000000);
final _maxSupportedAmount = BigInt.from(9007199254740991);
final _amountPattern = RegExp(r'^(?:0|[1-9][0-9]{0,8})(?:\.[0-9]{1,7})?$');
final _jobIdPattern = RegExp(
  r'^clockin-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
);
final _hashPattern = RegExp(r'^[0-9a-f]{64}$');

enum StellarJobStage {
  draft('Draft'),
  created('Ready to fund'),
  funded('Funded'),
  delivered('Ready for review'),
  approved('Approved'),
  released('Verifying payout'),
  paid('Paid');

  const StellarJobStage(this.label);
  final String label;
}

enum StellarJobAction {
  create(StellarJobStage.draft, 'Create escrow'),
  fund(StellarJobStage.created, 'Fund escrow'),
  deliver(StellarJobStage.funded, 'Mark work ready'),
  approve(StellarJobStage.delivered, 'Approve delivery'),
  release(StellarJobStage.approved, 'Release payment');

  const StellarJobAction(this.requiredStage, this.label);
  final StellarJobStage requiredStage;
  final String label;
  bool get workerSigns => this == deliver;

  static StellarJobAction? forStage(StellarJobStage stage) =>
      values.where((action) => action.requiredStage == stage).firstOrNull;
}

String newStellarJobId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'clockin-${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

bool isStellarJobId(String value) => _jobIdPattern.hasMatch(value);
bool isStellarTxHash(String value) => _hashPattern.hasMatch(value);
bool isStellarContractId(String value) => StrKey.isValidContractId(value);
bool isStellarPublicAddress(String value) =>
    StrKey.isValidStellarAccountId(value);

class StellarJobSnapshot {
  StellarJobSnapshot.fromJson(Map<String, dynamic> json)
    : id = _text(json, 'id'),
      client = _text(json, 'client'),
      worker = _text(json, 'worker'),
      amountUnits = _units(json, 'amount'),
      escrowAddress = _optionalText(json, 'escrow'),
      stage = StellarJobStage.values.byName(_text(json, 'stage')),
      transactionHashes = Map.unmodifiable({
        for (final action in StellarJobAction.values)
          action: ?_optionalText(json, '${action.name}Hash'),
      }),
      payoutUnits = json['payoutUnits'] == null
          ? null
          : _units(json, 'payoutUnits'),
      agreement = json['agreement'] == null
          ? null
          : StellarJobAgreement.fromJson(json['agreement']),
      pending = StellarPendingReference.fromOptional(json['pending']) {
    if (json['network'] != stellarTestnet ||
        json['asset'] != stellarUsdc ||
        json['issuer'] != stellarUsdcIssuer ||
        !isStellarJobId(id) ||
        !isStellarPublicAddress(client) ||
        !isStellarPublicAddress(worker) ||
        client == worker ||
        (stage != StellarJobStage.draft &&
            (escrowAddress == null || !isStellarContractId(escrowAddress!))) ||
        transactionHashes.values.any((value) => !isStellarTxHash(value)) ||
        StellarJobAction.values.any(
          (action) =>
              stage.index > action.requiredStage.index &&
              !transactionHashes.containsKey(action),
        ) ||
        (stage == StellarJobStage.paid &&
            (payoutUnits == null || payoutUnits! > amountUnits))) {
      throw const FormatException(
        'The server returned inconsistent Stellar job data.',
      );
    }
  }

  final String id;
  final String client;
  final String worker;
  final BigInt amountUnits;
  final String? escrowAddress;
  final StellarJobStage stage;
  final Map<StellarJobAction, String> transactionHashes;
  final BigInt? payoutUnits;
  final StellarPendingReference? pending;
  final StellarJobAgreement? agreement;

  static String _text(Map<String, dynamic> json, String field) =>
      _optionalText(json, field) ??
      (throw const FormatException('Stellar job data is incomplete.'));

  static String? _optionalText(Map<String, dynamic> json, String field) {
    final value = json[field];
    if (value == null || value is String) return value as String?;
    throw const FormatException('Stellar job data is invalid.');
  }

  static BigInt _units(Map<String, dynamic> json, String field) {
    final text = _text(json, field);
    final units = BigInt.tryParse(text);
    if (units == null ||
        units <= BigInt.zero ||
        units > _maxSupportedAmount ||
        units.toString() != text) {
      throw const FormatException('Stellar job amount is invalid.');
    }
    return units;
  }
}

class StellarPendingReference {
  const StellarPendingReference({
    required this.hash,
    required this.action,
    required this.signer,
  });

  final String hash;
  final StellarJobAction action;
  final String signer;

  static StellarPendingReference? fromOptional(Object? value) {
    if (value == null) return null;
    if (value case {
      'hash': final String hash,
      'action': final String action,
      'signer': final String signer,
    } when isStellarTxHash(hash) && isStellarPublicAddress(signer)) {
      return StellarPendingReference(
        hash: hash,
        action: StellarJobAction.values.byName(action),
        signer: signer,
      );
    }
    throw const FormatException('Stellar transaction reference is invalid.');
  }
}

BigInt parseStellarUsdc(String input) {
  final amount = input.trim();
  if (!_amountPattern.hasMatch(amount)) {
    throw const FormatException('Enter USDC with up to seven decimal places.');
  }
  final parts = amount.split('.');
  final fraction = parts.length == 2 ? parts.last.padRight(7, '0') : '0000000';
  final units = BigInt.parse('${parts.first}$fraction');
  if (units <= BigInt.zero || units > _maxSupportedAmount) {
    throw const FormatException(
      'Enter a positive USDC amount within the supported range.',
    );
  }
  return units;
}

String formatStellarUsdc(BigInt units) {
  final whole = units ~/ _unitsPerUsdc;
  final fraction = (units % _unitsPerUsdc)
      .toString()
      .padLeft(7, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return fraction.isEmpty ? '$whole' : '$whole.$fraction';
}
