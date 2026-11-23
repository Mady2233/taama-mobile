// Notifications : réglages iOS présents (sinon le plugin refuse de démarrer
// sur iPhone), aucune demande de permission dans ces réglages, et la
// permission demandée seulement si le chauffeur n'a encore rien répondu.
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taama_conducteur/services/notification_service.dart';

void main() {
  late List<String> appels;

  void simuler(AuthorizationStatus statut, {bool echec = false}) {
    appels = [];
    NotificationService.lireAutorisation = () async {
      appels.add('lire');
      if (echec) throw Exception('Firebase injoignable');
      return statut;
    };
    NotificationService.demanderAutorisation = () async => appels.add('demander');
  }

  test('réglages iOS présents, sans aucune demande de permission au démarrage', () {
    final ios = NotificationService.parametresNotificationsLocales.iOS;
    expect(ios, isNotNull);
    expect(ios!.requestAlertPermission, isFalse);
    expect(ios.requestBadgePermission, isFalse);
    expect(ios.requestSoundPermission, isFalse);
    expect(NotificationService.parametresNotificationsLocales.android, isNotNull);
  });

  test('jamais répondu : la permission est demandée', () async {
    simuler(AuthorizationStatus.notDetermined);
    await NotificationService.demanderPermissionSiBesoin();
    expect(appels, ['lire', 'demander']);
  });

  test('déjà accordée ou refusée : rien n’est redemandé', () async {
    for (final statut in [AuthorizationStatus.authorized, AuthorizationStatus.denied, AuthorizationStatus.provisional]) {
      simuler(statut);
      await NotificationService.demanderPermissionSiBesoin();
      expect(appels, ['lire'], reason: '$statut');
    }
  });

  test('deux appels à la fois : une seule demande', () async {
    simuler(AuthorizationStatus.notDetermined);
    await Future.wait([
      NotificationService.demanderPermissionSiBesoin(),
      NotificationService.demanderPermissionSiBesoin(),
    ]);
    expect(appels, ['lire', 'demander']);
  });

  test('Firebase en échec : rien ne casse', () async {
    simuler(AuthorizationStatus.notDetermined, echec: true);
    await NotificationService.demanderPermissionSiBesoin();
    expect(appels, ['lire']);
  });
}
