import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/klero_models.dart';
import '../services/klero_api_service.dart';
import '../theme/klero_design_system.dart';
import 'letter_editor_screen.dart';
import 'paywall_screen.dart';

class AnalysisResultScreen extends StatefulWidget {
  final AnalizaKleroResponse analysis;
  final KleroApiService apiService;
  final String selectedTone;
  final Uint8List documentBytes;
  final String fileName;
  final String dodatkowyKontekst;

  const AnalysisResultScreen({
    super.key,
    required this.analysis,
    required this.apiService,
    required this.documentBytes,
    required this.fileName,
    this.dodatkowyKontekst = '',
    this.selectedTone = 'formalny',
  });

  @override
  State<AnalysisResultScreen> createState() => _AnalysisResultScreenState();
}

class _AnalysisResultScreenState extends State<AnalysisResultScreen> {
  bool _isGeneratingDraft = false;

  Color _urgencyColor(String pilnosc) {
    switch (pilnosc.toUpperCase()) {
      case 'WYSOKA':
        return Colors.red.shade700;
      case 'NISKA':
        return Colors.green.shade700;
      default:
        return Colors.orange.shade800;
    }
  }

  Future<void> _generateDraft({int postPurchaseAttempt = 0}) async {
    setState(() => _isGeneratingDraft = true);
    try {
      final generatedDraft = await widget.apiService.generateDraft(
        bytes: widget.documentBytes,
        fileName: widget.fileName,
        tone: widget.selectedTone,
        dodatkowyKontekst: widget.dodatkowyKontekst,
      );

      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => LetterEditorScreen(
            projekt: generatedDraft.projektPisma,
            apiService: widget.apiService,
            reservationId: generatedDraft.reservationId,
          ),
        ),
      );
    } on DocxPaymentRequiredException {
      if (!mounted) return;
      if (postPurchaseAttempt == 0) {
        final purchaseCompleted = await Navigator.push<bool>(
          context,
          MaterialPageRoute(
            builder: (_) => PaywallScreen(
              forDocx: true,
              apiService: widget.apiService,
            ),
          ),
        );
        if (!mounted || purchaseCompleted != true) return;
        await Future<void>.delayed(const Duration(seconds: 1));
        if (mounted) await _generateDraft(postPurchaseAttempt: 1);
      } else if (postPurchaseAttempt < 3) {
        await Future<void>.delayed(Duration(seconds: postPurchaseAttempt));
        if (mounted) {
          await _generateDraft(postPurchaseAttempt: postPurchaseAttempt + 1);
        }
      } else if (mounted) {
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
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Nie udało się wygenerować projektu: $error'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) setState(() => _isGeneratingDraft = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final analysis = widget.analysis;
    final badgeColor = _urgencyColor(analysis.metadane.pilnosc);

    return Scaffold(
      appBar: AppBar(title: const Text('Analiza Klero')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(KleroSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const KleroPageHeader(
              eyebrow: 'RAPORT GOTOWY',
              title: 'Najważniejsze informacje',
              description:
                  'Sprawdź podsumowanie, termin i rekomendowane kolejne kroki.',
            ),
            const SizedBox(height: KleroSpacing.lg),
            Card(
              elevation: 1,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: badgeColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'PILNOŚĆ: ${analysis.metadane.pilnosc}',
                        style: TextStyle(
                          color: badgeColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      analysis.metadane.rodzajPisma,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('Nadawca: ${analysis.metadane.nadawca}'),
                    Text('Sygnatura: ${analysis.metadane.sygnatura}'),
                    const Divider(height: 24),
                    Row(
                      children: [
                        Icon(Icons.timer_outlined, color: Colors.red.shade700),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Termin: ${analysis.terminyIRyzyka.terminOdpowiedzi}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: Colors.red.shade700,
                              fontSize: 15,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Ryzyko braku reakcji: ${analysis.terminyIRyzyka.rygorPrawomocnosciLubKary}',
                      style: TextStyle(
                        color: Colors.grey.shade800,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              elevation: 1,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'O co chodzi (prosto i konkretnie)',
                      style: TextStyle(
                        color: KleroColors.ink,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(analysis.tlumaczenieNaLudzki.sednoSprawy),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: KleroColors.paleBlue,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Co musisz zrobić teraz:',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            analysis.tlumaczenieNaLudzki.coMusiszZrobicTeraz,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              elevation: 1,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Audyt słabych punktów pisma',
                      style: TextStyle(
                        color: KleroColors.ink,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...analysis.audytBledowIHakow.map(
                      (blad) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '• ',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Expanded(child: Text(blad)),
                          ],
                        ),
                      ),
                    ),
                    const Divider(height: 20),
                    Text(
                      'Strategia: ${analysis.rekomendowanaStrategia.wybranyKierunek}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Text(analysis.rekomendowanaStrategia.uzasadnienieStrategii),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'Pełny projekt jest dostępny po opłaceniu pobrania DOCX lub w ramach aktywnego planu. Podczas edycji rezerwujemy jedno pobranie na 60 minut; limit zostanie zużyty po udanym eksporcie.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _isGeneratingDraft ? null : _generateDraft,
              icon: _isGeneratingDraft
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.edit_document),
              label: Text(
                _isGeneratingDraft
                    ? 'Generuję projekt...'
                    : 'Wygeneruj pełny projekt pisma',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}
