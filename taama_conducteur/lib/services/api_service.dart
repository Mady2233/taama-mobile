import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import 'version_app.dart';

/// Erreur renvoyée par le backend, avec son code HTTP conservé — permet aux
/// écrans de distinguer un 409 (conflit, ex. double-accept) d'un 404
/// (ressource introuvable/expirée) plutôt que de tout traiter en erreur
/// générique. `toString()` reste au format `Exception: message` pour rester
/// compatible avec le code existant qui fait `e.toString().replaceAll('Exception: ', '')`.
class ApiException implements Exception {
  final int statusCode;
  final String message;

  /// Erreurs de validation DRF par champ ({"prenom": ["Ce champ est
  /// obligatoire."]} -> {"prenom": "Ce champ est obligatoire."}), vide sinon.
  final Map<String, String> erreursChamps;

  ApiException(this.statusCode, this.message, {this.erreursChamps = const {}});

  @override
  String toString() => 'Exception: $message';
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
    if (reponse.statusCode != codeAttendu) {
      String message;
      final erreursChamps = <String, String>{};
      try {
        final corps = jsonDecode(reponse.body);
        if (corps is Map) {
          if (corps['erreur'] == null && corps['detail'] == null) {
            // Validation DRF : premier message de chaque champ.
            corps.forEach((champ, valeur) {
              final texte = valeur is List && valeur.isNotEmpty ? valeur.first : valeur;
              erreursChamps['$champ'] = '$texte';
            });
          }
          message = (corps['erreur'] ?? corps['detail'])?.toString() ??
              (erreursChamps.isNotEmpty ? erreursChamps.values.first : 'Erreur ${reponse.statusCode}');
        } else {
          message = 'Erreur ${reponse.statusCode}';
        }
      } catch (_) {
        // Jamais le corps brut (page HTML d'erreur, trace…) à l'écran.
        message = 'Erreur ${reponse.statusCode}';
      }
      throw ApiException(reponse.statusCode, message, erreursChamps: erreursChamps);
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

  /// Anonymise le compte connecté (irréversible). Lève ApiException :
  /// 409 = refus métier (course en cours, gains en portefeuille…), message
  /// serveur à afficher tel quel ; 401 = token déjà effacé, typiquement
  /// parce qu'une première tentative a abouti mais que la réponse s'est
  /// perdue (réseau).
  static Future<void> supprimerMonCompte() async {
    final reponse = await http
        .post(Uri.parse('$_baseUrl/comptes/supprimer-mon-compte/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    _traiterReponse(reponse);
  }

  // ─── Profil conducteur ────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> monProfilChauffeur() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/mon-profil/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Identique à monProfilChauffeur() (même endpoint, même comportement) —
  /// nom dédié pour l'écran de vérification KYC, sur demande explicite.
  static Future<Map<String, dynamic>> monProfilConducteur() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/chauffeur/mon-profil/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> uploaderPhotoProfil(File photo) async {
    final requete = http.MultipartRequest(
      'POST',
      Uri.parse('$_baseUrl/trajets/chauffeur/photo-profil/'),
    );
    requete.headers.addAll(_headers..remove('Content-Type'));
    requete.files.add(await http.MultipartFile.fromPath('photo', photo.path));

    // Sans timeout, une connexion qui coupe en cours d'envoi laisse cet
    // appel bloqué indéfiniment : le bouton reste en chargement pour
    // toujours, sans jamais montrer d'erreur (c'est ce qui se produisait).
    final http.StreamedResponse reponseStream;
    try {
      reponseStream = await requete.send().timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw Exception('Envoi trop long, connexion trop lente ou coupée. Réessaie.');
    }
    final reponse = await http.Response.fromStream(reponseStream);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Champs exigés par le serveur (CreerChauffeurSerializer) : prenom, nom,
  /// type_transport, plaque. Les autres sont facultatifs.
  static Future<Map<String, dynamic>> creerMonProfilChauffeur({
    required String prenom,
    required String nom,
    required String typeTransport,
    required String typeVehicule,
    required String marque,
    required String modele,
    required String couleur,
    required String plaque,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/chauffeur/creer-mon-profil/'),
      headers: _headers,
      body: jsonEncode({
        'prenom': prenom,
        'nom': nom,
        'type_transport': typeTransport,
        'type_vehicule': typeVehicule,
        'marque': marque,
        'modele': modele,
        'couleur': couleur,
        'plaque': plaque,
      }),
    ).timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  /// Complète/corrige les infos du véhicule après la création du profil —
  /// mise à jour partielle : seuls les champs fournis (non null) sont
  /// envoyés/modifiés. Sans cet appel, un profil créé avec un champ vide
  /// (ex. type_vehicule, avant l'ajout du sélecteur à l'inscription) ne
  /// pouvait être corrigé que par l'admin Django.
  static Future<Map<String, dynamic>> modifierMonVehicule({
    String? typeVehicule,
    String? marque,
    String? modele,
    String? couleur,
    String? plaque,
    bool? climatisation,
  }) async {
    final corps = <String, dynamic>{};
    if (typeVehicule != null) corps['type_vehicule'] = typeVehicule;
    if (marque != null) corps['marque'] = marque;
    if (modele != null) corps['modele'] = modele;
    if (couleur != null) corps['couleur'] = couleur;
    if (plaque != null) corps['plaque'] = plaque;
    if (climatisation != null) corps['climatisation'] = climatisation;

    final reponse = await http.patch(
      Uri.parse('$_baseUrl/trajets/chauffeur/modifier-vehicule/'),
      headers: _headers,
      body: jsonEncode(corps),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<bool> changerDisponibilite() async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/chauffeur/disponibilite/'), headers: _headers);
    final donnees = _traiterReponse(reponse);
    return donnees['disponible'] as bool;
  }

  /// Pousse la position GPS actuelle du conducteur — à la connexion puis en
  /// continu tant qu'il est en ligne (déclenché par LocationService).
  static Future<void> envoyerPositionChauffeur({
    required double lat,
    required double lng,
  }) async {
    final reponse = await _clientPosition
        .post(
          Uri.parse('$_baseUrl/trajets/chauffeur/position/'),
          headers: _headers,
          body: jsonEncode({'lat': lat, 'lng': lng}),
        )
        .timeout(const Duration(seconds: 12));
    _traiterReponse(reponse);
  }

  // Connexion réutilisée : une position part toutes les 15 s pendant des heures,
  // refaire une connexion chiffrée à chaque envoi coûterait cher en data.
  static final http.Client _clientPosition = http.Client();

  /// Signale au serveur que le conducteur n'est plus en ligne (logout, mise
  /// en veille) : il ne sera plus proposé dans les recherches de proximité.
  static Future<void> deconnexionChauffeur() async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/chauffeur/deconnexion/'),
      headers: _headers,
    );
    _traiterReponse(reponse);
  }

  // ─── Vérification conducteur (KYC) ────────────────────────────────────────

  /// Les photos arrivent en octets, lus dès le choix : un chemin du cache
  /// peut être vidé par Android avant l'envoi (PathNotFoundException).
  static http.MultipartFile _photoMultipart(String champ, Uint8List octets) =>
      http.MultipartFile.fromBytes(champ, octets, filename: '$champ.jpg');

  static Future<Map<String, dynamic>> soumettreVerification({
    required Uint8List piece,
    Uint8List? permis,
    Uint8List? assurance,
    Uint8List? photo,
    Uint8List? plaquePhoto,
    Uint8List? vehiculePhoto,
    String? numeroCaisse,
  }) async {
    final requete = http.MultipartRequest(
      'POST',
      Uri.parse('$_baseUrl/trajets/chauffeur/soumettre-verification/'),
    );
    requete.headers.addAll(_headers..remove('Content-Type'));
    requete.files.add(_photoMultipart('piece', piece));
    if (permis != null) requete.files.add(_photoMultipart('permis', permis));
    if (assurance != null) requete.files.add(_photoMultipart('assurance', assurance));
    if (photo != null) requete.files.add(_photoMultipart('photo', photo));
    // Noms attendus par le serveur (soumettre_verification). Facultatifs
    // là-bas tant que des apps plus anciennes sont en service ; cette
    // version-ci les exige avant l'envoi.
    if (plaquePhoto != null) requete.files.add(_photoMultipart('plaque_photo', plaquePhoto));
    if (vehiculePhoto != null) requete.files.add(_photoMultipart('vehicule_photo', vehiculePhoto));
    if (numeroCaisse != null && numeroCaisse.isNotEmpty) {
      requete.fields['numero_caisse'] = numeroCaisse;
    }

    // Six photos sur une 3G instable : 60 s, puis un message clair.
    try {
      final reponseStream = await requete.send().timeout(const Duration(seconds: 60));
      final reponse = await http.Response.fromStream(reponseStream)
          .timeout(const Duration(seconds: 30));
      return _traiterReponse(reponse) as Map<String, dynamic>;
    } on TimeoutException {
      throw Exception('Envoi trop long, connexion trop lente ou coupée. Réessaie.');
    }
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
    required String typeTransport,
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
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  // ─── Passager : réservations existantes (règlement de l'existant) ─────────

  static Future<List<dynamic>> mesReservations() async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/reservations/mes-reservations/'), headers: _headers);
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<Map<String, dynamic>> annulerReservation(
    int reservationId, {
    String motif = 'autre',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/reservations/$reservationId/annuler/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  // ─── Demandes instantanées ────────────────────────────────────────────────

  static Future<Map<String, dynamic>> creerDemandeInstantanee({
    required String destination,
    required double distanceKm,
    required String typeTransport,
    DateTime? dateHeurePlanifiee,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/creer/'),
      headers: _headers,
      body: jsonEncode({
        'destination': destination,
        'distance_km': double.parse(distanceKm.toStringAsFixed(1)),
        'type_transport': typeTransport,
        if (dateHeurePlanifiee != null)
          'date_heure_planifiee': dateHeurePlanifiee.toIso8601String(),
      }),
    );
    return _traiterReponse(reponse, codeAttendu: 201) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> detailDemande(int demandeId) async {
    final reponse = await http.get(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> annulerDemande(
    int demandeId, {
    String motif = 'autre',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/$demandeId/annuler/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<Map<String, dynamic>> annulerDemandeChaufeur(
    int demandeId, {
    String motif = 'autre',
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/demandes/$demandeId/annuler-chauffeur/'),
      headers: _headers,
      body: jsonEncode({'motif': motif}),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  static Future<List<dynamic>> mesDemandesAssignees() async {
    final reponse = await http
        .get(Uri.parse('$_baseUrl/trajets/demandes/mes-demandes-assignees/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as List<dynamic>;
  }

  /// Retourne la demande mise à jour (statut 'en_route') — notamment
  /// client_telephone, qui n'est renvoyé par le backend qu'à partir de ce
  /// statut (jamais avant acceptation). Ne pas se fier à une copie de la
  /// demande récupérée AVANT cet appel : elle aura client_telephone = null.
  static Future<Map<String, dynamic>> accepterDemande(int demandeId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/accepter/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Propose un autre prix que le prix standard (pas de 100 F, limites
  /// envoyées par le serveur dans `prix_ajustable`). [prix] : prix de la
  /// course avant promo. Renvoie la demande, en attente de la réponse du client.
  static Future<Map<String, dynamic>> proposerPrix(int demandeId, int prix) async {
    final reponse = await http
        .post(
          Uri.parse('$_baseUrl/trajets/demandes/$demandeId/proposer-prix/'),
          headers: _headers,
          body: jsonEncode({'prix': prix}),
        )
        .timeout(const Duration(seconds: 12));
    // Succès : 201 Created (proposer_prix) ; 200 accepté aussi, pour ne
    // jamais prendre une proposition enregistrée pour une erreur.
    return _traiterReponse(reponse, codeAttendu: reponse.statusCode == 200 ? 200 : 201) as Map<String, dynamic>;
  }

  static Future<void> refuserDemande(int demandeId) async {
    final reponse = await http
        .post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/refuser/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    _traiterReponse(reponse);
  }

  static Future<Map<String, dynamic>> terminerCourse(int demandeId) async {
    final reponse = await http.post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/terminer/'), headers: _headers);
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// Signale que le conducteur a récupéré le client au point de départ —
  /// démarre la 2e jambe (vers la destination) côté backend.
  static Future<Map<String, dynamic>> marquerClientABord(int demandeId) async {
    final reponse = await http
        .post(Uri.parse('$_baseUrl/trajets/demandes/$demandeId/client-a-bord/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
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

  /// « Mes courses » : 20 courses terminées ou annulées par page.
  static Future<Map<String, dynamic>> mesCourses({int page = 1}) async {
    final reponse = await http
        .get(
          Uri.parse('$_baseUrl/trajets/chauffeur/mes-courses/').replace(queryParameters: {'page': '$page'}),
          headers: _headers,
        )
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }

  /// « Mes gains » : aujourd'hui, semaine jour par jour, total (chauffeur/gains/).
  static Future<Map<String, dynamic>> mesGains() async {
    final reponse = await http
        .get(Uri.parse('$_baseUrl/trajets/chauffeur/gains/'), headers: _headers)
        .timeout(const Duration(seconds: 12));
    return _traiterReponse(reponse) as Map<String, dynamic>;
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

  static Future<List<dynamic>> mesLivraisonsCourier() async {
    final reponse = await http.get(
      Uri.parse('$_baseUrl/trajets/courier/mes-livraisons/'),
      headers: _headers,
    );
    return _traiterReponse(reponse) as List<dynamic>;
  }

  static Future<Map<String, dynamic>> changerStatutCourier(
    int courierId, {
    String? photoLivraison,
  }) async {
    final reponse = await http.post(
      Uri.parse('$_baseUrl/trajets/courier/$courierId/statut/'),
      headers: _headers,
      body: jsonEncode({
        if (photoLivraison != null) 'photo_livraison': photoLivraison,
      }),
    );
    return _traiterReponse(reponse) as Map<String, dynamic>;
  }
}