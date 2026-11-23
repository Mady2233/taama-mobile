// Zone desservie par Taama : le même rectangle que le serveur
// (trajets/zone.py, ZONE_MALI), qui refuse toute course hors de lui. Sert ici
// à l'affichage : hors de la zone, ou sans position, l'accueil montre Bamako
// avec un message, jamais une carte vide loin de tout chauffeur.

import 'package:latlong2/latlong.dart';

/// Tout le Mali (rectangle approché, qui déborde un peu sur les voisins).
const double _latMin = 10.0, _latMax = 25.1, _lngMin = -12.4, _lngMax = 4.4;

const LatLng centreBamako = LatLng(12.6392, -8.0029);

bool dansZoneDesservie(LatLng p) =>
    p.latitude >= _latMin && p.latitude <= _latMax && p.longitude >= _lngMin && p.longitude <= _lngMax;

/// Message de l'accueil quand la carte montre Bamako faute de mieux.
const String messageHorsZone = 'Taama est disponible au Mali : la carte montre Bamako.';
const String messagePositionInconnue = 'Position inconnue : la carte montre Bamako.';

/// Ce que montre la carte de l'accueil.
class CarteAccueil {
  const CarteAccueil({this.position, this.message, this.pointChauffeurs});

  /// Position du client à afficher et à suivre ; null : la carte montre Bamako.
  final LatLng? position;

  /// Message à la place des chauffeurs proches ; null : pas de message.
  final String? message;

  /// Autour de quoi chercher les chauffeurs ; null : rien à chercher encore.
  final LatLng? pointChauffeurs;
}

/// Dans la zone : la carte suit le client. Hors zone, ou sans position après
/// le premier essai de localisation : Bamako, avec un message et ses
/// chauffeurs. Pendant le premier essai : ni message ni recherche (jamais un
/// message qui clignote au démarrage).
CarteAccueil carteAccueil(LatLng? position, {required bool positionEssayee}) {
  if (position != null && dansZoneDesservie(position)) {
    return CarteAccueil(position: position, pointChauffeurs: position);
  }
  if (position != null) {
    return const CarteAccueil(message: messageHorsZone, pointChauffeurs: centreBamako);
  }
  if (positionEssayee) {
    return const CarteAccueil(message: messagePositionInconnue, pointChauffeurs: centreBamako);
  }
  return const CarteAccueil();
}
