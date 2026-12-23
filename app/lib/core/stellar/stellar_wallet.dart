import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:reown_core/reown_core.dart' as core;
import 'package:reown_sign/reown_sign.dart' as sign;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart' show KeyPair;
import 'package:url_launcher/url_launcher.dart';

import 'stellar_signing_request.dart';

final stellarWalletProvider = Provider<StellarWallet>((ref) {
  final wallet = StellarWallet();
  ref.onDispose(wallet.dispose);
  return wallet;
});

class StellarWallet extends ChangeNotifier {
  static const projectId = String.fromEnvironment(
    'CLOCKIN_WALLETCONNECT_PROJECT_ID',
  );
  static bool get isAvailable =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      projectId.isNotEmpty;

  static const _walletTimeout = Duration(minutes: 1);
  static const _pairingTimeout = Duration(minutes: 3);
  static const _signMessageMethod = 'stellar_signMessage';

  sign.ReownSignClient? _client;
  String? _topic;
  String? _address;
  Uri? _pairingUri;
  DateTime? _pairingDeadline;
  DateTime? get pairingDeadline => _pairingDeadline;
  Completer<void>? _cancel;

  void cancelPairing() {
    final cancel = _cancel;
    if (cancel != null && !cancel.isCompleted) cancel.complete();
  }

  Future<void> reopenPairing() async {
    final uri = _pairingUri;
    if (uri != null && _pairingDeadline!.isAfter(DateTime.now())) {
      await _openVarial(uri);
    }
  }

  bool _busy = false;
  bool _disposed = false;
  String? get address => _address;
  bool get busy => _busy;
  Uri? get pairingUri => _pairingUri;

  Future<sign.ReownSignClient> _initialize() async {
    if (_client case final client?) return client;
    final client = await sign.ReownSignClient.createInstance(
      projectId: projectId,
      memoryStore: true,
      metadata: const core.PairingMetadata(
        name: 'ClockIn',
        description: 'Stellar Testnet freelance escrow',
        url: 'https://github.com/StellarRep/ClockIn',
        redirect: core.Redirect(native: 'clockin-stellar://wallet'),
      ),
    );
    if (_disposed) {
      await client.core.relayClient.disconnect();
      throw StateError('The Stellar wallet adapter was disposed.');
    }
    client.onSessionDelete.subscribe((event) => _invalidate(event.topic));
    client.onSessionExpire.subscribe((event) => _invalidate(event.topic));
    client.onSessionUpdate.subscribe((event) {
      if (_approvedAddress(event.namespaces) != _address) {
        _invalidate(event.topic);
      }
    });
    client.onSessionEvent.subscribe((event) {
      if (event.name != 'accountsChanged') return;
      final accounts = event.data;
      if (event.chainId != stellarTestnetChain ||
          accounts is! List ||
          accounts.length != 1 ||
          (accounts.single != _address &&
              accounts.single != '$stellarTestnetChain:$_address')) {
        _invalidate(event.topic);
      }
    });
    return _client = client;
  }

  Future<void> connect() => _run(() async {
    if (_address != null) return;
    final client = await _initialize();
    final proposal = await client.connect(
      optionalNamespaces: const {
        'stellar': sign.RequiredNamespace(
          chains: [stellarTestnetChain],
          methods: [stellarSignXdrMethod, _signMessageMethod],
          events: ['accountsChanged'],
        ),
      },
    );
    try {
      final uri = proposal.uri;
      if (uri == null || uri.scheme != 'wc') {
        throw const StellarWalletException('Could not start Stellar pairing.');
      }
      _pairingUri = uri;
      _pairingDeadline = DateTime.now().add(_pairingTimeout);
      final cancel = _cancel = Completer<void>();
      if (!_disposed) notifyListeners();
      final session = await Future.any([
        _handoff(proposal.session.future, pairing: uri),
        cancel.future.then<Never>(
          (_) => throw const StellarWalletException('Pairing cancelled.'),
        ),
      ]);
      final address = _approvedAddress(session.namespaces);
      if (address == null) {
        await _disconnectSession(client, session.topic);
        throw const StellarWalletException(
          'Switch Varial to Stellar Testnet and connect a single account.',
        );
      }
      _topic = session.topic;
      _address = address;
    } catch (_) {
      // A wallet can accept a proposal after ClockIn has stopped waiting.
      unawaited(
        proposal.session.future
            .then((session) async {
              await _disconnectSession(client, session.topic);
            })
            .catchError((Object _) {}),
      );
      rethrow;
    } finally {
      _pairingUri = null;
      _pairingDeadline = null;
      _cancel = null;
    }
  });

  Future<String> signTransaction(String xdr, {required String address}) =>
      _run(() async {
        final request = StellarSigningRequest(xdr, address);
        final result = await _request(address, stellarSignXdrMethod, {
          'xdr': request.xdr,
        });
        return request.verifyResponse(result);
      });

  Future<String> signMessage(String message, {required String address}) =>
      _run(() async {
        final result = await _request(address, _signMessageMethod, {
          'message': message,
        });
        if (result case {'signature': final String signature}) {
          final bytes = base64Decode(signature);
          final hash = sha256
              .convert(utf8.encode('Stellar Signed Message:\n$message'))
              .bytes;
          if (bytes.length == 64 &&
              KeyPair.fromAccountId(
                address,
              ).verify(Uint8List.fromList(hash), bytes)) {
            return signature;
          }
        }
        throw const StellarWalletException(
          'The message signature does not match the connected wallet.',
        );
      });

  Future<Object?> _request(
    String address,
    String method,
    Map<String, String> params,
  ) async {
    final client = _client;
    final topic = _topic;
    if (client == null || topic == null || _address != address) {
      throw const StellarWalletException(
        'Connect the Stellar Testnet wallet for this transaction.',
      );
    }
    final response = client.request(
      topic: topic,
      chainId: stellarTestnetChain,
      request: sign.SessionRequestParams(method: method, params: params),
    );
    final result = await _handoff(response);
    if (_topic != topic || _address != address) {
      throw const StellarWalletException(
        'The Stellar wallet disconnected or changed. Reconnect and try again.',
      );
    }
    return result;
  }

  Future<void> disconnect() => _run(() async {
    final client = _client;
    final topic = _topic;
    if (client == null || topic == null) return;
    _invalidate(topic);
    await _disconnectSession(client, topic);
  });

  Future<void> _disconnectSession(sign.ReownSignClient client, String topic) =>
      client
          .disconnect(
            topic: topic,
            reason: sign.ReownSignError.fromJson(
              core.Errors.getSdkError(core.Errors.USER_DISCONNECTED).toJson(),
            ),
          )
          .timeout(const Duration(seconds: 10));

  void _invalidate(String? topic) {
    if (topic == null || topic != _topic) return;
    _address = null;
    _topic = null;
    if (!_disposed) notifyListeners();
  }

  static String? _approvedAddress(Map<String, sign.Namespace> namespaces) {
    final stellar = namespaces['stellar'] ?? namespaces[stellarTestnetChain];
    if (stellar == null || !stellar.methods.contains(stellarSignXdrMethod)) {
      return null;
    }
    final accounts = stellar.accounts.toSet();
    if (accounts.length != 1) return null;
    final account = accounts.single.split(':');
    if (account.length != 3 ||
        '${account[0]}:${account[1]}' != stellarTestnetChain) {
      return null;
    }
    try {
      return KeyPair.fromAccountId(account[2]).accountId;
    } on Object {
      return null;
    }
  }

  Future<T> _handoff<T>(Future<T> response, {Uri? pairing}) async {
    final responses = await Future.wait<Object?>([
      response.timeout(pairing == null ? _walletTimeout : _pairingTimeout),
      _openVarial(pairing).then((_) => null).catchError((Object error) {
        if (pairing == null) throw error;
        // The pairing request remains available for Varial's scanner.
        return null;
      }),
    ], eagerError: true);
    return responses.first as T;
  }

  @visibleForTesting
  static Uri varialLink([Uri? pairing]) => Uri(
    scheme: 'freighterwallet',
    // Android opens Varial for the scheme. WalletKit handles this host.
    host: 'wc-redirect',
    queryParameters: pairing == null ? null : {'uri': pairing.toString()},
  );

  Future<void> _openVarial([Uri? pairing]) async {
    if (!await launchUrl(
      varialLink(pairing),
      mode: LaunchMode.externalApplication,
    )) {
      throw const StellarWalletException(
        'Varial could not be opened. Install the Android wallet and try again.',
      );
    }
  }

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_busy || _disposed) {
      throw const StellarWalletException(
        'A Stellar wallet request is already open.',
      );
    }
    _busy = true;
    notifyListeners();
    try {
      return await action();
    } on TimeoutException {
      throw const StellarWalletException(
        'Varial did not finish the request. Check that it is on Stellar Testnet and try again.',
      );
    } catch (error) {
      final (code, message) = switch (error) {
        core.JsonRpcError(:final code, :final message) => (code, message),
        sign.ReownSignError(:final code, :final message) => (code, message),
        _ => (null, null),
      };
      if (message?.toLowerCase().contains('switch to') ?? false) {
        throw const StellarWalletException(
          'Switch Varial to Stellar Testnet and try again.',
        );
      }
      if (code == 4001 || code == 5000) {
        throw const StellarWalletException(
          'You declined the request in Varial.',
        );
      }
      rethrow;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final client = _client;
    if (client != null) {
      unawaited(client.core.relayClient.disconnect().catchError((Object _) {}));
    }
    super.dispose();
  }
}
