// lib/widgets/illustration_vehicule.dart
//
// Même fichier que taama_app/lib/widgets/taama/illustration_vehicule.dart :
// ici, la carte du véhicule sur l'accueil du chauffeur.
//
// Illustrations des catégories. Moto, Voiture, Confort et 4x4 sont des
// photos détourées (assets/vehicules/, WebP 600 × 450, fond transparent,
// véhicules calés sur la même ligne de sol pour que leurs tailles se
// comparent). Le tricycle n'a pas encore de photo : il garde son dessin en
// code, comme les quatre autres avant lui — dessins conservés plus bas, ils
// servent aussi de secours si une image manque.

import 'dart:math' as math;

import 'package:flutter/material.dart';

enum GenreVehicule { moto, voiture, confort, quatreQuatre, tricycle }

/// Photo de chaque catégorie. Absente de cette table (tricycle) : le dessin
/// en code prend le relais. Les fichiers sont déclarés dans pubspec.yaml,
/// sinon ils ne sont pas embarqués dans l'app.
const Map<GenreVehicule, String> imagesVehicules = {
  GenreVehicule.moto: 'assets/vehicules/moto.webp',
  GenreVehicule.voiture: 'assets/vehicules/voiture.webp',
  GenreVehicule.confort: 'assets/vehicules/climatise.webp',
  GenreVehicule.quatreQuatre: 'assets/vehicules/4x4.webp',
};

/// Rapport des photos (600 × 450) : la vignette garde ce rapport, quelle que
/// soit la place offerte.
const double _ratioPhoto = 600 / 450;

/// Le genre d'illustration d'un service : type de véhicule du serveur, et
/// climatisation pour distinguer Confort de Voiture.
GenreVehicule genreDuService(String typeVehicule, {required bool climatise}) => switch (typeVehicule) {
      'MOTO' => GenreVehicule.moto,
      '4X4' => GenreVehicule.quatreQuatre,
      'TRICYCLE' => GenreVehicule.tricycle,
      _ => climatise ? GenreVehicule.confort : GenreVehicule.voiture,
    };

class IllustrationVehicule extends StatelessWidget {
  const IllustrationVehicule({super.key, required this.genre});

  final GenreVehicule genre;

  /// Le dessin en code : pour le tricycle, et en secours d'une image
  /// illisible — jamais de vignette vide.
  Widget _dessin() => AspectRatio(
        aspectRatio: _l / _h,
        child: CustomPaint(painter: _Illustration(genre)),
      );

  @override
  Widget build(BuildContext context) {
    final chemin = imagesVehicules[genre];
    if (chemin == null) return ExcludeSemantics(child: _dessin());

    return ExcludeSemantics(
      child: AspectRatio(
        aspectRatio: _ratioPhoto,
        child: LayoutBuilder(
          builder: (context, contraintes) {
            // Décodée à la taille réellement affichée : une vignette de 76
            // points en occupe 228 sur un écran à densité 3, pas 600 — sans
            // cacheWidth, chaque image coûterait 1 Mo de mémoire.
            final largeur = contraintes.maxWidth.isFinite ? contraintes.maxWidth : _l;
            final pixels = (largeur * MediaQuery.devicePixelRatioOf(context)).round();
            return Image.asset(
              chemin,
              fit: BoxFit.contain,
              cacheWidth: pixels.clamp(1, 600),
              errorBuilder: (context, erreur, trace) => _dessin(),
            );
          },
        ),
      ),
    );
  }
}

// Boîte de dessin : 200 × 110, sol à y = 96.
const double _l = 200;
const double _h = 110;
const double _sol = 96;

const Color _pneu = Color(0xFF0B1020);
const Color _verreHaut = Color(0xFF0B1224);
const Color _verreBas = Color(0xFF3A4C6E);
const Color _led = Color(0xFFF4F9FF);
const Color _feu = Color(0xFFFF3B4A);
const Color _chrome = Color(0xFFE6EAF2);

class _Illustration extends CustomPainter {
  _Illustration(this.genre);

  final GenreVehicule genre;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / _l, size.height / _h);
    switch (genre) {
      case GenreVehicule.voiture:
        _voiture(canvas);
      case GenreVehicule.confort:
        _confort(canvas);
      case GenreVehicule.quatreQuatre:
        _quatreQuatre(canvas);
      case GenreVehicule.moto:
        _moto(canvas);
      case GenreVehicule.tricycle:
        _tricycle(canvas);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Illustration ancien) => ancien.genre != genre;
}

// ─── Briques communes ───

void _ombreSol(Canvas c, double x1, double x2) {
  c.drawOval(
    Rect.fromLTRB(x1, _sol - 4, x2, _sol + 5),
    Paint()
      ..color = const Color(0x33101828)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
  );
}

/// Carrosserie : dégradé vertical (haut clair, bas sombre).
Paint _peinture(Rect cadre, Color base, {double clair = 0.32, double fonce = 0.38}) => Paint()
  ..shader = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [
      Color.lerp(base, Colors.white, clair)!,
      base,
      Color.lerp(base, Colors.black, fonce)!,
    ],
    stops: const [0, 0.45, 1],
  ).createShader(cadre);

Paint get _verre => Paint()
  ..shader = const LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [_verreHaut, _verreBas],
  ).createShader(const Rect.fromLTWH(0, 20, _l, 40));

/// Reflet blanc en biais sur une vitre.
void _reflet(Canvas c, Path vitre, double x, double largeur) {
  c.save();
  c.clipPath(vitre);
  c.drawPath(
    Path()
      ..moveTo(x, 70)
      ..lineTo(x + 26, 10)
      ..lineTo(x + 26 + largeur, 10)
      ..lineTo(x + largeur, 70)
      ..close(),
    Paint()..color = Colors.white.withValues(alpha: 0.22),
  );
  c.restore();
}

/// Ligne de lumière le long de l'épaule de la carrosserie.
void _ligneLumiere(Canvas c, Path ligne, {double alpha = 0.55, double epaisseur = 1.6}) {
  c.drawPath(
    ligne,
    Paint()
      ..color = Colors.white.withValues(alpha: alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = epaisseur
      ..strokeCap = StrokeCap.round,
  );
}

/// Roue : pneu, jante en dégradé argent, [branches] rayons, moyeu.
void _roue(Canvas c, Offset centre, double rayon, {int branches = 5, Color jante = const Color(0xFFC7CEDA)}) {
  c.drawCircle(centre, rayon, Paint()..color = _pneu);
  final rJante = rayon * 0.64;
  final cadre = Rect.fromCircle(center: centre, radius: rJante);
  c.drawCircle(
    centre,
    rJante,
    Paint()
      ..shader = RadialGradient(
        colors: [Colors.white, jante, Color.lerp(jante, Colors.black, 0.35)!],
        stops: const [0, 0.55, 1],
      ).createShader(cadre),
  );
  final rayonPaint = Paint()
    ..color = Color.lerp(jante, Colors.black, 0.45)!
    ..strokeWidth = rayon * 0.12
    ..strokeCap = StrokeCap.round;
  for (var i = 0; i < branches; i++) {
    final a = -math.pi / 2 + i * 2 * math.pi / branches;
    c.drawLine(
      centre + Offset(math.cos(a), math.sin(a)) * rJante * 0.32,
      centre + Offset(math.cos(a), math.sin(a)) * rJante * 0.92,
      rayonPaint,
    );
  }
  c.drawCircle(centre, rJante * 0.26, Paint()..color = Color.lerp(jante, Colors.black, 0.2)!);
}

/// Passage de roue sombre, sous la carrosserie.
void _passage(Canvas c, Offset centre, double rayon) {
  c.drawCircle(centre, rayon, Paint()..color = const Color(0xFF070B16));
}

/// Feu LED : barre fine lumineuse, avec halo.
void _barreLed(Canvas c, Offset a, Offset b, Color couleur, {double epaisseur = 2.4}) {
  c.drawLine(
    a,
    b,
    Paint()
      ..color = couleur.withValues(alpha: 0.75)
      ..strokeWidth = epaisseur * 2.6
      ..strokeCap = StrokeCap.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
  );
  c.drawLine(
    a,
    b,
    Paint()
      ..color = couleur
      ..strokeWidth = epaisseur
      ..strokeCap = StrokeCap.round,
  );
}

// ─── Voiture : citadine moderne, violet Taama ───

void _voiture(Canvas c) {
  const base = Color(0xFF5B47E0);
  _ombreSol(c, 14, 188);
  const ar = Offset(52, 80), av = Offset(150, 80);
  _passage(c, ar, 18);
  _passage(c, av, 18);

  final corps = Path()
    ..moveTo(18, 82)
    ..lineTo(16, 66)
    ..quadraticBezierTo(16, 55, 30, 52)
    ..lineTo(56, 48)
    ..quadraticBezierTo(70, 28, 96, 26)
    ..lineTo(118, 26)
    ..quadraticBezierTo(136, 27, 154, 45)
    ..lineTo(176, 52)
    ..quadraticBezierTo(188, 56, 187, 70)
    ..lineTo(186, 82)
    ..lineTo(170, 84)
    ..arcToPoint(const Offset(130, 84), radius: const Radius.circular(20), clockwise: false)
    ..lineTo(72, 84)
    ..arcToPoint(const Offset(32, 84), radius: const Radius.circular(20), clockwise: false)
    ..close();
  c.drawPath(corps, _peinture(const Rect.fromLTWH(0, 26, _l, 60), base));

  final vitres = Path()
    ..moveTo(62, 48)
    ..quadraticBezierTo(74, 32, 96, 31)
    ..lineTo(117, 31)
    ..quadraticBezierTo(132, 32, 146, 47)
    ..close();
  c.drawPath(vitres, _verre);
  _reflet(c, vitres, 84, 9);
  // Montant entre les portes, poignées, ligne de porte.
  c.drawRect(const Rect.fromLTWH(102, 30, 3.2, 18), Paint()..color = Color.lerp(base, Colors.black, 0.3)!);
  final trait = Paint()
    ..color = Color.lerp(base, Colors.black, 0.35)!
    ..strokeWidth = 0.9;
  c.drawLine(const Offset(103.5, 49), const Offset(103.5, 80), trait);
  for (final x in const [86.0, 120.0]) {
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 54, 9, 2.2), const Radius.circular(1)), Paint()..color = Colors.white.withValues(alpha: 0.6));
  }
  _ligneLumiere(c, Path()..moveTo(26, 56)..quadraticBezierTo(100, 50, 178, 56));
  _barreLed(c, const Offset(174, 58), const Offset(185, 61), _led);
  _barreLed(c, const Offset(17, 60), const Offset(25, 58), _feu);
  _roue(c, ar, 14);
  _roue(c, av, 14);
}

// ─── Confort : berline longue noire laquée, chromes, grandes jantes ───

void _confort(Canvas c) {
  const base = Color(0xFF1B2130);
  _ombreSol(c, 8, 194);
  const ar = Offset(48, 79), av = Offset(156, 79);
  _passage(c, ar, 19);
  _passage(c, av, 19);

  final corps = Path()
    ..moveTo(10, 82)
    ..lineTo(9, 64)
    ..quadraticBezierTo(10, 54, 22, 52)
    ..lineTo(48, 49)
    ..quadraticBezierTo(66, 27, 98, 25)
    ..lineTo(122, 25)
    ..quadraticBezierTo(142, 26, 162, 46)
    ..lineTo(184, 51)
    ..quadraticBezierTo(195, 55, 194, 69)
    ..lineTo(193, 82)
    ..lineTo(177, 84)
    ..arcToPoint(const Offset(135, 84), radius: const Radius.circular(21), clockwise: false)
    ..lineTo(69, 84)
    ..arcToPoint(const Offset(27, 84), radius: const Radius.circular(21), clockwise: false)
    ..close();
  c.drawPath(corps, _peinture(const Rect.fromLTWH(0, 25, _l, 60), base, clair: 0.42, fonce: 0.5));

  final vitres = Path()
    ..moveTo(55, 48)
    ..quadraticBezierTo(70, 31, 98, 30)
    ..lineTo(121, 30)
    ..quadraticBezierTo(140, 31, 155, 47)
    ..close();
  c.drawPath(vitres, _verre);
  _reflet(c, vitres, 80, 10);
  // Encadrement chromé des vitres, montant.
  c.drawPath(
    vitres,
    Paint()
      ..color = _chrome
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4,
  );
  c.drawRect(const Rect.fromLTWH(104, 30, 3, 18), Paint()..color = const Color(0xFF0B0F18));
  final trait = Paint()
    ..color = Colors.black.withValues(alpha: 0.45)
    ..strokeWidth = 0.9;
  c.drawLine(const Offset(105.5, 49), const Offset(105.5, 80), trait);
  // Poignées et jonc chromés, double ligne de lumière (laque).
  for (final x in const [86.0, 124.0]) {
    c.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 54, 10, 2.2), const Radius.circular(1)), Paint()..color = _chrome);
  }
  c.drawLine(const Offset(70, 74), const Offset(134, 74), Paint()..color = _chrome..strokeWidth = 1.2);
  _ligneLumiere(c, Path()..moveTo(18, 56)..quadraticBezierTo(100, 49, 186, 55), alpha: 0.7, epaisseur: 1.8);
  _ligneLumiere(c, Path()..moveTo(60, 66)..quadraticBezierTo(110, 63, 170, 66), alpha: 0.18, epaisseur: 3);
  _barreLed(c, const Offset(180, 57), const Offset(193, 61), _led);
  _barreLed(c, const Offset(10, 60), const Offset(22, 57), _feu);
  // Grandes jantes chromées, multibranches.
  _roue(c, ar, 15, branches: 10, jante: _chrome);
  _roue(c, av, 15, branches: 10, jante: _chrome);
}

// ─── 4x4 : haut, carré, barres de toit ───

void _quatreQuatre(Canvas c) {
  const base = Color(0xFF2F5D50);
  _ombreSol(c, 12, 190);
  const ar = Offset(50, 78), av = Offset(152, 78);
  _passage(c, ar, 20);
  _passage(c, av, 20);
  final corps = Path()
    ..moveTo(14, 82)
    ..lineTo(13, 46)
    ..quadraticBezierTo(14, 22, 30, 20)
    ..lineTo(122, 19)
    ..quadraticBezierTo(140, 20, 156, 40)
    ..lineTo(180, 46)
    ..quadraticBezierTo(190, 50, 190, 64)
    ..lineTo(189, 82)
    ..lineTo(174, 84)
    ..arcToPoint(const Offset(130, 84), radius: const Radius.circular(22), clockwise: false)
    ..lineTo(72, 84)
    ..arcToPoint(const Offset(28, 84), radius: const Radius.circular(22), clockwise: false)
    ..close();
  c.drawPath(corps, _peinture(const Rect.fromLTWH(0, 18, _l, 66), base));
  // Barres de toit.
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(34, 14, 82, 3), const Radius.circular(1.5)), Paint()..color = const Color(0xFF1F2937));
  final vitres = Path()
    ..moveTo(22, 42)
    ..lineTo(23, 28)
    ..quadraticBezierTo(24, 25, 30, 25)
    ..lineTo(120, 25)
    ..quadraticBezierTo(134, 26, 148, 42)
    ..close();
  c.drawPath(vitres, _verre);
  _reflet(c, vitres, 70, 10);
  for (final x in const [56.0, 100.0]) {
    c.drawRect(Rect.fromLTWH(x, 24, 3.2, 19), Paint()..color = Color.lerp(base, Colors.black, 0.3)!);
  }
  // Bas de caisse sombre (protection), ligne de lumière.
  c.drawRect(const Rect.fromLTWH(72, 74, 58, 6), Paint()..color = const Color(0xFF1F2937));
  _ligneLumiere(c, Path()..moveTo(18, 50)..quadraticBezierTo(100, 46, 182, 50));
  _barreLed(c, const Offset(176, 53), const Offset(188, 56), _led);
  _barreLed(c, const Offset(14, 50), const Offset(14, 60), _feu);
  _roue(c, ar, 16, branches: 6);
  _roue(c, av, 16, branches: 6);
}

// ─── Moto : routière moderne, orange vif ───

void _moto(Canvas c) {
  const base = Color(0xFFFF6A1A);
  _ombreSol(c, 32, 170);
  const ar = Offset(58, 76), av = Offset(146, 76);
  _roue(c, ar, 20, branches: 6, jante: const Color(0xFF9AA3B2));
  _roue(c, av, 20, branches: 6, jante: const Color(0xFF9AA3B2));
  // Cadre, bras oscillant et fourche.
  final tube = Paint()
    ..color = const Color(0xFF1F2937)
    ..strokeWidth = 5
    ..strokeCap = StrokeCap.round;
  c.drawLine(ar, const Offset(92, 66), tube);
  c.drawLine(av, const Offset(132, 34), tube..strokeWidth = 4.5);
  // Moteur et pot d'échappement.
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(84, 56, 30, 20), const Radius.circular(5)), Paint()..color = const Color(0xFF2B3445));
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(46, 66, 40, 6), const Radius.circular(3)), Paint()..color = const Color(0xFFB8C0CE));
  // Réservoir et carénage (une seule ligne fluide).
  final carenage = Path()
    ..moveTo(70, 50)
    ..quadraticBezierTo(84, 34, 110, 34)
    ..lineTo(130, 33)
    ..quadraticBezierTo(146, 34, 150, 48)
    ..lineTo(138, 52)
    ..quadraticBezierTo(124, 60, 110, 58)
    ..lineTo(84, 58)
    ..close();
  c.drawPath(carenage, _peinture(const Rect.fromLTWH(70, 33, 80, 26), base));
  _ligneLumiere(c, Path()..moveTo(82, 40)..quadraticBezierTo(108, 34, 140, 37), alpha: 0.6);
  // Selle et coque arrière.
  final selle = Path()
    ..moveTo(40, 46)
    ..quadraticBezierTo(56, 38, 76, 42)
    ..lineTo(88, 44)
    ..lineTo(86, 50)
    ..lineTo(52, 52)
    ..close();
  c.drawPath(selle, Paint()..color = const Color(0xFF111827));
  c.drawPath(
    Path()
      ..moveTo(34, 48)
      ..lineTo(56, 50)
      ..lineTo(60, 58)
      ..quadraticBezierTo(44, 58, 34, 52)
      ..close(),
    _peinture(const Rect.fromLTWH(30, 46, 30, 14), base),
  );
  // Garde-boue avant, guidon (poignée vers l'arrière), bulle, phare et feu LED.
  c.drawArc(
    Rect.fromCircle(center: av, radius: 24),
    math.pi * 1.12,
    math.pi * 0.5,
    false,
    Paint()
      ..color = base
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round,
  );
  c.drawLine(const Offset(132, 32), const Offset(122, 30), Paint()..color = const Color(0xFF1F2937)..strokeWidth = 3.2..strokeCap = StrokeCap.round);
  c.drawPath(
    Path()
      ..moveTo(138, 30)
      ..quadraticBezierTo(146, 18, 156, 20)
      ..lineTo(150, 36)
      ..close(),
    Paint()..color = _verreBas.withValues(alpha: 0.85),
  );
  _barreLed(c, const Offset(150, 44), const Offset(157, 41), _led, epaisseur: 2.8);
  _barreLed(c, const Offset(33, 50), const Offset(36, 50), _feu, epaisseur: 2.6);
}

// ─── Tricycle : cabine avant de moto, caisse arrière ───

void _tricycle(Canvas c) {
  const base = Color(0xFFFF6A1A);
  const caisse = Color(0xFF334155);
  _ombreSol(c, 10, 190);
  const ar = Offset(50, 78), av = Offset(160, 78);
  // Caisse de chargement.
  final boite = RRect.fromRectAndRadius(const Rect.fromLTWH(10, 30, 92, 42), const Radius.circular(5));
  c.drawRRect(boite, _peinture(boite.outerRect, caisse, clair: 0.25, fonce: 0.3));
  for (final x in const [32.0, 56.0, 80.0]) {
    c.drawLine(Offset(x, 34), Offset(x, 68), Paint()..color = Colors.white.withValues(alpha: 0.12)..strokeWidth = 1.2);
  }
  c.drawLine(const Offset(14, 36), const Offset(98, 36), Paint()..color = Colors.white.withValues(alpha: 0.35)..strokeWidth = 1.4);
  // Châssis, cabine avant.
  c.drawRect(const Rect.fromLTWH(10, 70, 140, 6), Paint()..color = const Color(0xFF1F2937));
  final cabine = Path()
    ..moveTo(104, 72)
    ..lineTo(106, 40)
    ..quadraticBezierTo(108, 30, 120, 30)
    ..lineTo(146, 30)
    ..quadraticBezierTo(170, 32, 176, 56)
    ..lineTo(178, 72)
    ..close();
  c.drawPath(cabine, _peinture(const Rect.fromLTWH(104, 30, 74, 42), base));
  final pareBrise = Path()
    ..moveTo(146, 34)
    ..quadraticBezierTo(164, 36, 170, 54)
    ..lineTo(150, 54)
    ..close();
  c.drawPath(pareBrise, _verre);
  _reflet(c, pareBrise, 140, 6);
  _ligneLumiere(c, Path()..moveTo(110, 38)..quadraticBezierTo(140, 33, 166, 40), alpha: 0.5);
  _barreLed(c, const Offset(172, 60), const Offset(178, 60), _led);
  _barreLed(c, const Offset(10, 62), const Offset(10, 68), _feu);
  _roue(c, ar, 13, branches: 5);
  _roue(c, av, 13, branches: 5);
}
