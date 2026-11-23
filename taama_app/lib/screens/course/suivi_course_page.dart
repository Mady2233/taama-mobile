// lib/screens/course/suivi_course_page.dart
//
// Pont entre les vraies données (polling REST + WebSocket de localisation
// LocationConsumer, via LocationService — voir services/location_service.dart)
// et SuiviCourseScreen, widget purement présentationnel (voir
// suivi_course_screen.dart). Remplace l'ancien EcranSuiviDemande dans la
// navigation (supprimé, voir l'historique git).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../services/api_service.dart';
import '../../services/config_app.dart';
import '../../services/courses_en_cours.dart';
import '../../services/location_service.dart';
import '../../services/notification_service.dart';
import '../../services/recherche_lieux.dart';
import '../../services/routing_service.dart';
import '../../theme/taama_theme.dart';
import '../../utils/format.dart';
import '../../utils/geometrie_trace.dart';
import '../../widgets/carte_contre_offre.dart';
import '../../widgets/dialogue_annulation_course.dart';
import '../../widgets/taama_map.dart' show dureeGlissementPour;
import '../../widgets/widget_sos.dart';
import '../chat_screen.dart';
import '../resultats_recherche_screen.dart';
import 'suivi_course_screen.dart';

/// Texte du bandeau d'état du suivi, ou null si tout va bien. Séparé de
/// l'écran pour être testé sans WebSocket.
@visibleForTesting
String? etatSuiviChauffeur({
  required bool suiviDemarre,
  required bool? connecte,
  required DateTime? dernierePositionLe,
  required bool positionConnue,
  required DateTime maintenant,
  required Duration ageMax,
}) {
  if (!suiviDemarre) return null;
  if (connecte == false) return 'Reconnexion au suivi…';
  if (!positionConnue || dernierePositionLe == null) return 'Localisation du chauffeur…';
  if (maintenant.difference(dernierePositionLe) > ageMax) {
    return 'Position en cours de mise à jour…';
  }
  return null;
}

/// Issue d'une demande ciblée close (`choix_chauffeur.issue`), ou null si la
/// demande n'est pas ciblée ou suit son cours.
String? issueChoixCiblee(Map<String, dynamic> demande) {
  final choix = demande['choix_chauffeur'];
  if (choix is! Map) return null;
  final issue = choix['issue'];
  return issue is String && issue.isNotEmpty ? issue : null;
}

/// Message au client quand le chauffeur qu'il a choisi ne fait pas la course ;
/// null quand c'est lui qui a refusé le prix proposé (il le sait déjà).
String? messageChoixSansSuite(String issue, String? nomChauffeur) {
  final nom = (nomChauffeur == null || nomChauffeur.trim().isEmpty)
      ? 'Le chauffeur choisi'
      : nomChauffeur.trim();
  return switch (issue) {
    'refusee' => '$nom a refusé ta course. Choisis un autre chauffeur.',
    'sans_reponse' => '$nom n’a pas répondu. Choisis un autre chauffeur.',
    'prix_non_retenu' => null,
    _ => '$nom n’est plus disponible. Choisis un autre chauffeur.',
  };
}

class SuiviCoursePage extends StatefulWidget {
  const SuiviCoursePage({
    super.key,
    required this.demandeId,
    required this.destination,
    required this.typeTransport,
    this.chauffeurChoisi,
    this.retourAuChoix = false,
  });

  final int demandeId;
  final String destination;
  final String typeTransport;

  /// Demande ciblée : le nom affiché du chauffeur choisi sur la carte.
  final String? chauffeurChoisi;

  /// Ouvert par l'écran du trajet après un choix sur la carte : une demande
  /// ciblée sans suite y revient ([resultatChoixSansSuite]) pour en choisir
  /// un autre. Sinon (course reprise depuis l'accueil) : retour à l'accueil.
  final bool retourAuChoix;

  /// Résultat de la page quand le chauffeur choisi ne fait pas la course.
  static const String resultatChoixSansSuite = 'choix_sans_suite';

  @override
  State<SuiviCoursePage> createState() => _SuiviCoursePageState();
}

class _SuiviCoursePageState extends State<SuiviCoursePage> with WidgetsBindingObserver {
  static const Duration _intervallePolling = Duration(seconds: 3);

  final LocationService _locationService = LocationService();
  final MapController _mapController = MapController();
  Timer? _timerPolling;

  String _statutBrut = 'en_recherche';
  bool _aucunChauffeurAffiche = false;
  bool _annulationEnCours = false;
  // Conditions d'annulation envoyées par le serveur à chaque rafraîchissement.
  int? _annulationGratuiteSecondes;
  int _penaliteAnnulationTardive = 0;
  Map<String, dynamic>? _chauffeurBrut;
  int? _prixEstime;
  int _soldeFcfa = 0;

  // Fin de course : reflètent toujours la dernière réponse serveur, jamais
  // un état optimiste local — pour rester correctes même si l'app est
  // fermée puis rouverte entre-temps (voir brief).
  bool _paye = false;
  bool _dejaNote = false;
  bool _paiementEnCours = false;
  bool _noteEnCours = false;

  /// Prix proposé par le chauffeur, en attente de ma réponse (statut
  /// 'contre_offre') ; null sinon.
  ContreOffreClient? _contreOffre;
  int _secondesContreOffre = 0;
  Timer? _timerContreOffre;
  /// true : « Accepter » en cours d'envoi ; false : « Refuser » ; null : rien.
  bool? _reponseContreOffre;

  LatLng? _positionDepart;
  String _departAdresse = '';
  LatLng? _positionDestination;
  LatLng? _positionChauffeur;
  /// Glissement vers la dernière position : l'intervalle réel depuis la
  /// précédente, pour un mouvement continu (dureeGlissementPour).
  Duration? _glissementChauffeur;
  List<LatLng> _itineraire = [];
  int? _minutesAvantArrivee;
  double? _distanceKm;

  bool _suiviPositionDemarre = false;

  /// Faux en arrière-plan : une réponse de _rafraichir arrivée après la
  /// suspension ne doit pas rouvrir le WebSocket de position.
  bool _enPremierPlan = true;

  /// Dernier statut traité : à chaque nouvelle étape (vers le client, puis
  /// vers la destination), l'ancien temps d'arrivée est effacé.
  String? _statutItineraireCharge;

  /// Dernier calcul OSRM : refait quand le chauffeur a bougé d'au moins
  /// [_deplacementRecalcul] ou après [_ageMaxItineraire], jamais plus d'un
  /// calcul à la fois (data mobile).
  static const double _deplacementRecalcul = 150; // mètres
  static const Duration _ageMaxItineraire = Duration(seconds: 30);
  LatLng? _positionItineraire;
  DateTime? _itineraireCalculeLe;
  bool _calculItineraireEnCours = false;

  /// État du suivi temps réel, pour ne jamais figer le marqueur en silence.
  static const Duration _ageMaxPosition = Duration(seconds: 30);
  bool? _suiviConnecte;
  DateTime? _dernierePositionLe;
  Timer? _timerFraicheur;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // La course est commandée : c'est le moment où les notifications servent
    // (chauffeur trouvé, arrivé). Demandée ici, jamais au lancement ; un refus
    // ne bloque rien.
    unawaited(NotificationService.demanderPermissionSiBesoin());
    _chargerSolde();
    _rafraichir();
    _timerPolling =
        Timer.periodic(_intervallePolling, (_) => _rafraichir());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timerPolling?.cancel();
    _timerContreOffre?.cancel();
    _arreterSuiviPosition();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState etat) {
    switch (etat) {
      case AppLifecycleState.resumed:
        _reprendreSuivi();
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _suspendreSuivi();
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// En arrière-plan : on coupe le polling 3 s et le WebSocket de position
  /// (data/batterie ; le WebSocket serait de toute façon coupé par l'OS).
  void _suspendreSuivi() {
    _enPremierPlan = false;
    _timerPolling?.cancel();
    _timerPolling = null;
    // Recalé sur le serveur au retour (_rafraichir).
    _timerContreOffre?.cancel();
    _timerContreOffre = null;
    if (_suiviPositionDemarre) _arreterSuiviPosition();
  }

  /// Au retour au premier plan : on recharge l'état tout de suite et on
  /// relance polling + WebSocket (via _rafraichir), sauf course déjà finie.
  void _reprendreSuivi() {
    _enPremierPlan = true;
    if (_statutBrut == 'termine' || _statutBrut == 'annule') return;
    _rafraichir();
    _timerPolling?.cancel();
    _timerPolling = Timer.periodic(_intervallePolling, (_) => _rafraichir());
  }

  // ─── Chargement des données ───────────────────────────────────────────

  Future<void> _chargerSolde() async {
    // Mode gratuit : aucun solde affiché, donc aucune requête.
    if (!ConfigApp.paiementActif.value) return;
    try {
      final solde = await ApiService.monSolde();
      if (!mounted) return;
      setState(() => _soldeFcfa = solde);
    } catch (e) {
      debugPrint('[SuiviCoursePage] Erreur chargement solde : $e');
    }
  }

  Future<void> _rafraichir() async {
    try {
      final demande = await ApiService.detailDemande(widget.demandeId);
      if (!mounted) return;

      final nouveauStatut = demande['statut']?.toString() ?? _statutBrut;
      final prixRaw = demande['prix_estime'];

      var depart = _positionDepart;
      final departLat = demande['depart_lat'];
      final departLng = demande['depart_lng'];
      if (departLat != null && departLng != null) {
        depart = LatLng(
          (departLat as num).toDouble(),
          (departLng as num).toDouble(),
        );
      }

      // Adresse du départ choisi (vide : la position du client), pour
      // relancer la même course après « Aucun chauffeur trouvé ».
      final departAdresse = demande['depart_adresse']?.toString().trim() ?? '';

      var destination = _positionDestination;
      final destLat = demande['destination_lat'];
      final destLng = demande['destination_lng'];
      if (destLat != null && destLng != null) {
        destination = LatLng(
          (destLat as num).toDouble(),
          (destLng as num).toDouble(),
        );
      }

      setState(() {
        _statutBrut = nouveauStatut;
        _chauffeurBrut = demande['chauffeur'] as Map<String, dynamic>?;
        _prixEstime =
            prixRaw is int ? prixRaw : int.tryParse(prixRaw?.toString() ?? '');
        _positionDepart = depart;
        _departAdresse = departAdresse;
        _positionDestination = destination;
        _paye = demande['paye'] as bool? ?? false;
        _annulationGratuiteSecondes = (demande['annulation_gratuite_secondes'] as num?)?.toInt();
        _penaliteAnnulationTardive = (demande['penalite_annulation_tardive'] as num?)?.toInt() ?? 0;
        _dejaNote = demande['deja_note'] as bool? ?? false;
        _contreOffre = nouveauStatut == 'contre_offre'
            ? ContreOffreClient.depuisJson(demande['contre_offre'], demande: demande)
            : null;
        _secondesContreOffre = _contreOffre?.secondesRestantes ?? 0;
      });
      _synchroniserMinuterieContreOffre();

      // La course a été annulée (par le chauffeur, un opérateur, ou par
      // l'utilisateur lui-même ailleurs) : SuiviCourseScreen ne modélise
      // aucun état "annulée" (voir rapport), donc on quitte l'écran plutôt
      // que d'afficher un état trompeur.
      if (nouveauStatut == 'annule') {
        _timerPolling?.cancel();
        unawaited(CoursesEnCours.effacerCourse(widget.demandeId));
        if (demande['aucun_chauffeur_trouve'] == true) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _afficherAucunChauffeurTrouve();
          });
          return;
        }
        // Demande ciblée sans suite : pas « annulée » pour le client, qui
        // choisit un autre chauffeur (ni pénalité, ni annulation comptée).
        final issue = issueChoixCiblee(demande);
        if (issue != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _terminerChoixSansSuite(issue);
          });
          return;
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Cette course a été annulée.')),
          );
          Navigator.of(context).popUntil((route) => route.isFirst);
        });
        return;
      }

      // Le conducteur a signalé l'arrivée (terminer_course, indépendant du
      // paiement — voir trajets/views.py) : on arrête le polling, le reste
      // (paiement, notation) est piloté par action utilisateur.
      if (nouveauStatut == 'termine') {
        _timerPolling?.cancel();
        unawaited(CoursesEnCours.effacerCourse(widget.demandeId));
      }

      // client_a_bord : le suivi GPS continue, c'est la 2e jambe du trajet.
      if (nouveauStatut == 'en_route' || nouveauStatut == 'client_a_bord') {
        _demarrerSuiviPosition();
      } else if (_suiviPositionDemarre) {
        _arreterSuiviPosition();
        if (mounted) setState(() => _positionChauffeur = null);
      }

      if (_statutItineraireCharge != nouveauStatut) {
        _statutItineraireCharge = nouveauStatut;
        // Nouvelle étape : l'ancien temps ne vaut plus rien. Il est
        // recalculé dès qu'on connaît la vraie position du chauffeur.
        setState(() {
          _minutesAvantArrivee = null;
          _distanceKm = null;
          _itineraire = const [];
          _positionItineraire = null;
        });
        unawaited(_mettreAJourItineraire(force: true));
      }
    } catch (e) {
      debugPrint('[SuiviCoursePage] Erreur rafraîchissement demande : $e');
    }
  }

  /// Connecte le WebSocket de localisation (LocationConsumer côté backend)
  /// dès que le conducteur est en route, pour faire bouger le marqueur en
  /// temps réel sur la carte.
  void _demarrerSuiviPosition() {
    if (_suiviPositionDemarre || !_enPremierPlan) return;
    _suiviPositionDemarre = true;
    _suiviConnecte = null; // connexion en cours

    _locationService.ecouterPosition(
      '${widget.demandeId}',
      (lat, lng) {
        if (!mounted) return;
        final maintenant = DateTime.now();
        final precedente = _dernierePositionLe;
        final recue = LatLng(lat, lng);
        setState(() {
          // Sur le tracé (à moins de 30 m), le véhicule suit la route au lieu
          // de couper les virages ; ailleurs, sa position réelle.
          _positionChauffeur = projeterSurTrace(recue, _itineraire) ?? recue;
          _glissementChauffeur = dureeGlissementPour(
            precedente == null ? null : maintenant.difference(precedente),
          );
          _dernierePositionLe = maintenant;
        });
        unawaited(_mettreAJourItineraire());
      },
      onConnexion: (connecte) {
        if (mounted) setState(() => _suiviConnecte = connecte);
      },
    );
    // Réévalue « position périmée » même quand plus rien n'arrive.
    _timerFraicheur ??= Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted) setState(() {});
    });
  }

  void _arreterSuiviPosition() {
    _locationService.arreter();
    _suiviPositionDemarre = false;
    _suiviConnecte = null;
    _timerFraicheur?.cancel();
    _timerFraicheur = null;
  }

  LatLng? get _pointCible =>
      _statutBrut == 'client_a_bord' ? _positionDestination : _positionDepart;

  /// Temps et distance depuis la VRAIE position du chauffeur, jamais depuis
  /// le point de prise en charge : sans position, aucun temps affiché
  /// (l'ancien calcul partait du départ vers lui-même → « 0 min · 0 m »).
  Future<void> _mettreAJourItineraire({bool force = false}) async {
    final origine = _positionChauffeur;
    final cible = _pointCible;
    if (origine == null || cible == null || _calculItineraireEnCours) return;
    if (!force && _positionItineraire != null && _itineraireCalculeLe != null) {
      final bouge = const Distance().as(LengthUnit.Meter, _positionItineraire!, origine);
      final age = DateTime.now().difference(_itineraireCalculeLe!);
      if (bouge < _deplacementRecalcul && age < _ageMaxItineraire) return;
    }
    _calculItineraireEnCours = true;
    _positionItineraire = origine;
    _itineraireCalculeLe = DateTime.now();
    try {
      final r = await RoutingService.calculerItineraire(depart: origine, arrivee: cible);
      // OSRM indisponible : on garde la dernière valeur connue (ou rien).
      if (!mounted || r == null) return;
      setState(() {
        _itineraire = r.trace;
        _minutesAvantArrivee = r.minutes;
        _distanceKm = r.km;
      });
    } finally {
      _calculItineraireEnCours = false;
    }
  }

  /// Bandeau sur la carte : jamais un marqueur figé sans explication.
  String? get _etatSuivi => etatSuiviChauffeur(
        suiviDemarre: _suiviPositionDemarre,
        connecte: _suiviConnecte,
        dernierePositionLe: _dernierePositionLe,
        positionConnue: _positionChauffeur != null,
        maintenant: DateTime.now(),
        ageMax: _ageMaxPosition,
      );

  // ─── Mapping vers le widget présentationnel ────────────────────────────

  StatutCourse get _statut => switch (_statutBrut) {
        'en_recherche' => StatutCourse.recherche,
        'chauffeur_trouve' => StatutCourse.acceptee,
        'en_route' => StatutCourse.enRoute,
        'client_a_bord' => StatutCourse.aBord,
        'termine' => StatutCourse.terminee,
        _ => StatutCourse.recherche,
      };

  ChauffeurCourse? get _chauffeur {
    final c = _chauffeurBrut;
    if (c == null) return null;

    // Libellé dédupliqué du serveur (Chauffeur.vehicule_libelle) ; repli
    // sur la même règle côté app si un serveur plus ancien ne l'envoie pas.
    final vehiculeServeur = c['vehicule']?.toString().trim() ?? '';
    final vehicule = vehiculeServeur.isNotEmpty
        ? vehiculeServeur
        : libelleVehicule(c['marque']?.toString(), c['modele']?.toString());
    final noteRaw = c['note'];
    final nombreCoursesRaw = c['nombre_courses'];

    return ChauffeurCourse(
      nomCourt: c['nom']?.toString() ?? 'Conducteur',
      plaque: c['plaque']?.toString() ?? '',
      urlPhoto: c['photo_profil']?.toString(),
      note: noteRaw == null ? null : double.tryParse(noteRaw.toString()),
      nombreCourses: nombreCoursesRaw is int
          ? nombreCoursesRaw
          : int.tryParse(nombreCoursesRaw?.toString() ?? ''),
      vehicule: vehicule,
      couleurVehicule: couleurVehicule(c['couleur'] as String?),
      couleurLibelle: couleurVehiculeFeminin(c['couleur'] as String?),
    );
  }

  // ─── Actions ────────────────────────────────────────────────────────────

  Future<void> _annuler() async {
    if (_annulationEnCours) return;
    // Sans information du serveur sur une course acceptée (ancien backend) : pas
    // de « gratuite » annoncée. Le serveur reste seul à décider.
    final motif = await afficherDialogueAnnulationCourse(
      context,
      secondesGratuites:
          _annulationGratuiteSecondes ?? (_statutBrut == 'en_route' ? 0 : null),
      penaliteTardive: _penaliteAnnulationTardive,
    );
    if (motif == null || !mounted) return;

    _annulationEnCours = true;
    try {
      final reponse = await ApiService.annulerDemande(widget.demandeId, motif: motif);
      _timerPolling?.cancel();
      unawaited(CoursesEnCours.effacerCourse(widget.demandeId));
      if (!mounted) return;
      final penalite = reponse['penalite'] as int? ?? 0;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            penalite > 0
                ? 'Course annulée. Pénalité : ${formaterFcfa(penalite)}'
                : 'Course annulée.',
          ),
        ),
      );
      Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceAll('Exception: ', ''))),
      );
    } finally {
      _annulationEnCours = false;
    }
  }

  Future<void> _payer(MoyenPaiement moyen) async {
    if (moyen == MoyenPaiement.especes) {
      // Aucun endpoint de paiement en espèces côté backend — payer_demande
      // débite uniquement le portefeuille Taama (voir trajets/views.py).
      // Marquer `paye` ici serait un faux succès : le montant ne serait
      // jamais réellement encaissé côté serveur.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Le paiement en espèces n\'est pas encore pris en charge par l\'application.',
          ),
        ),
      );
      return;
    }

    setState(() => _paiementEnCours = true);
    try {
      await ApiService.payerDemande(widget.demandeId);
      if (!mounted) return;
      setState(() => _paiementEnCours = false);
      // Resynchronise dejaPayee/soldeFcfa depuis le serveur plutôt que de
      // les déduire localement (voir brief).
      await Future.wait([_rafraichir(), _chargerSolde()]);
    } catch (e) {
      if (!mounted) return;
      setState(() => _paiementEnCours = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Erreur lors du paiement')),
      );
    }
  }

  Future<void> _noter(int etoiles, String? commentaire) async {
    setState(() => _noteEnCours = true);
    try {
      await ApiService.noterChauffeurDemande(
        widget.demandeId,
        etoiles,
        commentaire ?? '',
      );
      if (!mounted) return;
      setState(() => _noteEnCours = false);
      await _rafraichir();
    } catch (e) {
      if (!mounted) return;
      setState(() => _noteEnCours = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Erreur lors de l\'envoi de la note')),
      );
    }
  }

  /// La recherche a dépassé son délai côté serveur. Réessayer repart d'une
  /// nouvelle estimation : un nouveau prix, jamais l'ancien devis.
  /// Le chauffeur choisi ne fait pas la course : message, puis retour au
  /// choix (ou à l'accueil si la course a été reprise depuis l'accueil).
  void _terminerChoixSansSuite(String issue) {
    final texte = messageChoixSansSuite(issue, widget.chauffeurChoisi);
    if (texte != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(texte)));
    }
    if (widget.retourAuChoix) {
      Navigator.of(context).pop(SuiviCoursePage.resultatChoixSansSuite);
    } else {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  /// Même trajet que cette course : départ choisi (adresse et point de la
  /// demande), ou « Ma position » si le client partait de chez lui ; jamais
  /// le GPS à la place d'un départ choisi.
  TrajetChoisi _trajetARelancer() {
    final depart = _positionDepart;
    final destination = _positionDestination;
    return TrajetChoisi(
      depart: _departAdresse.isNotEmpty && depart != null
          ? PointTrajet.lieu(DestinationChoisie(_departAdresse, lat: depart.latitude, lng: depart.longitude))
          : const PointTrajet.maPosition(),
      // Point de la demande, même si c'était la position du client à
      // l'aller : la destination ne bouge pas avec le téléphone.
      destination: PointTrajet.lieu(
        DestinationChoisie(widget.destination, lat: destination?.latitude, lng: destination?.longitude),
      ),
    );
  }

  Future<void> _afficherAucunChauffeurTrouve() async {
    if (_aucunChauffeurAffiche) return;
    _aucunChauffeurAffiche = true;
    final reessayer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogue) => AlertDialog(
        title: const Text('Aucun chauffeur trouvé'),
        content: const Text('Aucun chauffeur n’est disponible près de vous pour le moment. Rien ne vous a été facturé.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogue, false),
            child: const Text('Fermer'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogue, true),
            child: const Text('Réessayer'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (reessayer == true) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => EcranDemandeInstantanee(trajet: _trajetARelancer())),
      );
    } else {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  void _ouvrirChat() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EcranChat(
          roomName: 'demande_${widget.demandeId}',
          titreConversation: _chauffeurBrut?['nom']?.toString() ?? 'Conducteur',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: ConfigApp.paiementActif,
      builder: (context, paiementActif, _) => _ecran(context, paiementActif),
    );
  }

  Widget _ecran(BuildContext context, bool paiementActif) {
    final ecran = SuiviCourseScreen(
      statut: _statut,
      chauffeur: _chauffeur,
      mapController: _mapController,
      // ⚠️ L'API ne renvoie aucune adresse textuelle de départ (seulement
      // depart_lat/depart_lng) — voir DemandeInstantaneeSerializer. Libellé
      // générique plutôt qu'une adresse inventée (voir rapport).
      depart: 'Point de départ',
      arrivee: widget.destination,
      prixFcfa: _prixEstime ?? 0,
      soldeFcfa: _soldeFcfa,
      paiementActif: paiementActif,
      positionClient: _positionDepart,
      positionDestination: _positionDestination,
      positionChauffeur: _positionChauffeur,
      glissementChauffeur: _glissementChauffeur,
      itineraire: _itineraire,
      minutesAvantArrivee: _minutesAvantArrivee,
      distanceKm: _distanceKm,
      // Aucune phrase de situation calculée côté serveur pour l'instant —
      // jamais de texte inventé côté app. Seule exception, un fait connu :
      // le chauffeur que le client vient de choisir, tant qu'il n'a pas
      // répondu (le serveur masque la proposition : statut « recherche »).
      phraseSituation: widget.chauffeurChoisi != null && _statut == StatutCourse.recherche
          ? 'Demande envoyée à ${widget.chauffeurChoisi}'
          : null,
      etatSuivi: _etatSuivi,
      onRetour: () => Navigator.of(context).maybePop(),
      onSos: () => afficherDialogueSOS(context, demandeId: widget.demandeId),
      // Partage masqué : aucun suivi public côté serveur (pas de bouton inerte).
      onPartager: null,
      onRecentrer: _positionDepart == null
          ? null
          : () => _mapController.move(_positionDepart!, 15.5),
      onAnnuler: _annuler,
      onAppeler: null, // ChauffeurSerializer n'expose aucun téléphone (voir rapport)
      onMessage: _chauffeurBrut == null ? null : _ouvrirChat,
      paiementEnCours: _paiementEnCours,
      dejaPayee: _paye,
      onPayer: paiementActif ? _payer : null,
      noteEnCours: _noteEnCours,
      dejaNotee: _dejaNote,
      onNoter: _noter,
      onTerminer: () => Navigator.of(context).popUntil((route) => route.isFirst),
    );

    // Prix proposé par un chauffeur : la course attend ma réponse, par-dessus
    // l'écran de recherche.
    final offre = _contreOffre;
    if (offre == null) return ecran;
    return Stack(
      children: [
        ecran,
        const Positioned.fill(child: ColoredBox(color: TaamaColors.voile)),
        Positioned(
          left: TaamaSpacing.lg,
          right: TaamaSpacing.lg,
          bottom: 0,
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: TaamaSpacing.lg),
            child: CarteContreOffre(
              offre: offre,
              secondesRestantes: _secondesContreOffre,
              reponseEnCours: _reponseContreOffre,
              paiement: ConfigApp.paiementActif.value ? 'Portefeuille' : 'Espèces',
              onAccepter: () => _repondreContreOffre(accepter: true),
              onRefuser: () => _repondreContreOffre(accepter: false),
            ),
          ),
        ),
      ],
    );
  }

  /// Décompte local entre deux rafraîchissements (recalé sur le serveur à
  /// chacun) ; arrêté dès qu'il n'y a plus de proposition.
  void _synchroniserMinuterieContreOffre() {
    if (_contreOffre == null) {
      _timerContreOffre?.cancel();
      _timerContreOffre = null;
      return;
    }
    _timerContreOffre ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _secondesContreOffre <= 0) return;
      setState(() => _secondesContreOffre--);
    });
  }

  Future<void> _repondreContreOffre({required bool accepter}) async {
    final offre = _contreOffre;
    if (offre == null || _reponseContreOffre != null) return;
    setState(() => _reponseContreOffre = accepter);
    final prixStandard = formaterFcfa(offre.prixActuel);
    try {
      final code = await ApiService.repondreContreOffre(widget.demandeId, accepter: accepter);
      if (!mounted) return;
      final message = switch (code) {
        null => accepter ? null : 'Nous cherchons un autre chauffeur au prix de $prixStandard.',
        'CHAUFFEUR_INDISPONIBLE' => 'Ce chauffeur n’est plus disponible : nous en cherchons un autre au prix de $prixStandard.',
        'CONTRE_OFFRE_EXPIREE' => 'Délai dépassé : nous cherchons un autre chauffeur au prix de $prixStandard.',
        _ => 'Cette proposition n’est plus valable.',
      };
      if (message != null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
      await _rafraichir();
    } catch (e) {
      debugPrint('[SuiviCoursePage] Réponse au prix proposé : ${e.runtimeType}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Réponse non envoyée : vérifie ta connexion et réessaie.')),
      );
    } finally {
      if (mounted) setState(() => _reponseContreOffre = null);
    }
  }
}
