// lib/services/fin_de_course.dart
//
// « Course terminée » : l'écran de navigation le signale, l'accueil relit
// aussitôt les gains, le nombre de courses et la disponibilité (sans attendre
// le prochain tour de polling ni un tirer-pour-rafraîchir).

import 'package:flutter/foundation.dart';

class FinDeCourse {
  FinDeCourse._();

  /// Change à chaque course terminée par ce chauffeur.
  static final ValueNotifier<int> version = ValueNotifier<int>(0);

  static void signaler() => version.value++;
}
