import 'package:flutter/material.dart';
import 'app_state.dart';
import 'ble_service.dart';

/// Configuration d'un module WarmCtrl via sa liaison Bluetooth : WiFi,
/// hostname, watchdog, broker MQTT et redémarrage (onglet des réglages).
class ModuleConfigPanel extends StatefulWidget {
  const ModuleConfigPanel({super.key, required this.radiator});

  final RadiatorController radiator;

  @override
  State<ModuleConfigPanel> createState() => _ModuleConfigPanelState();
}

class _ModuleConfigPanelState extends State<ModuleConfigPanel>
    with AutomaticKeepAliveClientMixin {
  final _formKey = GlobalKey<FormState>();
  final _ssidCtrl = TextEditingController();
  final _wifiPassCtrl = TextEditingController();
  final _hostnameCtrl = TextEditingController();
  final _wdtCtrl = TextEditingController();
  final _mqttHostCtrl = TextEditingController();
  final _mqttPortCtrl = TextEditingController();
  final _mqttUserCtrl = TextEditingController();
  final _mqttPassCtrl = TextEditingController();
  final _mqttTopicCtrl = TextEditingController();
  bool _obscureWifi = true;
  bool _obscureMqtt = true;

  bool _busy = false;
  bool _loaded = false; // configuration lue depuis la connexion
  String? _error;

  // Garde la saisie en cours quand on passe à l'onglet firmware
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    for (final c in [
      _ssidCtrl,
      _wifiPassCtrl,
      _hostnameCtrl,
      _wdtCtrl,
      _mqttHostCtrl,
      _mqttPortCtrl,
      _mqttUserCtrl,
      _mqttPassCtrl,
      _mqttTopicCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  BleService? get _ble => widget.radiator.ble;

  // ── Actions ────────────────────────────────────────────────────────────
  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final cfg = await _ble!.readConfig();
      String text(String key) => cfg[key]?.toString() ?? '';
      _ssidCtrl.text = text('wifi_ssid');
      _hostnameCtrl.text = text('hostname');
      _wdtCtrl.text = text('wdt_s');
      _mqttHostCtrl.text = text('mqtt_host');
      _mqttPortCtrl.text = text('mqtt_port');
      _mqttUserCtrl.text = text('mqtt_user');
      _mqttTopicCtrl.text = text('mqtt_topic');
      _loaded = true;
    } catch (e) {
      _error = 'Lecture impossible : $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final hostname = _hostnameCtrl.text.trim();
    final topic = _mqttTopicCtrl.text.trim();
    final values = <String, dynamic>{
      'wifi_ssid': _ssidCtrl.text.trim(),
      // Mots de passe : envoyés seulement s'ils sont saisis (sinon inchangés)
      if (_wifiPassCtrl.text.isNotEmpty) 'wifi_pass': _wifiPassCtrl.text,
      'hostname': hostname,
      'wdt_s': int.parse(_wdtCtrl.text),
      'mqtt_host': _mqttHostCtrl.text.trim(),
      'mqtt_port': int.parse(_mqttPortCtrl.text),
      'mqtt_user': _mqttUserCtrl.text.trim(),
      if (_mqttPassCtrl.text.isNotEmpty) 'mqtt_pass': _mqttPassCtrl.text,
      'mqtt_topic': topic,
    };
    await _run(
      () => _ble!.writeConfig(values),
      then: () {
        widget.radiator.rename(hostname);
        widget.radiator.setMqttTopic(topic);
      },
    );
  }

  /// Exécute [action], affiche le message du module et ferme l'écran.
  Future<void> _run(
    Future<String> Function() action, {
    VoidCallback? then,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message = await action();
      then?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 6),
        ),
      );
      Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Refusé : $e';
        });
      }
    }
  }

  Future<void> _confirmReboot() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: const Text('Redémarrer le module ?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmer'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _run(() => _ble!.sendCommand({'command': 'reboot'}));
    }
  }

  // ── UI ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    super.build(context);
    final connected = widget.radiator.isConnected;
    if (!connected) {
      _loaded = false; // relire après la reconnexion
      _error = null;
      return const Center(child: Text('Module non connecté'));
    }
    if (!_loaded && !_busy && _error == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    return (_busy || !_loaded) && _error == null
        ? const Center(child: CircularProgressIndicator())
        : _buildForm();
  }

  Widget _buildForm() {
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            ),
          _section('WiFi (MQTT et portail web)'),
          _field(
            _ssidCtrl,
            'Nom du réseau (SSID, vide = WiFi coupé)',
            Icons.wifi,
          ),
          _password(
            _wifiPassCtrl,
            'Mot de passe WiFi',
            _obscureWifi,
            () => setState(() => _obscureWifi = !_obscureWifi),
          ),
          const SizedBox(height: 16),
          _section('Module'),
          _field(
            _hostnameCtrl,
            'Nom du module (hostname)',
            Icons.badge,
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Nom requis' : null,
          ),
          _field(
            _wdtCtrl,
            'Watchdog (secondes)',
            Icons.timer,
            keyboardType: TextInputType.number,
            validator: _range(3, 300),
          ),
          const SizedBox(height: 16),
          _section('Broker MQTT'),
          _field(_mqttHostCtrl, 'Adresse', Icons.dns),
          _field(
            _mqttPortCtrl,
            'Port',
            Icons.numbers,
            keyboardType: TextInputType.number,
            validator: _range(1, 65535),
          ),
          _field(_mqttUserCtrl, 'Utilisateur', Icons.person),
          _password(
            _mqttPassCtrl,
            'Mot de passe MQTT',
            _obscureMqtt,
            () => setState(() => _obscureMqtt = !_obscureMqtt),
          ),
          _field(
            _mqttTopicCtrl,
            'Topic de publication (ex. warm/salon)',
            Icons.topic,
            validator: (v) => isReservedTopic(v?.trim() ?? '')
                ? '${MqttService.appTopic} et ${MqttService.serverTopic} '
                      'sont réservés (ni + ni #)'
                : null,
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.save),
            label: const Text('Enregistrer et redémarrer le module'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          const SizedBox(height: 24),
          _section('Maintenance'),
          OutlinedButton.icon(
            onPressed: _confirmReboot,
            icon: const Icon(Icons.restart_alt),
            label: const Text('Redémarrer le module'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        ],
      ),
    );
  }

  FormFieldValidator<String> _range(int min, int max) => (v) {
    final n = int.tryParse(v ?? '');
    return (n == null || n < min || n > max) ? 'Entre $min et $max' : null;
  };

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.only(bottom: 8, top: 8),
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

  Widget _field(
    TextEditingController ctrl,
    String label,
    IconData icon, {
    TextInputType keyboardType = TextInputType.text,
    FormFieldValidator<String>? validator,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: ctrl,
      keyboardType: keyboardType,
      validator: validator,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        border: const OutlineInputBorder(),
      ),
    ),
  );

  Widget _password(
    TextEditingController ctrl,
    String label,
    bool obscure,
    VoidCallback toggle,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: ctrl,
      obscureText: obscure,
      decoration: InputDecoration(
        labelText: label,
        hintText: 'inchangé si vide',
        prefixIcon: const Icon(Icons.lock),
        suffixIcon: IconButton(
          icon: Icon(obscure ? Icons.visibility : Icons.visibility_off),
          tooltip: obscure ? 'Afficher' : 'Masquer',
          onPressed: toggle,
        ),
        border: const OutlineInputBorder(),
      ),
    ),
  );
}
