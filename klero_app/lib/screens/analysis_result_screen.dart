import 'package:flutter/material.dart';

import '../models/klero_models.dart';
import '../services/klero_api_service.dart';
import '../theme/klero_design_system.dart';
import 'letter_editor_screen.dart';

class AnalysisResultScreen extends StatefulWidget {
  final AnalizaKleroResponse analysis;
  final KleroApiService apiService;
  final String selectedTone;

  const AnalysisResultScreen({
    super.key,
    required this.analysis,
    required this.apiService,
    this.selectedTone = 'formalny',
  });

  @override
  State<AnalysisResultScreen> createState() => _AnalysisResultScreenState();
}

class _AnalysisResultScreenState extends State<AnalysisResultScreen> {
  bool? _feedbackSent;
  bool _isSendingFeedback = false;

  Future<void> _submitRating(bool isPositive) async {
    if (_feedbackSent != null || _isSendingFeedback) return;
    setState(() => _isSendingFeedback = true);

    try {
      await widget.apiService.sendLearningFeedback(
        documentCategory: widget.analysis.metadane.nadawca.isNotEmpty
            ? widget.analysis.metadane.nadawca
            : 'Ogólne',
        tone: widget.selectedTone,
        issueSummary: widget.analysis.tlumaczenieNaLudzki.sednoSprawy,
        finalResponseText:
            '${widget.analysis.rekomendowanaStrategia.wybranyKierunek}\n'
            '${widget.analysis.rekomendowanaStrategia.uzasadnienieStrategii}\n'
            '${widget.analysis.projektPisma.trescWlasciwa}',
        isPositive: isPositive,
      );
      if (!mounted) return;
      setState(() => _feedbackSent = isPositive);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nie udało się wysłać oceny. Spróbuj ponownie.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSendingFeedback = false);
    }
  }

  Widget _buildLearningFeedbackCard() {
    if (_feedbackSent != null) {
      return Card(
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: KleroColors.success.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(KleroRadii.card),
            border: Border.all(
              color: KleroColors.success.withValues(alpha: 0.35),
            ),
          ),
          child: const Row(
            children: [
              Icon(Icons.check_circle, color: KleroColors.success, size: 20),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Dziękujemy! Zanonimizowany wzorzec pomoże ulepszyć kolejne analizy.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: KleroColors.success,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Czy ta analiza jest pomocna?',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: KleroColors.ink,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Twoja ocena uczy system (bez zapisywania danych osobowych).',
              style: TextStyle(fontSize: 12, color: KleroColors.mutedInk),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isSendingFeedback
                        ? null
                        : () => _submitRating(true),
                    icon: const Icon(
                      Icons.thumb_up_alt_outlined,
                      size: 18,
                      color: KleroColors.success,
                    ),
                    label: const Text('Tak, trafna'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isSendingFeedback
                        ? null
                        : () => _submitRating(false),
                    icon: const Icon(
                      Icons.thumb_down_alt_outlined,
                      size: 18,
                      color: KleroColors.danger,
                    ),
                    label: const Text('Wymaga poprawy'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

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
            _buildLearningFeedbackCard(),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () {
                if (_feedbackSent == null) {
                  _submitRating(true);
                }
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        LetterEditorScreen(projekt: analysis.projektPisma),
                  ),
                );
              },
              icon: const Icon(Icons.edit_document),
              label: const Text(
                'Uzupełnij dane i pobierz pismo (.DOCX)',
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
