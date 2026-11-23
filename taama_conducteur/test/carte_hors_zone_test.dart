// Espace chauffeur hors de la zone desservie (examinateur d'Apple) ou sans
// position : la carte montre Bamako avec un message clair. Même rectangle
// que le serveur (trajets/zone.py) et que l'app client.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:taama_conducteur/services/zone_desservie.dart';
import 'package:taama_conducteur/widgets/message_carte.dart';

void main() {
  test('zone : tout le Mali, rien au-delà', () {
    for (final p in const [
      LatLng(12.6392, -8.0029), // Bamako
      LatLng(12.7441, -8.0726), // Kati
      LatLng(12.5335, -7.9499), // aéroport de Sénou
      LatLng(12.5440, -8.0270), // Kabala
      LatLng(12.5600, -7.9800), // Kalaban Coro
      LatLng(12.6150, -8.0700), // Sébénikoro
    ]) {
      expect(dansZoneDesservie(p), isTrue, reason: '$p');
    }
    for (final p in const [LatLng(37.3349, -122.0090), LatLng(14.7167, -17.4677), LatLng(0, 0)]) {
      expect(dansZoneDesservie(p), isFalse, reason: '$p');
    }
  });

  test('dans la zone : la carte suit le chauffeur, sans message', () {
    const chauffeur = LatLng(12.65, -8.0);
    final carte = carteEspace(chauffeur, positionEssayee: true);
    expect(carte.position, chauffeur);
    expect(carte.centre, chauffeur);
    expect(carte.message, isNull);
  });

  test('hors zone : Bamako et le message, sans point au bout du monde', () {
    final carte = carteEspace(const LatLng(37.3349, -122.0090), positionEssayee: true);
    expect(carte.position, isNull);
    expect(carte.centre, centreBamako);
    expect(carte.message, messageHorsZone);
  });

  test('position inconnue après l’essai : Bamako et son message', () {
    final carte = carteEspace(null, positionEssayee: true);
    expect(carte.centre, centreBamako);
    expect(carte.message, messagePositionInconnue);
  });

  test('pendant le premier essai : Bamako, sans message', () {
    final carte = carteEspace(null, positionEssayee: false);
    expect(carte.centre, centreBamako);
    expect(carte.message, isNull);
  });

  testWidgets('le message tient sur deux lignes à 130 %, sans débordement', (tester) async {
    tester.view.physicalSize = const Size(360, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: MessageCarte(messageHorsZone),
          ),
        ),
      ),
    ));
    expect(find.text(messageHorsZone), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
