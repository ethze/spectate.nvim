local M = {}

---@class spectate.Config
M.defaults = {
	-- Follow edits as soon as Neovim starts
	enabled = true,
	-- How often to ask git for changes, in ms
	interval_ms = 700,
	-- Files that are never shown, as globs for the name or the path from the root
	ignore = { "*.lock", "package-lock.json", "pnpm-lock.yaml" },
	-- How long the changed lines stay highlighted, in ms (0 = no highlight)
	highlight_ms = 5000,
	-- Attributes for the SpectateLine highlight group (nil = link to DiffAdd)
	---@type vim.api.keyset.highlight?
	highlight = nil,
	-- When several files change at once, how long each one stays on screen, in ms
	step_ms = 1500,
	-- Older changes are dropped when more than this many are waiting
	max_queue = 6,
	-- Do not move the view until this long after your last key press, in ms
	idle_ms = 3000,
	-- Reload visible files that changed on disk, checked every N ms (0 = off)
	reload_ms = 1000,
	-- How many changes the log keeps
	log_size = 200,
	-- Border of the log windows, see |winborder|
	border = "single",
	-- Show a message when a change is not followed because you are busy
	notify = true,
}

---@type spectate.Config
M.options = vim.deepcopy(M.defaults)

---@param opts? table
function M.set(opts)
	opts = opts or {}
	for key, value in pairs(opts) do
		local default = M.defaults[key]
		if default == nil and key ~= "highlight" then
			error(("spectate: unknown option %q"):format(key), 0)
		end
		local want = key == "highlight" and "table" or type(default)
		if type(value) ~= want then
			error(("spectate: option %q must be a %s"):format(key, want), 0)
		end
	end
	M.options = vim.tbl_extend("force", vim.deepcopy(M.defaults), opts)
end

return M
