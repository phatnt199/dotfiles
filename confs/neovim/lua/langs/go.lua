-- Go (gopls, gofmt).

return {
  lsp = {
    gopls = {},
  },
  formatters = {
    go = { "gofmt" },
  },
  parsers = { "go", "gomod", "gosum", "gowork" },
}
