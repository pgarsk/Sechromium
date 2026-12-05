# Architektur

Sechromium = ungoogled-chromium `158.0.8127.107-1` + Patches unter `patches/sechromium/`, gebaut als `chrome_public_apk` (arm64). Alle Funktionen sind nativ (C++/Java im Browser). Chromium für Android unterstützt keine Erweiterungen, und Manifest V2 wird entfernt.

| Bereich | Patches | Schalter |
|---|---|---|
| Strikte TLS-Richtlinie | `tls/01…03` | `chrome://flags/#sechromium-strict-tls` (Standard: an) |
| Werbe- und Trackerblocker | `adblock/01…04` | `chrome://flags/#sechromium-adblock` (Standard: an); pro Seite: Website-Einstellungen › Werbung |
| Branding, Seiteninfo (TLS + Post-Quanten) | `android/01…02` | – |
| Anti-Fingerprinting (pro Seite randomisiert) | `privacy/02…08` | `chrome://flags/#fingerprinting-*`, `#reduced-system-info`, `#spoof-webgl-info` |
| Script-Blocker: Vertrauensstufen und Fähigkeiten pro Site | `script-blocker/01…03` | Toolbar-Button; Einstellungen › Script-Blocker |

## Strikte TLS-Richtlinie

**Ziel:** Ohne Rückfrage sind nur Verbindungen mit TLS 1.3 und `TLS_CHACHA20_POLY1305_SHA256` erlaubt. Alles andere erfordert eine ausdrückliche Zustimmung pro Server, die 30 Tage gilt. Post-Quanten-Schlüsselaustausch wird verwendet, wann immer der Server ihn anbietet.

### Ablauf

1. **Handshake (net):** `SSLConnectJob` setzt für Hosts ohne Ausnahme `SSLConfig::strict_tls_chacha20`. `SSLClientSocketImpl` erzwingt dann min = max = TLS 1.3 und `SSL_set1_tls13_ciphers` = nur ChaCha20-Poly1305. Nach dem Handshake prüft es Version und Cipher noch einmal (Defense in Depth).
2. **Probe:** Schlägt der strikte Handshake mit einem typischen Aushandlungsfehler fehl, baut `SSLConnectJob` **einmal** ohne Einschränkung neu auf. Dabei werden Version, Cipher und Gruppe ermittelt, also was der Server tatsächlich kann. Erfüllt das Ergebnis die Richtlinie nicht, wird die Verbindung verworfen. Das Ergebnis landet im `SSLClientContext`, der Fehler lautet `ERR_SSL_SECHROMIUM_STRICT_TLS` (-199). Über die Probe-Verbindung fließen keine Anwendungsdaten, und sie nutzt weder den Session-Cache noch 0-RTT.
3. **Hauptframe:** `SechromiumStrictTlsNavigationThrottle` fragt das Probe-Ergebnis über `NetworkContext::GetStrictTlsProbeResult` ab. Dann zeigt es eine Warnseite im Layout der Zertifikatsfehler: Host, Protokoll (z. B. `TLS 1.2, ECDHE_RSA, AES_128_GCM, X25519`) und ob Post-Quanten-Schlüsselaustausch genutzt wird. „Zurück“ ist die Hauptaktion. Die Zustimmung liegt im Detailbereich.
4. **Unterressourcen und iframes (Android):** `SechromiumStrictTlsSubresourceNotifier` sammelt blockierte Server der aktuellen Seite. Eine Android-Message listet sie mit Protokoll auf und bietet „30 Tage lang erlauben“ an. Nur Hosts mit Probe-Ergebnis im Network Service werden angezeigt. Ein kompromittierter Renderer kann so keine Hosts unterschieben.
5. **Ausnahme:** Sie wird in `local_state` gespeichert (`sechromium.strict_tls.exceptions`: Host → Ablaufzeit, akzeptierte Version, Cipher, Gruppe). `SSLConfigServiceManager` überträgt sie an alle Network Contexts. Erst nach `SSLConfigClient::Flush()` wird neu geladen, damit kein Wettlauf mit dem Reload entsteht. Jede Ausnahme trägt ihr Ablaufdatum bis in den Network Service. Der prüft es bei jedem neuen Handshake und jeder HTTP/2-Bündelung, auch nach Standby. Bestehende Verbindungen schließt erst ein Timer, der nach Ablauf eine bereinigte Konfiguration sendet. Auf Android kann das nach Standby verspätet passieren.
6. **Mindestversion:** Eine Ausnahme gilt nur für die akzeptierte Version oder höher. Akzeptiert man TLS 1.2, wird später kein TLS 1.0 ausgehandelt, ohne erneut zu fragen. TLS 1.0/1.1 bleiben in Chromium ohnehin deaktiviert.

### Post-Quanten

`X25519MLKEM768` ist in Chromium 158 Teil der Standardgruppen und wird bevorzugt angeboten. Unterstützt ihn der Server nicht, fällt der Austausch ohne Rückfrage auf eine klassische Gruppe zurück. Das ist in den Seiteninformationen sichtbar (siehe Android-Patches) und wird auf der Warnseite angezeigt. Erzwingen lässt sich PQ nicht: Sonst wären die meisten Server unerreichbar.

### Bewusste Folgen und Grenzen

- **QUIC/HTTP3 ist deaktiviert,** solange die Richtlinie aktiv ist. QUIC verschlüsselt Initial-Pakete immer mit AES-128-GCM und hat eine eigene TLS-Konfiguration. Die Richtlinie ließe sich dort nicht durchsetzen.
- **Viele Server bieten ChaCha20 unter TLS 1.3 nicht an,** z. B. Windows/IIS (Schannel) und manche Load Balancer. Diese Seiten zeigen die Warnseite, bis man zustimmt.
- **Ausnahmen sind global** (`local_state`): Sie gelten auch im Inkognito-Modus. „Browserdaten löschen“ entfernt sie nicht. Sie laufen nach 30 Tagen ab. Eine Verwaltungsoberfläche fehlt noch. Komplettes Zurücksetzen: Flag aus- und wieder einschalten oder App-Daten löschen.
- **Ohne Dialog:** Anfragen ohne Tab (Service Worker, Downloads im Hintergrund) und DNS-over-HTTPS unterliegen der Richtlinie, scheitern aber still. Bei DoH im automatischen Modus fällt Chromium auf System-DNS zurück.
- **Happy Eyeballs v3 ist abgeschaltet** (per Policy, Kommandozeile und Flag nicht aktivierbar). Dessen Verbindungsaufbau (`TlsStreamAttempt`) würde die Richtlinie umgehen.
- **HTTP/2-Pooling:** Eine bestehende Verbindung wird für einen anderen Host nur wiederverwendet, wenn sie die Richtlinie für diesen Host erfüllt (`SSLConfigService::StrictTlsAllowsConnection`). Eine Ausnahme für Host A gilt so nicht für Host B auf derselben IP.
- **Nicht abgedeckt:** WebTransport (eigener QUIC-Client; ob er der QUIC-Sperre folgt, ist nicht geprüft).
- **ChaCha20 vs. AES-GCM:** Mit Hardware-AES (ARMv8 Crypto Extensions) ist AES-GCM ebenso sicher und schneller. Die Richtlinie folgt hier der Vorgabe, nicht einer kryptografischen Notwendigkeit.
- **Probe-Handshake:** Die zweite Verbindung verrät dem Server nichts Neues, kostet aber bei jedem blockierten Server einen zusätzlichen Roundtrip.

### Wichtige Dateien

`net/socket/ssl_connect_job.cc`, `net/socket/ssl_client_socket_impl.cc`, `net/spdy/spdy_session.cc`, `services/network/network_context.cc`, `services/network/ssl_config_service_mojo.cc`, `chrome/browser/ssl/sechromium_strict_tls*.{h,cc}`, `chrome/browser/ssl/ssl_config_service_manager.cc`, `chrome/app/sechromium_strings.grdp`.

## Werbe- und Trackerblocker

Nativ über Chromiums `subresource_filter`, nicht über uBlock Origin: Android-Chromium hat keine Erweiterungen.

- **Aktivierung:** Das Feature `SechromiumAdBlock` aktiviert das Blockieren auf allen http(s)-Seiten. Upstream fügt den Throttle ohne Safe Browsing gar nicht erst hinzu (`safe_browsing_mode=0`). Der Patch fügt ihn trotzdem ein. Better-Ads-Meldungen, das „Aufdringliche Werbung blockiert“-Banner und die Liste aktivierter Seiten in den Prefs entfallen. Googles Ruleset-Komponente wird nicht registriert.
- **Filterlisten:** `scripts/build-filterlists.sh` lädt die Listen aus `filters/lists.txt` beim Build herunter (nur https). Dazu gehören EasyList, EasyPrivacy, die uBlock-Listen und Peter Lowe. Ein Präprozessor löst uBO-Bedingungen und -Includes auf. Regeln, deren Bedeutung sich nicht abbilden lässt, werden verworfen statt verbreitert. `ruleset_converter` (Host-Build) erzeugt daraus das Ruleset, das brotli-komprimiert in `resources.pak` landet. Indiziert wird es nur, wenn sich die Version ändert. Liefert die Konvertierung weniger als 10 000 Regeln, bricht der Build ab.
- **Pro Seite:** Die vorhandene Einstellung „Werbung“ (`ContentSettingsType::ADS`) dient als Ausschalter. Seiteninfo und Website-Einstellungen bieten sie auf jeder Seite an.
- **Grenzen:**
  - Nur Netzwerkregeln: keine kosmetischen Filter, Scriptlets, Redirects, `removeparam`, `csp` oder Regex-Regeln.
  - Navigationen und Popups werden nicht blockiert.
  - Anfragen von Service Workern und Shared Workern sowie Anfragen des Browser-Prozesses werden nicht gefiltert.
  - Nach Installation oder Update laden Seiten einige Sekunden ungefiltert, bis die Indizierung fertig ist.
  - Builds sind nicht reproduzierbar, weil sich die Listen täglich ändern. `SOURCES.txt` hält Version und Quellen fest.
- **Lizenzen:** EasyList/EasyPrivacy (GPLv3 / CC BY-SA 3.0), uBlock-Listen (GPLv3), Peter Lowe (eigene Bedingungen). Derzeit nennt nur `SOURCES.txt` sie; die Datei wird nicht in die APK übernommen. Ein Eintrag in den Third-Party-Notices der APK fehlt noch.

## Android: Branding und Seiteninfo

- Paketname `org.sechromium.browser`, App-Name „Sechromium“. Icons sind unverändert. Sechromium lässt sich neben anderen Chromium-Builds installieren.
- In der Seiteninfo stehen unter „Verbindung“ TLS-Version, Cipher, Gruppe und „Post-Quanten-Schlüsselaustausch: ja (X25519MLKEM768)/nein“. Das gilt auch für sichere Seiten, bei denen Android sonst keine Details zeigt.
- Post-Quanten ist in Chromium 158 Standard (`kDefaultSSLSupportedGroups`, X25519MLKEM768 zuerst, auch für QUIC). Verwirft eine Middlebox den größeren ClientHello, gibt es keinen automatischen Retry ohne PQ.

## Android-Anpassungen an ungoogled-chromium

ungoogled-chromium passt seine Patches nur für Desktop an. `patches/sechromium/build/` enthält die Korrekturen für Android:

- `01-android-safe-browsing-gn.patch`: GN-Fehler mit `safe_browsing_mode=0`.
- `02-android-ungoogled-compat.patch`: Compile-, Link- und Laufzeitfehler in Android-Code, der Safe Browsing, Anmeldung, Sync oder RLZ voraussetzt. Diese Pfade verhalten sich wie „Dienst aus“; kein Google-Dienst wird wieder aktiviert. Sichtbar für Nutzer:
  - Safe Browsing steht in den Einstellungen fest auf „Kein Schutz“.
  - Die Anmeldung bleibt deaktiviert; der Schalter „Anmeldung in Chrome zulassen“ ist ausgeblendet.
  - Funktionen, die Sync voraussetzen, zeigen keinen Sync-Status.

## Build-Risiken

- Die ungoogled-Patches sind auf Android weiterhin nur teilweise getestet. Weitere Pfade, die einen von ungoogled entfernten Dienst voraussetzen, können zur Laufzeit abstürzen.
- `domain_substitution.list` erfasst keine Android-spezifischen Dateien. Dort bleiben Google-Domains im Quelltext.
- Der Ruleset-Konverter wird aus dem Android-Out-Verzeichnis für den Host gebaut. Schlägt das fehl, baut man ihn in einem eigenen Linux-Out-Verzeichnis und übergibt ihn mit `--converter`.

## Script-Blocker

Eigenständige Implementierung, kompatibel mit dem JSON-Einstellungsformat von NoScript. Es wird kein Code aus NoScript verwendet.

### Regeln

- **Stufen pro Site:** DEFAULT, TRUSTED, UNTRUSTED und CUSTOM (eigene Fähigkeiten). Jede Regel kann **temporär** sein: Sie gilt nur bis zum Ende der Browsersitzung oder bis „Temporäre Freigaben widerrufen“.
- **Schlüssel:** `§:example.com` (Domain mit Subdomains, nur HTTPS/WSS), `example.com` (Domain, jedes Schema), `https://a.example` (genau dieser Origin), URL-Präfixe und ganze Schemata. Die spezifischste Regel gewinnt.
- **Kontextregeln:** Eine CUSTOM-Regel kann für bestimmte Top-Level-Seiten andere Fähigkeiten haben („nur beim Besuch von …“).
- **Fähigkeiten:** `script`, `object`, `media`, `frame`, `font`, `wasm`, `webgl`, `fetch`, `ping`, `noscript`, `lazy_load`, `unchecked_css`, `lan`, `other`.
- **Voreinstellungen:** DEFAULT erlaubt `frame`, `fetch`, `noscript` und `other`. TRUSTED erlaubt alles, UNTRUSTED nichts. Alle drei sind in den Einstellungen änderbar.
- **Optional:** Top-Level-Seiten automatisch temporär vertrauen.
- **Speicher:** Dauerhafte Regeln liegen in der Profil-Einstellung `sechromium.script_blocker.policy`, temporäre nur im Speicher. Inkognito sieht die dauerhaften Regeln, seine temporären Freigaben bleiben aber in der Inkognito-Sitzung.

### Durchsetzung

| Fähigkeit | Ort |
|---|---|
| `script` (Dokument) | `RendererContentSettings::allow_script` beim Commit |
| `webgl`, `wasm`, `lazy_load`, `noscript` | neue Felder in `RendererContentSettings`, geprüft in Blink (Canvas-Kontext, V8-Wasm-Callback, Lazy-Load-Helfer, `<noscript>`) |
| `script` (Skripte, Worker), `object`, `media`, `frame`, `font`, `fetch`, `ping`, `other` | URL-Loader-Factory-Proxy vor dem Netz, auch für Weiterleitungen. Blockiert mit `ERR_BLOCKED_BY_CLIENT` |
| `fetch` für WebSocket und WebTransport | `ChromeContentBrowserClient::CreateWebSocket` bzw. `WillCreateWebTransport` |
| Service und Shared Worker | `AllowServiceWorker`, `AllowSharedWorker` |
| `lan` | `ShouldOverrideLocalNetworkAccessRequestPolicy` |

- Fehlerseiten, Warnseiten und interne Seiten (`chrome://` u. a.) sind ausgenommen. Die Strict-TLS-Warnseite funktioniert deshalb auch für blockierte Sites.
- Die frühere Standardsperre von `JAVASCRIPT` in den Website-Einstellungen (`privacy/01`) entfällt. Der Script-Blocker ersetzt sie.

### Bedienung

- **Toolbar-Button** (adaptiver Platz): Das Symbol zeigt mit einem Zähler, wie viele Anfragen auf der Seite blockiert wurden. Ein Tipp öffnet ein Bottom Sheet mit allen Sites der Seite. Pro Site wählt man Standard, Temporär vertrauen, Vertrauen, Nicht vertrauen oder Benutzerdefiniert. Dazu kommen „Seite temporär vertrauen“ und „Temporäre Freigaben widerrufen“. Beim Schließen wird bei Änderungen neu geladen.
- **Einstellungen › Script-Blocker:** Ein-/Ausschalter, Voreinstellungen, Liste der Regeln, Import und Export.
- **Import:** NoScript-JSON (`policy` mit `sites`, `DEFAULT`, `TRUSTED`, `UNTRUSTED`, Kontextregeln, temporären Einträgen) und reine Site-Listen (`[UNTRUSTED]` als Abschnittsmarke). Wahlweise zusammenführen oder ersetzen. `xssUserChoices` wird übernommen und gespeichert.
- **Export:** JSON im selben Format, wieder importierbar.

### Bekannte Grenzen

- Kein XSS-Filter. `xssUserChoices` wird nur gespeichert.
- `unchecked_css` wird gespeichert, aber nicht durchgesetzt.
- Nicht erfasst: WebGL in `OffscreenCanvas`, WebGPU und WebAssembly in Workern.
- Ohne `lan` gilt Chromiums Berechtigung für lokale Netzwerke. Wo Chromium nur warnen würde, wird blockiert. Eine harte Sperre ohne Rückfrage gibt es nicht.
- Abgefangene WebSockets verlieren die DevTools-Zusatzheader.
- Leere Anfangsdokumente (`about:blank` vor dem ersten Commit) laufen mit Standard-Einstellungen.

## Anti-Fingerprinting

Ziel: Cover Your Tracks (EFF) meldet „randomized fingerprint“. Die Werte sind pro Seite (Top-Level-Site) und Sitzung stabil, unterscheiden sich aber zwischen Seiten und nach jedem Neustart. Ein Tracker kann sie deshalb nicht über Seiten hinweg verknüpfen.

- **Seed:** Der Browser übergibt den Renderern `--fingerprinting-session-key`, den SHA-256 einer zufälligen ID pro Profil und Sitzung. Inkognito bekommt einen eigenen Schlüssel. Blink leitet daraus `SHA-256(Schlüssel, API, Top-Level-Site)` ab.
- **Canvas:** `getImageData`, `toDataURL`, `toBlob` und `convertToBlob` bekommen deterministisches Rauschen, das sich durch erneutes Auslesen nicht herausmitteln lässt. Es ersetzt das Bromite-Rauschen ohne Seed. Dazu kommen ClientRects- und measureText-Rauschen.
- **WebGL:** Rauschen auf `readPixels` (RGBA/UNSIGNED_BYTE). Vendor und Renderer werden leer gemeldet.
- **Audio:** OfflineAudioContext und AnalyserNode (Float-Werte) werden mit einem unhörbaren Faktor pro Seite skaliert.
- **hardwareConcurrency:** Wert pro Seite zwischen 2 und der echten Kernzahl. Außerdem Reduced System Info.
- **Global Privacy Control:** Ist an (`Sec-GPC: 1`). DNT wird nicht gesendet. Drittanbieter-Cookies sind blockiert (ungoogled-Standard).
- **Cover Your Tracks:** Der Test braucht freigegebenes JavaScript auf `coveryourtracks.eff.org` und `firstpartysimulator.net`. In etwa jeder 7. Sitzung liefert hardwareConcurrency auf 8-Kern-Geräten zufällig auf beiden Seiten denselben Wert. Dann reicht es nicht für „randomized“. Ein Neustart des Browsers würfelt neu.
- **Nicht abgedeckt:** Bildschirm, Zeitzone, Schriften, Sprache, Plattform, Touch, User-Agent/Accept-Header, deviceMemory und Supercookies. Diese Werte sind auf Android ohnehin wenig unterscheidend, bleiben aber konstant.
