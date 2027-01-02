import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/klero_models.dart';

class QuotaExceededException implements Exception {
  final String message;

  QuotaExceededException(this.message);

  @override
  String toString() => message;
}

class DocxPaymentRequiredException implements Exception {
  @override
  String toString() =>
      'Wymagana płatność 2,00 zł lub aktywny abonament za pobranie pliku DOCX.';
}

class DocxReservationExpiredException implements Exception {
  @override
  String toString() =>
      'Rezerwacja pobrania DOCX wygasła. Wróć do analizy i wygeneruj projekt ponownie.';
}

class SubscriptionPortalException implements Exception {
  final String message;

  const SubscriptionPortalException(this.message);

  @override
  String toString() => message;
}

SubscriptionPortalException portalFailureForResponse(http.Response response) {
  if (response.statusCode == 401 || response.statusCode == 403) {
    return const SubscriptionPortalException(
      'Sesja wygasła lub dostęp jest niedozwolony. Zaloguj się ponownie.',
    );
  }
  if (response.statusCode == 404) {
    try {
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is Map && body['detail'] == 'Brak subskrypcji opłaconej przez Stripe.') {
        return const SubscriptionPortalException(
          'Nie znaleziono subskrypcji opłaconej przez Stripe dla tego konta.',
        );
      }
    } on FormatException {
      // An unexpected response is treated as a service failure below.
    }
  }
  return const SubscriptionPortalException(
    'Nie udało się otworzyć panelu subskrypcji. Spróbuj ponownie później.',
  );
}

Exception docxFailureForResponse(http.Response response) {
  final Object? body;
  try {
    body = jsonDecode(utf8.decode(response.bodyBytes));
  } on FormatException {
    return Exception('Nieprawidłowa odpowiedź serwera przy eksporcie DOCX.');
  }
  if (body is! Map<String, dynamic> || body['detail'] is! String) {
    return Exception('Nieprawidłowa odpowiedź serwera przy eksporcie DOCX.');
  }
  final detail = body['detail'] as String;
  if (detail == 'DOCX_PAYMENT_REQUIRED') {
    return DocxPaymentRequiredException();
  }
  if (detail == 'DOCX_QUOTA_EXCEEDED' ||
      detail == 'Wykorzystano miesięczny limit.') {
    return QuotaExceededException('Wykorzystano miesięczny limit pobrań DOCX.');
  }
  if (detail == 'DOCX_RESERVATION_EXPIRED') {
    return DocxReservationExpiredException();
  }
  if (detail == 'DOCX_RESERVATION_ALREADY_USED') {
    return Exception('Ta rezerwacja DOCX została już wykorzystana.');
  }
  return Exception('Nie udało się wygenerować pliku DOCX: $detail');
}

class KleroApiService {
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'https://klero-backendsmart-beauty.onrender.com',
  );

  Map<String, String> _authHeaders() {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    if (token == null || token.isEmpty) {
      throw Exception('Sesja wygasła. Zaloguj się ponownie.');
    }
    return {'Authorization': 'Bearer $token'};
  }

  Future<void> deleteAccount() async {
    final response = await http.delete(
      Uri.parse('$baseUrl/api/v1/me/account'),
      headers: _authHeaders(),
    );
    if (response.statusCode != 204) {
      final errorBody = utf8.decode(response.bodyBytes);
      throw Exception(
        'Nie udało się usunąć konta (${response.statusCode}): $errorBody',
      );
    }
  }

  MediaType _resolveMimeType(String filePath) {
    final ext = filePath.split('.').last.toLowerCase();
    switch (ext) {
      case 'pdf':
        return MediaType('application', 'pdf');
      case 'png':
        return MediaType('image', 'png');
      case 'webp':
        return MediaType('image', 'webp');
      default:
        return MediaType('image', 'jpeg');
    }
  }

  Future<AnalizaKleroResponse> analyzeDocument({
    required Uint8List bytes,
    required String fileName,
    required String tone,
    String dodatkowyKontekst = '',
  }) async {
    final uri = Uri.parse('$baseUrl/api/v1/analyze');
    final request = http.MultipartRequest('POST', uri)
      ..fields['tone'] = tone
      ..fields['dodatkowy_kontekst'] = dodatkowyKontekst
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: fileName,
          contentType: _resolveMimeType(fileName),
        ),
      );
    request.headers.addAll(_authHeaders());

    final streamedResponse = await request.send();
    final response = await http.Response.fromStream(streamedResponse);

    if (response.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      return AnalizaKleroResponse.fromJson(decoded);
    }
    if (response.statusCode == 402) {
      throw QuotaExceededException('Wykorzystano miesięczny limit analiz.');
    }

    final errorBody = utf8.decode(response.bodyBytes);
    throw Exception('Błąd analizy (${response.statusCode}): $errorBody');
  }

  Future<GeneratedDraft> generateDraft({
    required Uint8List bytes,
    required String fileName,
    required String tone,
    String dodatkowyKontekst = '',
  }) async {
    final request = http.MultipartRequest(
      'POST',
      Uri.parse('$baseUrl/api/v1/generate-draft'),
    )
      ..fields['tone'] = tone
      ..fields['dodatkowy_kontekst'] = dodatkowyKontekst
      ..files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: fileName,
          contentType: _resolveMimeType(fileName),
        ),
      );
    request.headers.addAll(_authHeaders());

    final streamedResponse = await request.send();
    final response = await http.Response.fromStream(streamedResponse);

    if (response.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic> ||
          decoded['projekt_pisma'] is! Map<String, dynamic> ||
          (decoded['reservation_id'] != null &&
              decoded['reservation_id'] is! String)) {
        throw const FormatException('Nieprawidłowa odpowiedź projektu pisma.');
      }
      return GeneratedDraft.fromJson(decoded);
    }
    if (response.statusCode == 402) {
      throw docxFailureForResponse(response);
    }

    final errorBody = utf8.decode(response.bodyBytes);
    throw Exception(
      'Błąd generowania projektu (${response.statusCode}): $errorBody',
    );
  }

  Future<PromoStatus> getPromoStatus() async {
    final response = await http.get(
      Uri.parse('$baseUrl/api/v1/promo-status'),
      headers: _authHeaders(),
    );

    if (response.statusCode != 200) {
      final errorBody = utf8.decode(response.bodyBytes);
      throw Exception(
        'Nie udało się pobrać promocji (${response.statusCode}): $errorBody',
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Nieprawidłowa odpowiedź statusu promocji.');
    }
    return PromoStatus.fromJson(decoded);
  }

  Future<String> createWebCheckout(String product) async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/v1/billing/create-web-checkout'),
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: jsonEncode({'product': product}),
    );
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (response.statusCode != 200 ||
        decoded is! Map<String, dynamic> ||
        decoded['checkout_url'] is! String) {
      final detail = decoded is Map ? decoded['detail'] : null;
      throw Exception(detail ?? 'Nie udało się utworzyć płatności.');
    }
    return decoded['checkout_url'] as String;
  }

  Future<String> createPortalSession() async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/v1/billing/create-portal-session'),
      headers: _authHeaders(),
    );
    if (response.statusCode != 200) {
      throw portalFailureForResponse(response);
    }
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic> || decoded['portal_url'] is! String) {
      throw const SubscriptionPortalException(
        'Nie udało się otworzyć panelu subskrypcji. Spróbuj ponownie później.',
      );
    }
    return decoded['portal_url'] as String;
  }

  Future<DateTime> startEnterpriseTrial() async {
    final response = await http.post(
      Uri.parse('$baseUrl/api/v1/me/enterprise-trial'),
      headers: _authHeaders(),
    );

    if (response.statusCode != 200) {
      final errorBody = utf8.decode(response.bodyBytes);
      throw Exception(
        'Nie udało się uruchomić triala Enterprise '
        '(${response.statusCode}): $errorBody',
      );
    }

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['status'] != 'started' ||
        decoded['expires_at'] is! String) {
      throw const FormatException(
        'Nieprawidłowa odpowiedź uruchomienia triala Enterprise.',
      );
    }

    return DateTime.parse(decoded['expires_at'] as String);
  }

  Future<Uint8List> exportDocxBytes({
    required String miejscowoscIData,
    required String nadawcaDane,
    required String adresatDane,
    required String znakSprawy,
    required String tytulPisma,
    required String trescWlasciwa,
    String? reservationId,
  }) async {
    final exportRequest = ExportDocxRequest(
      miejscowoscIData: miejscowoscIData,
      nadawcaDane: nadawcaDane,
      adresatDane: adresatDane,
      znakSprawy: znakSprawy,
      tytulPisma: tytulPisma,
      trescWlasciwa: trescWlasciwa,
      reservationId: reservationId,
    );
    final response = await http.post(
      Uri.parse('$baseUrl/api/v1/export-docx'),
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: jsonEncode(exportRequest.toJson()),
    );
    if (response.statusCode == 200) return response.bodyBytes;
    if (response.statusCode == 402) throw docxFailureForResponse(response);
    if (response.statusCode == 409) throw docxFailureForResponse(response);
    throw Exception(
      'Nie udało się wygenerować pliku DOCX (${response.statusCode})',
    );
  }

  Future<File> exportAndSaveDocx({
    required String miejscowoscIData,
    required String nadawcaDane,
    required String adresatDane,
    required String znakSprawy,
    required String tytulPisma,
    required String trescWlasciwa,
    String? reservationId,
  }) async {
    final uri = Uri.parse('$baseUrl/api/v1/export-docx');
    final exportRequest = ExportDocxRequest(
      miejscowoscIData: miejscowoscIData,
      nadawcaDane: nadawcaDane,
      adresatDane: adresatDane,
      znakSprawy: znakSprawy,
      tytulPisma: tytulPisma,
      trescWlasciwa: trescWlasciwa,
      reservationId: reservationId,
    );
    final response = await http.post(
      uri,
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: jsonEncode(exportRequest.toJson()),
    );

    if (response.statusCode == 200) {
      final dir = await getApplicationDocumentsDirectory();
      final safeName = tytulPisma
          .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_')
          .padRight(10, '_')
          .substring(0, 10);
      final filePath =
          '${dir.path}/Klero_${safeName}_${DateTime.now().millisecondsSinceEpoch}.docx';
      final file = File(filePath);
      await file.writeAsBytes(response.bodyBytes);
      return file;
    }

    if (response.statusCode == 402) {
      throw docxFailureForResponse(response);
    }
    if (response.statusCode == 409) {
      throw docxFailureForResponse(response);
    }

    throw Exception(
      'Nie udało się wygenerować pliku DOCX (${response.statusCode})',
    );
  }

  Future<File> exportDocx({
    required String documentText,
    required String fileName,
  }) async {
    final uri = Uri.parse('$baseUrl/api/v1/export-docx');
    final exportRequest = ExportDocxRequest(
      miejscowoscIData: '',
      nadawcaDane: '',
      adresatDane: '',
      znakSprawy: '',
      tytulPisma: fileName.replaceAll(RegExp(r'\.docx$', caseSensitive: false), ''),
      trescWlasciwa: documentText,
    );
    final response = await http.post(
      uri,
      headers: {..._authHeaders(), 'Content-Type': 'application/json'},
      body: jsonEncode(exportRequest.toJson()),
    );

    if (response.statusCode == 402) {
      throw docxFailureForResponse(response);
    }

    if (response.statusCode != 200) {
      throw Exception(
        'Błąd generowania pliku DOCX (${response.statusCode})',
      );
    }

    final dir = await getApplicationDocumentsDirectory();
    final safeName = fileName
        .replaceAll(RegExp(r'\.docx$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final normalizedName = safeName.isEmpty ? 'Pismo_Klero' : safeName;
    final file = File('${dir.path}/$normalizedName.docx');
    await file.writeAsBytes(response.bodyBytes);
    return file;
  }
}
