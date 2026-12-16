import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'mqtt_service.dart';
import 'radiator_controller.dart';
import 'server_service.dart';

export 'mqtt_service.dart';
export 'radiator_controller.dart';
export 'server_service.dart';

/// Liste des radiateurs WarmCtrl (modules Bluetooth mémorisés), broker MQTT
/// serveur domotique (programme hebdomadaire et absences) et thème. Chaque radiateur garde sa propre liaison, pour que le tableau de
/// bord affiche l'état de tous en même temps ; quand il répond à son ping
/// MQTT, son état et ses commandes passent par le broker.
class AppState extends ChangeNotifier {
  /// [autoConnect] à false pour les tests : aucune liaison Bluetooth ni MQTT.
  AppState({this.autoConnect = true}) {
    mqtt.onMessage = _onMqttMessage;
    _load();
    if (autoConnect) {
      _lifecycle = AppLifecycleListener(onResume: server.reconnectIfNeeded);
    }
  }

  AppLifecycleListener? _lifecycle;

  final bool autoConnect;

  /// Liaison MQTT partagée par tous les radiateurs.
  final MqttService mqtt = MqttService();

  /// Serveur domotique : programme hebdomadaire et absences.
  final ServerService server = ServerService();

  final List<RadiatorController> _radiators = [];
  List<RadiatorController> get radiators => List.unmodifiable(_radiators);

  /// Thème sombre (true) ou clair (false).
  bool isDark = false;

  bool contains(String id) => _radiators.any((r) => r.id == id);

  // ── Gestion de la liste ────────────────────────────────────────────────
  /// Ajoute le module [id] (trouvé par le scan) ; sans effet s'il y est déjà.
  void add(String id, String name) {
    if (contains(id)) return;
    _radiators.add(_create(id, name));
    _save();
    notifyListeners();
  }

  /// Retire le radiateur [id] et coupe sa liaison.
  void remove(String id) {
    final index = _radiators.indexWhere((r) => r.id == id);
    if (index < 0) return;
    _radiators.removeAt(index).dispose();
    _save();
    notifyListeners();
  }

  /// Déplace un radiateur (ordre du tableau de bord et du balayage) ;
  /// [newIndex] est la position finale, une fois l'élément retiré.
  void move(int oldIndex, int newIndex) {
    _radiators.insert(newIndex, _radiators.removeAt(oldIndex));
    _save();
    notifyListeners();
  }

  /// Enregistre le broker, puis (re)connecte la liaison MQTT.
  Future<void> setMqttSettings(MqttSettings value) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('mqtt', jsonEncode(value.toJson()));
    await mqtt.configure(value);
    notifyListeners();
  }

  /// Enregistre l'adresse du serveur domotique, puis (re)connecte son flux.
  Future<void> setServerUrl(String value) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('server', ServerService.normalize(value));
    server.configure(value);
    notifyListeners();
  }

  // Le module s'identifie par son topic (champ "source") ; un radiateur dont
  // le topic n'est pas encore connu le reprend du premier message à son nom
  // (hostname, champ "name")
  void _onMqttMessage(String source, String action, Map<String, dynamic> data) {
    var targets = _radiators.where((r) => r.mqttTopic == source).toList();
    if (targets.isEmpty) {
      final hostname = (data['name'] as String? ?? '').toLowerCase();
      targets = _radiators
          .where((r) => r.mqttTopic.isEmpty && r.name.toLowerCase() == hostname)
          .toList();
      for (final r in targets) {
        r.setMqttTopic(source);
      }
    }
    for (final r in targets) {
      r.onMqttMessage(action, data);
    }
  }

  void setDarkMode(bool value) {
    isDark = value;
    _save();
    notifyListeners();
  }

  RadiatorController _create(String id, String name, [String topic = '']) {
    final radiator = RadiatorController(
      id: id,
      name: name,
      mqttTopic: topic,
      mqtt: mqtt,
      onChanged: () {
        _save();
        notifyListeners();
      },
    );
    if (autoConnect) radiator.connect();
    return radiator;
  }

  @override
  void dispose() {
    for (final r in _radiators) {
      r.dispose();
    }
    mqtt.dispose();
    _lifecycle?.dispose();
    server.dispose();
    super.dispose();
  }

  // ── Persistance (shared_preferences) ──────────────────────────────────
  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    isDark = p.getBool('isDark') ?? isDark;
    final mqttSaved = p.getString('mqtt');
    if (mqttSaved != null) {
      mqtt.settings = MqttSettings.fromJson(
        jsonDecode(mqttSaved) as Map<String, dynamic>,
      );
    }
    final saved = p.getString('radiators');
    if (saved != null) {
      for (final r in jsonDecode(saved) as List) {
        final m = r as Map<String, dynamic>;
        _radiators.add(
          _create(
            m['id'] as String,
            m['name'] as String,
            m['topic'] as String? ?? '',
          ),
        );
      }
    } else {
      // Version précédente : un seul radiateur mémorisé
      final id = p.getString('deviceId') ?? '';
      if (id.isNotEmpty) {
        _radiators.add(_create(id, p.getString('deviceName') ?? id));
        await _save();
      }
      await p.remove('deviceId');
      await p.remove('deviceName');
    }
    notifyListeners();
    final serverUrl = p.getString('server') ?? '';
    // Après la liste : chaque radiateur pingue son module dès la connexion
    if (autoConnect) {
      server.configure(serverUrl);
      await mqtt.configure(mqtt.settings);
    } else {
      server.url = serverUrl;
    }
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
      'radiators',
      jsonEncode([
        for (final r in _radiators)
          {'id': r.id, 'name': r.name, 'topic': r.mqttTopic},
      ]),
    );
    await p.setBool('isDark', isDark);
  }
}
