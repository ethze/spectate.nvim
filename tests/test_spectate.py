"""Run with: make test. Starts real headless Neovim instances, never your own."""
import os
import subprocess
import tempfile
import time
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Follow(unittest.TestCase):
    OPTS = "interval_ms = 50, idle_ms = 500, step_ms = 300, highlight_ms = 1200, reload_ms = 100"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = os.path.realpath(tmp.name)
        self.project = os.path.join(self.tmp, "it's a project")
        os.makedirs(self.path("sub"))
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "NVIM"))}
        self.env.update(XDG_STATE_HOME=self.tmp + "/state", XDG_RUNTIME_DIR=self.tmp, HOME=self.tmp,
                        NVIM_LOG_FILE=self.tmp + "/log")
        self.socket = self.tmp + "/s"
        for name in ("a.txt", "b.txt", "sub/ünï c.txt"):
            self.write(name, "".join("%s %d\n" % (name, i) for i in range(1, 51)))
        self.write(".gitignore", "ignored\n")

    # Helpers

    def path(self, name):
        return os.path.join(self.project, name)

    def write(self, name, text):
        with open(self.path(name), "w") as f:
            f.write(text)

    def read(self, name, mode="r"):
        with open(self.path(name), mode) as f:
            return f.read()

    def insert(self, name, line, count=1):
        lines = self.read(name).splitlines(True)
        lines[line - 1:line - 1] = ["NEW\n"] * count
        self.write(name, "".join(lines))

    def git(self, *args):
        return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=self.project,
                              env=self.env, check=True, capture_output=True, text=True).stdout

    def repo(self, cwd=None, opts=OPTS):
        self.git("init", "-q", "-b", "main")
        self.git("add", "-A")
        self.git("commit", "-qm", "x")
        self.start(cwd, opts)
        self.until(lambda: self.lua("(require('spectate.watch').info() or {}).ready") == "true")

    def start(self, cwd=None, opts=OPTS):
        lua = ("lua notes = {}; vim.notify = function(m) table.insert(notes, m) end; "
               "require('spectate').setup({ %s })" % opts)
        self.nvim = subprocess.Popen(
            ["nvim", "--clean", "--headless", "-n", "--listen", self.socket, "--cmd", "set rtp^=" + ROOT, "-c", lua],
            cwd=cwd or self.project, env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL)
        self.addCleanup(self.stop, self.nvim)
        self.until(lambda: self.lua("require('spectate').is_started()") == "true")

    def stop(self, process):
        process.kill()
        process.wait()

    def expr(self, expr):
        return subprocess.run(["nvim", "--server", self.socket, "--remote-expr", expr], env=self.env,
                              capture_output=True, text=True).stdout.strip()

    def lua(self, code):
        return self.expr("luaeval('tostring(%s)')" % code.replace("'", "''"))

    def notes(self):
        return self.lua("vim.inspect(notes)")

    def where(self):
        return self.expr("expand('%:t') . ':' . line('.')")

    def marks(self):
        return self.lua("#vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace('spectate'), 0, -1, {})")

    def until(self, check, seconds=4):
        end = time.time() + seconds
        while time.time() < end:
            if check():
                return
            time.sleep(0.03)
        self.fail("timed out; at %s, notes %s" % (self.where(), self.notes()))

    def stays(self, where=":1", seconds=0.7):
        time.sleep(seconds)
        self.assertEqual(self.where(), where)
        self.assertEqual(self.notes(), "{}")

    # Finding changes

    def test_jumps_and_highlights(self):
        self.repo()
        self.insert("sub/ünï c.txt", 30, 3)
        self.until(lambda: self.where() == "ünï c.txt:30")
        self.assertEqual(self.marks(), "3")
        self.until(lambda: self.marks() == "0")

    def test_second_edit_only_shows_the_new_lines(self):
        self.repo()
        self.insert("a.txt", 10, 5)
        self.until(lambda: self.where() == "a.txt:10")
        self.insert("a.txt", 40, 2)
        self.until(lambda: self.where() == "a.txt:40")
        self.assertEqual(self.marks(), "2")
        self.assertEqual(self.expr("getline('.')"), "NEW")

    def test_new_file(self):
        self.repo()
        self.write("new.txt", "a\nb\n")
        self.until(lambda: self.where() == "new.txt:1")
        self.assertEqual(self.marks(), "2")

    def test_removed_lines(self):
        self.repo()
        self.write("a.txt", "".join(self.read("a.txt").splitlines(True)[:20] + ["end\n"]))
        self.until(lambda: self.where() == "a.txt:21")

    def test_reverted_file(self):
        self.repo()
        self.insert("a.txt", 10)
        self.until(lambda: self.where() == "a.txt:10")
        self.insert("b.txt", 20)
        self.until(lambda: self.where() == "b.txt:20")
        self.git("checkout", "-q", "a.txt")
        self.until(lambda: self.where().startswith("a.txt"))

    def test_several_files_in_the_order_they_changed(self):
        self.repo()
        self.insert("b.txt", 20)
        time.sleep(0.02)
        self.insert("a.txt", 10)
        self.until(lambda: self.where() == "b.txt:20")
        self.until(lambda: self.where() == "a.txt:10")

    def test_repository_without_commits(self):
        self.git("init", "-q")
        self.start()
        self.until(lambda: self.lua("(require('spectate.watch').info() or {}).ready") == "true")
        self.insert("a.txt", 10)
        self.until(lambda: self.where() == "a.txt:10")

    def test_staged_changes(self):
        self.repo()
        self.insert("a.txt", 10)
        self.git("add", "-A")
        self.until(lambda: self.where() == "a.txt:10")
        self.write("new.txt", "a\nb\n")
        self.git("add", "-A")
        self.until(lambda: self.where() == "new.txt:1")
        self.assertEqual(self.marks(), "2")

    def test_edit_right_after_a_commit(self):
        self.repo()
        self.insert("a.txt", 10)
        self.git("commit", "-qam", "y")
        self.insert("b.txt", 20)
        self.until(lambda: self.where() == "b.txt:20")

    # Not showing what the agent did not do

    def test_changes_from_before_are_not_shown(self):
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-qm", "x")
        self.insert("a.txt", 10)
        self.start()
        self.stays()

    def test_own_saves_are_not_shown(self):
        self.repo()
        self.expr("execute('edit a.txt | 5 | normal! dd')")
        self.expr("execute('write | edit b.txt | 7')")
        self.stays("b.txt:7")
        self.insert("a.txt", 30)
        self.until(lambda: self.where() == "a.txt:30")

    def test_switching_branch_and_committing(self):
        self.repo()
        self.git("checkout", "-qb", "other")
        self.insert("a.txt", 10)
        self.until(lambda: self.where() == "a.txt:10")
        self.expr("execute('enew')")
        self.git("commit", "-qam", "y")
        self.git("checkout", "-q", "main")
        time.sleep(0.3)
        self.git("checkout", "-q", "other")
        self.stays()

    def test_temporary_file_of_an_atomic_save(self):
        self.repo()
        temporary = "a.txt.tmp.1706589.dde9d1d7a268"
        self.write(temporary, "NEW\n" + self.read("a.txt"))
        self.stays()
        os.replace(self.path(temporary), self.path("a.txt"))
        self.until(lambda: self.where() == "a.txt:1")
        self.assertEqual(self.lua("vim.fn.bufexists('%s')" % temporary), "0")

    def test_ignored_binary_and_touched_files(self):
        self.repo()
        self.write("ignored", "x\n")
        self.write("yarn.lock", "x\n")
        self.write("binary", "\0\1\2")
        os.utime(self.path("a.txt"))
        self.stays()

    def test_files_outside_the_current_folder(self):
        self.repo(cwd=self.path("sub"))
        self.insert("a.txt", 10)
        self.stays()
        self.insert("sub/ünï c.txt", 5)
        self.until(lambda: self.where() == "ünï c.txt:5")

    # Not disturbing the user

    def test_does_not_move_while_typing(self):
        self.repo()
        self.expr("nvim_input('ihello')")
        self.until(lambda: self.expr("mode()") == "i")
        self.insert("a.txt", 10)
        self.until(lambda: "Changed: a.txt" in self.notes())
        self.assertEqual(self.expr("getline(1)"), "hello")

    def test_keeps_unsaved_changes(self):
        self.repo()
        self.expr("execute('edit a.txt')")
        self.expr("setline(1, 'MINE')")
        self.insert("a.txt", 10)
        self.until(lambda: "unsaved" in self.notes())
        self.assertEqual(self.expr("getline(1)"), "MINE")

    def test_turning_off_and_on(self):
        self.repo()
        self.expr("execute('Spectate disable')")
        self.insert("a.txt", 10)
        time.sleep(0.5)
        self.assertEqual(self.where(), ":1")
        self.expr("execute('Spectate')")
        self.until(lambda: self.lua("(require('spectate.watch').info() or {}).ready") == "true")
        self.insert("b.txt", 20)
        self.until(lambda: self.where() == "b.txt:20")

    # The log

    def names(self):
        return self.lua("table.concat(vim.tbl_map(function(e) return vim.fs.basename(e.path) .. ' ' .. e.kind .. "
                        "' +' .. e.added .. ' -' .. e.removed end, require('spectate.log').entries()), ', ')")

    def three_changes(self):
        self.repo()
        self.insert("a.txt", 10, 2)
        self.until(lambda: "a.txt" in self.names())
        self.write("new.txt", "one\ntwo\n")
        self.until(lambda: "new.txt" in self.names())
        os.unlink(self.path("b.txt"))
        self.until(lambda: "b.txt" in self.names())

    def test_log_records_changes(self):
        self.three_changes()
        self.assertEqual(self.names(), "a.txt edit +2 -0, new.txt new +2 -0, b.txt deleted +0 -50")
        time.sleep(0.3)  # a deleted file is reported once
        self.assertEqual(self.names().count("deleted"), 1)

    def test_log_window(self):
        self.three_changes()
        self.expr("execute('enew | Spectate log')")
        rows = self.expr("join(getline(1, '$'), '|')").split("|")
        self.assertRegex(rows[0], r"b.txt +deleted +now")
        self.assertRegex(rows[1], r"new.txt +new \+2 +now")
        self.assertRegex(rows[2], r"a.txt +\+2 +now")
        self.assertEqual(self.lua("vim.tbl_count(vim.api.nvim_list_wins())"), "3")
        self.assertIn("b.txt 1", self.expr("join(map(getbufinfo({'bufloaded': 1}), 'getbufline(v:val.bufnr, 1)[0]'), '|')"))
        self.expr("nvim_input('jj')")
        self.until(lambda: self.expr("line('.')") == "3")
        self.expr("nvim_input('<CR>')")
        self.until(lambda: self.where() == "a.txt:10")
        self.assertEqual(self.expr("winnr('$')"), "1")
        self.assertEqual(self.marks(), "2")

    def test_log_keeps_the_selected_change_when_new_ones_arrive(self):
        self.three_changes()
        self.expr("execute('Spectate log')")
        self.expr("nvim_input('j')")
        self.until(lambda: self.expr("line('.')") == "2")
        self.write("later.txt", "x\n")
        self.until(lambda: self.expr("line('.')") == "3")
        self.assertIn("new.txt", self.expr("getline('.')"))
        self.assertIn("later.txt", self.expr("getline(1)"))
        self.expr("nvim_input('f')")
        self.until(lambda: self.expr("line('$')") == "1")
        self.expr("nvim_input('q')")
        self.until(lambda: self.expr("&filetype") != "spectate")
        self.assertEqual(self.lua("#vim.api.nvim_list_wins()"), "1")

    def test_opening_an_old_change_finds_the_line_as_it_is_now(self):
        self.repo()
        self.insert("a.txt", 30)
        self.until(lambda: self.where() == "a.txt:30")
        self.insert("a.txt", 5, 4)
        self.until(lambda: self.where() == "a.txt:5")
        self.expr("execute('Spectate log')")
        self.expr("nvim_input('j')")
        self.until(lambda: self.expr("line('.')") == "2")
        self.expr("nvim_input('<CR>')")
        self.until(lambda: self.where() == "a.txt:34")
        self.assertEqual(self.expr("getline('.')"), "NEW")

    def test_prev_and_next(self):
        self.three_changes()
        self.expr("execute('Spectate prev')")
        self.assertEqual(self.where(), "new.txt:1")
        self.expr("execute('Spectate prev')")
        self.assertEqual(self.where(), "a.txt:10")
        self.expr("execute('Spectate prev')")
        self.assertEqual(self.where(), "a.txt:10")
        self.expr("execute('Spectate next')")
        self.assertEqual(self.where(), "new.txt:1")

    def test_empty_log(self):
        self.repo()
        self.expr("execute('Spectate log')")
        self.assertIn("No changes yet", self.expr("getline(1)"))
        self.expr("nvim_input('<CR>fnNq')")
        self.until(lambda: self.lua("#vim.api.nvim_list_wins()") == "1")

    def test_log_size(self):
        self.repo(opts=self.OPTS + ", log_size = 2")
        for name in ("1", "2", "3"):
            self.write(name, "x\n")
            self.until(lambda: "%s new" % name in self.names())
        self.assertEqual(self.names(), "2 new +1 -0, 3 new +1 -0")

    # The rest

    def test_repository_is_not_written(self):
        self.repo()

        def files():
            return {os.path.join(d, f): self.read(os.path.join(d, f), "rb")
                    for d, _, names in os.walk(self.path(".git")) for f in names}
        before = files()
        self.insert("a.txt", 10)
        self.write("new.txt", "x\n")
        self.until(lambda: self.where() == "new.txt:1")
        self.assertEqual(files(), before)

    def test_changing_directory(self):
        self.git("init", "-q")
        self.start(cwd=self.tmp)
        self.until(lambda: "not in a git" in self.lua("require('spectate').status()"))
        self.expr("chdir('%s')" % self.project.replace("'", "''"))
        self.until(lambda: self.lua("(require('spectate.watch').info() or {}).ready") == "true")
        self.insert("a.txt", 10)
        self.until(lambda: self.where() == "a.txt:10")

    def test_reloads_visible_files_without_git(self):
        self.start()
        self.expr("execute('edit a.txt')")
        self.write("a.txt", "from elsewhere\n")
        self.until(lambda: self.expr("getline(1)") == "from elsewhere")

    def test_unknown_option(self):
        self.start()
        self.assertIn("unknown option", self.lua("select(2, pcall(require('spectate').setup, { nope = 1 }))"))


if __name__ == "__main__":
    unittest.main()
