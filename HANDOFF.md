# Übergabe – 2026-12-07, 19:45

## Ziel der Sitzung
Prüfung von 1.0.5 (Sicherheit, Stresstest, Recht; Bericht: https://claude.ai/artifact/8gq67fpby1Ti1gw9G5LuLe), danach auf Jans Wunsch die Befunde M1 und M2 behoben → Version 1.0.6.

## Erledigt
- M1 Zugriffsregeln (`firestore.rules`): Nicht-Mitglieder dürfen nur noch einen gültigen Code lesen; `users` nur mit Mitgliedschaft; neue Familien nur für UIDs in `config/app.founders`; Codes 8-stellig, Ablauf `expiresAt` (ms, höchstens 7 Tage, App: 48 h); Gründer entfernt Mitglieder; Austreten möglich.
- App: Karte „Einladungscode“ (erzeugen, zurückziehen), Mitglied entfernen, „Aus der Familie austreten“ auf der Fehlerseite (`lib/repo.dart`, `lib/screens/family_screen.dart`, `home_screen.dart`).
- M2 Kalender-Abgleich (`planSync`): zuständig nach Person statt Gerät, übernimmt Termine früherer Handys, behält bei mehreren den mit kleinster Kennung, fremde dürfen den Titel der anderen Export-Art tragen, nur Termine im Zeitraum, unbekannte Schichtarten geschützt. `removeAll` entfernt bei „nur meine“ auch Termine früherer Handys.
- Regeltest im Firestore-Emulator: `tool/rules_test/` (41 Fälle), eigener CI-Job `rules`; Build läuft jetzt auch für Pull Requests (ohne Release).

## Offen / nächster Schritt
1. Jan: neue `firestore.rules` in der Konsole veröffentlichen, **bevor** 1.0.6 installiert wird. 1.0.5 läuft mit den neuen Regeln weiter.
2. Danach 1.0.6 auf allen drei Handys; Einladungscode-Karte und Kalender-Prüfbericht ansehen.
3. Übrige Befunde aus dem Bericht (N1–N9, R2 Hinweistext USA) noch offen.

## Entscheidungen
- Ablaufzeit als int (ms) statt Timestamp, damit `models.dart` ohne Firebase testbar bleibt.
- Kein Auflisten von Einladungen; der aktuelle Code steht im Familiendokument.

## Bekannte Probleme
- Anmelden kann sich weiterhin jedes Google-Konto (Firebase Auth); es sieht und schreibt aber nichts.
- Lokal: Flutter 3.50.2 nach `/home/claude/tools/flutter`; Platzhalter `lib/firebase_options.dart` für analyze/test.

## Zustand
- Branch `claude/project-thread-6b77wh`, PR gegen `main`; lokal 52 Flutter-Tests und 41 Regel-Fälle grün.
