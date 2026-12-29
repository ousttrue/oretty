# 配色の出どころとライセンス

値は `src/app/schemes.zig` にある。取り込んだのは色の値だけで、コードは使っていない。2026-12-29 に次のコミットから取った。

集まり: <https://github.com/mbadolato/iTerm2-Color-Schemes> の `76947939522a9f595f907b032e9afc0f9ccdd3d1`、`ghostty/` のファイル。
集まり自体は MIT（`licenses/iterm2-color-schemes.txt`）で、各配色の権利は作者にある。

| 名前 | 元のファイル | 作者の公開元 | ライセンス | 文（`licenses/`） |
|---|---|---|---|---|
| `catppuccin-mocha` `catppuccin-latte` | Catppuccin Mocha、Catppuccin Latte | catppuccin/palette | MIT | `catppuccin.txt` |
| `dracula` | 公開元の `dracula` `b0e64590` | dracula/ghostty | MIT | `dracula.txt` |
| `everforest-dark` | Everforest Dark Hard | icewind/everforest.iterm2、sainnhe/everforest | MIT | `everforest-iterm2.txt`、`everforest.txt` |
| `gruvbox-dark` `gruvbox-light` | Gruvbox Dark、Gruvbox Light | morhetz/gruvbox | MIT | 下 |
| `kanagawa-wave` | Kanagawa Wave | rebelot/kanagawa.nvim | MIT | `kanagawa.txt` |
| `nord` | Nord | nordtheme/iterm2 | Apache 2.0 | `nord.txt` |
| `one-half-dark` `one-half-light` | One Half Dark、One Half Light | sonph/onehalf | MIT | `one-half.txt` |
| `rose-pine` `rose-pine-dawn` | Rose Pine、Rose Pine Dawn | rose-pine/ghostty | MIT | `rose-pine.txt` |
| `solarized-dark` `solarized-light` | 公開元の `xresources/solarized` `62f656a0` | altercation/solarized | MIT | `solarized.txt` |
| `tokyonight-night` | TokyoNight Night | folke/tokyonight.nvim | Apache 2.0 | `tokyonight.txt` |

gruvbox は Pavel Pertsev の作。公開元に LICENSE はなく、`package.json` に MIT、README に MIT/X11 とある。許諾の文はほかの MIT と同じ。

## 元から変えた所

- 選択の背景: 文字との明るさの差が小さいもの（コントラスト比 3.5 未満）は、文字の色を 25% 混ぜた背景にした。
  oretty は選んだ文字の色を変えないため。`catppuccin-mocha` `catppuccin-latte` `gruvbox-light` `kanagawa-wave` `nord`。
- 検索の背景: 元にはないので、黄（3番）を背景に混ぜて作った。
- `solarized-dark` の 8 番: 元は背景と同じ色で読めないので、Solarized の base01（`#586e75`）にした。
- カーソルの色は使わない。
