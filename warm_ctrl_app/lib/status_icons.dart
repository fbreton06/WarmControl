import 'package:flutter/material.dart';
import 'ble_service.dart';
import 'mqtt_service.dart';

/// Symbole d'état du module : vert connecté, orange en cours, rouge coupé,
/// gris inconnu.
class StatusIcon extends StatelessWidget {
  const StatusIcon({
    super.key,
    required this.icon,
    required this.color,
    required this.tooltip,
    this.size = 22,
    this.onTap,
  });

  final IconData icon;
  final Color color;
  final String tooltip;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final symbol = Padding(
      padding: EdgeInsets.all(size / 3),
      child: Icon(icon, color: color, size: size),
    );
    // Pas d'IconButton : désactivé (onTap null), il griserait le symbole
    return Tooltip(
      message: tooltip,
      child: onTap == null
          ? symbol
          : InkWell(
              onTap: onTap,
              customBorder: const CircleBorder(),
              child: symbol,
            ),
    );
  }
}

/// Liaison Bluetooth entre le module et le téléphone.
class BleStatusIcon extends StatelessWidget {
  const BleStatusIcon({
    super.key,
    required this.state,
    this.size = 22,
    this.onTap,
  });

  final BleLinkState state;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (icon, color, tooltip) = switch (state) {
      BleLinkState.connected => (
        Icons.bluetooth_connected,
        Colors.green,
        'Bluetooth : connecté',
      ),
      BleLinkState.connecting => (
        Icons.bluetooth_searching,
        Colors.orange,
        'Bluetooth : connexion…',
      ),
      BleLinkState.disconnected => (
        Icons.bluetooth_disabled,
        Colors.red,
        'Bluetooth : déconnecté',
      ),
    };
    return StatusIcon(
      icon: icon,
      color: color,
      tooltip: tooltip,
      size: size,
      onTap: onTap,
    );
  }
}

/// WiFi du module, tel qu'il le publie. Inconnu (gris) tant que le module
/// n'est joint ni en Bluetooth ni par MQTT.
class WifiStatusIcon extends StatelessWidget {
  const WifiStatusIcon({super.key, required this.wifi, this.size = 22});

  final String? wifi;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (icon, color, tooltip) = switch (wifi) {
      'connected' => (Icons.wifi, Colors.green, 'WiFi du module : connecté'),
      'connecting' => (
        Icons.wifi_find,
        Colors.orange,
        'WiFi du module : connexion…',
      ),
      'off' => (Icons.wifi_off, Colors.red, 'WiFi du module : non connecté'),
      _ => (
        Icons.wifi,
        Colors.grey,
        'WiFi du module : inconnu (pas de liaison)',
      ),
    };
    return StatusIcon(icon: icon, color: color, tooltip: tooltip, size: size);
  }
}

/// Liaison MQTT (broker) : vert si le module y est en ligne, orange pendant la
/// connexion au broker, rouge si le broker ou le module est injoignable. Rien
/// si le broker MQTT n'est pas configuré ([state] null).
class MqttStatusIcon extends StatelessWidget {
  const MqttStatusIcon({super.key, required this.state, this.size = 22});

  final MqttLinkState? state;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (icon, color, tooltip) = switch (state) {
      null => (null, Colors.grey, ''),
      MqttLinkState.connected => (
        Icons.cloud_done,
        Colors.green,
        'MQTT : radiateur en ligne',
      ),
      MqttLinkState.connecting => (
        Icons.cloud_sync,
        Colors.orange,
        'MQTT : connexion au broker…',
      ),
      MqttLinkState.disconnected || MqttLinkState.disabled => (
        Icons.cloud_off,
        Colors.red,
        'MQTT : radiateur ou broker injoignable',
      ),
    };
    if (icon == null) return const SizedBox.shrink();
    return StatusIcon(icon: icon, color: color, tooltip: tooltip, size: size);
  }
}
