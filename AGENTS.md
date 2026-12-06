# AGENTS.md

Personal Neovim config (a kickstart.nvim fork). No build or dev server: verify by opening Neovim
(`:checkhealth`, `:Lazy`, `:ConformInfo`, `:Mason`), with `nvim --headless +qa`, or with
`nvim --headless -l tests/foldtext_check.lua` and `nvim --headless -l tests/fold_summary_check.lua`
for the fold text.

## Layout

- `init.lua`: options, basic keymaps, lazy.nvim bootstrap and `require('lazy').setup`, which loads
  the specs in `lua/custom/plugins/` and the ones required from `lua/kickstart/plugins/`.
- `lua/custom/plugins/*.lua`: own plugin specs, auto-imported by `{ import = 'custom.plugins' }`; a
  new file needs no registration. Each returns a `LazySpec` (`---@module 'lazy'`).
- `lua/custom/foldtext.lua`: 'foldtext' implementation, called from `init.lua`.
- `tests/foldtext_check.lua`: headless checks for the fold summary through the foldexpr; run it from
  the config directory, it needs the `rust`, `lua` and `json` tree-sitter parsers.
- `tests/fold_summary_check.lua`: table-driven unit checks for `fold_summary` (exposed on the module
  for this), including multi-line signatures, `};` suffixes and a closer followed by a comment; needs
  no parser.
- `lua/kickstart/plugins/*.lua`: kickstart leftovers, loaded only by an explicit
  `require 'kickstart.plugins.<name>'`. `gitsigns.lua` is loaded: it adds the `h*` hunk keymaps on
  top of the base gitsigns spec (signs) in `init.lua`; lazy.nvim merges both `opts`.
- `lazy-lock.json` is tracked; update with `:Lazy update`, never by hand.

## Folding

- Tree-sitter folds are enabled per buffer in `lua/custom/plugins/treesitter.lua`
  (`foldmethod=expr`, `foldexpr`); `foldlevel=99` starts with everything open.
- 'foldtext' returns a chunk list (Neovim 0.10+), so the first line keeps its tree-sitter colors and
  only the `{...}` summary uses `Comment`; a plain string would draw the whole line with one group.
- `syntax_chunks()` reads the highlighter itself (`@capture.lang`, `metadata.priority`, conceal,
  injections) and the LSP tokens from the semantic-token cache, because the token extmarks are skipped
  on folded lines. `collect_captures` and `collect_tokens` only produce intervals; `sweep` turns them
  into chunks.
- The LSP token list is reached through `vim.lsp.semantic_tokens.__STHighlighter`, which upstream marks
  private: `get_at_pos()` answers for a single column, so scanning a fold's first line would cost one
  lookup per column. `tokens_covering_by_probe()` keeps the public-API fallback if that field goes away.
- A chunk cannot stack groups, so each segment merges the groups active over it by priority (tree-sitter
  100, semantic token 125/126/127) into a cached `FoldTextN` group. Merging instead of replacing keeps
  attributes the upper group leaves unset (e.g. the tree-sitter color under an empty `@lsp.type.*`).
  `hi clear` wipes those groups, so they are recreated on `ColorScheme`.
- The trailing opener of the first line moves into the summary and out of the text, so `fn login(` +
  `}` reads `fn login(...){...}`, all in `Comment`. The closer comes from the first line's opener, not
  from `v:foldend` (a tree-sitter fold may end on a body line with no punctuation); multi-line
  signatures get `(...){...}`. Keep this behavior.
- `fold_text` memoizes chunks per buffer and fold range in `fold_text_cache`, because 'foldtext' runs on
  every redraw. The shortcut is 'changedtick'; on a changed tick the entry is only rebuilt when the
  first or last line differs, since those are the only lines the fold text reads, so typing inside a
  fold costs two `nvim_buf_get_lines` instead of a full parse. The cache is cleared on `ColorScheme`,
  per buffer on `BufWipeout`, and reset past `MAX_CACHED_FOLDS` because fold ranges shift as lines are
  edited.
- `LspTokenUpdate` fires once per drawn token, so the cache keeps `by_row` (fold key per first line) and
  drops only the folds whose first line the token covers; scanning every fold per token was O(folds ×
  tokens).
- No fold plugin: `<leader>z` is `za`, `<leader>Z`/`<leader>O` are `zM`/`zR`.

## OpenCode

- `lua/custom/plugins/opencode.lua` wraps `nickjvandyke/opencode.nvim`. It is `lazy = false` because
  it reacts to server events (buffer reloads, permission requests), not just keymaps.
- `main` targets OpenCode v2; pin `version = '*'` only if the machine still runs OpenCode v1.
- Ask/select use snacks.input/picker. The server starts in an external Alacritty window (the same
  helper backs `<leader>ot`), in Neovim's cwd so the session matches the directory sent with every
  request. Ask completion comes from blink's default `lsp` source, so no `per_filetype` entry is needed.
- `<leader>oa` ask, `<leader>os` select, `<leader>ot` open OpenCode in an external terminal; `go`
  (normal/visual) and `goo` send the range/line as context.
- Edit-diff previews are overridden in `opencode.lua`: it applies the patch asynchronously with the
  `patch` binary (`vim.system`, 5s timeout) and shows the whole proposed file (read-only) in a single
  buffer, with mini.diff (bundled with mini.nvim) highlighting the changes inline, instead of
  upstream's two-pane `:vert diffpatch`.
  Upstream declined a custom diff provider (issue #224), so `opencode.lua` replaces the `diff` field of
  the `opencode.events.permissions.edits` module; `preview` is left intact because the generic
  permission handler uses it to defer. The buffer is a `nofile` scratch highlighted via
  `vim.treesitter.start` directly (not `filetype`, which would trigger rustaceanvim's auto-attach on
  the unnamed buffer). mini.diff is scoped to these preview buffers (its mappings are blanked
  globally). Replies are sent by `opencode.lua` itself rather than `server:permit`, so a reject can
  carry feedback: `a` accept (`once`), `r` reject, `c` reject with a suggestion typed via
  `vim.ui.input` (the reply API takes `{ decision, message }` and the message reaches the model), `q`
  closes, `]c`/`[c` navigate. A `winbar` legend shows the keys, and the cursor opens on the first
  change. Falls back to a read-only raw patch when `patch` cannot apply the diff.
- Non-edit permission requests (shell, webfetch, ...) are handled by `opencode.lua` too, overriding
  `opencode.events.permissions.request`: a custom floating dialog (`show_request`) shows the full
  request as a `Title` header (`󰚩 OpenCode wants to <action>`) plus bulleted resources highlighted
  fully with `nvim_buf_add_highlight` (`String`) and word-wrapped to `vim.o.columns * 0.6`. To avoid
  repeating "OpenCode", neither the dialog border nor the picker has a title. A snacks picker offers
  Accept /
  Accept always / Reject plus a dynamic `Reject with comment: <typed text>` entry. The picker uses the
  `select` preset with its size overridden via the **nested** `layout.layout` (a top-level `height`/
  `row` is ignored once a preset is resolved); it gets the dialog's width/column and sits right below
  it, and the dialog + picker are centered together as one block. Replies via `respond`, deferred with
  `vim.schedule`.
- Comment prompts (and the edit `c`) use `prompt_text` in `opencode.lua`: it is the snacks input with
  `expand = false` (the default `expand` grows the width past the screen for long text) plus a height
  that grows as the text wraps (measured exactly with `nvim_win_text_height`). It is assigned to
  `vim.ui.input` (re-asserted on `UIEnter`, since snacks sets its input then), so the plugin's Ask gets
  the same fixed-width, vertically-growing input.
- Permission scope is per project: several projects can share one OpenCode daemon, so `opencode.lua`
  ignores requests whose session does not belong to Neovim's cwd (and edits whose file is outside it),
  and skips requests that are already replied (`is_pending`). `is_our_session` caches the sessions it
  has seen in this project (a session never changes directory), so a daemon event no longer costs a
  session list request, and `edits.diff` runs the session and pending checks concurrently. The same
  `with_our_session` filter gates the `permission.replied` and `session.status` User events, so another
  project's events do not close the dialog or trigger a `checktime` sweep. Edit previews are tracked
  per request id (`edit_previews`, as `{ buf, win, resolve }`) and closed on `permission.replied`,
  settling the deferred reply with nil so the plugin handler completes instead of staying pending;
  concurrent edits close correctly.
  `server:permit` is patched to ignore a nil decision, because the plugin's generic handler replies
  unconditionally after `request()` resolves and would otherwise POST `{}` (400 "Missing key decision").
- The permission dialog is stateful (`permission_ui`, one `PermissionUi` per shown request): the
  picker and dialog are closed together, a reply only settles the request it belongs to, and a newer
  request dismisses the older one (resolving it with nil so no stale decision is sent; it stays
  answerable from the TUI). Resources are wrapped by display width, never splitting a multibyte
  character (`bytes_for_width`).
- OpenCode v2 can miss file events for agent tool writes, so `opencode.lua` runs `checktime` after
  `permission.replied` (500 ms) and on `session.status` idle. `autoread` is set explicitly.

## Gotchas

- Never add `rust_analyzer` to `lsp.lua`: `rustaceanvim` (`rust.lua`) owns the client.
- Mason installs servers/tools from `ensure_installed` in `lsp.lua`; a server in the `servers` table is
  also enabled via `vim.lsp.config`/`vim.lsp.enable` (Neovim >= 0.11).
- Keep fidget `winblend = 0`; higher values draw a black box in a transparent terminal.
- Absolute line numbers are intentional; do not re-enable `relativenumber`.
- LSP `gr*` keymaps are buffer-local on `LspAttach` in `lsp.lua`, not in `init.lua`.
- Known upstream bug, not config: `vim.diagnostic.handlers.underline` does not bound-check
  `diagnostic.lnum` before `nvim_buf_get_lines`, so stale cached diagnostics (e.g. after
  `rustaceanvim` calls `bufload` to apply a text edit, which fires `BufRead`) raise
  `Index out of bounds`. The signs and virtual_text handlers do check. Still unguarded on master.
- `snacks.nvim` only auto-enables modules listed in its `opts`; e.g. `opencode.nvim` Ask
  falls back to the cmdline `vim.ui.input` without `input = { enabled = true }`.
- `<leader>tt` opens external Alacritty in the file's directory; `<leader>t.` and `<leader>ts` open
  the integrated terminal.

## Formatting

- conform.nvim on save: lua → stylua, rust → rustfmt, LSP fallback; C/C++ disabled on purpose.
- JSON/JSONC are formatted by `jsonls` through `lsp_format = 'fallback'`; do not add jq/prettier.
- Follow `.stylua.toml` (160 cols, single quotes, no call parens); run `stylua .` before committing.
  The stylua workflow only runs on the upstream kickstart repo, so CI will not check this fork.

## Conventions

- Leader is `<space>`; Colemak keyboard, splits on `Ctrl+arrows`.
- English for code, comments, keymap descriptions, commits and docs.
- `README.md` is upstream kickstart boilerplate; trust this file instead.
