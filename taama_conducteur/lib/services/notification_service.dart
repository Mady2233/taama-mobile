import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart';
import 'annulations_course.dart';
import 'api_service.dart';
import 'demande_entrante_navigator.dart';
import 'enregistrement_jeton.dart';
import 'sonnerie_notification.dart';

/// Canal Android général (messages, annulations…). Référencé également côté
/// backend (envoyer_notification, trajets/notifications.py) et dans
/// AndroidManifest.xml (canal par défaut FCM) : les trois doivent rester
/// alignés sur le même identifiant 'taama_notifications'.
const AndroidNotificationChannel _canalNotificationsTaama =
    AndroidNotificationChannel(
  'taama_notifications',
  'Notifications Taama',
  description: 'Messages et informations importantes',
  importance: Importance.max,
  playSound: true,
);

/// Identifiant du canal des demandes de course. Doit être IDENTIQUE à celui
/// envoyé par le backend pour les notifications `nouvelle_demande`
/// (android.notification.channel_id).
const String idCanalDemandesCourse = 'taama_demandes_course';

/// Canal dédié aux demandes de course : sonnerie Taama (fichier
/// android/app/src/main/res/raw/sonnerie_course.wav), vibration longue,
/// importance MAX (pop-up même téléphone verrouillé), comme un appel.
///
/// Canal distinct de 'taama_notifications' : Android fige le son d'un canal à
/// sa création — modifier celui d'un canal déjà installé n'a aucun effet sur
/// les téléphones des chauffeurs. Pour changer de sonnerie plus tard, il
/// faudra donc un NOUVEL identifiant (ex. 'taama_demandes_course_v2').
final AndroidNotificationChannel _canalDemandesCourse = AndroidNotificationChannel(
  idCanalDemandesCourse,
  'Demandes de course',
  description: 'Sonnerie quand un client te demande une course',
  importance: Importance.max,
  playSound: true,
  sound: const RawResourceAndroidNotificationSound('sonnerie_course'),
  enableVibration: true,
  vibrationPattern: Int64List.fromList([0, 600, 300, 600, 300, 600]),
);

/// Handler de messages FCM reçus alors que l'app est en arrière-plan, tuée,
/// ou le téléphone verrouillé. Doit être une fonction top-level (pas une
/// méthode de classe) avec cette annotation exacte — exigé par le plugin
/// firebase_messaging pour pouvoir relancer un isolate Dart dédié en dehors
/// du cycle de vie normal de l'app.
///
/// Android a déjà affiché la notification de FCM (bloc `notification`, voir
/// envoyer_notification côté backend), qui ne sonne qu'une fois. Pour une
/// nouvelle demande, elle est remplacée par une sonnerie en boucle
/// (SonnerieNotification) ; une demande annulée coupe la sonnerie. Tout
/// échec laisse la notification de FCM telle quelle.
@pragma('vm:entry-point')
Future<void> gestionnaireMessageArrierePlan(RemoteMessage message) async {
  final type = message.data['type'];
  final demandeId = int.tryParse(message.data['demande_id']?.toString() ?? '');
  if (demandeId == null || (type != 'nouvelle_demande' && type != 'demande_annulee')) return;
  try {
    final plugin = FlutterLocalNotificationsPlugin();
    // Mêmes réglages qu'au premier plan : sur iPhone, des réglages Android
    // seuls font échouer l'initialisation.
    await plugin.initialize(NotificationService.parametresNotificationsLocales);
    if (type == 'nouvelle_demande') {
      await SonnerieNotification.sonner(
        plugin,
        demandeId: demandeId,
        titre: message.notification?.title,
        texte: message.notification?.body,
      );
    } else {
      await SonnerieNotification.arreter(demandeId, plugin: plugin);
    }
  } catch (_) {
    // La notification de FCM reste affichée : elle sonne au moins une fois.
  }
}

/// Gère tout ce qui concerne les notifications push :
/// - Demande de permission à l'utilisateur
/// - Récupération du token FCM (pour l'envoyer ensuite au backend)
/// - Affichage des notifications quand l'app est ouverte au premier plan
///   (par défaut, Firebase n'affiche rien automatiquement si l'app est ouverte,
///   il faut le faire nous-mêmes avec flutter_local_notifications)
class NotificationService {
  static final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  static final FlutterLocalNotificationsPlugin _notificationsLocales =
      FlutterLocalNotificationsPlugin();

  /// Le token FCM de cet appareil, récupéré après initialisation.
  /// Utilisé par les écrans de connexion pour l'envoyer au backend.
  static String? token;

  /// Demande le jeton à Firebase ; remplacé dans les tests.
  @visibleForTesting
  static Future<String?> Function() demanderJeton = () => FirebaseMessaging.instance.getToken();

  /// Réenregistre le jeton sur le serveur (EnregistrementJeton). Jeton encore
  /// inconnu (Firebase muet au démarrage) : il est redemandé à Firebase.
  static Future<void> reenregistrerJeton() async {
    if (!ApiService.estConnecte) return;
    var jeton = token;
    if (jeton == null) {
      try {
        jeton = await demanderJeton().timeout(const Duration(seconds: 12));
      } catch (_) {
        return; // Firebase injoignable : nouvel essai au prochain retour
      }
      if (jeton == null) return;
      token = jeton;
    }
    await EnregistrementJeton.enregistrer(jeton);
  }

  /// Réglages des notifications locales. iOS : jamais de demande de
  /// permission ici (Apple la veut au moment utile, voir
  /// [demanderPermissionSiBesoin]) ; sans ces réglages, le plugin refuse de
  /// démarrer sur iPhone (« iOS settings must be set »).
  static const InitializationSettings parametresNotificationsLocales = InitializationSettings(
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    iOS: DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    ),
  );

  /// Lit et demande l'autorisation ; remplacés dans les tests.
  @visibleForTesting
  static Future<AuthorizationStatus> Function() lireAutorisation =
      () async => (await FirebaseMessaging.instance.getNotificationSettings()).authorizationStatus;
  @visibleForTesting
  static Future<void> Function() demanderAutorisation = () => FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

  static Future<void>? _demandeEnCours;

  /// Demande la permission des notifications au moment où elle sert :
  /// quand le chauffeur passe en ligne, pour recevoir les demandes. Jamais au lancement. Seulement si
  /// le chauffeur n'a encore rien répondu : un refus n'est jamais redemandé (iOS
  /// ne le permet pas de toute façon). Une seule demande à la fois ; un
  /// échec ne bloque rien.
  static Future<void> demanderPermissionSiBesoin() {
    return _demandeEnCours ??= () async {
      try {
        if (await lireAutorisation() == AuthorizationStatus.notDetermined) {
          await demanderAutorisation();
        }
      } catch (e) {
        debugPrint('Permission des notifications : $e');
      } finally {
        _demandeEnCours = null;
      }
    }();
  }

  static DateTime? _dernierEssaiAuRetour;
  static const Duration intervalleRetour = Duration(minutes: 2);

  /// Retour au premier plan : seulement si le dernier enregistrement n'a pas
  /// réussi (jamais tenté, ou abandonné faute de réseau), au plus toutes les
  /// [intervalleRetour].
  static Future<void> reenregistrerSiEchec({DateTime? maintenant}) async {
    if (!EnregistrementJeton.aReessayer) return;
    final instant = maintenant ?? DateTime.now();
    final dernier = _dernierEssaiAuRetour;
    if (dernier != null && instant.difference(dernier) < intervalleRetour) return;
    _dernierEssaiAuRetour = instant;
    await reenregistrerJeton();
  }

  @visibleForTesting
  static void reinitialiserJeton() {
    token = null;
    _dernierEssaiAuRetour = null;
    demanderJeton = () => FirebaseMessaging.instance.getToken();
  }

  static Future<void> initialiser() async {
    // 1. Aucune demande de permission au lancement : voir
    // demanderPermissionSiBesoin, appelée au moment utile quand le chauffeur passe en ligne.

    // 2. Je configure l'affichage des notifications locales (pour le premier plan)
    //    et je crée les canaux AVANT toute notification — sinon la toute
    //    première demande reçue app fermée tomberait sur un canal inexistant
    //    (Android la rangerait alors dans le canal par défaut, sans sonnerie).
    if (!kIsWeb) {
      // Toucher la sonnerie d'une demande (app en arrière-plan) : l'écran de
      // la demande s'ouvre, sans resonner.
      await _notificationsLocales.initialize(
        parametresNotificationsLocales,
        onDidReceiveNotificationResponse: (reponse) => _ouvrirDemandeTouchee(reponse.payload),
      );
      final android = _notificationsLocales.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(_canalNotificationsTaama);
      await android?.createNotificationChannel(_canalDemandesCourse);
      await android?.createNotificationChannel(SonnerieNotification.canal);

      // App tuée, relancée par un toucher sur cette sonnerie.
      final lancement = await _notificationsLocales.getNotificationAppLaunchDetails();
      if (lancement?.didNotificationLaunchApp ?? false) {
        _ouvrirDemandeTouchee(lancement?.notificationResponse?.payload);
      }
    }

    // 2bis. Handler des messages reçus app en arrière-plan/tuée (voir
    // gestionnaireMessageArrierePlan ci-dessus) — DOIT être enregistré tôt,
    // avant que le premier message puisse arriver.
    FirebaseMessaging.onBackgroundMessage(gestionnaireMessageArrierePlan);

    // 3. Je récupère le token de cet appareil
    try {
      token = await _messaging.getToken();
      // Le token identifie l'appareil : jamais dans les logs en production.
      if (kDebugMode) debugPrint('Token FCM récupéré : $token');
    } catch (e) {
      debugPrint('Erreur lors de la récupération du token FCM : $e');
    }

    // 4. Notifications reçues quand l'app est ouverte au premier plan.
    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      if (kDebugMode) {
        debugPrint('Notification reçue au premier plan : ${message.notification?.title}');
      }
      if (_estNouvelleDemande(message.data)) {
        // App ouverte : l'écran de demande s'ouvre tout de suite et
        // DemandeEntranteNavigator lance la sonnerie en boucle. Pas de
        // notification système en plus (elle ferait sonner deux fois).
        _traiterDonneesNotification(message.data);
        return;
      }
      _afficherNotificationLocale(message);
      _traiterDonneesNotification(message.data);
    });

    // 4bis. L'utilisateur tape la notification alors que l'app était en
    // arrière-plan (pas tuée) : Firebase relance ce listener au retour au
    // premier plan avec le message qui a été tapé. Le téléphone a déjà sonné
    // (notification système) : on ouvre l'écran sans relancer la sonnerie.
    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      _traiterDonneesNotification(message.data, sonner: false);
    });

    // 4ter. L'app était tuée et a été relancée par un tap sur la
    // notification : le message qui a servi à la relancer est récupéré ici.
    final messageInitial = await _messaging.getInitialMessage();
    if (messageInitial != null) {
      _traiterDonneesNotification(messageInitial.data, sonner: false);
    }

    // 5. Si le token change (rare mais possible), je le garde à jour ET je
    // le renvoie au backend — sinon DeviceToken reste sur l'ancien token
    // (mort dès la rotation), et le conducteur arrête silencieusement de
    // recevoir les sonneries de course. Réponse vérifiée, nouveaux essais
    // espacés : EnregistrementJeton (aussi au démarrage et à la connexion).
    _messaging.onTokenRefresh.listen((nouveauToken) {
      token = nouveauToken;
      if (kDebugMode) debugPrint('Token FCM mis à jour : $nouveauToken');
      unawaited(EnregistrementJeton.enregistrer(nouveauToken));
    });
  }

  static bool _estNouvelleDemande(Map<String, dynamic> donnees) =>
      donnees['type'] == 'nouvelle_demande';

  static void _ouvrirDemandeTouchee(String? payload) {
    final demandeId = SonnerieNotification.demandeDepuisPayload(payload);
    if (demandeId == null) return;
    DemandeEntranteNavigator.afficherSiNecessaire(demandeId, sonner: false);
  }

  /// Ouvre l'écran de demande entrante si ces données FCM correspondent à
  /// une nouvelle demande instantanée assignée — que l'app soit au premier
  /// plan (onMessage), relancée depuis l'arrière-plan (onMessageOpenedApp)
  /// ou depuis un état tué (getInitialMessage). Ignore silencieusement tout
  /// autre type de notification (chat, annulation, etc.).
  static void _traiterDonneesNotification(
    Map<String, dynamic> donnees, {
    bool sonner = true,
  }) {
    if (donnees['type'] == 'demande_annulee') {
      final id = int.tryParse(donnees['demande_id']?.toString() ?? '');
      if (id != null) {
        AnnulationsCourse.signaler(id);
        SonnerieNotification.arreter(id);
      }
      return;
    }
    if (!_estNouvelleDemande(donnees)) return;
    final demandeId = int.tryParse(donnees['demande_id']?.toString() ?? '');
    if (demandeId == null) return;
    DemandeEntranteNavigator.afficherSiNecessaire(demandeId, sonner: sonner);
  }

  static Future<void> _afficherNotificationLocale(RemoteMessage message) async {
    if (kIsWeb) return; // Le web gère ça différemment, on simplifie pour l'instant

    const details = AndroidNotificationDetails(
      'taama_notifications', // ID du canal
      'Notifications Taama',
      importance: Importance.high,
      priority: Priority.high,
    );

    await _notificationsLocales.show(
      DateTime.now().millisecondsSinceEpoch ~/ 1000, // ID unique basé sur l'heure
      message.notification?.title ?? 'Taama',
      message.notification?.body ?? '',
      const NotificationDetails(android: details),
    );
  }
}
