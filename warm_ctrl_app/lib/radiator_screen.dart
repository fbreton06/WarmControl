import 'package:flutter/material.dart';
import 'app_state.dart';
import 'ble_service.dart';
import 'module_settings_screen.dart';
import 'pull_down.dart';
import 'schedule_screen.dart';
import 'status_icons.dart';

/// Page d'un radiateur : mesure, consignes, mode éco, programme de la
/// semaine (avec le serveur domotique), chauffe et arrêt.
/// Tirer vers le bas ouvre les réglages du module et la mise à jour du
/// firmware.
class RadiatorScreen extends StatelessWidget {
  const RadiatorScreen({
    super.key,
    required this.radiator,
    required this.position,
  });

  final RadiatorController radiator;

  /// Rang dans la liste (« 2 / 4 »).
  final String position;

  void _openSettings(BuildContext context) => Navigator.push(
    context,
    slideDownRoute(ModuleSettingsScreen(radiator: radiator)),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: radiator,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(radiator.name),
              Text(
                position,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            BleStatusIcon(state: radiator.connectionState),
            MqttStatusIcon(state: radiator.mqttState),
            WifiStatusIcon(wifi: radiator.radiator?.wifi),
            IconButton(
              icon: const Icon(Icons.tune),
              tooltip: 'Réglages du module',
              onPressed: () => _openSettings(context),
            ),
          ],
        ),
        body: PullDownToOpen(
          label: 'Réglages du module',
          onOpen: () => _openSettings(context),
          child: _body(context),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final state = radiator.radiator;
    if (state == null) return _Placeholder(radiator: radiator);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        _MeasureCard(radiator: state),
        const SizedBox(height: 12),
        _OrderCard(
          title: 'Consigne normale',
          icon: Icons.wb_sunny,
          value: radiator.order,
          active: !state.eco,
          onStep: (d) => radiator.stepOrder(eco: false, delta: d),
        ),
        const SizedBox(height: 12),
        _OrderCard(
          title: 'Consigne éco',
          icon: Icons.eco,
          value: radiator.orderEco,
          active: state.eco,
          onStep: (d) => radiator.stepOrder(eco: true, delta: d),
        ),
        const SizedBox(height: 12),
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.eco),
            title: const Text('Mode éco'),
            subtitle: Text(
              state.eco
                  ? 'Régulation sur la consigne éco'
                  : 'Régulation sur la consigne normale',
            ),
            value: state.eco,
            onChanged: radiator.setEco,
          ),
        ),
        if (radiator.mqttTopic.isNotEmpty)
          ScheduleCard(topic: radiator.mqttTopic),
        const SizedBox(height: 24),
        // Éteint, le module reste joignable : il se rallume d'ici
        if (state.power)
          OutlinedButton.icon(
            onPressed: () => _confirmPowerOff(context),
            icon: const Icon(Icons.power_settings_new),
            label: const Text('Éteindre le radiateur'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              foregroundColor: Colors.red,
            ),
          )
        else
          FilledButton.icon(
            onPressed: radiator.powerOn,
            icon: const Icon(Icons.power_settings_new),
            label: const Text('Allumer le radiateur'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          [
            radiator.link == RadiatorLink.mqtt ? 'Via MQTT' : 'Via Bluetooth',
            'Firmware ${state.version}',
            switch (state.wifi) {
              'connected' => 'IP ${state.ip}',
              'connecting' => 'WiFi : connexion…',
              _ => 'WiFi coupé',
            },
            'MQTT ${state.mqtt ? 'connecté' : 'déconnecté'}',
          ].join('  ·  '),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.grey, fontSize: 12),
        ),
        if (radiator.commandMessage.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              radiator.commandMessage,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ),
      ],
    );
  }

  Future<void> _confirmPowerOff(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Éteindre ${radiator.name} ?'),
        content: const Text(
          'La chauffe et l\'écran sont coupés ; le module reste joignable '
          'pour être rallumé depuis l\'appli ou par le bouton PWR.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Annuler'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Éteindre'),
          ),
        ],
      ),
    );
    if (ok == true) await radiator.powerOff();
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.radiator});

  final RadiatorController radiator;

  @override
  Widget build(BuildContext context) {
    // Défilable pour que le tirer vers le bas fonctionne aussi ici
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (radiator.connectionState == BleLinkState.connecting)
                    const CircularProgressIndicator()
                  else
                    Icon(
                      radiator.asleep
                          ? Icons.power_settings_new
                          : Icons.bluetooth_disabled,
                      size: 48,
                      color: Colors.grey,
                    ),
                  const SizedBox(height: 16),
                  Text(radiator.statusMessage, textAlign: TextAlign.center),
                  // Le programme est tenu par le serveur : visible même
                  // sans liaison avec le radiateur
                  if (radiator.mqttTopic.isNotEmpty)
                    ScheduleCard(topic: radiator.mqttTopic),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MeasureCard extends StatelessWidget {
  const _MeasureCard({required this.radiator});

  final RadiatorState radiator;

  @override
  Widget build(BuildContext context) {
    final heatColor = radiator.heat ? Colors.deepOrange : Colors.grey;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
        child: Column(
          children: [
            Text(
              radiator.sensorError
                  ? 'Capteur en erreur'
                  : radiator.measure == null
                  ? '-- °C'
                  : '${radiator.measure!.toStringAsFixed(1)} °C',
              style: Theme.of(context).textTheme.displayMedium?.copyWith(
                color: radiator.measure == null ? Colors.grey : null,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.local_fire_department, color: heatColor),
                    const SizedBox(width: 4),
                    Text(
                      radiator.heat ? 'Chauffe en cours' : 'Chauffe coupée',
                      style: TextStyle(color: heatColor),
                    ),
                  ],
                ),
                Text(
                  'Consigne ${radiator.activeOrder.toStringAsFixed(2)} °C',
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({
    required this.title,
    required this.icon,
    required this.value,
    required this.active,
    required this.onStep,
  });

  final String title;
  final IconData icon;
  final double value;
  final bool active;
  final void Function(double delta) onStep;

  @override
  Widget build(BuildContext context) {
    final color = active ? Theme.of(context).colorScheme.primary : null;
    return Card(
      child: ListTile(
        leading: Icon(icon, color: color),
        title: Text(title, style: TextStyle(color: color)),
        subtitle: active ? const Text('active') : null,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact, // laisse la place au titre
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: () => onStep(-RadiatorController.orderStep),
            ),
            Text(
              '${value.toStringAsFixed(2)} °C',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            IconButton(
              visualDensity: VisualDensity.compact, // laisse la place au titre
              icon: const Icon(Icons.add_circle_outline),
              onPressed: () => onStep(RadiatorController.orderStep),
            ),
          ],
        ),
      ),
    );
  }
}
