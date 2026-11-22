// lib/screens/recherche_screen.dart
//
// Recherche du trajet (v4), à deux champs comme Google Maps : départ (« Ma
// position » par défaut, modifiable) et destination (« Où vas-tu ? »), avec
// un bouton pour les inverser. Le curseur s'ouvre sur la destination. Les
// favoris, les récents, les lieux populaires et « Choisir sur la carte »
// remplissent le champ actif. Renvoie un [TrajetChoisi] dès que les deux
// bouts sont connus.
//
// Mode « un seul lieu » ([EcranRecherche.unLieu]) : un seul champ, pour un
// arrêt ; renvoie une [DestinationChoisie], comme avant.
//
// Suggestions locales pendant la saisie (lib/services/recherche_lieux.dart),
// sans réseau : un lieu choisi part avec ses coordonnées. Favoris
// Domicile/Travail + libellés libres (ajout / suppression), destinations
// récentes dérivées de l'historique (max 5), lieux populaires de Bamako.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/api_service.dart';
import '../services/recherche_lieux.dart';
import '../theme/taama_theme.dart';
import '../widgets/champ_adresse_lieu.dart';
import 'courier_selection_point.dart';
import 'preciser_point_rue.dart';

const int _longueurMaxAdresse = 120;

void _journal(String message) {
  if (kDebugMode) debugPrint('[Recherche] $message');
}

/// Champ du trajet en cours de saisie.
enum ChampTrajet { depart, destination }

/// Destination populaire : libellé, quartier et icône (plus d'emoji, pour
/// rester cohérent avec le reste de l'app v4).
class _LieuPopulaire {
  const _LieuPopulaire(this.nom, this.quartier, this.icone);
  final String nom;
  final String quartier;
  final IconData icone;
}

class EcranRecherche extends StatefulWidget {
  /// Trajet à deux champs : renvoie un [TrajetChoisi]. [trajetInitial] :
  /// rouvert depuis l'écran du prix pour modifier un bout ; [champInitial] :
  /// le champ où s'ouvre le curseur.
  const EcranRecherche({
    super.key,
    this.trajetInitial,
    this.champInitial = ChampTrajet.destination,
  }) : unSeulLieu = false;

  /// Un seul champ (arrêt) : renvoie une [DestinationChoisie].
  const EcranRecherche.unLieu({super.key})
      : trajetInitial = null,
        champInitial = ChampTrajet.destination,
        unSeulLieu = true;

  final TrajetChoisi? trajetInitial;
  final ChampTrajet champInitial;
  final bool unSeulLieu;

  @override
  State<EcranRecherche> createState() => _EcranRechercheState();
}

class _EcranRechercheState extends State<EcranRecherche> {
  final TextEditingController _ctrlDepart = TextEditingController();
  final TextEditingController _ctrlDestination = TextEditingController();
  final FocusNode _focusDepart = FocusNode();
  final FocusNode _focusDestination = FocusNode();
  List<LieuTrouve> _suggestions = const [];

  // Bouts du trajet ; null : pas encore choisi (champ vide ou en cours de
  // saisie). Le départ est « Ma position » tant que le client n'en choisit
  // pas un autre.
  PointTrajet? _depart = const PointTrajet.maPosition();
  PointTrajet? _destination;
  late ChampTrajet _champActif = widget.champInitial;

  static const List<_LieuPopulaire> _populaires = [
    _LieuPopulaire('Aéroport Modibo Keïta', 'Sénou', Icons.flight_rounded),
    _LieuPopulaire('Grand Marché', 'Centre-ville', Icons.storefront_rounded),
    _LieuPopulaire('ACI 2000', 'Hamdallaye', Icons.apartment_rounded),
    _LieuPopulaire('Hippodrome', 'Badalabougou', Icons.stadium_rounded),
    _LieuPopulaire('Kalaban Coro', 'Banlieue Sud', Icons.home_work_rounded),
    _LieuPopulaire('Magnambougou', 'Rive Droite', Icons.route_rounded),
    _LieuPopulaire('Sotuba', 'Zone Industrielle', Icons.factory_rounded),
    _LieuPopulaire('Commune VI', 'Yirimadjo', Icons.location_city_rounded),
  ];

  // Destinations récentes dérivées de l'historique (réutilise
  // mesDemandesClient() plutôt qu'un endpoint dédié), dédoublonnées, max 5.
  List<String> _recentes = const [];

  // Favoris (Domicile/Travail + libellés libres), chargés du backend.
  List<Map<String, dynamic>> _favoris = const [];

  @override
  void initState() {
    super.initState();
    final initial = widget.trajetInitial;
    if (initial != null) {
      _depart = initial.depart;
      _destination = initial.destination;
    }
    _ctrlDepart.text = _texteDuChamp(_depart);
    _ctrlDestination.text = _texteDuChamp(_destination);
    _focusDepart.addListener(() => _surFocus(ChampTrajet.depart, _focusDepart));
    _focusDestination.addListener(() => _surFocus(ChampTrajet.destination, _focusDestination));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusDuChamp(_champActif).requestFocus();
    });
    _chargerDestinationsRecentes();
    _chargerFavoris();
  }

  @override
  void dispose() {
    _ctrlDepart.dispose();
    _ctrlDestination.dispose();
    _focusDepart.dispose();
    _focusDestination.dispose();
    super.dispose();
  }

  // « Ma position » s'affiche en indication, champ vide : taper remplace.
  String _texteDuChamp(PointTrajet? point) => point?.lieu?.nom ?? '';

  TextEditingController _ctrlDuChamp(ChampTrajet champ) =>
      champ == ChampTrajet.depart ? _ctrlDepart : _ctrlDestination;

  FocusNode _focusDuChamp(ChampTrajet champ) =>
      champ == ChampTrajet.depart ? _focusDepart : _focusDestination;

  String get _saisieActive => _ctrlDuChamp(_champActif).text.trim();

  /// Le client tape dans le champ actif (pas un lieu déjà choisi) : les
  /// suggestions remplacent les listes habituelles.
  bool get _enSaisie {
    final point = _champActif == ChampTrajet.depart ? _depart : _destination;
    return _saisieActive.isNotEmpty && (widget.unSeulLieu || point == null);
  }

  /// Le champ qui prend le focus devient le champ actif ; un lieu déjà
  /// choisi est sélectionné en entier, pour que taper le remplace.
  void _surFocus(ChampTrajet champ, FocusNode focus) {
    if (!focus.hasFocus || !mounted) return;
    final ctrl = _ctrlDuChamp(champ);
    ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    setState(() {
      _champActif = champ;
      _suggestions = rechercherLieux(ctrl.text);
    });
  }

  void _surSaisie(ChampTrajet champ, String texte) {
    setState(() {
      // Le texte ne correspond plus au lieu choisi : ce bout n'est plus
      // choisi tant que le client n'a pas pris une suggestion.
      if (champ == ChampTrajet.depart) {
        _depart = null;
      } else {
        _destination = null;
      }
      _suggestions = rechercherLieux(texte);
    });
  }

  // ─── Données ───

  /// Échec silencieux volontaire : affichage de confort, pas critique.
  Future<void> _chargerFavoris() async {
    try {
      final favoris = await ApiService.mesAdressesFavorites();
      if (!mounted) return;
      setState(() => _favoris = favoris.whereType<Map<String, dynamic>>().toList());
    } catch (e) {
      _journal('Erreur chargement favoris : $e');
    }
  }

  Future<void> _chargerDestinationsRecentes() async {
    try {
      final demandes = await ApiService.mesDemandesClient();
      final vues = <String>{};
      final recentes = <String>[];
      for (final d in demandes) {
        if (d is! Map) continue;
        final destination = d['destination']?.toString();
        if (destination == null || destination.isEmpty || destination == destinationPositionDuClient) continue;
        if (vues.add(destination) && recentes.length < 5) {
          recentes.add(destination);
        }
      }
      if (mounted) setState(() => _recentes = recentes);
    } catch (e) {
      _journal('Erreur chargement destinations récentes : $e');
    }
  }

  Map<String, dynamic>? _favori(String libelle) {
    for (final f in _favoris) {
      if (f['libelle'] == libelle) return f;
    }
    return null;
  }

  // ─── Actions ───

  /// Lieu choisi pour le champ actif. Les deux bouts connus : le trajet part.
  /// Sinon le curseur passe à l'autre champ.
  void _appliquer(DestinationChoisie lieu) {
    if (widget.unSeulLieu) {
      Navigator.pop(context, lieu);
      return;
    }
    final champ = _champActif;
    _ctrlDuChamp(champ).text = lieu.nom;
    setState(() {
      if (champ == ChampTrajet.depart) {
        _depart = PointTrajet.lieu(lieu);
      } else {
        _destination = PointTrajet.lieu(lieu);
      }
      _suggestions = const [];
    });
    _continuer(depuis: champ);
  }

  /// « Ma position » pour le champ actif (l'autre bout est alors un lieu).
  void _appliquerMaPosition() {
    final champ = _champActif;
    _ctrlDuChamp(champ).clear();
    setState(() {
      if (champ == ChampTrajet.depart) {
        _depart = const PointTrajet.maPosition();
      } else {
        _destination = const PointTrajet.maPosition();
      }
      _suggestions = const [];
    });
    _continuer(depuis: champ);
  }

  void _continuer({required ChampTrajet depuis}) {
    // Départ effacé et laissé vide : c'est « Ma position », sauf si la
    // destination l'est déjà.
    if (_depart == null && _ctrlDepart.text.trim().isEmpty && !(_destination?.estMaPosition ?? false)) {
      _depart = const PointTrajet.maPosition();
    }
    final depart = _depart, destination = _destination;
    if (depart != null && destination != null) {
      Navigator.pop(context, TrajetChoisi(depart: depart, destination: destination));
      return;
    }
    final suivant = destination == null ? ChampTrajet.destination : ChampTrajet.depart;
    _focusDuChamp(suivant).requestFocus();
    setState(() => _champActif = suivant);
  }

  /// Échange départ et destination, textes compris.
  void _inverser() {
    final depart = _depart, destination = _destination;
    final texteDepart = _ctrlDepart.text, texteDestination = _ctrlDestination.text;
    setState(() {
      _depart = destination;
      _destination = depart;
      _ctrlDepart.text = texteDestination;
      _ctrlDestination.text = texteDepart;
      _suggestions = rechercherLieux(_saisieActive);
    });
  }

  void _valider(String saisie) {
    final d = saisie.trim();
    if (d.isEmpty) return;
    final lieu = lieuExact(d);
    _appliquer(DestinationChoisie(d, lat: lieu?.lat, lng: lieu?.lng));
  }

  /// Une longue voie se précise d'abord sur la carte ; revenir sans confirmer
  /// laisse le client sur la recherche.
  Future<void> _choisirLieu(LieuTrouve lieu) async {
    final choisi = await preciserSiNecessaire(context, lieu);
    if (choisi == null || !mounted) return;
    _appliquer(DestinationChoisie(choisi.adresse, lat: choisi.lat, lng: choisi.lng));
  }

  /// Point placé à la main sur la carte (centrée sur le client) : le point
  /// confirmé part avec ses coordonnées, l'adresse lue sur la carte.
  Future<void> _choisirSurCarte() async {
    final (titre, confirmation) = switch ((widget.unSeulLieu, _champActif)) {
      (true, _) => ('Où t’arrêter ?', 'Confirmer l’arrêt'),
      (false, ChampTrajet.depart) => ('D’où pars-tu ?', 'Confirmer le départ'),
      (false, ChampTrajet.destination) => ('Où vas-tu ?', 'Confirmer la destination'),
    };
    final point = await Navigator.push<PointCourier>(
      context,
      MaterialPageRoute(
        builder: (_) => EcranSelectionPointCourier(
          estCollecte: false,
          titre: titre,
          libelleConfirmation: confirmation,
        ),
      ),
    );
    if (point == null || !mounted) return;
    _appliquer(DestinationChoisie(point.adresse, lat: point.position.latitude, lng: point.position.longitude));
  }

  Widget _ligneCarte() => _LigneLieu(
        icone: Icons.map_rounded,
        titre: 'Choisir sur la carte',
        sousTitre: switch ((widget.unSeulLieu, _champActif)) {
          (true, _) => 'Placer l’arrêt à la main',
          (false, ChampTrajet.depart) => 'Placer le départ à la main',
          (false, ChampTrajet.destination) => 'Placer la destination à la main',
        },
        onTap: _choisirSurCarte,
      );

  /// « Ma position » proposée dans le champ actif quand aucun des deux bouts
  /// ne l'est déjà.
  bool get _peutChoisirMaPosition =>
      !widget.unSeulLieu && !(_depart?.estMaPosition ?? false) && !(_destination?.estMaPosition ?? false);

  Widget _ligneMaPosition() => _LigneLieu(
        icone: Icons.my_location_rounded,
        titre: libelleMaPosition,
        sousTitre: 'Là où tu es maintenant',
        onTap: _appliquerMaPosition,
      );

  /// Un favori enregistré depuis une suggestion garde ses coordonnées.
  void _validerFavori(Map<String, dynamic> favori) {
    final adresse = favori['adresse']?.toString() ?? '';
    final lat = (favori['latitude'] as num?)?.toDouble();
    final lng = (favori['longitude'] as num?)?.toDouble();
    if (adresse.isNotEmpty && lat != null && lng != null) {
      _appliquer(DestinationChoisie(adresse, lat: lat, lng: lng));
      return;
    }
    _valider(adresse);
  }

  Future<void> _onTapEmplacementFavori(String libelle) async {
    final favori = _favori(libelle);
    final adresse = favori?['adresse']?.toString();
    if (favori != null && adresse != null && adresse.isNotEmpty) {
      _validerFavori(favori);
      return;
    }
    await _ouvrirDialogueAjoutFavori(libelle);
  }

  Future<void> _ouvrirDialogueAjoutFavori(String libelle) async {
    final choix = await showDialog<DestinationChoisie>(
      context: context,
      builder: (_) => _DialogueAdresseFavori(libelle: libelle),
    );
    if (choix == null || !mounted) return;

    try {
      final enregistre = await ApiService.enregistrerAdresseFavorite(
        libelle: libelle,
        adresse: choix.nom,
        latitude: choix.lat,
        longitude: choix.lng,
      );
      if (!mounted) return;
      // enregistrerAdresseFavorite renvoie toujours un Map<String, dynamic>.
      setState(() {
        _favoris = [
          ..._favoris.where((f) => f['libelle'] != libelle),
          enregistre,
        ];
      });
      _appliquer(choix);
    } catch (e) {
      _journal('Erreur enregistrement favori : $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Impossible d'enregistrer l'adresse. Réessaie.")),
      );
    }
  }

  Future<void> _confirmerSuppressionFavori(Map<String, dynamic> favori) async {
    final confirme = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Supprimer « ${favori['libelle']} » ?'),
        content: Text(favori['adresse']?.toString() ?? ''),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: TaamaColors.danger),
            child: const Text('Supprimer'),
          ),
        ],
      ),
    );
    if (confirme != true) return;

    final id = favori['id'];
    if (id is! int) return;
    try {
      await ApiService.supprimerAdresseFavorite(id);
      if (mounted) setState(() => _favoris = _favoris.where((f) => f['id'] != id).toList());
    } catch (e) {
      _journal('Erreur suppression favori : $e');
    }
  }

  // ─── Construction ───

  @override
  Widget build(BuildContext context) {
    final saisie = _saisieActive;
    return Scaffold(
      backgroundColor: TaamaColors.background,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _BoutonRetour(onTap: () => Navigator.pop(context)),
                  const SizedBox(width: 12),
                  Expanded(child: widget.unSeulLieu ? _champUnLieu() : _champsTrajet()),
                ],
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              // Le clavier reste ouvert : la liste doit pouvoir défiler dessous.
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: _enSaisie
                  ? _contenuSuggestions(saisie)
                  : [
                if (_peutChoisirMaPosition) ...[
                  _ligneMaPosition(),
                  const SizedBox(height: 8),
                ],
                _ligneCarte(),
                const SizedBox(height: 16),
                _sectionFavoris(),
                if (_recentes.isNotEmpty) ...[
                  const SizedBox(height: 22),
                  const _TitreSection(icone: Icons.schedule_rounded, texte: 'Récents'),
                  const SizedBox(height: 10),
                  for (final destination in _recentes)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _LigneLieu(
                        icone: Icons.schedule_rounded,
                        titre: destination,
                        onTap: () => _valider(destination),
                      ),
                    ),
                ],
                const SizedBox(height: 22),
                const _TitreSection(
                  icone: Icons.place_rounded,
                  texte: 'Lieux populaires',
                ),
                const SizedBox(height: 10),
                _grillePopulaires(),
                const SizedBox(height: 22),
                _carteSaisieLibre(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _contenuSuggestions(String saisie) {
    return [
      if (_suggestions.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            'Aucun lieu connu pour « $saisie ». Tu peux quand même l’utiliser.',
            style: TaamaText.body.copyWith(fontSize: 13, color: TaamaColors.textSecondary),
          ),
        ),
      for (final lieu in _suggestions)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _LigneLieu(
            icone: Icons.place_rounded,
            titre: lieu.nom,
            sousTitre: lieu.detail,
            onTap: () => _choisirLieu(lieu),
          ),
        ),
      Padding(padding: const EdgeInsets.only(bottom: 8), child: _ligneCarte()),
      _LigneLieu(
        icone: Icons.edit_location_alt_rounded,
        titre: 'Utiliser « $saisie »',
        couleurIcone: TaamaColors.textSecondary,
        onTap: () => _valider(saisie),
      ),
    ];
  }

  /// Un champ de saisie, sans cadre : le cadre est celui du bloc.
  Widget _champ({
    required ChampTrajet champ,
    required String indication,
    required TextStyle styleIndication,
    required TextInputAction action,
  }) {
    final ctrl = _ctrlDuChamp(champ);
    return TextField(
      key: ValueKey('champ-${champ.name}'),
      controller: ctrl,
      focusNode: _focusDuChamp(champ),
      textInputAction: action,
      textCapitalization: TextCapitalization.sentences,
      inputFormatters: [LengthLimitingTextInputFormatter(_longueurMaxAdresse)],
      onChanged: (texte) => _surSaisie(champ, texte),
      onSubmitted: _valider,
      style: TaamaText.body.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
      cursorColor: TaamaColors.primary,
      decoration: InputDecoration(
        hintText: indication,
        hintStyle: styleIndication,
        isDense: true,
        // Sans le cadre ni le fond du thème : le cadre est celui du bloc.
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(vertical: 13),
        suffixIcon: ctrl.text.isEmpty || _champActif != champ
            ? null
            : IconButton(
                tooltip: 'Effacer',
                icon: const Icon(Icons.close_rounded, size: 18),
                color: TaamaColors.textSecondary,
                onPressed: () {
                  ctrl.clear();
                  _surSaisie(champ, '');
                },
              ),
      ),
    );
  }

  /// Départ et destination l'un sous l'autre, reliés par un trait, avec le
  /// bouton d'inversion à droite.
  Widget _champsTrajet() {
    final indication = TaamaText.body.copyWith(color: TaamaColors.textSecondary, fontWeight: FontWeight.w500);
    // « Ma position » en indication bleue : ce bout est bien choisi.
    final maPosition = indication.copyWith(color: TaamaColors.primary, fontWeight: FontWeight.w700);
    final departMaPosition = _depart?.estMaPosition ?? false;
    final destinationMaPosition = _destination?.estMaPosition ?? false;
    return Material(
      color: TaamaColors.surface,
      borderRadius: BorderRadius.circular(TaamaRadius.lg),
      elevation: 3,
      shadowColor: TaamaColors.textPrimary.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.only(left: 14),
        child: Row(
          children: [
            const _RailTrajet(),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                children: [
                  _champ(
                    champ: ChampTrajet.depart,
                    indication: departMaPosition ? libelleMaPosition : 'D’où pars-tu ?',
                    styleIndication: departMaPosition ? maPosition : indication,
                    action: TextInputAction.next,
                  ),
                  const Divider(height: 1, color: TaamaColors.border),
                  _champ(
                    champ: ChampTrajet.destination,
                    indication: destinationMaPosition ? libelleMaPosition : 'Où vas-tu ?',
                    styleIndication: destinationMaPosition ? maPosition : indication,
                    action: TextInputAction.search,
                  ),
                ],
              ),
            ),
            IconButton(
              key: const ValueKey('inverser-trajet'),
              tooltip: 'Inverser départ et destination',
              onPressed: _inverser,
              icon: const Icon(Icons.swap_vert_rounded, color: TaamaColors.primary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _champUnLieu() {
    return Material(
      color: TaamaColors.surface,
      borderRadius: BorderRadius.circular(TaamaRadius.lg),
      elevation: 3,
      shadowColor: TaamaColors.textPrimary.withValues(alpha: 0.12),
      child: Row(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Icon(Icons.search_rounded, color: TaamaColors.primary),
          ),
          Expanded(
            child: _champ(
              champ: ChampTrajet.destination,
              indication: 'Ajouter un arrêt',
              styleIndication:
                  TaamaText.body.copyWith(color: TaamaColors.textSecondary, fontWeight: FontWeight.w500),
              action: TextInputAction.search,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionFavoris() {
    final domicile = _favori('Domicile');
    final travail = _favori('Travail');
    final autres = _favoris
        .where((f) => f['libelle'] != 'Domicile' && f['libelle'] != 'Travail')
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _TitreSection(icone: Icons.star_rounded, texte: 'Favoris'),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _ChipFavori(
                icone: Icons.home_rounded,
                libelle: 'Domicile',
                adresse: domicile?['adresse']?.toString(),
                onTap: () => _onTapEmplacementFavori('Domicile'),
                onLongPress: domicile == null ? null : () => _confirmerSuppressionFavori(domicile),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ChipFavori(
                icone: Icons.work_rounded,
                libelle: 'Travail',
                adresse: travail?['adresse']?.toString(),
                onTap: () => _onTapEmplacementFavori('Travail'),
                onLongPress: travail == null ? null : () => _confirmerSuppressionFavori(travail),
              ),
            ),
          ],
        ),
        for (final f in autres)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _LigneLieu(
              icone: Icons.star_rounded,
              couleurIcone: TaamaColors.star,
              titre: f['libelle']?.toString() ?? '',
              sousTitre: f['adresse']?.toString(),
              onTap: () => _validerFavori(f),
              onLongPress: () => _confirmerSuppressionFavori(f),
            ),
          ),
      ],
    );
  }

  Widget _grillePopulaires() {
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      crossAxisSpacing: 10,
      mainAxisSpacing: 10,
      childAspectRatio: 2.6,
      children: [
        for (final lieu in _populaires)
          _TuilePopulaire(lieu: lieu, onTap: () => _valider(lieu.nom)),
      ],
    );
  }

  Widget _carteSaisieLibre() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: TaamaColors.primarySoft,
        borderRadius: BorderRadius.circular(TaamaRadius.lg),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: TaamaColors.primary,
              borderRadius: BorderRadius.circular(TaamaRadius.md),
            ),
            child: const Icon(Icons.edit_location_alt_rounded, color: Colors.white, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Autre lieu ?',
                    style: TaamaText.body.copyWith(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 2),
                Text(
                  'Tape le nom du lieu ou du quartier en haut.',
                  style: TaamaText.body.copyWith(
                    color: TaamaColors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const Icon(Icons.keyboard_arrow_up_rounded, color: TaamaColors.primary),
        ],
      ),
    );
  }
}

/// Repères du départ (rond) et de la destination (épingle), reliés par des
/// points, à gauche des deux champs.
class _RailTrajet extends StatelessWidget {
  const _RailTrajet();

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: TaamaColors.navy, width: 3),
          ),
        ),
        for (var i = 0; i < 4; i++)
          Container(
            width: 3,
            height: 3,
            margin: const EdgeInsets.symmetric(vertical: 2.5),
            decoration: const BoxDecoration(color: TaamaColors.border, shape: BoxShape.circle),
          ),
        const Icon(Icons.location_on_rounded, size: 16, color: TaamaColors.primary),
      ],
    );
  }
}

// ─── Widgets privés ───

class _BoutonRetour extends StatelessWidget {
  const _BoutonRetour({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: TaamaColors.surfaceMuted,
      borderRadius: BorderRadius.circular(TaamaRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(TaamaRadius.md),
        onTap: onTap,
        child: const SizedBox(
          width: 44,
          height: 44,
          child: Icon(Icons.arrow_back_rounded, color: TaamaColors.textPrimary, size: 22),
        ),
      ),
    );
  }
}

class _TitreSection extends StatelessWidget {
  const _TitreSection({required this.icone, required this.texte});
  final IconData icone;
  final String texte;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icone, size: 18, color: TaamaColors.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            texte,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TaamaText.body.copyWith(fontSize: 14, fontWeight: FontWeight.w800),
          ),
        ),
      ],
    );
  }
}

/// Ligne de lieu (récent, favori libre) : icône ronde + titre (+ sous-titre).
class _LigneLieu extends StatelessWidget {
  const _LigneLieu({
    required this.icone,
    required this.titre,
    required this.onTap,
    this.sousTitre,
    this.onLongPress,
    this.couleurIcone = TaamaColors.primary,
  });

  final IconData icone;
  final String titre;
  final String? sousTitre;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Color couleurIcone;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: TaamaColors.surface,
      borderRadius: BorderRadius.circular(TaamaRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(TaamaRadius.md),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(TaamaRadius.md),
            border: Border.all(color: TaamaColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: couleurIcone.withValues(alpha: 0.10),
                  shape: BoxShape.circle,
                ),
                child: Icon(icone, color: couleurIcone, size: 16),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      titre,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TaamaText.body.copyWith(fontSize: 13, fontWeight: FontWeight.w700),
                    ),
                    if (sousTitre != null && sousTitre!.isNotEmpty)
                      Text(
                        sousTitre!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TaamaText.body.copyWith(
                          fontSize: 11,
                          color: TaamaColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                  ],
                ),
              ),
              const Icon(Icons.north_west_rounded, color: TaamaColors.textSecondary, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

class _TuilePopulaire extends StatelessWidget {
  const _TuilePopulaire({required this.lieu, required this.onTap});
  final _LieuPopulaire lieu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: TaamaColors.surface,
      borderRadius: BorderRadius.circular(TaamaRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(TaamaRadius.md),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(TaamaRadius.md),
            border: Border.all(color: TaamaColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: TaamaColors.primarySoft,
                  borderRadius: BorderRadius.circular(TaamaRadius.sm),
                ),
                child: Icon(lieu.icone, color: TaamaColors.primary, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      lieu.nom,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TaamaText.body.copyWith(fontSize: 11.5, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      lieu.quartier,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TaamaText.body.copyWith(
                        fontSize: 9.5,
                        color: TaamaColors.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Emplacement fixe Domicile/Travail. Affiche l'adresse si définie, sinon
/// « Ajouter ». Appui long : supprimer (désactivé si rien à supprimer).
class _ChipFavori extends StatelessWidget {
  const _ChipFavori({
    required this.icone,
    required this.libelle,
    required this.adresse,
    required this.onTap,
    required this.onLongPress,
  });

  final IconData icone;
  final String libelle;
  final String? adresse;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final defini = adresse != null && adresse!.isNotEmpty;
    return Material(
      color: defini ? TaamaColors.primarySoft : TaamaColors.surfaceMuted,
      borderRadius: BorderRadius.circular(TaamaRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(TaamaRadius.md),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(TaamaRadius.md),
            border: Border.all(
              color: defini ? TaamaColors.primary.withValues(alpha: 0.25) : TaamaColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icone, size: 16, color: defini ? TaamaColors.primary : TaamaColors.textSecondary),
                  const SizedBox(width: 6),
                  Text(
                    libelle,
                    style: TaamaText.body.copyWith(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: defini ? TaamaColors.primary : TaamaColors.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                defini ? adresse! : 'Ajouter',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TaamaText.body.copyWith(
                  fontSize: 11,
                  color: defini ? TaamaColors.textSecondary : TaamaColors.primary,
                  fontWeight: defini ? FontWeight.w500 : FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dialogue d'ajout d'adresse favorite : possède son contrôleur (libéré avec
/// le dialogue), longueur limitée, validation du champ vide. Renvoie l'adresse
/// et, si elle vient d'une suggestion ou d'un nom connu, ses coordonnées.
class _DialogueAdresseFavori extends StatefulWidget {
  const _DialogueAdresseFavori({required this.libelle});
  final String libelle;

  @override
  State<_DialogueAdresseFavori> createState() => _DialogueAdresseFavoriState();
}

class _DialogueAdresseFavoriState extends State<_DialogueAdresseFavori> {
  final _ctrl = TextEditingController();
  LieuTrouve? _lieu;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _valider() {
    final adresse = _ctrl.text.trim();
    if (adresse.isEmpty) return;
    final lieu = _lieu ?? lieuExact(adresse);
    Navigator.pop(context, DestinationChoisie(adresse, lat: lieu?.lat, lng: lieu?.lng));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text('Adresse « ${widget.libelle} »'),
      content: ChampAdresseLieu(
        controleur: _ctrl,
        autofocus: true,
        longueurMax: _longueurMaxAdresse,
        onLieu: (lieu) => _lieu = lieu,
        onValider: _valider,
        decoration: const InputDecoration(hintText: 'Ex : Hippodrome, Bamako'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Annuler'),
        ),
        FilledButton(
          onPressed: _valider,
          child: const Text('Enregistrer'),
        ),
      ],
    );
  }
}