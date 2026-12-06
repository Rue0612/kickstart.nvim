-- Unit checks for `fold_summary` in lua/custom/foldtext.lua. No parser needed:
-- run from the config directory with `nvim --headless -l tests/fold_summary_check.lua`.

local root = vim.fn.getcwd()
vim.opt.runtimepath:prepend(root)
package.path = root .. '/lua/?.lua;' .. root .. '/lua/?/init.lua;' .. package.path

local fold_summary = require('custom.foldtext').fold_summary

local cases = {
  {
    name = 'rust function',
    first = 'fn login(user: &str) {',
    last = '}',
    summary = '{...}',
    drop = true,
  },
  {
    name = 'rust multi-line signature',
    first = 'fn login(',
    last = '}',
    summary = '(...){...}',
    drop = true,
  },
  {
    name = 'body brace on the last line',
    first = 'fn login() -> bool',
    last = '}',
    summary = ' {...}',
    drop = false,
  },
  {
    name = 'rust struct literal with semicolon',
    first = 'let config = Config {',
    last = '  };',
    summary = '{...};',
    drop = true,
  },
  {
    name = 'call with arguments on several lines',
    first = 'let token = login(',
    last = ');',
    summary = '(...);',
    drop = true,
  },
  {
    name = 'lua function',
    first = 'local function add(a, b)',
    last = 'end',
    summary = '...',
    drop = false,
  },
  {
    name = 'json object',
    first = '{',
    last = '}',
    summary = '{...}',
    drop = true,
  },
  {
    name = 'trailing whitespace on the first line',
    first = 'local config = {   ',
    last = '}',
    summary = '{...}',
    drop = true,
  },
  {
    name = 'comment after the closing brace',
    first = 'local config = {',
    last = '} -- end',
    summary = '{...}',
    drop = true,
  },
}

local failures = 0

for _, case in ipairs(cases) do
  local summary, drop = fold_summary(case.first, case.last)
  if summary ~= case.summary or drop ~= case.drop then
    failures = failures + 1
    print(('FAIL %s:\n  expected: %q drop=%s\n  got:      %q drop=%s'):format(case.name, case.summary, tostring(case.drop), summary, tostring(drop)))
  else
    print(('ok   %s: %q'):format(case.name, summary))
  end
end

if failures > 0 then
  print(('%d check(s) failed'):format(failures))
  vim.cmd 'cq'
end
print 'all fold summary checks passed'
vim.cmd 'qa!'
