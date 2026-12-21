# Satzanalyse in MeetingCreator 0.1.23

Jev lieferte auf 37 deutschen Fixture-Sätzen nach **437 ms p50 / 720 ms p95** einen Vorentwurf. Die verifizierte Stufe mit zwei parallelen Haiku-Aufrufen brauchte **1.836 ms p50 / 4.585 ms p95**. Das Ziel von ungefähr einer Sekunde wurde für die Vorschau erreicht. Der fertige Claude-Entwurf lag im Median darüber.

| Fixture-Sätze | Stufe | p50 | p95 | Entwürfe | Alle 9 Felder richtig | Felder richtig | Personen | Vorlage | Konto |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Unabhängige Stichprobe (25) | Jev | 422 ms | 566 ms | 25/25 | 18/25 | 218/225 | 25/25 | 20/25 | 25/25 |
| Unabhängige Stichprobe (25) | Claude Haiku, 2 parallele Aufrufe | 1.832 ms | 3.934 ms | 25/25 | 24/25 | 223/225 | 25/25 | 24/25 | 25/25 |
| Lockere Formulierungen (8) | Jev | 443 ms | 564 ms | 8/8 | 6/8 | 69/72 | 8/8 | 7/8 | 8/8 |
| Lockere Formulierungen (8) | Claude Haiku, 2 parallele Aufrufe | 1.825 ms | 4.076 ms | 7/8 | 6/8 | 62/72 | 7/8 | 7/8 | 7/8 |
| Unbekannte Verzeichnispersonen (4) | Jev | 649 ms | 720 ms | 4/4 | 4/4 | 36/36 | 4/4 | 4/4 | 4/4 |
| Unbekannte Verzeichnispersonen (4) | Claude Haiku, 2 parallele Aufrufe | 2.203 ms | 4.585 ms | 4/4 | 3/4 | 35/36 | 4/4 | 4/4 | 4/4 |
| Alle 37 | Jev | 437 ms | 720 ms | 37/37 | 28/37 | 323/333 | 37/37 | 31/37 | 37/37 |
| Alle 37 | Claude Haiku, 2 parallele Aufrufe | 1.836 ms | 4.585 ms | 36/37 | 33/37 | 320/333 | 36/37 | 35/37 | 36/37 |

Ein fehlender Claude-Entwurf zählt in allen Genauigkeitsspalten als Fehler. In der App bleibt der Jev-Entwurf in diesem Fall mit gelbem Hinweis verfügbar. Für die Kombination ergibt das 37 verfügbare Entwürfe, davon 33 komplett richtig. Der Jev-Entwurf im Ausfallfall hatte einen abweichenden Titel. Die neun Felder sind Titel, Datum, Uhrzeit, Dauer, direkt eingeladene Personen, Vorlage, Konto, Ausschlüsse und Aufzeichnung. Titel werden bis auf Groß- und Kleinschreibung wörtlich verglichen. Eine richtige Personenzuordnung verlangt die aufgelöste Fixture-Identität.

## Messaufbau

- Die [37 Fixture-Sätze](../Tests/MeetingCoreTests/RecognitionSpeed.swift) enthalten Alltagssprache, Tippfehler, englische Einsprengsel, relative Tage, ausgeschriebene Zeiten und Konto- oder Vorlagennamen im Thema. Die ersten 25 wurden für die frühere Untersuchung unabhängig vom lokalen Parser formuliert. Sie dienten anschließend auch beim Vergleich der KI-Varianten. Die späteren 12 erweitern die Stichprobe. Die Sollwerte gehen nicht an die Modelle.
- Der Benchmark nutzt die produktiven Provider, das Swift-Schema, die parallele Pipeline, die ID-Zuordnung und die Graph-Auflösung aus MeetingCore. Jev und Claude werden tatsächlich aufgerufen. Der Countdown beginnt vor dem 200-ms-Debounce und endet nach der Auflösung des jeweiligen Entwurfs. Graph antwortet simuliert nach 120 ms je Suche. Eine simulierte 90-ms-Sitzung wird parallel vorbereitet, beim bislang unbekannten Zielkonto erst nach der KI-Antwort. Die Quantile enthalten den ersten Turn jeder Gruppe und nur verfügbare Entwürfe. Der Core-Lauf misst weder SwiftUI-Rendering noch echtes MSAL oder Graph.
- Die alte Prozess-pro-Aufruf-Variante aus der Voruntersuchung kam auf 4,22 s p50 und 5,43 s p95. Diese Werte stammen aus einem separaten Lauf mit 600-ms-Debounce und früherer Absender- und Graph-Logik. Sie sind ein historischer Bezugspunkt. In einem Wiederholungslauf der neuen Pipeline schwankte Claudes p95 in den 25 Sätzen zwischen rund 3,7 und 3,9 Sekunden.
- Der App-, CLI- und MCP-Integrationstest verwendet nur Fixture-Konten und einen lokalen HTTP-Server. Er prüft unter anderem die Kontoauswahl per Return nach der Analyse und die Zieladresse im erzeugten Testevent. Die App-Bilder stammen aus der nativen Fixture-Ansicht.

## Ablauf

Die App startet zwei Claude-Haiku-Streams im Voraus. Jev kann einen Entwurf anzeigen, während Claude dieselbe Eingabe mit geteiltem Schema analysiert. Claude liefert Konto, Vorlage und bekannte Personen als IDs. Nur unbekannte Namen brauchen Graph. Eine Analyse wählt den Absender und bleibt bei Return erhalten. Variierende Felder leuchten kurz auf. Der Senden-Button wartet auf die ausführliche Analyse. Bei deren Ausfall bleibt ein brauchbarer Jev-Entwurf mit Warnung verfügbar. Ohne brauchbaren KI-Entwurf können Nutzer die Felder manuell ausfüllen. Apple Intelligence ist die optionale Notlösung, wenn Claude und ein brauchbarer Jev-Entwurf fehlen.

## Wiederholen

```sh
swift run --disable-keychain --disable-netrc MeetingCoreTests
swift build -c release --disable-keychain --disable-netrc --product MeetingCoreTests
# TYPESAFE_API_KEY aus einem lokalen Secret-Store injizieren.
.build/release/MeetingCoreTests --recognition-speed holdout
.build/release/MeetingCoreTests --recognition-speed loose
.build/release/MeetingCoreTests --recognition-speed directory
```

Der Lauf benötigt ein bestehendes Claude-Code-Abo. Die Jev-Spalte benötigt einen konfigurierten Testschlüssel. Je Durchgang wird je Satz ein Jev-Aufruf und ein Claude-Aufruf pro Stream gestartet. Die Ausgabe enthält pro Satz die Laufzeiten in Millisekunden und Trefferzeichen für die neun Felder je Stufe.
