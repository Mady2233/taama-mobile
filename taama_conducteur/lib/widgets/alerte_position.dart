// lib/widgets/alerte_position.dart
//
// Accueil chauffeur, en ligne : sa position n'arrive plus au serveur, donc
// aucune demande ne lui sera proposée (fenêtre de fraîcheur de 45 s, voir
// LocationService.positionPerdue). Le plus souvent, le téléphone a tué le
// service de position pour économiser la batterie.
//
// Plus grave que AlerteSonnerie — là, le chauffeur attend des courses qui ne
// viendront jamais : fond rouge, pas un simple liseré.

import 'package:flutter/material.dart';

import '../theme/couleurs_taama.dart';

class AlertePositionPerdue extends StatelessWidget {
  const AlertePositionPerdue({super.key, required this.onRegler});

  /// Ouvre les réglages d'économie de batterie du téléphone.
  final VoidCallback onRegler;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('alerte-position-perdue'),
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
      decoration: BoxDecoration(
        // Fond plein, là où AlerteSonnerie n'a qu'un liseré : on ne peut pas le
        // manquer.
        color: CouleursTaama.terreCuite,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(color: CouleursTaama.ombreLegere, blurRadius: 12, offset: Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.location_disabled_rounded, color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Les clients ne te voient plus',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Ta position n’arrive plus à Taama : tu ne recevras aucune demande '
            'tant que ça dure. Le plus souvent, le téléphone a coupé Taama pour '
            'économiser la batterie.',
            style: TextStyle(color: Colors.white, fontSize: 13.5, height: 1.3),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: onRegler,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Régler', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
        ],
      ),
    );
  }
}
