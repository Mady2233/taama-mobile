/// Modèle mappé sur la réponse JSON de POST /trajets/estimer/ — un service
/// (TypeService côté backend) avec sa disponibilité/prix pour un trajet
/// donné (dépendants du point de départ envoyé).
class ServiceCourse {
  final int id;
  final String nom;
  final String description;
  final String typeVehicule;
  final bool necessiteClimatisation;
  final bool disponible;
  final int? prix;
  final int? etaMinutes;
  final int placesMax;
  final int conducteursProches;
  final double? distanceKm;
  // Devis figé côté serveur (Devis.id, backend) — à reposter tel quel comme
  // `devis_id` sur /trajets/demandes/creer/, avec ce même `id` en
  // `type_service`. Null quand le service est indisponible (rien à
  // consommer, voir estimer_course, views.py).
  final int? devisId;
  final Map<String, dynamic>? detail;

  /// Durée (minutes) et tracé (polyline, précision 5) de la route qui a
  /// servi au prix, du même appel OSRM côté serveur ; null s'ils sont
  /// inconnus (OSRM indisponible, serveur plus ancien) : jamais remplacés par
  /// un autre calcul.
  final int? dureeMinutes;
  final String? itineraire;

  /// Ce que le client peut offrir pour ce devis (limites du serveur). Null si
  /// la négociation est coupée ou impossible : la course est au prix du devis.
  final OffreLimites? offre;

  const ServiceCourse({
    required this.id,
    required this.nom,
    required this.description,
    required this.typeVehicule,
    required this.necessiteClimatisation,
    required this.disponible,
    required this.prix,
    required this.etaMinutes,
    required this.placesMax,
    required this.conducteursProches,
    this.distanceKm,
    this.devisId,
    this.detail,
    this.dureeMinutes,
    this.itineraire,
    this.offre,
  });

  /// Parse défensif : un champ manquant ou mal typé retombe sur une valeur
  /// par défaut plutôt que de faire planter le parsing — la réponse backend
  /// peut évoluer (nouveau champ, champ renommé) sans casser une app pas
  /// encore mise à jour.
  factory ServiceCourse.fromJson(Map<String, dynamic> json) {
    // id : jamais de défaut silencieux — un id invalide/manquant/<=0 serait
    // reposté tel quel comme `type_service` à la création de la demande
    // (fichier 4), donc une valeur bidon (0) créerait une demande avec un
    // mauvais service plutôt que d'échouer visiblement ici.
    final idBrut = json['id'];
    final id = idBrut is int ? idBrut : int.tryParse(idBrut?.toString() ?? '');
    if (id == null || id <= 0) {
      throw FormatException('ServiceCourse.fromJson : id invalide ou manquant ($idBrut)');
    }

    return ServiceCourse(
      id: id,
      nom: json['nom']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      typeVehicule: json['type_vehicule']?.toString() ?? '',
      necessiteClimatisation: json['necessite_climatisation'] as bool? ?? false,
      disponible: json['disponible'] as bool? ?? false,
      prix: (json['prix'] as num?)?.toInt(),
      etaMinutes: (json['eta_minutes'] as num?)?.toInt(),
      placesMax: (json['places_max'] as num?)?.toInt() ?? 0,
      conducteursProches: (json['conducteurs_proches'] as num?)?.toInt() ?? 0,
      distanceKm: (json['distance_km'] as num?)?.toDouble(),
      devisId: (json['devis_id'] as num?)?.toInt(),
      detail: json['detail'] as Map<String, dynamic>?,
      dureeMinutes: (json['duree_minutes'] as num?)?.toInt(),
      itineraire: json['itineraire'] is String ? json['itineraire'] as String : null,
      offre: OffreLimites.depuisJson(json['offre']),
    );
  }
}

/// Limites d'une offre du client, envoyées par le serveur avec le devis
/// (`offre` de POST /trajets/estimer/). L'app ne fait que se déplacer entre
/// elles, par pas ; le serveur revérifie l'offre à la commande.
class OffreLimites {
  const OffreLimites({required this.standard, required this.min, required this.max, required this.pas});

  final int standard;
  final int min;
  final int max;
  final int pas;

  /// Null si absentes ou incohérentes : pas de choix d'offre, jamais un
  /// prix inventé.
  static OffreLimites? depuisJson(Object? brut) {
    if (brut is! Map) return null;
    int? lire(String cle) => (brut[cle] as num?)?.toInt();
    final standard = lire('standard');
    final min = lire('min');
    final max = lire('max');
    final pas = lire('pas');
    if (standard == null || min == null || max == null || pas == null || pas <= 0) return null;
    if (min > standard || max < standard || (min == standard && max == standard)) return null;
    if ((standard - min) % pas != 0 || (max - standard) % pas != 0) return null;
    return OffreLimites(standard: standard, min: min, max: max, pas: pas);
  }

  bool peutBaisser(int prix) => prix - pas >= min;
  bool peutMonter(int prix) => prix + pas <= max;

  /// Quelques montants proposés d'un toucher : le minimum, un pas sous le
  /// standard, le standard, un pas au-dessus. Dans les limites, sans doublon.
  List<int> get raccourcis => {min, standard - pas, standard, standard + pas}
      .where((p) => p >= min && p <= max)
      .toList()
    ..sort();
}

/// Services concernés par le choix de l'écran précédent ('Voiture'/'Moto',
/// null = tous). 'MOTO' est le seul type_vehicule qui vaut 'Moto' côté backend.
List<ServiceCourse> filtrerServices(
  List<ServiceCourse> services, {
  String? typePreselectionne,
}) {
  if (typePreselectionne == null) return services;
  return services
      .where((s) => (s.typeVehicule == 'MOTO') == (typePreselectionne == 'Moto'))
      .toList();
}

/// Prix « À partir de » : le moins cher des services chiffrés par le serveur,
/// tous commandables, avec ou sans chauffeur.
/// Null si le serveur n'a chiffré aucun service : jamais de prix inventé.
int? prixAPartirDe(List<ServiceCourse> services, {String? typePreselectionne}) {
  final prix = filtrerServices(services, typePreselectionne: typePreselectionne)
      .where((s) => s.prix != null)
      .map((s) => s.prix!);
  return prix.isEmpty ? null : prix.reduce((a, b) => a < b ? a : b);
}

/// Commander exige un devis figé par le serveur, pas un chauffeur en ligne :
/// sans chauffeur, la demande part en recherche.
bool peutCommander(List<ServiceCourse> services, {String? typePreselectionne}) {
  return filtrerServices(services, typePreselectionne: typePreselectionne)
      .any((s) => s.devisId != null);
}

/// Information pour le client : un chauffeur est-il proche maintenant ?
/// Ne conditionne pas la commande (voir peutCommander).
bool chauffeurDisponible(List<ServiceCourse> services, {String? typePreselectionne}) {
  return filtrerServices(services, typePreselectionne: typePreselectionne)
      .any((s) => s.disponible);
}

/// Le service COMMANDABLE, non climatisé, au prix le plus bas — utilisé pour
/// proposer un repli quand le service choisi n'est pas commandable (4x4, Tricycle).
/// Fonction pure, sans dépendance UI : testable isolément (voir
/// test/service_course_test.dart).
ServiceCourse? trouverStandardDeRepli(List<ServiceCourse> services) {
  final candidats = services.where(
    (s) => s.devisId != null && !s.necessiteClimatisation && s.prix != null,
  );
  if (candidats.isEmpty) return null;

  return candidats.reduce((a, b) => a.prix! <= b.prix! ? a : b);
}
