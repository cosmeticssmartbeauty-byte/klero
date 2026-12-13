# Klero

## Konfiguracja aplikacji

Aplikacja wymaga publicznego URL i klucza anon Supabase. Na Androidzie i iOS
wymaga również osobnego publicznego klucza SDK RevenueCat dla danej platformy.
Przekaż je w czasie uruchamiania:

```powershell
flutter run `
  --dart-define=SUPABASE_URL=https://twoj-projekt.supabase.co `
  --dart-define=SUPABASE_ANON_KEY=twoj_klucz_anon `
  --dart-define=REVENUECAT_ANDROID_API_KEY=goog_twoj_klucz `
  --dart-define=REVENUECAT_IOS_API_KEY=appl_twoj_klucz
```

Wartości Supabase anon i RevenueCat SDK są kluczami klienta. Nigdy nie umieszczaj
w aplikacji mobilnej `SUPABASE_SERVICE_ROLE_KEY`, kluczy Stripe ani sekretów
webhooków.

W trybie debug aplikacja domyślnie używa klucza RevenueCat Test Store. Nie
publikuj takiej konfiguracji w App Store ani Google Play. W buildach release
przekaż osobne klucze produkcyjne Android/iOS przez `--dart-define`.

Zalogowany użytkownik jest identyfikowany w RevenueCat swoim identyfikatorem
Supabase. Żądania analizy przekazują token dostępu Supabase do FastAPI.

## Typ konta i limity

Podczas rejestracji wybierz konto osoby prywatnej albo firmowe. Wybór jest
zapisany w metadanych Supabase i profilu użytkownika. Istniejące profile po
migracji otrzymują typ `individual`. Pakiet dożywotni ma limit 10 analiz dla
konta indywidualnego i 20 dla firmowego w każdym okresie 30 dni.

Aktywne konto Enterprise nie ma limitu analiz; jego domyślna cena wynosi
499 PLN miesięcznie i jest konfigurowana w `app_promo_config`. Aktywacja,
odnowienie i wygaśnięcie subskrypcji Enterprise są obsługiwane przez webhook
RevenueCat dla produktu, którego identyfikator zawiera `enterprise`, albo przez
Stripe Checkout z `plan_type=enterprise`. Zdarzenie usunięcia subskrypcji Stripe
wymaga metadanych subskrypcji `plan_type=enterprise` i `user_id`. Cena produktu
w sklepie musi być skonfigurowana osobno. Endpoint Stripe Checkout to
`POST /api/v1/billing/create-enterprise-checkout`; wymaga `STRIPE_SECRET_KEY`
oraz `STRIPE_ENTERPRISE_PRICE_ID`.

Paywall pokazuje 7-dniowy trial sklepu Enterprise tylko wtedy, gdy oferta produktu
RevenueCat rzeczywiście zawiera darmowy okres 7 dni i sklep potwierdza
kwalifikowalność użytkownika. Następująca po nim cena pochodzi z produktu sklepu;
subskrypcja odnawia się automatycznie zgodnie z warunkami App Store lub Google Play.
Trial uruchomiony przez sklep oznaczany jest na podstawie `period_type=TRIAL`
w webhooku RevenueCat.

Backend udostępnia też niezależny trial bez automatycznego obciążenia przez
`POST /api/v1/me/enterprise-trial`; długość domyślnie wynosi 7 dni i jest
konfigurowana przez `enterprise_trial_days`. Ten trial nie jest oferowany na
paywallu, aby nie pomylić go z automatycznie odnawianą ofertą sklepową.

Zastosuj migracje Supabase z katalogu `supabase/migrations` w kolejności
chronologicznej:
`20261206191000_user_profiles_and_analysis_credits.sql`,
`20261206194900_lifetime_promo_fair_usage.sql`,
`20261206200100_account_types_fair_usage_tiers.sql`,
`20261206201200_enterprise_tier.sql`,
`20261206201500_enterprise_billing_events.sql`,
`20261206202400_enterprise_trial.sql`,
`20261206202800_enterprise_trial_webhook.sql`,
`20261207035000_business_analytics_kpis.sql`.

## Analityka biznesowa i raport KPI

Migracja analityczna tworzy prywatną tabelę zdarzeń, rejestruje nowe konta i
udostępnia widok KPI. Wykonaj ją w Supabase przed wdrożeniem backendu.
Endpoint `GET /api/v1/admin/kpis` wymaga nagłówka `X-Admin-Key`; ustaw w Render
zmienną `ADMIN_STATS_SECRET` na losowy, długi sekret. Bez niej endpoint zwraca
`503` — nie ma domyślnego hasła.

Szacowany koszt Gemini jest liczony tylko po ustawieniu w Render:
`GEMINI_INPUT_USD_PER_MILLION_TOKENS`,
`GEMINI_OUTPUT_USD_PER_MILLION_TOKENS` oraz `USD_TO_PLN_RATE`.
Bez tych wartości raport pokaże koszt jako nieznany i zwiększy
`analyses_without_cost_count`. Przychody są raportowane w PLN, gdy walutę PLN
zwróci webhook; inne waluty zwiększają `purchases_without_pln_count`.
`mrr_pln` jest sumą rozpoznanych płatności cyklicznych z ostatnich 35 dni, więc
traktuj ją jako estymację opartą na odebranych webhookach.
W konfiguracji webhooka Stripe włącz także zdarzenie `invoice.paid`, aby
raport obejmował płatności cykliczne Enterprise.

Web build: GitHub Actions (build-web.yml) publishes to the web-build branch.
