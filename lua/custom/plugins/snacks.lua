-- Snacks (replaces Telescope)
-- Picker(Telescope) + Smooth Scroll
-- Yes it was vibecoded sory, I liked the telescope config but prefered snack pick so just asked that.
-- Hate to say that because ironnically would be faster just to do myself, AI cant even do that.

---@module 'lazy'
---@type LazySpec
return {
  'folke/snacks.nvim',
  lazy = false,
  priority = 1000,
  ---@diagnostic disable-next-line:undefined-doc-name
  ---@type snacks.Config
  opts = {
    -- Picker (fuzzy finder)
    picker = {
      ui_select = true,
    },

    -- Floating vim.ui.input. Needed by opencode.nvim's Ask; snacks only
    -- auto-enables modules that are listed here.
    input = {
      enabled = true,
    },

    -- SUPER COOL Smooth scroll
    scroll = {
      enabled = true,
      spooky = false,
    },

    statuscolumn = {
      enabled = true,
      folds = { open = true },
    },
  },

  keys = {
    { '<leader>sh', function() Snacks.picker.help() end, desc = '[S]earch [H]elp' },
    { '<leader>sk', function() Snacks.picker.keymaps() end, desc = '[S]earch [K]eymaps' },
    { '<leader>sf', function() Snacks.picker.files() end, desc = '[S]earch [F]iles' },
    { '<leader>ss', function() Snacks.picker.pickers() end, desc = '[S]earch and [S]elect Picker' },
    { '<leader>sw', function() Snacks.picker.pick 'grep_word' end, desc = '[S]earch current [W]ord' },
    { '<leader>sg', function() Snacks.picker.grep { live = true } end, desc = '[S]earch by [G]rep' },
    { '<leader>sd', function() Snacks.picker.diagnostics() end, desc = '[S]earch [D]iagnostics' },
    { '<leader>sr', function() Snacks.picker.resume() end, desc = '[S]earch [R]esume' },
    { '<leader>s.', function() Snacks.picker.recent() end, desc = '[S]earch Recent Files ("." for repeat)' },
    { '<leader>sc', function() Snacks.picker.commands() end, desc = '[S]earch [C]ommands' },
    { '<leader><leader>', function() Snacks.picker.buffers() end, desc = '[ ] Find existing buffers' },
    { '<leader>/', function() Snacks.picker.lines() end, desc = '[/] Fuzzily search in current buffer' },
    { '<leader>s/', function() Snacks.picker.grep_buffers() end, desc = '[S]earch [/] in Open Files' },
    { '<leader>sn', function() Snacks.picker.files { cwd = vim.fn.stdpath 'config' } end, desc = '[S]earch [N]eovim files' },
  },
}
