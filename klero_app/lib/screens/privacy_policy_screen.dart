import 'package:flutter/material.dart';

import '../theme/klero_design_system.dart';

class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  static const _sections = <_PrivacySection>[
    _PrivacySection('1. Administrator Danych Osobowych', [
      'Administratorem Twoich danych osobowych jest Smart Beauty Cosmetics Sp. z o. o. z siedzibą przy ul. Jerzego Kukuczki 4, 41-219 Sosnowiec, KRS 0001117041, NIP: 6443584316, REGON: 529193127 (dalej: „Administrator”).',
      'W sprawach związanych z ochroną danych osobowych możesz skontaktować się z nami pod adresem e-mail: cosmeticssmartbeauty@gmail.com.',
    ]),
    _PrivacySection(
      '2. Dwie role w przetwarzaniu danych (Dane Konta vs. Treść Dokumentów)',
      [
        'Ze względu na specyfikę Aplikacji Klero przetwarzamy dane w dwóch odrębnych rolach:',
        '1. Jako Administrator Danych – w odniesieniu do danych niezbędnych do założenia i obsługi Twojego Konta (adres e-mail, identyfikator użytkownika UUID, typ konta, historia transakcji i status pakietu).',
        '2. Jako Podmiot Przetwarzający (Procesor – art. 28 RODO) – w odniesieniu do danych osobowych zawartych wewnątrz skanów i plików PDF wgrywanych przez Ciebie do analizy (takich jak imiona, nazwiska, adresy, numery PESEL, NIP, sygnatury spraw czy dane stron postępowań). Wgrywając dokument, polecasz nam jego zautomatyzowane przetworzenie wyłącznie w celu wygenerowania analizy i projektu pisma na Twoje potrzeby.',
      ],
    ),
    _PrivacySection.entries(
      '3. Cele, podstawy prawne i zakres przetwarzanych danych',
      entries: [
        _DataProcessingEntry(
          purpose: 'Rejestracja i utrzymanie Konta w Aplikacji',
          data: 'Adres e-mail, zaszyfrowane hasło, UUID, wybrany typ konta (osoba prywatna / firma)',
          legalBasis: 'Art. 6 ust. 1 lit. b RODO (wykonanie umowy)',
        ),
        _DataProcessingEntry(
          purpose: 'Wykonanie Usługi Analizy AI i wygenerowanie pliku .docx',
          data: 'Obraz lub plik PDF wgranego dokumentu, dodatkowy kontekst wpisany przez Użytkownika',
          legalBasis: 'Art. 6 ust. 1 lit. b RODO (wykonanie umowy na żądanie Użytkownika)',
        ),
        _DataProcessingEntry(
          purpose: 'Obsługa płatności, subskrypcji, limitów i wystawianie faktur VAT',
          data: 'Identyfikator transakcji, historia zakupów, status subskrypcji, dane firmy (NIP, nazwa, adres przy fakturze B2B)',
          legalBasis: 'Art. 6 ust. 1 lit. b oraz lit. c RODO (obowiązek podatkowy i księgowy)',
        ),
        _DataProcessingEntry(
          purpose: 'Zabezpieczenie przed nadużyciami (np. wielokrotnym wykorzystaniem okresu próbnego) i dochodzenie roszczeń',
          data: 'Logi techniczne, historia wykorzystania limitów, identyfikatory transakcji',
          legalBasis: 'Art. 6 ust. 1 lit. f RODO (prawnie uzasadniony interes Administratora)',
        ),
      ],
    ),
    _PrivacySection(
      '4. Przetwarzanie dokumentów przez Sztuczną Inteligencję (Google Gemini API) i Zaufani Odbiorcy',
      [
        'Aby zapewnić działanie Aplikacji, korzystamy wyłącznie ze sprawdzonych dostawców infrastruktury chmurowej:',
        '1. Google Cloud / Google Gemini API (analiza dokumentów): Przesyłane obrazy i pliki PDF przekazywane są szyfrowanym połączeniem (TLS) do komercyjnego interfejsu API dostarczanego przez Google Ireland Limited / Google LLC w celu jednorazowej analizy i wygenerowania odpowiedzi. Przesyłane dokumenty oraz wygenerowane pisma NIE są wykorzystywane przez Google ani przez Administratora do trenowania publicznych modeli sztucznej inteligencji. Dodatkowo silnik Klero stosuje automatyczne maskowanie wrażliwych ciągów znaków (takich jak numery PESEL, NIP i numery rachunków bankowych) w warstwie wyjściowej.',
        '2. Supabase Inc. (baza danych i uwierzytelnianie): Przechowywanie danych logowania, salda kredytów oraz statusu subskrypcji na zabezpieczonych serwerach chmurowych (region Europejski / EOG).',
        '3. RevenueCat Inc., Apple Inc., Google LLC oraz Stripe Payments Europe Ltd.: Obsługa płatności w aplikacji oraz subskrypcji. Administrator nie przechowuje pełnych numerów Twoich kart płatniczych.',
      ],
    ),
    _PrivacySection(
      '5. Transfer danych poza Europejski Obszar Gospodarczy (EOG)',
      [
        'W związku z korzystaniem z globalnej infrastruktury chmurowej (Google, Stripe, RevenueCat), dane mogą być przetwarzane na serwerach zlokalizowanych w Stanach Zjednoczonych. Transfer ten odbywa się wyłącznie na podstawie zatwierdzonych przez Komisję Europejską mechanizmów bezpieczeństwa, w szczególności EU-U.S. Data Privacy Framework (DPF) oraz Standardowych Klauzul Umownych (SCC).',
      ],
    ),
    _PrivacySection('6. Okres przechowywania danych (Retencja)', [
      '• Pliki źródłowe (zdjęcia i PDF dokumentów): Przetwarzane są wyłącznie w pamięci operacyjnej podczas generowania analizy i usuwane automatycznie niezwłocznie po zakończeniu przetwarzania (nie dłużej niż w ciągu 24 godzin w przypadku bufora technicznego).',
      '• Dane Konta: Przechowywane są przez okres posiadania aktywnego Konta w Aplikacji, a po jego usunięciu – niezwłocznie kasowane, z wyjątkiem danych niezbędnych do celów księgowych i podatkowych (faktury, potwierdzenia transakcji), które przechowujemy przez okres 5 lat licząc od końca roku kalendarzowego, w którym powstał obowiązek podatkowy.',
    ]),
    _PrivacySection('7. Twoje prawa wynikające z RODO', [
      'Przysługuje Ci prawo do:',
      '1. dostępu do swoich danych oraz otrzymania ich kopii;',
      '2. sprostowania (poprawiania) nieprawidłowych danych;',
      '3. usunięcia danych („prawo do bycia zapomnianym”) – żądanie usunięcia Konta możesz wysłać na adres cosmeticssmartbeauty@gmail.com;',
      '4. ograniczenia przetwarzania oraz przenoszenia danych;',
      '5. wniesienia skargi do organu nadzorczego – Prezesa Urzędu Ochrony Danych Osobowych (PUODO), ul. Stawki 2, 00-193 Warszawa.',
    ]),
    _PrivacySection('8. Bezpieczeństwo danych', [
      'Stosujemy szyfrowanie komunikacji protokołem HTTPS/TLS, izolację dostępu do bazy danych na poziomie wierszy (Row Level Security), autoryzację tokenami JWT oraz mechanizmy maskowania danych wrażliwych.',
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Polityka prywatności')),
      body: SelectionArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              padding: const EdgeInsets.all(KleroSpacing.lg),
              children: [
                Text(
                  'POLITYKA PRYWATNOŚCI I OCHRONA DANYCH OSOBOWYCH (RODO) '
                  'APLIKACJI KLERO',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Ostatnia aktualizacja: 12.12.2026 r.',
                  style: theme.textTheme.bodyLarge,
                ),
                for (final section in _sections) ...[
                  const SizedBox(height: 24),
                  Text(
                    section.heading,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final paragraph in section.paragraphs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        paragraph,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          height: 1.5,
                        ),
                      ),
                    ),
                  for (final entry in section.entries)
                    Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.purpose,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 8),
                            _PolicyDetail(
                              label: 'Zakres danych',
                              value: entry.data,
                            ),
                            const SizedBox(height: 8),
                            _PolicyDetail(
                              label: 'Podstawa prawna',
                              value: entry.legalBasis,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PrivacySection {
  const _PrivacySection(this.heading, [this.paragraphs = const []])
    : entries = const [];

  const _PrivacySection.entries(this.heading, {required this.entries})
    : paragraphs = const [];

  final String heading;
  final List<String> paragraphs;
  final List<_DataProcessingEntry> entries;
}

class _DataProcessingEntry {
  const _DataProcessingEntry({
    required this.purpose,
    required this.data,
    required this.legalBasis,
  });

  final String purpose;
  final String data;
  final String legalBasis;
}

class _PolicyDetail extends StatelessWidget {
  const _PolicyDetail({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: Theme.of(context).textTheme.bodyMedium,
        children: [
          TextSpan(
            text: '$label: ',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          TextSpan(text: value),
        ],
      ),
    );
  }
}
