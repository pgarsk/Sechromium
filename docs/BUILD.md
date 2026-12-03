# Build und Release

## Überblick

| Schritt | Skript | Ergebnis |
|---|---|---|
| Quellen holen | `scripts/fetch-source.sh` | depot_tools, ungoogled-chromium (gepinnter Commit), Chromium-Checkout für Android am Tag `158.0.8127.107` |
| Patchen | `scripts/apply-patches.sh` | ungoogled-Patches → Sechromium-Patches (`patches/series`) → Domain-Substitution |
| Bauen | `scripts/build.sh` | `ungoogled flags.gn` + `flags.android.gn` → `chrome_public_apk` → `build/dist/Sechromium-<version>-arm64.apk` |
| Prüfen | `scripts/verify-apk.sh <apk>` | Signatur-Check (kein Debug-Key, optional erwarteter Zertifikats-Hash) |
| Patch-Check | `scripts/check-patches.sh` | Wendet alle Patches auf das offizielle Release-Tarball an (kleiner Runner genügt) |

Version: `UNGOOGLED_VERSION` (Tag) und `UNGOOGLED_COMMIT` (Pin). Die Chromium-Version wird daraus abgeleitet.

## Lokal bauen

Voraussetzungen: Linux x86-64, ~250 GB freier Platz, 32 GB RAM (mehr ist besser), Python 3, git, curl.

```bash
INSTALL_BUILD_DEPS=1 scripts/fetch-source.sh
```

```bash
scripts/apply-patches.sh
```

```bash
scripts/build.sh
```

Ohne Signatur-Argumente signiert der Build mit dem öffentlichen Chromium-Debug-Key. Das ist nur für Tests gedacht. Release-Signatur:

```bash
EXTRA_GN_ARGS='android_keystore_path = "/pfad/release.keystore"
android_keystore_name = "sechromium"
android_keystore_password = "…"' scripts/build.sh
```

Erneut bauen: `fetch-source.sh` setzt den Checkout auf das saubere Tag zurück und entfernt die von Patches angelegten Dateien. `out/` bleibt für inkrementelle Builds erhalten.

Abweichungen von ungoogled-chromium:
- **Kein Binary-Pruning.** Der Android-Build braucht die vorgebauten SDK-, NDK- und Build-Tools, die das Pruning löschen würde.
- **Voller gclient-Checkout statt Tarball.** Das Tarball enthält die Android-Abhängigkeiten nicht.

## Release über GitHub Actions

`.github/workflows/release.yml` startet **nur** beim Push eines Tags `v*`:

```bash
git tag v158.0.8127.107-1 && git push origin v158.0.8127.107-1
```

Ablauf:
1. Job `build` läuft auf dem Runner aus `SECHROMIUM_RUNNER`. Er holt die Quellen, patcht, baut, signiert und verifiziert.
2. Job `publish` lädt APK und `SHA256SUMS` in das GitHub-Release des Tags. Er läuft auf `ubuntu-latest` und ist der einzige Job mit Schreibrecht.

### Test-Builds

`.github/workflows/test-build.yml` wird manuell gestartet: Actions › Test build › Run workflow. Standardmäßig baut er ohne LTO und ohne Debug-Infos, das ist deutlich schneller. Die Option „official“ baut wie ein Release. Die APK ist mit dem öffentlichen Debug-Key signiert und liegt 14 Tage als Workflow-Artefakt bereit. Schlägt der Build fehl, wird das Build-Log als Artefakt hochgeladen.

### Runner

Die Standard-Runner von GitHub reichen nicht: 14 GB Platte, 6 h Job-Limit. Ein offizieller arm64-Build braucht auf 16 Kernen etwa 6–10 h. Optionen:
- **Self-hosted Runner (Default):** Linux x86-64, ≥16 Kerne, ≥32 GB RAM, ≥300 GB SSD. Mit `SECHROMIUM_WORK_DIR` auf einer festen Platte bleibt der Checkout erhalten. Folge-Releases sparen dadurch Download und einen Großteil des Builds. Nur in privaten Repos verwenden: Fremd-PRs dürfen keinen Code auf dem Runner ausführen.
- **GitHub Larger Runner:** Labels per `SECHROMIUM_RUNNER` setzen, z. B. `["ubuntu-24.04-64core"]`. Dafür sind ausreichend Platte und das 6-h-Limit zu prüfen.

### Secrets und Variablen

| Name | Art | Zweck |
|---|---|---|
| `SECHROMIUM_KEYSTORE_BASE64` | Secret | Release-Keystore, `base64 -w0 release.keystore` |
| `SECHROMIUM_KEYSTORE_PASSWORD` | Secret | Passwort für Keystore **und** Key; der Chromium-Build kennt nur eines |
| `SECHROMIUM_KEY_ALIAS` | Secret | Alias des Keys |
| `SECHROMIUM_CERT_SHA256` | Variable | Erwarteter SHA-256 des Signaturzertifikats (empfohlen) |
| `SECHROMIUM_RUNNER` | Variable | Runner-Labels als JSON |
| `SECHROMIUM_WORK_DIR` | Variable | Persistentes Arbeitsverzeichnis |
| `SECHROMIUM_TIMEOUT_MINUTES` | Variable | Job-Timeout, Default 2160 |
| `SECHROMIUM_INSTALL_BUILD_DEPS` | Variable | `1`: Systempakete per `install-build-deps.sh` installieren (sudo) |

Keystore erzeugen (einmalig, **sicher aufbewahren**). Ohne denselben Key sind keine Updates über die installierte App möglich:

```bash
keytool -genkeypair -v -keystore release.keystore -alias sechromium -keyalg RSA -keysize 4096 -validity 10000
```

## Installation

APK aus dem GitHub-Release laden und mit `SHA256SUMS` vergleichen. Auf dem Gerät „Installation aus unbekannten Quellen“ für den Browser bzw. Dateimanager erlauben und dann die APK öffnen. Paketname: `org.sechromium.browser`, nur arm64-v8a.
