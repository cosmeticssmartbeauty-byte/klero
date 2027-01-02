import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/klero_models.dart';
import '../services/klero_api_service.dart';
import '../theme/klero_design_system.dart';

class PaywallScreen extends StatefulWidget {
  final bool forDocx;
  final KleroApiService? apiService;

  const PaywallScreen({super.key, this.forDocx = false, this.apiService});

  @override
  State<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends State<PaywallScreen> {
  static const _paymentsVerified = bool.fromEnvironment(
    'KLERO_PAYMENTS_VERIFIED',
    defaultValue: false,
  );
  late final KleroApiService _apiService;

  // Ceny płatności webowych (Stripe); muszą odpowiadać cennikowi backendu.
  static const _webPrices = {
    'klero_std_1m': '25,00 zł / mies.',
    'klero_std_3m': '64,99 zł za 3 mies.',
    'klero_std_6m': '104,99 zł za 6 mies.',
    'klero_std_12m': '149,99 zł za 12 mies.',
    'klero_docx_single_2pln': '2,00 zł',
  };
  static const _webRenewalDetails = {
    'klero_std_3m':
        'Cena promocyjna za pierwszy okres. Następnie 75,00 zł co 3 miesiące.',
    'klero_std_6m':
        'Cena promocyjna za pierwszy okres. Następnie 150,00 zł co 6 miesięcy.',
    'klero_std_12m':
        'Cena promocyjna za pierwszy okres. Następnie 300,00 zł co 12 miesięcy.',
  };
  static const _webProducts = {
    'klero_std_1m': 'std_1m',
    'klero_std_3m': 'std_3m',
    'klero_std_6m': 'std_6m',
    'klero_std_12m': 'std_12m',
    'klero_docx_single_2pln': 'docx_single',
  };
  bool get _purchasesEnabled => kIsWeb || _paymentsVerified;
  bool get _canPurchaseSelected =>
      kIsWeb ? _webProducts.containsKey(_selectedPlan) : _selectedPackage != null;

  Offerings? _offerings;
  PromoStatus? _promoStatus;
  bool _isLoading = true;
  String? _offeringsError;
  String? _promoError;
  String? _trialEligibilityError;
  SubscriptionOption? _enterpriseTrialOption;
  bool _enterpriseTrialEligible = false;
  String _selectedPlan = 'klero_std_1m';

  List<Package> get _packages =>
      _offerings?.current?.availablePackages ?? const [];

  Package? _packageFor(String productType) {
    for (final package in _packages) {
      final identifier = package.storeProduct.identifier.toLowerCase();
      if (productType == 'enterprise'
          ? identifier.contains('enterprise')
          : identifier.split(':').first == productType) {
        return package;
      }
    }
    return null;
  }

  Package? get _selectedPackage => _packageFor(_selectedPlan);
  bool get _canUseEnterpriseTrial =>
      _enterpriseTrialEligible &&
      _promoStatus?.enterpriseTrialAvailable == true;

  bool _isSevenDayPeriod(String? period) => period == 'P7D' || period == 'P1W';

  @override
  void initState() {
    super.initState();
    _apiService = widget.apiService ?? KleroApiService();
    if (widget.forDocx) _selectedPlan = 'klero_docx_single_2pln';
    _loadOfferings();
  }

  Future<void> _loadOfferings() async {
    setState(() {
      _isLoading = true;
      _offerings = null;
      _promoStatus = null;
      _offeringsError = null;
      _promoError = null;
      _trialEligibilityError = null;
      _enterpriseTrialOption = null;
      _enterpriseTrialEligible = false;
    });

    try {
      if (!kIsWeb) {
        final offerings = await Purchases.getOfferings();
        if (mounted) {
          setState(() => _offerings = offerings);
          await _loadEnterpriseTrialEligibility();
        }
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _offeringsError =
              error.message ?? 'Nie udało się pobrać ofert płatności.';
        });
      }
    } on Exception catch (error) {
      if (mounted) {
        setState(() => _offeringsError = 'Nie udało się pobrać ofert: $error');
      }
    }

    try {
      final promoStatus = await _apiService.getPromoStatus();
      if (mounted) setState(() => _promoStatus = promoStatus);
    } on Exception catch (error) {
      if (mounted) {
        setState(() => _promoError = 'Nie udało się pobrać promocji: $error');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadEnterpriseTrialEligibility() async {
    final package = _packageFor('enterprise');
    if (package == null) return;

    final product = package.storeProduct;
    if (defaultTargetPlatform == TargetPlatform.android) {
      for (final option in product.subscriptionOptions ?? const []) {
        final freePhase = option.freePhase;
        if (freePhase != null &&
            freePhase.price.amountMicros == 0 &&
            _isSevenDayPeriod(freePhase.billingPeriod?.iso8601)) {
          if (mounted) {
            setState(() {
              _enterpriseTrialOption = option;
              _enterpriseTrialEligible = true;
            });
          }
          return;
        }
      }
      return;
    }

    if (defaultTargetPlatform != TargetPlatform.iOS) return;

    final introductoryPrice = product.introductoryPrice;
    if (introductoryPrice == null ||
        introductoryPrice.price != 0 ||
        !_isSevenDayPeriod(introductoryPrice.period)) {
      return;
    }

    try {
      final eligibility =
          await Purchases.checkTrialOrIntroductoryPriceEligibility([
            product.identifier,
          ]);
      final isEligible =
          eligibility[product.identifier]?.status ==
          IntroEligibilityStatus.introEligibilityStatusEligible;
      if (mounted) {
        setState(() => _enterpriseTrialEligible = isEligible);
      }
    } on PlatformException catch (error) {
      if (mounted) {
        setState(() {
          _trialEligibilityError =
              error.message ?? 'Nie udało się potwierdzić dostępności triala.';
        });
      }
    } on Exception catch (error) {
      if (mounted) {
        setState(() {
          _trialEligibilityError =
              'Nie udało się potwierdzić dostępności triala: $error';
        });
      }
    }
  }

  Future<void> _executePurchase() async {
    if (!_purchasesEnabled) return;
    if (_promoStatus == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nie udało się potwierdzić warunków oferty.'),
        ),
      );
      return;
    }
    if (_selectedPlan == 'enterprise' &&
        (_promoStatus?.accountType != 'business' ||
            (_enterpriseTrialEligible && !_canUseEnterpriseTrial))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nie udało się potwierdzić dostępności Enterprise.'),
        ),
      );
      return;
    }
    if (const {
      'klero_std_3m',
      'klero_std_6m',
      'klero_std_12m',
    }.contains(_selectedPlan)) {
      final end = _promoStatus?.standardPromoEndsAt;
      if (_promoStatus?.standardPromoActive != true ||
          end == null ||
          !end.isAfter(DateTime.now())) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Promocja nie jest już dostępna.')),
        );
        return;
      }
    }
    if (kIsWeb) {
      final product = _webProducts[_selectedPlan];
      if (product == null) return;
      setState(() => _isLoading = true);
      try {
        final url = await _apiService.createWebCheckout(product);
        await launchUrl(Uri.parse(url), webOnlyWindowName: '_blank');
        if (!mounted) return;
        final paid = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Dokończ płatność'),
            content: const Text(
              'Płatność otworzyła się w nowej karcie. Po jej zakończeniu '
              'wróć tutaj i kliknij „Zapłaciłem(-am)".',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Anuluj'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Zapłaciłem(-am)'),
              ),
            ],
          ),
        );
        if (paid == true && mounted) Navigator.pop(context, true);
      } on Exception catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Nie udało się rozpocząć płatności: $error')),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
      return;
    }
    final package = _selectedPackage;
    if (package == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Brak wybranego produktu w aktualnej ofercie RevenueCat.',
          ),
        ),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final trialOption =
          _selectedPlan == 'enterprise' &&
              defaultTargetPlatform == TargetPlatform.android
          ? _enterpriseTrialOption
          : null;
      if (trialOption != null) {
        await Purchases.purchase(
          PurchaseParams.subscriptionOption(trialOption),
        );
      } else {
        await Purchases.purchase(PurchaseParams.package(package));
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.message ?? 'Płatność została anulowana lub nie powiodła się.',
          ),
        ),
      );
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nie udało się zakończyć płatności: $error')),
      );
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Widget _buildPlanCard({
    required String productType,
    required String title,
    required String description,
    required String unavailableLabel,
    required bool highlighted,
  }) {
    final isSelected = _selectedPlan == productType;
    final package = _packageFor(productType);
    final visibleDescription = kIsWeb
        ? (_webRenewalDetails[productType] ?? description)
        : description;

    return Material(
      color: isSelected ? KleroColors.paleBlue : KleroColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: _isLoading
            ? null
            : () => setState(() => _selectedPlan = productType),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? KleroColors.primary : KleroColors.border,
              width: isSelected ? 2.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (highlighted)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1D4ED8),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'POLECANY',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                visibleDescription,
                style: const TextStyle(fontSize: 13, color: Colors.black87),
              ),
              const SizedBox(height: 12),
              Text(
                kIsWeb
                    ? (_webPrices[productType] ?? unavailableLabel)
                    : package?.storeProduct.priceString ?? unavailableLabel,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: package == null && !kIsWeb
                      ? KleroColors.mutedInk
                      : KleroColors.primary,
                ),
              ),
              if (package != null) ...[
                const SizedBox(height: 4),
                Text(
                  package.storeProduct.description,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEnterprisePlanCard() {
    final isSelected = _selectedPlan == 'enterprise';
    final package = _packageFor('enterprise');
    final introductoryPrice = package?.storeProduct.introductoryPrice;
    final trialPrice = defaultTargetPlatform == TargetPlatform.android
        ? _enterpriseTrialOption?.freePhase?.price.formatted
        : introductoryPrice?.priceString;
    final recurringPrice = package?.storeProduct.priceString;
    final isPln = package?.storeProduct.currencyCode == 'PLN';
    final isMonthly = package?.storeProduct.subscriptionPeriod == 'P1M';

    return Material(
      color: isSelected ? const Color(0xFF0F172A) : const Color(0xFF1E293B),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: _isLoading
            ? null
            : () => setState(() => _selectedPlan = 'enterprise'),
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? Colors.amber.shade400 : Colors.transparent,
              width: 2.5,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.amber.shade400,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'DLA KANCELARII I BIUR (B2B)',
                      style: TextStyle(
                        color: Colors.black,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_canUseEnterpriseTrial)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.green.shade600,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        isPln ? '7 DNI ZA 0 ZŁ' : '7 DNI GRATIS',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Klero Enterprise',
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    package == null
                        ? 'Niedostępny w sklepie'
                        : _canUseEnterpriseTrial
                        ? isPln
                              ? '0 zł / 7 dni'
                              : '$trialPrice / 7 dni'
                        : '$recurringPrice${isMonthly ? ' / mies.' : ''}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.amber,
                    ),
                  ),
                ],
              ),
              if (_canUseEnterpriseTrial && recurringPrice != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Następnie $recurringPrice'
                  '${isMonthly ? ' / mies.' : ''}. '
                  'Anuluj w dowolnym momencie przed końcem okresu próbnego.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.amberAccent,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              const Text(
                'Zero limitów miesięcznych. Nielimitowana analiza akt, pism '
                'procesowych i eksport DOCX dla profesjonalistów podczas '
                'aktywnej subskrypcji Enterprise. Szczegóły podatków i rozliczenia '
                'przedstawia operator płatności.',
                style: TextStyle(fontSize: 13, color: Colors.white70),
              ),
              if (package != null) ...[
                const SizedBox(height: 4),
                Text(
                  package.storeProduct.description,
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
              if (_trialEligibilityError != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Nie wyświetlamy oferty próbnej, ponieważ nie udało się '
                  'potwierdzić kwalifikowalności.',
                  style: TextStyle(fontSize: 11, color: Colors.amber.shade200),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _getButtonLabel() {
    if (kIsWeb) {
      final price = _webPrices[_selectedPlan];
      return _selectedPlan == 'klero_docx_single_2pln'
          ? 'Zapłać za pobranie DOCX${price == null ? '' : ' — $price'}'
          : 'Wykup abonament Standard${price == null ? '' : ' — $price'}';
    }
    final selectedPrice = _selectedPackage?.storeProduct.priceString;
    switch (_selectedPlan) {
      case 'enterprise':
        return _canUseEnterpriseTrial
            ? 'Rozpocznij 7-dniowy darmowy okres próbny'
            : 'Wybierz Enterprise'
                  '${selectedPrice == null ? '' : ' za $selectedPrice'}';
      case 'klero_docx_single_2pln':
        return 'Kup pojedyncze pobranie DOCX'
            '${selectedPrice == null ? '' : ' za $selectedPrice'}';
      default:
        return 'Wybierz abonament Standard'
            '${selectedPrice == null ? '' : ' za $selectedPrice'}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final promoIsActive =
        _promoStatus?.standardPromoActive == true &&
        _promoStatus?.standardPromoEndsAt?.isAfter(DateTime.now()) == true;
    final promoEnd = _promoStatus?.standardPromoEndsAt
        ?.subtract(const Duration(seconds: 1))
        .toLocal();
    final paymentNote = _selectedPlan == 'enterprise'
        ? _canUseEnterpriseTrial
              ? 'Po okresie próbnym subskrypcja odnawia się automatycznie '
                    'zgodnie z ceną sklepu. Zarządzaj nią lub anuluj w ustawieniach '
                    'App Store albo Google Play.'
              : 'Subskrypcja Enterprise jest rozliczana przez sklep. '
                    'Dostęp jest aktywny zgodnie ze statusem subskrypcji.'
        : _selectedPlan == 'klero_docx_single_2pln'
        ? 'Płatność jednorazowa za jedno pobranie DOCX, bez subskrypcji.'
        : kIsWeb
        ? 'Abonament odnawia się automatycznie na taki sam okres. Możesz go '
              'anulować w dowolnym momencie ikoną „Zarządzaj subskrypcją” na '
              'ekranie głównym.'
        : 'Abonament odnawia się automatycznie na taki sam okres. '
              'Możesz nim zarządzać lub go anulować w ustawieniach sklepu.';

    return Scaffold(
      appBar: AppBar(title: const Text('Oferta specjalna'), centerTitle: true),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (promoIsActive) ...[
                    Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade100,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.amber.shade600),
                        ),
                        child: Text(
                          'PROMOCJA NA START',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber.shade900,
                          ),
                        ),
                      ),
                    ),
                    if (promoEnd != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Oferta do ${promoEnd.year}-'
                        '${promoEnd.month.toString().padLeft(2, '0')}-'
                        '${promoEnd.day.toString().padLeft(2, '0')}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                  ],
                  if (_promoError != null) ...[
                    Text(
                      _promoError!,
                      style: TextStyle(color: Colors.orange.shade900),
                    ),
                    const SizedBox(height: 12),
                  ],
                  const KleroPageHeader(
                    eyebrow: 'PLANY KLERO',
                    title: 'Plany i pobieranie DOCX',
                    description:
                        'Standard obejmuje osobne limity analiz i pobrań DOCX. '
                        'Ceny produktów pochodzą ze sklepu.',
                    centered: true,
                  ),
                  const SizedBox(height: KleroSpacing.lg),
                  if (_offeringsError != null) ...[
                    Text(
                      _offeringsError!,
                      style: TextStyle(color: Colors.red.shade700),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: _loadOfferings,
                      child: const Text('Spróbuj ponownie'),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_packages.isEmpty && !kIsWeb)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Nie udało się znaleźć produktów w aktualnej ofercie sklepu.',
                      ),
                    ),
                  _buildPlanCard(
                    productType: 'klero_std_1m',
                    title: 'Standard — 1 miesiąc',
                    description:
                        'Osobno do 10 analiz i 10 pobrań DOCX miesięcznie dla '
                        'osoby prywatnej lub po 20 dla firmy.',
                    unavailableLabel: 'Niedostępny w sklepie',
                    highlighted: true,
                  ),
                  if (promoIsActive) ...[
                    const SizedBox(height: 14),
                    _buildPlanCard(
                      productType: 'klero_std_3m',
                      title: 'Standard — 3 miesiące',
                      description: 'Przedpłata za 3 miesiące.',
                      unavailableLabel: 'Niedostępny w sklepie',
                      highlighted: false,
                    ),
                    const SizedBox(height: 14),
                    _buildPlanCard(
                      productType: 'klero_std_6m',
                      title: 'Standard — 6 miesięcy',
                      description: 'Przedpłata za 6 miesięcy.',
                      unavailableLabel: 'Niedostępny w sklepie',
                      highlighted: false,
                    ),
                    const SizedBox(height: 14),
                    _buildPlanCard(
                      productType: 'klero_std_12m',
                      title: 'Standard — 12 miesięcy',
                      description: 'Przedpłata za 12 miesięcy.',
                      unavailableLabel: 'Niedostępny w sklepie',
                      highlighted: false,
                    ),
                  ],
                  const SizedBox(height: 14),
                  _buildPlanCard(
                    productType: 'klero_docx_single_2pln',
                    title: 'Jedno pobranie DOCX',
                    description:
                        'Jednorazowe pobranie DOCX bez abonamentu. '
                        'Nie zwiększa limitu analiz.',
                    unavailableLabel: 'Niedostępny w sklepie',
                    highlighted: false,
                  ),
                  if (!kIsWeb) ...[
                    const SizedBox(height: 14),
                    _buildEnterprisePlanCard(),
                  ],
                  const SizedBox(height: 28),
                  if (!_purchasesEnabled) ...[
                    const Text(
                      'Zakupy są tymczasowo niedostępne do czasu weryfikacji płatności.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                  ],
                  FilledButton(
                    onPressed:
                        !_purchasesEnabled ||
                            _isLoading ||
                            !_canPurchaseSelected
                        ? null
                        : _executePurchase,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      _getButtonLabel(),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    paymentNote,
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
    );
  }
}
