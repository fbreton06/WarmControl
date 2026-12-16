// Programme et absences : textes, plages, et liaison avec un faux serveur
// domotique (flux /api/events et API JSON, comme server/warm.py).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:warm_ctrl_app/server_service.dart';

double _ts(DateTime d) => d.millisecondsSinceEpoch / 1000;

PlanConfig _config({Map<String, dynamic>? vacation}) => PlanConfig.fromJson({
  'schedules': {
    'warm/salon': {
      'enabled': true,
      'days': [
        [
          [1320, 1830],
        ],
        [],
        [],
        [],
        [],
        [],
        [],
      ],
    },
  },
  'vacation': vacation,
  'restores': [],
  'limits': {'frost': 8, 'max_ranges': 8},
});

void main() {
  final now = DateTime(2026, 12, 7, 10, 0); // lundi

  group('Textes', () {
    test('whenText : aujourd\'hui, demain, cette semaine, plus tard', () {
      expect(whenText(_ts(DateTime(2026, 12, 7, 22, 0)), now: now), 'à 22:00');
      expect(
        whenText(_ts(DateTime(2026, 12, 8, 6, 30)), now: now),
        'demain à 06:30',
      );
      expect(
        whenText(_ts(DateTime(2026, 12, 10, 6, 30)), now: now),
        'jeu. à 06:30',
      );
      expect(
        whenText(_ts(DateTime(2026, 12, 27, 18, 0)), now: now),
        'dim. 27 déc. à 18:00',
      );
    });

    test('hhmm et plages qui passent minuit', () {
      expect(hhmm(1830), '06:30');
      expect(rangeOf(1320, 390), [1320, 1830]);
      expect(rangeOf(600, 600), [600, 600 + dayMinutes]);
      final spans = daySpans([
        [
          [1320, 1830],
        ],
        [],
        [],
        [],
        [],
        [],
        [
          [1380, 1500],
        ],
      ]);
      expect(spans[0], [
        [1320, 1440],
        [0, 60], // dimanche 23:00 → lundi 01:00
      ]);
      expect(spans[1], [
        [0, 390],
      ]);
      // Dimanche → lundi
      expect(
        daySpans([
          [],
          [],
          [],
          [],
          [],
          [],
          [
            [1380, 1500],
          ],
        ])[0],
        [
          [0, 60],
        ],
      );
    });

    test('planInfo : programme, dérogation, absence', () {
      final config = _config();
      final next = _ts(DateTime(2026, 12, 7, 22, 0));
      expect(
        planInfo(
          DevicePlan({
            'scheduled': true,
            'eco': false,
            'next': [next, true],
          }),
          config,
          now: now,
        ).toString(),
        'Éco à 22:00',
      );
      final override = planInfo(
        DevicePlan({
          'scheduled': true,
          'eco': false,
          'override': true,
          'next': [next, true],
        }),
        config,
        now: now,
      )!;
      expect(override.text, 'Dérogation · reprise à 22:00');
      expect(override.tone, PlanTone.override);
      expect(planInfo(const DevicePlan({'scheduled': false}), config), isNull);
      final away = _config(
        vacation: {
          'start': 0,
          'end': next,
          'preheat_h': 12,
          'preheat_at': next - 43200,
          'mode': 'frost',
          'frost': 8,
          'sources': ['warm/salon'],
          'phase': 'away',
        },
      );
      final info = planInfo(const DevicePlan({'vacation': 'away'}), away)!;
      expect(info.text, 'Hors-gel 8,0 °C');
      expect(info.frost, isTrue);
      expect(
        vacationBanner(away, const [], now: now)!.$1,
        'Absence en cours : hors-gel 8,0 °C',
      );
      expect(vacationBanner(_config(), const ['Test']), isNotNull);
      expect(vacationBanner(_config(), const []), isNull);
    });

    test('Résumé de l\'absence', () {
      final start = _ts(DateTime(2026, 12, 20, 8, 0));
      final end = _ts(DateTime(2026, 12, 27, 18, 0));
      String summary({double? s, double? e, int count = 3}) => vacationSummary(
        started: false,
        now: false,
        start: s,
        end: e,
        preheatH: 12,
        frostMode: true,
        frost: 8,
        count: count,
        clock: now,
      );
      expect(
        summary(e: end),
        startsWith('Indique la date et l\'heure du départ'),
      );
      expect(
        summary(s: start),
        startsWith('Indique la date et l\'heure du retour'),
      );
      expect(summary(s: end, e: start), 'Le retour doit suivre le départ.');
      expect(
        summary(s: start, e: end, count: 0),
        'Choisis au moins un radiateur.',
      );
      expect(
        summary(s: start, e: end),
        contains('Relance en éco le dim. 27 déc. à 06:00'),
      );
    });

    test('Adresse du serveur normalisée', () {
      expect(
        ServerService.normalize('10.11.0.6:8080/'),
        'http://10.11.0.6:8080',
      );
      expect(
        ServerService.normalize(' https://pi.example '),
        'https://pi.example',
      );
      expect(ServerService.normalize(''), '');
      expect(ServerService.normalize('ftp://x'), '');
    });
  });

  group('Liaison avec le serveur', () {
    late HttpServer http;
    late StreamController<String> events;
    final posts = <(String, Map<String, dynamic>)>[];

    setUp(() async {
      posts.clear();
      events = StreamController<String>();
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((request) async {
        if (request.uri.path == '/api/events') {
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          request.response.bufferOutput = false;
          await request.response.addStream(events.stream.map(utf8.encode));
          await request.response.close();
          return;
        }
        // Comme le serveur Python : corps lu d'après Content-Length
        expect(request.contentLength, greaterThan(0));
        final body =
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>;
        posts.add((request.uri.path, body));
        request.response.headers.contentType = ContentType.json;
        if (body['action'] == 'cancel') {
          request.response.statusCode = 400;
          request.response.write(
            jsonEncode({'error': 'Aucune absence programmée'}),
          );
        } else {
          request.response.write(
            jsonEncode({
              'schedules': {},
              'vacation': null,
              'restores': ['warm/test'],
              'limits': {},
            }),
          );
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      unawaited(events.close()); // jamais écouté : ne se termine pas
      await http.close(force: true);
    });

    test(
      'Flux : radiateurs, réglages, puis changement d\'un radiateur',
      () async {
        final server = ServerService();
        addTearDown(server.dispose);
        server.configure('127.0.0.1:${http.port}');
        expect(server.state, ServerLinkState.connecting);
        final devices = [
          {
            'source': 'warm/salon',
            'label': 'Salon',
            'online': true,
            'plan': {'scheduled': true, 'eco': true},
          },
          {'source': 'warm/test', 'label': 'Test', 'online': false, 'plan': {}},
        ];
        events.add(
          ': keepalive\n\nretry: 3000\nevent: devices\ndata: ${jsonEncode(devices)}\n\n',
        );
        events.add(
          'event: plan\ndata: ${jsonEncode({
            'schedules': {},
            'vacation': null,
            'restores': ['warm/test'],
            'limits': {},
          })}\n\n',
        );
        await _until(() => server.isReady);
        expect(server.devices.keys, ['warm/salon', 'warm/test']);
        expect(server.waitingRestores, ['Test']);
        expect(server.devices['warm/salon']!.plan.eco, isTrue);

        events.add(
          'data: ${jsonEncode({
            ...devices[0],
            'plan': {'scheduled': true, 'eco': false, 'override': true},
          })}\n\n',
        );
        await _until(() => server.devices['warm/salon']!.plan.override);

        await server.resume('warm/salon');
        await server.setSchedules({
          'warm/salon': Schedule(
            enabled: true,
            days: List.generate(
              7,
              (_) => [
                [60, 120],
              ],
            ),
          ),
        });
        expect(posts[0].$1, '/api/schedule/resume');
        expect(posts[0].$2, {'source': 'warm/salon'});
        expect(posts[1].$1, '/api/schedule');
        expect((posts[1].$2['schedules'] as Map)['warm/salon']['days'][0], [
          [60, 120],
        ]);
        await expectLater(
          server.vacation({'action': 'cancel'}),
          throwsA(
            isA<ServerException>().having(
              (e) => e.message,
              'message',
              'Aucune absence programmée',
            ),
          ),
        );
      },
    );

    test('Serveur injoignable', () async {
      final port = http.port;
      await http.close(force: true);
      final server = ServerService();
      addTearDown(server.dispose);
      server.configure('127.0.0.1:$port');
      await _until(() => server.state == ServerLinkState.unreachable);
      expect(server.lastError, isNotEmpty);
      await expectLater(
        server.resume('warm/salon'),
        throwsA(isA<ServerException>()),
      );
      // Pour tearDown
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
  });
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(condition(), isTrue);
}
