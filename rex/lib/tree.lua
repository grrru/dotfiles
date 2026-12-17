-- Helpers for Rex layout trees, as session.view returns them: a node is either a split
-- (node.split.before / after) or a block (node.block_id).

local M = {}

-- The block IDs of a layout tree, in layout order (top left first), appended to out.
function M.collect(node, out)
	if node.split then
		M.collect(node.split.before, out)
		M.collect(node.split.after, out)
	elseif node.block_id then
		out[#out + 1] = node.block_id
	end
	return out
end

-- "h(v(P,P),P)" style shape string of a layout tree.
function M.shape_of(node)
	if not node.split then
		return "P"
	end
	local d = node.split.direction == "horizontal" and "h" or "v"
	return d .. "(" .. M.shape_of(node.split.before) .. "," .. M.shape_of(node.split.after) .. ")"
end

function M.first_leaf(node)
	return node.split and M.first_leaf(node.split.before) or node.block_id
end

function M.last_leaf(node)
	return node.split and M.last_leaf(node.split.after) or node.block_id
end

return M
