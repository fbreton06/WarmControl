import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'radiator_screen.dart';

/// Pages des radiateurs, parcourues par balayage horizontal de façon
/// circulaire (après le dernier revient le premier).
class RadiatorPager extends StatefulWidget {
  const RadiatorPager({super.key, required this.initialIndex});

  final int initialIndex;

  @override
  State<RadiatorPager> createState() => _RadiatorPagerState();
}

class _RadiatorPagerState extends State<RadiatorPager> {
  // Page de départ loin de 0 : on peut balayer vers la gauche comme vers la droite
  static const _loops = 1000;

  late final PageController _controller;

  @override
  void initState() {
    super.initState();
    final count = context.read<AppState>().radiators.length;
    _controller = PageController(
      initialPage: count * _loops + widget.initialIndex,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radiators = context.watch<AppState>().radiators;
    if (radiators.isEmpty) {
      return const Scaffold(body: Center(child: Text('Aucun radiateur')));
    }
    return PageView.builder(
      controller: _controller,
      // Un seul radiateur : rien à parcourir
      physics: radiators.length > 1
          ? null
          : const NeverScrollableScrollPhysics(),
      itemBuilder: (_, page) {
        final index = page % radiators.length;
        return RadiatorScreen(
          radiator: radiators[index],
          position: '${index + 1} / ${radiators.length}',
        );
      },
    );
  }
}
