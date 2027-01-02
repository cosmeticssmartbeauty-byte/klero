import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klero_app/models/klero_models.dart';
import 'package:klero_app/screens/auth_screen.dart';
import 'package:klero_app/screens/home_scan_screen.dart';

void main() {
  test('Promo status decodes both Lifetime fair-use caps', () {
    final promoStatus = PromoStatus.fromJson({
      'promo_active': true,
      'standard_promo_active': true,
      'standard_promo_ends_at': '2027-06-11T22:00:00Z',
      'lifetime_cap_individual': 10,
      'lifetime_cap_business': 20,
      'lifetime_monthly_cap': 20,
      'enterprise_monthly_price_pln': 499.00,
      'enterprise_trial_days': 7,
      'enterprise_trial_available': true,
    });

    expect(promoStatus.lifetimeCapIndividual, 10);
    expect(promoStatus.standardPromoActive, isTrue);
    expect(promoStatus.standardPromoEndsAt, DateTime.utc(2027, 6, 11, 22));
    expect(promoStatus.lifetimeCapBusiness, 20);
    expect(promoStatus.enterpriseMonthlyPricePln, 499);
    expect(promoStatus.enterpriseTrialDays, 7);
    expect(promoStatus.enterpriseTrialAvailable, isTrue);
  });

  test('Missing Standard promotion status is reported', () {
    expect(
      () => PromoStatus.fromJson({'promo_active': true}),
      throwsFormatException,
    );
  });

  testWidgets('Auth screen offers sign in and registration', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));

    expect(find.text('Zaloguj się'), findsOneWidget);
    expect(find.text('Adres e-mail'), findsOneWidget);
    expect(find.text('Hasło (min. 6 znaków)'), findsOneWidget);
    expect(find.text('Nie masz konta? Zarejestruj się'), findsOneWidget);

    await tester.tap(find.text('Nie masz konta? Zarejestruj się'));
    await tester.pumpAndSettle();

    expect(find.text('Utwórz konto'), findsOneWidget);
    expect(find.text('Masz już konto? Zaloguj się'), findsOneWidget);
    expect(find.text('Osoba prywatna'), findsOneWidget);
    expect(find.text('Firma / JDG'), findsOneWidget);

    final accountTypeSelector = find.byType(SegmentedButton<String>);
    expect(
      tester.widget<SegmentedButton<String>>(accountTypeSelector).selected,
      {'individual'},
    );

    await tester.tap(find.text('Firma / JDG'));
    await tester.pumpAndSettle();

    expect(
      tester.widget<SegmentedButton<String>>(accountTypeSelector).selected,
      {'business'},
    );
  });

  testWidgets('Registration requires accepting the legal documents', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.tap(find.text('Nie masz konta? Zarejestruj się'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'user@example.com',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'password1');
    await tester.ensureVisible(find.text('Utwórz konto'));
    await tester.tap(find.text('Utwórz konto'));
    await tester.pump();

    expect(
      find.text(
        'Zaakceptuj Regulamin i zapoznaj się z Polityką Prywatności, '
        'aby utworzyć konto.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Registration legal links open the in-app documents', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));
    await tester.tap(find.text('Nie masz konta? Zarejestruj się'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));

    final termsLink = find.descendant(
      of: find.byType(CheckboxListTile),
      matching: find.text('Regulamin'),
    );
    await tester.tap(termsLink);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'REGULAMIN ŚWIADCZENIA USŁUG DROGĄ ELEKTRONICZNĄ '
        'W APLIKACJI KLERO',
      ),
      findsOneWidget,
    );

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));

    final privacyLink = find.descendant(
      of: find.byType(CheckboxListTile),
      matching: find.text('Polityką Prywatności (RODO)'),
    );
    await tester.tap(privacyLink);
    await tester.pumpAndSettle();
    expect(
      find.text(
        'POLITYKA PRYWATNOŚCI I OCHRONA DANYCH OSOBOWYCH (RODO) '
        'APLIKACJI KLERO',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Terms screen is accessible from the auth screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));

    await tester.tap(find.text('Regulamin'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'REGULAMIN ŚWIADCZENIA USŁUG DROGĄ ELEKTRONICZNĄ W APLIKACJI KLERO',
      ),
      findsOneWidget,
    );
    expect(find.text('§ 1. Postanowienia ogólne i definicje'), findsOneWidget);
  });

  testWidgets('Terms screen can be opened from the signed-in home screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScanScreen()));

    await tester.tap(find.byTooltip('Regulamin'));
    await tester.pumpAndSettle();

    expect(find.text('Regulamin'), findsOneWidget);
    expect(
      find.text(
        'REGULAMIN ŚWIADCZENIA USŁUG DROGĄ ELEKTRONICZNĄ W APLIKACJI KLERO',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Privacy policy is accessible from the auth screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: AuthScreen()));

    final privacyLink = find.widgetWithText(TextButton, 'Polityka prywatności');
    await tester.ensureVisible(privacyLink);
    await tester.tap(privacyLink);
    await tester.pumpAndSettle();

    expect(find.text('Polityka prywatności'), findsOneWidget);
    expect(find.text('1. Administrator Danych Osobowych'), findsOneWidget);
  });

  testWidgets('Privacy policy can be opened from the signed-in home screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: HomeScanScreen()));

    await tester.tap(find.byTooltip('Polityka prywatności'));
    await tester.pumpAndSettle();

    expect(find.text('Polityka prywatności'), findsOneWidget);
    expect(
      find.text(
        'POLITYKA PRYWATNOŚCI I OCHRONA DANYCH OSOBOWYCH (RODO) '
        'APLIKACJI KLERO',
      ),
      findsOneWidget,
    );
  });
}
