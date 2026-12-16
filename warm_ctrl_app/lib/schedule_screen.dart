import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'plan_widgets.dart';

/// Carte « Programme de la semaine » de la page d'un radiateur : plages éco,
/// activation, prochaine bascule, reprise après une dérogation. Rien tant
/// que le serveur domotique n'est pas joint ou ne connaît pas ce radiateur.
class ScheduleCard extends StatelessWidget {
  const ScheduleCard({super.key, required this.topic});

  final String topic;

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppState>().server;
    return ListenableBuilder(
      listenable: server,
      builder: (context, _) {
        final device = server.devices[topic];
        if (!server.isReady || device == null) return const SizedBox.shrink();
        final schedule = server.plan!.schedules[topic];
        final enabled = schedule?.enabled ?? false;
        final override = device.plan.override && enabled;
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.schedule),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Programme de la semaine',
                              style: TextStyle(fontSize: 16),
                            ),
                            Text(
                              schedule == null || !schedule.hasRanges
                                  ? 'Aucune plage éco : « Modifier » pour en créer'
                                  : enabled
                                  ? 'Actif : le mode éco suit les plages vertes'
                                  : 'Désactivé',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: enabled,
                        onChanged: (on) => _toggle(context, schedule, on),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Opacity(
                      opacity: enabled ? 1 : 0.45,
                      child: WeekBars(
                        days: (schedule ?? Schedule.empty()).days,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: PlanLine(topic: topic)),
                      if (override)
                        TextButton(
                          onPressed: () => serverCall(
                            context,
                            () => server.resume(topic),
                            done: 'Retour au programme',
                          ),
                          child: const Text('Reprendre'),
                        ),
                      TextButton.icon(
                        onPressed: () => openScheduleEditor(context, topic),
                        icon: const Icon(Icons.edit, size: 18),
                        label: const Text('Modifier'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _toggle(
    BuildContext context,
    Schedule? schedule,
    bool on,
  ) async {
    // Sans plage, activer ouvre l'éditeur
    if (schedule == null || !schedule.hasRanges) {
      await openScheduleEditor(context, topic);
      return;
    }
    final server = context.read<AppState>().server;
    await serverCall(
      context,
      () => server.setSchedules({
        topic: Schedule(enabled: on, days: schedule.days),
      }),
      done: on ? 'Programme activé' : 'Programme désactivé',
    );
  }
}

Future<void> openScheduleEditor(BuildContext context, String topic) =>
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ScheduleEditorScreen(topic: topic)),
    );

/// Éditeur du programme d'un radiateur : plages éco de chaque jour, au
/// quart d'heure, « Copier vers… » d'autres jours et d'autres radiateurs.
class ScheduleEditorScreen extends StatefulWidget {
  const ScheduleEditorScreen({super.key, required this.topic});

  final String topic;

  @override
  State<ScheduleEditorScreen> createState() => _ScheduleEditorScreenState();
}

class _ScheduleEditorScreenState extends State<ScheduleEditorScreen> {
  late ServerService _server;
  late List<List<Range>> _days;
  String _loaded = ''; // programme du serveur repris dans le brouillon
  final Set<String> _targets = {};
  int? _copyFrom;
  final Set<int> _copyDays = {};
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _server = context.read<AppState>().server;
    _load();
    _server.addListener(_onServer);
  }

  @override
  void dispose() {
    _server.removeListener(_onServer);
    super.dispose();
  }

  Schedule? get _schedule => _server.plan?.schedules[widget.topic];

  void _load() {
    final schedule = _schedule;
    _days = (schedule ?? Schedule.empty()).copyDays();
    _loaded = jsonEncode(schedule?.toJson());
  }

  // Programme changé ailleurs (tableau de bord, autre téléphone) : repris
  // tant que rien n'est modifié ici
  void _onServer() {
    if (!_dirty && jsonEncode(_schedule?.toJson()) != _loaded) {
      setState(_load);
    }
  }

  void _change(VoidCallback f) => setState(() {
    f();
    _dirty = true;
  });

  Future<void> _pickTime(int day, int index, bool isStart) async {
    final range = _days[day][index];
    final current = isStart ? range[0] : range[1] % dayMinutes;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
      helpText: isStart ? 'Début de la plage éco' : 'Fin de la plage éco',
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return;
    // Au quart d'heure, comme le tableau de bord
    final minutes =
        (((picked.hour * 60 + picked.minute) / 15).round() * 15) % dayMinutes;
    _change(() {
      final start = isStart ? minutes : range[0];
      final end = isStart ? range[1] % dayMinutes : minutes;
      _days[day][index] = rangeOf(start, end);
    });
  }

  Future<void> _save() async {
    final days = [
      for (final d in _days) [...d]..sort((a, b) => a[0].compareTo(b[0])),
    ];
    final has = days.any((d) => d.isNotEmpty);
    final previous = _schedule;
    // Un programme désactivé reste désactivé
    final keptOff = previous != null && !previous.enabled && previous.hasRanges;
    final schedules = {
      widget.topic: Schedule(enabled: has && !keptOff, days: days),
      for (final t in _targets) t: Schedule(enabled: has, days: days),
    };
    setState(() => _saving = true);
    final navigator = Navigator.of(context);
    final ok = await serverCall(
      context,
      () => _server.setSchedules(schedules),
      done: schedules.length > 1
          ? 'Programme enregistré pour ${schedules.length} radiateurs'
          : 'Programme enregistré',
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _dirty = false;
      navigator.pop();
    }
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Abandonner les modifications ?'),
        content: const Text('Le programme n\'a pas été enregistré.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Continuer'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Abandonner'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      _dirty = false;
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _server.devices[widget.topic]?.label ?? widget.topic;
    final schedule = _schedule;
    final off = schedule != null && !schedule.enabled && schedule.hasRanges;
    final others = _server.sortedDevices
        .where((d) => d.source != widget.topic)
        .toList();
    final spans = daySpans(_days);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Programme · $label'),
              const Text(
                'Plages éco de la semaine',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
          children: [
            if (off)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Programme désactivé : il le reste après enregistrement '
                  '(à réactiver sur la page du radiateur).',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
            for (var d = 0; d < 7; d++) _dayCard(d, spans[d]),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Appliquer aussi à',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Le même programme, activé, pour les radiateurs choisis.',
                      style: TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                    const SizedBox(height: 8),
                    if (others.isEmpty)
                      const Text(
                        'Aucun autre radiateur',
                        style: TextStyle(color: Colors.grey),
                      ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final o in others)
                          FilterChip(
                            label: Text(o.label),
                            selected: _targets.contains(o.source),
                            onSelected: (on) => _change(
                              () => on
                                  ? _targets.add(o.source)
                                  : _targets.remove(o.source),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _saving || !_server.isReady ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save),
          label: const Text('Enregistrer'),
        ),
      ),
    );
  }

  Widget _dayCard(int d, List<Range> spans) {
    final ranges = _days[d];
    final maxRanges = _server.plan?.limits.maxRanges ?? 8;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    days[d],
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => setState(() {
                    _copyFrom = _copyFrom == d ? null : d;
                    _copyDays.clear();
                  }),
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('Copier vers…'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: DayBar(spans: spans),
            ),
            for (var k = 0; k < ranges.length; k++) _rangeRow(d, k),
            Row(
              children: [
                TextButton.icon(
                  onPressed: ranges.length >= maxRanges
                      ? null
                      : () => _change(() {
                          final last = ranges.isEmpty ? null : ranges.last;
                          ranges.add(
                            last == null
                                ? [22 * 60, dayMinutes + 6 * 60 + 30]
                                : [last[0], last[1]],
                          );
                        }),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Ajouter une plage éco'),
                ),
              ],
            ),
            if (_copyFrom == d) _copyPanel(d),
          ],
        ),
      ),
    );
  }

  Widget _rangeRow(int d, int k) {
    final r = _days[d][k];
    final timeStyle = Theme.of(context).textTheme.titleMedium;
    return Row(
      children: [
        const Text('Éco de'),
        TextButton(
          onPressed: () => _pickTime(d, k, true),
          child: Text(hhmm(r[0]), style: timeStyle),
        ),
        const Text('à'),
        TextButton(
          onPressed: () => _pickTime(d, k, false),
          child: Text(hhmm(r[1]), style: timeStyle),
        ),
        if (r[1] > dayMinutes)
          const Flexible(
            child: Text(
              '(lendemain)',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
        const Spacer(),
        IconButton(
          tooltip: 'Supprimer la plage',
          icon: const Icon(Icons.close),
          onPressed: () => _change(() => _days[d].removeAt(k)),
        ),
      ],
    );
  }

  Widget _copyPanel(int d) {
    void preset(List<int> list) => setState(() {
      _copyDays
        ..clear()
        ..addAll(list.where((t) => t != d));
    });
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 4, 8, 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Copier les plages de ce jour vers :',
            style: TextStyle(color: Colors.grey, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (var t = 0; t < 7; t++)
                if (t != d)
                  FilterChip(
                    label: Text(daysShort[t]),
                    selected: _copyDays.contains(t),
                    onSelected: (on) => setState(
                      () => on ? _copyDays.add(t) : _copyDays.remove(t),
                    ),
                  ),
            ],
          ),
          Wrap(
            spacing: 6,
            children: [
              ActionChip(
                label: const Text('Lun → ven'),
                onPressed: () => preset([0, 1, 2, 3, 4]),
              ),
              ActionChip(
                label: const Text('Week-end'),
                onPressed: () => preset([5, 6]),
              ),
              ActionChip(
                label: const Text('Tous'),
                onPressed: () => preset([0, 1, 2, 3, 4, 5, 6]),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton(
              onPressed: _copyDays.isEmpty
                  ? null
                  : () => _change(() {
                      for (final t in _copyDays) {
                        _days[t] = [for (final r in _days[d]) List.of(r)];
                      }
                      _copyFrom = null;
                      _copyDays.clear();
                    }),
              child: const Text('Copier'),
            ),
          ),
        ],
      ),
    );
  }
}
