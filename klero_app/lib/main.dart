import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'screens/auth_screen.dart';
import 'screens/home_scan_screen.dart';
import 'theme/klero_design_system.dart';

const _supabaseUrl = String.fromEnvironment('SUPABASE_URL');
const _supabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
const _revenueCatTestStoreApiKey = 'test_gCVHrYNQoUVfIEaSlaVEdZIQzXl';
const _revenueCatAndroidApiKey = String.fromEnvironment(
  'REVENUECAT_ANDROID_API_KEY',
  defaultValue: kDebugMode ? _revenueCatTestStoreApiKey : '',
);
const _revenueCatIosApiKey = String.fromEnvironment(
  'REVENUECAT_IOS_API_KEY',
  defaultValue: kDebugMode ? _revenueCatTestStoreApiKey : '',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (_supabaseUrl.isEmpty || _supabaseAnonKey.isEmpty) {
    throw StateError(
      'Brak konfiguracji Supabase. Ustaw SUPABASE_URL i SUPABASE_ANON_KEY '
      'przez --dart-define.',
    );
  }

  await Supabase.initialize(
    url: _supabaseUrl,
    publishableKey: _supabaseAnonKey,
  );

  final revenueCatApiKey = _revenueCatApiKeyForCurrentPlatform();
  if (revenueCatApiKey != null) {
    if (revenueCatApiKey.isEmpty) {
      throw StateError(
        'Brak klucza RevenueCat dla tej platformy. Ustaw odpowiedni '
        'REVENUECAT_ANDROID_API_KEY lub REVENUECAT_IOS_API_KEY.',
      );
    }

    await Purchases.setLogLevel(kDebugMode ? LogLevel.debug : LogLevel.warn);
    await Purchases.configure(PurchasesConfiguration(revenueCatApiKey));

    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId != null) {
      await Purchases.logIn(userId);
    }
  }

  runApp(const KleroApp());
}

String? _revenueCatApiKeyForCurrentPlatform() {
  if (kIsWeb) return null;

  return switch (defaultTargetPlatform) {
    TargetPlatform.android => _revenueCatAndroidApiKey,
    TargetPlatform.iOS => _revenueCatIosApiKey,
    _ => null,
  };
}

class KleroApp extends StatelessWidget {
  const KleroApp({super.key});

  @override
  Widget build(BuildContext context) {
    final session = Supabase.instance.client.auth.currentSession;

    return MaterialApp(
      title: 'Klero',
      debugShowCheckedModeBanner: false,
      theme: KleroTheme.light,
      home: session != null ? const HomeScanScreen() : const AuthScreen(),
      routes: {
        HomeScanScreen.authRoute: (_) => const AuthScreen(),
      },
    );
  }
}
