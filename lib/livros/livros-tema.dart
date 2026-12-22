import 'package:flutter/material.dart';

/// The crosspoint-sync panel's look (its `index.css`): paper and olive
/// neutrals, one forest green, Lora headlines, Inter text, Geist Mono numbers
/// and Caveat handwritten notes. Dark mode remaps the same names.
@immutable
class CoresLivros extends ThemeExtension<CoresLivros> {
  const CoresLivros({
    required this.pagina,
    required this.superficie,
    required this.capa,
    required this.stone,
    required this.brand,
  });

  final Color pagina;
  final Color superficie;

  /// Paper for books without a cover.
  final Color capa;

  /// Tailwind's 50..950 steps, by number.
  final Map<int, Color> stone;
  final Map<int, Color> brand;

  static const claro = CoresLivros(
    pagina: Color(0xFFFAF8F3),
    superficie: Color(0xFFFFFFFF),
    capa: Color(0xFFF5F4EF),
    stone: {
      50: Color(0xFFFAF8F3),
      100: Color(0xFFEBE7DE),
      200: Color(0xFFDFDFD2),
      300: Color(0xFFC8C9BB),
      400: Color(0xFF858A7D),
      500: Color(0xFF62675D),
      600: Color(0xFF555B50),
      700: Color(0xFF41483D),
      800: Color(0xFF33392F),
      900: Color(0xFF242820),
      950: Color(0xFF151A13),
    },
    brand: {
      50: Color(0xFFF0F5F3),
      100: Color(0xFFD6E5DE),
      200: Color(0xFFB3CFC2),
      300: Color(0xFF8FB9A6),
      400: Color(0xFF69917D),
      500: Color(0xFF4A7A62),
      600: Color(0xFF3D6652),
      700: Color(0xFF315243),
      800: Color(0xFF253E33),
      900: Color(0xFF1A2C24),
      950: Color(0xFF101C16),
    },
  );

  static const escuro = CoresLivros(
    pagina: Color(0xFF121110),
    superficie: Color(0xFF1B1917),
    capa: Color(0xFF26231F),
    stone: {
      50: Color(0xFF121110),
      100: Color(0xFF221F1D),
      200: Color(0xFF2E2A27),
      300: Color(0xFF423D39),
      400: Color(0xFF6F6963),
      500: Color(0xFFA09993),
      600: Color(0xFFBCB6B0),
      700: Color(0xFFD3CEC9),
      800: Color(0xFFE5E1DD),
      900: Color(0xFFF3F0ED),
      950: Color(0xFFFBF9F7),
    },
    brand: {
      50: Color(0xFF16211C),
      100: Color(0xFF1C2F26),
      200: Color(0xFF284738),
      300: Color(0xFF3A6451),
      400: Color(0xFF558A70),
      500: Color(0xFF4F8268),
      600: Color(0xFF8FB9A6),
      700: Color(0xFFB3CFC2),
      800: Color(0xFFD6E5DE),
      900: Color(0xFFEEF5F1),
      950: Color(0xFF101C16),
    },
  );

  Color s(int n) => stone[n]!;
  Color b(int n) => brand[n]!;

  static CoresLivros of(BuildContext context) =>
      Theme.of(context).extension<CoresLivros>() ??
      (Theme.of(context).brightness == Brightness.dark ? escuro : claro);

  @override
  CoresLivros copyWith() => this;

  @override
  CoresLivros lerp(CoresLivros? other, double t) => t < 0.5 ? this : (other ?? this);
}

/// The families declared in `pubspec.yaml`.
abstract final class FontesLivros {
  static const titulo = 'LivrosLora';
  static const texto = 'LivrosInter';
  static const mono = 'LivrosMono';
  static const mao = 'LivrosCaveat';
}

ThemeData livrosTema(Brightness brilho) {
  final c = brilho == Brightness.dark ? CoresLivros.escuro : CoresLivros.claro;
  final base = ThemeData(
    brightness: brilho,
    useMaterial3: true,
    fontFamily: FontesLivros.texto,
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.b(500),
      brightness: brilho,
      surface: c.pagina,
      primary: c.b(brilho == Brightness.dark ? 600 : 500),
    ),
    scaffoldBackgroundColor: c.pagina,
    extensions: [c],
  );
  return base.copyWith(
    appBarTheme: AppBarTheme(
      backgroundColor: c.pagina,
      foregroundColor: c.s(900),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.superficie,
      indicatorColor: c.b(100),
      surfaceTintColor: Colors.transparent,
      labelTextStyle: WidgetStatePropertyAll(TextStyle(fontFamily: FontesLivros.texto, fontSize: 12, color: c.s(700))),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(color: s.contains(WidgetState.selected) ? c.b(700) : c.s(500)),
      ),
    ),
    dividerColor: c.s(200),
    textTheme: base.textTheme.apply(bodyColor: c.s(900), displayColor: c.s(900)),
  );
}

/// Lora headline as the panel's `font-display` h1-h3: regular weight, tight.
TextStyle estiloTitulo(BuildContext context, double tamanho, {bool forte = false}) => TextStyle(
  fontFamily: FontesLivros.titulo,
  fontSize: tamanho,
  fontWeight: forte ? FontWeight.w600 : FontWeight.w400,
  letterSpacing: forte ? 0 : -0.045 * tamanho,
  height: 1.2,
  color: CoresLivros.of(context).s(900),
);

TextStyle estiloMono(BuildContext context, double tamanho, {Color? cor}) => TextStyle(
  fontFamily: FontesLivros.mono,
  fontSize: tamanho,
  color: cor ?? CoresLivros.of(context).s(500),
  fontFeatures: const [FontFeature.tabularFigures()],
);

TextStyle estiloPequeno(BuildContext context, {Color? cor, double tamanho = 12, FontWeight? peso}) => TextStyle(
  fontFamily: FontesLivros.texto,
  fontSize: tamanho,
  fontWeight: peso,
  color: cor ?? CoresLivros.of(context).s(500),
);
