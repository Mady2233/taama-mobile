import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fond de carte : valeurs par défaut injectées au build (--dart-define),
/// surchargeables dynamiquement depuis taama_backend au démarrage de l'app
/// (avec sauvegarde locale dans SharedPreferences).
/// Fichier identique dans taama_app et taama_conducteur.
///
///   flutter build … \
///     --dart-define=MAP_TILES_LIGHT=https://…/{z}/{x}/{y}{r}.png \
///     --dart-define=MAP_TILES_DARK=https://…/{z}/{x}/{y}{r}.png \
///     --dart-define="CARTE_ATTRIBUTION=© CARTO © OpenStreetMap contributors" \
///     --dart-define=CARTE_REPERES_FOND=pharmacie,banque \
///     --dart-define=CARTE_QUARTIERS_FOND=tous
///
/// {r} (facultatif) : remplacé par « @2x » sur un écran haute densité
/// (tuiles nettes), par rien ailleurs. Voir fond_carte.dart.
///
/// Sans adresse de tuiles : aucune requête, la carte affiche « Carte
/// indisponible pour le moment ». Une release sans ces valeurs est refusée
/// par android/app/build.gradle.kts. Voir CONTEXTE.md §4.1.
class CarteConfig {
  CarteConfig._();

  // Valeurs figées au build (utilisées au premier démarrage ou hors ligne)
  static const String _tuilesJourBuild = String.fromEnvironment('MAP_TILES_LIGHT');
  static const String _tuilesNuitBuild = String.fromEnvironment('MAP_TILES_DARK');
  static const String _attributionBuild = String.fromEnvironment(
    'CARTE_ATTRIBUTION',
    defaultValue: '© OpenStreetMap contributors',
  );

  // Clés de stockage local pour mémoriser la dernière config reçue du backend
  static const String _clePrefsJour = 'taama_map_tiles_light';
  static const String _clePrefsNuit = 'taama_map_tiles_dark';
  static const String _clePrefsAttribution = 'taama_carte_attribution';

  // Notifier réactif : permet à FondCarteTaama de se reconstruire dès que
  // le backend envoie de nouvelles URLs de tuiles.
  static final ValueNotifier<int> version = ValueNotifier<int>(0);

  static String _tuilesJourActives = _tuilesJourBuild;
  static String _tuilesNuitActives = _tuilesNuitBuild;
  static String _attributionActive = _attributionBuild;

  static String get tuilesJour => _tuilesJourActives;
  static String get tuilesNuit => _tuilesNuitActives;
  static String get attribution => _attributionActive;

  /// Catégories de repères que le fond dessine déjà, séparées par des
  /// virgules (noms de CategorieRepere : pharmacie, banque…). La couche de
  /// repères Taama ne les répète pas.
  static const String reperesDuFond = String.fromEnvironment('CARTE_REPERES_FOND');

  /// Noms de quartiers que le fond dessine déjà : « aucun » (défaut),
  /// « principaux » ou « tous ». La couche Taama ne les répète pas.
  static const String quartiersDuFond =
      String.fromEnvironment('CARTE_QUARTIERS_FOND', defaultValue: 'aucun');

  static String tuiles({required bool nuit}) => nuit ? _tuilesNuitActives : _tuilesJourActives;

  static bool get configuree =>
      _tuilesJourActives.isNotEmpty && _tuilesNuitActives.isNotEmpty;

  /// À appeler dans main() avant runApp() : restaure la dernière configuration
  /// de carte envoyée par le backend si elle existe en cache local. Une valeur
  /// gardée illisible est ignorée : les valeurs du build restent.
  static Future<void> chargerDepuisCache({SharedPreferences? preferences}) async {
    final prefs = preferences ?? await SharedPreferences.getInstance();
    final jour = prefs.getString(_clePrefsJour) ?? '';
    final nuit = prefs.getString(_clePrefsNuit) ?? '';
    final attr = prefs.getString(_clePrefsAttribution) ?? '';
    if (_adresseValide(jour) && _adresseValide(nuit) && attr.isNotEmpty) {
      _activer(jour, nuit, attr);
    }
  }

  /// Configuration renvoyée par taama_backend. Rend vrai si les tuiles ou la
  /// mention ont changé.
  ///
  /// - Les deux adresses ET la mention valides : appliquées et gardées. Le
  ///   fournisseur change avec sa mention, jamais l'un sans l'autre.
  /// - Les deux adresses vides : retour aux valeurs du build, cache effacé.
  /// - Tout le reste (champ absent, adresse sans https ou sans {z}/{x}/{y},
  ///   mention manquante) : ignoré, rien ne change.
  static Future<bool> appliquerConfigDistante({
    String? mapTilesLight,
    String? mapTilesDark,
    String? carteAttribution,
    SharedPreferences? preferences,
  }) async {
    if (mapTilesLight == null || mapTilesDark == null) return false;
    final jour = mapTilesLight.trim();
    final nuit = mapTilesDark.trim();

    if (jour.isEmpty && nuit.isEmpty) {
      final aChange = _activer(_tuilesJourBuild, _tuilesNuitBuild, _attributionBuild);
      final prefs = preferences ?? await SharedPreferences.getInstance();
      await prefs.remove(_clePrefsJour);
      await prefs.remove(_clePrefsNuit);
      await prefs.remove(_clePrefsAttribution);
      return aChange;
    }

    final attr = carteAttribution?.trim() ?? '';
    if (!_adresseValide(jour) || !_adresseValide(nuit) || attr.isEmpty) return false;
    final aChange = _activer(jour, nuit, attr);
    final prefs = preferences ?? await SharedPreferences.getInstance();
    await prefs.setString(_clePrefsJour, jour);
    await prefs.setString(_clePrefsNuit, nuit);
    await prefs.setString(_clePrefsAttribution, attr);
    return aChange;
  }

  /// Une adresse de tuiles reçue du réseau : https, avec {z}, {x} et {y}.
  static bool _adresseValide(String url) =>
      url.startsWith('https://') &&
      url.contains('{z}') &&
      url.contains('{x}') &&
      url.contains('{y}');

  static bool _activer(String jour, String nuit, String attr) {
    if (jour == _tuilesJourActives && nuit == _tuilesNuitActives && attr == _attributionActive) {
      return false;
    }
    _tuilesJourActives = jour;
    _tuilesNuitActives = nuit;
    _attributionActive = attr;
    version.value++;
    return true;
  }

  /// Réinitialise aux valeurs du build (utile pour les tests unitaires).
  @visibleForTesting
  static void reinitialiserBuild() {
    _tuilesJourActives = _tuilesJourBuild;
    _tuilesNuitActives = _tuilesNuitBuild;
    _attributionActive = _attributionBuild;
    version.value++;
  }
}
