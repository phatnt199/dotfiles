-- Which formatter handles which filetype is declared per language in lua/langs/. Web and data files
-- (js/ts, json, css, html, markdown, yaml, ...) all go to `bun fmt`, defined below, with the project's
-- own config as found by utilities/bun-config.lua. LSP formatting is off unless a
-- language file asks for it (Java).
local bun_config = require("utilities.bun-config")

local mod = {
  "stevearc/conform.nvim",
  cmd = "ConformFormat",
  config = function()
    local conform = require("conform")

    conform.setup({
      formatters_by_ft = require("langs").formatters_by_ft,
      default_format_opts = { lsp_format = "never" },
      formatters = {
        stylua = {
          -- stylua indents with tabs by default; without a project config, follow the buffer instead.
          prepend_args = function(_, ctx)
            local configs = { "stylua.toml", ".stylua.toml", ".editorconfig" }
            if vim.fs.root(ctx.filename, configs) or not vim.bo[ctx.buf].expandtab then
              return {}
            end
            return { "--indent-type", "Spaces", "--indent-width", tostring(ctx.shiftwidth) }
          end,
        },
        bun_fmt = {
          command = "bun",
          args = function(_, ctx)
            return bun_config.fmt(ctx.filename).args
          end,
          stdin = true,
          cwd = function(_, ctx)
            return bun_config.fmt(ctx.filename).cwd
          end,
        },
      },
    })

    vim.api.nvim_create_user_command("ConformFormat", function(args)
      local range = nil

      if args.count ~= -1 then
        local end_line = vim.api.nvim_buf_get_lines(0, args.line2 - 1, args.line2, true)[1]

        range = {
          start = { args.line1, 0 },
          ["end"] = { args.line2, end_line:len() },
        }
      end

      conform.format({ async = true, range = range })
    end, { range = true })
  end,
}

return mod
