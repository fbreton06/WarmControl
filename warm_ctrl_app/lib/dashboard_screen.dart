import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'ble_service.dart';
import 'device_scan_screen.dart';
import 'list_settings_screen.dart';
import 'plan_widgets.dart';
import 'pull_down.dart';
import 'radiator_pager.dart';
import 'status_icons.dart';
import 'vacation_screen.dart';

/// Écran d'accueil : tous les radiateurs de la liste et leurs principales
/// informations, avec le serveur domotique son programme et le bandeau
/// d'absence. Toucher un radiateur ouvre sa page ; tirer vers le bas ouvre
/// la gestion de la liste.
class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  void _openSettings(BuildContext context) =>
      Navigator.push(context, slideDownRoute(const ListSettingsScreen()));

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final radiators = state.radiators;
    final server = state.server;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Warm Control'),
        actions: [
          ListenableBuilder(
            listenable: server,
            builder: (context, _) => server.isReady
                ? IconButton(
                    icon: const Icon(Icons.luggage),
                    tooltip: 'Absence',
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const VacationScreen()),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Gérer les radiateurs',
            onPressed: () => _openSettings(context),
          ),
        ],
      ),
      body: PullDownToOpen(
        label: 'Gérer les radiateurs',
        onOpen: () => _openSettings(context),
        child: radiators.isEmpty
            ? const _EmptyList()
            : ListenableBuilder(
                listenable: server,
                builder: (context, _) => CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    const SliverToBoxAdapter(child: VacationBanner()),
                    SliverPadding(
                      padding: const EdgeInsets.all(12),
                      sliver: SliverGrid.builder(
                        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 240,
                          // Une ligne de plus pour le programme
                          mainAxisExtent: server.isReady ? 206 : 184,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                        itemCount: radiators.length,
                        itemBuilder: (_, i) => _RadiatorCard(
                          radiator: radiators[i],
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => RadiatorPager(initialIndex: i),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _EmptyList extends StatelessWidget {
  const _EmptyList();

  @override
  Widget build(BuildContext context) {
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
                  const Icon(
                    Icons.heat_pump_outlined,
                    size: 48,
                    color: Colors.grey,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Aucun radiateur dans la liste',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const DeviceScanScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.add),
                    label: const Text('Ajouter un radiateur'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Résumé d'un radiateur : liaisons, mesure, mode éco et chauffe.
class _RadiatorCard extends StatelessWidget {
  const _RadiatorCard({required this.radiator, required this.onTap});

  final RadiatorController radiator;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: radiator,
      builder: (context, _) {
        final state = radiator.radiator;
        final theme = Theme.of(context);
        return Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          radiator.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      BleStatusIcon(state: radiator.connectionState, size: 16),
                      MqttStatusIcon(state: radiator.mqttState, size: 16),
                      WifiStatusIcon(wifi: state?.wifi, size: 16),
                    ],
                  ),
                  const Spacer(),
                  // Réduite plutôt que coupée sur les cartes étroites
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      state == null
                          ? '-- °C'
                          : state.sensorError
                          ? 'Capteur HS'
                          : state.measure == null
                          ? '-- °C'
                          : '${state.measure!.toStringAsFixed(1)} °C',
                      maxLines: 1,
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: state?.measure == null ? Colors.grey : null,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (state == null)
                    Text(
                      radiator.asleep
                          ? 'Éteint'
                          : radiator.connectionState == BleLinkState.connecting
                          ? 'Connexion…'
                          : 'Déconnecté',
                      style: const TextStyle(color: Colors.grey),
                    )
                  else if (!state.power)
                    const _Badge(
                      icon: Icons.power_settings_new,
                      label: 'Éteint',
                      color: Colors.grey,
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Badge(
                          icon: state.eco ? Icons.eco : Icons.wb_sunny,
                          label: state.eco ? 'Mode éco' : 'Mode normal',
                          color: state.eco ? Colors.green : Colors.grey,
                        ),
                        const SizedBox(height: 4),
                        _Badge(
                          icon: Icons.local_fire_department,
                          label: state.heat ? 'Chauffe' : 'Chauffe coupée',
                          color: state.heat ? Colors.deepOrange : Colors.grey,
                        ),
                      ],
                    ),
                  if (radiator.mqttTopic.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: PlanLine(topic: radiator.mqttTopic, size: 12),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.label, required this.color});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color),
          ),
        ),
      ],
    );
  }
}
