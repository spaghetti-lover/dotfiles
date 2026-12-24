-- Minimal tmux/Herdr-style bindings:
--   alt+letter                     toggle a popup or overlay; same key closes it
--   alt+arrows/digits/enter/esc    move between and manage panes, tabs, sessions
--   ctrl+b>key                     everything without a direct key, plus tmux standards
--   shift                          the reverse or bigger variant of a key
-- Rex's own cmd shortcuts (cmd+t, cmd+d, cmd+k, cmd+c/v, ...) stay as defaults.

local HOME = os.getenv("HOME")
local SHELL = "com.superlogical.terminal.shell"

-- Floating popup listing every binding, like tmux's display-popup.
rex.action{
  name  = "show_keybindings",
  title = "Show Key Bindings",
  run   = function(ctx, args)
    local _, err = rex.session.new_layer{
      bounds = { 0.1, 0.15, 0.8, 0.7 },
      focus  = true,
      layout = rex.layout.block{
        flavor  = SHELL,
        options = { command = { "sh", "-c", "rex keymap | less -R" } },
      },
    }
    if err ~= nil then error(err, 0) end
  end,
}

-- Roomier panes: padding around the terminal and a bit of extra line height.
-- These are app settings, not config keys, so an action applies them.
local SPACING = {
  { "client.setting.interface.panes.density",            { value = "comfortable" } },
  { "client.setting.interface.pane_padding.horizontal",  { value = 12 } },
  { "client.setting.interface.pane_padding.vertical",    { value = 8 } },
  -- Extra percent on top of the default cell height, not a multiplier.
  { "client.setting.terminal.typography.line_height",    { value = 15 } },
}

rex.action{
  name  = "apply_spacing",
  title = "Apply Roomy Spacing",
  run   = function(ctx, args)
    for _, setting in ipairs(SPACING) do
      rex.client.queue(setting[1], setting[2])
    end
  end,
}

-- Hosts ----------------------------------------------------------------------

-- This Mac first, then every reachable host from `rex hosts`. Labels that
-- point at the same machine (same host_id) are listed once.
local function hosts()
  local list, seen = {}, {}
  local function add(name, call)
    local status = call("server.status")
    if status == nil or seen[status.host_id] then return end
    seen[status.host_id] = true
    list[#list + 1] = { name = name, call = call, remote = #list > 0 }
  end
  add("this Mac", rex.call)
  for _, label in ipairs(rex.servers()) do
    local ok, server = pcall(rex.server, label)
    if ok then add(label, server.call) end
  end
  return list
end

local function basename(path)
  return path:match("([^/]+)/?$") or path
end

local function lines(text)
  local out = {}
  for line in text:gmatch("[^\r\n]+") do out[#out + 1] = line end
  return out
end

-- Remote hosts: run zoxide in a hidden terminal on that host and read its screen.
local function remote_zoxide_dirs(host)
  local list = host.call("session.list")
  if list == nil then return {} end
  local session_id, temporary = list.sessions[1] and list.sessions[1].session_id, false
  if session_id == nil then
    local created = host.call("session.create", { label = "zoxide-probe" })
    if created == nil then return {} end
    session_id, temporary = created.session_id, true
  end
  host.call("session.attach", { session_id = session_id })
  local block = host.call("session.new_block", {
    session_id = session_id,
    flavor     = SHELL,
    options    = {
      command = { "sh", "-lc", "zoxide query -l 2>/dev/null; echo __END__" },
      exit    = { on_completion = false },
    },
  })
  local dirs = {}
  if block ~= nil then
    for _ = 1, 40 do
      -- rex.sleep only exists in `rex do` scripts; actions wait on a command.
      rex.exec({ "sleep", "0.15" })
      local screen = host.call("block.method", {
        session_id = session_id,
        block_id   = block.block_id,
        method     = "format",
        args       = { trim = true, unwrap = true },
      })
      local text = screen and screen.content or ""
      if text:find("__END__", 1, true) then
        for _, line in ipairs(lines(text)) do
          if line:sub(1, 1) == "/" then dirs[#dirs + 1] = line end
        end
        break
      end
    end
    host.call("block.close", { session_id = session_id, block_id = block.block_id })
  end
  if temporary then host.call("session.destroy", { session_id = session_id }) end
  return dirs
end

local function local_zoxide_dirs()
  for _, zoxide in ipairs({ "zoxide", "/opt/homebrew/bin/zoxide" }) do
    local r = rex.exec({ zoxide, "query", "-l" }, { timeout = 5 })
    if r and r.ok then return lines(r.stdout), zoxide end
  end
  return {}, nil
end

local function local_is_dir(path)
  local r = rex.exec({ "test", "-d", path }, { timeout = 2 })
  return r ~= nil and r.ok
end

-- Show a session in the app. A remote session only exists on that host, so
-- ask the app's client over there (the one with this app's label) to select
-- it; queueing it here makes the app look it up on this Mac and fail.
local function select_session(host, session_id, ctx)
  if not host.remote then
    rex.client.queue("session.select", { session_id = session_id })
    return
  end
  local label
  local mine = rex.call("client.list", { kinds = { "app" } })
  for _, c in ipairs(mine and mine.clients or {}) do
    if c.client_id == ctx.client_id or label == nil then label = c.info and c.info.label end
  end
  local theirs = host.call("client.list", { kinds = { "app" } })
  local client
  for _, c in ipairs(theirs and theirs.clients or {}) do
    if c.info and c.info.label == label then client = c break end
    client = client or c
  end
  if client == nil then error("the app isn't connected to " .. host.name, 0) end
  local _, err = host.call("client.perform", {
    client_id = client.client_id,
    action    = "session.select",
    args      = { session_id = session_id },
  })
  if err ~= nil then error(err, 0) end
end

-- Switch to the session labelled `label` on `host`, creating it in `dir` if needed.
local function open_session(ctx, host, sessions, label, dir)
  for _, session in ipairs(sessions) do
    if session.label == label then
      return select_session(host, session.session_id, ctx)
    end
  end
  local created, err = host.call("session.create", {
    label = label,
    initial_windows = { {
      layout = rex.layout.block{ flavor = SHELL, options = { cwd = dir } },
    } },
  })
  if created == nil then error(err, 0) end
  select_session(host, created.session_id, ctx)
end

-- Session picker like tmux-sessionx -------------------------------------------
-- One flat list: open sessions on every host, then zoxide folders from every
-- host. Each row ends in @host (@mac for this Mac), so typing "dot@dtl" or
-- "dotfiles @mac" narrows to the right machine. Picking a folder switches to
-- its session on that host, creating it if needed. Typing a path or a new
-- name creates one on this Mac; end it with @host to create it there instead.

-- Remote zoxide lists are cached for a few minutes so the picker opens fast.
local REMOTE_DIRS_TTL = 300
local remote_dirs_cache = {}

local function cached_remote_dirs(host)
  local hit = remote_dirs_cache[host.name]
  if hit and os.time() - hit.at < REMOTE_DIRS_TTL then return hit.dirs end
  local dirs = remote_zoxide_dirs(host)
  remote_dirs_cache[host.name] = { at = os.time(), dirs = dirs }
  return dirs
end

local function host_tag(host)
  return host.remote and host.name or "mac"
end

rex.action{
  name  = "session_picker",
  title = "Switch or Create Session…",
  run   = function(ctx, args)
    local all = hosts()
    local sessions = {}
    local items = {}
    for i, host in ipairs(all) do
      local list = host.call("session.list")
      sessions[i] = list and list.sessions or {}
      for _, session in ipairs(sessions[i]) do
        items[#items + 1] = {
          id = "s:" .. i .. ":" .. session.session_id,
          title = session.label .. " @" .. host_tag(host),
          icon = host.remote and "server" or "terminal",
        }
      end
    end
    local zoxide
    for i, host in ipairs(all) do
      local dirs
      if host.remote then
        dirs = cached_remote_dirs(host)
      else
        dirs, zoxide = local_zoxide_dirs()
      end
      for _, dir in ipairs(dirs) do
        items[#items + 1] = {
          id = "d:" .. i .. ":" .. dir,
          title = basename(dir) .. " @" .. host_tag(host),
          subtitle = host.remote and dir or (dir:gsub("^" .. HOME, "~")),
          icon = "folder",
        }
      end
    end

    local choice = rex.ui.pick{
      title = "Session", placeholder = "Folder or session, add @host to pick the machine",
      items = items, allow_other = true,
    }
    if choice == nil then return end

    if type(choice) == "table" then
      local text, tag = choice.text:match("^%s*(.-)%s*@(%S+)%s*$")
      text = text or choice.text
      local i = 1
      for j, host in ipairs(all) do
        if host_tag(host) == tag then i = j end
      end
      local host = all[i]
      if host.remote then
        if text:sub(1, 1) == "/" then
          return open_session(ctx, host, sessions[i], basename(text), text)
        end
        return open_session(ctx, host, sessions[i], text, nil)
      end
      local path = text:gsub("^~", HOME)
      if local_is_dir(path) then
        if zoxide then rex.exec({ zoxide, "add", path }, { timeout = 2 }) end
        return open_session(ctx, host, sessions[i], basename(path), path)
      end
      return open_session(ctx, host, sessions[i], text, HOME)
    end

    local kind, rest = choice:match("^(%a):(.*)$")
    if kind == "s" then
      local i, session_id = rest:match("^(%d+):(.*)$")
      select_session(all[tonumber(i)], session_id, ctx)
    elseif kind == "d" then
      local i, dir = rest:match("^(%d+):(.*)$")
      local host = all[tonumber(i)]
      if not host.remote and zoxide then rex.exec({ zoxide, "add", dir }, { timeout = 2 }) end
      open_session(ctx, host, sessions[tonumber(i)], basename(dir), dir)
    end
  end,
}

-- Popups ---------------------------------------------------------------------
-- Toggled single-pane popups, like Zellij's floating pane or a tmux popup. Hiding
-- detaches the block so it keeps running; showing floats it in the active
-- window again. Each kind is found by its label prefix: a block whose label
-- starts with `kind` is hidden when shown, and one labelled exactly `label` is
-- brought back when hidden.

local FLOAT_BOUNDS = { 0.03, 0.03, 0.94, 0.94 }

local function has_prefix(s, prefix)
  return s ~= nil and s:sub(1, #prefix) == prefix
end

local function active_window(view)
  for _, window in ipairs(view.windows) do
    if window.window_id == view.active_window_id then return window end
  end
end

local function find_float_layer(window, kind)
  for _, layer in ipairs(window.layers) do
    if layer.kind ~= "tiled" then
      for _, block in ipairs(layer.blocks or {}) do
        if has_prefix(block.label, kind) then return layer, block end
      end
    end
  end
end

-- Whether `program` still runs in the block. Rex restores blocks after a
-- restart as plain login shells, without rerunning their command.
local function runs_program(sid, block_id, program)
  local proc = rex.call("block.method", {
    session_id = sid, block_id = block_id, method = "process",
  })
  if proc == nil or proc.foreground == nil then return false end
  if proc.foreground.name == program then return true end
  for _, p in ipairs(proc.ancestors or {}) do
    if p.name == program then return true end
  end
  return false
end

-- Take panes out of the window, leaving them running.
local function detach(view, block_ids)
  local sid = view.session_id
  for _, id in ipairs(block_ids) do
    rex.call("session.detach_block", { session_id = sid, block_id = id })
  end
  -- Focus moves to the last used pane, which reopens its layer if that was
  -- minimized: minimize it again.
  for _, l in ipairs(active_window(view).layers) do
    if l.state == "minimized" then
      rex.call("session.set_layer_state", {
        session_id = sid, layer_id = l.layer_id, state = "minimized",
      })
    end
  end
end

-- Open a floating layer holding a detached pane. A pane can only enter a layer
-- beside another one, so open it with a placeholder, move the pane in, then
-- close the placeholder.
local function float_detached(sid, block_id, bounds)
  local created, err = rex.session.new_layer{
    bounds = bounds,
    layout = rex.layout.block{ flavor = SHELL, options = { command = { "sleep", "30" } } },
  }
  if created == nil then error(err, 0) end
  local placeholder = created.block_ids[1]
  rex.call("session.move_block", { session_id = sid, block_id = block_id, anchor_block_id = placeholder })
  rex.call("block.close", { session_id = sid, block_id = placeholder })
end

-- `make(view)` returns the label and block options for this toggle, plus the
-- program the block should be running, if any; a block with that label is
-- reused while it still runs it, otherwise one is created with those options.
local function toggle_float(kind, make)
  local view, err = rex.session.view{}
  if view == nil then error(err, 0) end
  local sid = view.session_id

  -- Shown in this window: hide it.
  local layer, block = find_float_layer(active_window(view), kind)
  if layer ~= nil and layer.state ~= "minimized" then
    detach(view, { block.block_id })
    return
  end

  local label, options, program = make(view)
  local float
  local list = rex.call("session.list_blocks", { session_id = sid })
  for _, b in ipairs(list and list.blocks or {}) do
    if b.label == label then
      if program == nil or runs_program(sid, b.block_id, program) then
        float = b.block_id
      else
        rex.call("block.close", { session_id = sid, block_id = b.block_id })
      end
    end
  end

  if float == nil then
    local _, err = rex.session.new_layer{
      bounds = FLOAT_BOUNDS,
      focus  = true,
      layout = rex.layout.block{ flavor = SHELL, label = label, options = options },
    }
    if err ~= nil then error(err, 0) end
    return
  end

  float_detached(sid, float, FLOAT_BOUNDS)
  rex.call("session.focus_block", { session_id = sid, block_id = float })
end

-- Folder and lazygit popup ---------------------------------------------------
-- Lazygit opens one popup per folder: toggling from a pane in another folder
-- opens a new one there. Quitting it closes the popup.

-- The working directory of a pane, the focused one by default: the shell's OSC 7 report
-- (file://host/path, percent-encoded) when it sends one, else the cwd of the
-- pane's foreground process (bash on remote hosts reports no OSC 7).
local function focused_dir(view, block_id)
  local window = active_window(view)
  local function call(method)
    return rex.call("block.method", {
      session_id = view.session_id,
      block_id   = block_id or window.focused_block_id,
      method     = method,
    }) or {}
  end
  local url = call("pwd").pwd
  if url ~= nil then
    local path = url:gsub("^file://[^/]*", "")
    return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
  end
  local proc = call("process")
  return (proc.foreground and proc.foreground.cwd) or (proc.child and proc.child.cwd)
end

-- A toggled popup running `program` in the focused pane's folder.
local function popup_action(name, title, program)
  local kind = name .. ":"
  rex.action{
    name  = name,
    title = title,
    run   = function(ctx, args)
      toggle_float(kind, function(view)
        local dir = focused_dir(view)  -- nil: the host's home
        return kind .. (dir or "~"), {
          cwd     = dir,
          command = { "sh", "-lc", "exec " .. program },
        }, program:match("^%S+")
      end)
    end,
  }
end

popup_action("lazygit_popup", "Lazygit Popup", "lazygit")

-- Floating blocks ------------------------------------------------------------
-- A floating layer that works like a tab of its own: split, focus, resize and
-- close panes in it as usual. One of each kind per tab. It goes away when its
-- last pane closes.
--
-- Hiding detaches every pane, since the app shows a button for each minimized
-- layer. While hidden, a pane's label records where it goes back:
--   hidden|<kind>|<window>|<* if focused>|<path>|<its own label>
-- The path has one step per split from the root, e.g. h600a: a horizontal
-- split at 0.600, on the after side.

-- Layers have no labels. The block's first pane carries one, but it may have
-- been closed, so fall back to a layer with these bounds that no popup owns.
local function find_block_layer(window, kind, bounds)
  local layer, pane = find_float_layer(window, kind)
  if layer ~= nil then return layer, pane end
  for i = #window.layers, 1, -1 do  -- front to back
    local l = window.layers[i]
    local match = l.kind ~= "tiled"
    for k = 1, 4 do
      match = match and math.abs(l.bounds[k] - bounds[k]) < 0.001
    end
    for _, b in ipairs(l.blocks or {}) do
      for _, other in ipairs({ "nvim:", "floating", "lazygit_popup:", "dev:" }) do
        if has_prefix(b.label, other) then match = false end
      end
    end
    if match then return l end
  end
end

local function window_key(window)
  return window.window_id:sub(-12)
end

local function hide_block(view, layer, kind)
  local window = active_window(view)
  local ids, labels, own = {}, {}, {}
  for _, b in ipairs(layer.blocks) do own[b.block_id] = b.label or "" end
  local fits = true
  local function walk(node, path)
    if node.split then
      local step = ("%s%03d"):format(node.split.direction:sub(1, 1),
        math.max(1, math.min(999, math.floor(node.split.ratio * 1000 + 0.5))))
      walk(node.split.before, path .. step .. "b")
      walk(node.split.after, path .. step .. "a")
      return
    end
    local id = node.block_id
    ids[#ids + 1] = id
    labels[id] = table.concat({ "hidden", kind, window_key(window),
      id == window.focused_block_id and "*" or "", path, own[id] or "" }, "|")
    fits = fits and #labels[id] <= 128  -- Rex's limit
  end
  walk(layer.layout, "")

  if not fits then
    local _, err = rex.call("session.set_layer_state", {
      session_id = view.session_id, layer_id = layer.layer_id, state = "minimized",
    })
    if err ~= nil then error(err, 0) end
    return
  end
  for _, id in ipairs(ids) do
    local _, err = rex.call("session.set_block_label", {
      session_id = view.session_id, block_id = id, label = labels[id],
    })
    if err ~= nil then error(err, 0) end
  end
  detach(view, ids)
end

-- The hidden panes of this tab's block, else of one whose tab was closed.
local function hidden_panes(view, kind)
  local live, groups, order = {}, {}, {}
  for _, w in ipairs(view.windows) do live[window_key(w)] = true end
  local list = rex.call("session.list_blocks", { session_id = view.session_id })
  for _, b in ipairs(list and list.blocks or {}) do
    local k, win, focus, path, label =
      (b.label or ""):match("^hidden|([^|]*)|([^|]*)|([^|]*)|([^|]*)|(.*)$")
    if k == kind and b.placement ~= "placed" then
      if groups[win] == nil then
        groups[win] = {}
        order[#order + 1] = win
      end
      table.insert(groups[win], { id = b.block_id, focus = focus == "*", path = path, label = label })
    end
  end
  local own = groups[window_key(active_window(view))]
  if own ~= nil then return own end
  for _, win in ipairs(order) do
    if not live[win] then return groups[win] end
  end
end

-- Rebuild the split tree from the panes' paths. Panes that exited while hidden
-- are missing; their neighbour takes the space.
local function split_tree(panes, depth)
  if #panes == 1 then return panes[1] end
  local before, after, dir, ratio = {}, {}, nil, nil
  for _, p in ipairs(panes) do
    local d, r, side = p.path:sub(depth * 5 + 1, depth * 5 + 5):match("^(%a)(%d+)(%a)$")
    dir, ratio = dir or d, ratio or r
    table.insert(side == "b" and before or after, p)
  end
  if #before == 0 or #after == 0 then
    return split_tree(#before == 0 and after or before, depth + 1)
  end
  return {
    direction = dir == "v" and "vertical" or "horizontal",
    ratio     = tonumber(ratio) / 1000,
    before    = split_tree(before, depth + 1),
    after     = split_tree(after, depth + 1),
  }
end

local function first_pane(tree)
  while tree.before do tree = tree.before end
  return tree
end

local function show_hidden(sid, panes, bounds)
  local tree = split_tree(panes, 0)
  float_detached(sid, first_pane(tree).id, bounds)
  -- The first pane fills the space of its whole subtree; carve out the rest.
  local function place(node)
    if not node.before then return end
    rex.call("session.move_block", {
      session_id      = sid,
      block_id        = first_pane(node.after).id,
      anchor_block_id = first_pane(node.before).id,
      direction       = node.direction,
      side            = "after",
      ratio           = node.ratio,
    })
    place(node.before)
    place(node.after)
  end
  place(tree)
  local focus = first_pane(tree)
  for _, p in ipairs(panes) do
    rex.call("session.set_block_label", { session_id = sid, block_id = p.id, label = p.label })
    if p.focus then focus = p end
  end
  rex.call("session.focus_block", { session_id = sid, block_id = focus.id })
end

-- After a Rex restart the first pane is a plain shell: start its program again
-- in the same spot.
local function revive(view, kind, make, block_id)
  local sid = view.session_id
  local options, program = make(view, block_id)
  if program == nil or runs_program(sid, block_id, program) then return end
  local split = rex.call("session.new_split", {
    session_id = sid,
    anchor_id  = block_id,
    direction  = "horizontal",
    side       = "after",
    focus      = true,
    layout     = rex.layout.block{ flavor = SHELL, label = kind, options = options },
  })
  if split ~= nil then
    rex.call("block.close", { session_id = sid, block_id = block_id })
  end
end

-- `make(view, block_id)` returns the first pane's options, using that pane's
-- folder (default: the focused pane's), and the program it runs, if any.
local function toggle_block(kind, bounds, make)
  local view, err = rex.session.view{}
  if view == nil then error(err, 0) end
  local sid = view.session_id
  local layer, pane = find_block_layer(active_window(view), kind, bounds)

  if layer ~= nil and layer.state ~= "minimized" then
    return hide_block(view, layer, kind)
  end

  if layer ~= nil then
    local _, err = rex.call("session.set_layer_state", {
      session_id = sid, layer_id = layer.layer_id, state = "normal", focus = true,
    })
    if err ~= nil then error(err, 0) end
    if pane ~= nil then revive(view, kind, make, pane.block_id) end
    return
  end

  local panes = hidden_panes(view, kind)
  if panes ~= nil then
    show_hidden(sid, panes, bounds)
    for _, p in ipairs(panes) do
      if p.label == kind then revive(view, kind, make, p.id) end
    end
    return
  end

  local _, err = rex.session.new_layer{
    bounds = bounds,
    focus  = true,
    layout = rex.layout.block{ flavor = SHELL, label = kind, options = (make(view)) },
  }
  if err ~= nil then error(err, 0) end
end

-- A floating block that starts with a shell.
rex.action{
  name  = "floating_pane_toggle",
  title = "Toggle Floating Block",
  run   = function(ctx, args)
    toggle_block("floating", FLOAT_BOUNDS, function() return { cwd = HOME } end)
  end,
}

-- A full-window block that starts with Neovim in the focused pane's folder.
-- `nvim .` opens the folder, not the dashboard.
rex.action{
  name  = "nvim_popup",
  title = "Toggle Neovim Block",
  run   = function(ctx, args)
    toggle_block("nvim:", { 0, 0, 1, 1 }, function(view, block_id)
      return {
        cwd     = focused_dir(view, block_id),
        command = { "sh", "-lc", "exec nvim ." },
      }, "nvim"
    end)
  end,
}

-- Dev server panes ----------------------------------------------------------
-- Claude's rex-dev skill runs dev servers in minimized floating panes labelled
-- dev:<role>. Shows them all over this tab, or minimizes them if any is shown.

rex.action{
  name  = "dev_toggle",
  title = "Toggle Dev Server Panes",
  run   = function(ctx, args)
    local view, err = rex.session.view{}
    if view == nil then error(err, 0) end
    local layers, shown = {}, false
    for _, layer in ipairs(active_window(view).layers) do
      for _, block in ipairs(layer.blocks or {}) do
        if layer.kind ~= "tiled" and has_prefix(block.label, "dev:") then
          layers[#layers + 1] = layer
          shown = shown or layer.state ~= "minimized"
          break
        end
      end
    end
    if #layers == 0 then error("no dev server panes in this tab", 0) end
    for i, layer in ipairs(layers) do
      rex.call("session.set_layer_state", {
        session_id = view.session_id,
        layer_id   = layer.layer_id,
        state      = shown and "minimized" or "normal",
        focus      = not shown and i == #layers,
      })
    end
  end,
}

-- URL picker: fzf over the focused pane's scrollback (fzf_url action).
-- Git submodule; Enter opens, ctrl+y copies, tab multi-selects.
require("plugins.rex-fzf-url").setup()

-- Port forwards ------------------------------------------------------------
-- Forward Port only means something when the app reaches the session's server
-- over the network. If the app sits on the same machine (unix socket), say so
-- in a picker instead of letting the key look dead.

rex.action{
  name  = "forward_open",
  title = "Forward Port…",
  run   = function(ctx, args)
    local sid = ctx.session_id
    if sid == nil then
      local view, err = rex.session.view{}
      if view == nil then error(err, 0) end
      sid = view.session_id
    end
    -- The invoking client if listed, otherwise any app client.
    local list = rex.call("session.list_clients", { session_id = sid })
    local client
    for _, c in ipairs(list and list.clients or {}) do
      if c.client_id == ctx.client_id then client = c break end
      if client == nil and c.info and c.info.kind == "app" then client = c end
    end
    if client and client.principal and client.principal.transport == "unix" then
      rex.ui.pick{
        title = "Forward Port",
        items = { { id = "none", title = "Local session, nothing to forward", icon = "network" } },
      }
      return
    end
    rex.client.queue("client.host.forward_port")
  end,
}

-- Undo for Forward Port. Each forward is a tunnel block in its session; close
-- it from a picker, which also opens (empty) when there are none.

local TUNNEL = "^com%.superlogical%.tunnel"

rex.action{
  name  = "forward_close",
  title = "Close Port Forward…",
  run   = function(ctx, args)
    local sid = ctx.session_id
    if sid == nil then
      local view, err = rex.session.view{}
      if view == nil then error(err, 0) end
      sid = view.session_id
    end

    -- The session may live on a remote host; ask each until one knows it.
    local host, blocks
    for _, h in ipairs(hosts()) do
      local list = h.call("session.list_blocks", { session_id = sid })
      if list ~= nil then host, blocks = h, list.blocks or {} break end
    end
    if host == nil then error("session not found on any host", 0) end

    local items = {}
    for _, b in ipairs(blocks) do
      if (b.flavor or ""):match(TUNNEL) then
        items[#items + 1] = { id = b.block_id, title = b.label or b.block_id, icon = "network" }
      end
    end
    -- Always show the picker so the key gives feedback, even with none open.
    if #items == 0 then
      items[1] = { id = "none", title = "No port forwards in this session", icon = "network" }
    end

    local choice = rex.ui.pick{ title = "Close Port Forward", items = items }
    if choice == nil or choice == "none" then return end
    host.call("block.close", { session_id = sid, block_id = choice })
  end,
}

-- Tab moving done on the server, since the app's own tab-move keys don't fire.
local function move_tab(step)
  local view, err = rex.session.view{}
  if view == nil then error(err, 0) end
  local windows = view.windows
  for i, window in ipairs(windows) do
    if window.window_id == view.active_window_id then
      local target = i + step
      if target < 1 or target > #windows then return end
      -- Place before the window that will follow it; nil means the end.
      local before = windows[step < 0 and target or target + 1]
      rex.session.move_window{
        window_id        = window.window_id,
        before_window_id = before and before.window_id or nil,
      }
      return
    end
  end
end

rex.action{
  name = "tab_move_backward", title = "Move Tab Left", repeats = true,
  run  = function(ctx, args) move_tab(-1) end,
}
rex.action{
  name = "tab_move_forward", title = "Move Tab Right", repeats = true,
  run  = function(ctx, args) move_tab(1) end,
}

-- Pane resizing through the server, since the app's own pane.resize refuses to
-- run in floating layers. The arrow moves the nearest border on that axis.
local RESIZE_STEP = 0.03  -- fraction of the layer's width or height

local function first_block(node)
  while node.split do node = node.split.before end
  return node.block_id
end

-- The innermost split along `axis` around the block, and whether it's in `node`.
local function find_split(node, block_id, axis)
  if not node.split then return nil, node.block_id == block_id end
  for _, side in ipairs({ "before", "after" }) do
    local found, inside = find_split(node.split[side], block_id, axis)
    if inside then
      if found == nil and node.split.direction == axis then found = node end
      return found, true
    end
  end
  return nil, false
end

rex.action{
  name = "pane_resize", title = "Resize Pane (Any Layer)", repeats = true,
  args = { direction = "string" },
  run  = function(ctx, args)
    local view, err = rex.session.view{}
    if view == nil then error(err, 0) end
    local dir = args.direction
    local horizontal = dir == "left" or dir == "right"
    local window = active_window(view)
    for _, layer in ipairs(window.layers) do
      local node, inside
      if layer.layout then
        node, inside = find_split(layer.layout, window.focused_block_id,
          horizontal and "horizontal" or "vertical")
      end
      if inside then
        if node == nil then return end  -- no border on this axis
        local step = RESIZE_STEP / node.rect[horizontal and 3 or 4]
        if dir == "left" or dir == "up" then step = -step end
        local _, err = rex.call("session.resize_pane", {
          session_id      = view.session_id,
          direction       = node.split.direction,
          before_block_id = first_block(node.split.before),
          after_block_id  = first_block(node.split.after),
          ratio           = math.max(0.05, math.min(0.95, node.split.ratio + step)),
        })
        if err ~= nil then error(err, 0) end
        return
      end
    end
  end,
}

-- Direct keys --------------------------------------------------------------

-- Panes
rex.bind("alt+enter", "pane.split", { direction = "down" })
rex.bind("alt+shift+enter", "pane.split", { direction = "right" })
rex.bind("alt+esc", "pane.close")
rex.bind("ctrl+alt+left", "pane.focus", { direction = "left" })
rex.bind("ctrl+alt+down", "pane.focus", { direction = "down" })
rex.bind("ctrl+alt+up", "pane.focus", { direction = "up" })
rex.bind("ctrl+alt+right", "pane.focus", { direction = "right" })
rex.bind("ctrl+alt+shift+left", "pane_resize", { direction = "left" })
rex.bind("ctrl+alt+shift+down", "pane_resize", { direction = "down" })
rex.bind("ctrl+alt+shift+up", "pane_resize", { direction = "up" })
rex.bind("ctrl+alt+shift+right", "pane_resize", { direction = "right" })

-- Popups and overlays
rex.bind("alt+z", "pane.zoom")
rex.bind("alt+f", "floating_pane_toggle")
rex.bind("alt+g", "lazygit_popup")
rex.bind("alt+n", "nvim_popup")
rex.bind("alt+d", "dev_toggle")

-- Tabs
for i = 1, 9 do
  rex.bind("alt+" .. i, "client.tab.goto", { index = i })
end
rex.bind("alt+left", "client.tab.previous")
rex.bind("alt+right", "client.tab.next")
rex.bind("alt+shift+left", "tab_move_backward")
rex.bind("alt+shift+right", "tab_move_forward")

-- Sessions
rex.bind("alt+up", "session.previous")
rex.bind("alt+down", "session.next")

-- Prefix ctrl+b ------------------------------------------------------------

rex.bind("ctrl+b>ctrl+b", "pane.send_key", { key = "ctrl+b" })
rex.bind("ctrl+b>q", "client.config.reload")
rex.bind("ctrl+b>shift+/", "show_keybindings")              -- ?
rex.bind("ctrl+b>shift+p", "apply_spacing")

-- Panes
rex.bind("ctrl+b>h", "pane.split", { direction = "down" })
rex.bind("ctrl+b>v", "pane.split", { direction = "right" })
rex.bind("ctrl+b>x", "pane.close")
rex.bind("ctrl+b>z", "pane.zoom")
rex.bind("ctrl+b>;", "client.navigate.back")
rex.bind("ctrl+b>[", "pane.copy_mode.enter")                 -- vi keys built in
rex.bind("ctrl+b>u", "fzf_url")                              -- URLs in scrollback
rex.bind("ctrl+b>f", "forward_open")
rex.bind("ctrl+b>shift+f", "forward_close")

-- Tabs
rex.bind("ctrl+b>c", "client.tab.new")
rex.bind("ctrl+b>r", "client.tab.rename")
rex.bind("ctrl+b>k", "client.tab.close")
rex.bind("ctrl+b>shift+[", "tab_move_backward")              -- {
rex.bind("ctrl+b>shift+]", "tab_move_forward")               -- }

-- Sessions
rex.bind("ctrl+b>shift+c", "session.new")
rex.bind("ctrl+b>shift+r", "session.rename")
rex.bind("ctrl+b>shift+k", "session.close")
rex.bind("ctrl+b>s", "session_picker")
