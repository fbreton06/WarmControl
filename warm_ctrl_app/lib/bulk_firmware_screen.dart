import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'firmware_screen.dart';
import 'status_icons.dart';

enum _Phase { waiting, sending, done, failed, skipped }

class _Result {
  const _Result(this.phase, [this.message = '', this.progress = 0]);

  final _Phase phase;
  final String message;
  final double progress;
}

/// Mise à jour du firmware des radiateurs choisis dans la liste (tous au
/// départ) à partir d'un même fichier. Les modules sont mis à jour l'un après
/// l'autre ; ceux qui ne sont pas connectés sont ignorés et peuvent être
/// repris ensuite.
class BulkFirmwareScreen extends StatefulWidget {
  const BulkFirmwareScreen({super.key});

  @override
  State<BulkFirmwareScreen> createState() => _BulkFirmwareScreenState();
}

class _BulkFirmwareScreenState extends State<BulkFirmwareScreen> {
  String? _name;
  Uint8List? _image;
  String? _fileError;
  final Map<String, _Result> _results = {};
  late final Set<String> _selected = {
    for (final r in context.read<AppState>().radiators) r.id,
  };
  bool _running = false;
  bool _stopRequested = false;

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(withData: true);
    final file = result?.files.single;
    if (file == null || file.bytes == null) return;
    setState(() {
      _name = file.name;
      _results.clear(); // nouveau fichier : tout est à refaire
      if (isFirmwareImage(file.name, file.bytes!)) {
        _image = file.bytes;
        _fileError = null;
      } else {
        _image = null;
        _fileError = firmwareImageError;
      }
    });
  }

  /// Radiateurs choisis.
  List<RadiatorController> _chosen(List<RadiatorController> radiators) => [
    for (final r in radiators)
      if (_selected.contains(r.id)) r,
  ];

  /// Radiateurs choisis restant à mettre à jour (pas encore réussis avec ce
  /// fichier).
  List<RadiatorController> _pending(List<RadiatorController> radiators) => [
    for (final r in _chosen(radiators))
      if (_results[r.id]?.phase != _Phase.done) r,
  ];

  void _select(RadiatorController r, bool selected) =>
      setState(() => selected ? _selected.add(r.id) : _selected.remove(r.id));

  void _selectAll(List<RadiatorController> radiators, bool selected) =>
      setState(() {
        _selected.clear();
        if (selected) _selected.addAll(radiators.map((r) => r.id));
      });

  Future<void> _run(List<RadiatorController> radiators) async {
    final image = _image;
    if (image == null) return;
    final targets = _pending(radiators);
    setState(() {
      _running = true;
      _stopRequested = false;
      for (final r in targets) {
        _results[r.id] = const _Result(_Phase.waiting);
      }
    });
    for (final r in targets) {
      if (!mounted) return;
      if (_stopRequested) {
        setState(
          () => _results[r.id] = const _Result(_Phase.skipped, 'arrêté'),
        );
        continue;
      }
      final ble = r.ble;
      if (ble == null || !r.isConnected) {
        setState(
          () => _results[r.id] = const _Result(_Phase.skipped, 'non connecté'),
        );
        continue;
      }
      setState(() => _results[r.id] = const _Result(_Phase.sending));
      try {
        final message = await ble.updateFirmware(
          image,
          onProgress: (p) {
            if (mounted) {
              setState(() => _results[r.id] = _Result(_Phase.sending, '', p));
            }
          },
        );
        if (mounted) {
          setState(() => _results[r.id] = _Result(_Phase.done, message));
        }
      } catch (e) {
        if (mounted) {
          setState(() => _results[r.id] = _Result(_Phase.failed, '$e'));
        }
      }
    }
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final radiators = context.watch<AppState>().radiators;
    final chosen = _chosen(radiators);
    final pending = _pending(radiators);
    final done = chosen.length - pending.length;
    return PopScope(
      canPop: !_running, // pas de retour pendant l'envoi
      child: Scaffold(
        appBar: AppBar(title: const Text('Mise à jour des radiateurs')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Choisissez le fichier WarmCtrl.ino.bin exporté depuis l\'IDE '
              'Arduino. Il est envoyé aux radiateurs cochés l\'un après '
              'l\'autre (une à deux minutes chacun) ; chaque module vérifie '
              'l\'image '
              'puis redémarre. Les radiateurs non connectés sont ignorés : '
              'relancez l\'envoi quand ils sont joignables.',
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: _running ? null : _pick,
              icon: const Icon(Icons.folder_open),
              label: Text(_name ?? 'Choisir le fichier .bin'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
            if (_fileError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _fileError!,
                  style: const TextStyle(color: Colors.red),
                ),
              )
            else if (_image != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '${(_image!.length / 1024).toStringAsFixed(0)} Ko',
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
            const SizedBox(height: 16),
            if (_running)
              OutlinedButton.icon(
                onPressed: _stopRequested
                    ? null
                    : () => setState(() => _stopRequested = true),
                icon: const Icon(Icons.stop),
                label: Text(
                  _stopRequested
                      ? 'Arrêt après le radiateur en cours…'
                      : 'Arrêter après le radiateur en cours',
                ),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              )
            else
              FilledButton.icon(
                onPressed: (_image != null && pending.isNotEmpty)
                    ? () => _run(radiators)
                    : null,
                icon: const Icon(Icons.system_update),
                label: Text(
                  done == 0
                      ? 'Mettre à jour ${chosen.length} radiateur(s)'
                      : 'Reprendre les ${pending.length} restant(s)',
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
            const SizedBox(height: 16),
            if (radiators.length > 1)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Tous les radiateurs'),
                tristate: true,
                value: chosen.isEmpty
                    ? false
                    : (chosen.length == radiators.length ? true : null),
                // Tous cochés → aucun ; sinon (aucun ou une partie) → tous
                onChanged: _running
                    ? null
                    : (_) => _selectAll(
                        radiators,
                        chosen.length != radiators.length,
                      ),
              ),
            for (final r in radiators)
              ListenableBuilder(
                listenable: r,
                builder: (context, _) => _RadiatorRow(
                  radiator: r,
                  result: _results[r.id],
                  selected: _selected.contains(r.id),
                  onSelected: _running ? null : (v) => _select(r, v),
                ),
              ),
            if (_results.isNotEmpty && !_running)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '$done/${chosen.length} à jour',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RadiatorRow extends StatelessWidget {
  const _RadiatorRow({
    required this.radiator,
    required this.result,
    required this.selected,
    required this.onSelected,
  });

  final RadiatorController radiator;
  final _Result? result;
  final bool selected;

  /// null pendant l'envoi : la sélection est figée.
  final ValueChanged<bool>? onSelected;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final (Widget trailing, String status) = switch (r?.phase) {
      null => (
        BleStatusIcon(state: radiator.connectionState),
        radiator.isConnected ? 'Prêt' : 'Non connecté',
      ),
      _Phase.waiting => (
        const Icon(Icons.hourglass_empty, color: Colors.grey),
        'En attente',
      ),
      _Phase.sending => (
        SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(value: r!.progress, strokeWidth: 3),
        ),
        'Envoi ${(r.progress * 100).toStringAsFixed(0)} %',
      ),
      _Phase.done => (
        const Icon(Icons.check_circle, color: Colors.green),
        r!.message,
      ),
      _Phase.failed => (
        const Icon(Icons.error, color: Colors.red),
        'Échec : ${r!.message}',
      ),
      _Phase.skipped => (
        const Icon(Icons.skip_next, color: Colors.grey),
        'Ignoré : ${r!.message}',
      ),
    };
    final onSelected = this.onSelected;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Checkbox(
        value: selected,
        onChanged: onSelected == null ? null : (v) => onSelected(v ?? false),
      ),
      title: Text(radiator.name),
      subtitle: Text(status),
      trailing: trailing,
      onTap: onSelected == null ? null : () => onSelected(!selected),
    );
  }
}
