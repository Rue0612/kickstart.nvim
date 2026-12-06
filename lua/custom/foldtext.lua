-- 'foldtext' for tree-sitter folds.
--
-- A plain 'foldtext' string is drawn with a single highlight group, so the whole
-- fold loses its colors. Returning a chunk list (Neovim 0.10+) keeps the first
-- line's tree-sitter colors and gives the `{...}` summary the `Comment` group.
--
-- Semantic token extmarks are not applied to folded lines, so the LSP colors are
-- read from the token cache instead of from the extmarks.

local M = {}

local fold_pairs = { ['{'] = '}', ['('] = ')', ['['] = ']' }
local fold_openers = { ['}'] = '{', [')'] = '(', [']'] = '[' }

-- Highlight definitions merged from the stacked groups, keyed by the merged
-- attributes. Reset on `ColorScheme`, which runs `hi clear` and wipes the
-- generated `FoldTextN` groups.
local fold_highlights, fold_highlight_id = {}, 0

-- Computed fold text, keyed by buffer, fold range and 'changedtick'. 'foldtext'
-- is evaluated on every redraw, so without this each folded line re-runs the
-- tree-sitter query and the semantic-token lookup. Cleared on `ColorScheme`
-- (generated groups are wiped) and on `LspTokenUpdate` (tokens arrive async).
---@type table<integer, { tick: integer, folds: table<string, table[]> }>
local fold_text_cache = {}

---Suffix appended to the fold's first line. When the first line ends with an
---opener (`{`, `(` or `[`), the opener moves into the suffix so the whole
---`{...}` gets the suffix highlight. `drop` tells the caller to remove it from
---the first line.
---@param first string
---@param last string
---@return string summary
---@return boolean drop
local function fold_summary(first, last)
  first = first:gsub('%s+$', '')
  last = vim.trim(last)
  local closing = last:match '^[%]}%)%]]*' or ''
  local extra = last:match '^[%]}%)%]]*([%,;]*)' or ''
  local opener = first:match '([%({%[])$'
  local closer = opener and fold_pairs[opener] or ''

  -- The last line closes the first one: `use crate::{` + `};`.
  if opener and closing:sub(1, 1) == closer then return opener .. '...' .. closing .. extra, true end

  -- Signature and body brace on different lines: `fn login(...)` + `{ ... }`.
  if not opener and closing:sub(1, 1) == '}' and not first:match '}$' then return ' {...}' .. extra, false end

  -- Body brace inside the fold: `fn login(` reads `fn login(...){...}`.
  local out = (opener or '') .. '...' .. closer
  if closing ~= '' then
    local last_opener = fold_openers[closing:sub(1, 1)]
    if last_opener and last_opener ~= opener then out = out .. last_opener .. '...' .. closing:sub(1, 1) end
  end
  return out .. extra, opener ~= nil
end

---Resolve a highlight group to its effective attributes, following links.
---@param cache table<string, table|false>
---@param group string
---@return table|false
local function highlight_attrs(cache, group)
  local attrs = cache[group]
  if attrs == nil then
    local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = group, create = false, link = false })
    attrs = ok and hl or nil
    -- `@capture.lang` falls back to `@capture`; do it explicitly for groups
    -- that were never created (a token type only seen inside a fold).
    if not attrs or not next(attrs) then
      local parent = group:match '^(@.+)%.[^%.]+$'
      if parent then attrs = highlight_attrs(cache, parent) end
    end
    if attrs == nil then attrs = false end
    cache[group] = attrs
  end
  return attrs
end

---Merge stacked highlight groups into one group name, lowest priority first.
---A 'foldtext' chunk cannot stack groups the way extmarks do, and merging
---instead of replacing keeps attributes the upper group does not set.
---@param stack { group: string, priority: integer }[]
---@param cache table<string, table|false>
---@return string
local function merged_highlight(stack, cache)
  if #stack == 1 then return stack[1].group end

  local attrs = {}
  for _, layer in ipairs(stack) do
    local hl = highlight_attrs(cache, layer.group)
    if hl then
      for key, value in pairs(hl) do
        if key ~= 'default' then
          -- `nvim_get_hl()` may report NONE as -1, which `nvim_set_hl()` wants
          -- as the string 'NONE'.
          if type(value) == 'number' and value < 0 then value = 'NONE' end
          attrs[key] = value
        end
      end
    end
  end
  if not next(attrs) then return 'Folded' end

  local parts = {}
  for key, value in pairs(attrs) do
    parts[#parts + 1] = key .. '=' .. (type(value) == 'table' and vim.inspect(value) or tostring(value))
  end
  table.sort(parts)
  local key = table.concat(parts, ';')
  local name = fold_highlights[key]
  if not name then
    name = 'FoldText' .. tostring(fold_highlight_id + 1)
    if not pcall(vim.api.nvim_set_hl, 0, name, attrs) then
      -- Keep the base (tree-sitter) color if a group cannot be created.
      fold_highlights[key] = stack[1].group
      return stack[1].group
    end
    fold_highlight_id = fold_highlight_id + 1
    fold_highlights[key] = name
  end
  return name
end

---Highlight chunks of one line, taken from the tree-sitter highlighter and the
---LSP semantic tokens so the groups match what is normally displayed. Highest
---priority wins.
---@param bufnr integer
---@param row integer 0-based
---@param text string
---@return table[] chunks
local function syntax_chunks(bufnr, row, text)
  local plain = { { text, 'Folded' } }
  local highlighter = vim.treesitter.highlighter.active[bufnr]
  if not highlighter or text == '' then return plain end

  -- One interval per capture/token instead of one entry per byte, so the cost
  -- follows the number of highlights rather than the line length.
  ---@type { group: string, priority: integer, order: integer, from: integer, to: integer }[]
  local intervals, order = {}, 0
  local function add(group, priority, from, to)
    from, to = math.max(from, 0), math.min(to, #text)
    if to <= from then return end
    order = order + 1
    intervals[#intervals + 1] = { group = group, priority = priority, order = order, from = from, to = to }
  end

  highlighter.tree:parse { row, row + 1 }
  highlighter.tree:for_each_tree(function(tstree, language_tree)
    if not tstree then return end

    local lang = language_tree:lang()
    local query = highlighter:get_query(lang):query()
    if not query then return end

    for id, node, metadata in query:iter_captures(tstree:root(), bufnr, row, row + 1) do
      local name = query.captures[id]
      local capture = metadata[id] or {}
      local priority = tonumber(metadata.priority or capture.priority) or vim.hl.priorities.treesitter
      local start_row, start_col, end_row, end_col = node:range()
      if name and name:sub(1, 1) ~= '_' and not (metadata.conceal or capture.conceal) and start_row <= row and row <= end_row then
        add('@' .. name .. '.' .. lang, priority, start_row < row and 0 or start_col, end_row > row and #text or end_col)
      end
    end
  end)

  -- Semantic tokens are drawn as extmarks only on unfolded lines, so read them
  -- from the LSP cache to keep the rust-analyzer colors inside folds.
  local filetype = vim.bo[bufnr].filetype
  if filetype ~= '' then
    local base = vim.hl.priorities.semantic_tokens
    local col = 0
    while col < #text do
      local tokens = vim.lsp.semantic_tokens.get_at_pos(bufnr, row, col)
      if not tokens or #tokens == 0 then
        col = col + 1
      else
        local next_col = #text
        for _, token in ipairs(tokens) do
          -- A token may span lines: clip it to this one.
          local from = token.line < row and 0 or token.start_col
          local to = token.end_line > row and #text or token.end_col
          add(('@lsp.type.%s.%s'):format(token.type, filetype), base, from, to)
          for modifier in pairs(token.modifiers) do
            add(('@lsp.mod.%s.%s'):format(modifier, filetype), base + 1, from, to)
            add(('@lsp.typemod.%s.%s.%s'):format(token.type, modifier, filetype), base + 2, from, to)
          end
          next_col = math.min(next_col, to)
        end
        col = math.max(next_col, col + 1)
      end
    end
  end

  if #intervals == 0 then return plain end

  -- Sweep the interval boundaries: the set of active highlights is constant
  -- between two consecutive boundaries, so each segment is classified once
  -- instead of once per byte.
  local starts, ends = {}, {}
  for _, interval in ipairs(intervals) do
    starts[interval.from] = starts[interval.from] or {}
    starts[interval.from][#starts[interval.from] + 1] = interval
    ends[interval.to] = ends[interval.to] or {}
    ends[interval.to][#ends[interval.to] + 1] = interval
  end

  local bounds = {}
  for col in pairs(starts) do
    bounds[#bounds + 1] = col
  end
  for col in pairs(ends) do
    if not starts[col] then bounds[#bounds + 1] = col end
  end
  table.sort(bounds)

  local attrs_cache, group_cache = {}, {}
  local active = {}
  local function group_at()
    if #active == 0 then return 'Folded' end
    local stack = {}
    for i, interval in ipairs(active) do
      stack[i] = interval
    end
    table.sort(stack, function(a, b)
      if a.priority ~= b.priority then return a.priority < b.priority end
      return a.order < b.order
    end)
    local key = {}
    for i, layer in ipairs(stack) do
      key[i] = layer.group .. ':' .. layer.priority .. ':' .. layer.order
    end
    key = table.concat(key, '|')
    local name = group_cache[key]
    if not name then
      name = merged_highlight(stack, attrs_cache)
      group_cache[key] = name
    end
    return name
  end

  local chunks, from = {}, 0
  for _, col in ipairs(bounds) do
    if col > from then
      chunks[#chunks + 1] = { text:sub(from + 1, col), group_at() }
      from = col
    end
    for _, interval in ipairs(ends[col] or {}) do
      for i = #active, 1, -1 do
        if active[i] == interval then
          active[i] = active[#active]
          active[#active] = nil
          break
        end
      end
    end
    for _, interval in ipairs(starts[col] or {}) do
      active[#active + 1] = interval
    end
  end
  if from < #text then chunks[#chunks + 1] = { text:sub(from + 1), group_at() } end
  return chunks
end

---@return table[] chunks
local function fold_text()
  local bufnr = vim.api.nvim_get_current_buf()
  local first, last = vim.v.foldstart, vim.v.foldend
  local tick = vim.api.nvim_buf_get_changedtick(bufnr)

  local cache = fold_text_cache[bufnr]
  if not cache or cache.tick ~= tick then
    cache = { tick = tick, folds = {} }
    fold_text_cache[bufnr] = cache
  end
  local key = first .. ':' .. last
  local cached = cache.folds[key]
  if cached then return cached end

  local text = vim.api.nvim_buf_get_lines(bufnr, first - 1, first, false)[1] or ''
  text = text:gsub('\t', ' '):gsub('%s+$', '')
  local last_text = vim.api.nvim_buf_get_lines(bufnr, last - 1, last, false)[1] or ''
  local summary, drop = fold_summary(text, last_text)
  if drop then text = text:sub(1, -2) end

  -- Errors inside 'foldtext' are silently ignored and would blank the fold.
  local ok, chunks = pcall(syntax_chunks, bufnr, first - 1, text)
  if not ok then chunks = { { text, 'Folded' } } end

  chunks[#chunks + 1] = { summary, 'Comment' }
  cache.folds[key] = chunks
  return chunks
end

function M.setup()
  local group = vim.api.nvim_create_augroup('foldtext-highlights', { clear = true })
  vim.api.nvim_create_autocmd('ColorScheme', {
    group = group,
    callback = function()
      fold_highlights, fold_highlight_id = {}, 0
      fold_text_cache = {}
    end,
  })
  -- Semantic tokens arrive after the buffer is drawn; drop the cached chunks so
  -- the folds pick up the LSP colors on the next redraw. Fold text only reads
  -- the first line, so only folds starting on a line covered by the token are
  -- stale (tokens can span lines).
  vim.api.nvim_create_autocmd('LspTokenUpdate', {
    group = group,
    callback = function(args)
      local cache = fold_text_cache[args.buf]
      local token = args.data and args.data.token
      if not cache then return end
      if not token then
        fold_text_cache[args.buf] = nil
        return
      end
      local first, last = token.line + 1, (token.end_line or token.line) + 1
      for key in pairs(cache.folds) do
        local row = tonumber(key:match '^(%d+):')
        if row and row >= first and row <= last then cache.folds[key] = nil end
      end
    end,
  })
  -- Buffer numbers are reused, so drop the entry when the buffer is gone.
  vim.api.nvim_create_autocmd('BufWipeout', {
    group = group,
    callback = function(args) fold_text_cache[args.buf] = nil end,
  })

  -- 'foldtext' only accepts a string expression, not a Lua function.
  _G.fold_text = fold_text
  vim.o.foldtext = 'v:lua.fold_text()'
end

return M
