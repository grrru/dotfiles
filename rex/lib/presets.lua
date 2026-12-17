-- Pane presets ---------------------------------------------------------------
-- Rearrange the panes of the focused pane's tab, like herdr/scripts/pane-layout.sh:
--   even           every pane side by side, equal widths
--   two            2 panes side by side, the focused one 65%, the other 35%
--   three [size]   3 panes: left top and bottom, plus one on the right (65:35).
--                  size is the bottom-left height: a percentage ("30") or "Nlines"
-- Panes keep their layout order (top left first) and focus stays where it was.
-- A layout that already has the preset's shape only gets its ratios changed.

local tree = require("lib.tree")
local collect, shape_of, first_leaf, last_leaf = tree.collect, tree.shape_of, tree.first_leaf, tree.last_leaf

local function preset_api(sid)
	local function call(method, args)
		args.session_id = sid
		local result, err = rex.call(method, args)
		if not result then
			error(method .. ": " .. tostring(err))
		end
		return result
	end

	local api = {}

	-- The tiled layout tree holding block_id, or nil when it is floating.
	function api.layout_of(block_id)
		local view = call("session.view", {})
		for _, window in ipairs(view.windows or {}) do
			for _, layer in ipairs(window.layers or {}) do
				if layer.kind == "tiled" and layer.layout then
					for _, id in ipairs(collect(layer.layout, {})) do
						if id == block_id then
							return layer.layout
						end
					end
				end
			end
		end
	end

	-- Place block beside anchor: "horizontal" puts it on the right, "vertical" below.
	function api.move(block_id, anchor_id, direction)
		call("session.move_block", {
			block_id = block_id,
			anchor_block_id = anchor_id,
			direction = direction,
			side = "after",
		})
	end

	-- ratio is the share of the left (or top) side of the split between the two blocks.
	function api.resize(before_id, after_id, direction, ratio)
		call("session.resize_pane", {
			before_block_id = before_id,
			after_block_id = after_id,
			direction = direction,
			ratio = ratio,
		})
	end

	function api.rows(block_id)
		return call("block.method", { block_id = block_id, method = "size" }).rows
	end

	function api.focus(block_id)
		call("session.focus_block", { block_id = block_id })
	end

	return api
end

local presets = {}

function presets.even(api, layout, panes)
	local n = #panes
	if n < 2 then
		return
	end
	if shape_of(layout):find("v") then
		for i = 2, n do
			api.move(panes[i], panes[i - 1], "horizontal")
		end
		layout = api.layout_of(panes[1])
	end
	-- Each split gets the share of the panes on its left.
	local function even_out(node)
		if not node.split then
			return 1
		end
		local left, right = even_out(node.split.before), even_out(node.split.after)
		api.resize(last_leaf(node.split.before), first_leaf(node.split.after), "horizontal", left / (left + right))
		return left + right
	end
	even_out(layout)
end

function presets.two(api, layout, panes, focused)
	if #panes ~= 2 then
		error("the two preset needs exactly 2 panes in the tab")
	end
	if shape_of(layout) ~= "h(P,P)" then
		api.move(panes[2], panes[1], "horizontal")
	end
	api.resize(panes[1], panes[2], "horizontal", focused == panes[1] and 0.65 or 0.35)
end

function presets.three(api, layout, panes, focused, size)
	if #panes ~= 3 then
		error("the three preset needs exactly 3 panes in the tab")
	end
	local p1, p2, p3 = panes[1], panes[2], panes[3]
	if shape_of(layout) ~= "h(v(P,P),P)" then
		api.move(p3, p1, "horizontal") -- p1 | p3
		api.move(p2, p1, "vertical") -- p2 below p1
	end
	api.resize(p1, p3, "horizontal", 0.65)

	local top
	local lines = tostring(size or "30"):match("^(%d+)lines$")
	if lines then
		-- The left column's rows are the two panes' rows together.
		local total = api.rows(p1) + api.rows(p2)
		top = (total - tonumber(lines)) / total
	else
		top = 1 - tonumber((tostring(size or "30"):gsub("%%$", ""))) / 100
	end
	top = math.max(0.01, math.min(0.99, top))
	api.resize(p1, p2, "vertical", top)
end

local function arrange(ctx, name, size)
	local api = preset_api(ctx.session_id)
	local layout = api.layout_of(ctx.block_id)
	if not layout then
		return -- a floating pane has no tiled layout to arrange
	end
	presets[name](api, layout, collect(layout, {}), ctx.block_id, size)
	api.focus(ctx.block_id)
end

-- One action per preset, so each shows in the command palette (shift+cmd+p) by name.
-- No keys are bound; add rex.bind lines here to give one a shortcut.
local layouts = {
	{ name = "layout_even", title = "Layout: Even", preset = "even" },
	{ name = "layout_two", title = "Layout: Two (65:35)", preset = "two" },
	{ name = "layout_three", title = "Layout: Three (bottom-left 30%)", preset = "three", size = "30" },
	{ name = "layout_three_1line", title = "Layout: Three (bottom-left 1 line)", preset = "three", size = "1lines" },
}

for _, l in ipairs(layouts) do
	rex.action({
		name = l.name,
		title = l.title,
		run = function(ctx)
			arrange(ctx, l.preset, l.size)
		end,
	})
end

-- Layout presets on the herdr keys (they also stay in the command palette):
--   ctrl+a alt+1   even
--   ctrl+a alt+2   two (65:35)
--   ctrl+a alt+3   three, bottom-left 30%
--   ctrl+a alt+#   three, bottom-left 1 line
rex.bind("ctrl+a>alt+1", "layout_even")
rex.bind("ctrl+a>alt+2", "layout_two")
rex.bind("ctrl+a>alt+3", "layout_three")
rex.bind("ctrl+a>alt+shift+3", "layout_three_1line")
