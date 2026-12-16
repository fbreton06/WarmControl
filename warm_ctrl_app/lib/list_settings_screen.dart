import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'bulk_firmware_screen.dart';
import 'device_scan_screen.dart';
import 'mqtt_settings_screen.dart';
import 'server_settings_screen.dart';
import 'status_icons.dart';

/// Réglages du tableau de bord (ouverts en le tirant vers le bas) : liste des
/// radiateurs (ajout, suppression, nom, ordre), mise à jour du firmware des
/// radiateurs choisis, broker MQTT, serveur domotique, apparence et version de l'appli.
class ListSettingsScreen extends StatelessWidget {
  const ListSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final radiators = state.radiators;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.keyboard_arrow_up),
          tooltip: 'Fermer',
          onPressed: () => Navigator.maybePop(context),
        ),
        title: const Text('Gérer les radiateurs'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _section('Radiateurs (Bluetooth)'),
          if (radiators.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Aucun radiateur',
                style: TextStyle(color: Colors.grey),
              ),
            ),
          // Appui long puis glisser pour changer l'ordre
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            onReorderItem: state.move,
            children: [
              for (final r in radiators)
                ListenableBuilder(
                  key: ValueKey(r.id),
                  listenable: r,
                  builder: (context, _) => ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: BleStatusIcon(state: r.connectionState),
                    title: Text(r.name),
                    subtitle: Text(r.id),
                    onTap: () => _rename(context, r),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: 'Retirer de la liste',
                      onPressed: () => _confirmRemove(context, r),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const DeviceScanScreen()),
            ),
            icon: const Icon(Icons.add),
            label: const Text('Ajouter un radiateur'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
          if (radiators.length > 1)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Toucher un radiateur pour le renommer, appui long pour le déplacer.',
                style: TextStyle(color: Colors.grey, fontSize: 12),
              ),
            ),
          const SizedBox(height: 24),
          _section('Firmware'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.system_update),
            title: const Text('Mise à jour des radiateurs'),
            subtitle: const Text(
              'Un même fichier .bin envoyé aux radiateurs choisis',
            ),
            trailing: const Icon(Icons.chevron_right),
            enabled: radiators.isNotEmpty,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const BulkFirmwareScreen()),
            ),
          ),
          const SizedBox(height: 24),
          _section('Liaison MQTT'),
          ListenableBuilder(
            listenable: state.mqtt,
            builder: (context, _) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cloud),
              title: const Text('Broker MQTT'),
              subtitle: Text(switch (state.mqtt.state) {
                MqttLinkState.disabled => 'Désactivé',
                MqttLinkState.connecting => 'Connexion au broker…',
                MqttLinkState.connected =>
                  'Connecté à ${state.mqtt.settings.host}',
                MqttLinkState.disconnected => 'Broker injoignable',
              }),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const MqttSettingsScreen()),
              ),
            ),
          ),
          const SizedBox(height: 24),
          _section('Programme et absences'),
          ListenableBuilder(
            listenable: state.server,
            builder: (context, _) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.dns),
              title: const Text('Serveur domotique'),
              subtitle: Text(switch (state.server.state) {
                ServerLinkState.disabled => 'Désactivé',
                ServerLinkState.connecting => 'Connexion au serveur…',
                ServerLinkState.connected => 'Connecté à ${state.server.url}',
                ServerLinkState.unreachable => 'Serveur injoignable',
              }),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ServerSettingsScreen()),
              ),
            ),
          ),
          const SizedBox(height: 24),
          _section('Apparence'),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Thème sombre'),
            secondary: const Icon(Icons.dark_mode),
            value: state.isDark,
            onChanged: state.setDarkMode,
          ),
          const SizedBox(height: 24),
          _section('À propos'),
          FutureBuilder<PackageInfo>(
            future: PackageInfo.fromPlatform(),
            builder: (context, snapshot) {
              final info = snapshot.data;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.info_outline),
                title: const Text('Version de l\'appli'),
                subtitle: Text(
                  info == null
                      ? (snapshot.hasError ? '?' : '…')
                      : '${info.version} (${info.buildNumber})',
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// Nom affiché dans l'appli seulement : le nom du module (hostname) se
  /// change dans ses réglages.
  Future<void> _rename(BuildContext context, RadiatorController r) async {
    final ctrl = TextEditingController(text: r.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nom du radiateur'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Salon, chambre…'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Renommer'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name != null && name.trim().isNotEmpty) r.rename(name.trim());
  }

  Future<void> _confirmRemove(
    BuildContext context,
    RadiatorController r,
  ) async {
    final state = context.read<AppState>();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Retirer ${r.name} ?'),
        content: const Text(
          'Le radiateur disparaît de l\'appli (le module n\'est pas modifié). '
          'Il pourra être ajouté de nouveau par une recherche.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Retirer'),
          ),
        ],
      ),
    );
    if (ok == true) state.remove(r.id);
  }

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
}
