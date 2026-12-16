import 'package:flutter/material.dart';
import 'app_state.dart';
import 'firmware_screen.dart';
import 'module_config_screen.dart';
import 'status_icons.dart';

/// Réglages d'un radiateur (ouverts en tirant sa page vers le bas) :
/// configuration du module et mise à jour du firmware.
class ModuleSettingsScreen extends StatelessWidget {
  const ModuleSettingsScreen({super.key, required this.radiator});

  final RadiatorController radiator;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: ListenableBuilder(
        listenable: radiator,
        builder: (context, _) => Scaffold(
          appBar: AppBar(
            leading: IconButton(
              icon: const Icon(Icons.keyboard_arrow_up),
              tooltip: 'Fermer',
              onPressed: () => Navigator.maybePop(context),
            ),
            title: Text('Réglages · ${radiator.name}'),
            actions: [BleStatusIcon(state: radiator.connectionState)],
            bottom: const TabBar(
              tabs: [
                Tab(icon: Icon(Icons.tune), text: 'Configuration'),
                Tab(icon: Icon(Icons.system_update), text: 'Firmware'),
              ],
            ),
          ),
          body: TabBarView(
            children: [
              ModuleConfigPanel(radiator: radiator),
              FirmwarePanel(radiator: radiator),
            ],
          ),
        ),
      ),
    );
  }
}
