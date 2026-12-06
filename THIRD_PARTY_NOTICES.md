# Third-party notices

Sechromium's own patches and scripts are licensed under the BSD 3-Clause
License (see [LICENSE](LICENSE)). Chromium and ungoogled-chromium are
licensed under their own terms. The notices of Chromium, ungoogled-chromium
and their third-party components are shown in the app's settings under
About > Legal information > Open source licenses (`chrome://credits`).

## Filter lists of the built-in ad blocker

This repository contains no filter list data. During the build,
`scripts/build-filterlists.sh` downloads the lists named in
[filters/lists.txt](filters/lists.txt), converts them into Chromium's
subresource filter ruleset and compiles the result into the APK. The
ruleset is therefore a modified version of these lists:

| List | Authors | License |
|---|---|---|
| EasyList, EasyPrivacy | The EasyList authors (<https://easylist.to/>) | GPL-3.0-or-later or CC BY-SA 3.0 Unported or later, at your option ([licence](https://easylist.to/pages/licence.html)) |
| uBlock filters, Privacy, Badware risks, Resource abuse, Unbreak, Quick fixes | The uBlock Origin uAssets contributors (<https://github.com/uBlockOrigin/uAssets>) | GPL-3.0 ([LICENSE](https://github.com/uBlockOrigin/uAssets/blob/master/LICENSE)) |
| Peter Lowe's Ad and tracking server list | Peter Lowe (<https://pgl.yoyo.org/adservers/>) | No license text is published for this list; it is credited to its author |

How the notices are shipped:

- `chrome://credits` in the app lists each of these lists with its
  authors, its source URLs, a modification notice with the conversion date
  and ruleset version, and the full license texts
  ([GPL-3.0](filters/licenses/GPL-3.0.txt),
  [CC BY-SA 3.0](filters/licenses/CC-BY-SA-3.0.txt)).
- Every release carries `Sechromium-<version>-filterlists-source.tar.xz`
  next to the APK. It contains the unmodified lists exactly as downloaded
  for that build, the conversion scripts, the converted filter list and the
  notices with the license texts.
- The conversion only keeps the network rules that Chromium's subresource
  filter can enforce; cosmetic, scriptlet, redirect and other unsupported
  rules are removed (see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)).
- A list from a source for which `scripts/build-filterlists.sh` has no
  notice cannot be added: the build fails.

This file describes what is shipped and where; it is not legal advice.
