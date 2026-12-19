import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'stellar_job.dart';
import 'stellar_job_agreement.dart';
import 'stellar_signing_request.dart';
import 'stellar_wallet.dart';

final stellarMobileApiProvider = Provider<StellarMobileApi>((ref) {
  final origin = StellarMobileApi.configuredOrigin;
  if (origin == null) {
    throw const StellarApiException(
      'not_configured',
      'The Stellar Testnet payment service is unavailable in this build.',
    );
  }
  final client = http.Client();
  ref.onDispose(client.close);
  final wallet = ref.read(stellarWalletProvider);
  return StellarMobileApi(
    origin: origin,
    client: client,
    activeWallet: () => wallet.address,
    signMessage: (message, address) =>
        wallet.signMessage(message, address: address),
  );
});

class StellarApiException implements Exception {
  const StellarApiException(this.code, this.message);

  final String code;
  final String message;
}

class StellarPreparedAction {
  const StellarPreparedAction(
    this.hash,
    this.xdr,
    this.feeStroops, {
    this.expiresAt,
  });

  final String hash;
  final String xdr;
  final BigInt feeStroops;
  final int? expiresAt;
}

enum StellarTransactionStatus { pending, confirmed, failed, expired }

class StellarActionResult {
  const StellarActionResult(this.status, this.job);

  final StellarTransactionStatus status;
  final StellarJobSnapshot job;
}

class StellarMobileApi {
  StellarMobileApi({
    required Uri origin,
    required this._client,
    required this._activeWallet,
    required this._signMessage,
  }) : _origin = origin {
    if (!_isOrigin(origin)) {
      throw ArgumentError('A Stellar HTTPS origin is required.');
    }
  }

  static Uri? get configuredOrigin {
    final origin = Uri.tryParse(
      const String.fromEnvironment('CLOCKIN_STELLAR_API_URL'),
    );
    return origin != null && _isOrigin(origin) ? origin : null;
  }

  static bool get isAvailable =>
      StellarWallet.isAvailable && configuredOrigin != null;

  static bool _isOrigin(Uri origin) =>
      origin.scheme == 'https' &&
      origin.host.isNotEmpty &&
      origin.userInfo.isEmpty &&
      (origin.path.isEmpty || origin.path == '/') &&
      !origin.hasQuery &&
      !origin.hasFragment;

  final Uri _origin;
  final http.Client _client;
  final String? Function() _activeWallet;
  final Future<String> Function(String, String) _signMessage;

  ({String wallet, String token, int expiresAt})? _session;
  Future<String>? _signIn;
  String? _signingInWallet;

  Future<void> acceptAgreement(String wallet, String id, int version) async {
    await _authenticated(
      wallet,
      'POST',
      '/agreement/accept',
      body: {'id': id, 'version': version},
    );
  }

  Future<StellarPreparedAction> prepare({
    required String wallet,
    required String jobId,
    required StellarJobAction action,
    required String worker,
    required BigInt amountUnits,
  }) async {
    final data = await _authenticated(
      wallet,
      'POST',
      '/prepare',
      body: {
        'id': jobId,
        'action': action.name,
        if (action == StellarJobAction.create) ...{
          'worker': worker,
          'amount': amountUnits.toString(),
        },
      },
    );
    if (data
        case {
          'hash': final String hash,
          'xdr': final String xdr,
          'feeStroops': final int fee,
          'action': final String actionName,
        }
        when isStellarTxHash(hash) &&
            xdr.isNotEmpty &&
            xdr.length <= 262144 &&
            fee > 0 &&
            actionName == action.name) {
      final expiry = data['expiresAt'];
      return StellarPreparedAction(
        hash,
        xdr,
        BigInt.from(fee),
        expiresAt: expiry is int && expiry > 0 ? expiry : null,
      );
    }
    throw const FormatException(
      'The server returned an invalid Stellar transaction.',
    );
  }

  Future<StellarJobSnapshot> createJob({
    required String wallet,
    required String id,
    required String worker,
    required BigInt amountUnits,
    required StellarJobAgreement agreement,
  }) async {
    final data = await _authenticated(
      wallet,
      'POST',
      '/job',
      body: {
        'id': id,
        'worker': worker,
        'amount': amountUnits.toString(),
        'agreement': agreement.toJson(),
      },
    );
    _checkWallet(wallet);
    return StellarJobSnapshot.fromJson(data);
  }

  Future<({List<StellarJobSnapshot> jobs, String? next})> listJobs(
    String wallet, {
    String? after,
  }) async {
    final data = await _authenticated(
      wallet,
      'GET',
      '/jobs',
      query: after == null ? null : {'after': after},
    );
    final jobs = data['jobs'];
    final next = data['next'];
    if (jobs is! List ||
        jobs.length > 25 ||
        (next != null &&
            (next is! String || !isStellarJobId(next) || next == after))) {
      throw const FormatException(
        'The server returned an invalid list of jobs.',
      );
    }
    return (
      jobs: jobs.map((job) {
        if (job is! Map<String, dynamic>) {
          throw const FormatException('The server returned an invalid job.');
        }
        final snapshot = StellarJobSnapshot.fromJson(job);
        if (snapshot.client != wallet && snapshot.worker != wallet) {
          throw const FormatException(
            'The server returned a job for another wallet.',
          );
        }
        return snapshot;
      }).toList(),
      next: next as String?,
    );
  }

  Future<StellarJobSnapshot> job(String wallet, String reference) async {
    final data = await _authenticated(
      wallet,
      'GET',
      '/job',
      query: {'ref': reference},
    );
    _checkWallet(wallet);
    return StellarJobSnapshot.fromJson(data);
  }

  Future<StellarActionResult> status(String wallet, String hash) async =>
      _actionResult(
        await _authenticated(wallet, 'GET', '/tx', query: {'hash': hash}),
        hash,
      );

  Future<StellarActionResult> submit(
    String wallet,
    String hash,
    String xdr,
  ) async => _actionResult(
    await _authenticated(
      wallet,
      'POST',
      '/submit',
      body: {'hash': hash, 'xdr': xdr},
    ),
    hash,
  );

  static StellarActionResult _actionResult(
    Map<String, dynamic> data,
    String expectedHash,
  ) {
    if (data case {
      'status': final String status,
      'hash': final String hash,
      'job': final Map<String, dynamic> job,
    } when hash == expectedHash) {
      return StellarActionResult(
        StellarTransactionStatus.values.byName(status),
        StellarJobSnapshot.fromJson(job),
      );
    }
    throw const FormatException(
      'The server returned an invalid Stellar transaction status.',
    );
  }

  Future<Map<String, dynamic>> _authenticated(
    String wallet,
    String method,
    String route, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  }) async {
    final token = await _token(wallet);
    _checkWallet(wallet);
    try {
      return await _send(method, route, query: query, body: body, token: token);
    } on StellarApiException catch (error) {
      if (error.code != 'session_required') rethrow;
      if (_session?.token == token) _session = null;
      final renewed = await _token(wallet);
      _checkWallet(wallet);
      return _send(method, route, query: query, body: body, token: renewed);
    }
  }

  Future<String> _token(String wallet) async {
    _checkWallet(wallet);
    final cached = _session;
    if (cached != null &&
        cached.wallet == wallet &&
        cached.expiresAt * 1000 >
            DateTime.now().millisecondsSinceEpoch + 5000) {
      return cached.token;
    }
    if (_signingInWallet == wallet && _signIn != null) return _signIn!;
    final signIn = _authenticate(wallet);
    _signIn = signIn;
    _signingInWallet = wallet;
    try {
      return await signIn;
    } finally {
      if (identical(_signIn, signIn)) {
        _signIn = null;
        _signingInWallet = null;
      }
    }
  }

  Future<String> _authenticate(String wallet) async {
    final challenge = await _send(
      'POST',
      '/auth/challenge',
      body: {'wallet': wallet},
    );
    if (challenge case {
      'nonce': final String nonce,
      'message': final String message,
      'expiresAt': final int expiresAt,
    }) {
      final expected = [
        'Sign in to ClockIn on Stellar Testnet',
        'Audience: ${_origin.origin}',
        'Wallet: $wallet',
        'Network: stellar:testnet',
        'Nonce: $nonce',
        'Expires: ${DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000, isUtc: true).toIso8601String()}',
      ].join('\n');
      if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(nonce) ||
          message != expected) {
        throw const FormatException('The wallet sign-in challenge is invalid.');
      }
      final signature = await _signMessage(message, wallet);
      _checkWallet(wallet);
      final response = await _send(
        'POST',
        '/auth/verify',
        body: {'nonce': nonce, 'wallet': wallet, 'signature': signature},
      );
      if (response case {
        'token': final String token,
        'expiresAt': final int sessionExpiry,
      } when RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token)) {
        _session = (wallet: wallet, token: token, expiresAt: sessionExpiry);
        return token;
      }
    }
    throw const FormatException(
      'The server returned an invalid wallet session.',
    );
  }

  void _checkWallet(String address) {
    if (_activeWallet() != address) {
      throw const StellarWalletException(
        'Connect the Stellar wallet for this job.',
      );
    }
  }

  Future<Map<String, dynamic>> _send(
    String method,
    String route, {
    Map<String, String>? query,
    Map<String, Object?>? body,
    String? token,
  }) async {
    final request =
        http.Request(
            method,
            _origin.replace(path: '/mobile/v1$route', queryParameters: query),
          )
          ..followRedirects = false
          ..headers['Accept'] = 'application/json';
    if (token != null) request.headers['Authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    late http.Response response;
    try {
      response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 35));
    } on Exception {
      throw const StellarApiException(
        'offline',
        'Could not reach the Stellar payment service. Check the job before retrying.',
      );
    }
    final data = jsonDecode(response.body);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('The Stellar response is invalid.');
    }
    if (response.statusCode == 200) return data;
    throw StellarApiException(
      data['code'] is String ? data['code'] as String : 'request_failed',
      data['error'] is String
          ? data['error'] as String
          : 'The Stellar request could not be completed.',
    );
  }
}
