// Hors de la zone desservie (examinateur d'Apple, voyageur) ou sans
// position : l'accueil montre Bamako avec un message clair, jamais une carte
// vide au bout du monde. Même rectangle que le serveur (trajets/zone.py).
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:taama_app/screens/home/home_screen.dart';
import 'package:taama_app/services/zone_desservie.dart';
import 'package:taama_app/widgets/couche_carte_taama.dart';

void main() {
  test('zone : tout le Mali, rien au-delà', () {
    for (final p in const [
      LatLng(12.6392, -8.0029), // Bamako
      LatLng(12.7441, -8.0726), // Kati
      LatLng(12.5335, -7.9499), // aéroport de Sénou
      LatLng(14.4469, -11.4456), // Kayes
      LatLng(18.4411, 1.4078), // Kidal
    ]) {
      expect(dansZoneDesservie(p), isTrue, reason: '$p');
    }
    for (final p in const [
      LatLng(37.3349, -122.0090), // Cupertino (simulateur iOS)
      LatLng(48.8566, 2.3522), // Paris
      LatLng(14.7167, -17.4677), // Dakar
      LatLng(0, 0),
    ]) {
      expect(dansZoneDesservie(p), isFalse, reason: '$p');
    }
  });

  group('carteAccueil', () {
    test('dans la zone : la carte suit le client, sans message', () {
      const client = LatLng(12.65, -8.0);
      final carte = carteAccueil(client, positionEssayee: true);
      expect(carte.position, client);
      expect(carte.message, isNull);
      expect(carte.pointChauffeurs, client);
    });

    test('hors zone : Bamako, le message et ses chauffeurs', () {
      final carte = carteAccueil(const LatLng(37.3349, -122.0090), positionEssayee: true);
      expect(carte.position, isNull);
      expect(carte.message, messageHorsZone);
      expect(carte.pointChauffeurs, centreBamako);
    });

    test('position inconnue après l’essai : Bamako, avec son message', () {
      final carte = carteAccueil(null, positionEssayee: true);
      expect(carte.position, isNull);
      expect(carte.message, messagePositionInconnue);
      expect(carte.pointChauffeurs, centreBamako);
    });

    test('pendant le premier essai : ni message ni recherche', () {
      final carte = carteAccueil(null, positionEssayee: false);
      expect(carte.message, isNull);
      expect(carte.pointChauffeurs, isNull);
    });
  });

  group('accueil', () {
    Widget accueil({String? message, LatLng? position}) => MaterialApp(
          home: Scaffold(
            body: HomeScreen(
              paiementActif: false,
              coucheFond: const SizedBox.shrink(),
              positionClient: position,
              messageCarte: message,
              onChercherDestination: () {},
              onSuggestion: (_) {},
              onAjouterAdresse: () {},
              onService: (_) {},
              onReserver: () {},
              onColis: () {},
              onRecentrerCarte: () async {},
            ),
          ),
        );

    Future<void> afficher(WidgetTester tester, Widget ecran) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ecran);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    LatLng centre(WidgetTester tester) => MapCamera.of(tester.element(find.byType(CoucheCarteTaama))).center;

    testWidgets('hors zone : le message, à la place des chauffeurs proches, sur Bamako', (tester) async {
      await afficher(tester, accueil(message: messageHorsZone));

      expect(find.text(messageHorsZone), findsOneWidget);
      expect(find.textContaining('chauffeur'), findsNothing);
      expect(const Distance().as(LengthUnit.Meter, centre(tester), centreBamako), lessThan(1));
    });

    testWidgets('« recentrer » hors zone : retour sur Bamako', (tester) async {
      await afficher(tester, accueil(message: messageHorsZone));
      await tester.drag(find.byType(CoucheCarteTaama), const Offset(0, 160));
      await tester.pump();
      expect(const Distance().as(LengthUnit.Meter, centre(tester), centreBamako), greaterThan(100));

      await tester.tap(find.byTooltip('Recentrer sur ma position'));
      await tester.pump();
      expect(const Distance().as(LengthUnit.Meter, centre(tester), centreBamako), lessThan(1));
    });

    testWidgets('dans la zone : pas de message, les chauffeurs proches', (tester) async {
      await afficher(tester, accueil(position: const LatLng(12.65, -8.0)));

      expect(find.text(messageHorsZone), findsNothing);
      expect(find.text(messagePositionInconnue), findsNothing);
      expect(find.textContaining('chauffeur'), findsOneWidget);
    });
  });
}
