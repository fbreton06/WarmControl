import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';

/// Adresse du serveur domotique (Raspberry Pi), qui tient le programme
/// hebdomadaire du mode éco et les absences.
class ServerSettingsScreen extends StatefulWidget {
  const ServerSettingsScreen({super.key});

  @override
  State<ServerSettingsScreen> createState() => _ServerSettingsScreenState();
}

class _ServerSettingsScreenState extends State<ServerSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _urlCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = context.read<AppState>().server.url;
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final state = context.read<AppState>();
    await state.setServerUrl(_urlCtrl.text);
    _urlCtrl.text = state.server.url;
  }

  @override
  Widget build(BuildContext context) {
    final server = context.read<AppState>().server;
    return Scaffold(
      appBar: AppBar(title: const Text('Serveur domotique')),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'Le serveur du Raspberry Pi envoie aux radiateurs le mode éco '
              'de leur programme hebdomadaire et gère les absences (ils n\'ont '
              'pas d\'horloge). L\'appli affiche et modifie ces réglages, comme '
              'son tableau de bord web. Laisser vide pour s\'en passer.',
              style: TextStyle(color: Colors.grey),
            ),
            const SizedBox(height: 16),
            ListenableBuilder(
              listenable: server,
              builder: (_, _) => _status(server),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _urlCtrl,
              decoration: const InputDecoration(
                labelText: 'Adresse du serveur',
                hintText: 'http://10.11.0.6:8080',
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
              validator: (v) =>
                  (v ?? '').trim().isNotEmpty &&
                      ServerService.normalize(v!).isEmpty
                  ? 'Adresse invalide'
                  : null,
              onFieldSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            const Text(
              'Adresse IP plutôt que garage.local : le nom en .local n\'est '
              'pas toujours résolu par le téléphone, ni à travers un VPN.',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.save),
              label: const Text('Enregistrer et connecter'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _status(ServerService server) {
    final (icon, color, text) = switch (server.state) {
      ServerLinkState.disabled => (
        Icons.dns_outlined,
        Colors.grey,
        'Désactivé',
      ),
      ServerLinkState.connecting => (
        Icons.sync,
        Colors.orange,
        'Connexion au serveur…',
      ),
      ServerLinkState.connected => (
        Icons.check_circle,
        Colors.green,
        'Connecté : ${server.devices.length} radiateur'
            '${server.devices.length > 1 ? 's' : ''} connu'
            '${server.devices.length > 1 ? 's' : ''} du serveur',
      ),
      ServerLinkState.unreachable => (
        Icons.error_outline,
        Colors.red,
        server.lastError.isEmpty
            ? 'Injoignable'
            : 'Injoignable : ${server.lastError}',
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
