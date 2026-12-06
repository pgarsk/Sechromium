# Sechromium

Android-Browser auf Basis von [ungoogled-chromium](https://github.com/ungoogled-software/ungoogled-chromium) mit fest eingebauten Schutzfunktionen.

## Funktionen

- **Strikte TLS-Richtlinie:** Ohne Rückfrage sind nur TLS 1.3 mit ChaCha20-Poly1305 erlaubt. Für andere Server zeigt eine Warnseite das ausgehandelte Protokoll. Eine Ausnahme gilt pro Server für 30 Tage.
- **Post-Quanten-Schlüsselaustausch:** `X25519MLKEM768` wird bevorzugt und in den Seiteninformationen angezeigt.
- **Werbe- und Trackerblocker:** Nativ, auf Basis von EasyList, EasyPrivacy und den uBlock-Origin-Listen. Pro Seite abschaltbar.
- **Script-Blocker:** JavaScript und weitere Fähigkeiten (WebGL, WebAssembly, Medien, Frames, Fonts, lokales Netz …) sind pro Site steuerbar: Standard, vertrauenswürdig, nicht vertrauenswürdig oder benutzerdefiniert, auch temporär. Bedienung über einen Toolbar-Button. Ohne Freigabe: lokales Netz hart gesperrt, kein Datenabfluss per CSS-Attribut-Selektoren, WebGL, WebGPU und WebAssembly auch in Workern gesperrt. Import und Export im NoScript-JSON-Format.
- **Passwort-Manager-Apps:** Bitwarden und andere Apps füllen Logins über den Android-Autofill-Dienst aus, Passkeys laufen über den Android Credential Manager (ab Android 14), auch ohne Google Play-Dienste.
- **Anti-Fingerprinting:** Canvas, WebGL, Audio, Hardware-Werte und Bildschirmgröße werden pro Seite und Sitzung randomisiert. Zeitzone (UTC), Sprache (en-US), Client Hints und Arbeitsspeicher werden einheitlich gemeldet.

Details zu Umsetzung und Grenzen: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Installation

Die APK (arm64, Android 10 oder neuer) liegt bei den [Releases](../../releases). Prüfsumme mit `SHA256SUMS` vergleichen, dann die APK auf dem Gerät öffnen.

## Bauen

Lokal oder über GitHub Actions: [docs/BUILD.md](docs/BUILD.md).

## Status

Frühe Entwicklungsphase. Der Code ist noch nicht auf echten Geräten getestet.

## Lizenz

Eigene Patches und Skripte: [BSD-3-Clause](LICENSE). Chromium und ungoogled-chromium stehen unter ihren eigenen Lizenzen. Die beim Build geladenen Filterlisten (GPLv3 bzw. CC BY-SA 3.0, Peter Lowe ohne veröffentlichte Lizenz) stehen unter eigenen Bedingungen; Hinweise in der App unter `chrome://credits`, Quellarchiv bei jedem Release. Übersicht: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
