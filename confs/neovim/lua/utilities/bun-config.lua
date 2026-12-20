-- Finds which config `bun fmt` and `bun lint` must use for a file, and from which folder to run.
--
-- Bun finds the usual root configs by itself (bunfig.toml, prettier, oxfmt, oxlint, ESLint), but never
-- looks inside `.configs/`: without `--config` it silently uses its own defaults there. Ignore patterns
-- are only applied when Bun runs from the project folder. So the nearest folder that holds any config
-- wins, Bun runs from it, and a `.configs/` file is passed explicitly.

local module = {}

local SCRIPT_EXTENSIONS = { "ts", "mts", "cts", "js", "mjs", "cjs" }

-- "name" -> { "name.ts", "name.mts", ... }
local function scripts(name)
  return vim.tbl_map(function(ext) return name .. "." .. ext end, SCRIPT_EXTENSIONS)
end

local function flatten(list)
  return vim.iter(list):flatten():totable()
end

-- section:     table of bunfig.toml that configures the tool
-- package_key: top-level key of package.json that configures the tool
-- toml:        bunfig-style file in a `.configs/` folder (`bun --config=<file> <tool>`)
-- folders:     where in a project `.configs/` files live
-- names:       configs of the tools Bun can stand in for, at the root or in `folders`
local FMT = {
  section = "fmt",
  package_key = "prettier",
  toml = "fmt.toml",
  folders = { ".configs/formatters", ".configs" },
  names = flatten({
    { ".oxfmtrc.json", ".oxfmtrc.jsonc" },
    scripts("oxfmt.config"),
    { ".prettierrc", ".prettierrc.json", ".prettierrc.json5", ".prettierrc.yml", ".prettierrc.yaml", ".prettierrc.toml" },
    scripts(".prettierrc"),
    scripts("prettier.config"),
  }),
}

local LINT = {
  section = "lint",
  package_key = "eslintConfig",
  toml = "lint.toml",
  folders = { ".configs/linters", ".configs/lints", ".configs" },
  names = flatten({
    { ".oxlintrc.json", ".oxlintrc.jsonc" },
    scripts("oxlint.config"),
    scripts("eslint.config"),
    { ".eslintrc", ".eslintrc.json", ".eslintrc.yml", ".eslintrc.yaml", ".eslintrc.js", ".eslintrc.cjs" },
  }),
}

local function is_file(path)
  local stat = vim.uv.fs_stat(path)
  return stat ~= nil and stat.type == "file"
end

local function read(path)
  local file = is_file(path) and io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

-- True when a TOML text has a `[name]`, `[name.x]` or `[[name.x]]` table, or sets `name.x = ...` or
-- `name = { ... }` above its first table.
local function has_section(text, name)
  text = "\n" .. text
  if text:find("\n%s*%[%[?%s*" .. name .. "%s*[%].]") then
    return true
  end
  local top = text:sub(1, (text:find("\n%s*%[")) or #text)
  return top:find("\n%s*" .. name .. "%s*[.=]") ~= nil
end

local function has_package_key(text, key)
  local ok, package = pcall(vim.json.decode, text)
  return ok and type(package) == "table" and package[key] ~= nil
end

-- Config of one folder, or nil. `before` goes between `bun` and the subcommand, `after` behind it.
local function config_in(dir, tool)
  for _, folder in ipairs(tool.folders) do
    local path = vim.fs.joinpath(dir, folder, tool.toml)
    if is_file(path) then
      return { root = dir, path = path, before = { "--config=" .. path }, after = {} }
    end
  end

  for _, folder in ipairs(tool.folders) do
    for _, name in ipairs(tool.names) do
      local path = vim.fs.joinpath(dir, folder, name)
      if is_file(path) then
        return { root = dir, path = path, before = {}, after = { "--config=" .. path } }
      end
    end
  end

  -- Everything below is found by Bun itself.
  local bunfig = vim.fs.joinpath(dir, "bunfig.toml")
  if has_section(read(bunfig) or "", tool.section) then
    return { root = dir, path = bunfig, before = {}, after = {} }
  end

  for _, name in ipairs(tool.names) do
    local path = vim.fs.joinpath(dir, name)
    if is_file(path) then
      return { root = dir, path = path, before = {}, after = {} }
    end
  end

  local package = vim.fs.joinpath(dir, "package.json")
  if has_package_key(read(package) or "", tool.package_key) then
    return { root = dir, path = package, before = {}, after = {} }
  end
end

local function find(file, tool)
  for dir in vim.fs.parents(file) do
    local config = config_in(dir, tool)
    if config then
      return config
    end
  end
end

local function command(config, name, args)
  return flatten({ config and config.before or {}, name, "--no-script", config and config.after or {}, args })
end

-- Arguments of `bun` that format stdin as `file`, and the folder to run in. A file without any config
-- gets Bun's defaults.
function module.fmt(file)
  local config = find(file, FMT)
  local root = config and config.root or vim.fs.root(file, { "package.json", ".git" }) or vim.fs.dirname(file)
  return { args = command(config, "fmt", { "--stdin-filepath", file }), cwd = root }
end

-- Same for linting stdin, or nil when the file belongs to no project with a lint config.
function module.lint(file)
  local config = find(file, LINT)
  if not config then
    return nil
  end
  local args = command(config, "lint", { "--format=json", "--stdin", "--stdin-filename", file })
  return { args = args, cwd = config.root }
end

-- True when the formatter itself orders imports (`sortImports` of bun/oxfmt, `importOrder` of the
-- prettier plugins), so nothing else should.
function module.fmt_sorts_imports(file)
  local config = find(file, FMT)
  for line in vim.gsplit(config and read(config.path) or "", "\n") do
    local is_comment = line:match("^%s*#") or line:match("^%s*//")
    local is_off = line:match("sortImports[\"']?%s*[=:]%s*false")
    if not is_comment and not is_off and (line:find("sortImports", 1, true) or line:find("importOrder", 1, true)) then
      return true
    end
  end
  return false
end

return module
