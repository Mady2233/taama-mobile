// Écran du prix avec un départ choisi : le serveur reçoit ce départ (jamais le
// GPS), tout changement retire aussitôt le devis et le prix (bouton grisé),
// seule la dernière réponse s'applique, et un trajet hors zone affiche le
// message du serveur.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:taama_app/screens/resultats_recherche_screen.dart';
import 'package:taama_app/services/recherche_lieux.dart';
import 'package:taama_app/utils/format.dart';

const _hippodrome = DestinationChoisie('Hippodrome', lat: 12.6280, lng: -7.9920);
const _aci = DestinationChoisie('ACI 2000', lat: 12.6400, lng: -8.0300);

final _trajet = TrajetChoisi(
  depart: const PointTrajet.lieu(_hippodrome),
  destination: const PointTrajet.lieu(_aci),
);

String _services({required int prix, int devis = 1, String? itineraire}) => jsonEncode([
      {
        'id': 2,
        'nom': 'Moto',
        'type_vehicule': 'MOTO',
        'disponible': true,
        'prix': prix,
        'distance_km': 4.2,
        'devis_id': devis,
        'duree_minutes': 12,
        'itineraire': itineraire,
      },
    ]);

/// Estimations reçues par le faux serveur ; chacune attend sa réponse.
class _Serveur {
  final corps = <Map<String, dynamic>>[];
  final reponses = <Completer<http.Response>>[];
  final adresses = <Uri>[];

  MockClient get client => MockClient((requete) {
        adresses.add(requete.url);
        if (requete.url.path.endsWith('/trajets/estimer/')) {
          corps.add(jsonDecode(requete.body) as Map<String, dynamic>);
          final reponse = Completer<http.Response>();
          reponses.add(reponse);
          return reponse.future;
        }
        if (requete.url.path.endsWith('/trajets/code-promo/valider/')) {
          return Future.value(http.Response('{"reduction": 200}', 200,
              headers: {'content-type': 'application/json'}));
        }
        // Tuiles, véhicules proches, OSRM : décor, sans réponse utile.
        return Future.value(http.Response('[]', 404));
      });

  void repondre(int index, String corpsJson, [int code = 200]) =>
      reponses[index].complete(http.Response.bytes(utf8.encode(corpsJson), code,
          headers: {'content-type': 'application/json'}));
}

ElevatedButton _bouton(WidgetTester t) =>
    t.widget<ElevatedButton>(find.ancestor(of: find.text('Choisir mon véhicule'), matching: find.byType(ElevatedButton)));

Future<void> _ouvrir(WidgetTester t, _Serveur serveur, Future<void> Function() suite) async {
  await t.binding.setSurfaceSize(const Size(420, 1400));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await http.runWithClient(() async {
    await t.pumpWidget(MaterialApp(home: EcranDemandeInstantanee(trajet: _trajet)));
    await t.pump();
    await suite();
  }, () => serveur.client);
}

void main() {
  testWidgets('départ choisi : envoyé tel quel avec son adresse, sans GPS', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      expect(serveur.corps, hasLength(1));
      final corps = serveur.corps.single;
      expect(corps['depart_lat'], _hippodrome.lat);
      expect(corps['depart_lng'], _hippodrome.lng);
      expect(corps['depart_adresse'], 'Hippodrome');
      expect(corps['arrivee_lat'], _aci.lat);

      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();
      expect(find.text(formaterFcfa(900)), findsOneWidget);
      expect(_bouton(t).onPressed, isNotNull);
      // « ACI 2000 » est aussi une étiquette de la carte : lignes du trajet.
      expect(
        find.descendant(of: find.byKey(const ValueKey('ligne-depart')), matching: find.text('Hippodrome')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: find.byKey(const ValueKey('ligne-destination')), matching: find.text('ACI 2000')),
        findsOneWidget,
      );
    });
  });

  testWidgets('inverser : prix retiré et bouton grisé jusqu’au nouveau devis', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();
      expect(_bouton(t).onPressed, isNotNull);

      await t.tap(find.byKey(const ValueKey('inverser-trajet-prix')));
      await t.pump();
      await t.pump();

      // Requête partie dans l'autre sens, ancien prix déjà retiré.
      expect(serveur.corps, hasLength(2));
      expect(serveur.corps[1]['depart_lat'], _aci.lat);
      expect(serveur.corps[1]['depart_adresse'], 'ACI 2000');
      expect(serveur.corps[1]['arrivee_lat'], _hippodrome.lat);
      expect(find.text(formaterFcfa(900)), findsNothing);
      expect(find.text('Calcul du prix…'), findsOneWidget);
      expect(_bouton(t).onPressed, isNull);

      serveur.repondre(1, _services(prix: 1100, devis: 2));
      await t.pump();
      await t.pump();
      expect(find.text(formaterFcfa(1100)), findsOneWidget);
      expect(_bouton(t).onPressed, isNotNull);
    });
  });

  testWidgets('inverser retire aussi l’aperçu du code promo de l’ancien prix', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();
      await t.enterText(find.byType(TextField), 'BIENVENUE');
      await t.tap(find.text('Vérifier'));
      await t.pump();
      await t.pump();
      expect(find.textContaining('Code valide'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('inverser-trajet-prix')));
      await t.pump();
      await t.pump();
      serveur.repondre(1, _services(prix: 1100, devis: 2));
      await t.pump();
      await t.pump();

      // À revérifier sur le nouveau prix ; le code saisi reste.
      expect(find.textContaining('Code valide'), findsNothing);
      expect(find.text('BIENVENUE'), findsOneWidget);
    });
  });

  testWidgets('deux inversions rapides : seule la dernière réponse compte', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();

      await t.tap(find.byKey(const ValueKey('inverser-trajet-prix')));
      await t.pump();
      await t.pump();
      await t.tap(find.byKey(const ValueKey('inverser-trajet-prix')));
      await t.pump();
      await t.pump();
      expect(serveur.corps, hasLength(3));
      expect(serveur.corps[2]['depart_lat'], _hippodrome.lat);

      // La dernière arrive d'abord, puis l'ancienne, en retard.
      serveur.repondre(2, _services(prix: 950, devis: 3));
      await t.pump();
      await t.pump();
      serveur.repondre(1, _services(prix: 1100, devis: 2));
      await t.pump();
      await t.pump();

      expect(find.text(formaterFcfa(950)), findsOneWidget);
      expect(find.text(formaterFcfa(1100)), findsNothing);
      expect(_bouton(t).onPressed, isNotNull);
    });
  });

  testWidgets('le tracé dessiné est celui du serveur, sans OSRM depuis le téléphone', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      // Trois points, encodés à part (algorithme de référence, en Python).
      serveur.repondre(0, _services(prix: 900, itineraire: '_lalA~|wo@wj@~{Bwj@~{B'));
      await t.pump();
      await t.pump();

      final couche = t.widget<PolylineLayer>(find.byType(PolylineLayer));
      expect(couche.polylines.single.points, const [
        LatLng(12.628, -7.992),
        LatLng(12.635, -8.012),
        LatLng(12.642, -8.032),
      ]);
      expect(serveur.adresses.where((u) => u.host.contains('osrm')), isEmpty);
    });
  });

  testWidgets('sans tracé du serveur : aucune ligne inventée', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();

      expect(find.byType(PolylineLayer), findsNothing);
      expect(serveur.adresses.where((u) => u.host.contains('osrm')), isEmpty);
    });
  });

  testWidgets('la feuille « Choisis ta catégorie » montre le départ choisi', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(0, _services(prix: 900));
      await t.pump();
      await t.pump();

      await t.tap(find.text('Choisir mon véhicule'));
      await t.pumpAndSettle();

      expect(find.text('Hippodrome  →  ACI 2000', findRichText: true), findsOneWidget);
      expect(find.textContaining('Ma position', findRichText: true), findsNothing);
    });
  });

  testWidgets('hors zone : le message du serveur, rien à commander', (t) async {
    final serveur = _Serveur();
    await _ouvrir(t, serveur, () async {
      serveur.repondre(
        0,
        jsonEncode({'erreur': 'Ce départ est hors de la zone desservie par Taama.', 'code': 'HORS_ZONE'}),
        400,
      );
      await t.pump();
      await t.pump();

      expect(find.text('Ce départ est hors de la zone desservie par Taama.'), findsOneWidget);
      expect(_bouton(t).onPressed, isNull);
    });
  });
}
