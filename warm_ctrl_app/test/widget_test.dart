// Tests de l'appli Warm Control, sans Bluetooth (AppState(autoConnect: false)).

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:warm_ctrl_app/app_state.dart';
import 'package:warm_ctrl_app/main.dart';

const _three = [
  {'id': 'AA:00', 'name': 'Salon'},
  {'id': 'BB:00', 'name': 'Chambre'},
  {'id': 'CC:00', 'name': 'Bureau'},
];

Future<AppState> _start(WidgetTester tester, Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  PackageInfo.setMockInitialValues(
    appName: 'WarmCtrl',
    packageName: 'warm_ctrl_app',
    version: '1.2.3',
    buildNumber: '4',
    buildSignature: '',
  );
  final state = AppState(autoConnect: false);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(value: state, child: const WarmApp()),
  );
  await tester.pumpAndSettle();
  return state;
}

Finder _title(String text) => find.widgetWithText(AppBar, text);

/// Tire l'écran vers le bas depuis le haut de son contenu défilant.
Future<void> _pullDown(WidgetTester tester, Finder scrollable) async {
  final gesture = await tester.startGesture(
    tester.getTopLeft(scrollable) + const Offset(40, 40),
  );
  for (var i = 0; i < 10; i++) {
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Liste vide : le tableau de bord propose l\'ajout', (
    tester,
  ) async {
    await _start(tester, {});
    expect(_title('Warm Control'), findsOneWidget);
    expect(find.text('Aucun radiateur dans la liste'), findsOneWidget);
    expect(find.text('Ajouter un radiateur'), findsOneWidget);
  });

  testWidgets('Le radiateur unique de la version précédente est repris', (
    tester,
  ) async {
    final state = await _start(tester, {
      'deviceId': 'AA:00',
      'deviceName': 'Salon',
    });
    expect(state.radiators.map((r) => r.name), ['Salon']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('deviceId'), isNull);
    expect(jsonDecode(prefs.getString('radiators')!), [
      {'id': 'AA:00', 'name': 'Salon', 'topic': ''},
    ]);
  });

  testWidgets('Tableau de bord : une carte par radiateur, liaisons coupées', (
    tester,
  ) async {
    await _start(tester, {'radiators': jsonEncode(_three)});
    for (final r in _three) {
      expect(find.text(r['name']!), findsOneWidget);
    }
    // Sans liaison : Bluetooth rouge, WiFi du module inconnu (gris)
    final card = find.ancestor(
      of: find.text('Salon'),
      matching: find.byType(Card),
    );
    final ble = tester.widget<Icon>(
      find.descendant(
        of: card,
        matching: find.byIcon(Icons.bluetooth_disabled),
      ),
    );
    expect(ble.color, Colors.red);
    final wifi = tester.widget<Icon>(
      find.descendant(of: card, matching: find.byIcon(Icons.wifi)),
    );
    expect(wifi.color, Colors.grey);
    expect(
      find.descendant(of: card, matching: find.text('Déconnecté')),
      findsOneWidget,
    );
  });

  testWidgets('Balayage horizontal circulaire entre les radiateurs', (
    tester,
  ) async {
    await _start(tester, {'radiators': jsonEncode(_three)});
    await tester.tap(find.text('Chambre'));
    await tester.pumpAndSettle();
    expect(_title('Chambre'), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);

    Future<void> swipe(double dx) async {
      await tester.fling(find.byType(PageView), Offset(dx, 0), 1000);
      await tester.pumpAndSettle();
    }

    await swipe(-300); // suivant
    expect(_title('Bureau'), findsOneWidget);
    await swipe(-300); // après le dernier : le premier
    expect(_title('Salon'), findsOneWidget);
    await swipe(300); // avant le premier : le dernier
    expect(_title('Bureau'), findsOneWidget);
  });

  testWidgets(
    'Tirer le tableau de bord vers le bas ouvre la gestion de la liste',
    (tester) async {
      await _start(tester, {'radiators': jsonEncode(_three)});
      await _pullDown(tester, find.byType(CustomScrollView));
      expect(_title('Gérer les radiateurs'), findsOneWidget);
      expect(find.text('Mise à jour des radiateurs'), findsOneWidget);
      expect(find.text('Ajouter un radiateur'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('1.2.3 (4)'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Version de l\'appli'), findsOneWidget);
    },
  );

  testWidgets('Tirer une page radiateur vers le bas ouvre ses réglages', (
    tester,
  ) async {
    await _start(tester, {'radiators': jsonEncode(_three)});
    await tester.tap(find.text('Bureau'));
    await tester.pumpAndSettle();
    await _pullDown(tester, find.byType(SingleChildScrollView).last);
    expect(_title('Réglages · Bureau'), findsOneWidget);
    expect(find.text('Configuration'), findsOneWidget);
    expect(find.text('Firmware'), findsOneWidget);
    expect(find.text('Module non connecté'), findsOneWidget);
  });

  testWidgets('Retirer un radiateur de la liste', (tester) async {
    final state = await _start(tester, {'radiators': jsonEncode(_three)});
    await tester.tap(find.byTooltip('Gérer les radiateurs'));
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text('Chambre'),
      matching: find.byType(ListTile),
    );
    await tester.tap(
      find.descendant(of: row, matching: find.byIcon(Icons.delete_outline)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retirer'));
    await tester.pumpAndSettle();
    expect(state.radiators.map((r) => r.name), ['Salon', 'Bureau']);
    final prefs = await SharedPreferences.getInstance();
    expect((jsonDecode(prefs.getString('radiators')!) as List).length, 2);
  });

  testWidgets(
    'Mise à jour des radiateurs : choix, liste et attente du fichier',
    (tester) async {
      await _start(tester, {'radiators': jsonEncode(_three)});
      await tester.tap(find.byTooltip('Gérer les radiateurs'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mise à jour des radiateurs'));
      await tester.pumpAndSettle();
      expect(find.text('Non connecté'), findsNWidgets(3));
      final send = tester.widget<FilledButton>(
        find.ancestor(
          of: find.text('Mettre à jour 3 radiateur(s)'),
          matching: find.byType(FilledButton),
        ),
      );
      expect(send.onPressed, isNull); // pas de fichier choisi
      // Décocher un radiateur, puis tous, puis les recocher tous
      await tester.tap(find.text('Chambre'));
      await tester.pumpAndSettle();
      expect(find.text('Mettre à jour 2 radiateur(s)'), findsOneWidget);
      await tester.tap(find.text('Tous les radiateurs'));
      await tester.pumpAndSettle();
      expect(find.text('Mettre à jour 3 radiateur(s)'), findsOneWidget);
      await tester.tap(find.text('Tous les radiateurs'));
      await tester.pumpAndSettle();
      expect(find.text('Mettre à jour 0 radiateur(s)'), findsOneWidget);
    },
  );

  test('WiFi du module déduit de l\'IP sur un ancien firmware', () {
    expect(const RadiatorState({'wifi': 'connecting'}).wifi, 'connecting');
    expect(const RadiatorState({'ip': '192.168.1.40'}).wifi, 'connected');
    expect(const RadiatorState({'ip': ''}).wifi, 'off');
  });
}
