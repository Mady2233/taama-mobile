// Fond de carte piloté par le serveur : validation, cache local, retour au
// build et remise à zéro des refus. Même fichier dans les deux apps (seul
// l'import diffère).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:taama_conducteur/carte/fond_carte.dart';
import 'package:taama_conducteur/config/carte_config.dart';
import 'package:taama_conducteur/services/config_app.dart';
import 'package:taama_conducteur/widgets/couche_carte_taama.dart';

const _jour = 'https://a.basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png';
const _nuit = 'https://a.basemaps.cartocdn.com/rastertiles/dark_all/{z}/{x}/{y}.png';
const _mention = '© CARTO © OpenStreetMap contributors';
const _mentionBuild = '© OpenStreetMap contributors';

Map<String, Object?> _carte({Object? jour = _jour, Object? nuit = _nuit, Object? mention = _mention}) =>
    {'map_tiles_light': jour, 'map_tiles_dark': nuit, 'carte_attribution': mention};

Future<void> _rafraichir(Map<String, Object?> corps) => ConfigApp.rafraichir(
    client: MockClient((_) async => http.Response.bytes(utf8.encode(jsonEncode(corps)), 200,
        headers: {'content-type': 'application/json; charset=utf-8'})));

void _refuser() {
  final refus = NetworkImageLoadException(statusCode: 403, uri: Uri.parse('https://t/1.png'));
  EtatFondCarte.signaler(refus);
  EtatFondCarte.signaler(refus);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CarteConfig.reinitialiserBuild();
    EtatFondCarte.reinitialiser();
  });

  test('config du serveur : appliquée, gardée et relue au lancement suivant', () async {
    await _rafraichir(_carte());
    expect(CarteConfig.tuiles(nuit: false), _jour);
    expect(CarteConfig.tuiles(nuit: true), _nuit);
    expect(CarteConfig.attribution, _mention);

    CarteConfig.reinitialiserBuild(); // nouveau lancement
    expect(CarteConfig.configuree, isFalse);
    await CarteConfig.chargerDepuisCache();
    expect(CarteConfig.tuiles(nuit: false), _jour);
    expect(CarteConfig.attribution, _mention);
  });

  test('champs absents (serveur actuel) : rien ne change', () async {
    await _rafraichir(_carte());
    await _rafraichir({'paiement_actif': false});
    expect(CarteConfig.tuiles(nuit: false), _jour);
  });

  test('adresse ou mention invalide : ignorée', () async {
    for (final corps in [
      _carte(jour: 'http://t/{z}/{x}/{y}.png'),
      _carte(nuit: 'https://t/tuile.png'),
      _carte(mention: ''),
      _carte(mention: null),
      _carte(jour: 3),
      _carte(nuit: ''),
    ]) {
      await _rafraichir(corps);
      expect(CarteConfig.configuree, isFalse, reason: '$corps');
      expect(CarteConfig.attribution, _mentionBuild, reason: '$corps');
    }
  });

  test('adresses vides : retour aux valeurs du build, cache effacé', () async {
    await _rafraichir(_carte());
    await _rafraichir(_carte(jour: '', nuit: '', mention: ''));
    expect(CarteConfig.configuree, isFalse);
    expect(CarteConfig.attribution, _mentionBuild);
    await CarteConfig.chargerDepuisCache();
    expect(CarteConfig.configuree, isFalse);
  });

  test('nouvelle config : les refus sont effacés, sans carte à l\'écran', () async {
    _refuser();
    await _rafraichir(_carte());
    expect(EtatFondCarte.refuse.value, isFalse);
  });

  test('config inchangée : le refus reste', () async {
    await _rafraichir(_carte());
    _refuser();
    await _rafraichir(_carte());
    expect(EtatFondCarte.refuse.value, isTrue);
  });

  testWidgets('l\'attribution affichée suit la config', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: AttributionCarteTaama())));
    expect(find.text(_mentionBuild), findsOneWidget);
    await t.runAsync(() => CarteConfig.appliquerConfigDistante(
        mapTilesLight: _jour, mapTilesDark: _nuit, carteAttribution: _mention));
    await t.pump();
    expect(find.text(_mention), findsOneWidget);
  });

  test('adresse sans {r} : jamais de haute densité', () {
    final couche = coucheTuilesTaama(
        url: _jour, hauteDensite: true, cache: const DisabledMapCachingProvider());
    expect(couche.resolvedRetinaMode, RetinaMode.disabled);
  });
}
