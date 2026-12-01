return {
  PATH = "append",
  ensure_installed = {
    -- LSP
    "ansible-language-server",
    "bash-language-server",
    "basedpyright",
    "docker-compose-language-service",
    "dockerfile-language-server",
    "gh-actions-language-server",
    "gopls",
    "jinja-lsp",
    "json-lsp",
    "lua-language-server",
    "marksman",
    "ruff",
    "taplo",
    "vtsls",
    "yaml-language-server",
    "kotlin-lsp",
    "gradle-language-server",
    "terraform-ls",

    -- Formatters
    "biome",
    "gdscript-formatter",
    "goimports",
    "shfmt",
    "stylua",

    -- Linters / tools
    "ansible-lint",
    "shellcheck",
  },
}
