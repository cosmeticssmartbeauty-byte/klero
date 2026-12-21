import 'package:flutter/material.dart';

import '../theme/klero_design_system.dart';

class TermsScreen extends StatelessWidget {
  const TermsScreen({super.key});

  static const _sections = <_TermsSection>[
    _TermsSection('§ 1. Postanowienia ogólne i definicje', [
      '1. Niniejszy Regulamin określa zasady korzystania z aplikacji mobilnej oraz serwisu internetowego Klero (dalej: „Aplikacja”), prowadzonych przez Smart Beauty Cosmetics Sp. z o. o., z siedzibą przy ul. Jerzego Kukuczki 4, 41-219 Sosnowiec, wpisaną do rejestru przedsiębiorców Krajowego Rejestru Sądowego pod numerem KRS 0001117041, NIP: 6443584316, REGON: 529193127, BDO: 000709002, rachunek bankowy: 73 1870 1045 2078 1082 6739 0001, adres e-mail do kontaktu: cosmeticssmartbeauty@gmail.com (dalej: „Usługodawca”).',
      '2. Regulamin jest regulaminem w rozumieniu art. 8 ustawy z dnia 18 lipca 2002 r. o świadczeniu usług drogą elektroniczną.',
      '3. Użyte w Regulaminie pojęcia oznaczają:\na) Użytkownik – osoba fizyczna posiadająca pełną zdolność do czynności prawnych, osoba prawna lub jednostka organizacyjna korzystająca z Aplikacji;\nb) Konsument – Użytkownik będący osobą fizyczną dokonującą z Usługodawcą czynności prawnej niezwiązanej bezpośrednio z jej działalnością gospodarczą lub zawodową (w tym osoba fizyczna prowadząca JDG, gdy z treści umowy wynika, że nie posiada ona dla niej charakteru zawodowego);\nc) Przedsiębiorca – Użytkownik korzystający z Aplikacji w ramach prowadzonej działalności gospodarczej lub zawodowej (w tym kancelarie prawne, biura rachunkowe, spółki, JDG);\nd) Konto – indywidualny panel Użytkownika utworzony po dokonaniu rejestracji;\ne) Usługa Analizy – zautomatyzowane przetworzenie przesłanego przez Użytkownika skanu lub pliku PDF dokumentu za pomocą algorytmów sztucznej inteligencji (AI) w celu wyodrębnienia dat, sygnatur, streszczenia treści oraz wygenerowania projektu dokumentu tekstowego (w tym pliku .docx).',
    ]),
    _TermsSection(
      '§ 2. Charakter Aplikacji i Wyłączenie Odpowiedzialności Prawnej (LegalTech Disclaimer)',
      [
        '1. Aplikacja Klero jest wyłącznie narzędziem informatycznym (oprogramowaniem wspomagającym redagowanie i porządkowanie dokumentów), opartym na algorytmach sztucznej inteligencji.',
        '2. Usługodawca nie jest kancelarią prawną, radcą prawnym, adwokatem ani doradcą podatkowym. Korzystanie z Aplikacji nie stanowi świadczenia pomocy prawnej w rozumieniu ustawy z dnia 26 maja 1982 r. – Prawo o adwokaturze ani ustawy z dnia 6 lipca 1982 r. o radcach prawnych.',
        '3. Wszelkie podsumowania, wskazania potencjalnych braków formalnych, sugestie strategiczne oraz wygenerowane projekty pism mają wyłącznie charakter pomocniczy, edukacyjny i informacyjny. Algorytmy AI mogą generować treści niepełne, nieaktualne lub wymagające dostosowania do konkretnego stanu faktycznego.',
        '4. Użytkownik zobowiązany jest do samodzielnej weryfikacji merytorycznej i prawnej każdego wygenerowanego dokumentu przed jego podpisaniem i wysłaniem do jakiegokolwiek organu, sądu lub podmiotu trzeciego. W sprawach skomplikowanych lub wiążących się z istotnym ryzykiem finansowym lub procesowym Usługodawca zaleca konsultację z profesjonalnym pełnomocnikiem (adwokatem lub radcą prawnym).',
        '5. Użytkownik ponosi wyłączną odpowiedzialność za dochowanie terminów procesowych, administracyjnych i umownych oraz za skutki prawne złożonych przez siebie pism. Usługodawca nie ponosi odpowiedzialności za jakiekolwiek szkody (w tym utracone korzyści, kary umowne, koszty sądowe, odrzucenie środka zaskarżenia z powodu uchybienia terminowi lub braków formalnych) wynikające z wykorzystania treści wygenerowanych przez Aplikację.',
      ],
    ),
    _TermsSection('§ 3. Wymagania techniczne i rejestracja Konta', [
      '1. Do korzystania z Aplikacji niezbędne jest urządzenie mobilne z systemem iOS lub Android (lub przeglądarka internetowa), aktywne połączenie z Internetem oraz aktywny adres e-mail.',
      '2. Podczas rejestracji Użytkownik wybiera profil konta: Osoba prywatna albo Firma / JDG. Podanie nieprawdziwego statusu w celu obejścia limitów przewidzianych w Regulaminie stanowi naruszenie Regulaminu.',
      '3. Użytkownik zobowiązuje się nie przesyłać do Aplikacji treści bezprawnych, naruszających prawa osób trzecich ani nie podejmować prób obchodzenia zabezpieczeń technicznych Aplikacji.',
    ]),
    _TermsSection('§ 4. Pakiety cenowe, promocja na start i anulowanie', [
      '1. Każdy zarejestrowany Użytkownik może wykonać do 5 bezpłatnych analiz w miesiącu kalendarzowym. Pełny projekt jest generowany po potwierdzeniu aktywnej subskrypcji lub dostępnego pobrania DOCX. Pobranie projektu w formacie DOCX bez aktywnej subskrypcji kosztuje 2,00 zł brutto za dokument. Podczas edycji pobranie jest rezerwowane na 60 minut; limit jest zużywany po udanym eksporcie, a wygasła rezerwacja jest automatycznie zwalniana przy kolejnym żądaniu.',
      '2. Abonament Standard kosztuje 25,00 zł brutto miesięcznie. Obejmuje osobne limity: do 10 analiz i 10 pobrań DOCX miesięcznie dla osoby prywatnej albo do 20 analiz i 20 pobrań DOCX miesięcznie dla przedsiębiorcy z CEIDG.',
      '3. Od 12 grudnia 2026 r. do 11 czerwca 2027 r. dostępne są promocyjne przedpłaty Standard: 64,99 zł za pierwszy okres 3 miesięcy, 104,99 zł za pierwszy okres 6 miesięcy oraz 149,99 zł za pierwszy okres 12 miesięcy. Przy płatności przez Stripe po upływie pierwszego okresu subskrypcja odnawia się automatycznie na taki sam okres w cenie standardowej: odpowiednio 75,00 zł, 150,00 zł lub 300,00 zł brutto. Plan miesięczny kosztuje 25,00 zł brutto za każdy okres miesięczny. Ceny odnowienia zakupów przez App Store lub Google Play są przedstawiane przez dany sklep przed zakupem.',
      '4. Subskrypcje odnawiają się automatycznie na taki sam okres, o ile Użytkownik nie wyłączy odnawiania. Anulowania można dokonać w ustawieniach App Store lub Google Play, a dla płatności Stripe za pomocą ikony „Zarządzaj subskrypcją” na ekranie głównym Aplikacji (portal Stripe), najpóźniej 24 godziny przed końcem bieżącego okresu. Dostęp pozostaje aktywny do końca opłaconego okresu; następnie Konto powraca do planu bezpłatnego.',
      '5. Zachowane pozostają wcześniej nabyte uprawnienia Lifetime oraz niewykorzystane, wcześniej zakupione kredyty analiz, zgodnie z warunkami ich zakupu.',
      '6. Warunki i cenę Enterprise, w tym dostępność okresu próbnego, przedstawia operator płatności przed zawarciem umowy. Płatności mobilne obsługują Apple App Store lub Google Play, a płatności bezpośrednie operator Stripe.',
    ]),
    _TermsSection('§ 5. Prawo odstąpienia od umowy (Treści cyfrowe)', [
      '1. Konsumentowi przysługuje co do zasady prawo odstąpienia od umowy zawartej na odległość w terminie 14 dni bez podawania przyczyny.',
      '2. Wyjątek dotyczący treści i usług cyfrowych: Zgodnie z art. 38 ust. 1 pkt 1 oraz pkt 13 ustawy z dnia 30 maja 2014 r. o prawach konsumenta, prawo odstąpienia od umowy nie przysługuje Konsumentowi w odniesieniu do umów:\na) o świadczenie usług, za które Konsument jest zobowiązany do zapłaty ceny, jeżeli Usługodawca wykonał w pełni usługę za wyraźną i uprzednią zgodą Konsumenta, który został poinformowany przed rozpoczęciem świadczenia, że po spełnieniu świadczenia przez Usługodawcę utraci prawo odstąpienia od umowy, i przyjął to do wiadomości;\nb) o dostarczanie treści cyfrowych niedostarczanych na nośniku materialnym, za które Konsument jest zobowiązany do zapłaty ceny, jeżeli Usługodawca rozpoczął świadczenie za wyraźną i uprzednią zgodą Konsumenta, który został poinformowany przed rozpoczęciem świadczenia, że po spełnieniu świadczenia przez Usługodawcę utraci prawo odstąpienia od umowy, i przyjął to do wiadomości, a Usługodawca przekazał Konsumentowi potwierdzenie.',
      '3. Rozpoczęcie świadczenia przed upływem terminu odstąpienia oraz ewentualna utrata prawa odstąpienia wymagają spełnienia warunków przewidzianych w obowiązujących przepisach, w tym wymaganych zgód i informacji.',
      '4. Zwroty płatności dokonanych za pośrednictwem Apple App Store lub Google Play podlegają dodatkowo regulaminom odpowiednich sklepów.',
    ]),
    _TermsSection('§ 6. Reklamacje i Usunięcie Konta', [
      '1. Reklamacje dotyczące działania technicznego Aplikacji lub rozliczeń można składać drogą elektroniczną na adres: cosmeticssmartbeauty@gmail.com. Usługodawca rozpatruje reklamację w terminie 14 dni od jej otrzymania.',
      '2. Użytkownik może zlecić usunięcie Konta, wysyłając żądanie na adres cosmeticssmartbeauty@gmail.com. Skutki usunięcia Konta dla dostępu, kredytów i rozliczeń podlegają obowiązującym przepisom.',
    ]),
    _TermsSection('§ 7. Postanowienia końcowe', [
      '1. W sprawach nieuregulowanych Regulaminem zastosowanie mają przepisy prawa polskiego, w szczególności Kodeksu cywilnego, ustawy o świadczeniu usług drogą elektroniczną oraz ustawy o prawach konsumenta.',
      '2. Wszelkie spory z Przedsiębiorcami rozstrzygane będą przez sąd właściwy miejscowo dla siedziby Usługodawcy.',
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Regulamin')),
      body: SelectionArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              padding: const EdgeInsets.all(KleroSpacing.lg),
              children: [
                Text(
                  'REGULAMIN ŚWIADCZENIA USŁUG DROGĄ ELEKTRONICZNĄ '
                  'W APLIKACJI KLERO',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Obowiązuje od dnia: 12.12.2026 r.',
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
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TermsSection {
  const _TermsSection(this.heading, this.paragraphs);

  final String heading;
  final List<String> paragraphs;
}
