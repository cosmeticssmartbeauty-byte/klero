class MetadanePisma {
  final String nadawca;
  final String sygnatura;
  final String dataPisma;
  final String rodzajPisma;
  final String pilnosc;

  MetadanePisma({
    required this.nadawca,
    required this.sygnatura,
    required this.dataPisma,
    required this.rodzajPisma,
    required this.pilnosc,
  });

  factory MetadanePisma.fromJson(Map<String, dynamic> json) {
    return MetadanePisma(
      nadawca: json['nadawca'] ?? '',
      sygnatura: json['sygnatura'] ?? 'Brak',
      dataPisma: json['data_pisma'] ?? '',
      rodzajPisma: json['rodzaj_pisma'] ?? '',
      pilnosc: json['pilnosc'] ?? 'ŚREDNIA',
    );
  }
}

class TerminyIRyzyka {
  final String terminOdpowiedzi;
  final String rygorPrawomocnosciLubKary;

  TerminyIRyzyka({
    required this.terminOdpowiedzi,
    required this.rygorPrawomocnosciLubKary,
  });

  factory TerminyIRyzyka.fromJson(Map<String, dynamic> json) {
    return TerminyIRyzyka(
      terminOdpowiedzi: json['termin_odpowiedzi'] ?? '',
      rygorPrawomocnosciLubKary: json['rygor_prawomocnosci_lub_kary'] ?? '',
    );
  }
}

class TlumaczenieNaLudzki {
  final String sednoSprawy;
  final String coMusiszZrobicTeraz;

  TlumaczenieNaLudzki({
    required this.sednoSprawy,
    required this.coMusiszZrobicTeraz,
  });

  factory TlumaczenieNaLudzki.fromJson(Map<String, dynamic> json) {
    return TlumaczenieNaLudzki(
      sednoSprawy: json['sedno_sprawy'] ?? '',
      coMusiszZrobicTeraz: json['co_musisz_zrobic_teraz'] ?? '',
    );
  }
}

class RekomendowanaStrategia {
  final String wybranyKierunek;
  final String uzasadnienieStrategii;

  RekomendowanaStrategia({
    required this.wybranyKierunek,
    required this.uzasadnienieStrategii,
  });

  factory RekomendowanaStrategia.fromJson(Map<String, dynamic> json) {
    return RekomendowanaStrategia(
      wybranyKierunek: json['wybrany_kierunek'] ?? '',
      uzasadnienieStrategii: json['uzasadnienie_strategii'] ?? '',
    );
  }
}

class ProjektPisma {
  final String tytulPisma;
  final String miejscowoscIData;
  final String nadawcaDane;
  final String adresatDane;
  final String znakSprawy;
  final String trescWlasciwa;
  final List<String> brakujaceInformacje;

  ProjektPisma({
    required this.tytulPisma,
    required this.miejscowoscIData,
    required this.nadawcaDane,
    required this.adresatDane,
    required this.znakSprawy,
    required this.trescWlasciwa,
    required this.brakujaceInformacje,
  });

  factory ProjektPisma.fromJson(Map<String, dynamic> json) {
    return ProjektPisma(
      tytulPisma: json['tytul_pisma'] ?? '',
      miejscowoscIData: json['miejscowosc_i_data'] ?? '',
      nadawcaDane: json['nadawca_dane'] ?? '',
      adresatDane: json['adresat_dane'] ?? '',
      znakSprawy: json['znak_sprawy'] ?? '',
      trescWlasciwa: json['tresc_wlasciwa'] ?? '',
      brakujaceInformacje: List<String>.from(
        json['brakujace_informacje_do_uzupelnienia'] ?? [],
      ),
    );
  }
}

class AnalizaKleroResponse {
  final MetadanePisma metadane;
  final TerminyIRyzyka terminyIRyzyka;
  final TlumaczenieNaLudzki tlumaczenieNaLudzki;
  final List<String> audytBledowIHakow;
  final RekomendowanaStrategia rekomendowanaStrategia;

  AnalizaKleroResponse({
    required this.metadane,
    required this.terminyIRyzyka,
    required this.tlumaczenieNaLudzki,
    required this.audytBledowIHakow,
    required this.rekomendowanaStrategia,
  });

  factory AnalizaKleroResponse.fromJson(Map<String, dynamic> json) {
    return AnalizaKleroResponse(
      metadane: MetadanePisma.fromJson(json['metadane']),
      terminyIRyzyka: TerminyIRyzyka.fromJson(json['terminy_i_ryzyka']),
      tlumaczenieNaLudzki: TlumaczenieNaLudzki.fromJson(
        json['tlumaczenie_na_ludzki'],
      ),
      audytBledowIHakow: List<String>.from(json['audyt_bledow_i_hakow'] ?? []),
      rekomendowanaStrategia: RekomendowanaStrategia.fromJson(
        json['rekomendowana_strategia'],
      ),
    );
  }
}

class GeneratedDraft {
  final ProjektPisma projektPisma;
  final String? reservationId;

  GeneratedDraft({required this.projektPisma, this.reservationId});

  factory GeneratedDraft.fromJson(Map<String, dynamic> json) {
    return GeneratedDraft(
      projektPisma: ProjektPisma.fromJson(json['projekt_pisma']),
      reservationId: json['reservation_id'] as String?,
    );
  }
}

class ExportDocxRequest {
  final String miejscowoscIData;
  final String nadawcaDane;
  final String adresatDane;
  final String znakSprawy;
  final String tytulPisma;
  final String trescWlasciwa;
  final String? reservationId;

  ExportDocxRequest({
    required this.miejscowoscIData,
    required this.nadawcaDane,
    required this.adresatDane,
    required this.znakSprawy,
    required this.tytulPisma,
    required this.trescWlasciwa,
    this.reservationId,
  });

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{
      'miejscowosc_i_data': miejscowoscIData,
      'nadawca_dane': nadawcaDane,
      'adresat_dane': adresatDane,
      'znak_sprawy': znakSprawy,
      'tytul_pisma': tytulPisma,
      'tresc_wlasciwa': trescWlasciwa,
    };
    if (reservationId != null) {
      json['reservation_id'] = reservationId;
    }
    return json;
  }
}

class PromoStatus {
  final bool promoActive;
  final bool standardPromoActive;
  final DateTime? standardPromoEndsAt;
  final String? promoName;
  final DateTime? promoEndsAt;
  final double? singleLetterPricePln;
  final double? lifetimePricePln;
  final double? enterpriseMonthlyPricePln;
  final int? lifetimeMonthlyCap;
  final int? lifetimeCapIndividual;
  final int? lifetimeCapBusiness;
  final String? accountType;
  final int? enterpriseTrialDays;
  final bool? enterpriseTrialAvailable;

  const PromoStatus({
    required this.promoActive,
    required this.standardPromoActive,
    this.standardPromoEndsAt,
    this.promoName,
    this.promoEndsAt,
    this.singleLetterPricePln,
    this.lifetimePricePln,
    this.enterpriseMonthlyPricePln,
    this.lifetimeMonthlyCap,
    this.lifetimeCapIndividual,
    this.lifetimeCapBusiness,
    this.accountType,
    this.enterpriseTrialDays,
    this.enterpriseTrialAvailable,
  });

  factory PromoStatus.fromJson(Map<String, dynamic> json) {
    final promoActive = json['promo_active'];
    if (promoActive is! bool) {
      throw const FormatException('Nieprawidłowy status promocji.');
    }

    final promoEndsAt = json['promo_ends_at'];
    final standardPromoActive = json['standard_promo_active'];
    final standardPromoEndsAt = json['standard_promo_ends_at'];
    if (standardPromoActive is! bool ||
        (standardPromoActive && standardPromoEndsAt is! String)) {
      throw const FormatException('Nieprawidłowy status promocji Standard.');
    }
    final singlePrice = json['single_letter_price_pln'];
    final lifetimePrice = json['lifetime_price_pln'];
    final enterpriseMonthlyPrice = json['enterprise_monthly_price_pln'];
    final lifetimeMonthlyCap = json['lifetime_monthly_cap'];
    final lifetimeCapIndividual = json['lifetime_cap_individual'];
    final lifetimeCapBusiness = json['lifetime_cap_business'];
    final accountType = json['account_type'];
    final enterpriseTrialDays = json['enterprise_trial_days'];
    final enterpriseTrialAvailable = json['enterprise_trial_available'];

    return PromoStatus(
      promoActive: promoActive,
      standardPromoActive: standardPromoActive,
      standardPromoEndsAt: standardPromoEndsAt is String
          ? DateTime.parse(standardPromoEndsAt)
          : null,
      promoName: json['promo_name'] as String?,
      promoEndsAt: promoEndsAt is String ? DateTime.parse(promoEndsAt) : null,
      singleLetterPricePln: singlePrice is num ? singlePrice.toDouble() : null,
      lifetimePricePln: lifetimePrice is num ? lifetimePrice.toDouble() : null,
      enterpriseMonthlyPricePln: enterpriseMonthlyPrice is num
          ? enterpriseMonthlyPrice.toDouble()
          : null,
      lifetimeMonthlyCap: lifetimeMonthlyCap is int ? lifetimeMonthlyCap : null,
      lifetimeCapIndividual: lifetimeCapIndividual is int
          ? lifetimeCapIndividual
          : null,
      lifetimeCapBusiness: lifetimeCapBusiness is int
          ? lifetimeCapBusiness
          : null,
      accountType: accountType is String ? accountType : null,
      enterpriseTrialDays: enterpriseTrialDays is int
          ? enterpriseTrialDays
          : null,
      enterpriseTrialAvailable: enterpriseTrialAvailable is bool
          ? enterpriseTrialAvailable
          : null,
    );
  }
}
