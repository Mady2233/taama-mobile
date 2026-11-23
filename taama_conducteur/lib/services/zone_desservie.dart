// Zone desservie par Taama : le même rectangle que le serveur
// (trajets/zone.py, ZONE_MALI) et que l'app client. Sert ici à l'affichage :
// hors de la zone, ou sans position, la carte de l'espace chauffeur montre
// Bamako avec un message, jamais une carte loin de tout.

import 'package:latlong2/latlong.dart';

/// Tout le Mali (rectangle approché, qui déborde un peu sur les voisins).
const double _latMin = 10.0, _latMax = 25.1, _lngMin = -12.4, _lngMax = 4.4;

const LatLng centreBamako = LatLng(12.6392, -8.0029);

bool dansZoneDesservie(LatLng p) =>
    p.latitude >= _latMin && p.latitude <= _latMax && p.longitude >= _lngMin && p.longitude <= _lngMax;

const String messageHorsZone = 'Taama est disponible au Mali : la carte montre Bamako.';
const String messagePositionInconnue = 'Position inconnue : la carte montre Bamako.';

/// Ce que montre la carte de l'espace chauffeur.
class CarteEspace {
  const CarteEspace({this.position, this.message});

  /// Position du chauffeur à afficher ; null : la carte montre Bamako.
  final LatLng? position;

  /// Message affiché sur la carte ; null : pas de message.
  final String? message;

  /// Où centrer la carte.
  LatLng get centre => position ?? centreBamako;
}

/// Dans la zone : la carte suit le chauffeur. Hors zone, ou sans position
/// après le premier essai : Bamako, avec un message. Pendant le premier
/// essai : Bamako, sans message (jamais un message qui clignote).
CarteEspace carteEspace(LatLng? position, {required bool positionEssayee}) {
  if (position != null && dansZoneDesservie(position)) return CarteEspace(position: position);
  if (position != null) return const CarteEspace(message: messageHorsZone);
  if (positionEssayee) return const CarteEspace(message: messagePositionInconnue);
  return const CarteEspace();
}
