import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import '../config/app_config.dart';
import '../features/recherche_chauffeur/chauffeur_proche.dart';
import '../features/recherche_chauffeur/chauffeurs_proches_api.dart';
import '../features/recherche_chauffeur/recherche_chauffeur_screen.dart';
import '../models/service_course.dart';
import '../services/api_service.dart';
import '../services/config_app.dart';
import '../services/courses_en_cours.dart';
import '../services/recherche_lieux.dart';
import '../services/routing_service.dart';
import '../theme/taama_theme.dart';
import '../utils/format.dart';
import '../widgets/couche_carte_taama.dart';
import '../carte/fond_carte.dart';
import '../widgets/choix_mode_chauffeur.dart';
import '../widgets/choix_offre.dart';
import '../widgets/taama/vehicule_vu_dessus.dart';
import '../widgets/widget_choix_vehicule.dart';
import 'home/home_models.dart' show ConducteurProche;
import 'course/suivi_course_page.dart';
import 'recherche_screen.dart';

/// Écran de demande instantanée : prix du trajet choisi (départ et
/// destination de l'écran de recherche, chiffrés par le serveur), puis le
/// passager choisit son véhicule et l'app cherche un conducteur disponible.
/// Le GPS n'est lu que pour un bout « Ma position » : un départ choisi fait
/// seul le prix, l'approche, les véhicules proches et le radar.
///
/// Style v4 (TaamaColors / TaamaText) : carte en haut, feuille arrondie en
/// dessous, cohérent avec l'accueil et la recherche. La LOGIQUE est inchangée
/// — prix exclusivement serveur, gestion du devis expiré, code promo validé
/// côté serveur.
/// Type de chauffeur à montrer sur la carte pour ce service, ou null si le
/// client ne peut pas choisir son chauffeur (Confort, 4x4, tricycle : le
/// serveur refuse, CHOIX_CHAUFFEUR_SERVICE).
TypeVehicule? typeRadarPourService(ServiceCourse service) {
  if (service.necessiteClimatisation) return null;
  return switch (service.typeVehicule) {
    'MOTO' => TypeVehicule.moto,
    'BERLINE' => TypeVehicule.voiture,
    _ => null,
  };
}

/// Devis utilisé pour la commande en cours : renouvelé si le serveur le
/// déclare expiré pendant que le client choisit son chauffeur.
class _DevisEnCours {
  _DevisEnCours(this.id, this.prix);

  int id;
  int? prix;
}

enum _MotifSortie { envoyee, plusProche, fonctionCoupee, prixRefuse, demandeEnCours }

/// Comment l'écran de la carte a été quitté (null : bouton retour).
class _SortieCarte {
  const _SortieCarte(this.motif, [this.demande, this.chauffeur]);

  final _MotifSortie motif;
  final Map<String, dynamic>? demande;
  final ChauffeurProche? chauffeur;
}

class EcranDemandeInstantanee extends StatefulWidget {
  /// Départ et destination. Un lieu sans coordonnées (saisie libre) est
  /// géocodé (Nominatim) ; « Ma position » est lue au GPS.
  final TrajetChoisi trajet;
  final String? typePreselectionne;

  const EcranDemandeInstantanee({
    super.key,
    required this.trajet,
    this.typePreselectionne,
  });

  @override
  State<EcranDemandeInstantanee> createState() =>
      _EcranDemandeInstantaneeState();
}

class _EcranDemandeInstantaneeState
    extends State<EcranDemandeInstantanee> {
  late TrajetChoisi _trajet = widget.trajet;
  bool _calcul = true;

  // Chaque changement de trajet, d'arrêt ou nouveau calcul prend un numéro :
  // seule la réponse du dernier s'applique. Deux inversions rapides ne
  // peuvent jamais afficher le prix (ni garder le devis) du mauvais sens.
  int _generation = 0;
  bool _enChargement = false;
  double? _distanceKm;
  String? _erreur;
  // Devis reçus du serveur (POST /trajets/estimer/) — plus aucun prix
  // calculé côté client : ce que cette liste contient est ce qui s'affiche,
  // point final. Null tant qu'aucune estimation n'a réussi ; jamais vide-
  // par-erreur silencieuse (voir _recalculerEstimation, _erreur distingue
  // "en cours"/"échoué" de "0 service dispo").
  List<ServiceCourse>? _services;
  // Point de départ du trajet (lieu choisi, ou GPS pour « Ma position ») —
  // figé sur le devis par le serveur, d'où il sert au chauffeur le plus
  // proche, au radar et à la navigation.
  double? _departLat;
  double? _departLng;
  // Position GPS de la destination géocodée — déjà calculée juste en
  // dessous pour l'estimation de distance/prix, transmise en plus à la
  // création de la demande pour guider la 2e jambe de navigation du
  // conducteur (client à bord -> destination).
  double? _destinationLat;
  double? _destinationLng;

  // Durée du trajet (OSRM, sans arrêt), pour l'arrivée estimée et l'heure
  // de dépose du choix de catégorie. Null : inconnue, jamais inventée.
  int? _dureeTrajetMin;

  // Véhicules proches du départ (même route, mêmes règles que l'accueil :
  // pseudonymes, positions arrondies), relus toutes les 20 s tant que
  // l'écran est ouvert. Un échec garde la liste précédente, en silence.
  List<ConducteurProche> _vehiculesProches = const [];
  Timer? _minuteurVehicules;

  // Code promo — validé côté serveur avant confirmation (aperçu, ne
  // consomme aucun quota) ; la réduction réellement appliquée dépend du
  // véhicule choisi ensuite dans le bottom sheet et n'est recalculée
  // qu'à la création finale (voir _confirmer), toujours côté serveur.
  final TextEditingController _codePromoCtrl = TextEditingController();
  bool _verificationCodePromoEnCours = false;
  bool? _codePromoValide;
  int? _reductionCodePromo;
  String? _erreurCodePromo;

  // Arrêts intermédiaires — MVP volontairement simple : quand des arrêts
  // sont présents, on force le flux statique (Voiture/Moto, jamais le
  // catalogue TypeService dynamique) et on n'utilise plus le détail de prix
  // backend (calculé uniquement pour un trajet à 2 points), pour ne jamais
  // afficher un prix qui sous-estimerait celui réellement facturé à la
  // création (voir _recalculerEstimation et _confirmer).
  static const int _maxArrets = 3;
  final List<Map<String, dynamic>> _arrets = [];
  bool _recalculEnCours = false;

  @override
  void initState() {
    super.initState();
    _calculerDistanceAuto();
  }

  /// Texte de destination envoyé au serveur et lu par le chauffeur.
  String get _texteDestination => _trajet.destination.lieu?.nom ?? destinationPositionDuClient;

  /// Adresse du départ pour le serveur : vide pour « Ma position ».
  String get _adresseDepart => _trajet.depart.lieu?.nom ?? '';

  /// « À partir de » (voir prixAPartirDe) : affiché avec ou sans chauffeur,
  /// sert aussi de référence à
  /// l'aperçu de réduction du code promo (la réduction réelle dépend du
  /// service choisi ensuite dans le sheet, revalidée à la création).
  int? get _prixReference => prixAPartirDe(
        _services ?? const [],
        typePreselectionne: widget.typePreselectionne,
      );

  /// Purement informatif : commander dépend de _peutCommander.
  bool get _chauffeurDisponible => chauffeurDisponible(
        _services ?? const [],
        typePreselectionne: widget.typePreselectionne,
      );

  bool get _peutCommander => peutCommander(
        _services ?? const [],
        typePreselectionne: widget.typePreselectionne,
      );

  Future<void> _verifierCodePromo() async {
    final code = _codePromoCtrl.text.trim();
    if (code.isEmpty) return;
    final prixReference = _prixReference;
    if (prixReference == null) return;

    setState(() {
      _verificationCodePromoEnCours = true;
      _codePromoValide = null;
      _erreurCodePromo = null;
    });
    try {
      final resultat = await ApiService.validerCodePromo(
        code: code,
        prix: prixReference,
      );
      if (!mounted) return;
      setState(() {
        _codePromoValide = true;
        _reductionCodePromo = resultat['reduction'] as int?;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _codePromoValide = false;
        _erreurCodePromo = e.toString().replaceAll('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _verificationCodePromoEnCours = false);
    }
  }

  /// Points du trajet : un lieu choisi garde ses coordonnées (ou est
  /// géocodé), « Ma position » seule lit le GPS. Jamais de point inventé :
  /// un échec est un état d'erreur explicite.
  Future<void> _calculerDistanceAuto() async {
    final generation = ++_generation;
    setState(() {
      _calcul = true;
      _erreur = null;
      _invaliderDevis();
    });
    try {
      final trajet = _trajet;
      final Position? gps = trajet.utiliseLeGps ? await _positionGps() : null;
      if (!mounted || generation != _generation) return;
      if (trajet.utiliseLeGps && gps == null) {
        setState(() {
          _services = null;
          _distanceKm = null;
          _erreur = 'Impossible de te localiser — réessaie';
        });
        return;
      }
      final depart = await _pointDe(trajet.depart, gps);
      final destination = await _pointDe(trajet.destination, gps);
      if (!mounted || generation != _generation) return;
      if (depart == null) {
        setState(() {
          _services = null;
          _distanceKm = null;
          _erreur = 'Départ introuvable — réessaie';
        });
        return;
      }

      setState(() {
        _departLat = depart.latitude;
        _departLng = depart.longitude;
        // Ne renseigne _destinationLat/Lng QUE si le géocodage a réussi —
        // ne doivent JAMAIS pointer vers le centre de Bamako par défaut, ça
        // guiderait le conducteur au mauvais endroit.
        _destinationLat = destination?.latitude;
        _destinationLng = destination?.longitude;
      });

      _suivreVehiculesProches();
      await _recalculerEstimation(generation: generation);
    } finally {
      // Toujours exécuté : le spinner du calcul ne doit jamais rester
      // affiché indéfiniment. Un calcul plus récent gère le sien.
      if (mounted && generation == _generation) setState(() => _calcul = false);
    }
  }

  /// Plus aucun devis utilisable ni prix affiché : à appeler (dans un
  /// setState) dès que le trajet ou les arrêts changent, AVANT la réponse du
  /// serveur. Le bouton reste grisé jusqu'au nouveau devis.
  void _invaliderDevis() {
    _services = null;
    _distanceKm = null;
    _dureeTrajetMin = null;
    // L'aperçu du code promo portait sur l'ancien prix (le serveur revalide
    // de toute façon à la création).
    _codePromoValide = null;
    _reductionCodePromo = null;
    _erreurCodePromo = null;
  }

  /// Nouveau trajet (modifié dans la recherche, ou inversé) : tout est
  /// recalculé à partir de lui, et le devis précédent ne sert plus jamais.
  void _changerTrajet(TrajetChoisi nouveau, {bool inverserArrets = false}) {
    setState(() {
      _trajet = nouveau;
      if (inverserArrets) {
        final arrets = _arrets.reversed.toList();
        _arrets
          ..clear()
          ..addAll(arrets);
      }
      // Les points et les véhicules de l'ancien départ disparaissent tout de
      // suite de la carte.
      _departLat = null;
      _departLng = null;
      _destinationLat = null;
      _destinationLng = null;
      _vehiculesProches = const [];
    });
    _calculerDistanceAuto();
  }

  /// Départ ou destination touché : la recherche s'ouvre sur ce champ.
  Future<void> _modifierTrajet(ChampTrajet champ) async {
    final nouveau = await Navigator.push<TrajetChoisi>(
      context,
      MaterialPageRoute(builder: (_) => EcranRecherche(trajetInitial: _trajet, champInitial: champ)),
    );
    if (nouveau == null || !mounted) return;
    _changerTrajet(nouveau);
  }

  void _inverserTrajet() => _changerTrajet(_trajet.inverse(), inverserArrets: true);

  bool get _trajetModifiable => !_enChargement && !_recalculEnCours;

  /// Position du téléphone, seulement pour un bout « Ma position ». Null si
  /// refusée ou introuvable.
  Future<Position?> _positionGps() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          timeLimit: Duration(seconds: 8),
        ),
      );
    } catch (_) {
      return null;
    }
  }

  Future<LatLng?> _pointDe(PointTrajet point, Position? gps) async {
    final lieu = point.lieu;
    if (lieu == null) return gps == null ? null : LatLng(gps.latitude, gps.longitude);
    final lat = lieu.lat, lng = lieu.lng;
    if (lat != null && lng != null) return LatLng(lat, lng);
    return _geocoder(lieu.nom);
  }

  /// Durée du trajet, sans bloquer l'écran ni le prix : seulement sans arrêt
  /// (avec arrêts, l'itinéraire se découpe en jambes : pas d'heure affichée).
  Future<void> _chargerDureeTrajet() async {
    final dLat = _departLat, dLng = _departLng, aLat = _destinationLat, aLng = _destinationLng;
    if (_arrets.isNotEmpty || dLat == null || dLng == null || aLat == null || aLng == null) {
      if (mounted && _dureeTrajetMin != null) setState(() => _dureeTrajetMin = null);
      return;
    }
    final generation = _generation;
    final duree = await RoutingService.dureeMinutesVers(
      depart: LatLng(dLat, dLng),
      arrivee: LatLng(aLat, aLng),
    );
    if (mounted && generation == _generation) setState(() => _dureeTrajetMin = duree);
  }

  /// Géocode un texte d'adresse via Nominatim (OSM, gratuit) — `null` si
  /// introuvable ou en cas d'erreur réseau, jamais d'exception.
  Future<LatLng?> _geocoder(String texte) async {
    try {
      final reponse = await http.get(uriGeocodage(texte), headers: {
        'User-Agent': AppConfig.userAgentHttp,
      }).timeout(const Duration(seconds: 10));
      if (reponse.statusCode == 200) {
        final res = jsonDecode(reponse.body) as List;
        if (res.isNotEmpty) {
          return LatLng(
            double.parse(res[0]['lat'].toString()),
            double.parse(res[0]['lon'].toString()),
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Recalcule les devis pour le trajet complet (départ -> arrêts ->
  /// destination) — appelée après le calcul initial et à chaque ajout/retrait
  /// d'arrêt. Prix et distance viennent EXCLUSIVEMENT du serveur
  /// (POST /trajets/estimer/, voir ApiService.estimerCourse) : aucune
  /// formule locale, aucun repli sur une estimation approximative — un
  /// échec réseau/HTTP est un état d'erreur explicite (_erreur), jamais un
  /// prix fabriqué sur lequel le client pourrait confirmer une course.
  ///
  /// [generation] : celle du calcul appelant ; sans, un nouveau numéro. Le
  /// devis précédent est retiré dès l'appel : pendant le calcul, « Calcul du
  /// prix… » et le bouton grisé, jamais l'ancien prix.
  Future<void> _recalculerEstimation({int? generation}) async {
    final numero = generation ?? ++_generation;
    if (_departLat == null || _departLng == null) return;
    if (_destinationLat == null || _destinationLng == null) {
      if (!mounted) return;
      setState(() {
        _services = null;
        _distanceKm = null;
        _erreur = 'Destination introuvable — réessaie';
      });
      return;
    }

    setState(() {
      _calcul = true;
      _erreur = null;
      _invaliderDevis();
    });
    try {
      final services = await ApiService.estimerCourse(
        departLat: _departLat!, departLng: _departLng!,
        arriveeLat: _destinationLat!, arriveeLng: _destinationLng!,
        arrets: _arrets,
        departAdresse: _adresseDepart,
      );
      // Réponse d'un trajet qui n'est plus le bon : ignorée.
      if (!mounted || numero != _generation) return;
      setState(() {
        _services = services;
        // Même distance sur chaque entrée (un seul trajet estimé) — voir
        // le commentaire de estimer_course, backend.
        _distanceKm = services.isNotEmpty ? services.first.distanceKm : null;
        _erreur = null;
      });
      _chargerDureeTrajet();
    } on EstimationIndisponibleException catch (e) {
      if (!mounted || numero != _generation) return;
      setState(() {
        _services = null;
        _distanceKm = null;
        // Hors de la zone desservie : le message du serveur, tel quel.
        _erreur = e.horsZone ? e.message : 'Impossible de calculer le prix — réessaie';
      });
      debugPrint('[Resultats] estimerCourse KO : $e');
    } finally {
      if (mounted && numero == _generation) setState(() => _calcul = false);
    }
  }

  Future<void> _ajouterArret() async {
    if (_arrets.length >= _maxArrets) return;
    final resultat = await Navigator.push<DestinationChoisie>(
      context,
      MaterialPageRoute(builder: (context) => const EcranRecherche.unLieu()),
    );
    if (resultat == null || resultat.nom.trim().isEmpty || !mounted) return;

    setState(() => _recalculEnCours = true);
    try {
      final latConnue = resultat.lat;
      final lngConnue = resultat.lng;
      final point = latConnue != null && lngConnue != null
          ? LatLng(latConnue, lngConnue)
          : await _geocoder(resultat.nom);
      if (!mounted) return;
      if (point == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Adresse introuvable : ${resultat.nom}')),
        );
        return;
      }

      setState(() {
        _arrets.add({
          'adresse': resultat.nom,
          'latitude': point.latitude,
          'longitude': point.longitude,
        });
      });
      await _recalculerEstimation();
    } finally {
      if (mounted) setState(() => _recalculEnCours = false);
    }
  }

  Future<void> _supprimerArret(int index) async {
    setState(() => _arrets.removeAt(index));
    await _recalculerEstimation();
  }

  Future<void> _confirmer() async {
    final services = _services;
    if (_distanceKm == null || services == null || services.isEmpty) {
      // Ne devrait pas arriver (bouton désactivé tant que _services est
      // null/vide), mais jamais un no-op silencieux si ça se produit quand même.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Prix non disponible, réessaie dans un instant.')),
      );
      return;
    }

    // « Commander pour un proche » (pas encore actif) : ici, si
    // !_trajet.depart.estMaPosition, la question « Pour toi ou pour quelqu'un
    // d'autre ? » viendra avant le choix du véhicule.
    final choix = await afficherChoixVehicule(
      context,
      destination: _texteDestination,
      distanceKm: _distanceKm!,
      typePreselectionne: widget.typePreselectionne,
      services: services,
      dureeTrajetMinutes: _arrets.isEmpty ? _dureeTrajetMin : null,
    );
    if (choix == null || !mounted) return;

    // Offre du client : seulement si le serveur en a envoyé les limites pour
    // ce service (négociation allumée). Feuille fermée : rien n'est commandé.
    // Le choix du chauffeur se fait au même endroit (même prix).
    int? prixOffert;
    var choisirChauffeur = false;
    final service = services.where((s) => s.id == choix['type_service']).firstOrNull;
    final limites = service?.offre;
    final peutChoisir = service != null && _choixChauffeurPossible(service);
    if (service != null && limites != null) {
      final offre = await afficherChoixOffre(
        context,
        nomService: service.nom,
        limites: limites,
        choixChauffeur: peutChoisir,
      );
      if (offre == null || !mounted) return;
      prixOffert = offre.prix;
      choisirChauffeur = offre.choisirChauffeur;
    } else if (peutChoisir) {
      final choisir = await afficherChoixModeChauffeur(context, prix: choix['prix_estime'] as int?);
      if (choisir == null || !mounted) return;
      choisirChauffeur = choisir;
    }

    // Envoyé tel quel si non-vide, même si _verifierCodePromo n'a jamais été
    // appuyé — le serveur re-valide intégralement et rejette toute la
    // demande si le code est invalide (jamais une réduction silencieusement
    // ignorée, voir creer_demande_instantanee côté backend).
    final codePromoSaisi = _codePromoCtrl.text.trim();
    final codePromo = codePromoSaisi.isEmpty ? null : codePromoSaisi;

    if (choisirChauffeur && service != null) {
      await _choisirSonChauffeur(
        service: service,
        devis: _DevisEnCours(choix['devis_id'] as int, choix['prix_estime'] as int?),
        typeServiceId: choix['type_service'] as int,
        codePromo: codePromo,
        prixOffert: prixOffert,
      );
      return;
    }

    await _soumettre(
      devisId: choix['devis_id'] as int,
      typeServiceId: choix['type_service'] as int,
      prixAffiche: choix['prix_estime'] as int?,
      codePromo: codePromo,
      prixOffert: prixOffert,
    );
  }

  /// Choix du chauffeur possible : interrupteur du serveur allumé, Moto ou
  /// Berline sans climatisation, départ connu (centre de la carte, et point
  /// autour duquel le serveur retrouve le chauffeur choisi).
  bool _choixChauffeurPossible(ServiceCourse service) =>
      ConfigApp.choixChauffeur.value &&
      typeRadarPourService(service) != null &&
      _departLat != null &&
      _departLng != null;

  /// Le client choisit son chauffeur sur la carte. Même devis, même offre :
  /// même prix que « Le plus proche », toujours proposé sur la carte.
  Future<void> _choisirSonChauffeur({
    required ServiceCourse service,
    required _DevisEnCours devis,
    required int typeServiceId,
    required String? codePromo,
    required int? prixOffert,
  }) async {
    final sortie = await Navigator.push<_SortieCarte>(
      context,
      MaterialPageRoute(
        builder: (contexteCarte) => RechercheChauffeurScreen(
          repository: const ApiChauffeursProchesRepository(),
          positionDepart: GeoPoint(_departLat!, _departLng!),
          type: typeRadarPourService(service),
          prix: prixOffert ?? devis.prix,
          onChauffeurChoisi: (chauffeur) => _commanderAupres(
            contexteCarte,
            chauffeur,
            devis: devis,
            typeServiceId: typeServiceId,
            codePromo: codePromo,
            prixOffert: prixOffert,
          ),
          onPlusProche: () => Navigator.pop(contexteCarte, const _SortieCarte(_MotifSortie.plusProche)),
          onFonctionCoupee: () =>
              Navigator.pop(contexteCarte, const _SortieCarte(_MotifSortie.fonctionCoupee)),
        ),
      ),
    );
    // Retour sans rien choisir : le client reste sur son trajet.
    if (sortie == null || !mounted) return;
    switch (sortie.motif) {
      case _MotifSortie.envoyee:
        await _suivreDemandeCiblee(
          sortie.demande!,
          sortie.chauffeur!,
          typeServiceId: typeServiceId,
          prixDevis: devis.prix,
          codePromo: codePromo,
          prixOffert: prixOffert,
        );
      case _MotifSortie.plusProche:
        await _soumettre(
          devisId: devis.id, typeServiceId: typeServiceId, prixAffiche: devis.prix,
          codePromo: codePromo, prixOffert: prixOffert,
        );
      case _MotifSortie.fonctionCoupee:
        await ConfigApp.desactiverChoixChauffeur();
        if (!mounted) return;
        final plusProche = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: const Text(
              'Le choix du chauffeur n’est pas disponible pour le moment. '
              'Commander avec le plus proche, au même prix ?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annuler')),
              ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Commander')),
            ],
          ),
        );
        if (plusProche == true && mounted) {
          await _soumettre(
            devisId: devis.id, typeServiceId: typeServiceId, prixAffiche: devis.prix,
            codePromo: codePromo, prixOffert: prixOffert,
          );
        }
      case _MotifSortie.prixRefuse:
        await _recalculerEstimation();
      case _MotifSortie.demandeEnCours:
        // La course en cours est sur l'accueil.
        Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  /// Demande au chauffeur choisi. Rend à l'écran de la carte ce qu'il doit
  /// faire ; quitte la carte quand la suite se passe ailleurs.
  Future<IssueChoix> _commanderAupres(
    BuildContext contexteCarte,
    ChauffeurProche chauffeur, {
    required _DevisEnCours devis,
    required int typeServiceId,
    required String? codePromo,
    required int? prixOffert,
  }) async {
    void message(String texte) {
      if (contexteCarte.mounted) {
        ScaffoldMessenger.of(contexteCarte).showSnackBar(SnackBar(content: Text(texte)));
      }
    }

    IssueChoix quitter(_SortieCarte sortie) {
      if (contexteCarte.mounted) Navigator.pop(contexteCarte, sortie);
      return IssueChoix.quitte;
    }

    var dejaRelance = false;
    while (true) {
      try {
        final demande = await ApiService.creerDemandeInstantanee(
          destination: _texteDestination,
          devisId: devis.id,
          typeServiceId: typeServiceId,
          codePromo: codePromo,
          prixOffert: prixOffert,
          jetonChauffeur: chauffeur.jeton,
        );
        // Course en cours pour la déconnexion, même si l'écran est déjà fermé.
        final id = demande['id'];
        if (id is int) await CoursesEnCours.enregistrerCourse(id);
        return quitter(_SortieCarte(_MotifSortie.envoyee, demande, chauffeur));
      } on DevisExpireException catch (e) {
        // Le devis a dépassé ses 5 min pendant le choix : même règle que
        // _soumettre, une seule reprise, jamais sur un prix non validé.
        if (dejaRelance || !contexteCarte.mounted) {
          message('Le prix a expiré à nouveau — relance la recherche.');
          return quitter(const _SortieCarte(_MotifSortie.prixRefuse));
        }
        if (devis.prix == null || e.nouveauPrix != devis.prix) {
          final accepte = await _confirmerNouveauPrix(contexteCarte, e.nouveauPrix, devis.prix);
          if (accepte != true) return quitter(const _SortieCarte(_MotifSortie.prixRefuse));
        }
        devis
          ..id = e.nouveauDevisId
          ..prix = e.nouveauPrix;
        dejaRelance = true;
        // Nouvel envoi, même chauffeur (jeton expiré entre-temps : 410).
      } on ChoixChauffeurException catch (e) {
        switch (e.motif) {
          case MotifRefusChoix.chauffeurIndisponible:
            message('${e.message} Choisis-en un autre.');
            return IssueChoix.autreChauffeur;
          case MotifRefusChoix.limiteAtteinte:
            message(e.message);
            return IssueChoix.limiteAtteinte;
          case MotifRefusChoix.fonctionCoupee:
            return quitter(const _SortieCarte(_MotifSortie.fonctionCoupee));
        }
      } on DemandeDejaEnCoursException catch (e) {
        message(e.message);
        return quitter(const _SortieCarte(_MotifSortie.demandeEnCours));
      } catch (e) {
        // Réseau, délai : rien n'est perdu. Si la demande est quand même
        // partie, un nouvel essai reçoit 409 « déjà une course en cours ».
        message(e.toString().replaceAll('Exception: ', ''));
        return IssueChoix.erreur;
      }
    }
  }

  /// Demande ciblée envoyée : son suivi s'ouvre par-dessus cet écran. Si le
  /// chauffeur choisi ne fait pas la course, le suivi revient ici : nouveau
  /// devis (l'ancien a servi), puis la carte de nouveau, au même prix. Le
  /// serveur masque ce chauffeur 5 min.
  Future<void> _suivreDemandeCiblee(
    Map<String, dynamic> demande,
    ChauffeurProche chauffeur, {
    required int typeServiceId,
    required int? prixDevis,
    required String? codePromo,
    required int? prixOffert,
  }) async {
    final resultat = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => SuiviCoursePage(
          demandeId: demande['id'] as int,
          destination: _texteDestination,
          typeTransport: demande['type_transport'] as String,
          chauffeurChoisi: chauffeur.nomAffiche,
          retourAuChoix: true,
        ),
      ),
    );
    if (!mounted) return;
    if (resultat != SuiviCoursePage.resultatChoixSansSuite) {
      // Suivi fermé : la commande est derrière, plus rien à faire ici.
      Navigator.pop(context);
      return;
    }
    await _recalculerEstimation();
    if (!mounted) return;
    final service = _services?.where((s) => s.id == typeServiceId).firstOrNull;
    final devisId = service?.devisId;
    if (service == null || devisId == null || !_choixChauffeurPossible(service)) return;
    if (service.prix != prixDevis) {
      // Jamais de commande sur un prix que le client n'a pas revu.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Le prix a changé : vérifie-le avant de choisir.')),
      );
      return;
    }
    await _choisirSonChauffeur(
      service: service,
      devis: _DevisEnCours(devisId, service.prix),
      typeServiceId: typeServiceId,
      codePromo: codePromo,
      prixOffert: prixOffert,
    );
  }

  /// « Le prix a changé » : confirmation explicite avant de commander à un
  /// nouveau prix.
  Future<bool?> _confirmerNouveauPrix(BuildContext contexte, int nouveauPrix, int? prixAffiche) =>
      showDialog<bool>(
        context: contexte,
        builder: (ctx) => AlertDialog(
          title: const Text('Le prix a changé'),
          content: Text(
            prixAffiche != null
                ? 'Le prix est maintenant de ${formaterFcfa(nouveauPrix)} (au lieu de ${formaterFcfa(prixAffiche)}). Confirmer à ce nouveau prix ?'
                : 'Le prix est maintenant de ${formaterFcfa(nouveauPrix)}. Confirmer ?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuler'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirmer'),
            ),
          ],
        ),
      );

  /// Poste la demande avec ce devis. Si le devis a expiré ENTRE le choix du
  /// véhicule et cette confirmation, le serveur en renvoie un nouveau (même
  /// service/trajet, prix recalculé maintenant) : même prix -> on continue
  /// avec lui, sans rien redemander (rien n'a changé pour le client) ; prix
  /// différent -> on l'affiche et on exige une confirmation explicite avant
  /// de reposter. Jamais de commande envoyée sur un prix non validé.
  /// [dejaRelance] borne à UNE seule reconfirmation automatique/silencieuse,
  /// pour ne jamais boucler indéfiniment sur des devis qui expirent en
  /// continu (réseau très lent, etc.).
  Future<void> _soumettre({
    required int devisId,
    required int typeServiceId,
    required int? prixAffiche,
    required String? codePromo,
    int? prixOffert,
    bool dejaRelance = false,
  }) async {
    setState(() => _enChargement = true);
    try {
      final demande = await ApiService.creerDemandeInstantanee(
        destination: _texteDestination,
        devisId: devisId,
        typeServiceId: typeServiceId,
        codePromo: codePromo,
        prixOffert: prixOffert,
      );
      // Course en cours pour la déconnexion, même si l'écran est déjà fermé.
      final id = demande['id'];
      if (id is int) await CoursesEnCours.enregistrerCourse(id);
      if (!mounted) return;

      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => SuiviCoursePage(
            demandeId: demande['id'] as int,
            destination: _texteDestination,
            // demande['type_transport'] (renvoyé par le serveur, dérivé
            // côté backend même pour le chemin type_service) — PAS
            // choix['type'], absent en mode dynamique et qui ferait
            // planter ce cast.
            typeTransport: demande['type_transport'] as String,
          ),
        ),
      );
    } on DevisExpireException catch (e) {
      if (!mounted) return;
      if (dejaRelance) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Le prix a expiré à nouveau — relance la recherche.')));
        await _recalculerEstimation();
        return;
      }
      if (prixAffiche != null && e.nouveauPrix == prixAffiche) {
        // Même prix : le devis a juste dépassé sa fenêtre de 5 min entre le
        // choix et la confirmation, rien n'a changé pour le client.
        await _soumettre(
          devisId: e.nouveauDevisId, typeServiceId: typeServiceId,
          prixAffiche: e.nouveauPrix,
          codePromo: codePromo, prixOffert: prixOffert, dejaRelance: true,
        );
        return;
      }
      // Prix différent : jamais de commande sur un prix non validé.
      final accepte = await _confirmerNouveauPrix(context, e.nouveauPrix, prixAffiche);
      if (accepte == true && mounted) {
        await _soumettre(
          devisId: e.nouveauDevisId, typeServiceId: typeServiceId,
          prixAffiche: e.nouveauPrix,
          codePromo: codePromo, prixOffert: prixOffert, dejaRelance: true,
        );
      } else if (mounted) {
        await _recalculerEstimation();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().replaceAll('Exception: ', ''))));
      // Le devis n'est peut-être plus utilisable (purgé, déjà consommé) :
      // jamais de client bloqué sur un devis mort.
      await _recalculerEstimation();
    } finally {
      if (mounted) setState(() => _enChargement = false);
    }
  }

  @override
  void dispose() {
    _minuteurVehicules?.cancel();
    _codePromoCtrl.dispose();
    super.dispose();
  }

  void _suivreVehiculesProches() {
    _chargerVehiculesProches();
    _minuteurVehicules?.cancel();
    _minuteurVehicules = Timer.periodic(const Duration(seconds: 20), (_) {
      // Rien quand on ne voit pas la carte : un autre écran ou une feuille
      // la couvre (choix, radar, suivi), ou l'app est en arrière-plan.
      final visible = ModalRoute.of(context)?.isCurrent ?? false;
      final premierPlan = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (visible && premierPlan) _chargerVehiculesProches();
    });
  }

  Future<void> _chargerVehiculesProches() async {
    final lat = _departLat, lng = _departLng;
    if (lat == null || lng == null) return;
    try {
      final brut = await ApiService.conducteursProches(lat: lat, lng: lng);
      if (!mounted || lat != _departLat || lng != _departLng) return;
      setState(() => _vehiculesProches = [
            for (final c in brut)
              if (ConducteurProche.depuisJson(c) case final ConducteurProche v) v,
          ]);
    } catch (_) {
      // Décor de la carte : jamais d'erreur affichée pour lui.
    }
  }

  // ─── Construction (v4) ───

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: TaamaColors.background,
      body: LayoutBuilder(
        builder: (context, contraintes) {
          final hauteurCarte = contraintes.maxHeight * 0.34;
          return Stack(
            children: [
              // Carte : s'arrête au bord de la feuille (le fond neutre remplit
              // les coins arrondis, pas d'étiquette qui dépasse).
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: hauteurCarte,
                child: _CarteApercuItineraire(
                  depart: (_departLat != null && _departLng != null)
                      ? LatLng(_departLat!, _departLng!)
                      : null,
                  destination: (_destinationLat != null && _destinationLng != null)
                      ? LatLng(_destinationLat!, _destinationLng!)
                      : null,
                  arrets: _arrets
                      .map((a) =>
                          LatLng(a['latitude'] as double, a['longitude'] as double))
                      .toList(),
                  enCalcul: _calcul,
                  vehicules: _vehiculesProches,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: _BoutonRetourRond(onTap: () => Navigator.pop(context)),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                top: hauteurCarte,
                bottom: 0,
                child: _feuille(),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _feuille() {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: TaamaColors.background,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: TaamaColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            _carteTrajet(),
            const SizedBox(height: 12),
            _carteArrets(),
            const SizedBox(height: 12),
            _carteDistancePrix(),
            const SizedBox(height: 12),
            _carteCodePromo(),
            const SizedBox(height: 20),
            _boutonConfirmer(),
          ],
        ),
      ),
    );
  }

  /// Départ et destination du trajet chiffré : toucher l'un rouvre la
  /// recherche sur lui ; le bouton les inverse. Tout changement refait le
  /// prix (voir _changerTrajet).
  Widget _carteTrajet() {
    final modifiable = _trajetModifiable;
    return _Carte(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _LigneTrajet(
                  cle: const ValueKey('ligne-depart'),
                  libelle: 'Départ',
                  texte: _trajet.depart.libelle,
                  maPosition: _trajet.depart.estMaPosition,
                  estDepart: true,
                  onTap: modifiable ? () => _modifierTrajet(ChampTrajet.depart) : null,
                ),
                const Padding(
                  padding: EdgeInsets.only(left: 22, top: 2, bottom: 2),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(height: 14, child: VerticalDivider(width: 1, color: TaamaColors.border)),
                  ),
                ),
                _LigneTrajet(
                  cle: const ValueKey('ligne-destination'),
                  libelle: 'Destination',
                  texte: _trajet.destination.libelle,
                  maPosition: _trajet.destination.estMaPosition,
                  estDepart: false,
                  onTap: modifiable ? () => _modifierTrajet(ChampTrajet.destination) : null,
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('inverser-trajet-prix'),
            tooltip: 'Inverser départ et destination',
            onPressed: modifiable ? _inverserTrajet : null,
            icon: const Icon(Icons.swap_vert_rounded),
            color: TaamaColors.primary,
          ),
        ],
      ),
    );
  }

  Widget _carteArrets() {
    return _Carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < _arrets.length; i++) ...[
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: TaamaColors.primary.withValues(alpha: 0.10),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text('${i + 1}',
                        style: TaamaText.body.copyWith(
                            color: TaamaColors.primary,
                            fontWeight: FontWeight.w800,
                            fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _arrets[i]['adresse']?.toString() ?? '',
                    style: TaamaText.body.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: 'Retirer cet arrêt',
                  onPressed: _recalculEnCours ? null : () => _supprimerArret(i),
                  icon: const Icon(Icons.close_rounded, size: 18),
                  color: TaamaColors.textSecondary,
                ),
              ],
            ),
            if (i < _arrets.length - 1)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: SizedBox(width: 32, child: Divider()),
              ),
          ],
          if (_arrets.isNotEmpty) const SizedBox(height: 12),
          if (_arrets.length < _maxArrets)
            InkWell(
              borderRadius: BorderRadius.circular(TaamaRadius.sm),
              onTap: _recalculEnCours ? null : _ajouterArret,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: TaamaColors.primary.withValues(alpha: 0.10),
                        shape: BoxShape.circle,
                      ),
                      child: _recalculEnCours
                          ? const Padding(
                              padding: EdgeInsets.all(8),
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: TaamaColors.primary),
                            )
                          : const Icon(Icons.add_rounded,
                              color: TaamaColors.primary, size: 18),
                    ),
                    const SizedBox(width: 10),
                    Text('Ajouter un arrêt',
                        style: TaamaText.body.copyWith(
                            color: TaamaColors.primary,
                            fontWeight: FontWeight.w800,
                            fontSize: 13)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _carteDistancePrix() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: TaamaColors.navy,
        borderRadius: BorderRadius.circular(TaamaRadius.lg),
      ),
      child: _calcul
          ? const Column(
              children: [
                CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                SizedBox(height: 10),
                Text('Calcul du prix…',
                    style: TextStyle(color: Colors.white70, fontSize: 13)),
              ],
            )
          : _distanceKm == null
              // Jamais de distance/prix fabriqués (voir catch de
              // _calculerDistanceAuto) : état d'erreur explicite + bouton.
              ? Column(
                  children: [
                    const Icon(Icons.location_off_rounded, color: Colors.white70, size: 22),
                    const SizedBox(height: 6),
                    Text(
                      _erreur ?? 'Impossible de calculer le prix — réessaie',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _calculerDistanceAuto,
                      icon: const Icon(Icons.refresh_rounded, size: 16, color: Colors.white),
                      label: const Text('Réessayer', style: TextStyle(color: Colors.white)),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.white70),
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _StatPrix(
                          icone: Icons.straighten_rounded,
                          label: 'Distance',
                          valeur: '${_distanceKm!.toStringAsFixed(1)} km',
                        ),
                        if (_prixReference != null)
                          _StatPrix(
                            icone: Icons.payments_outlined,
                            label: 'À partir de',
                            valeur: formaterFcfa(_prixReference!),
                            accent: true,
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Divider(color: Colors.white24, height: 1),
                    const SizedBox(height: 10),
                    // Disponibilité : ligne distincte du prix. Pas de nombre
                    // de chauffeurs : une berline climatisée compte à la fois
                    // dans Berline et Confort, le total serait faux.
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _chauffeurDisponible
                              ? Icons.check_circle_rounded
                              : Icons.person_search_rounded,
                          size: 16,
                          color: _chauffeurDisponible ? TaamaColors.accentMint : Colors.white70,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            _chauffeurDisponible
                                ? 'Chauffeurs à proximité'
                                : 'Aucun chauffeur à proximité · nous en cherchons un pour vous',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                    // Prix figé par le devis, avec ou sans chauffeur.
                    if (_peutCommander) ...[
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.lock_outline_rounded, size: 14, color: Colors.white70),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Ton prix, accepté avant la course · payé en espèces au chauffeur',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.85), fontSize: 11.5),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: _calculerDistanceAuto,
                      icon: const Icon(Icons.refresh_rounded, size: 15, color: Colors.white70),
                      label: Text(_chauffeurDisponible ? 'Recalculer' : 'Réessayer',
                          style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.7), fontSize: 12)),
                    ),
                  ],
                ),
    );
  }

  Widget _carteCodePromo() {
    return _Carte(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_offer_outlined, color: TaamaColors.primary, size: 20),
              const SizedBox(width: 10),
              Text('Code promo', style: TaamaText.body.copyWith(fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codePromoCtrl,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: (_) {
                    // Un changement invalide l'aperçu précédent : évite
                    // d'afficher une réduction qui ne correspond plus au texte.
                    if (_codePromoValide != null) {
                      setState(() {
                        _codePromoValide = null;
                        _erreurCodePromo = null;
                      });
                    }
                  },
                  decoration: InputDecoration(
                    hintText: 'Ex : BIENVENUE',
                    isDense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(TaamaRadius.md),
                      borderSide: const BorderSide(color: TaamaColors.border),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(TaamaRadius.md),
                      borderSide: const BorderSide(color: TaamaColors.border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: _verificationCodePromoEnCours ? null : _verifierCodePromo,
                style: OutlinedButton.styleFrom(
                  foregroundColor: TaamaColors.primary,
                  side: const BorderSide(color: TaamaColors.primary),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(TaamaRadius.md)),
                ),
                child: _verificationCodePromoEnCours
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: TaamaColors.primary),
                      )
                    : const Text('Vérifier'),
              ),
            ],
          ),
          if (_codePromoValide == true) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.check_circle_rounded, color: TaamaColors.success, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Code valide — réduction estimée de ${formaterFcfaApi(_reductionCodePromo) ?? '—'}',
                    style: const TextStyle(
                        color: TaamaColors.success, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ] else if (_codePromoValide == false) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.error_outline_rounded, color: TaamaColors.danger, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _erreurCodePromo ?? 'Code invalide',
                    style: const TextStyle(
                        color: TaamaColors.danger, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _boutonConfirmer() {
    final actif = !(_calcul || _enChargement || _distanceKm == null || !_peutCommander);
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: actif ? _confirmer : null,
        style: ElevatedButton.styleFrom(
          backgroundColor: TaamaColors.primary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: TaamaColors.primary.withValues(alpha: 0.4),
          disabledForegroundColor: Colors.white70,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(TaamaRadius.lg)),
          elevation: 3,
          shadowColor: TaamaColors.primary.withValues(alpha: 0.4),
        ),
        child: _enChargement
            ? const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.local_taxi_rounded, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Choisir mon véhicule',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Une ligne de la carte du trajet : repère, « Départ » / « Destination »
/// et le lieu.
class _LigneTrajet extends StatelessWidget {
  const _LigneTrajet({
    required this.cle,
    required this.libelle,
    required this.texte,
    required this.maPosition,
    required this.estDepart,
    this.onTap,
  }) : super(key: cle);

  final Key cle;
  final String libelle;
  final String texte;
  final bool maPosition;
  final bool estDepart;

  /// Null pendant une commande ou un ajout d'arrêt : pas de modification.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(TaamaRadius.md),
      onTap: onTap,
      child: _contenu(),
    );
  }

  Widget _contenu() {
    return Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: (estDepart ? TaamaColors.navy : TaamaColors.primary).withValues(alpha: 0.10),
            shape: BoxShape.circle,
          ),
          child: Icon(
            estDepart ? (maPosition ? Icons.my_location_rounded : Icons.trip_origin_rounded) : Icons.place_rounded,
            color: estDepart ? TaamaColors.navy : TaamaColors.primary,
            size: estDepart ? 20 : 22,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(libelle, style: TaamaText.muted.copyWith(fontSize: 11)),
              const SizedBox(height: 2),
              Text(
                texte,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TaamaText.body.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: maPosition ? TaamaColors.primary : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Carte blanche standard de cet écran (fond, coins, ombre douce).
class _Carte extends StatelessWidget {
  const _Carte({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: TaamaColors.surface,
        borderRadius: BorderRadius.circular(TaamaRadius.lg),
        boxShadow: TaamaShadows.card,
      ),
      child: child,
    );
  }
}

class _BoutonRetourRond extends StatelessWidget {
  const _BoutonRetourRond({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Material(
        color: TaamaColors.surface,
        shape: const CircleBorder(),
        elevation: 4,
        shadowColor: TaamaColors.textPrimary.withValues(alpha: 0.25),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: const SizedBox(
            width: 46,
            height: 46,
            child: Icon(Icons.arrow_back_rounded, color: TaamaColors.textPrimary, size: 22),
          ),
        ),
      ),
    );
  }
}

/// Aperçu carte de l'itinéraire départ → destination : affiche les deux
/// marqueurs et le tracé réel (OSRM via [RoutingService]) une fois les deux
/// points connus, avec repli sur une ligne droite si OSRM est indisponible
/// (jamais de carte sans tracé — même logique fail-soft que le backend).
class _CarteApercuItineraire extends StatefulWidget {
  final LatLng? depart;
  final LatLng? destination;
  final List<LatLng> arrets;
  final bool enCalcul;

  /// Véhicules proches du départ, vus de dessus (au plus 12 : un décor).
  final List<ConducteurProche> vehicules;

  const _CarteApercuItineraire({
    required this.depart,
    required this.destination,
    required this.arrets,
    required this.enCalcul,
    this.vehicules = const [],
  });

  @override
  State<_CarteApercuItineraire> createState() =>
      _CarteApercuItineraireState();
}

class _CarteApercuItineraireState extends State<_CarteApercuItineraire> {
  static const LatLng _centreParDefaut = LatLng(12.6392, -8.0029);

  final MapController _mapController = MapController();
  List<LatLng>? _trace;
  bool _chargementTrace = false;
  List<LatLng>? _pointsRequete;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _chargerSiNecessaire());
  }

  @override
  void didUpdateWidget(covariant _CarteApercuItineraire oldWidget) {
    super.didUpdateWidget(oldWidget);
    _chargerSiNecessaire();
  }

  void _chargerSiNecessaire() {
    final depart = widget.depart;
    final destination = widget.destination;
    if (depart == null || destination == null) {
      // Trajet en cours de changement : l'ancien tracé disparaît (appelé
      // depuis didUpdateWidget, suivi d'un build : pas de setState).
      _trace = null;
      _pointsRequete = null;
      _chargementTrace = false;
      return;
    }
    final points = [depart, ...widget.arrets, destination];
    if (listEquals(points, _pointsRequete)) return;

    _pointsRequete = points;
    _ajusterCamera(points);
    _chargerTrace(points);
  }

  void _ajusterCamera(List<LatLng> points) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bounds = LatLngBounds.fromPoints(points);
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: const EdgeInsets.fromLTRB(40, 60, 40, 30),
          maxZoom: 16,
        ),
      );
    });
  }

  Future<void> _chargerTrace(List<LatLng> points) async {
    setState(() => _chargementTrace = true);
    final trace = await RoutingService.recupererItineraireMulti(points);
    // Tracé d'un trajet qui n'est plus affiché : ignoré.
    if (!mounted || !listEquals(points, _pointsRequete)) return;
    setState(() {
      // Repli ligne droite (segment par segment) si OSRM indisponible —
      // jamais de carte sans tracé.
      _trace = trace ?? points;
      _chargementTrace = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final depart = widget.depart;
    final destination = widget.destination;
    final pointsPrets = depart != null && destination != null;

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: depart ?? _centreParDefaut,
            initialZoom: 13.0,
            // Plein nord, comme l'accueil (tuiles raster).
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
          ),
          children: [
            const FondCarteTaama(),
            const CoucheCarteTaama(),
            if (_trace != null)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: _trace!,
                    strokeWidth: 4,
                    color: TaamaColors.primary,
                  ),
                ],
              ),
            // Sous le départ et la destination : ils restent toujours visibles.
            MarkerLayer(
              markers: [
                for (final v in widget.vehicules.take(12))
                  Marker(
                    key: ValueKey('vehicule-${v.id}'),
                    point: v.position,
                    width: 34,
                    height: 34,
                    child: IgnorePointer(
                      child: Container(
                        alignment: Alignment.center,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white,
                          boxShadow: [
                            BoxShadow(color: TaamaColors.ombreMarqueur, blurRadius: 6, offset: Offset(0, 1.5)),
                          ],
                        ),
                        child: VehiculeVuDessus(estMoto: v.estMoto, cap: capInitial(v.id), taille: 28),
                      ),
                    ),
                  ),
              ],
            ),
            MarkerLayer(
              markers: [
                if (depart != null)
                  Marker(
                    point: depart,
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    child: Container(
                      decoration: BoxDecoration(
                        color: TaamaColors.navy,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 3),
                        boxShadow: const [
                          BoxShadow(color: TaamaColors.ombreMarqueur, blurRadius: 6),
                        ],
                      ),
                      child: const Icon(Icons.trip_origin, color: Colors.white, size: 14),
                    ),
                  ),
                if (destination != null)
                  Marker(
                    point: destination,
                    width: 40,
                    height: 40,
                    alignment: Alignment.topCenter,
                    child: const Icon(Icons.location_on, color: TaamaColors.primary, size: 40),
                  ),
                for (var i = 0; i < widget.arrets.length; i++)
                  Marker(
                    point: widget.arrets[i],
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    child: Container(
                      decoration: BoxDecoration(
                        color: TaamaColors.star,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(color: TaamaColors.ombreMarqueur, blurRadius: 4),
                        ],
                      ),
                      child: Center(
                        child: Text(
                          '${i + 1}',
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const AttributionCarteTaama(),
          ],
        ),
        // Overlay de chargement uniquement pendant un calcul en cours (GPS
        // ou tracé OSRM) — si le calcul est terminé mais que les coordonnées
        // restent indisponibles (GPS refusé/échoué), on affiche juste la
        // carte centrée sur Bamako plutôt qu'un spinner bloqué.
        if (widget.enCalcul || (pointsPrets && _chargementTrace))
          Container(
            color: Colors.black.withValues(alpha: 0.15),
            child: const Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(color: Colors.white, strokeWidth: 3),
              ),
            ),
          ),
      ],
    );
  }
}

class _StatPrix extends StatelessWidget {
  final IconData icone;
  final String label, valeur;
  final bool accent;
  const _StatPrix({
    required this.icone,
    required this.label,
    required this.valeur,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icone, size: 14, color: Colors.white.withValues(alpha: 0.7)),
            const SizedBox(width: 5),
            Text(label,
                style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 11)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          valeur,
          style: TextStyle(
            color: accent ? TaamaColors.accentMint : Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: accent ? 16 : 18,
          ),
        ),
      ],
    );
  }
}