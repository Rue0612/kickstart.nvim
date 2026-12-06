-- LSP: servers, Mason installation and every buffer-local LSP keymap.
-- All `gr*` maps live here on purpose, so there is a single place to look.

---@module 'lazy'
---@type LazySpec
return {
  -- Main LSP Configuration
  'neovim/nvim-lspconfig',
  dependencies = {
    -- Automatically install LSPs and related tools to stdpath for Neovim
    -- Mason must be loaded before its dependents so we need to set it up here.
    -- NOTE: `opts = {}` is the same as calling `require('mason').setup({})`
    {
      'mason-org/mason.nvim',
      ---@module 'mason.settings'
      ---@type MasonSettings
      ---@diagnostic disable-next-line: missing-fields
      opts = {},
    },
    -- Maps LSP server names between nvim-lspconfig and Mason package names.
    'mason-org/mason-lspconfig.nvim',
    'WhoIsSethDaniel/mason-tool-installer.nvim',

    -- Useful status updates for LSP.
    {
      'j-hui/fidget.nvim',
      opts = {
        notification = {
          window = {
            border = 'rounded',
            winblend = 0,
            -- So fidget has this strange bug that when you have an transparent terminal it shows a black thingy when this is set to bigger than 0. Yes, I would preffer to be able to read text behind it, but the black thing is worse in my eyes
          },
        },
      },
    },
  },
  config = function()
    -- Resolved at call time so this module does not depend on snacks being loaded first.
    local function snacks_picker() return require('snacks').picker end

    --  This function gets run when an LSP attaches to a particular buffer.
    --    That is to say, every time a new file is opened that is associated with
    --    an lsp (for example, opening `main.rs` is associated with `rust_analyzer`) this
    --    function will be executed to configure the current buffer
    vim.api.nvim_create_autocmd('LspAttach', {
      group = vim.api.nvim_create_augroup('kickstart-lsp-attach', { clear = true }),
      callback = function(event)
        -- In this case, we create a function that lets us more easily define mappings specific
        -- for LSP related items. It sets the mode, buffer and description for us each time.
        local map = function(keys, func, desc, mode)
          mode = mode or 'n'
          vim.keymap.set(mode, keys, func, { buffer = event.buf, desc = 'LSP: ' .. desc })
        end

        -- Rename the variable under your cursor.
        --  Most Language Servers support renaming across files, etc.
        map('grn', vim.lsp.buf.rename, '[R]e[n]ame')

        -- Execute a code action, usually your cursor needs to be on top of an error
        -- or a suggestion from your LSP for this to activate.
        map('gra', vim.lsp.buf.code_action, '[G]oto Code [A]ction', { 'n', 'x' })

        -- WARN: This is not Goto Definition, this is Goto Declaration.
        --  For example, in C this would take you to the header.
        map('grD', vim.lsp.buf.declaration, '[G]oto [D]eclaration')

        -- Picker-based navigation.
        map('grr', function() snacks_picker().lsp_references() end, '[G]oto [R]eferences')
        map('gri', function() snacks_picker().lsp_implementations() end, '[G]oto [I]mplementation')
        map('grd', function() snacks_picker().lsp_definitions() end, '[G]oto [D]efinition')
        map('grt', function() snacks_picker().lsp_type_definitions() end, '[G]oto [T]ype Definition')
        map('gO', function() snacks_picker().lsp_symbols() end, 'Open Document Symbols')
        map('gW', function() snacks_picker().lsp_workspace_symbols() end, 'Open Workspace Symbols')

        -- The following two autocommands are used to highlight references of the
        -- word under your cursor when your cursor rests there for a little while.
        --    See `:help CursorHold` for information about when this is executed
        --
        -- When you move your cursor, the highlights will be cleared (the second autocommand).
        local client = vim.lsp.get_client_by_id(event.data.client_id)
        if client and client:supports_method('textDocument/documentHighlight', event.buf) then
          local highlight_augroup = vim.api.nvim_create_augroup('kickstart-lsp-highlight', { clear = false })
          vim.api.nvim_create_autocmd({ 'CursorHold', 'CursorHoldI' }, {
            buffer = event.buf,
            group = highlight_augroup,
            callback = vim.lsp.buf.document_highlight,
          })

          vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
            buffer = event.buf,
            group = highlight_augroup,
            callback = vim.lsp.buf.clear_references,
          })

          vim.api.nvim_create_autocmd('LspDetach', {
            group = vim.api.nvim_create_augroup('kickstart-lsp-detach', { clear = true }),
            callback = function(event2)
              vim.lsp.buf.clear_references()
              vim.api.nvim_clear_autocmds { group = 'kickstart-lsp-highlight', buffer = event2.buf }
            end,
          })
        end

        -- The following code creates a keymap to toggle inlay hints in your
        -- code, if the language server you are using supports them
        --
        -- This may be unwanted, since they displace some of your code
        if client and client:supports_method('textDocument/inlayHint', event.buf) then
          map('<leader>uh', function() vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled { bufnr = event.buf }) end, 'Toggle Inlay [H]ints')
        end
      end,
    })

    -- Enable the following language servers
    --  See `:help lsp-config` for information about keys and how to configure
    --
    -- NOTE: rust_analyzer is deliberately absent: rustaceanvim configures it
    -- (see lua/custom/plugins/rust.lua). Setting it up here would conflict.
    ---@type table<string, vim.lsp.Config>
    local servers = {
      clangd = {},
      -- gopls = {},
      -- pyright = {},

      -- Also the JSON formatter: conform.nvim falls back to LSP formatting,
      -- so `<leader>f` and format-on-save work for json/jsonc without jq/prettier.
      jsonls = {},

      -- Also the TOML formatter, same LSP fallback trick: `<leader>f` and
      -- format-on-save work for toml without adding a conform formatter.
      taplo = {},

      -- Special Lua Config, as recommended by neovim help docs
      lua_ls = {
        on_init = function(client)
          if client.workspace_folders then
            local path = client.workspace_folders[1].name
            if path ~= vim.fn.stdpath 'config' and (vim.uv.fs_stat(path .. '/.luarc.json') or vim.uv.fs_stat(path .. '/.luarc.jsonc')) then return end
          end

          client.config.settings.Lua = vim.tbl_deep_extend('force', client.config.settings.Lua, {
            runtime = {
              version = 'LuaJIT',
              path = { 'lua/?.lua', 'lua/?/init.lua' },
            },
            workspace = {
              checkThirdParty = false,
              -- NOTE: this is a lot slower and will cause issues when working on your own configuration.
              --  See https://github.com/neovim/nvim-lspconfig/issues/3189
              library = vim.tbl_extend('force', vim.api.nvim_get_runtime_file('', true), {
                '${3rd}/luv/library',
                '${3rd}/busted/library',
              }),
            },
          })
        end,
        settings = {
          Lua = {},
        },
      },
    }

    -- Ensure the servers and tools above are installed
    --
    -- To check the current status of installed tools and/or manually install
    -- other tools, you can run
    --    :Mason
    --
    -- You can press `g?` for help in this menu.
    --
    -- NOTE: formatters and linters are not LSP servers, so they are added here
    -- instead of to the `servers` table above.
    -- mason-tool-installer wants Mason package names, which differ from some
    -- lspconfig server names (jsonls -> json-lsp, lua_ls -> lua-language-server).
    local mason_names = { jsonls = 'json-lsp', lua_ls = 'lua-language-server' }
    local ensure_installed = {}
    for name in pairs(servers) do
      ensure_installed[#ensure_installed + 1] = mason_names[name] or name
    end
    vim.list_extend(ensure_installed, {
      'stylua', -- Lua formatter, used by conform.nvim
      'markdownlint', -- Markdown linter, used by nvim-lint
    })

    require('mason-tool-installer').setup { ensure_installed = ensure_installed }

    for name, server in pairs(servers) do
      vim.lsp.config(name, server)
      vim.lsp.enable(name)
    end
  end,
}
