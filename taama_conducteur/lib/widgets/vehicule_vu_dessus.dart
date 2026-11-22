// lib/widgets/vehicule_vu_dessus.dart
//
// Voiture ou moto vue de dessus, dessinée en code (nette à tout zoom, aucune
// image à charger), tournée vers [cap]. Dessins propres à Taama, mêmes que
// dans l'app client (taama_app/lib/widgets/taama/vehicule_vu_dessus.dart) :
// ici, le véhicule du chauffeur sur son accueil.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart' show LatLng;

import '../theme/couleurs_taama.dart';

class VehiculeVuDessus extends StatelessWidget {
  const VehiculeVuDessus({
    super.key,
    required this.estMoto,
    this.cap = 0,
    this.taille = 44,
    this.miseEnAvant = false,
  });

  final bool estMoto;

  /// Direction, en radians depuis le nord (sens horaire).
  final double cap;

  /// Côté du carré qui contient le véhicule (sa longueur, à peu près).
  final double taille;

  /// Véhicule de la course en cours, ou chauffeur choisi : couleur d'accent.
  final bool miseEnAvant;

  @override
  Widget build(BuildContext context) {
    // Voiture : indigo Taama ; moto : orange vif. En ligne : terre cuite.
    final carrosserie = miseEnAvant
        ? CouleursTaama.terreCuite
        : (estMoto ? _motoCarrosserie : CouleursTaama.indigo);
    return SizedBox.square(
      dimension: taille,
      child: Transform.rotate(
        angle: cap,
        child: CustomPaint(
          painter: estMoto
              ? _Moto(carrosserie: carrosserie)
              : _Voiture(carrosserie: carrosserie),
        ),
      ),
    );
  }
}

/// Direction en radians (depuis le nord, sens horaire) de [a] vers [b].
double capEntre(LatLng a, LatLng b) {
  final lat1 = a.latitude * math.pi / 180;
  final lat2 = b.latitude * math.pi / 180;
  final dLng = (b.longitude - a.longitude) * math.pi / 180;
  return math.atan2(
    math.sin(dLng) * math.cos(lat2),
    math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dLng),
  );
}

/// Orientation d'un véhicule qui n'a pas encore bougé : fixe pour un même
/// pseudonyme (pas de pivot d'un rafraîchissement à l'autre), variée d'un
/// véhicule à l'autre.
double capInitial(String id) {
  var h = 0;
  for (final u in id.codeUnits) {
    h = (h * 31 + u) & 0x7fffffff;
  }
  return (h % 360) * math.pi / 180;
}

// ─── Dessins (vue de dessus, nez vers le haut) ───
//
// Coordonnées relatives au carré [taille] : le dessin reste net à tout zoom.
// Volumes par dégradés (bords sombres, milieu clair), vitres teintées avec
// reflet, feux LED : un rendu moderne, propre à Taama.

const Color _ombre = Color(0x47101828);
const Color _lisere = Color(0xFFFFFFFF);
const Color _pneu = Color(0xFF0B1020);
const Color _verreHaut = Color(0xFF0B1224);
const Color _verreBas = Color(0xFF2B3A55);
const Color _led = Color(0xFFF8FBFF);
const Color _feu = Color(0xFFFF3B4A);

/// Couleurs de la moto (orange vif, pilote en veste sombre, casque blanc).
const Color _motoCarrosserie = Color(0xFFFF6A1A);
const Color _veste = Color(0xFF1F2A44);
const Color _casque = Color(0xFFF4F6FA);

Paint _degradeTravers(Rect rect, Color base) {
  final fonce = Color.lerp(base, Colors.black, 0.42)!;
  final clair = Color.lerp(base, Colors.white, 0.28)!;
  return Paint()
    ..shader = LinearGradient(
      colors: [fonce, base, clair, base, fonce],
      stops: const [0, 0.2, 0.5, 0.8, 1],
    ).createShader(rect);
}

Paint _lueur(Color couleur, double flou) => Paint()
  ..color = couleur
  ..maskFilter = MaskFilter.blur(BlurStyle.normal, flou);

class _Voiture extends CustomPainter {
  _Voiture({required this.carrosserie});

  final Color carrosserie;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final l = s * 0.46;
    final h = s * 0.92;
    final x = (size.width - l) / 2;
    final y = (size.height - h) / 2;
    Offset p(double fx, double fy) => Offset(x + l * fx, y + h * fy);
    Rect r(double fx, double fy, double fw, double fh) => Rect.fromLTWH(x + l * fx, y + h * fy, l * fw, h * fh);

    // Silhouette : avant arrondi, flancs légèrement galbés, arrière plus droit.
    final silhouette = Path()
      ..moveTo(p(0.5, 0).dx, p(0.5, 0).dy)
      ..cubicTo(p(0.86, 0).dx, p(0.86, 0).dy, p(1, 0.05).dx, p(1, 0.05).dy, p(1, 0.17).dx, p(1, 0.17).dy)
      ..cubicTo(p(1.03, 0.45).dx, p(1.03, 0.45).dy, p(1.03, 0.62).dx, p(1.03, 0.62).dy, p(0.99, 0.9).dx, p(0.99, 0.9).dy)
      ..cubicTo(p(0.97, 0.99).dx, p(0.97, 0.99).dy, p(0.8, 1).dx, p(0.8, 1).dy, p(0.5, 1).dx, p(0.5, 1).dy)
      ..cubicTo(p(0.2, 1).dx, p(0.2, 1).dy, p(0.03, 0.99).dx, p(0.03, 0.99).dy, p(0.01, 0.9).dx, p(0.01, 0.9).dy)
      ..cubicTo(p(-0.03, 0.62).dx, p(-0.03, 0.62).dy, p(-0.03, 0.45).dx, p(-0.03, 0.45).dy, p(0, 0.17).dx, p(0, 0.17).dy)
      ..cubicTo(p(0, 0.05).dx, p(0, 0.05).dy, p(0.14, 0).dx, p(0.14, 0).dy, p(0.5, 0).dx, p(0.5, 0).dy)
      ..close();
    final cadre = r(-0.05, 0, 1.1, 1);

    // Ombre portée, roues qui dépassent, liseré blanc.
    canvas.drawPath(silhouette.shift(Offset(0, s * 0.035)), _lueur(_ombre, s * 0.05));
    final pneu = Paint()..color = _pneu;
    for (final fy in const [0.15, 0.73]) {
      for (final fx in const [-0.08, 0.88]) {
        canvas.drawRRect(RRect.fromRectAndRadius(r(fx, fy, 0.2, 0.13), Radius.circular(l * 0.07)), pneu);
      }
    }
    canvas.drawPath(
      silhouette,
      Paint()
        ..color = _lisere
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.045,
    );
    canvas.drawPath(silhouette, _degradeTravers(cadre, carrosserie));

    // Nervures du capot.
    final nervure = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.012
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(p(0.3, 0.06), p(0.33, 0.21), nervure);
    canvas.drawLine(p(0.7, 0.06), p(0.67, 0.21), nervure);

    // Pare-brise, vitres latérales, lunette arrière : verre teinté.
    final verre = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [_verreHaut, _verreBas],
      ).createShader(r(0, 0.2, 1, 0.65));
    final pareBrise = Path()
      ..moveTo(p(0.1, 0.38).dx, p(0.1, 0.38).dy)
      ..lineTo(p(0.9, 0.38).dx, p(0.9, 0.38).dy)
      ..quadraticBezierTo(p(0.86, 0.27).dx, p(0.86, 0.27).dy, p(0.78, 0.23).dx, p(0.78, 0.23).dy)
      ..quadraticBezierTo(p(0.5, 0.19).dx, p(0.5, 0.19).dy, p(0.22, 0.23).dx, p(0.22, 0.23).dy)
      ..quadraticBezierTo(p(0.14, 0.27).dx, p(0.14, 0.27).dy, p(0.1, 0.38).dx, p(0.1, 0.38).dy)
      ..close();
    canvas.drawPath(pareBrise, verre);
    for (final fx in const [0.035, 0.885]) {
      canvas.drawRRect(RRect.fromRectAndRadius(r(fx, 0.4, 0.08, 0.3), Radius.circular(l * 0.04)), verre);
    }
    final lunette = Path()
      ..moveTo(p(0.13, 0.72).dx, p(0.13, 0.72).dy)
      ..lineTo(p(0.87, 0.72).dx, p(0.87, 0.72).dy)
      ..quadraticBezierTo(p(0.84, 0.8).dx, p(0.84, 0.8).dy, p(0.76, 0.83).dx, p(0.76, 0.83).dy)
      ..quadraticBezierTo(p(0.5, 0.86).dx, p(0.5, 0.86).dy, p(0.24, 0.83).dx, p(0.24, 0.83).dy)
      ..quadraticBezierTo(p(0.16, 0.8).dx, p(0.16, 0.8).dy, p(0.13, 0.72).dx, p(0.13, 0.72).dy)
      ..close();
    canvas.drawPath(lunette, verre);

    // Reflet sur le pare-brise.
    canvas.save();
    canvas.clipPath(pareBrise);
    canvas.drawPath(
      Path()
        ..moveTo(p(0.18, 0.38).dx, p(0.18, 0.38).dy)
        ..lineTo(p(0.38, 0.2).dx, p(0.38, 0.2).dy)
        ..lineTo(p(0.52, 0.2).dx, p(0.52, 0.2).dy)
        ..lineTo(p(0.32, 0.38).dx, p(0.32, 0.38).dy)
        ..close(),
      Paint()..color = Colors.white.withValues(alpha: 0.28),
    );
    canvas.restore();

    // Toit : légèrement plus clair, avec un reflet doux.
    final toit = RRect.fromRectAndRadius(r(0.13, 0.4, 0.74, 0.31), Radius.circular(l * 0.16));
    canvas.drawRRect(toit, _degradeTravers(r(0.13, 0.4, 0.74, 0.31), Color.lerp(carrosserie, Colors.white, 0.1)!));
    canvas.drawRRect(
      RRect.fromRectAndRadius(r(0.3, 0.43, 0.16, 0.24), Radius.circular(l * 0.08)),
      Paint()..color = Colors.white.withValues(alpha: 0.14),
    );

    // Rétroviseurs.
    final retro = Paint()..color = Color.lerp(carrosserie, Colors.black, 0.25)!;
    canvas.drawOval(Rect.fromCenter(center: p(-0.04, 0.36), width: l * 0.12, height: h * 0.04), retro);
    canvas.drawOval(Rect.fromCenter(center: p(1.04, 0.36), width: l * 0.12, height: h * 0.04), retro);

    // Phares LED (fines barres lumineuses) et barre de feux arrière.
    for (final (debut, fin) in const [((0.14, 0.085), (0.34, 0.05)), ((0.86, 0.085), (0.66, 0.05))]) {
      final a = p(debut.$1, debut.$2);
      final b = p(fin.$1, fin.$2);
      canvas.drawLine(a, b, _lueur(_led.withValues(alpha: 0.9), s * 0.02)..strokeWidth = s * 0.05..strokeCap = StrokeCap.round);
      canvas.drawLine(a, b, Paint()..color = _led..strokeWidth = s * 0.018..strokeCap = StrokeCap.round);
    }
    final feux = Path()
      ..moveTo(p(0.12, 0.945).dx, p(0.12, 0.945).dy)
      ..quadraticBezierTo(p(0.5, 0.97).dx, p(0.5, 0.97).dy, p(0.88, 0.945).dx, p(0.88, 0.945).dy);
    canvas.drawPath(
      feux,
      _lueur(_feu.withValues(alpha: 0.85), s * 0.02)
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.04,
    );
    canvas.drawPath(
      feux,
      Paint()
        ..color = _feu
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.016
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Voiture ancien) => ancien.carrosserie != carrosserie;
}

class _Moto extends CustomPainter {
  _Moto({required this.carrosserie});

  /// Couleur d'accent quand la moto est mise en avant (course en cours).
  final Color carrosserie;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final cx = size.width / 2;
    final h = s * 0.9;
    final y = (size.height - h) / 2;
    Offset p(double fx, double fy) => Offset(cx + s * fx, y + h * fy);

    // Ombre portée.
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: p(0, 0.55), width: s * 0.3, height: h * 0.86), Radius.circular(s * 0.15)),
      _lueur(_ombre, s * 0.05),
    );

    // Roues avant et arrière (pneus larges, liseré blanc).
    for (final (fy, hauteur) in const [(0.1, 0.2), (0.89, 0.21)]) {
      final roue = RRect.fromRectAndRadius(
        Rect.fromCenter(center: p(0, fy), width: s * 0.12, height: h * hauteur),
        Radius.circular(s * 0.06),
      );
      canvas.drawRRect(roue.inflate(s * 0.02), Paint()..color = _lisere);
      canvas.drawRRect(roue, Paint()..color = _pneu);
    }

    // Carénage : une goutte effilée vers l'avant.
    final carenage = Path()
      ..moveTo(p(0, 0.13).dx, p(0, 0.13).dy)
      ..cubicTo(p(0.18, 0.15).dx, p(0.18, 0.15).dy, p(0.19, 0.42).dx, p(0.19, 0.42).dy, p(0.15, 0.62).dx, p(0.15, 0.62).dy)
      ..cubicTo(p(0.11, 0.78).dx, p(0.11, 0.78).dy, p(0.06, 0.84).dx, p(0.06, 0.84).dy, p(0, 0.84).dx, p(0, 0.84).dy)
      ..cubicTo(p(-0.06, 0.84).dx, p(-0.06, 0.84).dy, p(-0.11, 0.78).dx, p(-0.11, 0.78).dy, p(-0.15, 0.62).dx, p(-0.15, 0.62).dy)
      ..cubicTo(p(-0.19, 0.42).dx, p(-0.19, 0.42).dy, p(-0.18, 0.15).dx, p(-0.18, 0.15).dy, p(0, 0.13).dx, p(0, 0.13).dy)
      ..close();
    final cadre = Rect.fromLTRB(p(-0.16, 0).dx, p(0, 0.13).dy, p(0.16, 0).dx, p(0, 0.84).dy);
    canvas.drawPath(
      carenage,
      Paint()
        ..color = _lisere
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.04,
    );
    canvas.drawPath(carenage, _degradeTravers(cadre, carrosserie));

    // Selle (cuir sombre) et feu arrière LED.
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: p(0, 0.66), width: s * 0.16, height: h * 0.24), Radius.circular(s * 0.08)),
      Paint()
        ..shader = const LinearGradient(colors: [Color(0xFF0F172A), Color(0xFF334155), Color(0xFF0F172A)])
            .createShader(Rect.fromCenter(center: p(0, 0.66), width: s * 0.16, height: h * 0.24)),
    );
    canvas.drawLine(p(-0.05, 0.815), p(0.05, 0.815), _lueur(_feu, s * 0.015)..strokeWidth = s * 0.035..strokeCap = StrokeCap.round);
    canvas.drawLine(p(-0.05, 0.815), p(0.05, 0.815), Paint()..color = _feu..strokeWidth = s * 0.016..strokeCap = StrokeCap.round);

    // Guidon court, poignées arrondies.
    final guidon = Paint()
      ..color = _pneu
      ..strokeWidth = s * 0.035
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(p(-0.17, 0.28), p(0.17, 0.28), guidon);

    // Phare LED.
    canvas.drawLine(p(-0.05, 0.155), p(0.05, 0.155), _lueur(_led, s * 0.02)..strokeWidth = s * 0.05..strokeCap = StrokeCap.round);
    canvas.drawLine(p(-0.05, 0.155), p(0.05, 0.155), Paint()..color = _led..strokeWidth = s * 0.02..strokeCap = StrokeCap.round);

    // Pilote vu de dessus : épaules arrondies, casque avec visière.
    final epaules = Rect.fromCenter(center: p(0, 0.52), width: s * 0.34, height: h * 0.16);
    canvas.drawRRect(
      RRect.fromRectAndRadius(epaules, Radius.circular(s * 0.08)),
      _degradeTravers(epaules, _veste),
    );
    final casque = Rect.fromCircle(center: p(0, 0.47), radius: s * 0.115);
    canvas.drawOval(
      casque,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.3, -0.3),
          colors: [Colors.white, _casque, Color(0xFFB8C0CE)],
          stops: [0, 0.55, 1],
        ).createShader(casque),
    );
    canvas.drawArc(
      casque.deflate(s * 0.015),
      math.pi * 1.18,
      math.pi * 0.64,
      false,
      Paint()
        ..color = _verreHaut
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.035
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_Moto ancien) => ancien.carrosserie != carrosserie;
}
