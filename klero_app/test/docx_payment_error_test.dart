import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:klero_app/services/klero_api_service.dart';

void main() {
  http.Response paymentResponse(String detail) =>
      http.Response.bytes(utf8.encode(jsonEncode({'detail': detail})), 402);

  test('payment error requests a DOCX purchase', () {
    expect(
      docxFailureForResponse(paymentResponse('DOCX_PAYMENT_REQUIRED')),
      isA<DocxPaymentRequiredException>(),
    );
  });

  test('exhausted subscription quota does not request another purchase', () {
    for (final detail in [
      'DOCX_QUOTA_EXCEEDED',
      'Wykorzystano miesięczny limit.',
    ]) {
      expect(
        docxFailureForResponse(paymentResponse(detail)),
        isA<QuotaExceededException>(),
      );
    }
  });

  test('unknown or malformed errors do not claim a purchase is required', () {
    for (final response in [
      paymentResponse('Unknown error'),
      http.Response('invalid json', 402),
    ]) {
      expect(
        docxFailureForResponse(response),
        isNot(isA<DocxPaymentRequiredException>()),
      );
    }
  });
}
