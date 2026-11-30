// Photos des catégories : réellement embarquées dans l'app (déclarées dans
// pubspec.yaml), affichées pour Moto, Voiture, Confort et 4x4, et dessin en
// code conservé pour le tricycle, qui n'a pas encore de photo.
//
// Le test du bundle est le plus important : les anciens PNG
// (assets/vehicules/vehicule_*.png) étaient présents sur le disque et suivis
// par git, mais jamais déclarés — donc absents de l'app, sans que rien ne le
// signale.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taama_conducteur/widgets/illustration_vehicule.dart';

/// La vignette telle qu'elle est dans l'app (widget_choix_vehicule.dart) :
/// 76 × 60 avec 3 de marge, et l'enfant libre de choisir sa taille dedans.
Future<void> _afficher(WidgetTester t, GenreVehicule genre) => t.pumpWidget(
      MaterialApp(
        home: Center(
          child: Container(
            width: 76,
            height: 60,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: IllustrationVehicule(genre: genre),
          ),
        ),
      ),
    );

void main() {
  test('une photo par catégorie, sauf le tricycle', () {
    expect(imagesVehicules.keys.toSet(), {
      GenreVehicule.moto,
      GenreVehicule.voiture,
      GenreVehicule.confort,
      GenreVehicule.quatreQuatre,
    });
    expect(imagesVehicules[GenreVehicule.tricycle], isNull);
  });

  test('chaque photo existe sur le disque', () {
    for (final chemin in imagesVehicules.values) {
      expect(File(chemin).existsSync(), isTrue, reason: chemin);
    }
  });

  test('assets/vehicules/ est déclaré dans pubspec.yaml', () {
    // Sans cette ligne, les fichiers ne partent pas dans l'app.
    expect(File('pubspec.yaml').readAsStringSync(), contains('- assets/vehicules/'));
  });

  testWidgets('les photos sont dans le bundle de l’app', (t) async {
    for (final chemin in imagesVehicules.values) {
      final donnees = await rootBundle.load(chemin);
      expect(donnees.lengthInBytes, greaterThan(2000), reason: chemin);
    }
  });

  testWidgets('photo affichée pour les quatre catégories, dessin pour le tricycle', (t) async {
    for (final genre in GenreVehicule.values) {
      await _afficher(t, genre);
      final photo = find.byType(Image).evaluate().isNotEmpty;
      expect(photo, genre != GenreVehicule.tricycle, reason: '$genre');
      if (!photo) expect(find.byType(CustomPaint), findsWidgets, reason: '$genre');
      expect(t.takeException(), isNull, reason: '$genre');
    }
  });

  testWidgets('la vignette garde le rapport de la photo, sans déborder', (t) async {
    await _afficher(t, GenreVehicule.moto);
    final taille = t.getSize(find.byType(Image));
    // 70 de large une fois les marges retirées, et jamais plus haut que 60.
    expect(taille.width, closeTo(70, 0.01));
    expect(taille.height, lessThanOrEqualTo(60));
    // 600 × 450 : la largeur commande, la hauteur suit.
    expect(taille.width / taille.height, closeTo(600 / 450, 0.01));
  });
}
