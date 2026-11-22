// Décodage du tracé renvoyé par le serveur (polyline, précision 5).
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:taama_app/models/service_course.dart';
import 'package:taama_app/utils/polyline.dart';

void main() {
  test('exemple de référence de l’algorithme', () {
    final points = decoderPolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');

    expect(points, const [
      LatLng(38.5, -120.2),
      LatLng(40.7, -120.95),
      LatLng(43.252, -126.453),
    ]);
  });

  test('vide ou absente : aucun tracé', () {
    expect(decoderPolyline(null), isNull);
    expect(decoderPolyline(''), isNull);
  });

  test('tronquée ou mal formée : aucun tracé, jamais un morceau', () {
    expect(decoderPolyline('_p~iF~ps|U_ulL'), isNull);
    expect(decoderPolyline('_p~iF~ps|U_ulLnnqC_mqNvxq'), isNull);
    expect(decoderPolyline('_p~iF\n~ps|U'), isNull);
  });

  test('un seul point : pas un tracé', () {
    expect(decoderPolyline('_p~iF~ps|U'), isNull);
  });

  test('le service lit la durée et le tracé du trajet chiffré', () {
    final service = ServiceCourse.fromJson({
      'id': 2,
      'duree_minutes': 9,
      'itineraire': '_p~iF~ps|U_ulLnnqC',
    });
    expect(service.dureeMinutes, 9);
    expect(service.itineraire, '_p~iF~ps|U_ulLnnqC');

    final ancienServeur = ServiceCourse.fromJson({'id': 2});
    expect(ancienServeur.dureeMinutes, isNull);
    expect(ancienServeur.itineraire, isNull);
  });
}
