MP.PLATFORM = MP.PLATFORM or {}
MP.PLATFORM.BALATRO = MP.PLATFORM.BALATRO or {}

local BALATRO = MP.PLATFORM.BALATRO
local build_traceback = MP.BOOTSTRAP_INTERNAL.build_traceback

function BALATRO.with_overlay_menu_guard(callback)
	if type(callback) ~= "function" then
		return nil
	end

	local original_overlay = (G and G.OVERLAY_MENU or nil)
	BALATRO.set_overlay_menu(original_overlay or true)

	local ok, result_a, result_b, result_c = xpcall(callback, function(err)
		return build_traceback(err)
	end)

	BALATRO.set_overlay_menu(original_overlay)

	if not ok then
		error(result_a)
	end

	return result_a, result_b, result_c
end

return BALATRO
