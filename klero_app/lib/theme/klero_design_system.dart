import 'package:flutter/material.dart';

abstract final class KleroColors {
  static const canvas = Color(0xFFF4F7FC);
  static const surface = Color(0xFFFFFFFF);
  static const ink = Color(0xFF14213D);
  static const mutedInk = Color(0xFF66738B);
  static const primary = Color(0xFF3159D9);
  static const primaryDark = Color(0xFF2446B5);
  static const paleBlue = Color(0xFFEAF0FF);
  static const border = Color(0xFFE2E8F2);
  static const success = Color(0xFF16856B);
  static const warning = Color(0xFFB96817);
  static const danger = Color(0xFFB9404A);
  static const deepNavy = Color(0xFF14213D);
}

abstract final class KleroSpacing {
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const xl = 32.0;
}

abstract final class KleroRadii {
  static const card = 22.0;
  static const control = 15.0;
  static const pill = 999.0;
}

abstract final class KleroTheme {
  static ThemeData get light {
    final colorScheme =
        ColorScheme.fromSeed(
          seedColor: KleroColors.primary,
          brightness: Brightness.light,
        ).copyWith(
          primary: KleroColors.primary,
          onPrimary: Colors.white,
          secondary: KleroColors.success,
          onSecondary: Colors.white,
          surface: KleroColors.surface,
          onSurface: KleroColors.ink,
          error: KleroColors.danger,
        );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: KleroColors.canvas,
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          color: KleroColors.ink,
          fontSize: 34,
          height: 1.12,
          fontWeight: FontWeight.w800,
          letterSpacing: -1,
        ),
        headlineMedium: TextStyle(
          color: KleroColors.ink,
          fontSize: 28,
          height: 1.16,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.6,
        ),
        headlineSmall: TextStyle(
          color: KleroColors.ink,
          fontSize: 23,
          height: 1.2,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
        ),
        titleLarge: TextStyle(
          color: KleroColors.ink,
          fontSize: 19,
          height: 1.25,
          fontWeight: FontWeight.w700,
        ),
        titleMedium: TextStyle(
          color: KleroColors.ink,
          fontSize: 16,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
        titleSmall: TextStyle(
          color: KleroColors.ink,
          fontSize: 14,
          height: 1.3,
          fontWeight: FontWeight.w600,
        ),
        bodyLarge: TextStyle(color: KleroColors.ink, fontSize: 16, height: 1.5),
        bodyMedium: TextStyle(
          color: KleroColors.ink,
          fontSize: 14,
          height: 1.5,
        ),
        bodySmall: TextStyle(
          color: KleroColors.mutedInk,
          fontSize: 12,
          height: 1.45,
        ),
        labelLarge: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: KleroColors.canvas,
        foregroundColor: KleroColors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: KleroColors.ink,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        color: KleroColors.surface,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KleroRadii.card),
          side: const BorderSide(color: KleroColors.border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: KleroColors.surface,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: KleroSpacing.md,
          vertical: 16,
        ),
        labelStyle: const TextStyle(color: KleroColors.mutedInk),
        hintStyle: const TextStyle(color: KleroColors.mutedInk),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
          borderSide: const BorderSide(color: KleroColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
          borderSide: const BorderSide(color: KleroColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
          borderSide: const BorderSide(color: KleroColors.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
          borderSide: const BorderSide(color: KleroColors.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
          borderSide: const BorderSide(color: KleroColors.danger, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: KleroColors.primary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: KleroColors.border,
          disabledForegroundColor: KleroColors.mutedInk,
          minimumSize: const Size.fromHeight(54),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(KleroRadii.control),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: KleroColors.primary,
          side: const BorderSide(color: KleroColors.border),
          minimumSize: const Size.fromHeight(52),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(KleroRadii.control),
          ),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? KleroColors.primary
              : null,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? KleroColors.paleBlue
                : KleroColors.surface,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? KleroColors.primaryDark
                : KleroColors.mutedInk,
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.selected)
                  ? KleroColors.primary
                  : KleroColors.border,
            ),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(KleroRadii.control),
            ),
          ),
          textStyle: const WidgetStatePropertyAll(
            TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: KleroColors.ink,
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KleroRadii.control),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: KleroColors.border,
        thickness: 1,
        space: 24,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: KleroColors.primary,
      ),
    );
  }
}

class KleroBrandMark extends StatelessWidget {
  const KleroBrandMark({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final size = compact ? 40.0 : 52.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF5479F2), KleroColors.primaryDark],
            ),
            borderRadius: BorderRadius.circular(compact ? 13 : 17),
            boxShadow: const [
              BoxShadow(
                color: Color(0x263159D9),
                blurRadius: 18,
                offset: Offset(0, 7),
              ),
            ],
          ),
          child: Icon(
            Icons.balance_rounded,
            color: Colors.white,
            size: compact ? 22 : 29,
          ),
        ),
        const SizedBox(width: 12),
        Text(
          'klero',
          style: TextStyle(
            color: KleroColors.ink,
            fontSize: compact ? 22 : 27,
            fontWeight: FontWeight.w800,
            letterSpacing: -1,
          ),
        ),
      ],
    );
  }
}

class KleroPageHeader extends StatelessWidget {
  const KleroPageHeader({
    super.key,
    required this.title,
    required this.description,
    this.eyebrow,
    this.centered = false,
  });

  final String? eyebrow;
  final String title;
  final String description;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final alignment = centered
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;

    return Column(
      crossAxisAlignment: alignment,
      children: [
        if (eyebrow != null) ...[
          Text(
            eyebrow!.toUpperCase(),
            textAlign: centered ? TextAlign.center : TextAlign.start,
            style: const TextStyle(
              color: KleroColors.primary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.15,
            ),
          ),
          const SizedBox(height: KleroSpacing.sm),
        ],
        Text(
          title,
          textAlign: centered ? TextAlign.center : TextAlign.start,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: KleroSpacing.sm),
        Text(
          description,
          textAlign: centered ? TextAlign.center : TextAlign.start,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: KleroColors.mutedInk),
        ),
      ],
    );
  }
}

class KleroSectionHeading extends StatelessWidget {
  const KleroSectionHeading({super.key, required this.title, this.description});

  final String title;
  final String? description;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        if (description != null) ...[
          const SizedBox(height: KleroSpacing.xs),
          Text(description!, style: Theme.of(context).textTheme.bodySmall),
        ],
      ],
    );
  }
}

class KleroPanel extends StatelessWidget {
  const KleroPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(KleroSpacing.md),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(padding: padding, child: child),
    );
  }
}
