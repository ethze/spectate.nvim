local config = require("spectate.config")
local log = require("spectate.log")
local view = require("spectate.view")
local watch = require("spectate.watch")

local M = {}
local started, enabled, timer = false, false, nil

local function set_highlight()
	local hl = config.options.highlight
	if hl then
		vim.api.nvim_set_hl(0, "SpectateLine", hl)
	else
		vim.api.nvim_set_hl(0, "SpectateLine", { default = true, link = "DiffAdd" })
	end
	for name, link in pairs({
		SpectateAdded = "Added",
		SpectateRemoved = "Removed",
		SpectateName = "Title",
		SpectateDim = "Comment",
		SpectateUnseen = "DiagnosticWarn",
		SpectateSelected = "Visual",
	}) do
		vim.api.nvim_set_hl(0, name, { default = true, link = link })
	end
end

---@param opts? spectate.Config
function M.setup(opts)
	config.set(opts)
	set_highlight()

	if timer then
		timer:stop()
	end
	if config.options.reload_ms > 0 then
		timer = timer or assert(vim.uv.new_timer())
		timer:start(config.options.reload_ms, config.options.reload_ms, vim.schedule_wrap(view.reload))
	end

	local group = vim.api.nvim_create_augroup("spectate", {})
	vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = set_highlight })
	vim.api.nvim_create_autocmd("BufWritePost", {
		group = group,
		callback = function(event)
			watch.saved(event.match)
		end,
	})
	vim.api.nvim_create_autocmd("DirChanged", {
		group = group,
		callback = function()
			M.enable(enabled)
		end,
	})
	if not started then
		started = true
		view.watch_keys()
	end
	M.enable(config.options.enabled)
end

function M.is_started()
	return started
end

function M.is_enabled()
	return enabled
end

---@param value? boolean false turns following off
function M.enable(value)
	enabled = value ~= false
	view.clear()
	if enabled then
		watch.start(function(change)
			log.add(change)
			if change.kind ~= "deleted" then
				view.push(change.path, watch.ranges(change))
			end
		end)
	else
		watch.stop()
	end
end

function M.toggle()
	M.enable(not enabled)
end

---Open or close the list of changes.
function M.log()
	log.toggle()
end

---Go to an earlier (-1) or later (1) change without opening the list.
---@param step integer
function M.go(step)
	log.go(step * vim.v.count1)
end

---One line that says what is being followed.
function M.status()
	if not enabled then
		return "Spectate: off"
	end
	local info = watch.info()
	return "Spectate: " .. (info and "on, watching " .. info.cwd or "on, but this folder is not in a git repository")
end

return M
