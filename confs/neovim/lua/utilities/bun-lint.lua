-- Lints js/ts buffers with `bun lint` and shows the result as diagnostics. Bun 1.5 has no lint language
-- server, so the buffer text (saved or not) goes through stdin. See bun-config.lua for the config used;
-- a project without a lint config stays quiet.

local bun_config = require("utilities.bun-config")

local module = {}

local FILETYPES = {
  javascript = true,
  javascriptreact = true,
  typescript = true,
  typescriptreact = true,
  vue = true,
  svelte = true,
  astro = true,
}
local DEBOUNCE_MS = 150
local TIMEOUT_MS = 30000

local namespace = vim.api.nvim_create_namespace("bun_lint")
local timers = {} -- buffer -> pending debounce timer
local runs = {} -- buffer -> running process
local warned = {} -- error text -> true, so a broken config is reported once

-- oxlint-style report: the column counts bytes, like Neovim.
local function from_oxlint(item, lines)
  local span = vim.tbl_get(item, "labels", 1, "span")
  if not span then
    return nil -- about the file as a whole, e.g. "File ignored"
  end
  local col = span.column - 1
  return {
    lnum = span.line - 1,
    col = col,
    -- A span over several lines is marked on its first line only.
    end_col = math.min(col + math.max(span.length, 1), #(lines[span.line] or "")),
    message = item.message,
    code = item.code,
    severity = item.severity == "error" and vim.diagnostic.severity.ERROR or vim.diagnostic.severity.WARN,
  }
end

-- ESLint-style report: columns count UTF-16 units.
local function from_eslint(item, lines)
  if not item.line then
    return nil
  end
  local line = lines[item.line] or ""
  local function byte_col(column) return vim.str_byteindex(line, "utf-16", math.max(column - 1, 0), false) end

  local col = byte_col(item.column or 1)
  local end_col = #line
  if item.endLine == item.line and item.endColumn then
    end_col = byte_col(item.endColumn)
  elseif not item.endLine then
    end_col = math.min(col + 1, #line)
  end
  return {
    lnum = item.line - 1,
    col = col,
    end_col = end_col,
    message = item.message,
    code = item.ruleId,
    severity = item.severity == 2 and vim.diagnostic.severity.ERROR or vim.diagnostic.severity.WARN,
  }
end

-- Diagnostics of a JSON report, or nil when `stdout` is not one. Which of the two shapes Bun prints
-- depends on the config it runs with.
local function parse(stdout, lines)
  local ok, report = pcall(vim.json.decode, stdout, { luanil = { object = true, array = true } })
  if not ok or type(report) ~= "table" then
    return nil
  end

  local items, convert = report.diagnostics, from_oxlint
  if not items then
    items, convert = vim.tbl_get(report, 1, "messages") or {}, from_eslint
  end

  local diagnostics = {}
  for _, item in ipairs(items) do
    local diagnostic = convert(item, lines)
    if diagnostic then
      diagnostic.source = "bun lint"
      diagnostic.end_lnum = diagnostic.lnum
      table.insert(diagnostics, diagnostic)
    end
  end
  return diagnostics
end

-- The first lines of what Bun printed, from the error on and without its stack trace.
local function failure_reason(result)
  local text = vim.trim(result.stderr or "")
  if text == "" then
    return "no report (exit code " .. result.code .. ")"
  end
  local lines = vim.split(text:sub(text:find("error:", 1, true) or 1), "\n")
  return table.concat(vim.list_slice(lines, 1, 2), "\n")
end

local function warn_once(message)
  if not warned[message] then
    warned[message] = true
    vim.notify("bun lint: " .. message, vim.log.levels.WARN)
  end
end

local function stop(buf)
  if timers[buf] then
    timers[buf]:stop()
    timers[buf]:close()
    timers[buf] = nil
  end
  if runs[buf] then
    runs[buf]:kill("sigterm")
    runs[buf] = nil
  end
end

-- The file behind a buffer that can be linted, or nil.
local function lintable_file(buf)
  local name = vim.api.nvim_buf_get_name(buf)
  if vim.bo[buf].buftype ~= "" or not FILETYPES[vim.bo[buf].filetype] or vim.b[buf].big_file then
    return nil
  end
  if name == "" or name:find("^%a[%w+.-]*://") or name:find("/node_modules/", 1, true) then
    return nil
  end
  return vim.fs.normalize(vim.fn.fnamemodify(name, ":p"))
end

function module.lint(buf)
  stop(buf)
  local file = lintable_file(buf)
  local command = file and bun_config.lint(file)
  if not command then
    vim.diagnostic.reset(namespace, buf)
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local newline = vim.bo[buf].fileformat == "dos" and "\r\n" or "\n"
  local text = table.concat(lines, newline) .. (vim.bo[buf].endofline and newline or "")
  local tick = vim.api.nvim_buf_get_changedtick(buf)

  local run
  local function on_done(result)
    if runs[buf] ~= run then
      return -- replaced by a newer run
    end
    runs[buf] = nil
    if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_buf_get_changedtick(buf) ~= tick then
      return -- the text changed meanwhile; its own event lints it again
    end
    local diagnostics = parse(result.stdout, lines)
    vim.diagnostic.set(namespace, buf, diagnostics or {})
    if not diagnostics then
      warn_once(failure_reason(result))
    end
  end

  local ok, process = pcall(
    vim.system,
    vim.list_extend({ "bun" }, command.args),
    { cwd = command.cwd, stdin = text, text = true, timeout = TIMEOUT_MS },
    vim.schedule_wrap(on_done)
  )
  if not ok then
    warn_once(tostring(process))
    return
  end
  run = process
  runs[buf] = process
end

function module.setup()
  local group = vim.api.nvim_create_augroup("bun_lint", { clear = true })

  vim.api.nvim_create_autocmd({ "BufEnter", "FileType", "BufWritePost", "InsertLeave", "TextChanged" }, {
    group = group,
    callback = function(args)
      local buf = args.buf
      stop(buf)
      timers[buf] = vim.defer_fn(function()
        timers[buf] = nil
        if vim.api.nvim_buf_is_valid(buf) then
          module.lint(buf)
        end
      end, DEBOUNCE_MS)
    end,
  })

  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args) stop(args.buf) end,
  })
end

return module
