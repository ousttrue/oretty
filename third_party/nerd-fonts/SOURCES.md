# Symbols Nerd Font Mono 3.5.1 の出典

`SymbolsNerdFontMono-Regular.ttf` は https://github.com/ryanoasis/nerd-fonts の v3.5.1 の配布物をそのまま入れたもの。
SHA-256 は `../AUDIT.md` にある。ライセンス文は同じタグの `src/glyphs/` から取った。そこにないもの（※）は、2026-12-29 に各出典から取った。

| アイコン集 | 出典 | 版 | ライセンス | 文 |
|---|---|---|---|---|
| Codicons | https://github.com/microsoft/vscode-codicons | 0.0.45 | CC BY 4.0 | `licenses/codicons-LICENSE.txt` |
| Devicons | https://github.com/devicons/devicon | 2.17.0 | MIT | `licenses/devicons-LICENSE` ※（タグ v2.17.0） |
| Devicons（分岐前） | https://github.com/vorillaz/devicons | 1.8.0 の後 | MIT | 出典にライセンス文がない。下を参照 |
| extraglyphs | https://github.com/source-foundry/Hack | - | MIT、Bitstream Vera | `licenses/hack-LICENSE.md` ※ |
| Font Awesome | https://github.com/FortAwesome/Font-Awesome | 6.5.1 | CC BY 4.0 | `licenses/font-awesome-LICENSE.txt` |
| Font Awesome Extension | https://github.com/AndreLZGava/font-awesome-extension | 0.0.3 | MIT | `licenses/font-awesome-extension-LICENCE` ※ |
| Font Logos | https://github.com/lukas-w/font-logos | 1.3.0 | Unlicense | 表示の義務なし |
| Material Design | https://github.com/Templarian/MaterialDesign-Font | 2022-10-06 | Apache 2.0 | `licenses/materialdesign-LICENSE`、全文は `licenses/apache-2.0.txt` ※（apache.org） |
| Octicons | https://github.com/primer/octicons | 18.3.0 | MIT | `licenses/octicons-LICENSE` |
| Seti | https://github.com/jesseweed/seti-ui | 0.8.1 | MIT | `licenses/seti-ui-LICENSE.md` ※ |
| Pomicons | https://github.com/gabrielelana/pomicons | 1.001 | OFL 1.1 | `licenses/pomicons-LICENSE` |
| Powerline Extra | https://github.com/ryanoasis/powerline-extra-symbols | 1.200 | MIT | `licenses/powerline-extra-LICENSE` |
| Powerline Symbols | https://github.com/powerline/powerline | 2013年ごろ | MIT | `licenses/powerline-symbols-LICENSE.txt` |
| Power Symbols IEC | https://github.com/jloughry/Unicode | 2015-02 | MIT | `licenses/power-symbols-iec-LICENSE.txt` ※ |
| Weather Icons | https://github.com/erikflowers/weather-icons | 2.0.10 | OFL 1.1 | `licenses/weather-icons-OFL.txt` |

版を書いていない※は、既定のブランチの最新から取った。

**Devicons（分岐前）**: 本家の表にはないが、`src/glyphs/devicons/vorillaz/` にある `git_branch` や `terminal` など十数個はここから来ている。
出典の README に「MIT」とあるだけで、著作権者の表示もライセンス文のファイルもない。文を補わず、この表で出典と条件を示す。

oretty を人に配るときは、この文書と `LICENSE`、`licenses/` を添えること。
