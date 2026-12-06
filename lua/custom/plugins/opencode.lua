-- OpenCode integration: editor context, prompts, server events and edit review.
-- https://github.com/nickjvandyke/opencode.nvim
--
-- `main` targets OpenCode v2 (the current daemon API). If this machine still
-- runs OpenCode v1, pin the latest stable release instead: version = '*'.

---@module 'lazy'
---@type LazySpec
return {
  'nickjvandyke/opencode.nvim',
  -- Must load at startup: it listens for server events (buffer reloads,
  -- permission requests) instead of waiting for the first command.
  lazy = false,
  config = function()
    local opencode_cmd = 'opencode'

    -- OpenCode runs in its own Alacritty window instead of a Neovim terminal, so
    -- it keeps its own window/tab and is closed independently of the editor.
    -- OpenCode resolves sessions per directory, so start it in Neovim's cwd to
    -- match the directory sent with every server request.
    local function open_external_terminal()
      local job = vim.fn.jobstart({ 'alacritty', '--working-directory=' .. vim.fn.getcwd(), '-e', opencode_cmd }, { detach = true })
      if job <= 0 then vim.notify('alacritty: could not open OpenCode', vim.log.levels.WARN) end
    end

    ---@type opencode.Opts
    vim.g.opencode_opts = {
      server = {
        -- Start OpenCode in an external terminal when no daemon is running.
        start = open_external_terminal,
      },
    }

    -- `:checktime` only reloads buffers when 'autoread' is set. The plugin sets
    -- it lazily on first use; set it now so edits reload from the first turn.
    vim.o.autoread = true

    -- An OpenCode daemon can serve several projects, so the event stream also
    -- carries sessions from other directories. Compare the event's session with
    -- the sessions of Neovim's cwd before acting on it.
    local function is_our_session(session_id, cb)
      local server = require('opencode.server').connected
      if not server then return cb(false) end
      local path = '/api/session?directory=' .. vim.uri_encode(vim.fn.getcwd()) .. '&order=desc'
      server
        :request(path, 'GET')
        :next(function(res)
          for _, session in ipairs((res and res.data) or {}) do
            if session.id == session_id then return cb(true) end
          end
          cb(false)
        end)
        :catch(function() cb(false) end)
    end

    ---Run `cb` only for events that belong to this project. Events without a
    ---session id keep the previous behavior.
    local function with_our_session(args, cb)
      local data = args.data and args.data.event and args.data.event.data
      local session_id = data and data.sessionID
      if not session_id then return cb() end
      is_our_session(session_id, function(ours)
        if ours then cb() end
      end)
    end

    -- OpenCode v2 does not reliably emit `file.edited` for agent tool writes, so
    -- the plugin's reload can miss them. Refresh from disk when the session goes
    -- idle and shortly after a permission reply. Modified buffers are skipped:
    -- checktime on them raises W11/W12 and waits for input instead of reloading.
    local reload_group = vim.api.nvim_create_augroup('custom-opencode-reload', { clear = true })
    local function checktime()
      vim.schedule(function()
        for _, buf in ipairs(vim.api.nvim_list_bufs()) do
          if
            vim.api.nvim_buf_is_loaded(buf)
            and vim.api.nvim_get_option_value('buftype', { buf = buf }) == ''
            and not vim.api.nvim_get_option_value('modified', { buf = buf })
            and vim.api.nvim_buf_get_name(buf) ~= ''
          then
            vim.api.nvim_buf_call(buf, function() vim.cmd 'silent! checktime' end)
          end
        end
      end)
    end
    vim.api.nvim_create_autocmd('User', {
      group = reload_group,
      pattern = 'OpencodeEvent:permission.replied',
      callback = function(args)
        with_our_session(args, function() vim.defer_fn(checktime, 500) end)
      end,
    })
    vim.api.nvim_create_autocmd('User', {
      group = reload_group,
      pattern = 'OpencodeEvent:session.status',
      callback = function(args)
        local status = args.data.event.data and args.data.event.data.status
        if status and status.type == 'idle' then with_our_session(args, checktime) end
      end,
    })

    -- Present an edit request as the whole proposed file in a single buffer, with
    -- the changes highlighted inline by mini.diff (bundled with mini.nvim). The
    -- code keeps its syntax colors via the target language's tree-sitter parser.
    -- Upstream declined a custom diff provider (issue #224), so override the
    -- module field the `OpencodeEdits` autocmd resolves at event time; `preview`
    -- is left intact because the generic permission handler uses it to defer.
    local MiniDiff = require 'mini.diff'
    local preview_before = {} -- [bufnr] = pre-edit reference lines

    MiniDiff.setup {
      -- Only attach to the buffers registered below; every other buffer is
      -- disabled, so mini.diff never duplicates gitsigns. Its mappings are all
      -- blanked here because mini.diff maps them globally and they error outside
      -- an enabled buffer; the preview buffer sets its own.
      source = {
        {
          name = 'opencode-preview',
          attach = function(buf) return preview_before[buf] ~= nil end,
          detach = function(buf) preview_before[buf] = nil end,
        },
      },
      view = { style = 'sign' },
      mappings = {
        apply = '',
        reset = '',
        textobject = '',
        goto_first = '',
        goto_prev = '',
        goto_next = '',
        goto_last = '',
      },
    }

    -- Apply a unified diff to `filepath` and pass the resulting lines to
    -- `on_done` (nil when it cannot be applied). Async so a large diff or a slow
    -- filesystem does not freeze the editor.
    local function apply_edit(filepath, diff, on_done)
      local original = vim.fn.filereadable(filepath) == 1 and filepath or '/dev/null'
      local patch_file, out_file = vim.fn.tempname(), vim.fn.tempname()
      if vim.fn.writefile(vim.split(diff, '\n', { plain = true }), patch_file) ~= 0 then return on_done(nil) end
      local ok = pcall(vim.system, { 'patch', '--silent', '--force', '-o', out_file, original, patch_file }, { timeout = 5000 }, function(res)
        -- The callback runs in a fast event context; API calls need `schedule`.
        vim.schedule(function()
          vim.fn.delete(patch_file)
          local after
          if res.code == 0 then
            local read_ok, lines = pcall(vim.fn.readfile, out_file)
            after = read_ok and lines or nil
          end
          vim.fn.delete(out_file)
          on_done(after)
        end)
      end)
      if not ok then
        vim.fn.delete(patch_file)
        vim.fn.delete(out_file)
        on_done(nil)
      end
    end

    local edits = require 'opencode.events.permissions.edits'
    local edit_previews = {} -- [request_id] = bufnr, one per concurrent edit request
    local replied = {} -- [request_id] = true once OpenCode reported a reply

    local function close_edit_preview(request_id)
      local buf = edit_previews[request_id]
      edit_previews[request_id] = nil
      if buf and vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
    end

    -- A floating dialog (no title) that shows the full permission request, so a
    -- long command is readable; the choices stay in the snacks picker.
    local request_buf, request_win = nil, nil
    local function close_request()
      if request_win and vim.api.nvim_win_is_valid(request_win) then vim.api.nvim_win_close(request_win, true) end
      request_win = nil
      if request_buf and vim.api.nvim_buf_is_valid(request_buf) then vim.api.nvim_buf_delete(request_buf, { force = true }) end
      request_buf = nil
    end
    -- Simple word wrap, hard-splitting words longer than the width.
    local function wrap(text, width)
      local lines = {}
      local function split_word(word)
        while vim.fn.strdisplaywidth(word) > width do
          lines[#lines + 1] = word:sub(1, width)
          word = word:sub(width + 1)
        end
        return word
      end
      for _, paragraph in ipairs(vim.split(text, '\n', { plain = true })) do
        local line = ''
        for word in paragraph:gmatch '%S+' do
          if line == '' then
            line = split_word(word)
          elseif vim.fn.strdisplaywidth(line) + 1 + vim.fn.strdisplaywidth(word) <= width then
            line = line .. ' ' .. word
          else
            lines[#lines + 1] = line
            line = split_word(word)
          end
        end
        lines[#lines + 1] = line
      end
      return lines
    end

    local request_ns = vim.api.nvim_create_namespace 'opencode-permission'

    -- Shows the full request in a snug, centered dialog (highlighted header and
    -- bulleted resources) and returns where the picker should go (same width and
    -- column) so the dialog + picker are centered together as one block.
    local function show_request(data)
      close_request()
      local width = math.min(math.max(math.floor(vim.o.columns * 0.6), 80), 100)
      local col = math.max(math.floor((vim.o.columns - width) / 2), 0)

      local lines = { ('󰚩 OpenCode wants to %s'):format(data.action or '?') }
      local hl = { { 1, 'Title' } }
      lines[#lines + 1] = ''
      for _, resource in ipairs(data.resources or {}) do
        for i, seg in ipairs(wrap(resource, width - 6)) do
          lines[#lines + 1] = (i == 1 and '  • ' or '    ') .. seg
          table.insert(hl, { #lines, 'String' })
        end
      end

      local dialog_height, picker_height, gap = #lines, 5, 1
      local top = math.max(math.floor((vim.o.lines - (dialog_height + gap + picker_height)) / 2), 0)
      request_buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_lines(request_buf, 0, -1, false, lines)
      request_win = vim.api.nvim_open_win(request_buf, false, {
        relative = 'editor',
        width = width,
        height = dialog_height,
        row = top,
        col = col,
        style = 'minimal',
        border = 'rounded',
        focusable = false,
      })
      for _, h in ipairs(hl) do
        vim.api.nvim_buf_add_highlight(request_buf, request_ns, h[2], h[1] - 1, 0, -1)
      end
      return { width = width, col = col, row = top + dialog_height + gap, height = picker_height }
    end

    -- Close the matching window when a request is replied elsewhere (the TUI or
    -- the other Neovim), so nothing stale is left open.
    vim.api.nvim_create_autocmd('User', {
      group = vim.api.nvim_create_augroup('custom-opencode-replied', { clear = true }),
      pattern = 'OpencodeEvent:permission.replied',
      callback = function(args)
        with_our_session(args, function()
          local request_id = args.data.event.data.requestID
          replied[request_id] = true
          -- Keep the flag long enough to swallow a late confirmation, then free it.
          vim.defer_fn(function() replied[request_id] = nil end, 600000)
          close_edit_preview(request_id)
          close_request()
        end)
      end,
    })

    -- Reply to OpenCode ourselves so a reject can carry feedback: the reply API
    -- takes `{ decision, message }`, but the plugin's `server:permit` only sends
    -- `decision`. Resolving the promise with nil tells the plugin autocmd not to
    -- reply a second time.
    local function respond(event, decision, message)
      local server = require('opencode.server').connected
      if not server then return end
      local path = ('/api/session/%s/permission/%s/reply'):format(event.data.sessionID, event.data.id)
      local body = { decision = decision }
      if message and message ~= '' then body.message = message end
      server:request(path, 'POST', body):catch(function(err)
        if err then vim.notify('OpenCode permission reply failed: ' .. err, vim.log.levels.ERROR) end
      end)
    end

    -- The plugin's generic permission handler replies unconditionally once its
    -- `request()` promise resolves, even with nil, which would POST `{}` and get a
    -- 400 ("Missing key decision"). We reply ourselves, so ignore a nil decision.
    local Server = require 'opencode.server'
    local permit = Server.permit
    Server.permit = function(self, session_id, request_id, decision)
      if decision == nil then return require('opencode.promise').resolve(nil) end
      return permit(self, session_id, request_id, decision)
    end

    -- A request can already be replied (TUI or the other Neovim) by the time we
    -- handle it; don't ask again for something no longer pending.
    local function is_pending(event, cb)
      local server = require('opencode.server').connected
      if not server then return cb(false) end
      local path = ('/api/session/%s/permission/%s'):format(event.data.sessionID, event.data.id)
      server:request(path, 'GET'):next(function(res) cb(res ~= nil and res.data ~= nil) end):catch(function() cb(false) end)
    end

    -- The snacks input, but with a fixed width and a height that grows as the text
    -- wraps, instead of scrolling off the right edge. Assigned to `vim.ui.input` so
    -- the plugin's Ask (which uses it) gets the same behavior.
    local function prompt_text(opts, on_confirm)
      if type(opts) == 'string' then opts = { prompt = opts } end
      opts = vim.deepcopy(opts or {})
      opts.expand = false
      local width = math.min(60, vim.o.columns - 4)
      opts.win = opts.win or {}
      opts.win.width = width
      opts.win.height = 1
      opts.win.wo = vim.tbl_deep_extend('force', opts.win.wo or {}, { wrap = true })
      local win = require('snacks.input').input(opts, on_confirm)
      local function resize()
        if not win:valid() then return end
        -- Exact wrapped height (accounts for the icon/statuscolumn) instead of
        -- estimating from the width, which was off by a line at the boundary.
        local rows
        local ok, h = pcall(vim.api.nvim_win_text_height, win.win, {})
        if ok and type(h) == 'table' and h.all then
          rows = h.all
        else
          local line = vim.api.nvim_buf_get_lines(win.buf, 0, 1, false)[1] or ''
          rows = math.ceil(vim.fn.strdisplaywidth(line) / math.max(width - 4, 1))
        end
        vim.api.nvim_win_set_config(win.win, { height = math.max(1, math.min(rows, 10)) })
      end
      win:on({ 'TextChangedI', 'TextChanged' }, resize, { buf = true })
      resize()
      return win
    end
    -- snacks sets `vim.ui.input` to its own input on `UIEnter`, which fires after
    -- this config, so re-assign ours once it has fired.
    local function use_prompt_text() vim.ui.input = prompt_text end
    use_prompt_text()
    if vim.v.vim_did_enter ~= 1 then vim.api.nvim_create_autocmd('UIEnter', { once = true, callback = use_prompt_text }) end

    -- `event` is the `permission.asked` one.
    local function reply_on(buf, event, resolve, reject)
      local function reply(decision, message)
        respond(event, decision, message)
        close_edit_preview(event.data.id)
        resolve(nil)
      end

      vim.wo.winbar =
        ' %#Title#󰚩 OpenCode%#Comment#  ·  %#Title#a%#Comment# accept  ·  %#Title#r%#Comment# reject  ·  %#Title#c%#Comment# reject with comment  ·  %#Title#q%#Comment# close '
      vim.keymap.set('n', ']c', function() MiniDiff.goto_hunk 'next' end, { buffer = buf, desc = 'Next OpenCode change' })
      vim.keymap.set('n', '[c', function() MiniDiff.goto_hunk 'prev' end, { buffer = buf, desc = 'Previous OpenCode change' })
      vim.keymap.set('n', 'a', function() reply 'once' end, { buffer = buf, desc = 'Accept OpenCode edit' })
      vim.keymap.set('n', 'r', function() reply 'reject' end, { buffer = buf, desc = 'Reject OpenCode edit' })
      vim.keymap.set('n', 'c', function()
        prompt_text('OpenCode: what should it do instead? ', function(input)
          if input == nil then return end
          reply('reject', input)
        end)
      end, { buffer = buf, desc = 'Reject OpenCode edit with a comment' })
      vim.keymap.set('n', 'q', function()
        close_edit_preview(event.data.id)
        reject()
      end, { buffer = buf, desc = 'Close OpenCode edit diff' })
    end

    -- Show the raw patch when it cannot be applied to the file.
    local function show_raw_patch(event, edit, resolve, reject)
      local patch_filepath = vim.fn.tempname() .. '.patch'
      if vim.fn.writefile(vim.split(edit.diff, '\n', { plain = true }), patch_filepath) ~= 0 then
        return reject 'Failed to write patch file to diff OpenCode edit request'
      end
      vim.cmd('tabnew ' .. vim.fn.fnameescape(patch_filepath))
      local buf = vim.api.nvim_get_current_buf()
      vim.bo[buf].filetype = 'diff'
      vim.bo[buf].bufhidden = 'wipe'
      vim.bo[buf].modifiable = false
      for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if line:sub(1, 2) == '@@' then
          vim.api.nvim_win_set_cursor(0, { i, 0 })
          vim.cmd 'normal! zz'
          break
        end
      end
      edit_previews[event.data.id] = buf
      reply_on(buf, event, resolve, reject)
    end

    edits.diff = function(event)
      local Promise = require 'opencode.promise'

      if event.type == 'permission.replied' then
        close_edit_preview(event.data.requestID)
        return Promise.resolve(nil)
      end

      local edit = edits.preview(event)
      if not edit then return Promise.resolve(nil) end

      -- Ignore edits for another project (its files live outside Neovim's cwd).
      local filepath = edit.filepath
      local cwd = vim.fs.normalize(vim.fn.getcwd())
      local abs = vim.fs.normalize(vim.fn.fnamemodify(filepath, ':p'))
      if abs ~= cwd and abs:sub(1, #cwd + 1) ~= cwd .. '/' then return Promise.resolve(nil) end

      return Promise.new(function(resolve, reject)
        is_our_session(event.data.sessionID, function(ours)
          if not ours then return resolve(nil) end
          is_pending(event, function(pending)
            if not pending then return resolve(nil) end

            apply_edit(filepath, edit.diff, function(after)
              -- The request may have been replied while the patch was running.
              if replied[event.data.id] then return resolve(nil) end
              if not after then return show_raw_patch(event, edit, resolve, reject) end

              local before = vim.fn.filereadable(filepath) == 1 and vim.fn.readfile(filepath) or {}

              vim.cmd 'tabnew'
              local buf = vim.api.nvim_get_current_buf()
              vim.bo[buf].buftype = 'nofile'
              vim.bo[buf].bufhidden = 'wipe'
              vim.bo[buf].swapfile = false
              vim.api.nvim_buf_set_lines(buf, 0, -1, false, after)
              -- Highlight via tree-sitter directly: setting 'filetype' here would fire
              -- rustaceanvim's auto-attach (and other LSP clients) on this unnamed buffer.
              local ft = vim.filetype.match { filename = filepath }
              local lang = ft and vim.treesitter.language.get_lang(ft)
              if lang and vim.treesitter.language.add(lang) then vim.treesitter.start(buf, lang) end
              vim.bo[buf].modified = false
              vim.bo[buf].modifiable = false

              preview_before[buf] = before
              MiniDiff.set_ref_text(buf, before)
              MiniDiff.toggle_overlay(buf)

              -- Open at the first change instead of the top of the file.
              local first = 1
              for i = 1, math.max(#before, #after) do
                if before[i] ~= after[i] then
                  first = i
                  break
                end
              end
              vim.api.nvim_win_set_cursor(0, { math.max(math.min(first, #after), 1), 0 })
              vim.cmd 'normal! zz'

              edit_previews[event.data.id] = buf
              reply_on(buf, event, resolve, reject)
            end)
          end)
        end)
      end)
    end

    -- Permission prompts for non-edit requests (shell, webfetch, ...): the full
    -- request goes in the `show_request` dialog and the choices in a snacks
    -- picker (`select` layout, anchored at the bottom so they don't overlap).
    require('opencode.events.permissions').request = function(event)
      local Promise = require 'opencode.promise'
      return Promise.new(function(resolve, reject)
        local data = event.data
        local function done(decision, message)
          if replied[event.data.id] then
            replied[event.data.id] = nil
            return resolve(nil)
          end
          respond(event, decision, message)
          resolve(nil)
        end

        -- Only for this project and only while the request is still pending.
        is_our_session(event.data.sessionID, function(ours)
          if not ours then return resolve(nil) end
          is_pending(event, function(pending)
            if not pending then return resolve(nil) end
            vim.schedule(function()
              local pos = show_request(data)
              local completed = false
              require('snacks.picker').pick {
                live = true,
                format = 'text',
                layout = { preset = 'select', layout = { width = pos.width, col = pos.col, row = pos.row, height = pos.height } },
                finder = function(_, ctx)
                  local query = vim.trim(ctx.filter.search)
                  local needle = query:lower()
                  local items = {}
                  for _, option in ipairs {
                    { text = 'Accept (once)', decision = 'once' },
                    { text = 'Accept always', decision = 'always' },
                    { text = 'Reject', decision = 'reject' },
                  } do
                    if needle == '' or option.text:lower():find(needle, 1, true) then items[#items + 1] = option end
                  end
                  if query ~= '' then items[#items + 1] = { text = ('Reject with comment: %s'):format(query), decision = 'reject', comment = query } end
                  return items
                end,
                confirm = function(picker, item)
                  completed = true
                  picker:close()
                  close_request()
                  if item then
                    done(item.decision, item.comment)
                  else
                    reject()
                  end
                end,
                on_close = function()
                  if completed then return end
                  completed = true
                  close_request()
                  reject()
                end,
              }
            end)
          end)
        end)
      end)
    end

    -- Keymaps live under <leader>o to keep <C-a>/<C-x> (count increment and
    -- decrement) and follow the leader-based layout used elsewhere.
    vim.keymap.set({ 'n', 'x' }, '<leader>oa', function() require('opencode').ask '@this: ' end, { desc = '[O]pencode [A]sk' })
    vim.keymap.set({ 'n', 'x' }, '<leader>os', function() require('opencode').select() end, { desc = '[O]pencode [S]elect' })
    vim.keymap.set({ 'n' }, '<leader>ot', open_external_terminal, { desc = '[O]pencode in external [T]erminal' })

    -- `go` wraps Prompt as an operator so it accepts ranges and dot-repeats.
    vim.keymap.set({ 'n', 'x' }, 'go', function() return require('opencode').operator '@this' end, { desc = 'Send range to OpenCode', expr = true })
    vim.keymap.set('n', 'goo', function() return require('opencode').operator '@this' .. '_' end, { desc = 'Send line to OpenCode', expr = true })
  end,
}
