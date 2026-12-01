// Vérification du profil : la plaque et le véhicule partent bien au serveur,
// sous les noms qu'il attend (plaque_photo, vehicule_photo). Le serveur les
// accepte sans les exiger, pour les apps plus anciennes ; cette version-ci
// les envoie toujours.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:taama_conducteur/services/api_service.dart';

late Directory _dossier;

File _fichier(String nom) {
  final f = File('${_dossier.path}/$nom')..writeAsBytesSync(List.filled(64, 7));
  return f;
}

/// Soumet et rend le corps multipart reçu par le serveur.
Future<String> _soumettre({File? plaque, File? vehicule}) async {
  var corps = '';
  await http.runWithClient(() async {
    await ApiService.soumettreVerification(
      piece: _fichier('piece.jpg'),
      permis: _fichier('permis.jpg'),
      assurance: _fichier('assurance.jpg'),
      plaquePhoto: plaque,
      vehiculePhoto: vehicule,
    );
  }, () => MockClient((requete) async {
        corps = requete.body;
        return http.Response.bytes(utf8.encode('{}'), 200,
            headers: {'content-type': 'application/json'});
      }));
  return corps;
}

void main() {
  setUp(() => _dossier = Directory.systemTemp.createTempSync('taama_photos_test'));
  tearDown(() => _dossier.deleteSync(recursive: true));

  test('les deux photos partent sous les noms attendus par le serveur', () async {
    final corps = await _soumettre(
      plaque: _fichier('plaque.jpg'),
      vehicule: _fichier('vehicule.jpg'),
    );

    expect(corps, contains('name="plaque_photo"'));
    expect(corps, contains('name="vehicule_photo"'));
    // Les pièces existantes partent toujours.
    expect(corps, contains('name="piece"'));
    expect(corps, contains('name="permis"'));
  });

  test('aucune photo fournie : rien n’est envoyé pour ces champs', () async {
    // Le serveur ne les exige pas : l'envoi doit rester valide.
    final corps = await _soumettre();

    expect(corps, isNot(contains('plaque_photo')));
    expect(corps, isNot(contains('vehicule_photo')));
    expect(corps, contains('name="piece"'));
  });

  test('une seule des deux : seule celle-là part', () async {
    final corps = await _soumettre(plaque: _fichier('plaque.jpg'));

    expect(corps, contains('name="plaque_photo"'));
    expect(corps, isNot(contains('vehicule_photo')));
  });
}
