// lib/screens/gains_screen.dart
//
// « Gains des courses (hors livraisons) » : ce que le chauffeur a gagné
// avec ses courses (les livraisons viendront dans une prochaine version)
// aujourd'hui, cette semaine
// (jour par jour, du lundi au dimanche) et depuis le début, puis ses
// dernières courses avec le gain de chacune. Totaux calculés par le serveur
// (chauffeur/gains/) ; courses lues dans « Mes courses ». En espèces, le
// chauffeur garde tout le prix ; payée dans l'app, son montant après
// commission. Rien n'est inventé : une donnée absente n'est pas affichée.

import 'package:flutter/material.dart';

import '../models/course_historique.dart';
import '../models/gains_chauffeur.dart';
import '../services/api_service.dart';
import '../theme/couleurs_taama.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import 'mes_courses_page.dart';

enum PeriodeGains { aujourdhui, semaine, total }

class EcranGains extends StatefulWidget {
  const EcranGains({super.key, this.chargerGains, this.chargerCourses, this.maintenant});

  /// Remplaçables dans les tests ; par défaut, le serveur.
  final Future<GainsChauffeur?> Function()? chargerGains;
  final Future<List<CourseHistorique>> Function()? chargerCourses;
  final DateTime Function()? maintenant;

  @override
  State<EcranGains> createState() => _EcranGainsState();
}

class _EcranGainsState extends State<EcranGains> {
  PeriodeGains _periode = PeriodeGains.aujourdhui;
  GainsChauffeur? _gains;
  List<CourseHistorique> _courses = const [];
  bool _chargement = true;
  String? _erreur;

  /// Jour choisi dans le graphique (index 0 = lundi) ; null : aujourd'hui.
  int? _jourChoisi;

  DateTime get _maintenant => (widget.maintenant ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _charger();
  }

  static Future<GainsChauffeur?> _gainsDuServeur() async =>
      GainsChauffeur.depuisJson(await ApiService.mesGains());

  static Future<List<CourseHistorique>> _coursesDuServeur() async {
    final reponse = await ApiService.mesCourses();
    return [
      for (final brut in (reponse['courses'] as List?) ?? const [])
        if (CourseHistorique.depuisJson(brut) case final CourseHistorique c)
          if (c.terminee) c,
    ];
  }

  Future<void> _charger() async {
    setState(() {
      _chargement = _gains == null;
      _erreur = null;
    });
    try {
      final resultats = await Future.wait([
        (widget.chargerGains ?? _gainsDuServeur)(),
        (widget.chargerCourses ?? _coursesDuServeur)(),
      ]);
      if (!mounted) return;
      final gains = resultats[0] as GainsChauffeur?;
      setState(() {
        _gains = gains;
        _courses = resultats[1] as List<CourseHistorique>;
        _chargement = false;
        _erreur = gains == null ? 'Gains indisponibles pour le moment.' : null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _chargement = false;
        // Serveur pas encore à jour : la route n'existe pas.
        _erreur = e.statusCode == 404 ? 'Cet écran sera bientôt disponible.' : e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _chargement = false;
        _erreur = 'Vérifie ta connexion, puis réessaie.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gains = _gains;
    return Scaffold(
      backgroundColor: CouleursTaama.sable,
      appBar: AppBar(
        backgroundColor: CouleursTaama.sable,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: CouleursTaama.indigo,
        // Libellé complet : aucun chauffeur ne doit croire à un total
        // livraisons comprises.
        title: const Text.rich(
          TextSpan(children: [
            TextSpan(text: 'Gains des courses'),
            TextSpan(
              text: '\n(hors livraisons)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: CouleursTaama.grisTexte),
            ),
          ]),
          style: TextStyle(fontWeight: FontWeight.w800, height: 1.15),
        ),
      ),
      body: _chargement
          ? const Center(child: CircularProgressIndicator(color: CouleursTaama.terreCuite))
          : RefreshIndicator(
              color: CouleursTaama.terreCuite,
              onRefresh: _charger,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                children: [
                  if (gains == null)
                    _Erreur(texte: _erreur ?? 'Gains indisponibles pour le moment.', onReessayer: _charger)
                  else ...[
                    _SelecteurPeriode(periode: _periode, onChoix: (p) => setState(() => _periode = p)),
                    const SizedBox(height: 14),
                    _CarteMontant(periode: _periode, gains: gains),
                    const SizedBox(height: 14),
                    if (gains.jours.length == 7)
                      _GraphiqueSemaine(
                        gains: gains,
                        aujourdhui: _maintenant,
                        jourChoisi: _jourChoisi,
                        onChoix: (i) => setState(() => _jourChoisi = i),
                      ),
                    const SizedBox(height: 14),
                    _DernieresCourses(
                      courses: _courses.take(10).toList(),
                      maintenant: _maintenant,
                      onTout: () =>
                          Navigator.push(context, MaterialPageRoute(builder: (_) => const PageMesCourses())),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'En espèces, tu gardes tout le prix : Taama ne prélève rien. '
                      'Payée dans l’app, une course compte ce que tu reçois après commission. '
                      'Les promos des clients te sont remboursées à part par Taama. '
                      'Les livraisons ne sont pas encore comptées ici.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, height: 1.4, color: CouleursTaama.grisTexte),
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

// ─── Morceaux de l'écran ───

const List<BoxShadow> _ombre = [
  BoxShadow(color: CouleursTaama.ombreLegere, blurRadius: 14, offset: Offset(0, 4)),
];

BoxDecoration get _carte =>
    BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20), boxShadow: _ombre);

class _SelecteurPeriode extends StatelessWidget {
  const _SelecteurPeriode({required this.periode, required this.onChoix});

  final PeriodeGains periode;
  final ValueChanged<PeriodeGains> onChoix;

  static const _libelles = {
    PeriodeGains.aujourdhui: 'Aujourd’hui',
    PeriodeGains.semaine: 'Semaine',
    PeriodeGains.total: 'Total',
  };

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: CouleursTaama.indigo.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          for (final p in PeriodeGains.values)
            Expanded(
              child: Semantics(
                selected: p == periode,
                button: true,
                child: GestureDetector(
                  onTap: () => onChoix(p),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: p == periode ? Colors.white : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: p == periode ? _ombre : null,
                    ),
                    child: Text(
                      _libelles[p]!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: p == periode ? CouleursTaama.indigo : CouleursTaama.grisTexte,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Le montant de la période, en grand, sur un fond indigo dégradé.
class _CarteMontant extends StatelessWidget {
  const _CarteMontant({required this.periode, required this.gains});

  final PeriodeGains periode;
  final GainsChauffeur gains;

  @override
  Widget build(BuildContext context) {
    final (titre, t) = switch (periode) {
      PeriodeGains.aujourdhui => ('AUJOURD’HUI', gains.aujourdhui),
      PeriodeGains.semaine => ('CETTE SEMAINE', gains.semaine),
      PeriodeGains.total => ('DEPUIS LE DÉBUT', gains.total),
    };
    final moyenne = t.moyenne;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2B3F69), CouleursTaama.indigo],
        ),
        boxShadow: const [BoxShadow(color: Color(0x401C2B4A), blurRadius: 20, offset: Offset(0, 8))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            titre,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: Color(0xB3FFFFFF),
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              formaterFcfa(t.total),
              style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w900, color: Colors.white),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _Puce(icone: Icons.local_taxi_rounded, texte: '${t.courses} course${t.courses > 1 ? 's' : ''}'),
              if (moyenne != null)
                _Puce(icone: Icons.trending_up_rounded, texte: '${formaterFcfa(moyenne)} par course'),
            ],
          ),
          // Promos des clients : pas dans le montant encaissé, Taama les
          // rembourse à part.
          if (t.promosARecevoir > 0) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: CouleursTaama.or.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: CouleursTaama.or.withValues(alpha: 0.5)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.card_giftcard_rounded, size: 18, color: CouleursTaama.or),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Promos à recevoir de Taama :\u00a0${formaterFcfa(t.promosARecevoir)}',
                      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Puce extends StatelessWidget {
  const _Puce({required this.icone, required this.texte});

  final IconData icone;
  final String texte;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icone, size: 15, color: CouleursTaama.or),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              texte,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}

/// La semaine du lundi au dimanche : une barre par jour, aujourd'hui en
/// terre cuite. Toucher une barre affiche le montant de ce jour.
class _GraphiqueSemaine extends StatelessWidget {
  const _GraphiqueSemaine({
    required this.gains,
    required this.aujourdhui,
    required this.jourChoisi,
    required this.onChoix,
  });

  final GainsChauffeur gains;
  final DateTime aujourdhui;
  final int? jourChoisi;
  final ValueChanged<int> onChoix;

  static const _initiales = ['L', 'M', 'M', 'J', 'V', 'S', 'D'];
  static const _noms = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];
  static const double _hauteurMax = 120;

  bool _estAujourdhui(DateTime d) =>
      d.year == aujourdhui.year && d.month == aujourdhui.month && d.day == aujourdhui.day;

  @override
  Widget build(BuildContext context) {
    final jours = gains.jours;
    final indexAujourdhui = jours.indexWhere((j) => _estAujourdhui(j.date));
    final choisi = jourChoisi ?? (indexAujourdhui >= 0 ? indexAujourdhui : 0);
    final max = jours.map((j) => j.gains.total).fold<int>(0, (a, b) => a > b ? a : b);
    final jour = jours[choisi];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: _carte,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Cette semaine',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: CouleursTaama.indigo),
                ),
              ),
              Text(
                formaterFcfa(gains.semaine.total),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: CouleursTaama.indigo,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${_estAujourdhui(jour.date) ? 'Aujourd’hui' : _noms[choisi][0].toUpperCase() + _noms[choisi].substring(1)} : '
            '${formaterFcfa(jour.gains.total)} · ${jour.gains.courses} course${jour.gains.courses > 1 ? 's' : ''}',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: CouleursTaama.grisTexte),
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: _hauteurMax + 34,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: i == choisi,
                      label: '${_noms[i]} : ${formaterFcfa(jours[i].gains.total)}',
                      excludeSemantics: true,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChoix(i),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            // Les barres prennent la place que laissent les
                            // lettres des jours (grand texte compris).
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, place) => Align(
                                  alignment: Alignment.bottomCenter,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 300),
                                    curve: Curves.easeOutCubic,
                                    width: 22,
                                    // Jour sans course : un trait, jamais une barre vide.
                                    height: max == 0 || jours[i].gains.total == 0
                                        ? 4
                                        : 8 + (place.maxHeight - 8) * jours[i].gains.total / max,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(8),
                                      color: i == choisi
                                          ? CouleursTaama.terreCuite
                                          : _estAujourdhui(jours[i].date)
                                          ? CouleursTaama.terreCuite.withValues(alpha: 0.45)
                                          : CouleursTaama.indigo.withValues(alpha: 0.18),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _initiales[i],
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: i == choisi ? FontWeight.w900 : FontWeight.w700,
                                color: i == choisi ? CouleursTaama.terreCuite : CouleursTaama.grisTexte,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Les dernières courses terminées, avec le gain de chacune.
class _DernieresCourses extends StatelessWidget {
  const _DernieresCourses({required this.courses, required this.maintenant, required this.onTout});

  final List<CourseHistorique> courses;
  final DateTime maintenant;
  final VoidCallback onTout;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
      decoration: _carte,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Par course',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: CouleursTaama.indigo),
                ),
              ),
              TextButton(
                onPressed: onTout,
                style: TextButton.styleFrom(foregroundColor: CouleursTaama.terreCuite),
                child: const Text('Tout voir', style: TextStyle(fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          if (courses.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(0, 4, 8, 14),
              child: Text(
                'Aucune course terminée pour l’instant.',
                style: TextStyle(fontSize: 13, color: CouleursTaama.grisTexte),
              ),
            )
          else
            for (final (i, c) in courses.indexed) ...[
              if (i > 0) const Divider(height: 1, color: Color(0x14101828)),
              _LigneCourse(course: c, maintenant: maintenant),
            ],
        ],
      ),
    );
  }
}

class _LigneCourse extends StatelessWidget {
  const _LigneCourse({required this.course, required this.maintenant});

  final CourseHistorique course;
  final DateTime maintenant;

  @override
  Widget build(BuildContext context) {
    final gain = course.payeeDansLApp ? (course.montantChauffeur ?? course.prix) : course.prix;
    final lieu = course.quartierDestination ?? course.destination;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 8, 10),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: CouleursTaama.terreCuite.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.flag_rounded, size: 19, color: CouleursTaama.terreCuite),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  lieu,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: CouleursTaama.indigo,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${libelleJour(course.moment, maintenant: maintenant)} · ${heureMinute(course.moment)}',
                  style: const TextStyle(fontSize: 12.5, color: CouleursTaama.grisTexte),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (gain != null)
                Text(
                  formaterFcfa(gain),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                    color: CouleursTaama.indigo,
                  ),
                ),
              Text(
                course.payeeDansLApp ? 'payée dans l’app' : 'espèces',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: CouleursTaama.grisTexte,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Erreur extends StatelessWidget {
  const _Erreur({required this.texte, required this.onReessayer});

  final String texte;
  final Future<void> Function() onReessayer;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 40),
      padding: const EdgeInsets.all(20),
      decoration: _carte,
      child: Column(
        children: [
          const Icon(Icons.bar_chart_rounded, size: 40, color: CouleursTaama.grisTexte),
          const SizedBox(height: 10),
          Text(
            texte,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: CouleursTaama.indigo),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onReessayer,
            style: FilledButton.styleFrom(backgroundColor: CouleursTaama.terreCuite),
            child: const Text('Réessayer'),
          ),
        ],
      ),
    );
  }
}
