// Suivi de position du chauffeur : service au premier plan dès qu'il est en
// ligne, une seule configuration (geolocator n'ouvre qu'un flux GPS par app),
// jamais de position périmée, polling suspendu hors de l'écran.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:taama_conducteur/services/api_service.dart';
import 'package:taama_conducteur/services/geometrie_itineraire.dart';
import 'package:taama_conducteur/services/location_service.dart';
import 'package:taama_conducteur/services/polling_premier_plan.dart';

bool _envoyer({
  int age = 0,
  int? depuis = 20,
  double? metres = 0,
  double metresMin = 25,
}) =>
    LocationService.doitEnvoyerPosition(
      ageMesure: Duration(seconds: age),
      depuisDernierEnvoi: depuis == null ? null : Duration(seconds: depuis),
      metresParcourus: metres,
      metresMin: metresMin,
    );

String _lire(String chemin) => File(chemin).readAsStringSync();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('envoyerEtNoter', () {
    tearDown(() => LocationService.envoyerPosition = ApiService.envoyerPositionChauffeur);

    test('accepte par le serveur : l heure est notee', () async {
      LocationService.envoyerPosition = ({required lat, required lng}) async {};
      final service = LocationService();
      expect(service.dernierSuccesEnvoi, isNull);

      await service.envoyerEtNoter(12.64, -8.0);

      expect(service.dernierSuccesEnvoi, isNotNull);
    });

    test('echec reseau : rien n est note, le chauffeur sera averti', () async {
      // Sans ca, une coupure passerait pour un envoi reussi et l app
      // continuerait d afficher « en ligne » sans que personne ne le voie.
      LocationService.envoyerPosition = ({required lat, required lng}) async {
        throw Exception('reseau coupe');
      };
      final service = LocationService();

      await service.envoyerEtNoter(12.64, -8.0);

      expect(service.dernierSuccesEnvoi, isNull);
    });

    test('une reussite puis un echec : l heure reste celle de la reussite', () async {
      var echoue = false;
      LocationService.envoyerPosition = ({required lat, required lng}) async {
        if (echoue) throw Exception('reseau coupe');
      };
      final service = LocationService();
      await service.envoyerEtNoter(12.64, -8.0);
      final reussite = service.dernierSuccesEnvoi;

      echoue = true;
      await service.envoyerEtNoter(12.65, -8.01);

      expect(service.dernierSuccesEnvoi, reussite);
    });
  });

  group('positionPerdue', () {
    final maintenant = DateTime(2026, 11, 30, 14, 0, 0);
    bool perdue({bool enLigne = true, int? succesIlYa, int? enLigneIlYa = 300}) =>
        LocationService.positionPerdue(
          enLigne: enLigne,
          dernierSucces: succesIlYa == null ? null : maintenant.subtract(Duration(seconds: succesIlYa)),
          enLigneDepuis: enLigneIlYa == null ? null : maintenant.subtract(Duration(seconds: enLigneIlYa)),
          maintenant: maintenant,
        );

    test('hors ligne : jamais d’alerte', () {
      expect(perdue(enLigne: false, succesIlYa: 600), isFalse);
    });

    test('position acceptée à l’instant, ou il y a 44 s : rien à signaler', () {
      expect(perdue(succesIlYa: 0), isFalse);
      expect(perdue(succesIlYa: 44), isFalse);
    });

    test('plus rien d’accepté depuis plus de 45 s : le serveur ne le voit plus', () {
      // La fenêtre du serveur (FENETRE_FRAICHEUR_POSITION_SECONDES) : au-delà,
      // il n’est plus proposé aux clients.
      expect(perdue(succesIlYa: 46), isTrue);
      expect(perdue(succesIlYa: 600), isTrue);
    });

    test('vient de passer en ligne, rien encore envoyé : on laisse le temps', () {
      expect(perdue(succesIlYa: null, enLigneIlYa: 10), isFalse);
      expect(perdue(succesIlYa: null, enLigneIlYa: 44), isFalse);
    });

    test('en ligne depuis une minute sans rien envoyer : alerte', () {
      expect(perdue(succesIlYa: null, enLigneIlYa: 61), isTrue);
    });

    test('rien de connu : pas d’alerte au démarrage', () {
      expect(perdue(succesIlYa: null, enLigneIlYa: null), isFalse);
    });

    test('un envoi réussi prime sur l’heure de passage en ligne', () {
      // En ligne depuis 10 min, mais une position acceptée il y a 5 s.
      expect(perdue(succesIlYa: 5, enLigneIlYa: 600), isFalse);
    });

    test('la fenêtre est bien celle du serveur', () {
      expect(LocationService.fenetreFraicheurServeur, const Duration(seconds: 45));
    });
  });

  group('doitEnvoyerPosition', () {
    test('premier envoi : oui', () {
      expect(_envoyer(depuis: null, metres: null), isTrue);
    });
    test('immobile : un envoi toutes les 15 s, pas plus', () {
      expect(_envoyer(depuis: 14), isFalse);
      expect(_envoyer(depuis: 15), isTrue);
    });
    test('déplacement de 25 m : tout de suite, mais au plus un envoi par 4 s', () {
      expect(_envoyer(depuis: 5, metres: 24.9), isFalse);
      expect(_envoyer(depuis: 5, metres: 25), isTrue);
      expect(_envoyer(depuis: 3, metres: 500), isFalse);
    });
    test('mesure de plus de 30 s : plus rien, même après 15 s ou un grand écart', () {
      expect(_envoyer(age: 30, depuis: 60), isTrue);
      expect(_envoyer(age: 31, depuis: 60), isFalse);
      expect(_envoyer(age: 31, depuis: null, metres: null), isFalse);
      expect(_envoyer(age: 31, depuis: 60, metres: 5000), isFalse);
    });
    test('seuil de déplacement propre au canal de course', () {
      expect(_envoyer(depuis: 5, metres: 10, metresMin: 10), isTrue);
      expect(_envoyer(depuis: 5, metres: 9, metresMin: 10), isFalse);
    });
  });

  group('canal de course', () {
    Position mesure({double precision = 8, double vitesse = 10, double cap = 90}) => Position(
          latitude: 12.6392,
          longitude: -8.0029,
          timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          accuracy: precision,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: cap,
          headingAccuracy: 0,
          speed: vitesse,
          speedAccuracy: 0,
        );

    test('mesure à plus de 50 m : gardée pour plus tard, sauf si rien n’est parti depuis 15 s', () {
      expect(LocationService.mesureAssezPrecise(50, const Duration(seconds: 5)), isTrue);
      expect(LocationService.mesureAssezPrecise(51, const Duration(seconds: 5)), isFalse);
      expect(LocationService.mesureAssezPrecise(120, const Duration(seconds: 15)), isTrue);
      expect(LocationService.mesureAssezPrecise(120, null), isTrue);
    });

    test('message : précision, cap, vitesse et heure de la mesure', () {
      expect(LocationService.messagePosition(mesure()), {
        'lat': 12.6392,
        'lng': -8.0029,
        'precision': 8.0,
        'cap': 90.0,
        'vitesse': 10.0,
        't': 1700000000000,
      });
    });

    test('à l’arrêt, pas de cap (le GPS renvoie souvent 0)', () {
      expect(LocationService.messagePosition(mesure(vitesse: 0.5)).containsKey('cap'), isFalse);
    });

    test('un seul canal par course, oublié une fois arrêté', () {
      final accueil = LocationService.pourCourse('41');
      expect(identical(LocationService.pourCourse('41'), accueil), isTrue);
      expect(LocationService.coursesSuivies, contains('41'));
      accueil.arreter();
      expect(LocationService.coursesSuivies, isNot(contains('41')));
      expect(identical(LocationService.pourCourse('41'), accueil), isFalse);
      LocationService.pourCourse('41').arreter();
    });

    test('aucun canal connecté : l’envoi HTTP « en ligne » continue', () {
      expect(LocationService.canalDeCourseConnecte, isFalse);
    });
  });

  group('écart à l’itinéraire', () {
    // Ligne droite de ~1,1 km vers le nord, sans point intermédiaire.
    const trace = [LatLng(12.6392, -8.0029), LatLng(12.6492, -8.0029)];

    test('mesuré aux segments : au milieu d’une longue ligne droite, sur la route', () {
      expect(distanceAuTrace(const LatLng(12.6442, -8.0029), trace), lessThan(1));
      expect(mesureHorsTrace(const LatLng(12.6442, -8.0029), 5, trace), isFalse);
    });

    test('à ~110 m de la route : hors du tracé', () {
      expect(distanceAuTrace(const LatLng(12.6442, -8.0019), trace), closeTo(109, 2));
      expect(mesureHorsTrace(const LatLng(12.6442, -8.0019), 5, trace), isTrue);
    });

    test('mesure imprécise ou sans tracé : jamais un recalcul', () {
      expect(mesureHorsTrace(const LatLng(12.6442, -8.0019), 31, trace), isFalse);
      expect(mesureHorsTrace(const LatLng(12.6442, -8.0019), 5, const []), isFalse);
    });
  });

  group('réglages Android', () {
    final json = LocationService.parametresPositionAndroid().toJson();
    final notification = json['foregroundNotificationConfig'] as Map<String, dynamic>;

    test('une vraie mesure toutes les 5 s, même à l’arrêt', () {
      expect(json['distanceFilter'], 0);
      expect(json['timeInterval'], 5000);
    });

    test('service au premier plan, notification non balayable', () {
      expect(notification['notificationTitle'], isNotEmpty);
      expect(notification['setOngoing'], isTrue);
      expect(notification['enableWakeLock'], isTrue);
    });

    test('icône conservée en release : référencée par l’icône de l’app', () {
      final icone = notification['notificationIcon'] as Map<String, dynamic>;
      expect(icone['defType'], 'drawable');
      expect(icone['name'], 'ic_launcher_foreground');
      expect(File('android/app/src/main/res/drawable-xxhdpi/ic_launcher_foreground.png').existsSync(), isTrue);
      expect(
        _lire('android/app/src/main/res/mipmap-anydpi-v26/launcher_icon.xml'),
        contains('@drawable/ic_launcher_foreground'),
      );
    });

    test('une seule configuration dans toute l’app', () {
      final fichiers = Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'));
      final avecService = fichiers
          .where((f) => f.readAsStringSync().contains('ForegroundNotificationConfig('))
          .map((f) => f.uri.pathSegments.last)
          .toList();
      expect(avecService, ['location_service.dart']);
      expect(_lire('lib/screens/navigation_screen.dart'), contains('LocationService.parametresPositionAndroid()'));
    });

    test('jamais « Toujours » : autorisation « pendant l’utilisation » seulement', () {
      expect(_lire('android/app/src/main/AndroidManifest.xml'), isNot(contains('android.permission.ACCESS_BACKGROUND_LOCATION"')));
      expect(_lire('lib/services/location_service.dart'), isNot(contains('LocationPermission.always')));
    });
  });

  group('appVisible', () {
    final binding = TestWidgetsFlutterBinding.instance;
    tearDown(() => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

    test('à l’écran : oui ; en arrière-plan : non', () {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(appVisible(), isTrue);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(appVisible(), isTrue);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      expect(appVisible(), isFalse);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(appVisible(), isFalse);
    });
  });

  group('PollingPremierPlan', () {
    PollingPremierPlan polling(void Function() appel) => PollingPremierPlan(
          intervalle: const Duration(seconds: 5),
          action: () async => appel(),
        );

    testWidgets('tourne à l’écran, s’arrête en arrière-plan', (t) async {
      var appels = 0;
      final p = polling(() => appels++)..demarrer();
      await t.pump(const Duration(seconds: 11));
      expect(appels, 2);

      p.suspendre();
      await t.pump(const Duration(minutes: 5));
      expect(appels, 2);
    });

    testWidgets('au retour : action immédiate, puis reprise', (t) async {
      var appels = 0;
      final p = polling(() => appels++)..demarrer();
      p.suspendre();

      p.reprendre();
      expect(appels, 1);
      await t.pump(const Duration(seconds: 6));
      expect(appels, 2);
      p.suspendre();
    });

    testWidgets('deux reprises : jamais deux minuteries', (t) async {
      var appels = 0;
      final p = polling(() => appels++)..demarrer();
      p.suspendre();
      p.reprendre();
      p.reprendre();
      expect(appels, 1);
      await t.pump(const Duration(seconds: 6));
      expect(appels, 2);
      p.suspendre();
    });
  });

  test('l’accueil demande l’explication avant tout passage en ligne', () {
    final source = _lire('lib/screens/espace_chauffeur_screen.dart');
    final bascule = source.substring(source.indexOf('Future<void> _basculerDisponibilite'));
    expect(
      bascule.indexOf('_explicationPositionVue'),
      lessThan(bascule.indexOf('ApiService.changerDisponibilite')),
    );
    expect(source, isNot(contains('_serviceLocalisationGenerale.demarrerSuiviPositionEnLigne();\n      }\n    } on ApiException')));
  });
}
