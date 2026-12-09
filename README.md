<div align="center">

```text
            |
           /|\
          /_|_\        A U S G U C K
         ___|___
        |  o o  |      Dein Mac hält Wache.
         \_____/       Dein iPhone schaut nach.
     ~~~~~~~~~~~~~~
```

**Der Mac als Kamera. Das iPhone als Fernrohr. Dazwischen nur dein eigenes Netz.**

Swift 6 · SwiftUI · AVFoundation · VideoToolbox · Network.framework · Tailscale

</div>

---

Du sitzt im Zug und fragst dich, ob der Hund gerade das Sofa umgräbt. Oder ob das Paket schon im Flur steht. Oder ob der 3D-Drucker noch druckt oder nur noch Spaghetti produziert.

Auf dem Schreibtisch steht ein Mac mit einer völlig brauchbaren Kamera. Er hat nur nie gelernt, dir Bescheid zu sagen.

**Ausguck** bringt ihm das bei. Eine native macOS-App zeigt Kamera und Mikrofon live, eine native iPhone-App holt Bild und Ton zu dir – verschlüsselt, durch dein eigenes Tailscale-Netz, ohne dass irgendwer sonst mitschaut.

![Das Ausguck-Fenster: oben das Bild, darunter vier Zustände](docs/fenster.png)

## Was Ausguck nicht hat

Das ist die eigentliche Feature-Liste.

| Gibt es nicht | Stattdessen |
|---|---|
| Ein Konto | Einen QR-Code. Einmal scannen, fertig. |
| Eine Cloud | Dein Tailnet. Das Bild verlässt deine Geräte nicht. |
| Ein Abo | `./build.sh` |
| Einen offenen Port im Router | WireGuard. Der Server lauscht nur auf der Tailscale-Adresse. |
| Heimliche Aufzeichnung | Gar keine Aufzeichnung. Live ist live. |
| Ein Browser-Dashboard | Zwei echte Apps: SwiftUI auf dem Mac, SwiftUI auf dem iPhone. |
| Fremde Pakete | Null Abhängigkeiten. Nur Apples Frameworks. |

## Drei Sturheiten

**Stumm heißt stumm.** Ein stummes Mikrofon wird nicht aufgenommen und dann weggeworfen. Es wird gar nicht erst geöffnet.

**Gespeichert wird nur, wo du es sagst.** Standbilder landen auf genau einem externen Laufwerk, das Ausguck an seiner Kennung erkennt, nicht am Namen. Ist es abgezogen, voll oder steckt ein anderes am selben Platz, wird nichts geschrieben. Auch nicht „nur kurz“ auf die interne Platte.

**Ein Blick genügt.** Unter dem Bild stehen vier Zustände, nummeriert wie im Logbuch: `01 / BILD`, `02 / TON`, `03 / VERBINDUNG`, `04 / SPEICHER`. Mehr musst du nicht wissen.

## So läuft das Bild

```text
  Mac                                                  iPhone
 ┌──────────────────────────┐                        ┌──────────────────────┐
 │ Kamera ─┐                │                        │                      │
 │         ├─ H.264 ─┐      │    TLS 1.2 mit PSK     │  ┌─ Bild auf Schirm  │
 │ Mikro ──┴─ PCM ───┴──────┼────────────────────────┼──┤                   │
 │                          │  im WireGuard-Tunnel   │  └─ Ton im Ohr       │
 └──────────────────────────┘      (Tailscale)       └──────────────────────┘
        nichts auf Platte                                 nichts auf Platte
```

Kodiert wird erst, wenn wirklich jemand zuschaut. Solange niemand verbunden ist, macht der Mac nichts außer warten.

## Ehrlicher Stand

Ausguck ist jung. Bevor du es dir holst, solltest du wissen, was bewiesen ist und was nicht:

- **Bewiesen:** Die ganze Strecke Encoder → Verschlüsselung → Empfang → Dekodierung läuft in automatischen Tests, ebenso die Abwehr falscher Schlüssel und der Speicherwächter. 66 Unit-Tests, 31 Prüfungen im Selbsttest.
- **Noch offen:** Der Feldtest mit echter Kamera und echtem iPhone in einem fremden Netz. Die iPhone-App baut, ist aber zur Laufzeit ungeprüft.
- **Noch nicht drin:** USB- und IP-Kameras, mehrere Kameras gleichzeitig, Bewegungserkennung, Aufzeichnung. Die Architektur ist dafür vorbereitet, die Oberfläche zeigt aber nur, was funktioniert.

Die vollständige Tabelle steht unter [Teststand](#teststand-9-dezember-2026).

## In fünf Minuten an Deck

```bash
git clone https://github.com/arn0ld87/ausguck.git
```

Lege den Ordner auf ein externes Laufwerk (Ausguck baut absichtlich nicht auf dem Startvolume, siehe [Speicher](#speicher)), dann:

```bash
./build.sh --open
```

„Live starten“ drücken, macOS die Kamera erlauben, winken. Für das iPhone geht es unter [Fernzugriff](#fernzugriff) weiter.

## Aufbau

| Teil | Ort | Aufgabe |
|---|---|---|
| Mac-App | `Sources/Ausguck` | SwiftUI-Fenster, AVFoundation-Aufnahme, H.264-Encoder (VideoToolbox), Server |
| Gemeinsame Bibliothek | `Sources/AusguckKit` | Rahmenformat, Kopplung, TLS-Parameter, Peer-Filter, Speicherregel |
| iPhone-Empfänger | `Empfaenger/` | SwiftUI-App: Kopplung, Live-Bild, Ton |
| Tests | `Tests/AusguckKitTests` | 66 Unit-Tests inkl. echter TLS-Handshakes |

Schichten der Mac-App: `CaptureSource` (welche Kamera) → `CaptureEngine` (eine Live-Sitzung) → `StreamPipeline` (Encoder, Messwerte) → `RemoteServer` (Empfänger). Die Oberfläche spricht nur mit `AppModel`.

## Voraussetzungen

- macOS 26 oder neuer, Xcode 26 oder neuer (Swift 6.2)
- Tailscale auf dem Mac und auf dem iPhone, beide im selben Tailnet
- Für den Empfänger: iPhone mit iOS 18 oder neuer und ein Apple-Entwicklerteam zum Signieren (eine kostenlose Apple-ID genügt)
- Ein externes Laufwerk. Das Projekt baut absichtlich nicht auf dem Startvolume.

## Bauen und starten

Das Repository liegt in einem Arbeitsordner auf dem externen Laufwerk:

```text
<Laufwerk>/<Arbeitsordner>/
  Ausguck/   dieses Repository
  work/      Build-Produkte, DerivedData, Caches, temporäre Dateien, Schnappschüsse
  App/       Ausguck.app
  Medien/    Standbilder der App
```

```bash
./build.sh --open
```

`build.sh` bricht ab, wenn der Arbeitsordner nicht unter `/Volumes` oder auf dem Startvolume liegt. Signiert wird mit dem ersten „Apple Development“-Zertifikat im Schlüsselbund, sonst ad hoc.

Beim ersten „Live starten“ fragt macOS nach Kamera und Mikrofon. Beim ersten Start mit Fernzugriff kann macOS zusätzlich fragen, ob Ausguck Geräte im lokalen Netzwerk finden darf – ohne diese Erlaubnis kommen keine Verbindungen an.

### Bedienung

| Aktion | Wo | Kürzel |
|---|---|---|
| Live-Sitzung starten oder stoppen | Symbolleiste, Menü „Sitzung“ | ⌘↩ |
| Mikrofon stumm | Symbolleiste | ⇧⌘M |
| Standbild sichern | Symbolleiste | ⇧⌘S |
| Empfänger koppeln | Symbolleiste | ⇧⌘K |

Die Leiste unter dem Bild zeigt vier Zustände: Bild, Ton, Verbindung, Speicher. Stumm heißt, dass das Mikrofon gar nicht aufgenommen wird; Stoppen gibt Kamera und Mikrofon frei. Wer das Fenster schließt, beendet die App und damit auch den Fernzugriff.

## Fernzugriff

1. Tailscale auf Mac und iPhone verbinden.
2. Ausguck auf dem Mac öffnen. Die Leiste zeigt unter „Verbindung“ die Adresse im privaten Netz.
3. Empfänger aufs iPhone bringen: iPhone entsperrt per Kabel anschließen, „Vertrauen“ tippen, dann `tools/install-iphone.sh`. Details in `Empfaenger/README.md`. Xcode legt dabei Profile und beim ersten Kontakt die Debug-Symbole des Geräts unter `~/Library/Developer/Xcode` ab; das lässt sich nicht umleiten.
4. Auf dem Mac „Gerät koppeln“ (⇧⌘K) öffnen und den QR-Code mit dem iPhone scannen – in der Empfänger-App oder mit der Kamera-App. Alternativ „Als Text kopieren“ und in der Empfänger-App einfügen.
5. Unterwegs: Tailscale am iPhone einschalten, Empfänger öffnen. Läuft auf dem Mac keine Sitzung, startet „Live starten“ sie aus der Ferne, sofern das in den Einstellungen erlaubt ist und Kamera und Mikrofon auf dem Mac schon einmal freigegeben wurden.

### Sicherheitsmodell

- **Transport:** WireGuard über Tailscale. Im Router wird kein Port geöffnet.
- **Bindung:** Der Server lauscht nur auf der Tailscale-Adresse des Macs (`utun`), nicht auf WLAN oder Ethernet. Peers außerhalb von `100.64.0.0/10` und `fd7a:115c:a1e0::/48` werden vor dem Handshake getrennt.
- **Authentifizierung und Verschlüsselung:** TLS 1.2 mit Pre-Shared Key (`TLS_PSK_WITH_AES_256_GCM_SHA384`). Der 32-Byte-Schlüssel entsteht auf dem Mac, liegt dort und auf dem iPhone im Schlüsselbund und wandert einmal per QR-Code. Ohne Schlüssel kommt kein Handshake zustande; vor dem Handshake wird nichts gesendet.
- **Widerruf:** „Neuen Schlüssel erzeugen“ trennt alle Empfänger sofort.
- **Grenzen:** PSK ohne Forward Secrecy (innerhalb von WireGuard vertretbar). Der Kopplungscode ist das Geheimnis – wer ihn hat und im Tailnet ist, sieht und hört mit. Höchstens acht gleichzeitige Verbindungen.

## Speicher

Ausguck zeichnet nichts automatisch auf. Die Live-Ansicht und der Stream laufen ausschließlich über Puffer im Arbeitsspeicher. Der einzige Schreibvorgang für Medien ist „Standbild sichern“.

- Zielordner: `Medien/` neben `App/` auf dem externen Laufwerk, änderbar unter Einstellungen › Speicher.
- Das Laufwerk wird an seiner Volume-UUID erkannt, nicht am Namen.
- Vor jedem Schreiben prüft `StorageGuard`: Ist unter dem Einhängepunkt wirklich ein eigenes Volume eingebunden? Stimmt die UUID? Extern, beschreibbar, mindestens 2 GB frei? Danach wird geprüft, ob die Datei tatsächlich auf diesem Volume gelandet ist.
- Fehlt das Laufwerk, ist es voll oder steckt ein anderes am selben Platz, wird nichts geschrieben und der Grund angezeigt. Es gibt keinen Ausweichort und es wird kein Ordner unter `/Volumes` angelegt.

### Was auf dem Startvolume bleibt

| Pfad | Zweck |
|---|---|
| `~/Library/Preferences/dev.alexschneider.ausguck.plist` | Einstellungen: Akzentfarbe, Fernzugriff an/aus, Fernstart erlaubt, Stumm, Pfad und UUID des Speicherorts. Wenige Kilobyte, keine Medien, kein Schlüssel. |
| Schlüsselbund „Anmeldung“, Eintrag „Ausguck Kopplungsschlüssel“ | Der Kopplungsschlüssel. |
| TCC-Datenbank von macOS | Freigaben für Kamera, Mikrofon, lokales Netzwerk. |
| `~/Library/Saved Application State/dev.alexschneider.ausguck.savedState` | Fensterposition, von macOS verwaltet. |
| Xcode- und Swift-Toolchain samt systemweiten Caches | Gehört zu Xcode, nicht zum Projekt. Projektbezogene Build-Daten leitet `tools/env.sh` nach `work/` um. |

## Prüfen

```bash
tools/test.sh
```

```bash
tools/selftest.sh
```

```bash
tools/snap.sh
```

- `tools/test.sh`: Unit-Tests der Bibliothek, darunter TLS-PSK-Handshakes mit richtigem und falschem Schlüssel.
- `tools/selftest.sh`: Die App schickt ein Testbild und einen Ton durch den echten Encoder und den echten Server an einen Empfänger auf demselben Mac, dekodiert das Ergebnis und prüft den Speicherwächter. Ohne Kamera, Mikrofon, Schlüsselbund und gespeicherte Einstellungen.
- `tools/snap.sh`: Fensterzustände und Einstellungen als PNG in hell und dunkel nach `work/shots`.
- `Ausguck --testbild` mit `APP_TEST_PAIRING=…`: sendet dauerhaft Testbild und Ton, um einen Empfänger ohne Kamera zu prüfen.

## Teststand (9. Dezember 2026)

| Prüfung | Stand |
|---|---|
| Unit-Tests der Bibliothek (66) | bestanden |
| Selbsttest der App (31 Prüfungen): Encoder → TLS → Empfang → Dekodierung, falscher Schlüssel, Statusmeldungen, Fernstart-Sperre, Abschalten des Fernzugriffs | bestanden |
| Speicherwächter: fehlendes Laufwerk, kein Ersatzordner unter `/Volumes`, Pfad auf dem Mac, falsche UUID, volles Laufwerk, erfolgreicher Schreibvorgang | bestanden (fehlendes und falsches Laufwerk simuliert, nicht durch Abziehen) |
| TLS-PSK gegen OpenSSL 3 als unabhängigen Client | bestanden, über Loopback |
| Bindung nur an die Tailscale-Adresse | geprüft |
| Fensterzustände hell und dunkel, Raster-Lint | geprüft |
| iPhone-Empfänger | baut für den Simulator; zur Laufzeit ungeprüft. `tools/install-iphone.sh` ist ohne angeschlossenes Gerät ungetestet |
| Lokale Vorschau mit echter Kamera, Stumm, Freigabe der Geräte beim Stoppen, abgelehnte Berechtigung | offen: braucht die Freigabe in macOS |
| Empfang über Tailscale von einem anderen Rechner | offen: Verbindungen kamen nicht an, solange ein macOS-Dialog unbeantwortet war |
| Bild und hörbarer Ton auf dem iPhone aus einem fremden Netz | offen |

## Mitmachen

Fehler gefunden, Idee gehabt, zweite Kamera angeschlossen? Issues und Pull Requests sind willkommen. Die Spielregeln für den Code stehen in `CLAUDE.md`: alles Mediale bleibt im Arbeitsspeicher oder auf dem externen Laufwerk, und in der Oberfläche taucht nichts auf, was nicht getestet ist.

## Dank

Das Projektgerüst (Build-Skript, Schnappschuss- und Icon-Werkzeuge, Raster und Akzentfarben) stammt aus der Mac-App-Vorlage von [BAMA](https://github.com/daveebbelaar/bama), MIT-Lizenz, siehe `THIRD_PARTY_NOTICES.md`. Agent DVR war die Anregung für die Idee, nicht für den Code.

## Lizenz

Noch nicht festgelegt. Bis dahin gilt: ansehen und ausprobieren gern, alle Rechte bleiben beim Autor.
