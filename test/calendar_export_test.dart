import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schichtplan/calendar_export.dart';
import 'package:schichtplan/logic.dart';
import 'package:schichtplan/models.dart';
import 'package:schichtplan/screens/export_card.dart';

const _early = ShiftType(id: 'f', owner: 'jan', name: 'Frühdienst', code: 'F', start: 360, end: 855, color: 0xFFE8590C);
const _night = ShiftType(id: 'n', owner: 'p2', name: 'Nacht', code: 'N', start: 1290, end: 405, color: 0xFF5F3DC4);
const _vac = ShiftType(
  id: 'u',
  owner: 'jan',
  name: 'Urlaub',
  code: 'U',
  start: 0,
  end: 0,
  color: 0xFF2F9E44,
  allDay: true,
);
const _types = {'f': _early, 'n': _night, 'u': _vac};
const _members = {
  'jan': Member(uid: 'jan', name: 'Jan', color: 0xFF1C7ED6),
  'p2': Member(uid: 'p2', name: 'Person 2', color: 0xFFE64980),
};

Entry _e(String owner, DateTime day, String type, [int slot = 1]) =>
    Entry(id: entryId(owner, day, slot), owner: owner, date: dateKey(day), slot: slot, shiftTypeId: type);

const _me = 'mmmmmmmm';

ExistingEvent _existing(String id, PlannedEvent p, {String? title, DateTime? start, String device = _me}) =>
    ExistingEvent(
      id: id,
      key: p.key,
      device: device,
      title: title ?? p.title,
      start: start ?? p.start,
      end: p.end,
      allDay: p.allDay,
    );

void main() {
  final day = DateTime(2026, 12, 9);
  final entries = [_e('jan', day, 'f'), _e('jan', DateTime(2026, 12, 10), 'u'), _e('p2', day, 'n')];

  group('Termine aus Einträgen', () {
    test('nur eigene Schichten, Zeiten und Nachtschicht über Mitternacht', () {
      final mine = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'jan');
      expect(mine.length, 2);
      expect(mine[0].title, 'F');
      expect(mine[0].start, DateTime(2026, 12, 9, 6));
      expect(mine[0].end, DateTime(2026, 12, 9, 14, 15));
      expect(mine[0].allDay, isFalse);
      expect(mine[1].allDay, isTrue);
      expect(mine[1].start, DateTime(2026, 12, 10));
      expect(mine[1].end, DateTime(2026, 12, 11));

      final night = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'p2').single;
      expect(night.start, DateTime(2026, 12, 9, 21, 30));
      expect(night.end, DateTime(2026, 12, 10, 6, 45));
    });

    test('ganze Familie: Name im Titel', () {
      final all = plannedEvents(entries: entries, typesById: _types, membersByUid: _members);
      expect(all.map((p) => p.title), ['Jan: F', 'Jan: U', 'Person 2: N']);
    });

    test('Kennung steht in der Beschreibung und wird wieder erkannt', () {
      final p = plannedEvents(entries: entries, typesById: _types, membersByUid: _members).first;
      final d = p.descriptionFor('ab12cd34');
      expect(d, contains('Frühdienst (F), 06:00–14:15'));
      expect(markerOf(d), entryId('jan', day, 1));
      expect(deviceOf(d), 'ab12cd34');
      expect(deviceOf('Früh\n\n$exportMarker${entryId('jan', day, 1)}'), ''); // alte Version
      expect(markerOf('Zahnarzt'), isNull);
      // Google verpackt Beschreibungen manchmal in HTML
      expect(markerOf('<p>Früh<br>$exportMarker${entryId('jan', day, 2)}</p>'), entryId('jan', day, 2));
      expect(markerOf(null), isNull);
    });

    test('ohne Kürzel steht der Name im Titel', () {
      final noCode = {'f': _early.copyWith(code: '')};
      final list = plannedEvents(entries: [_e('jan', day, 'f')], typesById: noCode, membersByUid: _members);
      expect(list.single.title, 'Jan: Frühdienst');
    });

    test('unbekannte Schichtart wird übersprungen', () {
      final list = plannedEvents(entries: [_e('jan', day, 'weg')], typesById: _types, membersByUid: _members);
      expect(list, isEmpty);
    });
  });

  group('Abgleich', () {
    final planned = plannedEvents(entries: entries, typesById: _types, membersByUid: _members);

    test('leerer Kalender: alles anlegen', () {
      final plan = planSync(planned, const [], device: _me);
      expect(plan.create.length, 3);
      expect(plan.delete, isEmpty);
    });

    test('alles aktuell: nichts tun', () {
      final plan = planSync(planned, [for (var i = 0; i < planned.length; i++) _existing('e$i', planned[i])], device: _me);
      expect(plan.isEmpty, isTrue);
      expect(plan.unchanged, 3);
    });

    test('Doppelte werden entfernt, geänderte neu geschrieben, gelöschte Schichten entfernt', () {
      final existing = [
        _existing('a1', planned[0]),
        _existing('a2', planned[0]), // doppelt
        _existing('b1', planned[1], title: 'Alter Name'), // geändert
        ExistingEvent(
          id: 'z1',
          key: 'jan_20261201_1', // Schicht gibt es nicht mehr
          device: _me,
          title: 'Frühdienst',
          start: DateTime(2026, 12, 1, 6),
          end: DateTime(2026, 12, 1, 14, 15),
          allDay: false,
        ),
      ];
      final plan = planSync(planned, existing, device: _me);
      expect(plan.unchanged, 1);
      expect(plan.create.map((p) => p.key), [planned[1].key, planned[2].key]);
      expect(plan.delete, unorderedEquals(['a2', 'b1', 'z1']));
    });

    test('nur meine: Schichten anderer Personen bleiben unangetastet, alte ohne Kennung nicht', () {
      final mine = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'jan');
      final p2 = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'p2').single;
      final existing = [
        _existing('fremd1', p2, device: 'aaaaaaaa'), // Schicht von Person 2, anderes Handy
        _existing('fremd2', p2, device: 'aaaaaaaa', title: 'veraltet'),
        _existing('alt1', mine[1], device: ''),
      ];
      final plan = planSync(mine, existing, device: _me, onlyOwner: 'jan');
      expect(plan.delete, ['alt1']);
      expect(plan.create.length, 2);
    });

    test('ganze Familie: veraltete und gelöschte Schichten anderer Handys werden aufgeräumt', () {
      final existing = [
        _existing('fremd1', planned[0], device: 'zzzzzzzz'), // passt: wird übernommen
        _existing('fremd2', planned[0], device: 'zzzzzzzz', title: 'anders'), // veraltet
        ExistingEvent(
          id: 'fremd3',
          key: 'p2_20261201_1', // Schicht gibt es nicht mehr
          device: 'aaaaaaaa',
          title: 'N',
          start: DateTime(2026, 12, 1, 21, 30),
          end: DateTime(2026, 12, 2, 6, 45),
          allDay: false,
        ),
      ];
      final plan = planSync(planned, existing, device: _me);
      expect(plan.delete, unorderedEquals(['fremd2', 'fremd3']));
      expect(plan.unchanged, 1);
      expect(plan.create.map((p) => p.key), [planned[1].key, planned[2].key]);
    });

    test('Zwei Handys im selben Kalender: beide behalten denselben Termin', () {
      final other = [for (var i = 0; i < planned.length; i++) _existing('a$i', planned[i], device: 'aaaaaaaa')];
      final mineToo = [for (var i = 0; i < planned.length; i++) _existing('m$i', planned[i])];
      final plan = planSync(planned, [...other, ...mineToo], device: _me);
      expect(plan.create, isEmpty);
      expect(plan.delete, unorderedEquals(['m0', 'm1', 'm2'])); // kleinste Kennung gewinnt
      expect(plan.unchanged, 3);
      final otherPlan = planSync(planned, [...other, ...mineToo], device: 'aaaaaaaa');
      expect(otherPlan.create, isEmpty);
      expect(otherPlan.delete, unorderedEquals(['m0', 'm1', 'm2']));
    });

    test('Neuinstallation: Termine des früheren Handys werden übernommen statt verdoppelt', () {
      final mine = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'jan');
      final old = [
        _existing('o0', mine[0], device: 'zzzzzzzz'),
        _existing('o1', mine[1], device: 'zzzzzzzz', start: DateTime(2026, 12, 10, 8)), // inzwischen geändert
        ExistingEvent(
          id: 'o2',
          key: 'jan_20261205_1', // inzwischen gelöscht
          device: 'zzzzzzzz',
          title: 'F',
          start: DateTime(2026, 12, 5, 6),
          end: DateTime(2026, 12, 5, 14, 15),
          allDay: false,
        ),
      ];
      for (final device in ['aaaaaaaa', 'zzzzzzzy', 'zzzzzzzz0'.substring(0, 8)]) {
        final plan = planSync(mine, old, device: device, onlyOwner: 'jan');
        expect(plan.unchanged, 1, reason: device);
        expect(plan.create.map((p) => p.key), [mine[1].key], reason: device);
        expect(plan.delete, unorderedEquals(['o1', 'o2']), reason: device);
      }
    });

    test('„nur meine“ und „ganze Familie“ im selben Kalender bekämpfen sich nicht', () {
      final janFamily = plannedEvents(entries: entries, typesById: _types, membersByUid: _members);
      final p2Only = plannedEvents(entries: entries, typesById: _types, membersByUid: _members, onlyOwner: 'p2');
      final p2InFamily = janFamily.firstWhere((p) => p.key == p2Only.single.key);
      expect(p2InFamily.title, 'Person 2: N');
      expect(p2Only.single.title, 'N');
      // Handy von Person 2 (nur meine) hat „N“ angelegt, Jans Handy (ganze Familie) „Person 2: N“
      final fromP2 = _existing('p', p2Only.single, device: 'pppppppp');
      final fromJan = _existing('j', p2InFamily, device: 'jjjjjjjj');
      final a = planSync(janFamily, [fromP2, fromJan], device: 'jjjjjjjj');
      final b = planSync(p2Only, [fromP2, fromJan], device: 'pppppppp', onlyOwner: 'p2');
      // Beide behalten denselben (kleinste Kennung) und löschen den anderen; niemand legt neu an
      expect(a.delete, ['p']);
      expect(b.delete, ['p']);
      expect(a.create.where((p) => p.key == fromP2.key), isEmpty);
      expect(b.create, isEmpty);
    });

    test('Termine außerhalb des Zeitraums und mit unbekannter Schichtart bleiben stehen', () {
      final outside = ExistingEvent(
        id: 'rand',
        key: 'jan_20261130_1', // Nachtschicht vom Vortag ragt in den Zeitraum
        device: _me,
        title: 'N',
        start: DateTime(2026, 11, 30, 21, 30),
        end: DateTime(2026, 12, 1, 6, 45),
        allDay: false,
      );
      final unknown = ExistingEvent(
        id: 'unbekannt',
        key: 'p2_20261205_1',
        device: 'aaaaaaaa',
        title: 'X',
        start: DateTime(2026, 12, 5, 6),
        end: DateTime(2026, 12, 5, 14),
        allDay: false,
      );
      final plan = planSync(
        planned,
        [outside, unknown],
        device: _me,
        fromKey: '2026-12-01',
        toKey: '2027-03-31',
        protect: {'p2_20261205_1'},
      );
      expect(plan.delete, isEmpty);
    });

    test('Kennung zerlegen', () {
      expect(keyOwner('AbC_12_20261209_2'), 'AbC_12');
      expect(keyDay('AbC_12_20261209_2'), '20261209');
      expect(keyOwner('kaputt'), '');
    });

    test('neue Gerätekennung: 8 Zeichen a–z, 0–9', () {
      final id = newDeviceId();
      expect(id, matches(RegExp(r'^[a-z0-9]{8}$')));
    });

    test('zweimaliger Abgleich erzeugt keine Doppelungen', () {
      final first = planSync(planned, const [], device: _me);
      final created = [for (var i = 0; i < first.create.length; i++) _existing('n$i', first.create[i])];
      expect(planSync(planned, created, device: _me).isEmpty, isTrue);
    });
  });

  test('Zeitraum: zwei Wochen zurück, vier Monate voraus', () {
    final (from, to) = exportRange(DateTime(2026, 11, 23, 19, 30));
    expect(from, DateTime(2026, 11, 9));
    expect(to, DateTime(2027, 3, 23));
  });

  testWidgets('Karte zeigt „Einrichten“, solange der Export aus ist', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ExportCard(onSyncNow: () async {})),
      ),
    );
    expect(find.text('Google Kalender'), findsOneWidget);
    expect(find.text('Einrichten'), findsOneWidget);
    expect(find.text('Jetzt abgleichen'), findsNothing);
  });

  test('Anzahl je Person und verständliche Zusammenfassung', () {
    final planned = plannedEvents(entries: entries, typesById: _types, membersByUid: _members);
    final counts = countPerPerson(planned, entries, _members.values.toList());
    expect(counts, {'Jan': 2, 'Person 2': 1});
    final r = ExportResult(
      created: 3,
      deleted: 1,
      unchanged: 0,
      at: DateTime(2026, 11, 23, 21, 5),
      perPerson: counts,
      skipped: 2,
    );
    expect(
      r.label,
      'Abgeglichen um 21:05: 3 Schichten im Kalender (Jan 2, Person 2 1), 3 neu, 1 entfernt. '
      '2 Einträge ohne Schichtart übersprungen.',
    );
  });
}
