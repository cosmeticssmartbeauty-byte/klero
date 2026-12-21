import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../models/klero_models.dart';
import '../services/file_download.dart';
import '../services/klero_api_service.dart';
import '../theme/klero_design_system.dart';
import 'paywall_screen.dart';

class LetterEditorScreen extends StatefulWidget {
  final ProjektPisma projekt;
  final KleroApiService? apiService;
  final String? reservationId;

  const LetterEditorScreen({
    super.key,
    required this.projekt,
    this.apiService,
    this.reservationId,
  });

  @override
  State<LetterEditorScreen> createState() => _LetterEditorScreenState();
}

class _LetterEditorScreenState extends State<LetterEditorScreen> {
  late final KleroApiService _apiService;

  late TextEditingController _dataCtrl;
  late TextEditingController _znakCtrl;
  late TextEditingController _nadawcaCtrl;
  late TextEditingController _adresatCtrl;
  late TextEditingController _tytulCtrl;
  late TextEditingController _trescCtrl;

  bool _isExporting = false;

  @override
  void initState() {
    super.initState();
    _apiService = widget.apiService ?? KleroApiService();
    _dataCtrl = TextEditingController(text: widget.projekt.miejscowoscIData);
    _znakCtrl = TextEditingController(text: widget.projekt.znakSprawy);
    _nadawcaCtrl = TextEditingController(text: widget.projekt.nadawcaDane);
    _adresatCtrl = TextEditingController(text: widget.projekt.adresatDane);
    _tytulCtrl = TextEditingController(text: widget.projekt.tytulPisma);
    _trescCtrl = TextEditingController(text: widget.projekt.trescWlasciwa);
  }

  @override
  void dispose() {
    _dataCtrl.dispose();
    _znakCtrl.dispose();
    _nadawcaCtrl.dispose();
    _adresatCtrl.dispose();
    _tytulCtrl.dispose();
    _trescCtrl.dispose();
    super.dispose();
  }

  Future<void> _downloadAndOpenDocx({int postPurchaseAttempt = 0}) async {
    setState(() => _isExporting = true);
    try {
      if (kIsWeb) {
        final bytes = await _apiService.exportDocxBytes(
          miejscowoscIData: _dataCtrl.text,
          nadawcaDane: _nadawcaCtrl.text,
          adresatDane: _adresatCtrl.text,
          znakSprawy: _znakCtrl.text,
          tytulPisma: _tytulCtrl.text,
          trescWlasciwa: _trescCtrl.text,
          reservationId: widget.reservationId,
        );
        final safeName = _tytulCtrl.text
            .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
            .padRight(10, '_')
            .substring(0, 10);
        downloadBytes(
          bytes,
          'Klero_$safeName.docx',
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        );
      } else {
        final file = await _apiService.exportAndSaveDocx(
          miejscowoscIData: _dataCtrl.text,
          nadawcaDane: _nadawcaCtrl.text,
          adresatDane: _adresatCtrl.text,
          znakSprawy: _znakCtrl.text,
          tytulPisma: _tytulCtrl.text,
          trescWlasciwa: _trescCtrl.text,
          reservationId: widget.reservationId,
        );

        final result = await OpenFilex.open(file.path);
        if (result.type != ResultType.done) {
          throw Exception(result.message);
        }
      }
    } on DocxPaymentRequiredException {
      if (!mounted) return;
      if (postPurchaseAttempt == 0) {
        final purchaseCompleted = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) =>
                PaywallScreen(forDocx: true, apiService: _apiService),
          ),
        );
        if (!mounted || purchaseCompleted != true) return;
        await Future<void>.delayed(const Duration(seconds: 1));
        if (mounted) await _downloadAndOpenDocx(postPurchaseAttempt: 1);
      } else if (postPurchaseAttempt < 3) {
        await Future<void>.delayed(Duration(seconds: postPurchaseAttempt));
        if (mounted) {
          await _downloadAndOpenDocx(
            postPurchaseAttempt: postPurchaseAttempt + 1,
          );
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Zakup został przyjęty. Kredyt DOCX jeszcze się nie pojawił; '
              'spróbuj ponownie za chwilę.',
            ),
          ),
        );
      }
    } on QuotaExceededException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error.message)));
    } on DocxReservationExpiredException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.toString())),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Błąd eksportu: $e'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Edytor pisma')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(KleroSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const KleroPageHeader(
              eyebrow: 'DOKUMENT DO EDYCJI',
              title: 'Dopracuj projekt pisma',
              description:
                  'Uzupełnij dane i sprawdź treść przed wygenerowaniem pliku.',
            ),
            const SizedBox(height: KleroSpacing.lg),
            if (widget.projekt.brakujaceInformacje.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF5E8),
                  borderRadius: BorderRadius.circular(KleroRadii.control),
                  border: Border.all(color: const Color(0xFFF0D6B2)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Uzupełnij przed wysłaniem:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ...widget.projekt.brakujaceInformacje.map(
                      (info) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• $info',
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            const KleroSectionHeading(
              title: 'Dane dokumentu',
              description: 'Sprawdź miejscowość, sygnaturę i strony sprawy.',
            ),
            const SizedBox(height: KleroSpacing.md),
            TextField(
              controller: _dataCtrl,
              decoration: const InputDecoration(
                labelText: 'Miejscowość i data',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _znakCtrl,
              decoration: const InputDecoration(
                labelText: 'Znak sprawy / Sygnatura',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nadawcaCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Twoje dane (Nadawca)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _adresatCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Dane organu / sądu (Adresat)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            const KleroSectionHeading(
              title: 'Treść pisma',
              description:
                  'Możesz edytować projekt przed eksportem do DOCX. '
                  'Kopiowanie treści jest wyłączone — gotowe pismo pobierzesz jako plik DOCX.',
            ),
            const SizedBox(height: KleroSpacing.md),
            TextField(
              controller: _tytulCtrl,
              enableInteractiveSelection: false,
              contextMenuBuilder: (_, _) => const SizedBox.shrink(),
              decoration: const InputDecoration(
                labelText: 'Tytuł pisma',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _trescCtrl,
              maxLines: 14,
              enableInteractiveSelection: false,
              contextMenuBuilder: (_, _) => const SizedBox.shrink(),
              decoration: const InputDecoration(
                labelText: 'Treść pisma',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _isExporting ? null : _downloadAndOpenDocx,
              icon: _isExporting
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.download_rounded),
              label: const Text(
                'Generuj i otwórz plik Word (.DOCX)',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }
}
