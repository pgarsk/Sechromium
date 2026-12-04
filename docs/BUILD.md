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
- **Einzelne Patches werden übersprungen.** Welche das sind und warum, steht in `patches/ungoogled-skip.txt`. Betroffen sind reine Desktop-Patches, die den Android-Build brechen.
- **Kein Binary-Pruning.** Der Android-Build braucht die vorgebauten SDK-, NDK- und Build-Tools, die das Pruning löschen würde.
- **Voller gclient-Checkout statt Tarball.** Das Tarball enthält die Android-Abhängigkeiten nicht.

## Build über GitHub Actions

Das Repo muss **öffentlich** sein. Dann sind die Standard-Runner kostenlos: 4 Kerne, 16 GB RAM, 6 h pro Job. Ein Chromium-Build dauert dort deutlich länger als 6 h. Deshalb baut `.github/workflows/build.yml` in einer **Kette von bis zu 12 Stufen** (`build-stage.yml`):

1. Jede Stufe holt die Quellen, patcht und stellt `out/` aus dem Zustand der vorigen Stufe wieder her.
2. Ninja baut bis kurz vor dem Job-Limit und bricht dann sauber ab.
3. `out/` wird als Artefakt `state-<version>-<config>-<stufe>` gesichert, zstd-komprimiert in Teilen zu 3 GB und 7 Tage aufbewahrt.
4. Die nächste Stufe macht dort weiter. Damit Ninja nicht alles neu baut, normalisiert `scripts/ci-stage.sh` die Zeitstempel. Nur Dateien, deren Patch sich geändert hat, gelten als neu.

Erwartung: Der erste vollständige Build braucht etwa 1–1,5 Tage, also 5–8 Stufen. Spätere Builds setzen am letzten Zustand an (`resume: latest`). Bei unveränderter Chromium-Version sind sie dann deutlich schneller.

Der Build-Zustand ist öffentlich herunterladbar und enthält deshalb **keine Secrets**. Signiert wird ausschließlich im Job `publish` von `release.yml`.

### Test-Build

Actions › **Build** › Run workflow:
- `official`: aus (Standard). Dann wird ohne LTO und ohne Debug-Infos gebaut. Ein offizieller Build mit ThinLTO braucht mehr RAM, als Standard-Runner haben.
- `resume`: `latest` setzt am neuesten passenden Zustand an, `none` baut von vorn, eine Run-ID wählt einen bestimmten Lauf.

Die APK liegt als Artefakt `sechromium-test-<commit>-apk` am Lauf. Sie ist mit dem öffentlichen Debug-Key signiert und nur zum Testen gedacht.

Voraussetzung: Der Workflow muss im Default-Branch (`main`) liegen, sonst bietet GitHub „Run workflow“ nicht an.

### Release

`.github/workflows/release.yml` startet **nur** beim Push eines Tags `v*`:

```bash
git tag v158.0.8127.107-1 && git push origin v158.0.8127.107-1
```

Ablauf:
1. `check` prüft, ob die Signatur-Secrets gesetzt sind.
2. `build` ruft `build.yml` auf (Stufenkette, Version = Tag).
3. `publish` lädt die APK und signiert sie neu mit `scripts/sign-apk.sh` (apksigner, v2/v3). Danach prüft der Job die Signatur, schreibt `SHA256SUMS` und lädt beides in das GitHub-Release. Nur dieser Job hat Schreibrecht und Zugriff auf den Keystore.

### Secrets und Variablen

| Name | Art | Zweck |
|---|---|---|
| `SECHROMIUM_KEYSTORE_BASE64` | Secret | Release-Keystore, `base64 -w0 release.keystore` |
| `SECHROMIUM_KEYSTORE_PASSWORD` | Secret | Keystore-Passwort |
| `SECHROMIUM_KEY_PASSWORD` | Secret | Key-Passwort (optional, Default: Keystore-Passwort) |
| `SECHROMIUM_KEY_ALIAS` | Secret | Alias des Keys |
| `SECHROMIUM_CERT_SHA256` | Variable | Erwarteter SHA-256 des Signaturzertifikats (empfohlen) |
| `SECHROMIUM_RELEASE_OFFICIAL` | Variable | `true`: Release als offizieller Build (nur mit großem Runner) |
| `SECHROMIUM_RUNNER` | Variable | Runner-Labels als JSON, Default `"ubuntu-latest"` |
| `SECHROMIUM_STAGE_MINUTES` | Variable | Laufzeit pro Stufe, Default 350 |
| `SECHROMIUM_WORK_DIR` | Variable | Nur self-hosted: persistentes Arbeitsverzeichnis |
| `SECHROMIUM_INSTALL_BUILD_DEPS` | Variable | Nur self-hosted: `1` installiert Systempakete (sudo) |

Self-hosted Runner mit mindestens 16 Kernen, 32 GB RAM und 300 GB SSD bauen in einer Stufe durch. Für ein öffentliches Repo sind sie aber riskant: Fremd-PRs könnten Code darauf ausführen.

Keystore erzeugen (einmalig, **sicher aufbewahren**). Ohne denselben Key sind keine Updates über die installierte App möglich:

```bash
keytool -genkeypair -v -keystore release.keystore -alias sechromium -keyalg RSA -keysize 4096 -validity 10000
```

## Installation

APK aus dem GitHub-Release laden und mit `SHA256SUMS` vergleichen. Auf dem Gerät „Installation aus unbekannten Quellen“ für den Browser bzw. Dateimanager erlauben und dann die APK öffnen. Paketname: `org.sechromium.browser`, nur arm64-v8a.
