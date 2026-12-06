-- Headless check for lua/custom/foldtext.lua.
-- Run from the config directory: nvim --headless -l tests/foldtext_check.lua

local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
package.path = root .. '/lua/?.lua;' .. root .. '/lua/?/init.lua;' .. package.path

require('custom.foldtext').setup()

local failures = 0

local function check(name, langs, lines, expected)
  local lang
  for _, candidate in ipairs(langs) do
    if pcall(vim.treesitter.language.add, candidate) then
      lang = candidate
      break
    end
  end
  if not lang then
    failures = failures + 1
    print(('FAIL %s: no parser installed (tried %s)'):format(name, table.concat(langs, ', ')))
    return
  end

  local buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  -- Prepare 'filetype' and the highlighter before the buffer is displayed: the
  -- window then evaluates the treesitter fold expression with a ready parser.
  -- `noautocmd` keeps the config's LSP clients from attaching to this buffer.
  vim.api.nvim_buf_call(buf, function() vim.cmd(('noautocmd setlocal filetype=%s'):format(lang)) end)
  vim.treesitter.start(buf, lang)
  vim.api.nvim_set_current_buf(buf)

  vim.wo.foldmethod = 'expr'
  vim.wo.foldexpr = 'v:lua.vim.treesitter.foldexpr()'
  vim.wo.foldenable = true
  vim.wo.foldlevel = 0
  vim.cmd 'normal! zM'

  if vim.fn.foldclosed(1) == -1 then
    failures = failures + 1
    print(('FAIL %s [%s]: line 1 is not in a closed fold (foldlevel=%d)'):format(name, lang, vim.fn.foldlevel(1)))
    return
  end

  local got = vim.fn.foldtextresult(1)
  if got ~= expected then
    failures = failures + 1
    print(('FAIL %s [%s]:\n  expected: %q\n  got:      %q'):format(name, lang, expected, got))
  else
    print(('ok   %s [%s]: %q'):format(name, lang, got))
  end
end

check('rust brace', { 'rust' }, {
  'fn login(user: &str, password: &str) {',
  '    if user.is_empty() {',
  '        return;',
  '    }',
  '    println!("{}", password);',
  '}',
}, 'fn login(user: &str, password: &str) {...}')

check('rust nested', { 'rust' }, {
  'fn run() {',
  '    loop {',
  '        break;',
  '    }',
  '}',
}, 'fn run() {...}')

check('lua function', { 'lua' }, {
  'local function add(a, b)',
  '  return a + b',
  'end',
}, 'local function add(a, b)...')

check('lua table', { 'lua' }, {
  'local config = {',
  '  name = "x",',
  '  value = 1,',
  '}',
}, 'local config = {...}')

check('json object', { 'json' }, {
  '{',
  '  "name": "x",',
  '  "value": 1',
  '}',
}, '{...}')

if failures > 0 then
  print(('%d check(s) failed'):format(failures))
  vim.cmd 'cq'
end
print 'all fold checks passed'
vim.cmd 'qa!'
