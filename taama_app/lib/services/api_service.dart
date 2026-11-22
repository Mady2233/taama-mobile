import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import '../models/service_course.dart';
import '../utils/format.dart';
import 'version_app.dart';

/// Levée par estimerCourse quand l'estimation n'est pas exploitable (réseau,
/// timeout, statut HTTP non-200, réponse racine pas une liste) — distincte
/// d'une liste vide (0 service dispo), qui n'est PAS une erreur. L'appelant
/// (résultats_recherche_screen.dart) doit basculer sur le flux statique
/// uniquement sur cette exception, jamais sur une liste vide.
class EstimationIndisponibleException implements Exception {
  final String message;

  /// Code stable du serveur s'il y en a un : `HORS_ZONE` (départ, arrêt ou
  /// destination hors de la zone desservie, [message] à montrer tel quel).
  final String? code;
  EstimationIndisponibleException(this.message, {this.code});

  bool get horsZone => code == 'HORS_ZONE';
  @override
  String toString() => message;
}

/// Levée par creerDemandeInstantanee quand le devis a expiré ENTRE le choix
/// du véhicule et la confirmation (fenêtre de 5 min, voir Devis côté
/// backend) — porte le nouveau devis (même service/trajet, prix recalculé
/// maintenant) que le serveur a déjà préparé, pour que l'appelant décide :
/// même prix -> reconfirmer directement ; prix différent -> le montrer et
/// exiger une confirmation explicite avant de reposter (jamais de commande
/// sur un prix que le client n'a pas validé).
class DevisExpireException implements Exception {
  final int nouveauDevisId;
  final int nouveauPrix;
  final Map<String, dynamic>? detail;
  DevisExpireException({
    required this.nouveauDevisId,
    required this.nouveauPrix,
    this.detail,
  });
}

/// Levée par supprimerMonCompte sur un refus métier (409 : course en
/// cours, solde > 0…) : `message` vient du serveur, à afficher tel quel.
class SuppressionCompteRefuseeException implements Exception {
  final String message;
  SuppressionCompteRefuseeException(this.message);
  @override
  String toString() => message;
}

/// Levée par creerCourier quand le prix recalculé par le serveur diffère du
/// prix affiché (409 PRIX_CHANGE) : rien n'a été commandé. L'appelant montre
/// le nouveau prix et ne recommande qu'après confirmation explicite.
class PrixCourierChangeException implements Exception {
  final int nouveauPrix;
  final double? distanceKm;
  PrixCourierChangeException(this.nouveauPrix, this.distanceKm);
  @override
  String toString() => 'Le prix de cette livraison est passé à ${formaterFcfa(nouveauPrix)}.';
}

/// Motif d'un refus du serveur pour une demande à un chauffeur choisi.
enum MotifRefusChoix {
  /// 410 (jeton expiré) ou 409 CHAUFFEUR_INDISPONIBLE : choisir un autre.
  chauffeurIndisponible,

  /// 429 LIMITE_CHOIX_CHAUFFEUR : trop de choix dans l'heure.
  limiteAtteinte,

  /// 400 CHOIX_CHAUFFEUR_INDISPONIBLE : coupé sur le serveur.
  fonctionCoupee,
}

/// Levée par creerDemandeInstantanee pour une demande à un chauffeur choisi
/// sur la carte (jetonChauffeur) : le devis est intact, rien n'est commandé.
class ChoixChauffeurException implements Exception {
  const ChoixChauffeurException(this.motif, this.message);

  final MotifRefusChoix motif;

  /// Message du serveur, affiché tel quel.
  final String message;

  @override
  String toString() => message;
}

/// Levée par creerDemandeInstantanee : le client a déjà une course en cours
/// (409 DEMANDE_DEJA_EN_COURS). Elle est affichée sur l'accueil.
class DemandeDejaEnCoursException implements Exception {
  const DemandeDejaEnCoursException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Levée quand le serveur ne reconnaît plus le token (401) : session fermée
/// ailleurs (FinDeSession ramène alors à la connexion). Sur
/// supprimerMonCompte, c'est typiquement qu'une première tentative a abouti
/// mais que la réponse s'est perdue (réseau) : le token a été effacé.
class SessionInvalideException implements Exception {
  /// Message affiché, jamais celui du serveur.
  static const String message = 'Tu as été déconnecté de Taama. Reconnecte-toi pour continuer.';

  @override
  String toString() => message;
}

/// Service centralisé pour tous les appels au backend Django.
/// L'URL vient de ApiConfig (voir lib/config/api_config.dart) : par défaut
/// l'IP LAN de dev, ou l'URL de prod passée via --dart-define=API_URL=...
class ApiService {
  static const String _baseUrl = ApiConfig.baseUrl;
  
  


  static const String _cleTokenPersiste = 'auth_token';

  static String? _token;


  static Future<void> definirToken(String token) async {
    // Chaîne vide : déconnecté (estConnecte faux), jamais un jeton vide.
    _token = token.isEmpty ? null : token;
    final prefs = await SharedPreferences.getInstance();
    if (token.isEmpty) {
      await prefs.remove(_cleTokenPersiste);
    } else {
      await prefs.setString(_cleTokenPersiste, token);
    }
  }

  /// À appeler une seule fois au démarrage de l'app (avant runApp), pour
  /// restaurer la session précédente si un token a été sauvegardé.
  static Future<void> chargerTokenPersiste() async {
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(_cleTokenPersiste);
  }

  static bool get estConnecte => _token != null;
  static String? get token => _token; // Exposé pour le WebSocket du chat

  // X-Taama-App : version de l'app (VersionApp), pour la réponse 426 du
  // serveur quand elle est trop ancienne.
  static Map<String, String> get _headers {
    final headers = {'Content-Type': 'application/json', ...VersionApp.entetes()};
    if (_token != null) headers['Authorization'] = 'Token $_token';
    return headers;
  }

  static Map<String, String> get _headersPublics => {
        'Content-Type': 'application/json',
        ...VersionApp.entetes(),
      };

  static dynamic _traiterReponse(http.Response reponse, {int codeAttendu = 200}) {
    // Version trop ancienne : l'écran « Mise à jour requise » s'affiche, et
    // l'appel échoue avec le message du serveur, comme toute erreur.
    VersionApp.signaler(reponse.statusCode, reponse.body);
    // Session fermée ailleurs (FinDeSession s'en charge) : un message clair.
    if (reponse.statusCode == 401 && codeAttendu != 401) throw SessionInvalideException();
    if (reponse.statusCode != codeAttendu) {
      String message;
      try {
        final corps = jsonDecode(reponse.body);
        message = corps['erreur'] ?? corps['detail'] ?? reponse.body;
      } catch (_) {
        message = reponse.body;
      }
      throw Exception(message);
    }
    return jsonDecode(reponse.body);
  }

  // ─── Authentification ─────────────────────────────────────────────────────

  static Future<String> demanderOtp(String telephone) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/comptes/demander-otp/'),
      headers: _headersPublics,
      body: jsonEncode({'telephone': telephone}),
    );
    final donnees = _traiterReponse(reponse);
    return donnees['code_debug']?.toString() ?? '';
  }

  static Future<void> verifierOtp(String telephone, String code) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/comptes/verifier-otp/'),
      headers: _headersPublics,
      body: jsonEncode({'telephone': telephone, 'code': code}),
    );
    final donnees = _traiterReponse(reponse);
    await definirToken(donnees['token'] as String);
  }

  /// Déconnexion du compte en ligne, avec le jeton de la session ouverte
  /// [jeton] : le serveur révoque toutes les sessions du compte. Rend le code
  /// HTTP (200 déconnecté, 401 déjà déconnecté, 409 course ou livraison en
  /// cours) ; lève sur erreur réseau ou délai dépassé.
  static Future<int> deconnexion(String jeton) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/comptes/deconnexion/'),
          headers: {..._headersPublics, 'Authorization': 'Token $jeton'},
        )
        .timeout(const Duration(seconds: 12));
    VersionApp.signaler(reponse.statusCode, reponse.body);
    return reponse.statusCode;
  }

  /// Déconnexion différée (Deconnexion) : retire du serveur le jeton de
  /// notification [jetonNotification] de cet appareil, avec l'ancien jeton
  /// de session [jetonSession], qui ne sert qu'à cette requête. Le serveur
  /// ne révoque aucune session. Ni version annoncée ni écran « Mise à jour
  /// requise » : il jugerait la course de l'ancien jeton, pas celle de la
  /// session ouverte, et l'écran bloquant tomberait en pleine course. Rend
  /// le code HTTP (200 retiré ou déjà parti, 401 session déjà révoquée) ;
  /// lève sur erreur réseau ou délai dépassé.
  static Future<int> retirerAppareil(String jetonSession, String jetonNotification) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/notifications/retirer-token/'),
          headers: {'Content-Type': 'application/json', 'Authorization': 'Token $jetonSession'},
          body: jsonEncode({'token': jetonNotification}),
        )
        .timeout(const Duration(seconds: 12));
    return reponse.statusCode;
  }

  static Future<Map<String, dynamic>> monProfil() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/comptes/mon-profil/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> modifierProfil({String? prenom, String? nom}) async {
    final corps = <String, dynamic>{};
    if (prenom != null) corps['first_name'] = prenom;
    if (nom != null) corps['last_name'] = nom;
    final reponse = await http.patch(
      Uri.parse('$_baseUrl/comptes/modifier-profil/'),
      headers: _headers,
      body: jsonEncode(corps),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Anonymise le compte connecté (irréversible). 409 : refus métier
  /// (course en cours, solde > 0…) -> SuppressionCompteRefuseeException.
  /// 401 -> SessionInvalideException (voir sa doc).
  static Future<void> supprimerMonCompte() async {
    final reponse = await http
        .post(Uri.parse('$_baseUrl/comptes/supprimer-mon-compte/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (reponse.statusCode == 401) throw SessionInvalideException();
    if (reponse.statusCode == 409) {
      String message = 'Suppression impossible pour le moment.';
      try {
        message = (jsonDecode(reponse.body)['erreur'] as String?) ?? message;
      } catch (_) {}
      throw SuppressionCompteRefuseeException(message);
    }
    _traiterReponse(reponse);
  }

  // ─── Adresses favorites ───────────────────────────────────────────────────

  // ─── Vérification d'identité (facultative) ────────────────────────────────

  static Future<Map<String, dynamic>> verificationIdentite() async {
    final reponse = await http
        .get(Uri.parse('$_baseUrl/comptes/verification-identite/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Envoie (ou remplace) la photo de la pièce. Aucune adresse de fichier
  /// n'est jamais renvoyée : seulement le nouveau statut.
  static Future<Map<String, dynamic>> envoyerPieceIdentite(String chemin) async {
    final requete = http.MultipartRequest(
      'POST',
      Uri.parse('$_baseUrl/comptes/verification-identite/'),
    )
      // Content-Type posé par MultipartRequest (avec sa frontière).
      ..headers.addAll(_headers..remove('Content-Type'))
      ..files.add(await http.MultipartFile.fromPath('piece', chemin));
    final reponse = await requete
        .send()
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 12));
    if (reponse.statusCode == 429) {
      throw Exception('Trop d’envois pour l’instant. Réessaie dans une heure.');
    }
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<List<dynamic>> mesAdressesFavorites() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/comptes/mes-adresses/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  /// Crée ou met à jour (upsert par libellé côté backend) une adresse
  /// favorite — réenregistrer "Domicile" écrase l'adresse précédente au
  /// lieu d'en créer un doublon.
  static Future<Map<String, dynamic>> enregistrerAdresseFavorite({
    required String libelle,
    required String adresse,
    double? latitude,
    double? longitude,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/comptes/mes-adresses/enregistrer/'),
      headers: _headers,
      body: jsonEncode({
        'libelle': libelle,
        'adresse': adresse,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
      }),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  /// Réponse 204 sans corps : ne passe pas par _traiterReponse (qui tente
  /// toujours un jsonDecode du corps, invalide ici puisque vide).
  static Future<void> supprimerAdresseFavorite(int adresseId) async {
    final reponse = await http.delete(
      Uri.parse('$_baseUrl/comptes/mes-adresses/$adresseId/'),
      headers: _headers,
    );
    VersionApp.signaler(reponse.statusCode, reponse.body);
    if (reponse.statusCode != 204) {
      throw Exception('Suppression impossible (${reponse.statusCode})');
    }
  }

  // ─── Profil conducteur ────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> monProfilChauffeur() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/mon-profil/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> creerMonProfilChauffeur({
    required String nom,
    required String typeTransport,
    required String vehicule,
    required String plaque,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/chauffeur/creer-mon-profil/'),
      headers: _headers,
      body: jsonEncode({'nom': nom, 'type_transport': typeTransport, 'vehicule': vehicule, 'plaque': plaque}),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  static Future<bool> changerDisponibilite() async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/chauffeur/disponibilite/'), headers: _headers);
    final donnees = _traiterReponse(reponse);
    return donnees['disponible'] as bool;
  }

  // ─── Vérification conducteur (KYC) ────────────────────────────────────────

  static Future<Map<String, dynamic>> soumettreVerification({
    required String permisPhoto,
    required String assurancePhoto,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/chauffeur/soumettre-verification/'),
      headers: _headers,
      body: jsonEncode({
        'permis_photo': permisPhoto,
        'assurance_photo': assurancePhoto,
      }),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> statutVerification() async {
    final reponse = await http.get(
      Uri.parse('$_baseUrl/trajets/chauffeur/statut-verification/'),
      headers: _headers,
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> calculerDistanceGPS({
    required double latDepart,
    required double lonDepart,
    required double latArrivee,
    required double lonArrivee,
    String typeTransport = 'Voiture',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/calculer-distance/'),
      headers: _headers,
      body: jsonEncode({
        'lat_depart': latDepart,
        'lon_depart': lonDepart,
        'lat_arrivee': latArrivee,
        'lon_arrivee': lonArrivee,
        'type_transport': typeTransport,
      }),
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Estimation de prix par service (POST /trajets/estimer/) — jamais de
  /// prix envoyé par le client, uniquement les 4 coordonnées (+ arrêts
  /// optionnels). Chaque service DISPONIBLE revient avec un `devisId` figé
  /// côté serveur (voir ServiceCourse) : c'est LUI qui doit être reposté à
  /// la création, jamais un prix recalculé ici. Lève
  /// [EstimationIndisponibleException] pour toute erreur réseau/HTTP/format
  /// racine (jamais de liste vide silencieuse dans ces cas-là : une liste
  /// vide signifie "0 service dispo", ce qui est un résultat valide, pas une
  /// erreur — à l'appelant de distinguer les deux).
  static Future<List<ServiceCourse>> estimerCourse({
    required double departLat,
    required double departLng,
    required double arriveeLat,
    required double arriveeLng,
    List<Map<String, dynamic>>? arrets,
    String departAdresse = '',
  }) async {
    final http.Response reponse;
    try {
      reponse = await http.post(
        Uri.parse('$_baseUrl/trajets/estimer/'),
        headers: _headers,
        body: jsonEncode({
          'depart_lat': departLat,
          'depart_lng': departLng,
          'arrivee_lat': arriveeLat,
          'arrivee_lng': arriveeLng,
          // Départ choisi ailleurs que la position du client : son adresse,
          // figée sur le devis puis lue par le chauffeur.
          if (departAdresse.trim().isNotEmpty) 'depart_adresse': departAdresse.trim(),
          if (arrets != null && arrets.isNotEmpty)
            'arrets': arrets
                .map((a) => {
                      'adresse': a['adresse'],
                      'latitude': a['latitude'],
                      'longitude': a['longitude'],
                    })
                .toList(),
        }),
      ).timeout(const Duration(seconds: 12));
    } catch (e) {
      throw EstimationIndisponibleException('Estimation indisponible (réseau) : $e');
    }

    // Version trop ancienne : l'écran « Mise à jour requise », comme partout.
    VersionApp.signaler(reponse.statusCode, reponse.body);
    if (reponse.statusCode != 200) {
      String message = 'Estimation indisponible (HTTP ${reponse.statusCode})';
      String? code;
      try {
        final corps = jsonDecode(reponse.body);
        message = corps['erreur'] ?? corps['detail'] ?? message;
        code = corps['code']?.toString();
      } catch (_) {
        // Corps non-JSON : on garde le message HTTP générique ci-dessus.
      }
      throw EstimationIndisponibleException(message, code: code);
    }

    final List<dynamic> brut;
    try {
      brut = jsonDecode(reponse.body) as List<dynamic>;
    } catch (e) {
      throw EstimationIndisponibleException('Réponse estimer_course invalide (pas une liste) : $e');
    }

    // Une entrée mal formée (id invalide -> FormatException de
    // ServiceCourse.fromJson) est ignorée sans faire échouer les autres —
    // un seul service en base avec un souci ne doit pas priver le client de
    // toute estimation.
    final services = <ServiceCourse>[];
    for (final entree in brut) {
      try {
        services.add(ServiceCourse.fromJson(entree as Map<String, dynamic>));
      } on FormatException catch (e) {
        debugPrint('[ApiService] Entrée estimer_course ignorée : $e');
      }
    }
    return services;
  }

  // ─── Passager : réservations existantes (règlement de l'existant) ─────────

  static Future<List<dynamic>> mesReservations() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/reservations/mes-reservations/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<Map<String, dynamic>> annulerReservation(
    int reservationId, {
    String motif = 'AUTRE',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/reservations/$reservationId/annuler/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  // ─── Demandes instantanées ────────────────────────────────────────────────

  /// Confirme une demande à partir d'un devis déjà obtenu via [estimerCourse]
  /// — plus aucun prix, distance, coordonnées ni arrêts envoyés ici : le
  /// serveur reprend tout depuis le devis figé (voir _consommer_devis,
  /// backend), jamais une valeur fournie par le client à cet instant.
  /// `typeServiceId` doit être celui du MÊME service que le devis (vérifié
  /// côté serveur — DEVIS_SERVICE_DIFFERENT sinon).
  static Future<Map<String, dynamic>> creerDemandeInstantanee({
    required String destination,
    required int devisId,
    required int typeServiceId,
    DateTime? dateHeurePlanifiee,
    String? codePromo,
    int? prixOffert,
    String? jetonChauffeur,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/creer/'),
      headers: _headers,
      body: jsonEncode({
        'destination': destination,
        'devis_id': devisId,
        'type_service': typeServiceId,
        if (dateHeurePlanifiee != null)
          'date_heure_planifiee': dateHeurePlanifiee.toIso8601String(),
        if (codePromo != null && codePromo.isNotEmpty) 'code_promo': codePromo,
        // Cette version sait afficher le prix proposé par un chauffeur
        // (CarteContreOffre) : sans ce champ, le serveur n'en propose jamais.
        'contre_offre': true,
        // Offre du client (limites du serveur, revérifiée par lui).
        if (prixOffert != null) 'prix_offert': prixOffert,
        // Chauffeur choisi sur la carte (jeton signé du serveur, 120 s).
        if (jetonChauffeur != null) 'jeton_chauffeur': jetonChauffeur,
      }),
    ).timeout(const Duration(seconds: 12));
    // Cas particulier AVANT _traiterReponse (qui ne garde qu'un message
    // texte, perdant nouveau_devis_id/nouveau_prix) : un devis expiré porte
    // un nouveau devis tout prêt dans le corps de la réponse 409.
    final code = reponse.statusCode;
    if (code == 400 || code == 409 || code == 410 || code == 429) {
      Map<String, dynamic>? corps;
      try {
        corps = jsonDecode(reponse.body) as Map<String, dynamic>;
      } catch (_) {
        // Corps non-JSON : traité comme une erreur générique ci-dessous.
      }
      final motif = corps?['code'];
      final message = (corps?['erreur'] ?? corps?['detail'])?.toString() ?? '';
      if (code == 409 && motif == 'DEVIS_EXPIRE' && corps != null) {
        throw DevisExpireException(
          nouveauDevisId: corps['nouveau_devis_id'] as int,
          nouveauPrix: corps['nouveau_prix'] as int,
          detail: corps['detail'] as Map<String, dynamic>?,
        );
      }
      if (code == 409 && motif == 'DEMANDE_DEJA_EN_COURS') {
        throw DemandeDejaEnCoursException(message);
      }
      if (jetonChauffeur != null) {
        if (code == 410 || (code == 409 && motif == 'CHAUFFEUR_INDISPONIBLE')) {
          throw ChoixChauffeurException(
            MotifRefusChoix.chauffeurIndisponible,
            message.isEmpty ? 'Ce chauffeur n’est plus disponible.' : message,
          );
        }
        if (code == 429 && motif == 'LIMITE_CHOIX_CHAUFFEUR') {
          throw ChoixChauffeurException(MotifRefusChoix.limiteAtteinte, message);
        }
        if (code == 400 && motif == 'CHOIX_CHAUFFEUR_INDISPONIBLE') {
          throw ChoixChauffeurException(MotifRefusChoix.fonctionCoupee, message);
        }
      }
    }
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  /// Prévisualisation d'une réduction avant confirmation — ne consomme
  /// aucun quota (seule la création réelle de la demande, ci-dessus,
  /// enregistre l'utilisation). Lève une Exception (message déjà lisible,
  /// via _traiterReponse) si le code est introuvable/inactif/expiré/déjà
  /// utilisé — à l'appelant de l'afficher tel quel.
  static Future<Map<String, dynamic>> validerCodePromo({
    required String code,
    required int prix,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/code-promo/valider/'),
      headers: _headers,
      body: jsonEncode({'code': code, 'prix': prix}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> detailDemande(int demandeId) async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> annulerDemande(
    int demandeId, {
    // 'AUTRE' en majuscules : Annulation.MOTIF_CHOICES_CLIENT (backend)
    // compare en set exact, sensible à la casse — 'autre' était rejeté en
    // 400 à chaque annulation sans motif explicite.
    String motif = 'AUTRE',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/$demandeId/annuler/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> annulerDemandeChaufeur(
    int demandeId, {
    String motif = 'AUTRE',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/$demandeId/annuler-chauffeur/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<List<dynamic>> mesDemandesAssignees() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/demandes/mes-demandes-assignees/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<void> accepterDemande(int demandeId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/accepter/'), headers: _headers);
    _traiterReponse(reponse);
  }

  static Future<void> refuserDemande(int demandeId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/refuser/'), headers: _headers);
    _traiterReponse(reponse);
  }

  static Future<List<dynamic>> mesDemandesClient() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/demandes/mes-demandes/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<List<dynamic>> mesDemandesPlanifiees() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/demandes/planifiees/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  // ─── Portefeuille et paiements ────────────────────────────────────────────

  static Future<int> monSolde() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/mon-solde/'), headers: _headers);
    final donnees = _traiterReponse(reponse);
    return donnees['solde'] as int;
  }

  static Future<Map<String, dynamic>> demanderRechargePaydunya({
    required String operateur,
    required int montant,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/recharger-paydunya/'),
      headers: _headers,
      body: jsonEncode({'operateur': operateur, 'montant': montant}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> verifierRechargePaydunya({
    required int rechargeId,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/verifier-recharge-paydunya/'),
      headers: _headers,
      body: jsonEncode({'recharge_id': rechargeId}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<List<dynamic>> mesRecharges() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/mes-recharges/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<Map<String, dynamic>> payerReservation(int reservationId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/reservations/$reservationId/payer/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> payerDemande(int demandeId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/payer/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<List<dynamic>> mesTransactions() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/mes-transactions/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<List<dynamic>> mesPaiementsClient() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/mes-paiements/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  // ─── Historique conducteur ────────────────────────────────────────────────

  static Future<List<dynamic>> historiqueReservationsChauffeur() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/historique-reservations/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<List<dynamic>> historiqueDemandesChauffeur() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/historique-demandes/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  // ─── Notifications push ───────────────────────────────────────────────────

  /// Envoie le jeton FCM de cet appareil et rend le code HTTP (200 :
  /// enregistré). Lève sur erreur réseau ou délai dépassé. Une réponse 426
  /// ouvre l'écran « Mise à jour requise », comme partout. Nouveaux essais :
  /// EnregistrementJeton.
  static Future<int> enregistrerTokenNotification(String token) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/notifications/enregistrer-token/'),
          headers: _headers,
          body: jsonEncode({'token': token}),
        )
        .timeout(const Duration(seconds: 12));
    VersionApp.signaler(reponse.statusCode, reponse.body);
    return reponse.statusCode;
  }

  // ─── Notation du conducteur ───────────────────────────────────────────────

  static Future<Map<String, dynamic>> noterChauffeurReservation(
    int reservationId,
    int note,
    String commentaire,
  ) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/reservations/$reservationId/noter/'),
      headers: _headers,
      body: jsonEncode({'note': note, 'commentaire': commentaire}),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> noterChauffeurDemande(
    int demandeId,
    int note,
    String commentaire,
  ) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/$demandeId/noter/'),
      headers: _headers,
      body: jsonEncode({'note': note, 'commentaire': commentaire}),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  // ─── Alertes SOS ──────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> declencherSOS({
    int? demandeId,
    int? reservationId,
    double? latitude,
    double? longitude,
    String message = 'Alerte SOS déclenchée',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/sos/declencher/'),
      headers: _headers,
      body: jsonEncode({
        if (demandeId != null) 'demande_id': demandeId,
        if (reservationId != null) 'reservation_id': reservationId,
        if (latitude != null) 'latitude': latitude,
        if (longitude != null) 'longitude': longitude,
        'message': message,
      }),
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  // ─── Avis utilisateurs ─────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> soumettreAvis({
    required int note,
    required String categorie,
    required String message,
    String versionApp = '1.0.0',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/avis/soumettre/'),
      headers: _headers,
      body: jsonEncode({
        'note': note,
        'categorie': categorie,
        'message': message,
        'version_app': versionApp,
      }),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  // ─── Service Courier ───────────────────────────────────────────────────────

  /// Prix et distance d'une livraison, calculés par le serveur (jamais par
  /// l'app) : {'distance_km': double, 'prix': int}.
  static Future<Map<String, dynamic>> estimerCourier({
    required double latCollecte,
    required double lngCollecte,
    required double latLivraison,
    required double lngLivraison,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/courier/estimer/'),
      headers: _headers,
      body: jsonEncode({
        'lat_collecte': latCollecte,
        'lng_collecte': lngCollecte,
        'lat_livraison': latLivraison,
        'lng_livraison': lngLivraison,
      }),
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Le serveur recalcule distance et prix ; `prixAnnonce` (le prix affiché)
  /// ne sert que de contrôle. Prix différent -> PrixCourierChangeException,
  /// rien n'est commandé.
  static Future<Map<String, dynamic>> creerCourier({
    required String adresseCollecte,
    required String adresseLivraison,
    required String descriptionColis,
    required int prixAnnonce,
    required double latCollecte,
    required double lngCollecte,
    required double latLivraison,
    required double lngLivraison,
    String categorie = 'colis',
    String? telephoneDestinataire,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/courier/creer/'),
      headers: _headers,
      body: jsonEncode({
        'adresse_collecte': adresseCollecte,
        'adresse_livraison': adresseLivraison,
        'description_colis': descriptionColis,
        'categorie': categorie,
        if (telephoneDestinataire != null && telephoneDestinataire.isNotEmpty)
          'telephone_destinataire': telephoneDestinataire,
        'prix_annonce': prixAnnonce,
        'lat_collecte': latCollecte,
        'lng_collecte': lngCollecte,
        'lat_livraison': latLivraison,
        'lng_livraison': lngLivraison,
      }),
    ).timeout(const Duration(seconds: 12));
    if (reponse.statusCode == 409) {
      try {
        final corps = jsonDecode(reponse.body) as Map<String, dynamic>;
        if (corps['code'] == 'PRIX_CHANGE' && corps['nouveau_prix'] is int) {
          throw PrixCourierChangeException(
            corps['nouveau_prix'] as int,
            (corps['distance_km'] as num?)?.toDouble(),
          );
        }
      } on FormatException {
        // Corps illisible : traité comme une erreur ordinaire ci-dessous.
      }
    }
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> detailCourier(int courierId) async {
    final reponse = await http.get(
      Uri.parse('$_baseUrl/trajets/courier/$courierId/'),
      headers: _headers,
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> payerCourier(int courierId) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/courier/$courierId/payer/'),
      headers: _headers,
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  // ─── Catalogue des services ─────────────────────────────────────────────────

  static Future<List<dynamic>> listeServices() async {
    final reponse = await http.get(
      Uri.parse('$_baseUrl/trajets/services/'),
      headers: {'Content-Type': 'application/json'},
    );
    return _traiterReponse(reponse) as List<dynamic>;
  }

  /// Réponse du client au prix proposé par le chauffeur. Null : réponse
  /// enregistrée. Sinon le code du 409, qui n'est pas une panne : la
  /// proposition n'est plus valable (délai dépassé, déjà répondue, chauffeur
  /// plus libre) et la page recharge la course.
  static Future<String?> repondreContreOffre(int demandeId, {required bool accepter}) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/demandes/$demandeId/contre-offre/repondre/'),
          headers: _headers,
          body: jsonEncode({'decision': accepter ? 'accepter' : 'refuser'}),
        )
        .timeout(const Duration(seconds: 12));
    if (reponse.statusCode == 409) {
      try {
        return (jsonDecode(reponse.body) as Map)['code']?.toString() ?? 'CONTRE_OFFRE_CLOSE';
      } catch (_) {
        return 'CONTRE_OFFRE_CLOSE';
      }
    }
    _traiterReponse(reponse);
    return null;
  }

  static Future<List<dynamic>> conducteursProches({
    required double lat,
    required double lng,
    String? typeTransport,
  }) async {
    // POST : la position du client va dans le corps, jamais dans l'adresse
    // (que le serveur écrit dans son journal d'accès).
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/conducteurs/proches/'),
          headers: _headers,
          body: jsonEncode({
            'lat': lat,
            'lng': lng,
            if (typeTransport != null) 'type': typeTransport,
          }),
        )
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as List<dynamic>;
  }

  /// Chauffeurs que le client peut choisir lui-même (radar,
  /// POST /trajets/chauffeurs/proches/) : position dans le corps, jamais dans
  /// l'adresse ; [type] « moto » ou « voiture », celui du service choisi.
  /// Rend la réponse telle quelle : ApiChauffeursProchesRepository traduit
  /// chaque code (404 : fonction coupée sur le serveur). Comme partout : 426
  /// affiche l'écran de mise à jour, 401 lève SessionInvalideException (la
  /// fin de session elle-même est faite par ClientSession).
  static Future<http.Response> chauffeursProchesRadar({
    required double lat,
    required double lng,
    required int rayonM,
    String? type,
  }) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/chauffeurs/proches/'),
          headers: _headers,
          body: jsonEncode({
            'lat': lat,
            'lng': lng,
            'rayon': rayonM,
            if (type != null) 'type': type,
          }),
        )
        .timeout(const Duration(seconds: 12));
    VersionApp.signaler(reponse.statusCode, reponse.body);
    if (reponse.statusCode == 401) throw SessionInvalideException();
    return reponse;
  }
}