-- Decides whether a change may be shown, and shows it.
local config = require("spectate.config")
local log = require("spectate.log")

local M = {}
local ns = vim.api.nvim_create_namespace("spectate")
local last_key = -math.huge
local queue, running = {}, false
local clear_token = 0

local function notify(msg, level)
	if config.options.notify then
		vim.notify(msg, level or vim.log.levels.INFO, { title = "spectate" })
	end
end

---The user is typing, selecting, in a float, or pressed a key a moment ago.
local function busy()
	return vim.api.nvim_get_mode().mode ~= "n"
		or vim.api.nvim_win_get_config(0).relative ~= ""
		or vim.uv.now() - last_key < config.options.idle_ms
end

---First ordinary window: no float, terminal, file tree, or diff.
local function target_win()
	local wins = vim.api.nvim_tabpage_list_wins(0)
	table.insert(wins, 1, vim.api.nvim_get_current_win())
	for _, win in ipairs(wins) do
		local buf = vim.api.nvim_win_get_buf(win)
		if
			vim.api.nvim_win_get_config(win).relative == ""
			and vim.bo[buf].buftype == ""
			and not vim.wo[win].diff
			and not vim.wo[win].winfixbuf
		then
			return win
		end
	end
end

local function find_buf(path)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf) == path then
			return buf
		end
	end
end

function M.highlight(buf, ranges)
	vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
	if config.options.highlight_ms == 0 then
		return
	end
	local total = vim.api.nvim_buf_line_count(buf)
	for _, range in ipairs(ranges) do
		local first, count = range[1], range[2]
		local last = count < 0 and total or math.min(first + count - 1, total)
		for line = first, last do
			vim.api.nvim_buf_set_extmark(buf, ns, line - 1, 0, { line_hl_group = "SpectateLine" })
		end
	end
	clear_token = clear_token + 1
	local token = clear_token
	vim.defer_fn(function()
		if token == clear_token and vim.api.nvim_buf_is_valid(buf) then
			vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		end
	end, config.options.highlight_ms)
end

---@param path string
---@param ranges integer[][] { first line, number of lines }, count -1 = to the end of the file
local function show(path, ranges)
	local name = vim.fn.fnamemodify(path, ":.")
	local loaded = find_buf(path)
	if loaded and vim.bo[loaded].modified then
		return notify(("%s changed on disk, but it has unsaved changes here"):format(name), vim.log.levels.WARN)
	end
	local win = target_win()
	if log.is_open() then
		return -- it is in the list the user is looking at
	end
	if not win or busy() then
		return notify("Changed: " .. name)
	end
	vim.api.nvim_win_call(win, function()
		if vim.api.nvim_buf_get_name(0) == path then
			vim.cmd("silent! checktime %")
		else
			vim.cmd("silent keepjumps edit " .. vim.fn.fnameescape(path))
		end
		local buf = vim.api.nvim_get_current_buf()
		local line = ranges[1] and ranges[1][1] or 1
		line = math.max(1, math.min(line, vim.api.nvim_buf_line_count(buf)))
		vim.api.nvim_win_set_cursor(win, { line, 0 })
		vim.cmd("silent! normal! zvzz")
		M.highlight(buf, ranges)
	end)
end

local function pump()
	local item = table.remove(queue, 1)
	running = item ~= nil
	if not item then
		return
	end
	vim.defer_fn(pump, config.options.step_ms)
	local ok, err = pcall(show, item.path, item.ranges)
	if not ok then
		notify("spectate: " .. tostring(err), vim.log.levels.ERROR)
	end
end

function M.push(path, ranges)
	-- A newer change to a waiting file replaces the old one: its lines have moved
	queue = vim.tbl_filter(function(item)
		return item.path ~= path
	end, queue)
	table.insert(queue, { path = path, ranges = ranges })
	while #queue > config.options.max_queue do
		table.remove(queue, 1)
	end
	if not running then
		pump()
	end
end

function M.clear()
	queue = {}
end

---Reload visible, unmodified files that changed on disk.
function M.reload()
	if vim.api.nvim_get_mode().mode ~= "n" or vim.fn.getcmdwintype() ~= "" then
		return
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		local buf = vim.api.nvim_win_get_buf(win)
		if vim.bo[buf].buftype == "" and not vim.bo[buf].modified and vim.api.nvim_buf_get_name(buf) ~= "" then
			vim.cmd("silent! checktime " .. buf)
		end
	end
end

function M.watch_keys()
	vim.on_key(function(_, typed)
		if typed and typed ~= "" then
			last_key = vim.uv.now()
		end
	end, ns)
end

return M
