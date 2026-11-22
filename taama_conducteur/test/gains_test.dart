// « Mes gains » : lecture de chauffeur/gains/, montants des trois périodes,
// graphique de la semaine, gain de chaque course (espèces : le prix ; payée
// dans l'app : le montant chauffeur), serveur pas encore à jour (404).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taama_conducteur/models/course_historique.dart';
import 'package:taama_conducteur/models/gains_chauffeur.dart';
import 'package:taama_conducteur/screens/gains_screen.dart';
import 'package:taama_conducteur/services/api_service.dart';
import 'package:taama_conducteur/utils/format.dart';

final _mercredi = DateTime(2026, 11, 18, 18);

Map<String, dynamic> _reponse() => {
      'aujourdhui': {'date': '2026-11-18', 'courses': 3, 'total': 4500, 'promos_a_recevoir': 300},
      'semaine': {
        'debut': '2026-11-16',
        'courses': 7,
        'total': 9800,
        'promos_a_recevoir': 800,
        'jours': [
          for (final (i, total) in [2000, 3300, 4500, 0, 0, 0, 0].indexed)
            {'date': '2026-11-${16 + i}', 'courses': total == 0 ? 0 : 2 + (i == 2 ? 1 : 0), 'total': total},
        ],
      },
      'total': {'courses': 120, 'total': 186000},
    };

CourseHistorique _course(int id, {required int prix, String mode = 'especes', int? montantChauffeur}) =>
    CourseHistorique.depuisJson({
      'id': id,
      'statut': 'termine',
      'cree_le': '2026-11-18T14:32:00',
      'destination': 'Grand Marché',
      'prix': prix,
      'mode_paiement': mode,
      'montant_chauffeur': montantChauffeur,
    })!;

void main() {
  group('GainsChauffeur.depuisJson', () {
    test('lit les trois périodes et les sept jours', () {
      final g = GainsChauffeur.depuisJson(_reponse())!;
      expect((g.aujourdhui.courses, g.aujourdhui.total), (3, 4500));
      expect((g.semaine.courses, g.semaine.total), (7, 9800));
      expect((g.total.courses, g.total.total), (120, 186000));
      expect(g.jours.map((j) => j.gains.total), [2000, 3300, 4500, 0, 0, 0, 0]);
      expect(g.jours.first.date, DateTime(2026, 11, 16));
    });

    test('promos à recevoir : lues, 0 avec un serveur d’avant ce champ', () {
      final g = GainsChauffeur.depuisJson(_reponse())!;
      expect((g.aujourdhui.promosARecevoir, g.semaine.promosARecevoir, g.total.promosARecevoir), (300, 800, 0));
    });

    test('moyenne par course : arrondie, rien sans course', () {
      expect(const TotalGains(courses: 3, total: 1000).moyenne, 333);
      expect(const TotalGains(courses: 0, total: 0).moyenne, isNull);
    });

    test('champs absents ou illisibles : 0, réponse non exploitable : null', () {
      final g = GainsChauffeur.depuisJson({'aujourdhui': 'x'})!;
      expect((g.aujourdhui.total, g.semaine.total), (0, 0));
      expect(g.jours, isEmpty);
      expect(GainsChauffeur.depuisJson('x'), isNull);
    });
  });

  group('écran', () {
    Future<void> afficher(
      WidgetTester tester, {
      Future<GainsChauffeur?> Function()? gains,
      List<CourseHistorique> courses = const [],
      double echelle = 1.0,
    }) async {
      tester.view.physicalSize = const Size(360, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        builder: (context, enfant) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(echelle)),
          child: enfant!,
        ),
        home: EcranGains(
          chargerGains: gains ?? () async => GainsChauffeur.depuisJson(_reponse()),
          chargerCourses: () async => courses,
          maintenant: () => _mercredi,
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('aujourd’hui par défaut, puis semaine et total', (tester) async {
      await afficher(tester);
      expect(find.text('AUJOURD’HUI'), findsOneWidget);
      expect(find.text('4 500 F'), findsWidgets);
      expect(find.text('3 courses'), findsOneWidget);
      expect(find.text('1 500 F par course'), findsOneWidget);

      await tester.tap(find.text('Semaine'));
      await tester.pumpAndSettle();
      expect(find.text('CETTE SEMAINE'), findsOneWidget);
      expect(find.text('7 courses'), findsOneWidget);

      await tester.tap(find.text('Total'));
      await tester.pumpAndSettle();
      expect(find.text('DEPUIS LE DÉBUT'), findsOneWidget);
      expect(find.text('186 000 F'), findsOneWidget);
      expect(find.text('120 courses'), findsOneWidget);
    });

    testWidgets('titre « hors livraisons », promos à recevoir à part du montant encaissé', (tester) async {
      await afficher(tester);
      expect(find.textContaining('Gains des courses', findRichText: true), findsOneWidget);
      expect(find.textContaining('(hors livraisons)', findRichText: true), findsOneWidget);
      expect(find.text('Promos à recevoir de Taama :\u00a0${formaterFcfa(300)}'), findsOneWidget);
      await tester.tap(find.text('Semaine'));
      await tester.pumpAndSettle();
      expect(find.text('Promos à recevoir de Taama :\u00a0${formaterFcfa(800)}'), findsOneWidget);
      await tester.tap(find.text('Total'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Promos à recevoir'), findsNothing, reason: 'rien à recevoir : pas de ligne');
    });

    testWidgets('graphique : aujourd’hui choisi d’avance, toucher un jour montre son montant', (tester) async {
      await afficher(tester);
      expect(find.textContaining('Aujourd’hui : 4 500 F'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('lundi : 2 000 F'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Lundi : 2 000 F · 2 courses'), findsOneWidget);
    });

    testWidgets('par course : espèces = le prix, payée dans l’app = montant chauffeur', (tester) async {
      await afficher(tester, courses: [
        _course(1, prix: 1500),
        _course(2, prix: 1650, mode: 'portefeuille', montantChauffeur: 1485),
      ]);
      expect(find.text('1 500 F'), findsOneWidget);
      expect(find.text('espèces'), findsOneWidget);
      expect(find.text('1 485 F'), findsOneWidget);
      expect(find.text('1 650 F'), findsNothing, reason: 'jamais le prix brut d’une course payée dans l’app');
      expect(find.text('payée dans l’app'), findsOneWidget);
    });

    testWidgets('serveur pas encore à jour (404) : message clair, bouton réessayer', (tester) async {
      await afficher(tester, gains: () async => throw ApiException(404, 'Not found'));
      expect(find.text('Cet écran sera bientôt disponible.'), findsOneWidget);
      expect(find.text('Réessayer'), findsOneWidget);
    });

    testWidgets('texte à 130 % : rien ne déborde', (tester) async {
      await afficher(tester, courses: [_course(1, prix: 12500)], echelle: 1.3);
      expect(tester.takeException(), isNull);
    });
  });
}
