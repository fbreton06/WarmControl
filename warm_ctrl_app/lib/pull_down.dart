import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

/// Tirer vers le bas, depuis le haut de [child], ouvre [onOpen] (les
/// réglages). [child] doit défiler verticalement avec
/// AlwaysScrollableScrollPhysics, même s'il tient dans l'écran.
class PullDownToOpen extends StatefulWidget {
  const PullDownToOpen({
    super.key,
    required this.label,
    required this.onOpen,
    required this.child,
  });

  final String label;
  final VoidCallback onOpen;
  final Widget child;

  @override
  State<PullDownToOpen> createState() => _PullDownToOpenState();
}

class _PullDownToOpenState extends State<PullDownToOpen> {
  static const _threshold = 90.0;

  double _pull = 0;
  bool _opened = false; // une seule ouverture par geste

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    var pull = _pull;
    if (n is OverscrollNotification &&
        n.dragDetails != null &&
        n.overscroll < 0) {
      pull -= n.overscroll; // physique « clamping » (Android)
    } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
      // physique « bouncing » (iOS) : la position passe sous le haut
      pull = (n.metrics.minScrollExtent - n.metrics.pixels).clamp(
        0,
        double.infinity,
      );
    } else if (n is ScrollEndNotification ||
        (n is UserScrollNotification && n.direction == ScrollDirection.idle)) {
      pull = 0;
      _opened = false;
    }
    if (pull != _pull) setState(() => _pull = pull);
    if (!_opened && _pull >= _threshold) {
      _opened = true;
      HapticFeedback.mediumImpact();
      widget.onOpen();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final progress = (_pull / _threshold).clamp(0.0, 1.0);
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          widget.child,
          if (_pull > 0)
            Positioned(
              top: 8 + 24 * progress,
              left: 0,
              right: 0,
              child: IgnorePointer(
                child: Opacity(
                  opacity: progress,
                  child: Center(
                    child: Chip(
                      avatar: Icon(
                        progress >= 1
                            ? Icons.settings
                            : Icons.keyboard_arrow_down,
                      ),
                      label: Text(widget.label),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Route qui descend du haut de l'écran (ouverte par [PullDownToOpen]).
Route<T> slideDownRoute<T>(Widget page) => PageRouteBuilder<T>(
  pageBuilder: (_, _, _) => page,
  transitionDuration: const Duration(milliseconds: 300),
  reverseTransitionDuration: const Duration(milliseconds: 250),
  transitionsBuilder: (_, animation, _, child) => SlideTransition(
    position: Tween(
      begin: const Offset(0, -1),
      end: Offset.zero,
    ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(animation),
    child: child,
  ),
);
