local M = {}

function M.check()
	local health, af = vim.health, require("spectate")
	health.start("spectate")
	if vim.fn.has("nvim-0.10") == 1 then
		health.ok("Neovim " .. tostring(vim.version()))
	else
		health.error("Neovim 0.10 or newer is required")
	end
	if vim.fn.executable("git") == 1 then
		health.ok("git found")
	else
		health.error("git not found")
	end
	if not af.is_started() then
		return health.error("setup() has not been called", 'require("spectate").setup()')
	end
	if af.is_enabled() and not require("spectate.watch").info() then
		health.warn(af.status(), "Run `git init`, or open Neovim in a repository")
	else
		health.ok(af.status())
	end
end

return M
