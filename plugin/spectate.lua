if vim.g.loaded_spectate then
	return
end
vim.g.loaded_spectate = true

local actions = { "toggle", "enable", "disable", "status", "log", "prev", "next" }

vim.api.nvim_create_user_command("Spectate", function(cmd)
	local af = require("spectate")
	local action = cmd.args == "" and "toggle" or cmd.args
	if not vim.list_contains(actions, action) then
		return vim.notify("Spectate: unknown action " .. action, vim.log.levels.ERROR)
	end
	if not af.is_started() then
		af.setup()
	end
	if action == "status" then
		return vim.notify(af.status())
	elseif action == "log" then
		return af.log()
	elseif action == "prev" or action == "next" then
		return af.go(action == "prev" and -1 or 1)
	elseif action == "toggle" then
		af.toggle()
	else
		af.enable(action == "enable")
	end
	vim.notify("Spectate: " .. (af.is_enabled() and "on" or "off"))
end, {
	nargs = "?",
	desc = "Follow files changed by AI agents",
	complete = function(lead)
		return vim.tbl_filter(function(action)
			return vim.startswith(action, lead)
		end, actions)
	end,
})
