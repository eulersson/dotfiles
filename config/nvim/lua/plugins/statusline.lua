-- Show how many added lines are left to stage, out of all the added ones, in a
-- strip that floats over the right end of the status bar. First for the whole
-- repo, with how much of it is staged, and then for the current file:
--   28/40 30% | 3/5
-- It has its own row so that the status bar keeps its room for the file's path.
-- Removed lines are left out to keep it short.
--
-- The file's unstaged lines come from mini.diff, so they follow the buffer while
-- typing. The rest is read from git, and only covers what is saved to disk.

-- Repos by git dir: `root`, `git_dir`, `timer`, `reading` and `again` (a read is
-- running, and another one is due), and the added lines: `unstaged`, `staged`,
-- and both by path from the root, `unstaged_files` and `staged_files`.
local repos = {}
-- Where a directory is: its `repo` and its `prefix` (path from the root).
local dirs = {}
-- What a buffer shows: its `repo` and, for files, its `path` from the root.
local buffers = {}

---------------------------------------------------------------------------------
-- The strip
---------------------------------------------------------------------------------

local ns = vim.api.nvim_create_namespace("git_counts")
-- Its `buf` and `win`, and `shown`, the buffer whose counts it has.
local strip = {}

-- The lines left to stage out of all, as { text, highlight } pairs. Empty if
-- there are no lines, and all blue if none are left.
local function count_chunks(unstaged, staged, hl)
  local total = unstaged + staged
  if total == 0 then
    return {}
  elseif unstaged == 0 then
    return { { "0/" .. total .. " ", "GitCountStaged" } }
  end
  return { { tostring(unstaged), hl }, { "/" .. total .. " ", "GitCountDim" } }
end

local function strip_chunks()
  -- Keep the counts of the buffer behind a popup, such as a picker.
  local buf = vim.api.nvim_get_current_buf()
  local in_popup = vim.api.nvim_win_get_config(0).relative ~= "" and vim.bo[buf].buftype ~= ""
  if not in_popup or not strip.shown then
    strip.shown = buf
  end
  local b = buffers[strip.shown]
  local read = b and b.repo.staged ~= nil
  if not read or vim.bo[strip.shown].filetype == "snacks_dashboard" then
    return {}
  end

  local unstaged, staged = b.repo.unstaged, b.repo.staged
  local chunks = count_chunks(unstaged, staged, "GitCountUnstaged")
  if staged > 0 then
    -- Rounded down, so that 100% means that no line is left to stage.
    local percent = math.max(1, math.floor(100 * staged / (unstaged + staged)))
    table.insert(chunks, { percent .. "% ", "GitCountStaged" })
  end

  if b.path then
    local file = b.repo.unstaged_files[b.path]
    local file_unstaged
    if file and file.conflict then
      -- In a merge conflict mini.diff has nothing to compare with and would count
      -- the whole file, so use git's count there.
      file_unstaged = file.added
    else
      local s = vim.b[strip.shown].minidiff_summary
      -- A modified line counts as an added one, like in git.
      file_unstaged = s and s.add and s.add + s.change or 0
    end
    local file_staged = b.repo.staged_files[b.path]
    -- In the text color, to tell the file from the repo.
    local file_chunks = count_chunks(file_unstaged, file_staged and file_staged.added or 0)
    if #file_chunks > 0 then
      table.insert(chunks, { "| ", "GitCountDim" })
      vim.list_extend(chunks, file_chunks)
    end
  end
  if #chunks > 0 then
    table.insert(chunks, 1, { " " }) -- keep off the text to its left
  end
  return chunks
end

-- Whether the cursor is at `row` of the screen (from 1), at `col` or to its
-- right. Unlike `screenpos()`, `winline()` and `wincol()` take into account a
-- scroll that is not on screen yet.
local function cursor_under(row, col)
  local win = vim.fn.win_screenpos(0)
  return win[1] + vim.fn.winline() - 1 == row and win[2] + vim.fn.wincol() - 1 >= col
end

local function draw()
  if vim.fn.getcmdwintype() ~= "" then -- windows can't be opened from there
    return
  end
  -- Windows belong to a tab page: start over in the current one.
  if strip.win and vim.api.nvim_win_is_valid(strip.win) then
    if vim.api.nvim_win_get_tabpage(strip.win) ~= vim.api.nvim_get_current_tabpage() then
      vim.api.nvim_win_close(strip.win, true)
    end
  end
  local open = strip.win and vim.api.nvim_win_is_valid(strip.win)

  local chunks, width = strip_chunks(), 0
  for _, chunk in ipairs(chunks) do
    width = width + vim.fn.strdisplaywidth(chunk[1])
  end
  width = math.min(width, vim.o.columns)
  local row = vim.o.lines - vim.o.cmdheight - 1 -- where the status bar is, from 0
  -- Hide it along with the status bar, and where it would cover the cursor.
  if #chunks == 0 or vim.o.laststatus == 0 or cursor_under(row, vim.o.columns - width + 1) then
    if open then
      vim.api.nvim_win_set_config(strip.win, { hide = true })
    end
    return
  end

  if not (strip.buf and vim.api.nvim_buf_is_valid(strip.buf)) then
    strip.buf = vim.api.nvim_create_buf(false, true)
  end
  vim.api.nvim_buf_set_extmark(strip.buf, ns, 0, 0, { id = 1, virt_text = chunks, virt_text_pos = "overlay" })
  local config = {
    relative = "editor",
    anchor = "SE",
    row = row,
    col = vim.o.columns,
    width = width,
    height = 1,
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 10, -- below any other popup
    hide = false,
  }
  if open then
    vim.api.nvim_win_set_config(strip.win, config)
  else
    config.noautocmd = true
    strip.win = vim.api.nvim_open_win(strip.buf, false, config)
    vim.wo[strip.win].winhighlight = "NormalFloat:Normal"
  end
end

-- Draw the strip soon, once for changes that come together.
local function redraw()
  if not strip.pending then
    strip.pending = true
    vim.schedule(function()
      strip.pending = false
      draw()
    end)
  end
end

---------------------------------------------------------------------------------
-- The counts
---------------------------------------------------------------------------------

-- Run a command without blocking; `on_done` gets its result.
local function run(cmd, opts, on_done)
  opts = vim.tbl_extend("error", opts, { text = true, timeout = 10000 })
  vim.system(cmd, opts, vim.schedule_wrap(on_done))
end

-- Run git in `dir`; `on_done` gets its output, or nil if it failed.
local function git(dir, args, on_done)
  local cmd = { "env" }
  -- Git sets these when it runs Neovim to edit a commit message, and they would
  -- make it look at that repo whatever `dir` is.
  for _, name in ipairs({ "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX" }) do
    vim.list_extend(cmd, { "-u", name })
  end
  vim.list_extend(cmd, { "git", "--no-optional-locks", "-C", dir })
  run(vim.list_extend(cmd, args), {}, function(res)
    on_done(res.code == 0 and res.stdout or nil)
  end)
end

-- Accented letters have two forms in Unicode: a single character, or a letter
-- and its marks. macOS keeps the one a file was created with, while git uses the
-- single character, so use that to compare paths.
local function composed(path)
  if vim.fn.has("mac") == 0 then
    return path
  end
  -- Only convert those letters, as iconv breaks other characters, like emoji.
  return (
    path:gsub("%a[\204\205][\128-\191\204\205]*", function(letter)
      return vim.fn.iconv(letter, "utf-8-mac", "utf-8")
    end)
  )
end

-- Count the added lines with git; `on_done` gets the total and the counts by
-- file, or nil if git failed.
local function read_diff(root, args, on_done)
  -- The algorithm is mini.diff's, so that both count the same.
  local cmd = { "diff", "--no-ext-diff", "--no-relative", "--diff-algorithm=histogram", "--numstat", "-z" }
  git(root, vim.list_extend(cmd, args), function(out)
    if not out then
      return on_done(nil)
    end
    local total, files = 0, {}
    local fields = vim.split(out, "\0", { plain = true })
    local i = 1
    while i <= #fields do
      local added, path = fields[i]:match("^(%S+)\t%S+\t(.*)$")
      if added then
        if path == "" then -- renamed: the old and the new path follow
          path = fields[i + 2]
          i = i + 2
        end
        path = composed(path)
        added = tonumber(added) or 0 -- binary files have "-"
        -- A file in conflict comes twice, first with zeros.
        files[path] = { added = added, conflict = files[path] ~= nil }
        total = total + added
      end
      i = i + 1
    end
    on_done(total, files)
  end)
end

-- Count the lines of untracked files, which `git diff` leaves out but mini.diff
-- shows as added; `on_done` gets nil if it failed.
local function read_untracked(root, on_done)
  git(root, { "ls-files", "-z", "--others", "--exclude-standard" }, function(out)
    if not out then
      return on_done(nil)
    end
    local files, lines = {}, 0
    for path in out:gmatch("[^%z]+") do
      path = root .. "/" .. path
      local stat = vim.uv.fs_lstat(path)
      if stat and stat.type == "file" then
        table.insert(files, path)
      elseif stat and stat.type == "link" then
        lines = lines + 1 -- git stores a link as one line, its target
      end
    end
    if #files == 0 then
      return on_done(lines)
    end
    local cmd = { "xargs", "-0", "grep", "-Ihc", "-e", "", "--" } -- `-I` skips binary files
    run(cmd, { env = { LC_ALL = "C" }, stdin = table.concat(files, "\0") }, function(res)
      for count in res.stdout:gmatch("%d+") do
        lines = lines + tonumber(count)
      end
      -- Its exit code is no help, as grep fails for an empty file.
      on_done(res.code ~= 124 and lines or nil) -- 124: timed out
    end)
  end)
end

local function read_repo(repo)
  if repo.reading then -- one at a time, so slow reads don't pile up
    repo.again = true
    return
  end
  repo.reading = true
  local pending, untracked = 3, nil
  local unstaged, unstaged_files, staged, staged_files
  local function on_read()
    pending = pending - 1
    if pending > 0 then
      return
    end
    repo.reading = false
    if unstaged and staged and untracked then
      repo.unstaged, repo.unstaged_files = unstaged + untracked, unstaged_files
      repo.staged, repo.staged_files = staged, staged_files
      redraw()
    else -- keep the last counts, unless the repo is gone
      dirs = {}
      git(repo.root, { "rev-parse", "--git-dir" }, function(out)
        if not out then
          for buf, b in pairs(buffers) do
            buffers[buf] = b.repo ~= repo and b or nil
          end
          redraw()
        end
      end)
    end
    if repo.again then
      repo.again = false
      read_repo(repo)
    end
  end
  read_diff(repo.root, {}, function(total, files)
    unstaged, unstaged_files = total, files
    on_read()
  end)
  read_diff(repo.root, { "--cached" }, function(total, files)
    staged, staged_files = total, files
    on_read()
  end)
  read_untracked(repo.root, function(lines)
    untracked = lines
    on_read()
  end)
end

-- Read the repo's counts soon, once for changes that come together.
local function refresh(repo)
  repo.timer:start(
    100,
    0,
    vim.schedule_wrap(function()
      read_repo(repo)
    end)
  )
end

-- Refresh when the index changes (staging) or HEAD moves (commit, reset,
-- checkout), which git records in `logs/HEAD`. Watching the index alone is not
-- enough: a commit writes it before the message is edited, while HEAD still is
-- the old one.
local function watch(repo)
  local logs = repo.git_dir .. "/logs"
  local function watch_logs()
    if repo.logs_event or not vim.uv.fs_stat(logs) then -- no `logs` before the first commit
      return
    end
    repo.logs_event = vim.uv.new_fs_event()
    repo.logs_event:start(logs, {}, function(_, filename)
      if filename == "HEAD" then
        refresh(repo)
      end
    end)
  end
  watch_logs()
  repo.git_dir_event = vim.uv.new_fs_event()
  repo.git_dir_event:start(repo.git_dir, {}, function(_, filename)
    if filename == "logs" then
      watch_logs()
    end
    if filename == "logs" or filename == "index" then
      refresh(repo)
    end
  end)
end

-- Find the repo of `dir`; `on_done` gets its entry in `dirs`, or nil.
local function find_repo(dir, on_done)
  if dirs[dir] then
    return on_done(dirs[dir])
  end
  local args = { "rev-parse", "--path-format=absolute", "--git-dir", "--show-toplevel", "--show-prefix" }
  git(dir, args, function(out)
    local git_dir, root, prefix = (out or ""):match("^([^\n]+)\n([^\n]+)\n([^\n]*)")
    if git_dir then
      if not repos[git_dir] then
        repos[git_dir] = { git_dir = git_dir, root = root, timer = vim.uv.new_timer() }
        watch(repos[git_dir])
      end
      dirs[dir] = { repo = repos[git_dir], prefix = prefix }
    end
    on_done(dirs[dir])
  end)
end

-- Link the buffer to its repo, or to the one of the working directory if it is
-- not a file, like lualine's branch does, and read the repo's counts.
local function update(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  -- Resolve symlinks, so a file is looked up in the repo that holds it.
  local file = vim.bo[buf].buftype == "" and vim.uv.fs_realpath(vim.api.nvim_buf_get_name(buf))
  find_repo(file and vim.fs.dirname(file) or vim.fn.getcwd(), function(found)
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    buffers[buf] = nil
    if found then
      local path = file and composed(found.prefix .. vim.fs.basename(file))
      buffers[buf] = { repo = found.repo, path = path or nil }
      refresh(found.repo)
    end
    redraw()
  end)
end

local function setup()
  local group = vim.api.nvim_create_augroup("git_counts", { clear = true })
  local function on(events, callback, pattern)
    vim.api.nvim_create_autocmd(events, { group = group, pattern = pattern, callback = callback })
  end
  -- Entering a buffer also catches what has no event of its own, such as files
  -- added from an explorer.
  on({ "BufEnter", "BufWritePost", "BufFilePost", "FileChangedShellPost" }, function(ev)
    update(ev.buf)
  end)
  -- Files may have changed outside Neovim or in a terminal (see LazyVim's
  -- `checktime` autocmd, which reloads them on the same events).
  on({ "FocusGained", "TermClose", "TermLeave", "DirChanged" }, function()
    update(vim.api.nvim_get_current_buf())
  end)
  on("BufWipeout", function(ev)
    buffers[ev.buf] = nil
    if strip.shown == ev.buf then
      strip.shown = nil
    end
  end)
  on("User", redraw, "MiniDiffUpdated")
  on("OptionSet", redraw, { "laststatus", "cmdheight" })
  on({ "CursorMoved", "CursorMovedI", "VimResized", "TabEnter", "WinClosed" }, redraw)
  update(vim.api.nvim_get_current_buf())
end

return {
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      -- The strip replaces LazyVim's counts of the current file.
      opts.sections.lualine_x = vim.tbl_filter(function(component)
        return component[1] ~= "diff"
      end, opts.sections.lualine_x)
      setup()
    end,
  },
  {
    -- Show small messages, such as the one after saving, above the strip. They
    -- would cover it for two seconds.
    "folke/noice.nvim",
    opts = { views = { mini = { position = { row = -2 } } } },
  },
}
