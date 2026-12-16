import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'ble_service.dart';
import 'mqtt_service.dart';

/// État du radiateur, tel que notifié par le module (caractéristique STATE).
class RadiatorState {
  const RadiatorState(this.data);

  final Map<String, dynamic> data;

  String get version => data['version'] as String? ?? '?';
  String get ip => data['ip'] as String? ?? '';
  bool get mqtt => data['mqtt'] == true;

  /// WiFi du module : "connected", "connecting" ou "off" (champ absent sur
  /// les firmwares plus anciens : déduit de l'adresse IP).
  String get wifi =>
      data['wifi'] as String? ?? (ip.isEmpty ? 'off' : 'connected');
  bool get power => data['power'] == true;
  bool get eco => data['eco'] == true;
  double get order => (data['order'] as num?)?.toDouble() ?? 0;
  double get orderEco => (data['order_eco'] as num?)?.toDouble() ?? 0;

  /// Mesure (°C) ; null tant que le module n'a pas encore lu son capteur
  /// depuis son démarrage.
  double? get measure => (data['measure'] as num?)?.toDouble();
  String get hostname => data['hostname'] as String? ?? '';

  /// Topic MQTT du module (son topic de publication ; firmware récent).
  String? get topic => data['topic'] as String?;
  bool get heat => data['heat'] == true;
  bool get sensorError => data['error'] == true;
  double get activeOrder => eco ? orderEco : order;
}

/// Liaison par laquelle passent l'état et les commandes d'un radiateur.
enum RadiatorLink { none, bluetooth, mqtt }

/// Un radiateur de la liste : le broker MQTT quand le module répond à son
/// ping, à défaut sa liaison Bluetooth (maintenue tant qu'il est dans la
/// liste, pour la configuration et la mise à jour), son dernier état et ses
/// commandes.
class RadiatorController extends ChangeNotifier {
  RadiatorController({
    required this.id,
    required this.name,
    this.mqttTopic = '',
    this.onChanged,
    this.mqtt,
  }) {
    mqtt?.addListener(_onMqttLink);
    _onMqttLink();
  }

  static const minOrder = 5.0;
  static const maxOrder = 45.0;
  static const orderStep = 0.25;
  // Les appuis +/- rapprochés sont regroupés en une seule commande
  static const _orderSendDelay = Duration(milliseconds: 600);
  // Par MQTT, les consignes envoyées restent affichées jusqu'à la réponse
  static const _mqttPendingTimeout = Duration(seconds: 5);
  // Ping MQTT : période, et délai de réponse au-delà duquel le module est
  // considéré injoignable par MQTT (repli sur le Bluetooth)
  static const _pingPeriod = Duration(seconds: 15);
  static const _pingTimeout = Duration(seconds: 4);

  /// Identifiant Bluetooth du module (adresse MAC sous Android).
  final String id;

  /// Appelé après un changement de nom ou de topic, pour les enregistrer.
  final VoidCallback? onChanged;

  /// Nom affiché ; le changer avec [rename] pour qu'il soit enregistré.
  String name;

  /// Topic MQTT du module (ex. `warm/salon`), appris de son état Bluetooth ;
  /// vide tant qu'il n'est pas connu (pas de MQTT pour ce radiateur).
  String mqttTopic;

  /// Liaison MQTT partagée par la liste (null : pas de MQTT).
  final MqttService? mqtt;

  BleService? _ble;
  BleLinkState connectionState = BleLinkState.disconnected;
  String _bleMessage = 'Déconnecté';

  /// Dernier état reçu en Bluetooth (null hors connexion).
  RadiatorState? _bleState;

  /// Dernier état reçu par MQTT (réponses et événements) ; le module y est
  /// joignable tant qu'il répond à ses pings.
  RadiatorState? _mqttState;
  bool _mqttAlive = false;
  Timer? _pingTimer;
  Timer? _pingTimeoutTimer;

  /// Dernier message de commande (réponse ou erreur), affiché à l'écran.
  String commandMessage = '';

  Timer? _orderTimer;
  Timer? _mqttPendingTimer;
  double? _pendingOrder;
  double? _pendingOrderEco;
  bool _disposed = false;

  bool get isConnected => connectionState == BleLinkState.connected;

  /// Hostname du module, connu dès qu'un état a été reçu (BLE ou MQTT).
  String get hostname => _bleState?.hostname ?? _mqttState?.hostname ?? '';

  /// MQTT en priorité, tant que le module répond à ses pings ; sinon le
  /// Bluetooth.
  RadiatorLink get link {
    if (_mqttAvailable) return RadiatorLink.mqtt;
    if (isConnected && _bleState != null) return RadiatorLink.bluetooth;
    return RadiatorLink.none;
  }

  // Disponible une fois l'état complet reçu (réponse à "info")
  bool get _mqttAvailable =>
      (mqtt?.isConnected ?? false) &&
      _mqttAlive &&
      (_mqttState?.data.containsKey('order_eco') ?? false);

  /// Dernier état reçu par la liaison active (null sans liaison).
  RadiatorState? get radiator => switch (link) {
    RadiatorLink.bluetooth => _bleState,
    RadiatorLink.mqtt => _mqttState,
    RadiatorLink.none => null,
  };

  /// Radiateur injoignable, éteint d'après son dernier état MQTT.
  bool get asleep =>
      link == RadiatorLink.none &&
      (mqtt?.isConnected ?? false) &&
      _mqttState?.power == false;

  String get statusMessage {
    if (link == RadiatorLink.mqtt) return 'Connecté par MQTT';
    if (asleep) return 'Radiateur éteint, injoignable';
    return _bleMessage;
  }

  /// État de la liaison MQTT de ce radiateur, pour son symbole (null :
  /// broker MQTT non configuré).
  MqttLinkState? get mqttState {
    final s = mqtt?.state;
    if (s == null || s == MqttLinkState.disabled) return null;
    if (s == MqttLinkState.connected && !_mqttAvailable) {
      return MqttLinkState.disconnected; // broker joint, pas de réponse
    }
    return s;
  }

  /// Liaison MQTT de ce radiateur, en clair (écran du broker).
  String get mqttDescription {
    if (mqttTopic.isEmpty) {
      return 'Topic inconnu : le connecter une fois en Bluetooth';
    }
    if (!(mqtt?.isConnected ?? false)) {
      return '$mqttTopic · broker non connecté';
    }
    if (_mqttAlive) {
      return '$mqttTopic · répond (${_mqttState?.version ?? '?'})';
    }
    return '$mqttTopic · ne répond pas au ping (hors WiFi, ou ancien '
        'firmware ?)';
  }

  /// Liaison courante, pour les écrans de configuration et de mise à jour.
  BleService? get ble => _ble;

  /// Consignes affichées : celles en cours d'envoi, sinon celles du module.
  double get order => _pendingOrder ?? radiator?.order ?? 0;
  double get orderEco => _pendingOrderEco ?? radiator?.orderEco ?? 0;

  // ── Connexion ──────────────────────────────────────────────────────────
  void connect() {
    final service = BleService(BluetoothDevice.fromId(id));
    service.onStateChanged = (state) {
      connectionState = state;
      switch (state) {
        case BleLinkState.connected:
          _bleMessage = 'Connecté';
          break;
        case BleLinkState.connecting:
          _bleMessage = 'Connexion en cours...';
          break;
        case BleLinkState.disconnected:
          _bleState = null;
          _bleMessage = service.lastError.isEmpty
              ? 'Déconnecté (radiateur éteint ou hors de portée ?)'
              : 'Erreur : ${service.lastError}';
          break;
      }
      _notify();
    };
    service.onRadiatorState = (data) {
      _bleState = RadiatorState(data);
      // Le module donne son topic MQTT : il pourra être joint par le broker
      final topic = _bleState!.topic;
      if (topic != null) setMqttTopic(topic);
      _notify();
    };
    _ble = service;
    service.start();
  }

  /// Enregistre le topic MQTT du module (Bluetooth, ou configuration).
  void setMqttTopic(String topic) {
    if (topic == mqttTopic) return;
    mqttTopic = topic;
    _mqttAlive = false;
    _mqttState = null;
    onChanged?.call();
    _onMqttLink();
  }

  // Broker (re)connecté ou perdu : ping immédiat puis périodique
  void _onMqttLink() {
    final active = (mqtt?.isConnected ?? false) && mqttTopic.isNotEmpty;
    if (!active) {
      _pingTimer?.cancel();
      _pingTimer = null;
      _pingTimeoutTimer?.cancel();
      _mqttAlive = false;
    } else if (_pingTimer == null) {
      _pingTimer = Timer.periodic(_pingPeriod, (_) => _ping());
      _ping();
    }
    _notify();
  }

  void _ping() {
    try {
      mqtt!.sendCommand(mqttTopic, {'command': 'ping'});
    } catch (_) {
      return; // broker perdu entre-temps : _onMqttLink suit
    }
    // Un ping précédent sans réponse garde son délai
    if (_pingTimeoutTimer?.isActive ?? false) return;
    _pingTimeoutTimer = Timer(_pingTimeout, () {
      if (!_mqttAlive) return;
      _mqttAlive = false;
      _notify();
    });
  }

  /// Message MQTT de ce module : réponse à une commande ([action] = la
  /// commande) ou événement non sollicité.
  void onMqttMessage(String action, Map<String, dynamic> data) {
    _pingTimeoutTimer?.cancel();
    final wasAlive = _mqttAlive;
    _mqttAlive = true;
    final current = Map<String, dynamic>.of(_mqttState?.data ?? const {});
    switch (action) {
      case 'ping':
        current['version'] = data['version'];
        break;
      case 'power':
        // Événement {"state":…} ou réponse avec l'état complet
        if (data.containsKey('power')) {
          current.addAll(data);
        } else {
          current['power'] = data['state'];
        }
        break;
      case 'temp':
        if (data.containsKey('order_eco')) {
          current.addAll(data); // réponse : état complet
        } else {
          // Événement : consigne active et mode éco
          current['eco'] = data['eco'];
          current[data['eco'] == true ? 'order_eco' : 'order'] = data['order'];
        }
        break;
      case 'meas':
        current['measure'] = data['measure'];
        break;
      default:
        // heat, error (événements) ; info, orders, reboot (état complet)
        current.addAll(data);
    }
    _mqttState = RadiatorState(current);
    // Réponse à une commande de cet appareil (pas d'une autre appli, dont la
    // réponse ne sert qu'à l'état) : son message, et les consignes en cours
    // d'envoi s'effacent devant celles du module
    if (data.containsKey('ok') &&
        action != 'ping' &&
        action != 'info' &&
        (mqtt?.isOwnReply(data) ?? false)) {
      final message = data['message'] as String? ?? '';
      commandMessage = data['ok'] == true ? message : 'Refusé : $message';
      if (_mqttPendingTimer?.isActive ?? false) {
        _mqttPendingTimer!.cancel();
        _clearPendingOrders();
      }
    }
    // Premier contact (ou retour) : l'état complet est demandé
    if (_mqttAlive && (!wasAlive || !current.containsKey('order_eco'))) {
      try {
        mqtt?.sendCommand(mqttTopic, {'command': 'info'});
      } catch (_) {}
    }
    _notify();
  }

  void rename(String name) {
    this.name = name;
    onChanged?.call();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _orderTimer?.cancel();
    _mqttPendingTimer?.cancel();
    _pingTimer?.cancel();
    _pingTimeoutTimer?.cancel();
    mqtt?.removeListener(_onMqttLink);
    _ble?.stop();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ── Commandes ─────────────────────────────────────────────────────────
  /// Envoie [command] par la liaison active ; renvoie true si elle est
  /// passée par MQTT (la réponse du module arrive ensuite, avec son état).
  Future<bool> _send(Map<String, dynamic> command) async {
    var viaMqtt = false;
    try {
      switch (link) {
        case RadiatorLink.bluetooth:
          commandMessage = await _ble!.sendCommand(command);
          break;
        case RadiatorLink.mqtt:
          mqtt!.sendCommand(mqttTopic, command);
          commandMessage = 'Envoyé par MQTT…';
          viaMqtt = true;
          break;
        case RadiatorLink.none:
          return false;
      }
    } catch (e) {
      commandMessage = 'Refusé : $e';
    }
    _notify();
    return viaMqtt;
  }

  void _clearPendingOrders() {
    _pendingOrder = null;
    _pendingOrderEco = null;
  }

  /// Éteint le radiateur (chauffe et écran) ; le module reste joignable.
  Future<void> powerOff() => _send({'command': 'power', 'state': false});

  Future<void> powerOn() => _send({'command': 'power', 'state': true});

  /// Bascule entre consigne normale et consigne éco.
  Future<void> setEco(bool eco) =>
      _send({'command': 'temp', 'eco': eco, 'order': eco ? orderEco : order});

  /// Modifie une consigne de [delta] °C ; envoi groupé après une courte pause.
  void stepOrder({required bool eco, required double delta}) {
    var normal = order;
    var economy = orderEco;
    if (eco) {
      economy = (economy + delta).clamp(minOrder, normal);
    } else {
      normal = (normal + delta).clamp(minOrder, maxOrder);
      economy = economy.clamp(minOrder, normal); // éco ≤ normale
    }
    _pendingOrder = normal;
    _pendingOrderEco = economy;
    _notify();
    _orderTimer?.cancel();
    _orderTimer = Timer(_orderSendDelay, () async {
      final viaMqtt = await _send({
        'command': 'orders',
        'order': normal,
        'order_eco': economy,
      });
      if (viaMqtt) {
        // Effacées à l'arrivée de la réponse (sinon retour aux anciennes)
        _mqttPendingTimer?.cancel();
        _mqttPendingTimer = Timer(_mqttPendingTimeout, () {
          _clearPendingOrders();
          _notify();
        });
        return;
      }
      _clearPendingOrders();
      _notify();
    });
  }

  Future<void> reboot() => _send({'command': 'reboot'});
}
