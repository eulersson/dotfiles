return {
  {
    -- Let mini.diff stage lines from new/untracked files with `gh`.
    --
    -- mini.diff's git source diffs the buffer against git's index. When git has
    -- no index content for a file (untracked, or unstaged again), it unsets the
    -- reference text and `gh` errors with "Buffer has no reference text". This
    -- adds a custom source, tried before the git source, that uses the file's
    -- index content as reference, or an empty one when there is none (so every
    -- line shows as "added" and is stageable). It claims tracked files too:
    -- mini.diff picks a buffer's source only once, so a file that was staged
    -- when its buffer opened and is unstaged later would otherwise stay on the
    -- git source with no reference. Ignored files and files inside `.git` fall
    -- through to the default git source, unchanged.
    "mini.diff",
    opts = function(_, opts)
      local MiniDiff = require("mini.diff")
      local git_source = MiniDiff.gen_source.git()

      -- Run git in `cwd`; return exit code and trimmed stdout.
      local function git(cwd, args)
        local out = vim.fn.system(vim.list_extend({ "git", "-C", cwd }, args))
        return vim.v.shell_error, vim.trim(out)
      end

      -- Resolve symlinks like mini.diff's git source does, so a symlinked file
      -- is looked up in the repo that actually holds it.
      local function buf_path(buf_id)
        return vim.loop.fs_realpath(vim.api.nvim_buf_get_name(buf_id)) or ""
      end

      -- Per-buffer index watchers so the gutter refreshes after staging.
      local watchers = {}
      local function stop_watch(buf_id)
        local w = watchers[buf_id]
        if not w then
          return
        end
        watchers[buf_id] = nil
        pcall(function()
          w.timer:stop()
          w.timer:close()
        end)
        pcall(function()
          w.fs_event:stop()
          w.fs_event:close()
        end)
      end

      -- Put the new index content in Diffview's index pane too, if it has one for
      -- the file. Diffview only looks for changes every second, and it keeps
      -- showing the old content if the file is open in two of its tabs. A pane
      -- with edits of its own is left alone.
      local function refresh_pane(pane, text)
        for _, buf_id in ipairs(vim.api.nvim_list_bufs()) do
          if vim.api.nvim_buf_get_name(buf_id) == pane and not vim.bo[buf_id].modified then
            local lines = vim.split(text:gsub("\n$", ""), "\n")
            vim.api.nvim_buf_set_lines(buf_id, 0, -1, false, lines)
            vim.bo[buf_id].modified = false
            for _, win in ipairs(vim.fn.win_findbuf(buf_id)) do
              vim.api.nvim_win_call(win, vim.cmd.diffupdate)
            end
          end
        end
      end

      -- Read the file's index blob into the reference, or an empty reference if
      -- the index has none (untracked). Async, so an index change with many
      -- buffers open does not block the editor; `text` turns CRLF into LF like
      -- the git source does. A read is dropped if a newer one was started or
      -- the buffer was detached meanwhile.
      local ref_seq = {}
      local function refresh_ref(buf_id, dir, base, pane)
        local seq = (ref_seq[buf_id] or 0) + 1
        ref_seq[buf_id] = seq
        local cmd = { "git", "-C", dir, "show", ":0:./" .. base }
        vim.system(
          cmd,
          { text = true },
          vim.schedule_wrap(function(res)
            if ref_seq[buf_id] ~= seq or not vim.api.nvim_buf_is_valid(buf_id) then
              return
            end
            pcall(MiniDiff.set_ref_text, buf_id, res.code == 0 and res.stdout or "")
            if res.code == 0 then
              refresh_pane(pane, res.stdout)
            end
          end)
        )
      end

      -- Watch `.git` for `index` changes, mirroring mini.diff's git source, so
      -- staging via `gh` (or externally) live-updates the reference and gutter.
      local function start_watch(buf_id, git_dir, dir, base, pane)
        stop_watch(buf_id)
        local fs_event, timer = vim.loop.new_fs_event(), vim.loop.new_timer()
        local on_index = vim.schedule_wrap(function()
          refresh_ref(buf_id, dir, base, pane)
        end)
        fs_event:start(git_dir, { recursive = false }, function(_, filename)
          if filename ~= "index" then
            return
          end
          timer:stop() -- debounce during incremental staging
          timer:start(50, 0, on_index)
        end)
        watchers[buf_id] = { fs_event = fs_event, timer = timer }
      end

      local index_source = {
        name = "git_index",
        attach = function(buf_id)
          local path = buf_path(buf_id)
          if path == "" or vim.fn.filereadable(path) == 0 then
            return false
          end
          local dir = vim.fn.fnamemodify(path, ":h")
          local base = vim.fn.fnamemodify(path, ":t")
          local args = { "rev-parse", "--path-format=absolute", "--git-dir", "--is-inside-work-tree", "--show-prefix" }
          local code, out = git(dir, args)
          if code ~= 0 then
            return false -- not a git repo
          end
          local git_dir, in_tree, prefix = unpack(vim.split(out, "\n"))
          if in_tree ~= "true" then
            return false -- inside `.git` (e.g. COMMIT_EDITMSG)
          end
          -- Tracked files are never reported, even if a pattern matches them.
          if git(dir, { "check-ignore", "-q", "--", base }) == 0 then
            return false -- ignored: `git add` would refuse to stage it
          end
          local pane = "diffview://" .. git_dir .. "/:0:/" .. (prefix or "") .. base
          start_watch(buf_id, git_dir, dir, base, pane)
          refresh_ref(buf_id, dir, base, pane)
          return true
        end,
        detach = function(buf_id)
          stop_watch(buf_id)
          ref_seq[buf_id] = nil
        end,
        apply_hunks = function(buf_id, hunks)
          local path = buf_path(buf_id)
          local dir = vim.fn.fnamemodify(path, ":h")
          local base = vim.fn.fnamemodify(path, ":t")
          -- Give an untracked file an index entry so the patch can be applied
          -- to it (a no-op for files already in the index), then reuse the git
          -- source's patch machinery to stage the hunks. The index watcher
          -- refreshes the reference once `git apply` finishes.
          git(dir, { "add", "--intent-to-add", "--", base })
          git_source.apply_hunks(buf_id, hunks)
        end,
      }

      opts.source = { index_source, git_source }
      return opts
    end,
  },
  {
    "sindrets/diffview.nvim",
    lazy = false,
    keys = {
      { "<leader>gv", "<cmd>DiffviewOpen<cr>", desc = "Diffview Open" },
      { "<leader>gi", "<cmd>DiffviewFileHistory<cr>", desc = "Diffview File History" },
    },
    opts = {
      keymaps = {
        -- Diffview only maps `-` in the file panel; map it in the diff panes too.
        view = {
          {
            "n",
            "-",
            function()
              require("diffview.actions").toggle_stage_entry()
            end,
            { desc = "Stage / unstage file" },
          },
        },
      },
    },
    config = function(_, opts)
      require("diffview").setup(opts)

      -- Diffview leaves the index pane of a new file empty, and decides so only
      -- when it first lists the file. Decide it again on each update, so that
      -- the lines staged since then show up (or go away, if unstaged).
      local FileEntry = require("diffview.scene.file_entry").FileEntry
      local validate_stage_buffers = FileEntry.validate_stage_buffers
      function FileEntry:validate_stage_buffers(...)
        for _, side in ipairs({ "a", "b" }) do
          local file = self.layout[side] and self.layout[side].file
          local ok, empty = pcall(self.layout.should_null, file and file.rev, self.status, side)
          if file and ok and file.nulled ~= empty then
            file:dispose_buffer()
            file.nulled = empty
            file.binary = nil -- it takes a missing file for a binary one
          end
        end
        return validate_stage_buffers(self, ...)
      end
    end,
  },
  {
    "juacker/git-link.nvim",
    opts = {
      -- Optional: Add custom URL rules for your Git hosting platform
      url_rules = {
        -- GitLab
        {
          pattern = "^git@([^:]+):(.+)%.git$",
          replace = "https://%1/%2",
          format_url = function(base_url, params)
            -- For single line
            if params.start_line == params.end_line then
              -- Generates GitLab URLs: https://host/project/-/blob/branch/path?ref_type=heads#L6
              return string.format(
                "%s/-/blob/%s/%s?ref_type=heads#L%d",
                base_url,
                params.branch,
                params.file_path,
                params.start_line
              )
            else
              -- For line ranges - GitLab uses dash to separate line ranges
              return string.format(
                "%s/-/blob/%s/%s?ref_type=heads#L%d-%d",
                base_url,
                params.branch,
                params.file_path,
                params.start_line,
                params.end_line
              )
            end
          end,
        },
      },
    },
    keys = {
      {
        "<leader>gu",
        function()
          require("git-link.main").copy_line_url()
        end,
        desc = "Copy code link to clipboard",
        mode = { "n", "x" },
      },
      {
        "<leader>gp",
        function()
          require("git-link.main").open_line_url()
        end,
        desc = "Open code link in browser",
        mode = { "n", "x" },
      },
    },
  },
}
