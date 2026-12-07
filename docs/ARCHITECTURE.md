# Architektur

Sechromium = ungoogled-chromium `158.0.8127.107-1` + Patches unter `patches/sechromium/`, gebaut als `chrome_public_apk` (arm64). Alle Funktionen sind nativ (C++/Java im Browser). Chromium für Android unterstützt keine Erweiterungen, und Manifest V2 wird entfernt.

| Bereich | Patches | Schalter |
|---|---|---|
| Strikte TLS-Richtlinie | `tls/01…03` | `chrome://flags/#sechromium-strict-tls` (Standard: an) |
| Werbe- und Trackerblocker | `adblock/01…05` | `chrome://flags/#sechromium-adblock` (Standard: an); pro Seite: Website-Einstellungen › Werbung |
| Branding, Seiteninfo (TLS + Post-Quanten) | `android/01…02` | – |
| Passwort-Manager-Apps (Android-Autofill-Dienst, Passkeys) | `android/03` | Einstellungen › Autofill and passwords › Autofill services |
| Anti-Fingerprinting (pro Seite randomisiert bzw. vereinheitlicht) | `privacy/02…12` | `chrome://flags/#fingerprinting-*`, `#reduced-system-info`, `#spoof-webgl-info`, `#netinfo-constant-type` |
| Script-Blocker: Vertrauensstufen und Fähigkeiten pro Site | `script-blocker/01…07` | Toolbar-Button; Einstellungen › Script-Blocker |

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
- **Kein automatisches Neuladen:** Chromium lädt Fehlerseiten bei Netzwerkfehlern selbständig neu. Die Strict-TLS-Warnseite ist davon wie echte Zertifikatsfehler ausgenommen.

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
  - Builds sind nicht reproduzierbar, weil sich die Listen täglich ändern. `SOURCES.txt` hält Version und Quellen fest; die unveränderten Listen liegen im Quellarchiv des Releases (siehe Lizenzen).
- **Lizenzen:** EasyList/EasyPrivacy (GPLv3+ oder CC BY-SA 3.0+, nach Wahl), uBlock-Listen aus uAssets (GPL-3.0; veröffentlicht ist nur der Text ohne „oder später“), Peter Lowe (keine Lizenz veröffentlicht, nur Namensnennung; eine schriftliche Erlaubnis liegt nicht vor). Übersicht: [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
  - `build-filterlists.sh` legt neben das Ruleset eine `README.chromium`, je Listenfamilie eine `NOTICE.<familie>.txt` (Urheber, Listen-URLs, Bearbeitungshinweis mit Datum und Ruleset-Version, Fundort der unveränderten Listen) und die Lizenztexte aus `filters/licenses/`.
  - `adblock/05` übergibt dieses Verzeichnis an `tools/licenses/licenses.py`. `chrome://credits` (Einstellungen › Über › Rechtliche Hinweise › Open-Source-Lizenzen) zeigt einen Eintrag pro Listenfamilie mit vollständigem Lizenztext. `flags.android.gn` setzt dafür `generate_about_credits = true`; sonst liefern nicht-offizielle Builds nur eine Beispielseite, auch ohne Chromiums eigene Hinweise.
  - Jedes Release enthält neben der APK `Sechromium-<version>-filterlists-source.tar.xz`: die Listen genau wie für diesen Build geladen, Skript, Präprozessor, konvertierte Liste, Hinweise und Lizenztexte. `release.yml` bricht ab, wenn das Archiv fehlt; `SHA256SUMS` enthält beide Dateien.
  - Eine Liste aus einer Quelle ohne hinterlegten Hinweis (`classify_list_url`) bricht den Build vor dem Download ab.
  - `--empty` erzeugt eine `README.chromium` mit `Shipped: no`: kein Credits-Eintrag, kein Quellarchiv.
- **GN-Inputs:** `//chrome/browser:resources` deklariert `unindexed_ruleset.pb` und `ruleset_version.txt` als `inputs`. Ein fehlendes Ruleset ergibt einen klaren ninja-Fehler, und `gn analyze` bleibt korrekt. `//components/resources:about_credits` deklariert `README.chromium`; da sie die Ruleset-Version enthält, werden die Credits bei jeder Änderung neu erzeugt. `licenses.py` durchsucht bei jedem `gn gen` den ganzen Quellbaum (einige Sekunden, in mehrstufigen CI-Builds einmal pro Stufe).
- **Umstieg:** Ein gespeichertes Ruleset ohne `README.chromium` (ältere Skriptversion) wird bei `SKIP_FILTERLISTS=1` bzw. in CI-Stufen nicht übernommen, sondern einmalig neu erzeugt. Diese Stufe kann dann andere Listenstände haben als frühere.

## Android: Branding und Seiteninfo

- Paketname `org.sechromium.browser`, App-Name „Sechromium“. Icons sind unverändert. Sechromium lässt sich neben anderen Chromium-Builds installieren.
- In der Seiteninfo stehen unter „Verbindung“ TLS-Version, Cipher, Gruppe und „Post-Quanten-Schlüsselaustausch: ja (X25519MLKEM768)/nein“. Das gilt auch für sichere Seiten, bei denen Android sonst keine Details zeigt.
- Post-Quanten ist in Chromium 158 Standard (`kDefaultSSLSupportedGroups`, X25519MLKEM768 zuerst, auch für QUIC). Verwirft eine Middlebox den größeren ClientHello, gibt es keinen automatischen Retry ohne PQ.

## Passwort-Manager-Apps (Autofill und Passkeys)

Sechromium für Android hat keine Erweiterungen. Passwort-Manager wie Bitwarden, KeePassDX oder Proton Pass arbeiten stattdessen über die Android-Schnittstellen. Es gibt keinen anbieterspezifischen Code.

- **Autofill-Dienst:** Formulare gehen als virtuelle Ansicht mit der Domain der Seite an den Android-Autofill-Dienst. Die App schlägt Zugangsdaten vor, füllt sie aus und bietet das Speichern an. Upstream-Chrome tut das nur nach ausdrücklichem Opt-in. Sechromium tut es standardmäßig, sobald ein anderer Dienst als „Autofill mit Google“ eingestellt ist und der Nutzer nicht ausdrücklich das eingebaute Autofill gewählt hat (Einstellung `sechromium.autofill.built_in_autofill_chosen`). Bestehende Installationen stellen beim nächsten Start einmalig um. Eine frühere ausdrückliche Wahl des eingebauten Autofills bleibt erhalten.
- **Passkeys (Android 14+):** Im Drittanbieter-Modus gehen WebAuthn-Anfragen an den Android Credential Manager, wo z. B. Bitwarden als Anbieter erscheint, auch mit Passkey-Vorschlägen in Anmeldefeldern. Google Play-Dienste sind dafür nicht nötig (`CredManSupportProvider` und `AuthenticatorImpl` lassen die Play-Dienste-Prüfung in diesem Modus weg).
- **Einrichtung:** In der App den Autofill-Dienst aktivieren und in Android als bevorzugten Dienst (ab Android 14 auch für Passkeys) wählen, dann Sechromium vollständig beenden und neu starten. Für Passkeys muss Bitwarden Sechromium als privilegierte App akzeptieren.
- **Schalter:** Einstellungen › Autofill and passwords › Autofill services. „Autofill with Google“ (Bezeichnung von Upstream) bedeutet hier das eingebaute Autofill und den eingebauten Passwortmanager, ohne Google-Konto.
- **Grenzen:**
  - Die Umstellung gilt für jeden Dienst außer „Autofill mit Google“, auch für Herstellerdienste wie Samsung Pass. Eingebauter Passwortmanager, Adress-Autofill und Speichern-Abfragen sind dann aus; gespeicherte Passwörter bleiben erhalten, werden aber nicht ausgefüllt.
  - Kein Ausfüllen auf `http://`-Seiten und kein WebAuthn auf Seiten mit Zertifikatsfehlern (wie Upstream).
  - Ein Wechsel des Dienstes oder Passkey-Anbieters wirkt erst nach einem vollständigen Neustart.
  - Ohne Play-Dienste keine automatische Passkey-Erstellung bei Passwort-Anmeldung (`create()` mit `mediation: "conditional"`) und keine Secure Payment Confirmation.
  - Die Vertrauensfreigabe in Bitwarden hängt an Paketname und Signaturzertifikat. Test-APKs sind mit dem öffentlichen Chromium-Debug-Schlüssel signiert; Passkeys deshalb nur mit Release-APKs produktiv nutzen.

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
- **Kontextregeln:** Eine CUSTOM-Regel kann für bestimmte Top-Level-Seiten andere Fähigkeiten haben („nur beim Besuch von …“). Entsteht die CUSTOM-Regel dabei neu, behält die Site außerhalb des Kontexts, was sie bisher hatte: die Fähigkeiten einer vorhandenen Regel desselben Schlüssels oder das, was breitere Regeln ihr geben (samt deren Kontextregeln; Regeln für einzelne Herkünfte oder URL-Präfixe zählen bei einem Domain-Schlüssel nicht, und ein einfacher Schlüssel erhält bei unterschiedlichem Erbe für http und https in jedem Kontext nur, was beide dort geben). Eine dauerhafte Änderung baut nur auf dauerhaften Regeln auf, damit eine temporäre Freigabe nicht dauerhaft wird.
- **Fähigkeiten:** `script`, `object`, `media`, `frame`, `font`, `wasm`, `webgl`, `fetch`, `ping`, `noscript`, `lazy_load`, `unchecked_css`, `lan`, `other`.
- **Voreinstellungen:** DEFAULT erlaubt `frame`, `fetch`, `noscript` und `other`. TRUSTED erlaubt alles, UNTRUSTED nichts. Alle drei sind in den Einstellungen änderbar.
- **Optional:** Top-Level-Seiten automatisch temporär vertrauen.
- **Speicher:** Dauerhafte Regeln liegen in der Profil-Einstellung `sechromium.script_blocker.policy`, temporäre nur im Speicher. Inkognito sieht die dauerhaften Regeln, seine temporären Freigaben bleiben aber in der Inkognito-Sitzung.

### Durchsetzung

| Fähigkeit | Ort |
|---|---|
| `script` (Dokument) | `RendererContentSettings::allow_script` beim Commit |
| `lazy_load`, `noscript` | neue Felder in `RendererContentSettings`, geprüft in Blink (Lazy-Load-Helfer, `<noscript>`) |
| `webgl` | Blink in allen Kontexten: WebGL in `<canvas>` und `OffscreenCanvas` (auch nach `transferControlToOffscreen()` und in Workern) liefert `null`; WebGPU: `navigator.gpu.requestAdapter()` liefert `null` wie ohne WebGPU-Unterstützung |
| `wasm` | Blink in allen Kontexten: V8-Callback zur Codeerzeugung (`CompileError`) und WebAssembly-Modulskripte (Source-Phase-Imports) |
| `unchecked_css` | `RendererContentSettings::allow_unchecked_css`, geprüft beim Selektor-Abgleich (`ElementRuleCollector`) |
| `script` (Skripte, Worker), `object`, `media`, `frame`, `font`, `fetch`, `ping`, `other` | URL-Loader-Factory-Proxy vor dem Netz, auch für Weiterleitungen. Blockiert mit `ERR_BLOCKED_BY_CLIENT` |
| `fetch` für WebSocket und WebTransport | `ChromeContentBrowserClient::CreateWebSocket` bzw. `WillCreateWebTransport` |
| Service und Shared Worker | `AllowServiceWorker`, `AllowSharedWorker` |
| `lan` | Local Network Access mit `kForceBlock` (harte Sperre im Network Service) und URL-Loader-Factory-Proxy |

- **`webgl`, `wasm` je Kontext:** Dokumente nutzen die Einstellungen des Commits; ein Fenster, dessen Frame entfernt wird oder weiternavigiert wurde, darf keine GPU-Kontexte mehr anlegen und kein WebAssembly übersetzen. Leere Anfangsdokumente und synchrones `about:blank` übernehmen beim Anlegen einmalig die Werte des Erzeugers (Elternframe bzw. Opener); `document.open()`, `opener = null` oder späteres Wegnavigieren des Erzeugers erweitern sie nicht. Dedizierte Worker (auch `blob:`/`data:`, verschachtelt) und Worklets erben vom Erzeuger. Shared und Service Worker fragen bei jeder Prüfung synchron den Browser (`WorkerContentSettingsProxy.GetScriptBlockerCapabilities`, nach Herkunft und Top-Level-Site des Workers); Regeländerungen wirken dort sofort. ShadowRealms nutzen den erzeugenden Kontext.
- **`unchecked_css`:** Ohne die Fähigkeit greifen Autoren-Stilregeln, deren Selektor einen Attributwert vergleicht (`[a=x]`, `[a~=x]`, `[a|=x]`, `[a^=x]`, `[a$=x]`, `[a*=x]`), als Ganzes nicht. Geprüft wird der ganze Selektor einschließlich `:is()`, `:where()`, `:not()`, `:has()`, `:nth-child(… of …)`, `:host()`, `:host-context()`, `::slotted()`, Elternregeln bei CSS-Verschachtelung und `@scope`-Grenzen. Die ganze Regel entfällt, weil auch `display` oder Größen indirekt steuern, ob etwas geladen wird. `attr()` liest nur erlaubte Attribute. Ausgenommen sind reine Existenzprüfungen (`[a]`) und Attribute mit aufgezählten oder reinen Layout-Werten (`type`, `dir`, `lang`, `role`, `rel`, `target`, ARIA-Zustände u. a.) sowie UA-Stylesheets und Quelltextansichten. Eingeschlossen sind Autoren-Stylesheets im Shadow DOM, WebVTT-Stile, Selektoren in Speculation Rules und SVG-`<use>`-Instanzen. Blink speichert an der (zwischen Dokumenten geteilten) Regel nur, ob ihr Selektor Attributwerte vergleicht; entschieden wird je Dokument.
- **`lan`:** Ohne die Fähigkeit erreichen Dokumente und Worker einer Site das lokale Netz (private Adressen, Loopback/`localhost`, `*.local`) gar nicht, ohne Rückfrage. Der Network Service prüft die tatsächliche Adresse nach der Namensauflösung, also auch öffentliche Namen mit privater Adresse. Das gilt für Dokumente, leere Anfangsdokumente, iframes, von Seiten gestartete Navigationen (Links, Popups, Formulare; der Auslöser wird wie eine Top-Level-Seite beurteilt), Dedicated, Shared und Service Worker samt Skript-Abrufen, WebSocket und WebTransport. Kontextregeln gelten. Die Berechtigung „Lokales Netzwerk“ (Chromium und Android) wird nicht abgefragt, frühere Freigaben gelten nicht. Ziele, die schon am Namen oder IP-Literal als lokal erkennbar sind, blockiert der URL-Loader-Proxy vor dem Verbindungsaufbau (sichtbar in der Toolbar), ebenso Weiterleitungen, Prefetch, Prerender, Downloads, `preconnect`/`dns-prefetch` sowie Navigations-, Early-Hints- und Loading-Predictor-Preconnects. Ladevorgänge ohne Client-Sicherheitszustand (Prefetch, Prerender, Downloads, iframe-Navigationen aus dem Verlauf) bekommen zusätzlich `kURLLoadOptionBlockLocalRequest`. Seiten, die selbst aus dem lokalen Netz stammen (Router, NAS, `file:`), sind nicht eingeschränkt: Sie erreichen lokale und Loopback-Adressen auch ohne `lan`. Sites mit `lan` erreichen das lokale Netz ohne Rückfrage.
- Fehlerseiten, Warnseiten und interne Seiten (`chrome://` u. a.) sind ausgenommen. Die Strict-TLS-Warnseite funktioniert deshalb auch für blockierte Sites.
- Die frühere Standardsperre von `JAVASCRIPT` in den Website-Einstellungen (`privacy/01`) entfällt. Der Script-Blocker ersetzt sie.

### Bedienung

- **Toolbar-Button** (adaptiver Platz): Das Symbol zeigt mit einem Zähler, wie viele Anfragen auf der Seite blockiert wurden. Ein Tipp öffnet ein Bottom Sheet mit allen Sites der Seite. Pro Site wählt man Standard, Temporär vertrauen, Vertrauen, Nicht vertrauen oder Benutzerdefiniert. Dazu kommen „Seite temporär vertrauen“ und „Temporäre Freigaben widerrufen“. Beim Schließen wird bei Änderungen neu geladen.
- **Skripte blockierter Seiten:** Darf ein Dokument kein JavaScript ausführen, lädt Chromium dessen externe Skripte gar nicht erst. Der Renderer meldet die Skript-URLs deshalb ohne Anfrage an den Browser (`script-blocker/07`), damit ihre Sites im Sheet erscheinen und freigegeben werden können. Der Browser wertet eine Meldung nur, wenn er dem meldenden Dokument selbst `script` verweigert, und zeigt die Entscheidung, die eine Anfrage nach der vollen URL bekäme. Nicht gemeldet werden Skripte in Frames mit `sandbox` ohne `allow-scripts`, `nomodule`-Skripte, Nicht-HTTP(S)-URLs, vom Werbeblocker abgewiesene Skripte und als Mixed Content blockierte `http:`-Skripte. Höchstens 512 URLs aus 128 Herkünften pro Dokument und 1000 Herkünfte pro Seite.
- **Zeilen im Sheet:** Herkünfte werden nach dem Regelschlüssel gruppiert, unter dem sie bearbeitet werden. Ohne eigene Regel gibt es eine Zeile pro Domain, für http und https gemeinsam. Eine Subdomain mit eigener Regel bekommt eine eigene Zeile mit eigenem Status. http-Herkünfte landen in der Zeile der https-Herkünfte desselben Hosts, wenn über diese eine Nur-HTTPS-Regel entscheidet (für den Host, eine Subdomain oder eine übergeordnete Domain), außer eine spezifischere eigene Regel entscheidet über sie. Nur eine Regel für eine einzelne Herkunft (`https://host`) behält eine eigene Zeile pro Schema.
- Eine Zeile mit http-Herkünften wird unter dem einfachen Domain-Schlüssel (`example.com`) bearbeitet, der beide Schemata abdeckt. Eine vorhandene Nur-HTTPS-Regel (`§:example.com`) erhält dieselbe Änderung; umgekehrt erhält bei einer reinen https-Zeile, über die die Nur-HTTPS-Regel entscheidet, eine vorhandene einfache Regel dieselbe Änderung. ws zählt wie http. Entscheiden die Herkünfte einer Zeile oder ihre beiden Schlüssel unterschiedlich, zeigt die Zeile „Gemischt“ statt des Status eines Schemas.
- „Seite temporär vertrauen“ vertraut allen gelisteten Herkünften ohne Regel, also auch den gemeldeten Skript-Sites (einschließlich Tracker-Domains). Bestehende Regeln bleiben wirksam: Der Schlüssel der Zeile wird nur verwendet, wenn er keiner Regel vorgeht, die über eine andere Herkunft der Zeile entscheidet (z. B. eine Regel für ein ganzes Schema). Sonst wird, wo möglich, der Nur-HTTPS-Schlüssel verwendet, und andernfalls wird jede Herkunft einzeln (Herkunftsschlüssel) vertraut.
- **Einstellungen › Script-Blocker:** Ein-/Ausschalter, Voreinstellungen, Liste der Regeln, Import und Export.
- **Import:** NoScript-JSON (`policy` mit `sites`, `DEFAULT`, `TRUSTED`, `UNTRUSTED`, Kontextregeln, temporären Einträgen) und reine Site-Listen (`[UNTRUSTED]` als Abschnittsmarke). Wahlweise zusammenführen oder ersetzen. `xssUserChoices` wird übernommen und gespeichert.
- **Export:** JSON im selben Format, wieder importierbar.

### Bekannte Grenzen

- Kein XSS-Filter. `xssUserChoices` wird nur gespeichert.
- Abgefangene WebSockets verlieren die DevTools-Zusatzheader.
- Sheet-Einträge: Skripte, die erst ein blockiertes Skript nachladen würde (eingefügte `<script>`, `import()`, statische Modul-Importe), erscheinen erst nach Freigabe des ladenden Skripts und Neuladen. Skripte aus dem Speicher-Cache des Renderers oder von einem Service Worker sowie Anfragen von Shared und Service Workern werden nicht gelistet. Skripte in `<noscript>` blockierter Dokumente werden mitgemeldet. Chromiums Preload-Scanner fordert Skripte aus dem ersten Teil eines blockierten Dokuments weiterhin vorab an; bei erlaubten Sites gehen diese Anfragen ins Netz, obwohl das Skript nicht läuft.
- Leere Anfangsdokumente (`about:blank` vor dem ersten Commit) übernehmen nur `webgl` und `wasm` vom Erzeuger, `lan` prüft der Browser auch für sie. Für die übrigen Renderer-Einstellungen (`unchecked_css`, `lazy_load`, `noscript`) gelten Standardwerte. Liegt der Erzeuger in einem anderen Prozess, gelten bis zur ersten Navigation auch für `webgl` und `wasm` die Standardwerte; Skripte des Erzeugers erreichen das Dokument dann nicht.
- `webgl`/`wasm`:
  - Ein bereits übersetztes `WebAssembly.Module`, das ein erlaubter Kontext per `postMessage` an einen gesperrten Kontext im selben Agent-Cluster schickt, lässt sich dort instanziieren (V8 prüft dabei die Codeerzeugung nicht).
  - Partitionierte Shared und Service Worker in Drittanbieter-Kontexten werden nach der Top-Level-Site (Schema + eTLD+1) beurteilt, nicht nach der vollen Top-Level-URL. Kontextregeln für einen bestimmten Host greifen dort unter Umständen nicht.
  - Shared-Storage-Worklets laufen mit Standardwerten.
  - `getContext('webgpu')` liefert weiterhin ein Objekt (ohne Adapter nicht konfigurierbar); `getPreferredCanvasFormat()` und `wgslLanguageFeatures` bleiben sichtbar.
- `unchecked_css`:
  - Kompatibilität: Ohne die Fähigkeit fallen auch harmlose Regeln weg, z. B. `a[href^="mailto:"]`, `input:not([value=""])`, `[data-state=open]`, `[class^="icon-"]`. Meist nur optisch, kann aber Layout und Bedienelemente betreffen. Abhilfe: `unchecked_css` für die Site erlauben.
  - Nicht eingeschränkt: wertabhängige Pseudoklassen (`:placeholder-shown`, `:valid`, `:checked`, `:autofill`), ID- und Klassen-Selektoren, Schriftauswahl über `unicode-range` (entfernte Schriften brauchen ohnehin `font`).
  - Selektoren jenseits der Prüfgrenzen (sehr groß oder tief verschachtelt) gelten als vergleichend und greifen nicht.
  - DevTools kennzeichnen weggefallene Regeln nicht; sie erscheinen nur nicht als passend.
- `lan`:
  - WebRTC: ICE-Kandidaten zu lokalen Adressen werden nicht gesperrt (Local Network Access für WebRTC ist upstream abgeschaltet).
  - Öffentliche Namen mit lokaler Adresse werden erst nach dem Verbindungsaufbau (bei https eventuell nach dem TLS-Handshake) gesperrt; ein Timing-Seitenkanal bleibt. Preconnects zu solchen Namen werden nicht unterdrückt.
  - Anfragen von Service und Shared Workern zu lokalen IP-Literalen sperrt erst der Network Service nach dem Verbindungsaufbau.
  - Sperren auf Netzwerkebene (`ERR_BLOCKED_BY_LOCAL_NETWORK_ACCESS_CHECKS`) erscheinen nicht in der Toolbar.
  - Intranet-Seiten mit öffentlichem DNS-Namen (Split-DNS) ohne `lan`: Normale Zugriffe funktionieren, Downloads, Prefetches und Prerenders ins lokale Netz werden blockiert.
  - Vom Nutzer gestartete Top-Level-Navigationen (eingegebene Adressen, Lesezeichen, Neuladen, Verlauf, wiederhergestellte Tabs, „In neuem Tab öffnen“) werden nicht geprüft.
  - Ein Website-Einstellungs-Eintrag „Lokales Netzwerk: Zulassen“ wirkt für Sites ohne `lan` nicht.
- Geänderte Regeln für `unchecked_css`, `lan` und die übrigen Dokument-Einstellungen wirken erst nach dem Neuladen; laufende Service und Shared Worker behalten ihre `lan`-Richtlinie bis zum Neustart.

## Anti-Fingerprinting

Ziel: Cover Your Tracks (EFF) meldet „randomized fingerprint“. Die Werte sind pro Seite (Top-Level-Site) und Sitzung stabil, unterscheiden sich aber zwischen Seiten und nach jedem Neustart. Ein Tracker kann sie deshalb nicht über Seiten hinweg verknüpfen. Werte, die sich nicht sinnvoll pro Seite variieren lassen (Zeitzone, Sprache, Client Hints, deviceMemory), werden auf feste Werte vereinheitlicht.

- **Seed:** Der Browser übergibt den Renderern `--fingerprinting-session-key`, den SHA-256 einer zufälligen ID pro Profil und Sitzung. Inkognito bekommt einen eigenen Schlüssel. Blink leitet daraus `SHA-256(Schlüssel, API, Top-Level-Site)` ab.
- **Canvas:** `getImageData`, `toDataURL`, `toBlob` und `convertToBlob` bekommen deterministisches Rauschen, das sich durch erneutes Auslesen nicht herausmitteln lässt. Es ersetzt das Bromite-Rauschen ohne Seed. Dazu kommen ClientRects- und measureText-Rauschen.
- **WebGL:** Rauschen auf `readPixels` (RGBA/UNSIGNED_BYTE). Vendor und Renderer werden leer gemeldet.
- **Audio:** OfflineAudioContext und AnalyserNode (Float-Werte) werden mit einem unhörbaren Faktor pro Seite skaliert.
- **hardwareConcurrency:** Wert pro Seite zwischen 2 und der echten Kernzahl. Außerdem Reduced System Info.
- **Bildschirm:** Die lange Seite wird pro Seite und Sitzung um 0 bis 40 CSS-Pixel größer gemeldet (gleicher Seed, in allen Frames einer Seite gleich). Alle Stellen nutzen dieselbe Berechnung: `screen.*`, `getScreenDetails()`, `outerWidth`/`outerHeight` und die Media Queries `device-width`, `device-height`, `device-aspect-ratio`; beim Drehen bleibt alles stimmig. `colorDepth`/`pixelDepth` melden immer 24, die Media Query `color` 8 Bit. Die kurze Seite, Layout, `innerWidth`/`innerHeight`, `visualViewport` und `devicePixelRatio` bleiben echt. Schalter: `#fingerprinting-screen-noise` (Standard: an).
- **Zeitzone:** Webseiten sehen UTC (`getTimezoneOffset() == 0`, `Intl`, `Temporal`, `Date#toString()`, `document.lastModified`) in Frames, Workern und Worklets. Jeder Renderer setzt die ICU-Zeitzone vor dem Start von V8 und ignoriert Zeitzonenwechsel des Geräts. Die Android-Oberfläche zeigt weiter Ortszeit. Schalter: `#fingerprinting-timezone-utc` (Standard: an, Neustart nötig).
- **Sprache:** Webseiten sehen die Sprache einer en-US-Standardinstallation: `Accept-Language: en-US,en;q=0.9` bei allen Anfragen (auch Worker, WebSockets, Prefetch, Inkognito), `navigator.language(s)` = `en-US`, `["en-US", "en"]`. Renderer starten mit Locale en-US (`Intl`, `toLocaleString()`, `:lang()`) und englischen Ressourcen (Formular-Fehlermeldungen, Medien-Steuerelemente, Fehlerseiten); Standard-Zeichenkodierung windows-1252. Die Android-Oberfläche und die Spracheinstellungen (Übersetzen, Rechtschreibprüfung) bleiben unverändert. Schalter: `#fingerprinting-language-en-us` (Standard: an, Neustart nötig).
- **Client Hints und Systemangaben:** Die High-Entropy-Hints (`navigator.userAgentData`, `Sec-CH-UA-*`) werden wieder gesendet statt leer, aber ohne Geräteangaben: `model` leer, `platformVersion` fest `10.0.0` (passend zu „Android 10; K“), echte Release-Version, `architecture`/`bitness` leer wie bei Chrome auf Android. `navigator.deviceMemory` und `Device-Memory`-Header melden immer 8, `performance.memory.jsHeapSizeLimit` passend dazu das Limit eines 8-GiB-Geräts. `navigator.cpuPerformance` folgt dem pro Seite gemeldeten hardwareConcurrency statt dem CPU-Modell. Schalter für diese Werte: `#reduced-system-info` (aus: echte Werte). `navigator.connection.type` meldet `unknown` (`#netinfo-constant-type`). WebGPU-`GPUAdapterInfo.vendor`/`.architecture` sind leer (`#spoof-webgl-info`).
- **Global Privacy Control:** Ist an (`Sec-GPC: 1`). DNT wird nicht gesendet. Drittanbieter-Cookies sind blockiert (ungoogled-Standard).
- **Cover Your Tracks:** Der Test braucht freigegebenes JavaScript auf `coveryourtracks.eff.org` und `firstpartysimulator.net`. In etwa jeder 7. Sitzung liefert hardwareConcurrency auf 8-Kern-Geräten zufällig auf beiden Seiten denselben Wert. Ob der Test dann noch „randomized“ meldet, hängt davon ab, welche weiteren pro Seite variierenden Werte (z. B. Bildschirmgröße) er vergleicht. Ein Neustart des Browsers würfelt neu.
- **Nicht abgedeckt:** Schriften, Plattform, Touch (`maxTouchPoints`), User-Agent-String, `devicePixelRatio`, Media Queries `resolution`/`dynamic-range`/`color-gamut`, WebGPU-Limits und -Features (grobe GPU-Klasse), `effectiveType`/`rtt`/`downlink` (von Chromium gerundet und verrauscht), Tastatursprache und Supercookies. Diese Werte bleiben konstant.
- **Grenzen (Bildschirm, Zeitzone, Sprache, Client Hints):**
  - Zeitzone: Webseiten zeigen Uhrzeiten in UTC (in Deutschland 1 bis 2 Stunden versetzt: Kalender, Zeitstempel, Grenze von „heute“). UTC ist bei Chrome auf Android selten und kennzeichnet den Browser als modifiziert; die Abweichung zur IP-Geolokalisierung bleibt sichtbar. Die native Datums-/Zeitauswahl schlägt bei leeren Feldern Ortszeit vor.
  - Sprache: Seiten mit automatischer Sprachwahl erscheinen auf Englisch, eine dort gespeicherte Wahl ist wieder ein Merkmal. Datums- und Zahlenfelder nutzen US-Format. Alte Seiten ohne Zeichensatzangabe können als windows-1252 falsch dekodiert werden. Für Seiten ohne `lang` meldet die Bedienungshilfe en-US (TalkBack liest dann eventuell mit englischer Stimme). `speechSynthesis.getVoices()` zeigt weiter die Gerätestimmen. „Übersetzen“ bietet Übersetzungen englischer Seiten an.
  - Bildschirm: Im Querformat ohne seitliche Leisten und im Vollbild entspricht `innerWidth` bzw. `innerHeight` der echten langen Seite; die Abweichung zu `screen.*` ist dort sichtbar. Der gemeldete Wert ist nie kleiner als der echte, über viele Sitzungen lässt sich die echte Größe annähern. `getDisplayMedia` liefert die echte Auflösung.
  - Client Hints: Die Brand-Liste nennt „Chromium“, nicht „Google Chrome“; leeres `model` und `10.0.0` sind seltener als echte Werte. Geräte mit wenig RAM bekommen keine abgespeckten Seitenversionen mehr; das echte Heap-Limit lässt sich durch gezieltes Belegen von Speicher grob ermitteln. Bei „Desktop-Website anfordern“ bekommen Service und Shared Worker weiter die mobilen Hints (wie bei Chrome).
  - `chrome://`-Seiten in Renderern zeigen ebenfalls UTC und en-US-Formate.
