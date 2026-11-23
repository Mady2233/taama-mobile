// Message posé sur la carte de l'espace chauffeur quand elle montre Bamako
// faute de mieux (hors de la zone desservie, ou position inconnue).

import 'package:flutter/material.dart';

import '../theme/couleurs_taama.dart';

class MessageCarte extends StatelessWidget {
  const MessageCarte(this.texte, {super.key});

  final String texte;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('message-carte'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: CouleursTaama.indigo,
        borderRadius: BorderRadius.circular(18),
        boxShadow: const [
          BoxShadow(color: CouleursTaama.ombre, blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded, size: 18, color: Colors.white),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              texte,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
