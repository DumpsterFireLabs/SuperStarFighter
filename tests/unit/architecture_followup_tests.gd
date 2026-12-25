extends RefCounted

const MatchState = preload("res://src/client/network/client_match_state.gd")
const ServerRuntime = preload("res://src/server/server_runtime.gd")
const SettingsStore = preload("res://src/client/settings_store.gd")


class SnapshotCountingCoordinator extends AuthoritativeMatchCoordinator:
	var snapshots: int = 0

	func current_state_payload() -> Dictionary:
		snapshots += 1
		return super.current_state_payload()


class SlowWriter extends "res://src/server/server_log_writer.gd":
	var entered := Semaphore.new()
	var release := Semaphore.new()
	var writes: Array[String] = []

	func _write_output(text: String) -> void:
		if writes.is_empty():
			entered.post()
			release.wait()
		writes.append(text)


static func run(context: TestContext) -> void:
	_overtime_logging(context)
	_shared_match_state(context)
	_presentation_membership(context)
	_slow_logging(context)
	_settings_sections(context)
	_match_config_copy_guard(context)
	_match_name_constants(context)
	_client_diagnostics(context)
	var simulation_source := FileAccess.get_file_as_string("res://src/shared/combat/projectile_simulation.gd")
	context.expect_false(simulation_source.contains("world._"), "ProjectileSimulation uses only the world's public simulation members")


## The constants are the wire values; pin them so a rename is caught here.
static func _match_name_constants(context: TestContext) -> void:
	context.expect_equal(MatchStateNames.ALL, Array(MatchStateMachine.State.keys()).map(func(key: Variant) -> String: return String(key)), "MatchStateNames lists every MatchStateMachine.State key in order")
	var event_names: Dictionary = (MatchEventTypes as Script).get_script_constant_map()
	context.expect_equal(event_names.size(), 17, "MatchEventTypes defines the seventeen match event types")
	for constant_name: String in event_names:
		context.expect_equal(event_names[constant_name], StringName(constant_name), "MatchEventTypes.%s sends its own name on the wire" % constant_name)
	for constant_name: String in (ObjectiveTransition as Script).get_script_constant_map():
		context.expect_equal((ObjectiveTransition as Script).get_script_constant_map()[constant_name], StringName(constant_name), "ObjectiveTransition.%s sends its own name on the wire" % constant_name)


## MatchConfig fields that are deliberately not part of the lobby state sent
## to clients. Every other field must appear in ServerLobby.serialize().
const MATCH_CONFIG_SERVER_ONLY_FIELDS: Array[String] = [
	"protocol_version",
	"port",
	"draft_duration_seconds",
	"countdown_duration_seconds",
	"heat_result_duration_seconds",
	"round_result_duration_seconds",
]


static func _match_config_fields(config: MatchConfig) -> Array[String]:
	var fields: Array[String] = []
	for property in config.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE:
			fields.append(String(property.name))
	return fields


static func _match_config_copy_guard(context: TestContext) -> void:
	var defaults := MatchConfig.new()
	var original := MatchConfig.new()
	var fields := _match_config_fields(original)
	context.expect_true(fields.has("random_powerups_permanent"), "MatchConfig field discovery sees script variables")
	for field in fields:
		var value: Variant = original.get(field)
		match typeof(value):
			TYPE_BOOL:
				original.set(field, not value)
			TYPE_INT:
				original.set(field, int(value) + 1)
			TYPE_FLOAT:
				original.set(field, float(value) + 1.5)
			TYPE_DICTIONARY:
				(value as Dictionary)["__copy_probe__"] = true
			TYPE_ARRAY:
				(value as Array).reverse()
		context.expect_true(original.get(field) != defaults.get(field), "copy guard varies MatchConfig.%s from its default; extend the guard for its type" % field)
	var copy := original.duplicate_config()
	for field in fields:
		context.expect_equal(copy.get(field), original.get(field), "duplicate_config preserves MatchConfig.%s" % field)
		var copied: Variant = copy.get(field)
		if copied is Dictionary:
			(copied as Dictionary)["__independence_probe__"] = true
			context.expect_false((original.get(field) as Dictionary).has("__independence_probe__"), "duplicate_config copies MatchConfig.%s instead of sharing it" % field)
		elif copied is Array:
			(copied as Array).clear()
			context.expect_false((original.get(field) as Array).is_empty(), "duplicate_config copies MatchConfig.%s instead of sharing it" % field)
	var lobby_state := ServerLobby.new().serialize()
	for field in fields:
		if field in MATCH_CONFIG_SERVER_ONLY_FIELDS:
			continue
		context.expect_true(lobby_state.has(field), "ServerLobby.serialize publishes MatchConfig.%s, or the field is listed as server-only in architecture_followup_tests.gd" % field)
	for field in MATCH_CONFIG_SERVER_ONLY_FIELDS:
		context.expect_true(fields.has(field), "server-only MatchConfig field %s still exists" % field)


static func _overtime_logging(context: TestContext) -> void:
	var world := AuthoritativeWorld.new()
	var coordinator := SnapshotCountingCoordinator.new(ServerLobby.new(), world, 7, 1.0)
	coordinator.machine.state = MatchStateMachine.State.ACTIVE_HEAT
	coordinator.machine.state_entered_tick = 100
	coordinator.machine.round_number = 1
	coordinator.machine.heat_number = 1
	var bridge := NetworkBridge.new()
	bridge.world = world
	bridge.match_coordinator = coordinator
	var lines: Array[String] = []
	bridge.log_output = func(line: String) -> void: lines.append(line)
	world.server_tick = 159
	bridge._log_overtime_if_needed()
	context.expect_empty(lines, "overtime logging waits for the deadline")
	world.server_tick = 160
	for tick in 120:
		bridge._log_overtime_if_needed()
	context.expect_equal(lines.size(), 1, "overtime is logged once per heat")
	context.expect_equal(JSON.parse_string(lines[0]).server_tick, 160, "overtime record preserves its trigger tick")
	coordinator.machine.heat_number = 2
	coordinator.machine.state_entered_tick = 200
	world.server_tick = 260
	bridge._log_overtime_if_needed()
	context.expect_equal(lines.size(), 2, "the next heat gets its own overtime record")
	context.expect_equal(JSON.parse_string(lines[1]).heat, 2, "overtime record preserves heat identity")
	context.expect_equal(coordinator.snapshots, 0, "overtime logging never serializes a full match snapshot")
	bridge.free()


static func _shared_match_state(context: TestContext) -> void:
	var state := MatchState.new()
	var source := {"builds": {1: {&"reinforced_hull": 1}}, "alive_peer_ids": [1]}
	state.replace(source)
	source.builds[1].clear()
	context.expect_equal(state.payload.builds[1][&"reinforced_hull"], 1, "match state detaches incoming nested builds")
	context.expect_true(state.payload.is_read_only() and state.payload.builds[1].is_read_only() and state.payload.alive_peer_ids.is_read_only(), "shared observations are recursively read-only")
	var notifications := [0]
	state.changed.connect(func() -> void: notifications[0] += 1)
	var retained := state.payload
	var replacements := {"objective": {"progress": [{"points": 4}]}, "alive_peer_ids": [1, 2]}
	state.update_fields(replacements)
	replacements.objective.progress[0].points = 99
	replacements.alive_peer_ids.clear()
	context.expect_equal(state.payload.objective.progress[0].points, 4, "field updates detach deeply aliased incoming dictionaries and arrays")
	context.expect_equal(state.payload.alive_peer_ids, [1, 2], "field updates detach replaced arrays")
	context.expect_true(state.payload.objective.progress.is_read_only() and state.payload.objective.progress[0].is_read_only(), "replacement containers reject nested mutation")
	context.expect_true(retained.alive_peer_ids == [1] and not retained.has("objective"), "retained observations keep earlier arrays and root membership")
	context.expect_equal(notifications[0], 1, "a batched field update emits one UI invalidation")
	state.apply_objective({"progress": 10}, 20, true)
	context.expect_false(state.apply_objective({"progress": 9}, 19), "older objective update is rejected")
	context.expect_false(state.apply_objective({"progress": 0}, 20), "same-tick lower priority objective update is rejected")
	context.expect_equal(notifications[0], 2, "rejected objective updates do not invalidate UI")
	state.replace({"objective": {"progress": -1}, "builds": {1: {&"reinforced_hull": 1}}}, 19)
	context.expect_equal(state.payload.objective.progress, 10, "older full state preserves the newer objective while refreshing builds")
	state.reset()
	context.expect_true(state.apply_objective({"progress": 1}, 1), "reset accepts a new session with earlier ticks")
	state.replace({"builds": {1: {&"reinforced_hull": 1}}})
	var old := state.payload
	state.update_fields({"builds": {1: {&"twin_shot": 2}}})
	context.expect_true(old.builds[1].has(&"reinforced_hull"), "an earlier observation remains stable after publication")
	var view := NetworkWorldView.new()
	view.match_state = state
	view.local_peer_id = 1
	view.apply_builds({1: {&"reinforced_hull": 2}})
	context.expect_equal(state.payload.builds[1][&"reinforced_hull"], 2, "world build updates publish to the shared screen state owner")
	context.expect_true(view.local_prediction.local_stats.max_health > 100.0, "prediction derives from the published build")
	context.expect_true(view.local_prediction.context == view.replicated_visuals.context, "presentation owners share session observations without the coordinating view")
	view.reset_session()
	context.expect_empty(state.payload, "session reset clears the shared screen and world observation together")
	view.free()


static func _presentation_membership(context: TestContext) -> void:
	var authority := ProjectileRegistry.new()
	var visuals := ProjectileRegistry.presentation_store()
	for id in range(1, GameConstants.MAX_PROJECTILES_PER_OWNER + 2):
		authority.add(ProjectileState.create(id, 1, id, Vector2.ZERO, 0.0, CombatStats.create_base()))
		visuals.add(ProjectileState.create(id, 1, id, Vector2.ZERO, 0.0, CombatStats.create_base()))
	visuals.add(ProjectileState.create(-1, 1, 100, Vector2.ZERO, 0.0, CombatStats.create_base()))
	context.expect_equal(authority.size(), GameConstants.MAX_PROJECTILES_PER_OWNER, "authority still enforces the combat projectile allowance")
	context.expect_true(visuals.get_projectile(1) != null and visuals.get_projectile(-1) != null, "speculation and reordered membership do not evict authoritative presentation")
	visuals.transfer_owner(1, 2)
	context.expect_equal(visuals.count_for_owner(2), 1, "presentation storage retains indexed ownership without budget policy")
	context.expect_equal(visuals.budget_evictions, 0, "presentation never makes independent authority budget decisions")


static func _slow_logging(context: TestContext) -> void:
	var parent := Node.new()
	var runtime := ServerRuntime.new()
	var writer := SlowWriter.new()
	var bridge := runtime.attach(parent, writer)
	bridge._log("info", "blocked_sink")
	writer.entered.wait()
	# The worker is deliberately blocked until after the producer returns.
	bridge._log("info", "while_sink_blocked")
	context.expect_equal(bridge.log_status.call().queued_batches, 1, "shared runtime accepts logs while its output sink is blocked")
	writer.release.post()
	runtime.stop()
	context.expect_equal(writer.writes.size(), 2, "runtime shutdown drains all queued records")
	context.expect_false(writer._thread.is_started(), "shared runtime joins its worker before disposing transport nodes")
	context.expect_false(bridge.log_output.is_valid(), "shutdown detaches worker callbacks")
	runtime.stop()
	parent.free()


static func _settings_sections(context: TestContext) -> void:
	context.expect_true(SettingsStore.active_path.begins_with(TestContext.SCRATCH_DIRECTORY), "test runs keep their settings in the scratch folder")
	var profiles := InputProfileManager.new()
	context.expect_equal(profiles.settings_path, SettingsStore.active_path, "input bindings follow the active settings path")
	profiles.free()
	var path := context.scratch_path("architecture-settings.cfg")
	context.expect_equal(SettingsStore.update(func(config: ConfigFile) -> void:
		config.set_value("audio", "master", 37)
	, path), OK, "settings store creates an absent settings file")
	context.expect_equal(SettingsStore.update(func(config: ConfigFile) -> void:
		config.set_value("video", "width", 1600)
	, path), OK, "settings store saves a separate preference section")
	var result := ConfigFile.new()
	result.load(path)
	context.expect_equal(result.get_value("audio", "master"), 37, "saving video settings preserves audio preferences")
	context.expect_equal(result.get_value("video", "width"), 1600, "settings store commits the requested preference")
	context.expect_equal(result.get_value(SettingsStore.META_SECTION, SettingsStore.SCHEMA_KEY), SettingsStore.SCHEMA_VERSION, "every save records the settings schema version")
	var unversioned := ConfigFile.new()
	unversioned.set_value("audio", "master", 50)
	unversioned.save(path)
	var loaded := ConfigFile.new()
	context.expect_equal(SettingsStore.load_into(loaded, path), OK, "settings loads through the migrating reader")
	context.expect_equal(SettingsStore.schema_of(loaded), 1, "files from before versioning read as schema 1")
	context.expect_equal(loaded.get_value("audio", "master"), 50, "schema 1 needs no migration")
	DirAccess.remove_absolute(path)


static func _client_diagnostics(context: TestContext) -> void:
	var diagnostics := preload("res://src/client/client_diagnostics.gd")
	var fields: Dictionary = diagnostics.startup_fields()
	context.expect_equal(fields.get("game_version"), GameConstants.GAME_VERSION, "client startup line names the build")
	context.expect_equal(fields.get("protocol_version"), GameConstants.PROTOCOL_VERSION, "client startup line names the protocol")
	context.expect_equal(fields.get("packet_version"), NetworkProtocol.PACKET_VERSION, "client startup line names the packet format")
	for key in ["os", "renderer", "window_size", "engine"]:
		context.expect_true(fields.has(key), "client startup line records %s" % key)
	for key in fields:
		context.expect_false(String(key).contains("password") or String(key).contains("token") or String(key).contains("address") or String(key).contains("host"), "client startup line carries no credentials or addresses (%s)" % key)
	context.expect_true(String(diagnostics.log_folder()).ends_with("logs"), "the log folder is user://logs")
	context.expect_true(bool(ProjectSettings.get_setting("debug/file_logging/enable_file_logging.pc", false)), "desktop builds write a rotating log file")
