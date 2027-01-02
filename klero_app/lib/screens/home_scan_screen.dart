import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';

import '../services/klero_api_service.dart';
import 'paywall_screen.dart';
import 'analysis_result_screen.dart';
import 'privacy_policy_screen.dart';
import 'terms_screen.dart';
import '../theme/klero_design_system.dart';

enum _AccountAction { signOut, deleteAccount }

class HomeScanScreen extends StatefulWidget {
  static const String authRoute = '/auth';

  const HomeScanScreen({super.key});

  @override
  State<HomeScanScreen> createState() => _HomeScanScreenState();
}

class _HomeScanScreenState extends State<HomeScanScreen> {
  final KleroApiService _apiService = KleroApiService();
  final TextEditingController _contextController = TextEditingController();

  Uint8List? _selectedBytes;
  String? _selectedName;
  String _selectedTone = 'formalny';
  bool _isLoading = false;

  Future<void> _openSubscriptionPortal() async {
    if (!kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Subskrypcją kupioną w aplikacji zarządzasz w ustawieniach '
            'Apple App Store lub Google Play.',
          ),
        ),
      );
      return;
    }
    try {
      final url = await _apiService.createPortalSession();
      final opened = await launchUrl(Uri.parse(url), webOnlyWindowName: '_blank');
      if (!opened) {
        throw const SubscriptionPortalException(
          'Nie udało się otworzyć panelu. Sprawdź, czy przeglądarka nie blokuje nowych kart.',
        );
      }
    } on SubscriptionPortalException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Nie udało się otworzyć panelu subskrypcji. Sprawdź połączenie i spróbuj ponownie.',
          ),
        ),
      );
    }
  }

  Future<void> _signOut() async {
    try {
      await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
      if (!mounted) return;
      await Navigator.of(context).pushNamedAndRemoveUntil<void>(
        HomeScanScreen.authRoute,
        (_) => false,
      );
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się wylogować: $error')),
      );
    }
  }

  Future<void> _confirmAccountDeletion() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Usunąć konto?'),
        content: const Text(
          'Konto i powiązany profil zostaną trwale usunięte. Tej operacji '
          'nie można cofnąć. Usunięcie konta nie anuluje subskrypcji kupionej '
          'w Google Play, Apple App Store ani przez Stripe. Anuluj subskrypcję '
          'osobno przed usunięciem konta.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Anuluj'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Usuń konto'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isLoading = true);
    try {
      await _apiService.deleteAccount();
      await Supabase.instance.client.auth.signOut(
        scope: SignOutScope.local,
      );
      if (!mounted) return;
      await Navigator.of(context).pushNamedAndRemoveUntil<void>(
        HomeScanScreen.authRoute,
        (_) => false,
      );
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się usunąć konta: $error')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _openTerms() {
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute<void>(builder: (_) => const TermsScreen()));
  }

  void _openPrivacyPolicy() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyScreen()),
    );
  }

  Future<void> _pickFromCamera() async {
    final picker = ImagePicker();
    final photo = await picker.pickImage(
      source: ImageSource.camera,
      imageQuality: 90,
    );
    if (photo != null && mounted) {
      final bytes = await photo.readAsBytes();
      if (!mounted) return;
      setState(() {
        _selectedBytes = bytes;
        _selectedName = photo.name.isEmpty ? 'zdjecie.jpg' : photo.name;
      });
    }
  }

  Future<void> _pickFileOrPdf() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
      withData: true,
    );
    final picked = result?.files.single;
    if (picked != null && picked.bytes != null && mounted) {
      setState(() {
        _selectedBytes = picked.bytes;
        _selectedName = picked.name;
      });
    }
  }

  Future<void> _startAnalysis({int postPurchaseAttempt = 0}) async {
    if (_selectedBytes == null || _selectedName == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Najpierw zrób zdjęcie pisma lub wybierz plik PDF.'),
        ),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final result = await _apiService.analyzeDocument(
        bytes: _selectedBytes!,
        fileName: _selectedName!,
        tone: _selectedTone,
        dodatkowyKontekst: _contextController.text.trim(),
      );

      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AnalysisResultScreen(
            analysis: result,
            apiService: _apiService,
            selectedTone: _selectedTone,
            documentBytes: _selectedBytes!,
            fileName: _selectedName!,
            dodatkowyKontekst: _contextController.text.trim(),
          ),
        ),
      );
    } on QuotaExceededException {
      if (!mounted) return;
      if (postPurchaseAttempt == 0) {
        final purchaseCompleted = await Navigator.push<bool>(
          context,
          MaterialPageRoute(builder: (_) => const PaywallScreen()),
        );
        if (!mounted || purchaseCompleted != true) return;
        await Future<void>.delayed(const Duration(seconds: 1));
        if (mounted) {
          await _startAnalysis(postPurchaseAttempt: 1);
        }
      } else if (postPurchaseAttempt < 3) {
        await Future<void>.delayed(Duration(seconds: postPurchaseAttempt));
        if (mounted) {
          await _startAnalysis(postPurchaseAttempt: postPurchaseAttempt + 1);
        }
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Zakup został przyjęty. Kredyt jeszcze się nie pojawił; '
              'spróbuj ponownie za chwilę.',
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  void dispose() {
    _contextController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const KleroBrandMark(compact: true),
        centerTitle: false,
        actions: [
          IconButton(
            onPressed: _openSubscriptionPortal,
            tooltip: 'Zarządzaj subskrypcją',
            icon: const Icon(Icons.manage_accounts_outlined),
          ),
          IconButton(
            onPressed: _openTerms,
            tooltip: 'Regulamin',
            icon: const Icon(Icons.policy_outlined),
          ),
          IconButton(
            onPressed: _openPrivacyPolicy,
            tooltip: 'Polityka prywatności',
            icon: const Icon(Icons.privacy_tip_outlined),
          ),
          PopupMenuButton<_AccountAction>(
            tooltip: 'Konto',
            onSelected: (action) {
              switch (action) {
                case _AccountAction.signOut:
                  _signOut();
                case _AccountAction.deleteAccount:
                  _confirmAccountDeletion();
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: _AccountAction.signOut,
                child: Text('Wyloguj się'),
              ),
              PopupMenuItem(
                value: _AccountAction.deleteAccount,
                child: Text('Usuń konto'),
              ),
            ],
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const KleroPageHeader(
              eyebrow: 'ANALIZA DOKUMENTU',
              title: 'Przeanalizuj pismo urzędowe',
              description:
                  'Zrób zdjęcie lub wgraj PDF. Klero uporządkuje najważniejsze '
                  'informacje, terminy i możliwe dalsze kroki.',
            ),
            const SizedBox(height: KleroSpacing.lg),
            const KleroSectionHeading(
              title: '1. Dodaj dokument',
              description: 'Zrób zdjęcie lub wybierz plik z urządzenia.',
            ),
            const SizedBox(height: KleroSpacing.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isLoading ? null : _pickFromCamera,
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: const Text('Zrób zdjęcie'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isLoading ? null : _pickFileOrPdf,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: const Text('Wgraj PDF / Plik'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                ),
              ],
            ),
            if (_selectedBytes != null && _selectedName != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: KleroColors.paleBlue,
                  borderRadius: BorderRadius.circular(KleroRadii.control),
                  border: Border.all(color: KleroColors.border),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.description_outlined,
                      color: KleroColors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _selectedName!,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => setState(() {
                        _selectedBytes = null;
                        _selectedName = null;
                      }),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: KleroSpacing.lg),
            const KleroSectionHeading(
              title: '2. Wybierz styl odpowiedzi',
              description: 'Dopasuj ton pisma do sytuacji.',
            ),
            const SizedBox(height: KleroSpacing.md),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'dyplomatyczny', label: Text('Ugodowy')),
                ButtonSegment(value: 'formalny', label: Text('Formalny')),
                ButtonSegment(value: 'twardy_procesowy', label: Text('Twardy')),
              ],
              selected: {_selectedTone},
              onSelectionChanged: (newSelection) {
                setState(() => _selectedTone = newSelection.first);
              },
            ),
            const SizedBox(height: KleroSpacing.lg),
            const KleroSectionHeading(
              title: '3. Dodaj kontekst',
              description: 'Informacje uzupełniające są opcjonalne.',
            ),
            const SizedBox(height: KleroSpacing.md),
            TextField(
              controller: _contextController,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: 'Np. Odebrałem list polecony wczoraj, kwota została już zapłacona...',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 28),
            FilledButton(
              onPressed: _isLoading ? null : _startAnalysis,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _isLoading
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'Analizuj dokument',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
