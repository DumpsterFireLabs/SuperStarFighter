extends RefCounted

class RecordingBridge extends NetworkBridge:
	var rematches: int = 0
	var pause_requests: Array[bool] = []
	func send_match_paused(paused: bool) -> void:
		pause_requests.append(paused)
	func send_rematch() -> void:
		rematches += 1

class MemoryPreferences extends "res://src/client/presentation/accessibility_preferences.gd":
	func save_settings() -> Error:
		return OK


static func run(context: TestContext, parent: Node) -> void:
	preload("res://tests/unit/connection_screen_tests.gd").run(context, parent)
	_independent_controllers(context, parent)
	preload("res://tests/unit/connection_preferences_tests.gd").run(context)
	var client = (load("res://scenes/client/client_main.tscn") as PackedScene).instantiate()
	parent.add_child(client)
	client._dismiss_splash(true)
	context.expect_true(client.connection_controller.connection_primary_button != null, "admin UI preserves main menu controls")
	context.expect_true(client.connection_controller.connection_canvas.find_child("LobbyAdminButton", true, false) != null, "online lobby exposes admin access")
	context.expect_true(client.pause_menu.overlay.find_child("PauseAdminButton", true, false) != null, "pilot menu exposes admin access")
	client.bridge.session.role = NetworkBridge.Role.CLIENT
	client.bridge.session.local_peer_id = 2
	client.admin_panel.show_panel()
	context.expect_true(client.admin_panel.is_visible() and client.admin_panel.blocker.visible, "admin panel blocks the underlying menu")
	client.admin_panel.password_field.text = "temporary-admin-secret"
	client.admin_panel.hide_panel()
	context.expect_false(client.admin_panel.is_visible(), "closing admin panel hides it")
	context.expect_equal(client.admin_panel.password_field.text, "", "closing admin panel clears its credential field")
	context.expect_true(client.standings_controller.results_admin_button != null, "final results expose the admin unlock panel")
	client.standings_controller.results_admin_button.pressed.emit()
	context.expect_true(client.admin_panel.is_visible(), "final results admin button opens password entry")
	client.admin_panel._authenticated = true
	client.admin_panel.hide_panel()
	context.expect_true(client.admin_panel.is_authenticated(), "closing the panel keeps admin access for results controls")
	client.bridge.session.role = NetworkBridge.Role.NONE
	client.admin_panel.reset_session()
	context.expect_false(client.admin_panel.is_authenticated(), "disconnecting clears admin access")
	client.bridge.session.role = NetworkBridge.Role.NONE
	client.bridge.session.local_peer_id = 0
	_global_pause_shortcut(context, client)
	context.expect_equal(_heading_count(client.connection_controller.connection_canvas, "SCOREBOARD"), 1, "five draft cards construct only one scoreboard surface")
	context.expect_equal(_heading_count(client.connection_controller.connection_canvas, "✦  MATCH COMPLETE  ✦"), 1, "five draft cards construct only one results overlay")
	var canvas_children: int = client.connection_controller.connection_canvas.get_child_count()
	client.draft_controller.create_ui()
	client.standings_controller.create_ui()
	context.expect_equal(client.connection_controller.connection_canvas.get_child_count(), canvas_children, "controller construction is idempotent")
	context.expect_equal(client.draft_controller.draft_buttons.size(), 5, "draft controller owns exactly five offer controls")
	client.bridge.session.local_peer_id = 2
	client.bridge.session.latest_lobby_state = {"leader_id": 2, "players": [{"peer_id": 2, "display_name": "Host"}, {"peer_id": 3, "display_name": "Guest"}]}
	client.latest_match_payload = {"state_name": "DRAFT", "round_number": 1, "builds": {2: {}}}
	client.draft_controller.show_draft_offer({"offer_token": "owned-offer", "deadline_tick": 1800, "card_ids": [&"heavy_rounds", &"quick_loader"]})
	client.draft_controller.select_draft_card(0)
	context.expect_equal(client.draft_controller.pending_draft_index, 0, "draft selection state lives with its controller")
	client.draft_controller._confirm_draft_card()
	context.expect_true(client.draft_controller.draft_buttons[0].disabled, "confirmed selection remains locked pending authority")
	client._on_match_event(&"REQUEST_REJECTED", 2, {"message": "Try another card"})
	context.expect_false(client.draft_controller.draft_buttons[0].disabled, "server rejection restores actionable draft controls")
	context.expect_equal(client.draft_controller.active_offer_token, "owned-offer", "rejection preserves the live server offer token")
	client.draft_controller.select_draft_card(1)
	client._on_match_event(&"DRAFT_RESOLVED", 3, {"builds": {2: {&"heavy_rounds": 1}}})
	context.expect_equal(client.draft_controller.active_offer_token, "", "draft resolution clears controller offer state")
	context.expect_equal(client.draft_controller.pending_draft_index, -1, "draft resolution clears pending confirmation")
	context.expect_false(client.draft_controller.draft_panel.visible, "draft resolution closes owned surface")
	client.latest_match_payload = {"state_name": "MATCH_RESULT", "match_winner": 2, "participant_peer_ids": [2, 3], "scores": {2: {"round_wins": 3, "kills": 4}, 3: {"round_wins": 1, "kills": 2}}, "builds": {2: {&"heavy_rounds": 1}}, "can_extend_match": true}
	client.standings_controller._results_rows_dirty = true
	client._update_match_presentation()
	var first_row: Node = client.standings_controller.results_standings_container.get_child(0)
	client.standings_controller.results_rematch_button.grab_focus()
	for unused in 5:
		client._update_match_presentation()
	context.expect_equal(client.get_viewport().gui_get_focus_owner(), client.standings_controller.results_rematch_button, "unchanged results frames preserve keyboard focus on rematch")
	context.expect_equal(client.standings_controller.results_standings_container.get_child(0), first_row, "unchanged results frames retain existing row nodes")
	client.standings_controller._on_results_rematch_pressed()
	context.expect_true(client.standings_controller._rematch_requested, "rematch pending state lives with standings controller")
	client._on_match_event(&"REQUEST_REJECTED", 4, {"message": "Only the current leader may continue"})
	client.standings_controller.update_results_screen()
	context.expect_false(client.standings_controller._rematch_requested, "result action rejection clears controller pending state")
	context.expect_true(client.standings_controller.results_action_note.text.contains("Only the current leader"), "result rejection remains visible in the results surface")
	_validate_departed_winner(context, client)
	client.match_state.update_fields({"state_name": "ACTIVE_HEAT"})
	client.network_world.set_network_active(true)
	client.standings_controller._scoreboard_rows_dirty = true
	client.standings_controller.update_scoreboard()
	var scoreboard_row: Node = client.standings_controller.scoreboard_rows_container.get_child(0)
	client.standings_controller.update_scoreboard()
	context.expect_equal(client.standings_controller.scoreboard_rows_container.get_child(0), scoreboard_row, "unchanged scoreboard refresh retains row nodes")
	client._show_connection_screen("Review finished")
	client._on_match_event(MatchEventTypes.STATE_CHANGED, 10, {"state_name": MatchStateNames.DRAFT, "map_id": "map_from_a_newer_build"})
	context.expect_true(client.connection_controller.is_visible() and not client.network_world._network_active, "an unknown map ID returns the client to the menu instead of drawing a fallback map")
	context.expect_true(client.latest_match_payload.get("map_id", "") != "map_from_a_newer_build", "an unknown map ID is never applied")
	context.expect_equal(client.draft_controller.active_offer_deadline, -1, "session navigation clears owned draft deadline")
	context.expect_false(client.draft_controller.draft_panel.visible or client.standings_controller.results_panel.visible or client.standings_controller.scoreboard_panel.visible, "session navigation closes all owned match screens")
	client.free()


static func _global_pause_shortcut(context: TestContext, client: Node) -> void:
	var original_bridge: NetworkBridge = client.bridge
	var recording := RecordingBridge.new()
	recording.session.local_peer_id = 2
	recording.session.latest_lobby_state = {"leader_id": 2}
	client.bridge = recording
	client.input_profiles.set_scheme(InputProfileManager.Scheme.KEYBOARD_MOUSE, false)
	client.input_profiles.restore_active_defaults(false)
	client.latest_match_payload = {"state_name": "ACTIVE_HEAT"}
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F10
	key.pressed = true
	client.pause_menu.overlay.visible = true
	client._input(key)
	context.expect_equal(recording.pause_requests, [true], "F10 requests global pause from inside the pilot menu")
	client.network_world.apply_match_pause(true)
	client._update_global_pause_ui()
	context.expect_true(client.pause_menu.global_pause_notice.text.contains("F10 to resume"), "paused host sees the current shortcut")
	key.echo = true
	client._input(key)
	context.expect_equal(recording.pause_requests.size(), 1, "holding F10 cannot repeatedly toggle pause")
	key.echo = false
	key.pressed = false
	client._input(key)
	context.expect_equal(recording.pause_requests.size(), 1, "releasing F10 cannot toggle pause")
	key.pressed = true
	client._input(key)
	context.expect_equal(recording.pause_requests, [true, false], "second F10 press requests authoritative resume")
	recording.session.latest_lobby_state.leader_id = 3
	client._input(key)
	client._update_global_pause_ui()
	context.expect_equal(recording.pause_requests.size(), 2, "guest hotkey cannot request global pause or resume")
	context.expect_false(client.pause_menu.global_pause_notice.text.contains("F10"), "guests see waiting text instead of a host shortcut")
	recording.session.latest_lobby_state.leader_id = 2
	var remapped := InputEventKey.new()
	remapped.physical_keycode = KEY_F9
	remapped.pressed = true
	client.input_profiles.rebind(&"global_pause", remapped, false)
	client._update_global_pause_ui()
	client._input(key)
	context.expect_equal(recording.pause_requests.size(), 2, "old F10 shortcut stops working after rebinding")
	client._input(remapped)
	context.expect_equal(recording.pause_requests.size(), 3, "remapped global pause shortcut takes effect")
	context.expect_true(client.pause_menu.global_pause_notice.text.contains("F9 to resume"), "intermission notice follows the remapped shortcut")
	client.latest_match_payload = {"state_name": "LOBBY"}
	client._input(remapped)
	context.expect_equal(recording.pause_requests.size(), 3, "host hotkey does nothing in the lobby")
	client.match_state.reset()
	client.network_world.reset_session()
	client.pause_menu.overlay.visible = false
	client.bridge = original_bridge
	client.input_profiles.restore_active_defaults(false)
	recording.free()


static func _independent_controllers(context: TestContext, parent: Node) -> void:
	var fixture := Node.new()
	parent.add_child(fixture)
	var canvas := CanvasLayer.new()
	fixture.add_child(canvas)
	var audio := AudioDirector.new()
	fixture.add_child(audio)
	var profiles := InputProfileManager.new()
	fixture.add_child(profiles)
	var theme := preload("res://src/client/ui/design_tokens.gd").create_interface_theme()
	var settings := preload("res://src/client/ui/settings_controller.gd").new()
	fixture.add_child(settings)
	settings.accessibility_preferences = MemoryPreferences.new()
	settings.configure(audio, profiles, theme)
	settings.register_interface_scope(canvas)
	settings._create_settings_overlay(canvas)
	var events := {"closed": 0, "accessibility": 0, "inspected": 0, "inspection_closed": 0, "observations": 0}
	settings.close_requested.connect(func() -> void: events.closed += 1)
	settings.accessibility_changed.connect(func() -> void: events.accessibility += 1)
	settings.settings_back_button.pressed.emit()
	context.expect_equal(events.closed, 1, "standalone settings emits navigation intent without a client root")
	settings._change_accessibility_setting("high_contrast", true)
	settings.apply_accessible_theme()
	context.expect_equal(events.accessibility, 1, "standalone settings publishes changed accessibility preferences")
	var label := Label.new()
	label.add_theme_color_override("font_color", Color("224466"))
	canvas.add_child(label)
	settings._refresh_accessible_nodes()
	context.expect_true(label.has_meta("accessible_original_font_color"), "registered settings scope applies contrast to dynamically added UI")
	var outside := Label.new()
	fixture.add_child(outside)
	settings._refresh_accessible_nodes()
	context.expect_false(outside.has_meta("accessible_original_font_color"), "settings does not restyle unrelated interface trees")
	settings.accessibility_preferences.set_values({"high_contrast": false})
	settings.apply_accessible_theme()
	context.expect_equal(label.get_theme_color("font_color"), Color("224466"), "registered scope restores semantic colour when contrast is disabled")
	var transient := Control.new()
	fixture.add_child(transient)
	settings.register_interface_scope(transient)
	transient.free()
	settings.apply_accessible_theme()
	var bridge := RecordingBridge.new()
	fixture.add_child(bridge)
	bridge.session.local_peer_id = 2
	bridge.session.latest_lobby_state = {"leader_id": 2, "players": [{"peer_id": 2, "display_name": "Host", "team_id": 1}]}
	var payload := {"state_name": "MATCH_RESULT", "match_winner": 2, "participant_peer_ids": [2], "teams": {"2": 2}, "scores": {2: {"round_wins": 3}}, "builds": {2: {&"heavy_rounds": 1}}}
	var standings := preload("res://src/client/ui/standings_screen_controller.gd").new()
	fixture.add_child(standings)
	standings.configure(bridge, audio, CardCatalog.create_default(), theme, canvas, func() -> Dictionary:
		events.observations += 1
		return payload.duplicate(true)
	, func() -> bool: return true)
	standings.inspection_requested.connect(func(_button: CardHoverButton) -> void: events.inspected += 1)
	standings.inspection_close_requested.connect(func() -> void: events.inspection_closed += 1)
	standings.create_ui()
	var admin_rights := {"unlocked": false}
	standings.set_admin_access_provider(func() -> bool: return bool(admin_rights.unlocked))
	standings.update_results_screen()
	context.expect_equal(events.observations, 1, "standings takes one match observation for the whole refresh")
	standings.update_results_screen()
	context.expect_equal(events.observations, 1, "unchanged standings frames do not copy match state again")
	context.expect_equal(standings._player_team(2), 2, "standings resolves string-keyed match teams before lobby teams")
	bridge.session.latest_lobby_state = {"leader_id": 3, "players": [{"peer_id": 2, "display_name": "Renamed"}, {"peer_id": 3, "display_name": "Guest"}]}
	payload.scores[2].round_wins = 9
	context.expect_equal(standings._player_name(2), "Host", "standings rows share a stable roster observation")
	context.expect_equal(standings._result_score(2).round_wins, 3, "standings holds a detached nested match observation")
	var flow := standings.results_standings_container.find_child("FinalBuildCards", true, false)
	(flow.get_child(0) as CardHoverButton).request_inspection()
	context.expect_equal(events.inspected, 1, "standalone standings emits card inspection intent")
	standings.invalidate_context()
	standings.update_results_screen()
	context.expect_true(standings.results_rematch_button.disabled, "standings refresh revokes actions after leadership changes")
	standings._on_results_rematch_pressed()
	context.expect_equal(bridge.rematches, 0, "guest cannot submit a disabled result action")
	admin_rights.unlocked = true
	standings.update_results_screen()
	context.expect_false(standings.results_extend_button.disabled, "authenticated admin can add rounds after final results")
	context.expect_false(standings.results_return_button.disabled, "authenticated admin can return players to lobby after final results")
	context.expect_false(standings.results_rematch_button.disabled, "authenticated admin can start a fresh rematch")
	admin_rights.unlocked = false
	standings.update_results_screen()
	context.expect_true(standings.results_extend_button.disabled and standings.results_return_button.disabled, "locking admin removes final-results controls from a guest")
	bridge.session.latest_lobby_state = {"leader_id": 2, "players": [{"peer_id": 2, "display_name": "Host"}]}
	standings.invalidate_context()
	standings.update_results_screen()
	standings._on_results_rematch_pressed()
	standings._on_results_rematch_pressed()
	context.expect_equal(bridge.rematches, 1, "leader rematch is submitted once while awaiting authority")
	standings.reset_session()
	context.expect_equal(events.inspection_closed, 1, "session reset requests inspection closure")
	fixture.free()


static func _heading_count(canvas: Node, text: String) -> int:
	var count := 0
	for label in canvas.find_children("*", "Label", true, false):
		if (label as Label).text == text:
			count += 1
	return count


static func _validate_departed_winner(context: TestContext, client: Node) -> void:
	var results: Node = client.standings_controller
	var pilots: Array = [{"peer_id": 2, "display_name": "Ace", "participant": true, "team_id": 1}, {"peer_id": 3, "display_name": "Rival", "participant": true, "team_id": 2}]
	var watcher := {"peer_id": 4, "display_name": "Watcher", "participant": false}
	results.latest_match_payload = {"state_name": "MATCH_RESULT", "match_winner": 2, "participant_peer_ids": [2, 3], "scores": {}, "players": pilots, "can_extend_match": true}
	results._context_dirty = false
	results._lobby_state = {"leader_id": 3, "players": pilots + [watcher]}
	var previous_peer: int = client.bridge.local_peer_id
	client.bridge.session.local_peer_id = 3
	results.update_results_screen()
	context.expect_false(results.results_rematch_button.disabled, "two competitors on the results screen can rematch")
	results._lobby_state = {"leader_id": 3, "players": [pilots[1], watcher]}
	results._results_rows_dirty = false
	results.update_results_screen()
	context.expect_true(results.results_winner_label.text.contains("ACE"), "the winner is still named after leaving the results screen")
	context.expect_true(results.results_rematch_button.disabled and results.results_extend_button.disabled, "a spectator does not stand in for the competitor who left")
	context.expect_false(results.results_return_button.disabled, "the remaining leader can still exit to the lobby")
	var team_payload := {"can_extend_match": true, "game_mode": GameModeRules.Mode.TEAM_DEATH_MATCH, "participant_peer_ids": [2, 3, 5], "teams": {2: 1, 3: 2, 5: 1}}
	context.expect_true(StandingsModel.can_extend(team_payload, {"players": pilots}), "two teams can keep playing")
	context.expect_false(StandingsModel.can_extend(team_payload, {"players": [pilots[0], {"peer_id": 5}]}), "one remaining team cannot keep playing")
	context.expect_equal(StandingsModel.pilot_name(9, {}, {}), "Pilot 9", "an unknown pilot keeps the fallback name")
	client.bridge.session.local_peer_id = previous_peer
	results.invalidate_context()
