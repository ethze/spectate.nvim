-- Finds files that changed on disk by asking git, whoever changed them.
--
-- Every interval: `git status` lists the files that differ from the last commit.
-- A file counts as changed when its time or size differs from the previous round.
-- The previous text is kept in memory, so only the lines that are new since then
-- are reported. Nothing is written to the repository.
local config = require("spectate.config")

local M = {}
local MAX_BYTES = 1024 * 1024 -- larger files are shown without line numbers
local MAX_FILES = 2000 -- keep the text of at most this many files

---@class spectate.State
---@field cwd string
---@field root string
---@field head? string commit and branch of the previous round
---@field files table<string, { stamp: string, text: string? }> changed files by path
---@field gone table<string, boolean> deleted files

---@type spectate.State?
local state
local own = {} ---@type table<string, string> files saved by this Neovim: path -> stamp
local generation = 0 -- raised on every start and stop, so late answers are dropped
local timer

local function stamp(path)
	local stat = vim.uv.fs_stat(path)
	if stat and stat.type == "file" then
		return ("%d.%d.%d.%d"):format(stat.mtime.sec, stat.mtime.nsec, stat.size, stat.ino), stat
	end
end

local function read(path, size)
	if size > MAX_BYTES then
		return nil
	end
	local file = io.open(path, "rb")
	local text = file and file:read("*a")
	if file then
		file:close()
	end
	return text
end

local function is_binary(text)
	return text:sub(1, 8000):find("\0", 1, true) ~= nil
end

---@class spectate.Change
---@field path string
---@field kind "edit"|"new"|"deleted"
---@field time number seconds since 1970
---@field old string? text before; nil when the file is new or too large
---@field new string? text after; nil when the file is deleted or too large
---@field hunks integer[][] { old first line, old count, new first line, new count }

---@return integer[][]
function M.hunks(old, new)
	local diff = vim.text and vim.text.diff or vim.diff
	return diff(old, new, { result_type = "indices", algorithm = "histogram" }) or {}
end

---Lines of the new text that are not in the old one, largest block first.
---@param change spectate.Change
---@return integer[][] { first line, number of lines }, count -1 = to the end of the file
function M.ranges(change)
	if change.kind == "new" then
		return { { 1, -1 } }
	end
	local out = {}
	for _, hunk in ipairs(change.hunks) do
		-- For removed lines git counts from the line before them
		out[#out + 1] = { math.max(1, hunk[3]), hunk[4] }
	end
	table.sort(out, function(a, b)
		return a[2] > b[2] or a[2] == b[2] and a[1] < b[1]
	end)
	return out[1] and out or { { 1, 0 } }
end

local function git(cwd, args, on_done)
	local cmd = vim.list_extend({ "git", "--no-optional-locks", "--literal-pathspecs" }, args)
	local ok = pcall(vim.system, cmd, { cwd = cwd, timeout = 10000 }, function(res)
		vim.schedule(function()
			on_done(res.code == 0 and res.stdout or nil)
		end)
	end)
	if not ok then
		vim.schedule(on_done)
	end
end

---Parse `git status --porcelain=v2 --branch -z`.
---@return string head, table<string, boolean> paths relative to the root -> is new (untracked)
function M.parse(output)
	local head, paths = {}, {}
	for entry in output:gmatch("[^%z]+") do
		local kind = entry:sub(1, 1)
		if vim.startswith(entry, "# branch.oid") or vim.startswith(entry, "# branch.head") then
			head[#head + 1] = entry
		elseif kind == "?" then
			-- Agents save through "name.tmp.<pid>.<id>" and rename it right after
			if not entry:find("%.tmp%.%d+%.%x+$") then
				paths[entry:sub(3)] = true
			end
		elseif kind == "1" then
			paths[entry:match("^1 %S+ %S+ %S+ %S+ %S+ %S+ %S+ (.*)$")] = false
		elseif kind == "u" then
			paths[entry:match("^u %S+ %S+ %S+ %S+ %S+ %S+ %S+ %S+ %S+ (.*)$")] = false
		end
	end
	return table.concat(head, "\n"), paths
end

local function ignored(name)
	for _, glob in ipairs(config.options.ignore) do
		if vim.glob.to_lpeg(glob):match(name) or vim.glob.to_lpeg(glob):match(vim.fs.basename(name)) then
			return true
		end
	end
	return false
end

---Compare with the previous round and report what changed.
---@param current spectate.State
---@param output string
---@param on_change fun(change: spectate.Change)
---@param on_done fun()
local function compare(current, output, on_change, on_done)
	local head, paths = M.parse(output)
	local first, moved = current.head == nil, current.head ~= head
	current.head = head

	-- Files that were changed before but now equal the last commit again. After a
	-- commit, pull, or branch switch that is git's doing, otherwise it is an edit.
	local clean = {}
	for path in pairs(current.files) do
		local name = path:sub(#current.root + 2)
		if paths[name] == nil then
			clean[name] = true
			paths[name] = false
		end
	end

	local changes, files, gone, count, waiting = {}, {}, {}, 0, 1
	local function finish()
		waiting = waiting - 1
		if waiting > 0 then
			return
		end
		current.files, current.gone = files, gone
		table.sort(changes, function(a, b)
			return a.time < b.time or a.time == b.time and a.path < b.path
		end)
		for _, change in ipairs(changes) do
			on_change(change)
		end
		on_done()
	end

	for name, untracked in pairs(paths) do
		local path = current.root .. "/" .. name
		local before = current.files[path]
		local now, stat = stamp(path)
		local ours = own[path] ~= nil and own[path] == now
		own[path] = nil
		local quiet = first or moved and clean[name] or ours or ignored(name)

		if now and before and before.stamp == now then
			files[path] = not clean[name] and before or nil
			count = count + 1
		elseif now or not vim.uv.fs_lstat(path) then
			local text
			if now and stat then
				count = count + 1
				text = count <= MAX_FILES and read(path, stat.size) or nil
				files[path] = not clean[name] and { stamp = now, text = text } or nil
			else
				quiet = quiet or current.gone[path]
				gone[path] = true
			end

			local time = stat and stat.mtime.sec + stat.mtime.nsec / 1e9
			if not time then
				local sec, usec = vim.uv.gettimeofday()
				time = sec + usec / 1e6
			end
			---@param old string? previous text
			---@param known boolean there was a previous version
			local function add(old, known)
				if (old and is_binary(old)) or (text and is_binary(text)) then
					return
				end
				local kind = not now and "deleted" or known and "edit" or "new"
				local hunks = {}
				if (old or not known) and (text or not now) then
					hunks = M.hunks(old or "", text or "")
					if #hunks == 0 and kind == "edit" then
						return -- touched, but the text is the same
					end
				end
				changes[#changes + 1] = { path = path, kind = kind, time = time, old = old, new = text, hunks = hunks }
			end
			if not quiet and (before or untracked) then
				add(before and before.text, before ~= nil)
			elseif not quiet then
				-- It was unchanged until now, so the last commit has the previous text
				waiting = waiting + 1
				git(current.root, { "cat-file", "--filters", "HEAD:" .. name }, function(old)
					add(old, old ~= nil) -- not in the last commit: a new, staged file
					finish()
				end)
			end
		end
	end
	finish()
end

---@param on_change fun(change: spectate.Change)
function M.start(on_change)
	M.stop()
	generation = generation + 1
	local mine = generation
	timer = timer or assert(vim.uv.new_timer())
	local cwd = vim.uv.fs_realpath(vim.fn.getcwd())
	if not cwd then
		return
	end

	local function round()
		local current = state
		if mine ~= generation or not current then
			return
		end
		local began = vim.uv.now()
		local args =
			{ "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--no-renames", "--", "." }
		git(current.cwd, args, function(output)
			if mine ~= generation then
				return
			end
			local function again()
				if mine == generation then
					-- In a slow repository, spend at most about a tenth of the time on this
					local wait = math.max(config.options.interval_ms, (vim.uv.now() - began) * 10)
					timer:start(wait, 0, vim.schedule_wrap(round))
				end
			end
			if output then
				compare(current, output, on_change, again)
			else
				again()
			end
		end)
	end

	git(cwd, { "rev-parse", "--show-toplevel" }, function(root)
		if mine == generation and root then
			state = { cwd = cwd, root = (root:gsub("\n$", "")), files = {}, gone = {} }
			round()
		end
	end)
end

function M.stop()
	generation = generation + 1
	state, own = nil, {}
	if timer then
		timer:stop()
	end
end

---This Neovim saved the file: do not report it as somebody else's change.
function M.saved(path)
	path = vim.uv.fs_realpath(path)
	if state and path then
		own[path] = stamp(path)
	end
end

---The repository being watched, or nil. `ready` once the first round is done.
function M.info()
	return state and { root = state.root, cwd = state.cwd, ready = state.head ~= nil } or nil
end

return M
