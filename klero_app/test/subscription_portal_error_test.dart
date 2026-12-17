import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:klero_app/services/klero_api_service.dart';

void main() {
  test('only the specific missing subscription response claims no subscription', () {
    final missing = http.Response.bytes(
      utf8.encode(jsonEncode({'detail': 'Brak subskrypcji opłaconej przez Stripe.'})),
      404,
    );
    expect(portalFailureForResponse(missing).message, contains('Nie znaleziono'));

    for (final response in [
      http.Response('not found', 404),
      http.Response('{}', 404),
      http.Response('{}', 502),
      http.Response('{}', 503),
    ]) {
      expect(portalFailureForResponse(response).message, isNot(contains('Nie znaleziono')));
      expect(portalFailureForResponse(response).message, contains('Spróbuj ponownie'));
    }
  });

  test('expired session prompts the user to sign in', () {
    expect(
      portalFailureForResponse(http.Response('{}', 401)).message,
      contains('Zaloguj się ponownie'),
    );
  });
}
