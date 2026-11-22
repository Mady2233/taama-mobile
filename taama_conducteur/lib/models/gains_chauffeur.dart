// lib/models/gains_chauffeur.dart
//
// « Mes gains » (GET chauffeur/gains/) : aujourd'hui, la semaine du lundi au
// dimanche jour par jour, et le total depuis le début, calculés par le
// serveur. Champ absent ou illisible : 0, jamais « null » à l'écran.

/// Courses terminées d'une période et ce qu'elles ont rapporté.
class TotalGains {
  const TotalGains({required this.courses, required this.total, this.promosARecevoir = 0});

  final int courses;

  /// Ce que le chauffeur a encaissé (promos déduites).
  final int total;

  /// Promos de ces courses que Taama doit encore lui rembourser ; 0 avec un
  /// serveur d'avant ce champ.
  final int promosARecevoir;

  /// Gain moyen par course, arrondi ; null sans course.
  int? get moyenne => courses == 0 ? null : (total / courses).round();

  static TotalGains depuisJson(Object? brut) {
    if (brut is! Map) return const TotalGains(courses: 0, total: 0);
    int entier(Object? v) => v is num ? v.toInt() : 0;
    return TotalGains(
      courses: entier(brut['courses']),
      total: entier(brut['total']),
      promosARecevoir: entier(brut['promos_a_recevoir']),
    );
  }
}

/// Un jour de la semaine en cours.
class JourGains {
  const JourGains({required this.date, required this.gains});

  final DateTime date;
  final TotalGains gains;
}

class GainsChauffeur {
  const GainsChauffeur({
    required this.aujourdhui,
    required this.semaine,
    required this.total,
    required this.jours,
  });

  final TotalGains aujourdhui;
  final TotalGains semaine;
  final TotalGains total;

  /// Du lundi au dimanche (7 jours), même les jours sans course.
  final List<JourGains> jours;

  /// Null si la réponse n'est pas exploitable.
  static GainsChauffeur? depuisJson(Object? brut) {
    if (brut is! Map) return null;
    final semaine = brut['semaine'];
    final jours = <JourGains>[
      if (semaine is Map && semaine['jours'] is List)
        for (final j in semaine['jours'] as List)
          if (j is Map)
            if (DateTime.tryParse(j['date']?.toString() ?? '') case final DateTime date)
              JourGains(date: date, gains: TotalGains.depuisJson(j)),
    ];
    return GainsChauffeur(
      aujourdhui: TotalGains.depuisJson(brut['aujourdhui']),
      semaine: TotalGains.depuisJson(semaine),
      total: TotalGains.depuisJson(brut['total']),
      jours: jours,
    );
  }
}
