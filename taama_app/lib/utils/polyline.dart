// Décodage d'une polyline encodée (algorithme de Google, précision 5), telle
// que la renvoie le serveur pour le trajet chiffré (`itineraire` de POST
// /trajets/estimer/, produit par OSRM `geometries=polyline`).

import 'package:latlong2/latlong.dart';

/// Points de [encodee], ou null si elle est vide ou mal formée : jamais de
/// tracé à moitié lu, jamais de point inventé.
List<LatLng>? decoderPolyline(String? encodee) {
  if (encodee == null || encodee.isEmpty) return null;
  final points = <LatLng>[];
  var index = 0, lat = 0, lng = 0;

  // Une coordonnée : groupes de 5 bits (caractère - 63), le 6e bit dit si un
  // groupe suit ; le bit de poids faible porte le signe. Null si tronquée.
  int? lireValeur() {
    var resultat = 0, decalage = 0;
    while (true) {
      if (index >= encodee.length || decalage > 30) return null;
      final octet = encodee.codeUnitAt(index++) - 63;
      if (octet < 0 || octet > 63) return null;
      resultat |= (octet & 0x1f) << decalage;
      decalage += 5;
      if (octet < 0x20) break;
    }
    return (resultat & 1) != 0 ? ~(resultat >> 1) : resultat >> 1;
  }

  while (index < encodee.length) {
    final dLat = lireValeur();
    final dLng = lireValeur();
    if (dLat == null || dLng == null) return null;
    lat += dLat;
    lng += dLng;
    final point = (lat / 1e5, lng / 1e5);
    if (point.$1.abs() > 90 || point.$2.abs() > 180) return null;
    points.add(LatLng(point.$1, point.$2));
  }
  return points.length < 2 ? null : points;
}
