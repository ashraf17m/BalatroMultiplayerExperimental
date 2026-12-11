local team_card_sync = MP.SYNC and MP.SYNC.TEAM_CARD or {}

MP.HOOKS.register_method_hook(Game, "Game", "start_run", "mp.team_card_sync.start_run", {
	before = function(ctx)
		MP.TEAM_CARD_INITIALIZING = true
	end,
	after = function(ctx)
		MP.TEAM_CARD_INITIALIZING = false
		local args = ctx and ctx.args and ctx.args[1] or nil

		if G.GAME then
			G.GAME.mp_card_next_id = 0
		end
		if team_card_sync.setup and not (args and args.mp_canonical_replay) then
			team_card_sync.setup(args and args.mp_resume)
		end
		if MP.RESUME and MP.RESUME.on_game_start_run then
			MP.RESUME.on_game_start_run(args)
		end
	end,
})
