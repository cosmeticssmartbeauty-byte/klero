import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'home_scan_screen.dart';
import 'privacy_policy_screen.dart';
import '../theme/klero_design_system.dart';
import 'terms_screen.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isSignUp = false;
  bool _isSubmitting = false;
  bool _obscurePassword = true;
  bool _acceptedTerms = false;
  String _accountType = 'individual';

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    if (_isSignUp && !_acceptedTerms) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Zaakceptuj Regulamin i zapoznaj się z Polityką Prywatności, '
            'aby utworzyć konto.',
          ),
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final auth = Supabase.instance.client.auth;
      final response = _isSignUp
          ? await auth.signUp(
              email: _emailController.text.trim(),
              password: _passwordController.text.trim(),
              data: {'account_type': _accountType},
            )
          : await auth.signInWithPassword(
              email: _emailController.text.trim(),
              password: _passwordController.text.trim(),
            );

      final user = response.user;
      if (response.session != null && user != null) {
        await _logInToRevenueCat(user.id);
        if (!mounted) return;
        await Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => const HomeScanScreen()),
          (_) => false,
        );
      } else if (_isSignUp && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Sprawdź pocztę i potwierdź adres e-mail.'),
          ),
        );
      }
    } on AuthException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.message),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } on Exception catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Nie udało się zalogować: $error'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  Future<void> _logInToRevenueCat(String userId) async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }
    await Purchases.logIn(userId);
  }

  void _openTerms() {
    Navigator.of(
      context,
    ).push<void>(MaterialPageRoute<void>(builder: (_) => const TermsScreen()));
  }

  void _openPrivacyPolicy() {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => const PrivacyPolicyScreen()),
    );
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFEAF0FF), KleroColors.canvas, KleroColors.canvas],
            stops: [0, 0.38, 1],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  children: [
                    const KleroBrandMark(),
                    const SizedBox(height: 24),
                    KleroPageHeader(
                      centered: true,
                      title: _isSignUp
                          ? 'Stwórz swoje konto'
                          : 'Witaj ponownie',
                      description: _isSignUp
                          ? 'Załóż konto — do 5 darmowych analiz miesięcznie'
                          : 'Zaloguj się, aby zarządzać swoimi sprawami',
                    ),
                    const SizedBox(height: 24),
                    KleroPanel(
                      padding: const EdgeInsets.all(24),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 4),
                            TextFormField(
                              controller: _emailController,
                              keyboardType: TextInputType.emailAddress,
                              autofillHints: const [AutofillHints.email],
                              decoration: const InputDecoration(
                                labelText: 'Adres e-mail',
                                border: OutlineInputBorder(),
                              ),
                              validator: (value) {
                                final email = value?.trim() ?? '';
                                if (email.isEmpty || !email.contains('@')) {
                                  return 'Wpisz poprawny adres e-mail.';
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _passwordController,
                              obscureText: _obscurePassword,
                              autofillHints: [
                                _isSignUp
                                    ? AutofillHints.newPassword
                                    : AutofillHints.password,
                              ],
                              decoration: InputDecoration(
                                labelText: 'Hasło (min. 6 znaków)',
                                border: const OutlineInputBorder(),
                                suffixIcon: IconButton(
                                  onPressed: () {
                                    setState(
                                      () =>
                                          _obscurePassword = !_obscurePassword,
                                    );
                                  },
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                  ),
                                ),
                              ),
                              validator: (value) {
                                if ((value ?? '').length < 6) {
                                  return 'Hasło musi mieć co najmniej 6 znaków.';
                                }
                                return null;
                              },
                            ),
                            if (_isSignUp) ...[
                              const SizedBox(height: 16),
                              Text(
                                'Typ konta',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                              const SizedBox(height: 8),
                              SegmentedButton<String>(
                                segments: const [
                                  ButtonSegment(
                                    value: 'individual',
                                    icon: Icon(Icons.person_outline),
                                    label: Text('Osoba prywatna'),
                                  ),
                                  ButtonSegment(
                                    value: 'business',
                                    icon: Icon(Icons.business_outlined),
                                    label: Text('Firma / JDG'),
                                  ),
                                ],
                                selected: {_accountType},
                                onSelectionChanged: _isSubmitting
                                    ? null
                                    : (selection) => setState(
                                        () => _accountType = selection.first,
                                      ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Limit pakietu dożywotniego wynosi 10 pism w każdym '
                                'okresie 30 dni dla osoby prywatnej i 20 dla firmy.',
                                style: TextStyle(
                                  color: Colors.grey.shade700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                            if (_isSignUp) ...[
                              const SizedBox(height: 12),
                              CheckboxListTile(
                                value: _acceptedTerms,
                                onChanged: _isSubmitting
                                    ? null
                                    : (value) => setState(
                                        () => _acceptedTerms = value ?? false,
                                      ),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                contentPadding: EdgeInsets.zero,
                                title: RichText(
                                  text: TextSpan(
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade800,
                                    ),
                                    children: [
                                      const TextSpan(text: 'Akceptuję '),
                                      WidgetSpan(
                                        alignment:
                                            PlaceholderAlignment.baseline,
                                        baseline: TextBaseline.alphabetic,
                                        child: InkWell(
                                          onTap: _openTerms,
                                          child: const Text(
                                            'Regulamin',
                                            style: TextStyle(
                                              color: Color(0xFF1D4ED8),
                                              decoration:
                                                  TextDecoration.underline,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const TextSpan(
                                        text: ' oraz zapoznałem się z ',
                                      ),
                                      WidgetSpan(
                                        alignment:
                                            PlaceholderAlignment.baseline,
                                        baseline: TextBaseline.alphabetic,
                                        child: InkWell(
                                          onTap: _openPrivacyPolicy,
                                          child: const Text(
                                            'Polityką Prywatności (RODO)',
                                            style: TextStyle(
                                              color: Color(0xFF1D4ED8),
                                              decoration:
                                                  TextDecoration.underline,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const TextSpan(
                                        text:
                                            '. Rozumiem, że Klero jest narzędziem AI '
                                            'i nie zastępuje porady prawnej.',
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 24),
                            FilledButton(
                              onPressed: _isSubmitting ? null : _submit,
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                ),
                              ),
                              child: _isSubmitting
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : Text(
                                      _isSignUp
                                          ? 'Utwórz konto'
                                          : 'Zaloguj się',
                                    ),
                            ),
                            TextButton(
                              onPressed: _isSubmitting
                                  ? null
                                  : () => setState(() {
                                      _isSignUp = !_isSignUp;
                                      if (!_isSignUp) _acceptedTerms = false;
                                    }),
                              child: Text(
                                _isSignUp
                                    ? 'Masz już konto? Zaloguj się'
                                    : 'Nie masz konta? Zarejestruj się',
                              ),
                            ),
                            TextButton(
                              onPressed: _openTerms,
                              child: const Text('Regulamin'),
                            ),
                            TextButton(
                              onPressed: _openPrivacyPolicy,
                              child: const Text('Polityka prywatności'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
