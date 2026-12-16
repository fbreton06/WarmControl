import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'status_icons.dart';

/// Broker MQTT par lequel l'appli joint en priorité les radiateurs qui
/// répondent à son ping (le téléphone doit pouvoir joindre le broker, en
/// général sur le WiFi de la maison) ; à défaut, elle passe par le Bluetooth.
class MqttSettingsScreen extends StatefulWidget {
  const MqttSettingsScreen({super.key});

  @override
  State<MqttSettingsScreen> createState() => _MqttSettingsScreenState();
}

class _MqttSettingsScreenState extends State<MqttSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    final s = context.read<AppState>().mqtt.settings;
    _hostCtrl.text = s.host;
    _portCtrl.text = s.port.toString();
    _userCtrl.text = s.user;
    _passCtrl.text = s.password;
  }

  @override
  void dispose() {
    for (final c in [_hostCtrl, _portCtrl, _userCtrl, _passCtrl]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Reprend broker, port et utilisateur d'un radiateur joint en Bluetooth
  /// (son mot de passe MQTT n'est pas lisible).
  Future<void> _importFrom(RadiatorController radiator) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final cfg = await radiator.ble!.readConfig();
      String text(String key) => cfg[key]?.toString() ?? '';
      _hostCtrl.text = text('mqtt_host');
      _portCtrl.text = text('mqtt_port');
      _userCtrl.text = text('mqtt_user');
      _message =
          'Configuration de ${radiator.name} reprise : saisir le mot de passe '
          'si le broker en demande un.';
    } catch (e) {
      _message = 'Lecture impossible : $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    await context.read<AppState>().setMqttSettings(
      MqttSettings(
        host: _hostCtrl.text.trim(),
        port: int.parse(_portCtrl.text),
        user: _userCtrl.text.trim(),
        password: _passCtrl.text,
      ),
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final mqtt = state.mqtt;
    final connected = state.radiators.where((r) => r.isConnected).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Broker MQTT')),
      body: ListenableBuilder(
        listenable: mqtt,
        builder: (context, _) => Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'L\'appli pingue chaque radiateur sur son topic de '
                'publication (ex. warm/salon) et reçoit ses réponses sur '
                '${MqttService.appTopic}. Un radiateur qui répond est lu et '
                'commandé par MQTT, les autres par le Bluetooth. Le topic '
                'd\'un radiateur est appris à sa première connexion '
                'Bluetooth. Laisser le broker vide pour n\'utiliser que le '
                'Bluetooth.',
                style: TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 16),
              _status(mqtt),
              const SizedBox(height: 16),
              TextFormField(
                controller: _hostCtrl,
                decoration: const InputDecoration(
                  labelText: 'Broker (adresse IP ou nom)',
                ),
                keyboardType: TextInputType.url,
              ),
              TextFormField(
                controller: _portCtrl,
                decoration: const InputDecoration(labelText: 'Port'),
                keyboardType: TextInputType.number,
                validator: (v) {
                  final port = int.tryParse(v ?? '');
                  return (port == null || port <= 0 || port > 65535)
                      ? 'Port invalide'
                      : null;
                },
              ),
              TextFormField(
                controller: _userCtrl,
                decoration: const InputDecoration(
                  labelText: 'Utilisateur (optionnel)',
                ),
              ),
              TextFormField(
                controller: _passCtrl,
                obscureText: _obscure,
                decoration: InputDecoration(
                  labelText: 'Mot de passe (optionnel)',
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _busy ? null : _save,
                icon: const Icon(Icons.save),
                label: const Text('Enregistrer et connecter'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
              if (connected.isNotEmpty) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _importFrom(connected.first),
                  icon: const Icon(Icons.download),
                  label: Text('Reprendre la config de ${connected.first.name}'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
              ],
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _message!,
                    style: const TextStyle(color: Colors.grey),
                  ),
                ),
              if (state.radiators.isNotEmpty) ...[
                const SizedBox(height: 24),
                Text(
                  'Radiateurs',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                for (final r in state.radiators)
                  ListenableBuilder(
                    listenable: r,
                    builder: (context, _) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: MqttStatusIcon(state: r.mqttState),
                      title: Text(r.name),
                      subtitle: Text(r.mqttDescription),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _status(MqttService mqtt) {
    final (icon, color, text) = switch (mqtt.state) {
      MqttLinkState.disabled => (Icons.cloud_off, Colors.grey, 'Désactivé'),
      MqttLinkState.connecting => (
        Icons.cloud_sync,
        Colors.orange,
        'Connexion au broker…',
      ),
      MqttLinkState.connected => (
        Icons.cloud_done,
        Colors.green,
        'Connecté au broker',
      ),
      MqttLinkState.disconnected => (
        Icons.cloud_off,
        Colors.red,
        mqtt.lastError.isEmpty
            ? 'Déconnecté'
            : 'Déconnecté : ${mqtt.lastError}',
      ),
    };
    return Row(
      children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Expanded(child: Text(text)),
      ],
    );
  }
}
