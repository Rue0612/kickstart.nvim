-- Rust: rustaceanvim owns the rust-analyzer client, DAP and test running.
-- Do NOT also configure `rust_analyzer` in lsp.lua, it would conflict.
-- https://github.com/mrcjkb/rustaceanvim

---@module 'lazy'
---@type LazySpec
return {
  'mrcjkb/rustaceanvim',
  -- To avoid being surprised by breaking changes, pin to a major version
  version = '^9',
  -- This plugin implements proper lazy-loading itself (see :h lua-plugin-lazy),
  -- so lazy.nvim must not lazy-load it.
  lazy = false,
}
