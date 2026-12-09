# Ausguck

**Kurzfassung (Karte):**
Der Mac als Kamera, das iPhone als Empfänger. Native App in Swift, Bild und Ton verschlüsselt durchs eigene Tailnet. Kein Cloud-Konto, kein offener Port, keine heimliche Aufzeichnung.

**Projekttext:**
Ich wollte unterwegs nachsehen können, was zu Hause los ist, ohne dafür ein Abo abzuschließen oder einen Kameraport ins Internet zu hängen. Fertige Lösungen sind entweder Browser-Dashboards mit Bezahlschranke vor dem Fernzugriff oder schicken das Bild über fremde Server.

Ausguck ist die kleine Antwort darauf: eine native macOS-App mit SwiftUI und AVFoundation, die Kamera und Mikrofon live zeigt, und eine native iPhone-App als Empfänger. Das Video wird mit VideoToolbox in H.264 kodiert und zusammen mit dem Ton über eine TLS-Verbindung mit Pre-Shared Key geschickt. Erreichbar ist der Mac nur über WireGuard im eigenen Tailscale-Netz; gekoppelt wird einmal per QR-Code.

Drei Entscheidungen, die mir wichtig waren:

- **Stumm heißt stumm.** Ein stummgeschaltetes Mikrofon wird nicht aufgenommen und anschließend verworfen, sondern gar nicht erst geöffnet.
- **Speichern nur dort, wo ich es will.** Standbilder landen ausschließlich auf einem externen Laufwerk, das die App an seiner Volume-UUID erkennt. Fehlt es, schreibt Ausguck nichts – auch nicht ersatzweise auf die interne Platte.
- **Ein Blick genügt.** Unter dem Bild stehen vier Zustände: Bild, Ton, Verbindung, Speicher.

Die eingebaute Kamera ist die erste Quelle. Quelle, Sitzung und Darstellung sind getrennt, damit weitere Kameras später dazukommen können.

**Stack:** Swift 6, SwiftUI, AVFoundation, VideoToolbox, Network.framework, Tailscale
**Status:** Erste nutzbare Version; Pipeline automatisiert getestet, Feldtest mit dem iPhone steht aus.
