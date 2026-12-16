import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'plan_widgets.dart';

/// Absence : hors-gel ou arrêt des radiateurs choisis, relance en éco
/// quelques heures avant le retour, puis chacun reprend son programme ou son
/// mode d'avant le départ (appliqué par le serveur domotique).
class VacationScreen extends StatefulWidget {
  const VacationScreen({super.key});

  @override
  State<VacationScreen> createState() => _VacationScreenState();
}

enum _Kind { fresh, planned, started }

class _VacationScreenState extends State<VacationScreen> {
  static const _preheats = [6.0, 12.0, 24.0, 36.0];

  late ServerService _server;
  _Kind _kind = _Kind.fresh;
  bool _now = true;
  DateTime? _start;
  DateTime? _end;
  double _preheatH = 12;
  bool _frostMode = true;
  double _frost = 8;
  final Set<String> _sources = {};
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

  static _Kind _kindOf(Vacation? v) => v == null
      ? _Kind.fresh
      : v.inProgress
      ? _Kind.started
      : _Kind.planned;

  static bool _isTest(ServerDevice d) =>
      d.source.toLowerCase().contains('test') ||
      d.label.toLowerCase().contains('test');

  void _load() {
    final v = _server.plan?.current;
    final limits = _server.plan?.limits ?? const PlanLimits();
    _kind = _kindOf(v);
    _sources.clear();
    if (v != null) {
      _now = false;
      _start = fromTs(v.start);
      _end = fromTs(v.end);
      _preheatH = v.preheatH;
      _frostMode = v.frostMode;
      _frost = v.frost;
      _sources.addAll(v.sources);
    } else {
      _now = true;
      _start = null;
      _end = null;
      _preheatH = limits.preheatH;
      _frostMode = true;
      _frost = limits.frost;
      _sources.addAll([
        for (final d in _server.sortedDevices)
          if (!_isTest(d)) d.source,
      ]);
    }
    _dirty = false;
  }

  // Absence changée ailleurs : reprise si rien n'est modifié ici, ou si son
  // genre change (départ, retour)
  void _onServer() {
    if (!_dirty || _kind != _kindOf(_server.plan?.current)) {
      setState(_load);
    } else {
      setState(() {});
    }
  }

  void _change(VoidCallback f) => setState(() {
    f();
    _dirty = true;
  });

  Future<DateTime?> _pickDateTime(DateTime? initial, String help) async {
    final now = DateTime.now();
    final base = initial ?? now.add(const Duration(days: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: base.isBefore(now) ? now : base,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
      helpText: help,
    );
    if (date == null || !mounted) return null;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: base.hour, minute: base.minute),
      helpText: help,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  String _summary() => vacationSummary(
    started: _kind == _Kind.started,
    now: _now,
    start: _start == null ? null : toTs(_start!),
    end: _end == null ? null : toTs(_end!),
    preheatH: _preheatH,
    frostMode: _frostMode,
    frost: _frost,
    count: _sources.length,
  );

  Future<void> _save() async {
    final messenger = ScaffoldMessenger.of(context);
    void tell(String text) =>
        messenger.showSnackBar(SnackBar(content: Text(text)));
    final started = _kind == _Kind.started;
    if (_end == null) return tell('Indique la date et l\'heure du retour');
    final Map<String, dynamic> body;
    if (started) {
      body = {'action': 'edit', 'end': toTs(_end!), 'preheat_h': _preheatH};
    } else {
      if (!_now && _start == null) {
        return tell('Indique la date et l\'heure du départ');
      }
      if (_sources.isEmpty) return tell('Choisis au moins un radiateur');
      if (_now &&
          !await _confirm('Partir maintenant ?', _summary(), 'Partir')) {
        return;
      }
      body = {
        'action': 'set',
        'start': _now ? toTs(DateTime.now()) : toTs(_start!),
        'end': toTs(_end!),
        'preheat_h': _preheatH,
        'mode': _frostMode ? 'frost' : 'off',
        'frost': _frost,
        'sources': _sources.toList(),
      };
    }
    if (!mounted) return;
    setState(() => _saving = true);
    final ok = await serverCall(
      context,
      () => _server.vacation(body),
      done: started ? 'Retour modifié' : 'Absence programmée',
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (ok) _load();
    });
  }

  Future<void> _cancel() async {
    if (!await _confirm(
      'Annuler l\'absence ?',
      'Rien n\'a encore été changé sur les radiateurs.',
      'Annuler l\'absence',
    )) {
      return;
    }
    if (!mounted) return;
    final ok = await serverCall(
      context,
      () => _server.vacation({'action': 'cancel'}),
      done: 'Absence annulée',
    );
    if (ok && mounted) setState(_load);
  }

  Future<bool> _confirm(String title, String text, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Retour'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  @override
  Widget build(BuildContext context) {
    final started = _kind == _Kind.started;
    final limits = _server.plan?.limits ?? const PlanLimits();
    final preheats = {..._preheats, _preheatH}.toList()..sort();
    final status = _server.isReady
        ? vacationBanner(_server.plan, _server.waitingRestores)
        : null;
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Absence'),
            Text(
              'Arrêt ou hors-gel, puis relance avant le retour',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
      body: !_server.isReady
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Serveur domotique injoignable',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (status != null) ...[
                  Card(
                    color: vacationColor.withValues(alpha: 0.12),
                    child: ListTile(
                      leading: const Icon(Icons.luggage, color: vacationColor),
                      title: Text(status.$1),
                      subtitle: Text(status.$2),
                    ),
                  ),
                  if (_server.plan?.current?.inProgress == true)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: FilledButton.icon(
                        onPressed: () => confirmBackNow(context),
                        icon: const Icon(Icons.home),
                        label: const Text('Je rentre maintenant'),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(48),
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
                _section('Départ'),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Maintenant')),
                    ButtonSegment(value: false, label: Text('Plus tard')),
                  ],
                  selected: {_now},
                  onSelectionChanged: started
                      ? null
                      : (s) => _change(() => _now = s.first),
                ),
                if (!_now)
                  _dateTile(
                    _start,
                    'Date et heure du départ',
                    enabled: !started,
                    onPicked: (d) => _change(() => _start = d),
                  ),
                const SizedBox(height: 16),
                _section('Retour'),
                _dateTile(
                  _end,
                  'Date et heure du retour',
                  onPicked: (d) => _change(() => _end = d),
                ),
                const SizedBox(height: 16),
                _section('Relance en éco avant le retour'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final h in preheats)
                      ChoiceChip(
                        label: Text(
                          '${h.toStringAsFixed(h % 1 == 0 ? 0 : 1)} h',
                        ),
                        selected: h == _preheatH,
                        onSelected: (_) => _change(() => _preheatH = h),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                _section('Pendant l\'absence'),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.ac_unit),
                      label: Text('Hors-gel'),
                    ),
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.power_settings_new),
                      label: Text('Arrêt complet'),
                    ),
                  ],
                  selected: {_frostMode},
                  onSelectionChanged: started
                      ? null
                      : (s) => _change(() => _frostMode = s.first),
                ),
                if (_frostMode)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Température hors-gel'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: started || _frost - 0.5 < limits.frostMin
                              ? null
                              : () => _change(() => _frost -= 0.5),
                        ),
                        Text(
                          '${_frost.toStringAsFixed(1).replaceAll('.', ',')} °C',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: started || _frost + 0.5 > limits.frostMax
                              ? null
                              : () => _change(() => _frost += 0.5),
                        ),
                      ],
                    ),
                  ),
                Text(
                  _frostMode
                      ? 'Chaque radiateur choisi reste allumé, en éco à cette '
                            'température (même s\'il était éteint), pour '
                            'protéger du gel ; ses consignes sont rétablies à '
                            'la relance.'
                      : 'Les radiateurs allumés sont éteints (aucune mesure '
                            'pendant l\'absence) ; ceux déjà éteints ne sont '
                            'pas touchés.',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 16),
                _section('Radiateurs'),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final d in _server.sortedDevices)
                      FilterChip(
                        label: Text(d.label),
                        selected: _sources.contains(d.source),
                        onSelected: started
                            ? null
                            : (on) => _change(
                                () => on
                                    ? _sources.add(d.source)
                                    : _sources.remove(d.source),
                              ),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_summary()),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.luggage),
                  label: Text(
                    started
                        ? 'Enregistrer le retour'
                        : _kind == _Kind.planned
                        ? 'Mettre à jour l\'absence'
                        : 'Programmer l\'absence',
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
                if (_kind == _Kind.planned)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OutlinedButton(
                      onPressed: _saving ? null : _cancel,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        foregroundColor: Colors.red,
                      ),
                      child: const Text('Annuler l\'absence'),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _dateTile(
    DateTime? value,
    String help, {
    bool enabled = true,
    required ValueChanged<DateTime> onPicked,
  }) => ListTile(
    contentPadding: EdgeInsets.zero,
    enabled: enabled,
    leading: const Icon(Icons.event),
    title: Text(
      value == null ? 'Choisir…' : longText(toTs(value)),
      style: value == null ? const TextStyle(color: Colors.grey) : null,
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final picked = await _pickDateTime(value, help);
      if (picked != null) onPicked(picked);
    },
  );

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      title,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: Colors.grey,
        letterSpacing: 1.1,
      ),
    ),
  );
}
