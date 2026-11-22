// Écran de recherche à deux champs : départ (« Ma position » par défaut) et
// destination, curseur sur la destination, inversion ; lieux, carte et « Ma
// position » remplissent le champ actif. Mode arrêt : un seul champ.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taama_app/screens/recherche_screen.dart';
import 'package:taama_app/services/recherche_lieux.dart';

final _depart = find.byKey(const ValueKey('champ-depart'));
final _destination = find.byKey(const ValueKey('champ-destination'));

TextField _champ(WidgetTester t, Finder f) => t.widget<TextField>(f);

DestinationChoisie _lieu(String nom) => DestinationChoisie(nom, lat: 12.64, lng: -8.0);

Future<List<Object?>> _ouvrir(WidgetTester t, {Widget ecran = const EcranRecherche()}) async {
  await t.binding.setSurfaceSize(const Size(420, 900));
  addTearDown(() => t.binding.setSurfaceSize(null));
  final resultats = <Object?>[];
  await t.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          resultats.add(await Navigator.push<Object>(context, MaterialPageRoute(builder: (_) => ecran)));
        },
        child: const Text('ouvrir'),
      ),
    ),
  ));
  await t.tap(find.text('ouvrir'));
  await t.pumpAndSettle();
  return resultats;
}

Future<void> _choisirSuggestion(WidgetTester t, Finder champ, String saisie, String lieu) async {
  await t.tap(champ);
  await t.pump();
  await t.enterText(champ, saisie);
  await t.pump();
  await t.tap(find.text(lieu));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('le curseur s’ouvre sur la destination, départ « Ma position »', (t) async {
    await _ouvrir(t);

    expect(_champ(t, _destination).focusNode!.hasFocus, isTrue);
    expect(_champ(t, _depart).focusNode!.hasFocus, isFalse);
    expect(_champ(t, _depart).controller!.text, isEmpty);
    expect(_champ(t, _depart).decoration!.hintText, 'Ma position');
    expect(_champ(t, _destination).decoration!.hintText, 'Où vas-tu ?');
  });

  testWidgets('destination choisie : le trajet part de « Ma position »', (t) async {
    final resultats = await _ouvrir(t);

    await _choisirSuggestion(t, _destination, 'badala', 'Badalabougou');

    final trajet = resultats.single as TrajetChoisi;
    expect(trajet.depart.estMaPosition, isTrue);
    expect(trajet.destination.lieu?.nom, 'Badalabougou');
    expect(trajet.destination.lieu?.lat, isNotNull);
  });

  testWidgets('départ choisi d’abord : le curseur passe à la destination', (t) async {
    final resultats = await _ouvrir(t);

    await _choisirSuggestion(t, _depart, 'badala', 'Badalabougou');

    expect(resultats, isEmpty);
    expect(_champ(t, _destination).focusNode!.hasFocus, isTrue);
    expect(_champ(t, _depart).controller!.text, 'Badalabougou');

    await _choisirSuggestion(t, _destination, 'Kinzambougou', 'Quinzambougou');

    final trajet = resultats.single as TrajetChoisi;
    expect(trajet.depart.estMaPosition, isFalse);
    expect(trajet.depart.lieu?.nom, 'Badalabougou');
    expect(trajet.depart.lieu?.lat, isNotNull);
    expect(trajet.destination.lieu?.nom, 'Quinzambougou');
  });

  testWidgets('un lieu populaire remplit le champ actif', (t) async {
    final resultats = await _ouvrir(t);

    await t.tap(_depart);
    await t.pump();
    await t.tap(find.text('Grand Marché'));
    await t.pumpAndSettle();

    expect(resultats, isEmpty);
    expect(_champ(t, _depart).controller!.text, 'Grand Marché');
    expect(_champ(t, _destination).controller!.text, isEmpty);
  });

  testWidgets('inverser échange les deux champs', (t) async {
    final resultats = await _ouvrir(t);
    await t.tap(_depart);
    await t.pump();
    await t.tap(find.text('Grand Marché'));
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('inverser-trajet')));
    await t.pump();

    expect(_champ(t, _depart).controller!.text, isEmpty);
    expect(_champ(t, _destination).controller!.text, 'Grand Marché');

    await _choisirSuggestion(t, _depart, 'badala', 'Badalabougou');

    final trajet = resultats.single as TrajetChoisi;
    expect(trajet.depart.lieu?.nom, 'Badalabougou');
    expect(trajet.destination.lieu?.nom, 'Grand Marché');
  });

  testWidgets('inverser un trajet depuis « Ma position » : elle passe en destination', (t) async {
    await _ouvrir(
      t,
      ecran: EcranRecherche(trajetInitial: TrajetChoisi(destination: PointTrajet.lieu(_lieu('ACI 2000')))),
    );

    await t.tap(find.byKey(const ValueKey('inverser-trajet')));
    await t.pump();

    expect(_champ(t, _depart).controller!.text, 'ACI 2000');
    expect(_champ(t, _destination).controller!.text, isEmpty);
    expect(_champ(t, _destination).decoration!.hintText, 'Ma position');
  });

  testWidgets('« Ma position » remet le départ sur le téléphone', (t) async {
    final resultats = await _ouvrir(
      t,
      ecran: EcranRecherche(
        trajetInitial: TrajetChoisi(
          depart: PointTrajet.lieu(_lieu('Hippodrome')),
          destination: PointTrajet.lieu(_lieu('ACI 2000')),
        ),
        champInitial: ChampTrajet.depart,
      ),
    );
    expect(_champ(t, _depart).focusNode!.hasFocus, isTrue);

    // Le texte du lieu choisi est sélectionné : on efface pour voir la liste.
    await t.enterText(_depart, '');
    await t.pump();
    await t.tap(find.text('Ma position'));
    await t.pumpAndSettle();

    final trajet = resultats.single as TrajetChoisi;
    expect(trajet.depart.estMaPosition, isTrue);
    expect(trajet.destination.lieu?.nom, 'ACI 2000');
  });

  testWidgets('« Ma position » n’est pas proposée quand un bout l’est déjà', (t) async {
    await _ouvrir(t);
    expect(find.text('Là où tu es maintenant'), findsNothing);
  });

  testWidgets('départ effacé et laissé vide : c’est « Ma position »', (t) async {
    final resultats = await _ouvrir(t);
    await t.tap(_depart);
    await t.pump();
    await t.enterText(_depart, 'xyz');
    await t.pump();
    await t.enterText(_depart, '');
    await t.pump();

    await _choisirSuggestion(t, _destination, 'badala', 'Badalabougou');

    final trajet = resultats.single as TrajetChoisi;
    expect(trajet.depart.estMaPosition, isTrue);
  });

  testWidgets('départ à moitié tapé : rien ne part avant de le choisir', (t) async {
    final resultats = await _ouvrir(t);
    await t.tap(_depart);
    await t.pump();
    await t.enterText(_depart, 'xyz');
    await t.pump();

    await _choisirSuggestion(t, _destination, 'badala', 'Badalabougou');

    expect(resultats, isEmpty);
    expect(_champ(t, _depart).focusNode!.hasFocus, isTrue);
  });

  testWidgets('choisir le départ sur la carte', (t) async {
    final resultats = await _ouvrir(t);
    await t.tap(_depart);
    await t.pump();

    await t.tap(find.text('Choisir sur la carte'));
    await t.pump();
    await t.pump(const Duration(seconds: 1));

    expect(find.text('D’où pars-tu ?'), findsWidgets);
    expect(find.text('Confirmer le départ'), findsOneWidget);
    expect(resultats, isEmpty);
  });

  testWidgets('arrêt : un seul champ, renvoie le lieu', (t) async {
    final resultats = await _ouvrir(t, ecran: const EcranRecherche.unLieu());

    expect(find.byType(TextField), findsOneWidget);
    expect(find.byKey(const ValueKey('inverser-trajet')), findsNothing);
    expect(_champ(t, _destination).decoration!.hintText, 'Ajouter un arrêt');

    await _choisirSuggestion(t, _destination, 'badala', 'Badalabougou');

    final lieu = resultats.single as DestinationChoisie;
    expect(lieu.nom, 'Badalabougou');
    expect(lieu.lat, isNotNull);
  });

  test('trajet inversé, et le GPS seulement pour « Ma position »', () {
    final trajet = TrajetChoisi(destination: PointTrajet.lieu(_lieu('ACI 2000')));
    expect(trajet.utiliseLeGps, isTrue);

    final inverse = trajet.inverse();
    expect(inverse.depart.lieu?.nom, 'ACI 2000');
    expect(inverse.destination.estMaPosition, isTrue);

    final sansGps = TrajetChoisi(
      depart: PointTrajet.lieu(_lieu('Hippodrome')),
      destination: PointTrajet.lieu(_lieu('ACI 2000')),
    );
    expect(sansGps.utiliseLeGps, isFalse);
    expect(sansGps.depart.libelle, 'Hippodrome');
    expect(const PointTrajet.maPosition().libelle, 'Ma position');
  });
}
