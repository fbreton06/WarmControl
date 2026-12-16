import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'vacation_screen.dart';

/// Couleurs de la programmation, comme sur le tableau de bord web.
const ecoColor = Color(0xFF2E9D57);
const overrideColor = Color(0xFFD9822B);
const vacationColor = Color(0xFF3F6FD8);

Color planToneColor(PlanTone tone) => switch (tone) {
  PlanTone.normal => Colors.grey,
  PlanTone.override => overrideColor,
  PlanTone.vacation => vacationColor,
};

IconData planToneIcon(PlanInfo info) => switch (info.tone) {
  PlanTone.vacation => info.frost ? Icons.ac_unit : Icons.luggage,
  _ => Icons.schedule,
};

/// Programme ou absence d'un radiateur en une ligne (rien sans serveur, ou
/// si le serveur ne connaît pas son topic).
class PlanLine extends StatelessWidget {
  const PlanLine({super.key, required this.topic, this.size = 14});

  final String topic;
  final double size;

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppState>().server;
    return ListenableBuilder(
      listenable: server,
      builder: (context, _) {
        final device = server.devices[topic];
        final info = !server.isReady || device == null
            ? null
            : planInfo(device.plan, server.plan);
        if (info == null) return const SizedBox.shrink();
        final color = planToneColor(info.tone);
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(planToneIcon(info), size: size + 2, color: color),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                info.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: color, fontSize: size),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Barre d'une journée : plages éco en vert, heure courante en trait.
class DayBar extends StatelessWidget {
  const DayBar({
    super.key,
    required this.spans,
    this.nowMinute,
    this.height = 14,
  });

  final List<Range> spans;
  final int? nowMinute;
  final double height;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _DayBarPainter(
          spans,
          nowMinute,
          scheme.surfaceContainerHighest,
          scheme.onSurface,
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _DayBarPainter extends CustomPainter {
  _DayBarPainter(this.spans, this.nowMinute, this.background, this.nowColor);

  final List<Range> spans;
  final int? nowMinute;
  final Color background;
  final Color nowColor;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 3);
    final whole = RRect.fromRectAndRadius(Offset.zero & size, radius);
    canvas.save();
    canvas.clipRRect(whole);
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final eco = Paint()..color = ecoColor;
    for (final s in spans) {
      final left = s[0] / dayMinutes * size.width;
      final right = s[1] / dayMinutes * size.width;
      canvas.drawRect(Rect.fromLTRB(left, 0, right, size.height), eco);
    }
    // Heures repères
    final tick = Paint()..color = nowColor.withValues(alpha: 0.12);
    for (final h in [6, 12, 18]) {
      final x = h / 24 * size.width;
      canvas.drawRect(Rect.fromLTWH(x, 0, 1, size.height), tick);
    }
    canvas.restore();
    if (nowMinute != null) {
      final x = nowMinute! / dayMinutes * size.width;
      canvas.drawRect(
        Rect.fromLTWH(x - 1, -2, 2, size.height + 4),
        Paint()..color = nowColor,
      );
    }
  }

  @override
  bool shouldRepaint(_DayBarPainter old) =>
      old.spans != spans ||
      old.nowMinute != nowMinute ||
      old.background != background;
}

/// Les 7 jours d'un programme, aujourd'hui en gras avec l'heure courante.
class WeekBars extends StatelessWidget {
  const WeekBars({super.key, required this.days});

  final List<List<Range>> days;

  @override
  Widget build(BuildContext context) {
    final spans = daySpans(days);
    final now = DateTime.now();
    final today = now.weekday - 1;
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(
      children: [
        for (var d = 0; d < 7; d++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                SizedBox(
                  width: 36,
                  child: Text(
                    daysShort[d],
                    style: small?.copyWith(
                      fontWeight: d == today ? FontWeight.bold : null,
                    ),
                  ),
                ),
                Expanded(
                  child: DayBar(
                    spans: spans[d],
                    nowMinute: d == today ? now.hour * 60 + now.minute : null,
                  ),
                ),
              ],
            ),
          ),
        Row(
          children: [
            const SizedBox(width: 36),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  for (final h in [0, 6, 12, 18, 24])
                    Text('$h h', style: small?.copyWith(color: Colors.grey)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Bandeau d'absence du tableau de bord : absence prévue ou en cours, ou
/// radiateurs encore à rétablir. Toucher ouvre la page Absence.
class VacationBanner extends StatelessWidget {
  const VacationBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppState>().server;
    return ListenableBuilder(
      listenable: server,
      builder: (context, _) {
        if (!server.isReady) return const SizedBox.shrink();
        final waiting = server.waitingRestores;
        final text = vacationBanner(server.plan, waiting);
        if (text == null) return const SizedBox.shrink();
        final v = server.plan!.current;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: Card(
            color: vacationColor.withValues(alpha: 0.12),
            elevation: 0,
            margin: EdgeInsets.zero,
            child: InkWell(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const VacationScreen()),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(
                  children: [
                    Icon(
                      v != null && v.frostMode && v.phase == 'away'
                          ? Icons.ac_unit
                          : Icons.luggage,
                      color: vacationColor,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            text.$1,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            text.$2,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (v != null && v.inProgress)
                      TextButton(
                        onPressed: () => confirmBackNow(context),
                        child: const Text('Je rentre'),
                      )
                    else if (v == null)
                      TextButton(
                        onPressed: () => confirmForget(context),
                        child: const Text('Ne plus attendre'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Envoie une requête au serveur ; affiche son refus (ou [done] en cas de
/// succès) en bas de l'écran. Renvoie true en cas de succès.
Future<bool> serverCall(
  BuildContext context,
  Future<void> Function() call, {
  String? done,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await call();
    if (done != null) {
      messenger.showSnackBar(SnackBar(content: Text(done)));
    }
    return true;
  } on ServerException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String text,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    ) ==
    true;

/// « Je rentre maintenant » : relance et retour enchaînés.
Future<void> confirmBackNow(BuildContext context) async {
  final server = context.read<AppState>().server;
  if (!await _confirm(
    context,
    'Rentrer maintenant ?',
    'Les radiateurs reprennent tout de suite : consignes d\'avant le départ, '
        'puis leur programme ou leur mode d\'avant le départ.',
    'Je rentre',
  )) {
    return;
  }
  if (!context.mounted) return;
  await serverCall(
    context,
    () => server.vacation({'action': 'back'}),
    done: 'Bon retour !',
  );
}

/// Ne plus attendre les radiateurs à rétablir encore injoignables.
Future<void> confirmForget(BuildContext context) async {
  final server = context.read<AppState>().server;
  if (!await _confirm(
    context,
    'Ne plus attendre ${server.waitingRestores.join(', ')} ?',
    'À leur retour, ils resteront dans l\'état de l\'absence (hors-gel ou '
        'éteints) : à régler à la main.',
    'Ne plus attendre',
  )) {
    return;
  }
  if (!context.mounted) return;
  await serverCall(context, () => server.vacation({'action': 'forget'}));
}
