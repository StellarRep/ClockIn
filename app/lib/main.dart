import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/stellar/stellar_job.dart';
import 'core/stellar/stellar_mobile_api.dart';
import 'features/contracts/stellar_jobs_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'core/providers/app_providers.dart';
import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'features/contracts/contract_detail_screen.dart';
import 'features/contracts/contracts_list_screen.dart';
import 'features/profile/my_profile_screen.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'features/search/lookup_worker_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/wallet_connect/connect_wallet_screen.dart';
import 'firebase_options.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (_) {}
  debugPrint(
    '[FCM Background] Message: ${message.messageId}, Data: ${message.data}',
  );
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('[Firebase] Initialization error: $e');
  }
  runApp(const ProviderScope(child: ClockInApp()));
}

/// Root ClockIn Application.
class ClockInApp extends StatelessWidget {
  const ClockInApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ClockIn',
      theme: AppTheme.lightTheme,
      debugShowCheckedModeBanner: false,
      home: const AppShell(),
    );
  }
}

/// Navigation Shell for ClockIn mobile dApp.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  int _currentIndex = 2; // Defaults to Connect tab (index 2) when disconnected

  static const _device = MethodChannel('com.clockin.clockin/device');

  Future<void> _showStellarInvite(String? link) async {
    if (!mounted || link == null) return;
    final uri = Uri.tryParse(link);
    final valid =
        uri != null &&
        uri.scheme == 'clockin-stellar' &&
        uri.authority == 'invite' &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.pathSegments.length == 1 &&
        isStellarJobId(uri.pathSegments.single);
    if (!valid || !StellarMobileApi.isAvailable) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            valid
                ? 'Install the Stellar Testnet build to open this invitation.'
                : 'Ask the client for a valid ClockIn job invitation.',
          ),
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            StellarJobsScreen(inviteReference: uri.pathSegments.single),
      ),
    );
  }

  Future<void> _listenForStellarInvites() async {
    if (!mounted) return;
    _device.setMethodCallHandler((call) async {
      if (call.method == 'stellarInvite') {
        await _showStellarInvite(call.arguments as String?);
      }
    });
    try {
      await _showStellarInvite(
        await _device.invokeMethod<String>('takeStellarInvite'),
      );
    } on MissingPluginException {
      // Stellar invite delivery uses the Android activity.
    }
  }

  @override
  void dispose() {
    _device.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _listenForStellarInvites(),
    );
    final wallet = ref.read(walletStateProvider);
    _currentIndex = wallet.isConnected ? 0 : 2;
    if (wallet.isConnected && wallet.address != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _initializeNotifications(wallet.address!);
      });
    }

    ref.listenManual(walletStateProvider, (prev, next) {
      if (next.isConnected &&
          next.address != null &&
          prev?.address != next.address) {
        _initializeNotifications(next.address!);
      }
    });
  }

  Future<void> _initializeNotifications(String walletAddress) async {
    final syncService = ref.read(firebaseSyncServiceProvider);
    syncService.initializeFcm(
      walletAddress: walletAddress,
      onForegroundMessage: (msg) {
        final title = msg.notification?.title ?? 'Contract Alert';
        final body = msg.notification?.body ?? '';
        final contractId = msg.data['contractId'] as String?;
        _showNotificationBanner(title, body, contractId);
      },
    );
    _setupNotificationListener(walletAddress);

    // Refresh this device's published X25519 key if it already carries a wallet
    // attestation. Deliberately never prompts: requesting an MWA signature here
    // would chain a second wallet handoff onto the connect flow. The one-time
    // attestation is a user-driven action in Settings instead.
    await ref
        .read(encryptionKeyRegistryProvider)
        .publishIfAttested(walletAddress);
  }

  void _setupNotificationListener(String walletAddress) {
    ref
        .read(firebaseSyncServiceProvider)
        .listenToUserNotifications(
          walletAddress,
          (notification) => _handleNotification(walletAddress, notification),
        );
  }

  /// Handles one inbound notification: suppresses it if it is about a contract
  /// that has already settled, then marks it read either way.
  ///
  /// Marking read is what stops redelivery — the listener queries
  /// `isRead == false`, and Firestore replays every matching document as an
  /// `added` change each time that listener attaches. An unconsumed notification
  /// is therefore shown again on every wallet connect, forever.
  ///
  /// The status check exists because a notification is a point-in-time event
  /// while the contract keeps moving: "deliverables ready for review" is
  /// meaningless once the employer has already released payment, so the banner
  /// is dropped rather than shown against a completed contract.
  Future<void> _handleNotification(
    String walletAddress,
    Map<String, dynamic> notification,
  ) async {
    final notificationId = notification['id'] as String?;
    final contractId = notification['contractId'] as String?;
    final title = notification['title'] as String? ?? 'Contract Alert';
    final body = notification['body'] as String? ?? '';

    var isStale = false;
    if (contractId != null && contractId.isNotEmpty) {
      try {
        final contract = await ref
            .read(contractRepositoryProvider)
            .getContract(contractId);
        isStale = contract?.status.isTerminal ?? false;
      } catch (e) {
        // Can't determine status (offline, RPC error) — show it rather than
        // silently swallowing a potentially live event.
        debugPrint('[Notifications] Could not resolve $contractId status: $e');
      }
    }

    if (isStale) {
      debugPrint(
        '[Notifications] Suppressing notification for settled contract $contractId.',
      );
    } else if (mounted) {
      _showNotificationBanner(title, body, contractId);
    }

    if (notificationId != null) {
      await ref
          .read(firebaseSyncServiceProvider)
          .markNotificationRead(walletAddress, notificationId);
    }
  }

  void _showNotificationBanner(String title, String body, String? contractId) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
            if (body.isNotEmpty)
              Text(body, style: const TextStyle(fontSize: 12)),
          ],
        ),
        backgroundColor: AppColors.primaryContainer,
        behavior: SnackBarBehavior.floating,
        action: contractId != null
            ? SnackBarAction(
                label: 'View',
                textColor: Colors.white,
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          ContractDetailScreen(contractId: contractId),
                    ),
                  );
                },
              )
            : null,
        duration: const Duration(seconds: 6),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wallet = ref.watch(walletStateProvider);

    // If wallet transitions from connected to disconnected, route back to Connect tab
    ref.listen<WalletState>(walletStateProvider, (previous, next) {
      if (previous?.isConnected == true && !next.isConnected) {
        setState(() {
          _currentIndex = 2;
        });
      }
    });

    final screens = [
      // Tab 0: Contracts (P2P Escrow)
      const ContractsListScreen(),

      // Tab 1: Look Up Worker
      const LookupWorkerScreen(),

      // Tab 2: Profile / Connect
      wallet.isConnected
          ? const MyProfileScreen()
          : const ConnectWalletScreen(),

      // Tab 3: Settings & Devnet Info
      const SettingsScreen(),
    ];

    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: screens),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) {
          setState(() {
            _currentIndex = index;
          });
        },
        backgroundColor: AppColors.surfaceContainerLowest,
        indicatorColor: AppColors.secondaryContainer.withValues(alpha: 0.5),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.handshake_outlined),
            selectedIcon: Icon(
              Icons.handshake_rounded,
              color: AppColors.primary,
            ),
            label: 'Contracts',
          ),
          const NavigationDestination(
            icon: Icon(Icons.search_rounded),
            selectedIcon: Icon(Icons.search, color: AppColors.primary),
            label: 'Look Up',
          ),
          NavigationDestination(
            icon: const Icon(Icons.person_outline_rounded),
            selectedIcon: const Icon(
              Icons.person_rounded,
              color: AppColors.primary,
            ),
            label: wallet.isConnected ? 'Profile' : 'Connect',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(
              Icons.settings_rounded,
              color: AppColors.primary,
            ),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}
