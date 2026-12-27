-- The changes so far: a list on the left, the change itself on the right.
local config = require("spectate.config")

local M = {}
local ns = vim.api.nvim_create_namespace("spectate-log")
local MAX_TEXT = 32 * 1024 * 1024 -- forget the text of old changes beyond this many bytes
local LIST_WIDTH = 46

---@class spectate.Entry: spectate.Change
---@field seen boolean
---@field added integer
---@field removed integer

local entries = {} ---@type spectate.Entry[] oldest first
local at ---@type spectate.Entry? where :Spectate prev and next are

---@class spectate.Ui
---@field list integer
---@field preview integer
---@field list_win integer
---@field preview_win integer
---@field from integer window the log was opened from
---@field rows spectate.Entry[] newest first
---@field shown? spectate.Entry
---@field drawn? boolean
---@field only? string show only this file
---@field timer uv.uv_timer_t
local ui ---@type spectate.Ui?

local function index_of(list, entry)
	for i, item in ipairs(list) do
		if item == entry then
			return i
		end
	end
end

local function name_of(entry)
	return vim.fn.fnamemodify(entry.path, ":.")
end

local function lines_of(text)
	local lines = vim.split(text, "\n", { plain = true })
	if lines[#lines] == "" and #lines > 1 then
		lines[#lines] = nil
	end
	return lines
end

local function age(time)
	local s = math.max(0, math.floor(os.time() - time))
	if s < 5 then
		return "now"
	elseif s < 60 then
		return s .. "s"
	elseif s < 3600 then
		return math.floor(s / 60) .. "m"
	elseif s < 86400 then
		return math.floor(s / 3600) .. "h"
	end
	return math.floor(s / 86400) .. "d"
end

---First line of the largest hunk, in the new text.
local function main_line(entry)
	local best
	for _, hunk in ipairs(entry.hunks) do
		if not best or hunk[2] + hunk[4] > best[2] + best[4] then
			best = hunk
		end
	end
	return best and math.max(1, best[3]) or 1
end

---Where a line of the text from back then is in the file as it is now.
local function line_now(entry, line)
	local file = io.open(entry.path, "rb")
	if not file or not entry.new then
		return line
	end
	local now = file:read("*a")
	file:close()
	local shift = 0
	for _, hunk in ipairs(require("spectate.watch").hunks(entry.new, now)) do
		local first, count, new_first, new_count = unpack(hunk)
		if count > 0 and line >= first and line < first + count then
			return math.max(1, new_first + math.min(line - first, math.max(0, new_count - 1)))
		elseif line >= first + math.max(count, 1) then
			shift = shift + new_count - count
		end
	end
	return line + shift
end

-- Preview ------------------------------------------------------------------

local function start_syntax(buf, path)
	local ft = vim.filetype.match({ filename = path, buf = buf })
	if not ft then
		return
	end
	-- Not 'filetype': that would start language servers for a scratch buffer
	local ok = pcall(vim.treesitter.start, buf, vim.treesitter.language.get_lang(ft) or ft)
	if not ok then
		vim.bo[buf].syntax = ft
	end
end

---Mark added lines, and draw removed lines between them.
local function draw_hunks(entry, buf, win)
	if entry.kind == "deleted" then -- the buffer holds the old text
		for row = 0, vim.api.nvim_buf_line_count(buf) - 1 do
			vim.api.nvim_buf_set_extmark(buf, ns, row, 0, {
				end_row = row + 1,
				hl_group = "SpectateRemoved",
				hl_eol = true,
				priority = 200, -- above syntax colors
				sign_text = "-",
				sign_hl_group = "SpectateRemoved",
				strict = false,
			})
		end
		return
	end
	-- Removed lines start in the sign column, so their text lines up with the code
	local margin = "-" .. (" "):rep(vim.fn.getwininfo(win)[1].textoff - 1)
	local tab = (" "):rep(vim.bo[buf].tabstop)
	local old = entry.old and lines_of(entry.old) or {}
	local last = vim.api.nvim_buf_line_count(buf)
	for _, hunk in ipairs(entry.hunks) do
		local old_first, old_count, first, count = unpack(hunk)
		for line = first, first + count - 1 do
			if line <= last and line > 0 then
				vim.api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
					line_hl_group = "SpectateLine",
					sign_text = "+",
					sign_hl_group = "SpectateAdded",
				})
			end
		end
		if old_count > 0 then
			local virt = {}
			for i = old_first, old_first + old_count - 1 do
				virt[#virt + 1] = { { margin .. (old[i] or ""):gsub("\t", tab), "SpectateRemoved" } }
			end
			-- With no new lines, `first` is the line before the removed ones
			local row = count > 0 and first - 1 or first
			local above = row < last
			vim.api.nvim_buf_set_extmark(buf, ns, math.max(0, math.min(row, last - 1)), 0, {
				virt_lines = virt,
				virt_lines_above = above,
				virt_lines_leftcol = true,
			})
		end
	end
end

local function show_preview(entry)
	if not ui or ui.drawn and ui.shown == entry then
		return
	end
	ui.shown, ui.drawn = entry, true
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	local title = " Preview "
	if not entry then
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "  Changes to your files will show up here." })
	elseif #entry.hunks == 0 and not entry.new then
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "  No preview: large file or an old change." })
		title = " " .. name_of(entry) .. " "
	else
		title = " " .. name_of(entry) .. " "
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines_of(entry.new or entry.old or ""))
		start_syntax(buf, entry.path)
	end
	vim.bo[buf].modifiable = false
	vim.api.nvim_win_set_buf(ui.preview_win, buf)
	ui.preview = buf
	vim.api.nvim_win_set_config(ui.preview_win, { title = title, title_pos = "left" })
	local wo = vim.wo[ui.preview_win]
	wo.number, wo.relativenumber, wo.signcolumn, wo.cursorline = entry ~= nil, false, "yes:1", false
	wo.wrap, wo.foldenable, wo.statuscolumn, wo.list = false, false, "", false
	if entry then
		draw_hunks(entry, buf, ui.preview_win)
		local line = math.min(main_line(entry), vim.api.nvim_buf_line_count(buf))
		vim.api.nvim_win_set_cursor(ui.preview_win, { line, 0 })
		vim.api.nvim_win_call(ui.preview_win, function()
			-- A few lines above it, so removed lines above the change are visible too
			vim.fn.winrestview({ topline = math.max(1, line - math.floor(vim.fn.winheight(0) / 3)) })
			if entry.kind ~= "deleted" and line == 1 and entry.hunks[1] and entry.hunks[1][2] > 0 then
				vim.fn.winrestview({ topline = 1, topfill = math.min(entry.hunks[1][2], vim.fn.winheight(0) - 2) })
			end
		end)
		entry.seen = true
	end
end

-- List ---------------------------------------------------------------------

local function selected()
	return ui and ui.rows[vim.api.nvim_win_get_cursor(ui.list_win)[1]]
end

---Shorten from the left: the end of a path says the most.
local function fit(text, width)
	if vim.fn.strdisplaywidth(text) <= width then
		return text
	end
	local chars = vim.fn.strchars(text)
	while chars > 0 and vim.fn.strdisplaywidth(text) > width - 1 do
		chars = chars - 1
		text = vim.fn.strcharpart(text, 1)
	end
	return "…" .. text
end

---@param keep? spectate.Entry row that stays selected, default the current one
local function render(keep)
	if not ui then
		return
	end
	keep = keep or selected()
	local follow = keep == nil or keep == ui.rows[1] and vim.api.nvim_win_get_cursor(ui.list_win)[1] == 1
	ui.rows = {}
	for i = #entries, 1, -1 do
		if not ui.only or entries[i].path == ui.only then
			table.insert(ui.rows, entries[i])
		end
	end

	-- On the top row, stay on the newest change; elsewhere, stay on the same one
	local row = not follow and index_of(ui.rows, keep) or 1
	show_preview(ui.rows[row])

	local width = vim.api.nvim_win_get_width(ui.list_win)
	local lines, marks = {}, {}
	for i, entry in ipairs(ui.rows) do
		local stats = {}
		if entry.kind == "deleted" then
			stats = { { "deleted", "SpectateRemoved" } }
		else
			if entry.kind == "new" then
				stats[#stats + 1] = { "new", "SpectateDim" }
			end
			if entry.added > 0 then
				stats[#stats + 1] = { "+" .. entry.added, "SpectateAdded" }
			end
			if entry.removed > 0 then
				stats[#stats + 1] = { "-" .. entry.removed, "SpectateRemoved" }
			end
		end
		stats[#stats + 1] = { ("%4s"):format(age(entry.time)), "SpectateDim" }
		local right = 0
		for _, part in ipairs(stats) do
			right = right + #part[1] + 1
		end
		local name = fit(name_of(entry), width - right - 4)
		local dir = #name - #vim.fs.basename(name)
		local line = (entry.seen and "   " or " • ") .. name
		local start = entry.seen and 3 or 5
		marks[#marks + 1] = { i, 0, start, "SpectateUnseen" }
		marks[#marks + 1] = { i, start, start + dir, "SpectateDim" }
		marks[#marks + 1] =
			{ i, start + dir, start + #name, entry.seen and i ~= row and "SpectateDim" or "SpectateName" }
		line = line .. (" "):rep(width - right - vim.fn.strdisplaywidth(line))
		for _, part in ipairs(stats) do
			marks[#marks + 1] = { i, #line, #line + #part[1], part[2] }
			line = line .. part[1] .. " "
		end
		lines[i] = line
	end
	if #lines == 0 then
		lines = { "   No changes yet" }
		marks = { { 1, 0, #lines[1], "SpectateDim" } }
	end

	vim.bo[ui.list].modifiable = true
	vim.api.nvim_buf_set_lines(ui.list, 0, -1, false, lines)
	vim.bo[ui.list].modifiable = false
	vim.api.nvim_buf_clear_namespace(ui.list, ns, 0, -1)
	for _, mark in ipairs(marks) do
		vim.api.nvim_buf_set_extmark(ui.list, ns, mark[1] - 1, mark[2], { end_col = mark[3], hl_group = mark[4] })
	end
	vim.api.nvim_win_set_cursor(ui.list_win, { row, 0 })

	local title = ui.only and (" %s: %d "):format(vim.fs.basename(ui.only), #ui.rows)
		or (" Changes: %d "):format(#ui.rows)
	vim.api.nvim_win_set_config(ui.list_win, { title = title, title_pos = "left" })
end

local function layout()
	local columns, height = vim.o.columns, vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
	local total = math.min(columns, math.max(80, math.floor(columns * 0.9)))
	local rows = math.max(8, math.floor(height * 0.85))
	local row, col = math.max(0, math.floor((height - rows) / 2)), math.floor((columns - total) / 2)
	if total >= 100 then
		return { row = row, col = col, width = LIST_WIDTH, height = rows - 2 }, {
			row = row,
			col = col + LIST_WIDTH + 2,
			width = total - LIST_WIDTH - 4,
			height = rows - 2,
		}
	end
	local top = math.max(1, math.floor(rows / 3) - 2) -- narrow: one above the other
	return { row = row, col = col, width = total - 2, height = top }, {
		row = row + top + 2,
		col = col,
		width = total - 2,
		height = math.max(1, rows - top - 4),
	}
end

function M.is_open()
	return ui ~= nil
end

function M.close()
	local old = ui
	if not old then
		return
	end
	ui = nil
	old.timer:stop()
	old.timer:close()
	pcall(vim.api.nvim_del_augroup_by_name, "spectate-log")
	for _, win in ipairs({ old.preview_win, old.list_win }) do
		pcall(vim.api.nvim_win_close, win, true)
	end
	if vim.api.nvim_win_is_valid(old.from) then
		vim.api.nvim_set_current_win(old.from)
	end
end

---Open the file at the changed line in the current window.
---@param entry spectate.Entry
---@param line? integer line in the text from back then
local function open_file(entry, line)
	if entry.kind == "deleted" or not vim.uv.fs_stat(entry.path) then
		return vim.notify("spectate: " .. name_of(entry) .. " no longer exists", vim.log.levels.WARN)
	end
	local ok, err = pcall(function()
		if vim.api.nvim_buf_get_name(0) ~= entry.path then
			vim.cmd("silent edit " .. vim.fn.fnameescape(entry.path))
		else
			vim.cmd("normal! m'")
		end
	end)
	if not ok then
		return vim.notify("spectate: " .. tostring(err), vim.log.levels.ERROR)
	end
	entry.seen, at = true, entry
	line = line_now(entry, line or main_line(entry))
	vim.api.nvim_win_set_cursor(0, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(0))), 0 })
	vim.cmd("silent! normal! zvzz")
	local ranges = {}
	for _, hunk in ipairs(entry.hunks) do
		if hunk[4] > 0 then
			local first = line_now(entry, hunk[3])
			ranges[#ranges + 1] = { first, line_now(entry, hunk[3] + hunk[4] - 1) - first + 1 }
		end
	end
	require("spectate.view").highlight(vim.api.nvim_get_current_buf(), ranges)
end

---Move the preview to the next or previous hunk.
local function jump_hunk(step)
	local entry = ui and ui.shown
	if not ui or not entry then
		return
	end
	local line, target = vim.api.nvim_win_get_cursor(ui.preview_win)[1], nil
	for _, hunk in ipairs(entry.hunks) do
		local first = math.max(1, hunk[3])
		if step > 0 and first > line and not target or step < 0 and first < line then
			target = first
		end
	end
	if target then
		vim.api.nvim_win_set_cursor(ui.preview_win, { target, 0 })
		vim.api.nvim_win_call(ui.preview_win, function()
			vim.cmd("normal! zz")
		end)
	end
end

local function scroll(key)
	return function()
		if ui then
			vim.api.nvim_win_call(ui.preview_win, function()
				vim.cmd("normal! " .. vim.keycode(key))
			end)
		end
	end
end

function M.open()
	if ui then
		return vim.api.nvim_set_current_win(ui.list_win)
	end
	local from = vim.api.nvim_get_current_win()
	local list, preview = vim.api.nvim_create_buf(false, true), vim.api.nvim_create_buf(false, true)
	vim.bo[list].bufhidden, vim.bo[preview].bufhidden = "wipe", "wipe"
	vim.bo[list].filetype = "spectate"
	local list_at, preview_at = layout()
	local base = { relative = "editor", style = "minimal", border = config.options.border }
	local preview_win = vim.api.nvim_open_win(
		preview,
		false,
		vim.tbl_extend("error", base, preview_at, {
			footer = { { " ^d ^u scroll  n N hunk ", "SpectateDim" } },
			footer_pos = "right",
		})
	)
	local list_win = vim.api.nvim_open_win(
		list,
		true,
		vim.tbl_extend("error", base, list_at, {
			footer = { { " Enter open  f this file  q close ", "SpectateDim" } },
			footer_pos = "right",
		})
	)
	vim.wo[list_win].cursorline, vim.wo[list_win].wrap = true, false
	vim.wo[list_win].winhighlight = "CursorLine:SpectateSelected"
	vim.wo[list_win].scrolloff = 2
	ui = {
		list = list,
		preview = preview,
		list_win = list_win,
		preview_win = preview_win,
		from = from,
		rows = {},
		timer = assert(vim.uv.new_timer()),
	}

	local function map(keys, action)
		for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
			vim.keymap.set("n", key, action, { buffer = list, nowait = true, silent = true })
		end
	end
	map({ "q", "<Esc>" }, M.close)
	map({ "<CR>", "l" }, function()
		local entry = selected()
		if entry and ui then
			local line = vim.api.nvim_win_get_cursor(ui.preview_win)[1]
			M.close()
			open_file(entry, line)
		end
	end)
	map("f", function()
		local entry = selected()
		if entry and ui then
			ui.only = not ui.only and entry.path or nil
			render(entry)
		end
	end)
	map("n", function()
		jump_hunk(1)
	end)
	map("N", function()
		jump_hunk(-1)
	end)
	map("<C-d>", scroll("<C-d>"))
	map("<C-u>", scroll("<C-u>"))

	local group = vim.api.nvim_create_augroup("spectate-log", {})
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group,
		buffer = list,
		callback = function()
			local entry = selected()
			if entry and ui and entry ~= ui.shown then
				render(entry)
			end
		end,
	})
	vim.api.nvim_create_autocmd("VimResized", {
		group = group,
		callback = function()
			if ui then
				local a, b = layout()
				vim.api.nvim_win_set_config(ui.list_win, vim.tbl_extend("error", { relative = "editor" }, a))
				vim.api.nvim_win_set_config(ui.preview_win, vim.tbl_extend("error", { relative = "editor" }, b))
				render()
			end
		end,
	})
	vim.api.nvim_create_autocmd({ "WinLeave", "BufWipeout" }, {
		group = group,
		buffer = list,
		callback = function()
			vim.schedule(function()
				if ui and vim.api.nvim_get_current_win() ~= ui.list_win then
					M.close()
				end
			end)
		end,
	})
	ui.timer:start(
		5000,
		5000,
		vim.schedule_wrap(function()
			render() -- keeps the ages right
		end)
	)
	render()
end

function M.toggle()
	if ui then
		M.close()
	else
		M.open()
	end
end

---@param change spectate.Change
function M.add(change)
	local entry = change --[[@as spectate.Entry]]
	entry.seen, entry.added, entry.removed = false, 0, 0
	for _, hunk in ipairs(entry.hunks) do
		entry.added, entry.removed = entry.added + hunk[4], entry.removed + hunk[2]
	end
	entries[#entries + 1] = entry
	while #entries > config.options.log_size do
		table.remove(entries, 1)
	end
	local size = 0
	for i = #entries, 1, -1 do
		size = size + #(entries[i].old or "") + #(entries[i].new or "")
		if size > MAX_TEXT then
			entries[i].old, entries[i].new, entries[i].hunks = nil, nil, {}
		end
	end
	render()
end

---Go through the changes without opening the list.
---@param step integer
function M.go(step)
	local list = vim.tbl_filter(function(entry)
		return entry.kind ~= "deleted" and vim.uv.fs_stat(entry.path) ~= nil
	end, entries)
	if #list == 0 then
		return vim.notify("spectate: no changes yet")
	end
	local current = at and index_of(list, at)
	local target = current and current + step or #list
	if target < 1 or target > #list then
		target = math.max(1, math.min(target, #list))
	end
	local entry = list[target]
	open_file(entry)
	vim.api.nvim_echo({
		{ ("%d/%d "):format(target, #list), "SpectateUnseen" },
		{ name_of(entry) .. " ", "SpectateName" },
		{ ("+%d "):format(entry.added), "SpectateAdded" },
		{ ("-%d "):format(entry.removed), "SpectateRemoved" },
		{ age(entry.time), "SpectateDim" },
	}, false, {})
end

---For tests: the changes, oldest first.
function M.entries()
	return entries
end

return M
