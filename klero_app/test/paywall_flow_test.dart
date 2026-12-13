import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:klero_app/models/klero_models.dart';
import 'package:klero_app/screens/letter_editor_screen.dart';
import 'package:klero_app/screens/paywall_screen.dart';
import 'package:klero_app/services/klero_api_service.dart';

class _FakeApi extends KleroApiService {
  final Exception? exportError;

  _FakeApi({this.exportError});

  @override
  Future<PromoStatus> getPromoStatus() async => PromoStatus(
    promoActive: false,
    standardPromoActive: true,
    standardPromoEndsAt: DateTime.utc(2099),
    accountType: 'individual',
    enterpriseTrialAvailable: false,
  );

  @override
  Future<File> exportAndSaveDocx({
    required String miejscowoscIData,
    required String nadawcaDane,
    required String adresatDane,
    required String znakSprawy,
    required String tytulPisma,
    required String trescWlasciwa,
  }) async {
    throw exportError ?? StateError('Unexpected export');
  }
}

Map<String, dynamic> _package(String id, String price) => {
  'identifier': id,
  'packageType': 'CUSTOM',
  'product': {
    'identifier': id,
    'description': '',
    'title': id,
    'price': 2.0,
    'priceString': price,
    'currencyCode': 'PLN',
  },
  'presentedOfferingContext': {'offeringIdentifier': 'default'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('purchases_flutter');

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'getOfferings') {
            throw PlatformException(code: 'unexpected_method');
          }
          return {
            'all': <String, dynamic>{},
            'current': {
              'identifier': 'default',
              'serverDescription': '',
              'metadata': <String, dynamic>{},
              'availablePackages': [
                _package('klero_single_5pln', '5,00 zł'),
                _package('klero_std_1m:monthly', '25,00 zł'),
                _package('klero_docx_single_2pln', '2,00 zł'),
              ],
            },
          };
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'DOCX offer selects the exact product and keeps purchase disabled',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: PaywallScreen(forDocx: true, apiService: _FakeApi())),
      );
      await tester.pumpAndSettle();

      expect(find.text('DOSTĘP DOŻYWOTNI'), findsNothing);
      final buy = find.widgetWithText(
        FilledButton,
        'Kup pojedyncze pobranie DOCX za 2,00 zł',
      );
      expect(buy, findsOneWidget);
      expect(tester.widget<FilledButton>(buy).onPressed, isNull);
    },
  );

  for (final scenario in [
    (DocxPaymentRequiredException(), true),
    (QuotaExceededException('Limit DOCX wyczerpany'), false),
  ]) {
    testWidgets('DOCX error opens paywall: ${scenario.$2}', (tester) async {
      final api = _FakeApi(exportError: scenario.$1);
      await tester.pumpWidget(
        MaterialApp(
          home: LetterEditorScreen(
            apiService: api,
            projekt: ProjektPisma(
              tytulPisma: 'Pismo',
              miejscowoscIData: '',
              nadawcaDane: '',
              adresatDane: '',
              znakSprawy: '',
              trescWlasciwa: '',
              brakujaceInformacje: [],
            ),
          ),
        ),
      );
      final download = find.text('Generuj i otwórz plik Word (.DOCX)');
      await tester.ensureVisible(download);
      await tester.tap(download);
      await tester.pumpAndSettle();

      if (scenario.$2) {
        expect(find.byType(PaywallScreen), findsOneWidget);
        expect(
          find.text('Kup pojedyncze pobranie DOCX za 2,00 zł'),
          findsOneWidget,
        );
      } else {
        expect(find.byType(PaywallScreen), findsNothing);
        expect(find.text('Limit DOCX wyczerpany'), findsOneWidget);
      }
    });
  }
}
