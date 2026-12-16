import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'app_state.dart';

/// Image d'application ESP32 envoyable en OTA (.bin commençant par l'octet
/// magique 0xE9 ; pas le .merged.bin, qui contient aussi le bootloader).
bool isFirmwareImage(String name, Uint8List bytes) =>
    name.endsWith('.bin') && bytes.isNotEmpty && bytes.first == 0xE9;

const firmwareImageError =
    'Ce fichier ne semble pas être une image firmware ESP32 (.bin)';

/// Mise à jour du firmware en Bluetooth : choix d'une image .bin (export
/// « Croquis → Exporter les binaires compilés » de l'IDE Arduino), envoi,
/// vérification MD5 par le module puis redémarrage.
class FirmwarePanel extends StatefulWidget {
  const FirmwarePanel({super.key, required this.radiator});

  final RadiatorController radiator;

  @override
  State<FirmwarePanel> createState() => _FirmwarePanelState();
}

class _FirmwarePanelState extends State<FirmwarePanel>
    with AutomaticKeepAliveClientMixin {
  // Un envoi continue si l'on passe à l'onglet configuration
  @override
  bool get wantKeepAlive => true;

  String? _name;
  Uint8List? _image;
  double? _progress; // null = pas d'envoi en cours
  String _message = '';
  bool _failed = false;

  Future<void> _pick() async {
    final result = await FilePicker.platform.pickFiles(withData: true);
    final file = result?.files.single;
    if (file == null || file.bytes == null) return;
    setState(() {
      _name = file.name;
      _image = file.bytes;
      _message = '';
      _failed = false;
      if (!isFirmwareImage(file.name, file.bytes!)) {
        _message = firmwareImageError;
        _failed = true;
        _image = null;
      }
    });
  }

  Future<void> _send() async {
    final ble = widget.radiator.ble;
    final image = _image;
    if (ble == null || image == null) return;
    setState(() {
      _progress = 0;
      _message = 'Envoi en cours…';
      _failed = false;
    });
    try {
      final message = await ble.updateFirmware(
        image,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (mounted) setState(() => _message = message);
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = 'Échec : $e';
          _failed = true;
        });
      }
    }
    if (mounted) setState(() => _progress = null);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final connected = widget.radiator.isConnected;
    final sending = _progress != null;
    return PopScope(
      canPop: !sending, // pas de retour pendant l'envoi
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Choisissez le fichier WarmCtrl.ino.bin exporté depuis l\'IDE '
            'Arduino. L\'envoi prend une à deux minutes ; gardez le '
            'téléphone près du radiateur. Le module vérifie l\'image puis '
            'redémarre.',
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: sending ? null : _pick,
            icon: const Icon(Icons.folder_open),
            label: Text(_name ?? 'Choisir le fichier .bin'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          if (_image != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${(_image!.length / 1024).toStringAsFixed(0)} Ko',
                style: const TextStyle(color: Colors.grey),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: (connected && _image != null && !sending) ? _send : null,
            icon: const Icon(Icons.system_update),
            label: const Text('Envoyer au module'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          const SizedBox(height: 24),
          if (sending) ...[
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 8),
            Text(
              '${(_progress! * 100).toStringAsFixed(0)} %',
              textAlign: TextAlign.center,
            ),
          ],
          if (_message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _message,
                textAlign: TextAlign.center,
                style: TextStyle(color: _failed ? Colors.red : null),
              ),
            ),
          if (!connected && !sending)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Module non connecté',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            ),
        ],
      ),
    );
  }
}
