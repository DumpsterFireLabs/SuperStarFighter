extends RefCounted

const Commands = preload("res://src/shared/network/lobby_match_commands.gd")


class CommandBridge extends NetworkBridge:
	var broadcasts := 0
	var rejected := 0
	func _broadcast_lobby_state() -> void:
		broadcasts += 1
	func _send_request_rejected(_peer: int, _message: String) -> void:
		rejected += 1


class AdmissionBridge extends NetworkBridge:
	func _send_control_to_peer(_peer_id: int, _method: StringName, _arguments: Array) -> void:
		pass

	func _broadcast_to_admitted(_method: StringName, _arguments: Array, _excluded: Dictionary = {}) -> void:
		pass

	func _log(_level: String, _event: String, _fields: Dictionary = {}) -> void:
		pass


class RecordingBridge extends NetworkBridge:
	var log_writes: Array[String] = []

	func _write_log_output(text: String) -> void:
		log_writes.append(text)


class RecordingLogWriter extends "res://src/server/server_log_writer.gd":
	var writes: Array[String] = []

	func _write_output(text: String) -> void:
		writes.append(text)


class RecordingReplication extends NetworkReplicationScheduler:
	var calls: Array[StringName] = []

	func _send_player_snapshots(_lobby: ServerLobby, _world: AuthoritativeWorld) -> void:
		calls.append(&"players")

	func _send_projectile_batch(_lobby: ServerLobby, _world: AuthoritativeWorld) -> void:
		calls.append(&"projectiles")

	func _send_mine_detonations(_lobby: ServerLobby, _world: AuthoritativeWorld) -> void:
		calls.append(&"mines")

	func _send_projectile_correction(_lobby: ServerLobby, _world: AuthoritativeWorld) -> void:
		calls.append(&"corrections")

	func _send_combat_feedback(_lobby: ServerLobby, _world: AuthoritativeWorld) -> void:
		calls.append(&"feedback")


class RecoveryFixture extends RefCounted:
	var scheduler := NetworkReplicationScheduler.new()
	var lobby := ServerLobby.new()
	var world := AuthoritativeWorld.new()
	# peer_id -> decoded complete-snapshot chunks received.
	var received: Dictionary = {}
	var recovery_bytes: int = 0
	var snapshots: int = 0
	var snapshots_by_peer: Dictionary = {}
	var max_chunks_in_one_tick: int = 0
	var _chunks_this_tick: int = 0

	func _init(peer_count: int, projectile_count: int) -> void:
		for peer in range(1, peer_count + 1):
			lobby.admit(peer, "P%d" % peer)
			world.add_peer(peer)
		lobby.match_active = true
		for index in projectile_count:
			world.projectile_registry.add(ProjectileState.create(index + 1, 100 + index / 32, index, Vector2(700, 700), 0, CombatStats.create_base()))
		scheduler.projectile_recovery_ready.connect(_on_chunk)
		scheduler.player_snapshot_ready.connect(_on_snapshot)

	# Bound methods, not lambdas: a lambda capturing self would form a cycle
	# through the scheduler this fixture owns.
	func _on_snapshot(peer_id: int, _packet: PackedByteArray) -> void:
		snapshots += 1
		snapshots_by_peer[peer_id] = int(snapshots_by_peer.get(peer_id, 0)) + 1

	func _on_chunk(peer_id: int, packet: PackedByteArray) -> void:
		var chunks: Array = received.get(peer_id, [])
		chunks.append(ProjectilePacketCodec.decode_correction(packet))
		received[peer_id] = chunks
		recovery_bytes += packet.size()
		_chunks_this_tick += 1

	func run(first_tick: int, last_tick: int) -> void:
		for tick in range(first_tick, last_tick + 1):
			world.server_tick = tick
			_chunks_this_tick = 0
			scheduler.replicate_tick(tick, lobby, world)
			max_chunks_in_one_tick = maxi(max_chunks_in_one_tick, _chunks_this_tick)

	func chunk_count(peer_id: int) -> int:
		return (received.get(peer_id, []) as Array).size()

	func total_chunks() -> int:
		var total := 0
		for chunks: Array in received.values(): total += chunks.size()
		return total

	func is_complete(peer_id: int, expected_chunks: int) -> bool:
		var chunks: Array = received.get(peer_id, [])
		if chunks.size() != expected_chunks:
			return false
		for index in chunks.size():
			var chunk: Dictionary = chunks[index]
			if not chunk.ok or not bool(chunk.complete_snapshot) or int(chunk.chunk_index) != index or int(chunk.chunk_count) != expected_chunks:
				return false
		return true


class AdminBridge extends NetworkBridge:
	var emitted: Array[StringName] = []

	func _broadcast_match_event(event_type: StringName, _payload: Dictionary) -> void:
		emitted.append(event_type)

	func _drain_match_coordinator() -> void:
		pass


static func run(context: TestContext) -> void:
	var command_bridge := CommandBridge.new()
	command_bridge.lobby = ServerLobby.new()
	command_bridge.lobby.admit(2, "Host")
	command_bridge.lobby.admit(3, "Guest")
	command_bridge._apply_command_outcome(3, Commands.apply_setting(command_bridge.lobby, 3, &"rounds_to_win", 5))
	context.expect_equal(command_bridge.rejected, 1, "command service retains leader authorization")
	command_bridge._apply_command_outcome(2, Commands.apply_setting(command_bridge.lobby, 2, &"rounds_to_win", 5))
	context.expect_equal(command_bridge.lobby.config.rounds_to_win, 5, "command service applies accepted settings")
	context.expect_equal(command_bridge.broadcasts, 1, "accepted command publishes once")
	command_bridge.free()
	_lobby_commands_without_bridge(context)
	_lobby_setting_descriptors(context)
	_lobby_setting_requests(context)
	_server_tick_metrics(context)
	_reconnect_reservations(context)
	_late_spectators_in_npc_matches(context)
	_operator_commands(context)
	_seat_keeping_departures(context)
	_admission_queue(context)
	_transport_liveness(context)
	_proxy_mode(context)
	_transport_congestion(context)
	_transport_resync(context)
	_server_health(context)
	_admin_restart(context)
	_server_log_batching(context)
	_server_log_worker(context)
	var first := NetworkBridge.new()
	var second := NetworkBridge.new()
	context.expect_true(first.session != second.session and first.replication != second.replication, "each bridge owns an independent session and packet scheduler")
	first.session.role = NetworkBridge.Role.CLIENT
	first.session.local_peer_id = 17
	first.session._client_password = "session-secret"
	first.session._configuration = {"lobby_password": "session-secret"}
	first.session.latest_lobby_state = {"revision": 91}
	first.session._pending_handshakes.begin(17, 10.0, "challenge")
	first.session._pending_disconnects[17] = 15.0
	first.session._peer_auth_sources[17] = "127.0.0.1"
	first.session._malformed_control_strikes[17] = 1
	first.session._blocked_sources["127.0.0.1"] = true
	first.session._ban_file_path = "user://unused-owner-test.json"
	first.session._authentication_attempt_limiter.register_failure("127.0.0.1", 10.0)
	first.replication._projectile_message_sequence = 0xffff
	context.expect_equal(first.replication._next_projectile_message_sequence(), 0, "owner preserves uint16 projectile sequence rollover")
	first.replication._projectile_correction_cursor = 41
	first.replication._projectile_correction_send_count = 9
	first._accept_projectile_correction_chunk({"server_tick": 10, "complete_snapshot": true, "batch_sequence": 7, "chunk_count": 2, "chunk_index": 0, "spawned": []})
	context.expect_equal(first.local_peer_id, 17, "bridge identity observes session-owned state")
	context.expect_equal(first.replication._projectile_correction_cursor, 41, "correction cursor belongs only to the replication owner")
	context.expect_empty(second.session._pending_disconnects, "parallel bridge sessions cannot share disconnect timers")
	first.stop()
	context.expect_equal(first.role, NetworkBridge.Role.NONE, "teardown marks role inactive before releasing transport")
	context.expect_equal(first.local_peer_id, 0, "teardown releases client identity")
	context.expect_true(first.session._client_password.is_empty() and first.session._configuration.is_empty(), "teardown clears retained authentication secrets")
	context.expect_true(first.session._pending_handshakes.size() == 0 and first.session._pending_disconnects.is_empty(), "teardown clears admission and deferred disconnect state")
	context.expect_true(first.session._peer_auth_sources.is_empty() and first.session._malformed_control_strikes.is_empty(), "teardown clears per-peer admission isolation state")
	context.expect_true(first.session._blocked_sources.is_empty() and first.session._ban_file_path.is_empty(), "teardown clears in-memory source policy without writing its disk file")
	context.expect_true(first.replication._projectile_message_sequence == 0 and first.replication._projectile_correction_cursor == 0 and first.replication._projectile_correction_send_count == 0, "teardown resets packet sequence and correction scheduling")
	context.expect_empty(first.replication._projectile_correction_assembler._chunks, "teardown discards incomplete correction chunks before reconnect")
	context.expect_empty(first.latest_lobby_state, "teardown clears the prior server lobby revision")
	context.expect_empty(first.session._authentication_attempt_limiter._states, "teardown clears authentication throttling lifetime")
	first.stop()
	context.expect_equal(first.get_network_statistics().rtt_ms, -1, "repeated teardown retains unavailable transport statistics")
	first.free()
	second.free()
	_schedule(context)
	_missile_corrections(context)
	_ban_persistence(context)
	_replication_contract(context)
	_recovery_budget(context)
	_admission_broadcast_lifetime(context)
	_session_observations(context)


static func _seat_keeping_departures(context: TestContext) -> void:
	var runtime := Node.new()
	var session := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	var departures: Dictionary = {}
	session.peer_departed.connect(func(peer_id: int, keeps_seat: bool) -> void: departures[peer_id] = keeps_seat)
	session.operator_kick(11, "Kicked")
	session.reject_connection(12, NetworkProtocol.REJECT_MALFORMED_TRAFFIC)
	session.schedule_disconnect(13)
	for peer_id in [10, 11, 12, 13]:
		session._on_server_peer_disconnected(peer_id)
	context.expect_true(departures[10], "a dropped connection keeps its match seat")
	context.expect_false(departures[11], "a kicked player does not keep a match seat")
	context.expect_false(departures[12], "a rejected peer does not keep a match seat")
	context.expect_false(departures[13], "an ejected or leaving peer does not keep a match seat")
	session._on_server_peer_disconnected(11)
	context.expect_true(departures[11], "a removal applies only to that one departure")
	runtime.free()


static func _admin_restart(context: TestContext) -> void:
	var bridge := AdminBridge.new()
	bridge.session.role = NetworkBridge.Role.SERVER
	bridge.lobby = ServerLobby.new()
	bridge.world = AuthoritativeWorld.new()
	context.expect_false(bridge.operator_restart_match().ok, "admin restart rejects an idle server")
	bridge.lobby.admit(2, "First")
	bridge.lobby.admit(3, "Second")
	bridge.lobby.request_ready(2, true)
	bridge.lobby.request_ready(3, true)
	context.expect_true(bridge.lobby.request_start(2).ok, "admin restart fixture starts an active match")
	for peer_id in [2, 3]:
		bridge.world.add_peer(peer_id)
	bridge.match_coordinator = AuthoritativeMatchCoordinator.new(bridge.lobby, bridge.world, 12345)
	context.expect_true(bridge.match_coordinator.start(0), "admin restart fixture starts its coordinator")
	var prior := bridge.match_coordinator
	prior.machine.round_number = 3
	bridge.world.simulation_paused = true
	var result := bridge.operator_restart_match()
	context.expect_true(result.ok, "authenticated operator can restart an active match")
	context.expect_true(bridge.match_coordinator != prior, "restart replaces the old coordinator")
	context.expect_equal(bridge.match_coordinator.machine.round_number, 1, "restart begins at round one")
	context.expect_false(bridge.world.simulation_paused, "restart clears a server pause")
	context.expect_true(bridge.emitted.has(&"MATCH_START_ACCEPTED"), "restart announces its new match to clients")
	bridge.free()


static func _admission_broadcast_lifetime(context: TestContext) -> void:
	var bridge := CommandBridge.new()
	bridge.session.role = NetworkBridge.Role.SERVER
	bridge._admission_lobby_broadcast_pending = true
	bridge._flush_admission_lobby_state()
	bridge._flush_admission_lobby_state()
	context.expect_equal(bridge.broadcasts, 1, "one scheduled admission broadcast consumes all pending roster changes")
	bridge._admission_lobby_broadcast_pending = true
	bridge.stop()
	bridge._flush_admission_lobby_state()
	context.expect_equal(bridge.broadcasts, 1, "deferred admission callback cannot publish after shutdown")
	bridge.free()


static func _server_log_worker(context: TestContext) -> void:
	var writer := RecordingLogWriter.new(12)
	writer.enqueue("first")
	writer.enqueue("second")
	writer.enqueue("over-capacity")
	context.expect_equal(writer.start(), OK, "dedicated log worker starts")
	writer.stop()
	context.expect_equal(writer.writes[0], "first\nsecond", "worker drains queued records in order before shutdown")
	context.expect_equal(writer.writes.size(), 2, "bounded worker reports output pressure explicitly")
	var overflow: Dictionary = JSON.parse_string(writer.writes[1])
	context.expect_equal(overflow.event, "server_log_overflow", "slow output produces a visible overflow marker")
	context.expect_equal(overflow.dropped_batches, 1, "worker accounts for batches beyond its memory bound")
	context.expect_equal(writer.status().dropped_batches, 1, "admin-visible log pressure survives draining the output queue")
	context.expect_equal(writer.status().queued_characters, 0, "shutdown drains the bounded producer queue")
	writer.stop()
	context.expect_false(writer._thread.is_started(), "repeated log shutdown leaves no running thread")


static func _server_log_batching(context: TestContext) -> void:
	var bridge := RecordingBridge.new()
	bridge._batch_tick_logs = true
	bridge._log("info", "first_event", {"count": 1})
	bridge._log("warning", "second_event", {"count": 2})
	context.expect_empty(bridge.log_writes, "tick events do not each flush the output sink")
	bridge._flush_tick_logs()
	context.expect_equal(bridge.log_writes.size(), 1, "a tick flush writes its complete event batch once")
	var lines := bridge.log_writes[0].split("\n")
	context.expect_equal(lines.size(), 2, "batching preserves JSON-line record boundaries")
	context.expect_equal(JSON.parse_string(lines[0]).event, "first_event", "batched logs preserve event order")
	context.expect_equal(JSON.parse_string(lines[1]).count, 2, "batched logs preserve structured fields")
	bridge._flush_tick_logs()
	context.expect_equal(bridge.log_writes.size(), 1, "an empty batch does not duplicate output")
	bridge._log("info", "outside_tick")
	context.expect_equal(bridge.log_writes.size(), 2, "startup and operator logs outside a tick remain immediate")
	bridge._batch_tick_logs = true
	bridge._log("info", "pending_shutdown")
	bridge.stop()
	context.expect_equal(bridge.log_writes.size(), 3, "teardown flushes any pending tick records")
	bridge.free()


static func _server_health(context: TestContext) -> void:
	var bridge := NetworkBridge.new()
	bridge.session.role = NetworkBridge.Role.SERVER
	bridge.lobby = ServerLobby.new()
	bridge.world = AuthoritativeWorld.new()
	bridge.metrics.start(Time.get_ticks_usec())
	context.expect_equal(bridge.operator_status().metrics_age_seconds, -1.0, "health has an explicit unavailable age before its first window")
	# Age the operational clock instead of sleeping. Frozen simulation time must
	# not prevent a report or retain timing samples indefinitely.
	bridge.world.simulation_paused = true
	bridge.world.server_tick = 42
	bridge.metrics.window_started_usec -= ServerTickMetrics.INTERVAL_USEC
	bridge._physics_process(1.0 / 60.0)
	context.expect_equal(bridge.world.server_tick, 42, "health reporting does not advance a paused match")
	context.expect_equal(bridge.metrics.window, 1, "paused idle server rotates health on wall time")
	context.expect_equal(bridge.metrics.sample_count(), 0, "paused health rotation releases timing samples")
	var status := bridge.operator_status()
	context.expect_equal(status.metrics.physics_samples, 1, "health counts callbacks independently of match ticks")
	context.expect_true(status.metrics.window_seconds >= 10.0 and status.metrics.physics_ticks_per_second < 1.0, "wall-time health exposes a stalled callback rate despite cheap simulation work")
	context.expect_true(status.metrics.simulation_paused, "operators can distinguish pause from simulation failure")
	status.metrics.clear()
	context.expect_false(bridge.operator_status().metrics.is_empty(), "admin status cannot mutate retained health metrics")
	bridge.world.simulation_paused = false
	bridge._physics_process(1.0 / 60.0)
	bridge.flush_metrics()
	context.expect_equal(bridge.metrics.window, 2, "shutdown flush includes an idle server's partial window")
	bridge.flush_metrics()
	context.expect_equal(bridge.metrics.window, 2, "repeated flush does not duplicate an empty health window")
	bridge.free()


static func _replication_contract(context: TestContext) -> void:
	# No bridge, scene tree or transport peer is needed to verify packet generation.
	var scheduler := NetworkReplicationScheduler.new()
	var lobby := ServerLobby.new()
	lobby.admit(7, "PacketPilot")
	lobby.match_active = true
	var first_world := AuthoritativeWorld.new()
	first_world.add_peer(7).position = Vector2(300, 400)
	first_world.server_tick = 60
	var packets: Array[Dictionary] = []
	var cues: Array[Dictionary] = []
	scheduler.player_snapshot_ready.connect(func(peer_id: int, packet: PackedByteArray) -> void:
		packets.append({"peer_id": peer_id, "decoded": PlayerSnapshotCodec.decode(packet)})
	)
	scheduler.combat_feedback_ready.connect(func(peer_id: int, tick: int, payload: Dictionary) -> void:
		cues.append({"peer_id": peer_id, "tick": tick, "payload": payload})
	)
	first_world.combatants[7].shield.active = true
	first_world.combatants[7].shield.try_absorb_contact(first_world.combatants[7].stats)
	scheduler.replicate_tick(60, lobby, first_world)
	context.expect_equal(packets[0].peer_id, 7, "packet output identifies its recipient without invoking RPC")
	context.expect_true(packets[0].decoded.ok, "independent scheduler emits a valid player packet")
	context.expect_equal(packets[0].decoded.states[0].position, Vector2(300, 400), "packet output uses the supplied authoritative world")
	context.expect_equal(cues[0].payload.shield_cues[0].blocks, 1, "independent feedback output retains authoritative shield events")
	var second_world := AuthoritativeWorld.new()
	second_world.add_peer(7).position = Vector2(900, 800)
	second_world.server_tick = 120
	scheduler.replicate_tick(120, lobby, second_world)
	context.expect_equal(packets[1].decoded.states[0].position, Vector2(900, 800), "rematch replication cannot retain a stale world binding")
	context.expect_true(scheduler.outbound_bytes() > 0, "replication owner accounts generated outbound bytes")
	scheduler.reset_outbound_bytes()
	context.expect_equal(scheduler.outbound_bytes(), 0, "metrics reset does not require writable bridge aliases")


static func _session_observations(context: TestContext) -> void:
	var bridge := NetworkBridge.new()
	var payload := {"revision": 1, "players": [{"peer_id": 7, "display_name": "Pilot"}]}
	bridge.session.accept_welcome(7, payload)
	payload.players[0].display_name = "Changed"
	var observed := bridge.latest_lobby_state
	observed.players.clear()
	context.expect_equal(bridge.local_peer_id, 7, "welcome command updates read-only bridge identity")
	context.expect_equal(bridge.latest_lobby_state.players[0].display_name, "Pilot", "session observations cannot mutate accepted lobby state")
	context.expect_false(bridge.session.accept_lobby_state({"revision": 1, "players": []}), "owner rejects a duplicated lobby revision")
	context.expect_true(bridge.session.accept_lobby_state({"revision": 2, "players": []}), "owner accepts a newer lobby revision")
	bridge.stop()
	context.expect_empty(bridge.latest_lobby_state, "teardown clears owned observations")
	bridge.free()


static func _missile_corrections(context: TestContext) -> void:
	var bridge := NetworkBridge.new()
	bridge.world = AuthoritativeWorld.new()
	for id in range(1, 121):
		bridge.world.projectile_registry.add(ProjectileState.create(id, id, 1, Vector2(300, 300), 0.0, CombatStats.create_base()))
	var missile := ProjectileState.create_missile(121, 1, Vector2(300, 300), 0.0, 2)
	bridge.world.projectile_registry.add(missile)
	for unused in 4:
		var active := bridge.replication._projectiles_for_correction(bridge.world, false)
		context.expect_equal(active.count(missile), 1, "each partial correction includes guided ordnance exactly once beyond the rotating bullet window")
	context.expect_equal(bridge.replication._projectiles_for_correction(bridge.world, true).size(), 121, "full correction still includes all active projectiles")
	bridge.free()


static func _schedule(context: TestContext) -> void:
	var bridge := NetworkBridge.new()
	bridge.lobby = ServerLobby.new()
	bridge.lobby.match_active = true
	var scheduler := RecordingReplication.new()
	for tick in range(1, GameConstants.PHYSICS_TICKS_PER_SECOND + 1):
		scheduler.replicate_tick(tick, bridge.lobby, bridge.world)
	context.expect_equal(scheduler.calls.count(&"players"), GameConstants.PLAYER_SNAPSHOT_RATE, "player snapshots keep their configured server cadence")
	context.expect_equal(scheduler.calls.count(&"corrections"), GameConstants.PROJECTILE_CORRECTION_RATE, "projectile correction cadence is unchanged")
	context.expect_equal(scheduler.calls.count(&"feedback"), 20, "private combat feedback retains its 20 Hz cadence")
	context.expect_equal(scheduler.calls.count(&"projectiles"), 60, "projectile deltas are checked on every server callback")
	context.expect_equal(scheduler.calls.count(&"mines"), 60, "mine detonations are checked on every server callback")
	scheduler.calls.clear()
	scheduler.replicate_tick(60, bridge.lobby, bridge.world)
	context.expect_equal(scheduler.calls, [&"players", &"projectiles", &"mines", &"corrections", &"feedback"], "coincident sends preserve packet scheduling order")
	bridge.lobby.match_active = false
	scheduler.calls.clear()
	scheduler.replicate_tick(60, bridge.lobby, bridge.world)
	context.expect_equal(scheduler.calls, [&"projectiles", &"mines", &"feedback"], "inactive lobby suppresses snapshots while still draining transient feedback")
	bridge.free()


static func _ban_persistence(context: TestContext) -> void:
	var directory := ProjectSettings.globalize_path(context.scratch_path("network-owner"))
	DirAccess.make_dir_recursive_absolute(directory)
	var path := directory.path_join("bans-%d.json" % Time.get_ticks_usec())
	var first := NetworkBridge.new()
	first.session._ban_file_path = path
	context.expect_true(first.operator_block_source(" [::1] ").ok, "session owner persists a normalized source ban atomically")
	first.stop()
	var reopened := NetworkBridge.new()
	reopened.session._ban_file_path = path
	reopened.session._load_blocked_sources()
	context.expect_true(reopened.session._blocked_sources.has("::1"), "new session reloads the persisted ban after prior teardown")
	context.expect_true(reopened.operator_unblock_source("::1").ok, "source unblocking persists through the same owner")
	reopened.session._blocked_sources["stale"] = true
	reopened.session._load_blocked_sources()
	context.expect_empty(reopened.session._blocked_sources, "reload replaces stale in-memory source policy with persisted empty list")
	context.expect_false(reopened.operator_block_source("not an address").ok, "extracted ban owner still rejects invalid addresses")
	first.free()
	reopened.free()
	DirAccess.remove_absolute(path)


static func _transport_liveness(context: TestContext) -> void:
	context.expect_equal(NetworkSessionOwner.transport_url(" 192.0.2.4 ", 7000), "ws://192.0.2.4:7000", "IPv4 hosts form a trimmed WebSocket URL")
	context.expect_equal(NetworkSessionOwner.transport_url("::1", 7123), "ws://[::1]:7123", "IPv6 literals are bracketed in the WebSocket URL")
	context.expect_equal(NetworkSessionOwner.transport_url("[::1]", 7123), "ws://[::1]:7123", "bracketed IPv6 literals are not double-bracketed")
	var runtime := Node.new()
	var owner := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	owner.role = NetworkBridge.Role.CLIENT
	context.expect_equal(owner.get_network_statistics().rtt_ms, -1, "round-trip time is unavailable before transport exists")
	owner._transport_peer = WebSocketMultiplayerPeer.new()
	context.expect_equal(owner.get_network_statistics().rtt_ms, -1, "round-trip time is unavailable before the first pong")
	owner.record_round_trip(40.0)
	context.expect_equal(owner.get_network_statistics(), {"rtt_ms": 40, "rtt_variance_ms": 20}, "first ping seeds smoothed round-trip time and variance")
	owner.record_round_trip(80.0)
	owner.record_round_trip(-1.0)
	owner.record_round_trip(INF)
	context.expect_equal(owner.get_network_statistics(), {"rtt_ms": 45, "rtt_variance_ms": 25}, "later pings smooth round-trip time; invalid samples are ignored")
	owner._transport_peer = null
	var now := Time.get_ticks_msec() / 1000.0
	owner.local_peer_id = 9
	owner._last_server_heard = now - NetworkProtocol.TRANSPORT_IDLE_TIMEOUT_SECONDS - 1.0
	var lost: Array[String] = []
	owner.connection_lost.connect(func(message: String) -> void: lost.append(message))
	owner.check_server_liveness()
	owner.check_server_liveness()
	owner._on_client_server_disconnected()
	context.expect_equal(lost, ["The connection to the server timed out."], "a silent server is reported lost exactly once")
	context.expect_equal(owner.local_peer_id, 0, "a timed-out client forgets its admitted identity")
	owner.role = NetworkBridge.Role.SERVER
	var events: Array[String] = []
	owner.log_requested.connect(func(_level: String, event_name: String, _fields: Dictionary) -> void: events.append(event_name))
	owner.note_peer_alive(5)
	context.expect_false(owner._last_heard.has(5), "unadmitted peers do not gain a liveness deadline")
	owner.complete_handshake(5)
	owner.complete_handshake(6)
	owner._last_heard[5] = now - NetworkProtocol.TRANSPORT_IDLE_TIMEOUT_SECONDS - 1.0
	owner.process_pending_connections()
	context.expect_equal(events, ["peer_timed_out"], "a silent admitted peer times out")
	context.expect_equal(owner._last_heard.keys(), [6], "only the silent peer loses its liveness deadline")
	var rejections: Array[int] = []
	owner.rejection_requested.connect(func(peer_id: int, _reason: StringName, _message: String) -> void: rejections.append(peer_id))
	context.expect_true(owner.accept_transport_message(6), "admitted peers' pings and probe acks are accepted")
	for _request in NetworkProtocol.MAX_CONTROL_REQUESTS_PER_SECOND + 5:
		owner.accept_control_request(6, "ready_state", true)
	context.expect_true(owner.accept_transport_message(6), "a lobby-control burst cannot starve liveness traffic")
	owner.forget_admission(6)
	context.expect_true(owner._last_heard.is_empty(), "forgotten admissions drop their liveness deadline")
	context.expect_false(owner.accept_transport_message(6), "an ejected peer's in-flight ping is ignored")
	context.expect_false(owner.accept_transport_message(99), "pre-admission liveness traffic is ignored")
	context.expect_equal(rejections, [], "late liveness traffic never replaces the original rejection reason")
	runtime.free()


static func _transport_congestion(context: TestContext) -> void:
	var runtime := Node.new()
	var owner := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	owner.role = NetworkBridge.Role.SERVER
	var probes: Array[int] = []
	owner.probe_requested.connect(func(peer_id: int, _server_usec: int) -> void: probes.append(peer_id))
	owner.complete_handshake(7)
	owner._process_probes(1_000_000)
	owner._process_probes(1_100_000)
	context.expect_equal(probes, [7], "admitted peers are probed at most once per probe interval")
	owner._process_probes(1_000_000 + int(NetworkProtocol.TRANSPORT_PROBE_INTERVAL_SECONDS * 1_000_000.0))
	context.expect_equal(probes, [7, 7], "probing repeats after the interval")
	owner.record_probe_ack(7, 1_000_000, 1_020_000)
	context.expect_false(owner.congested_peers().has(7), "a probe at baseline round trip is not congestion")
	owner.record_probe_ack(7, 424_242, 2_000_000)
	context.expect_false(owner.congested_peers().has(7), "unknown or duplicate probe acknowledgements are ignored")
	var second := 1_000_000 + int(NetworkProtocol.TRANSPORT_PROBE_INTERVAL_SECONDS * 1_000_000.0)
	owner.record_probe_ack(7, second, second + 20_000 + int(NetworkProtocol.TRANSPORT_CONGESTION_ENTER_MS * 1000.0) + 10_000)
	context.expect_true(owner.congested_peers().has(7), "round trip well above the baseline marks the stream congested")
	owner._probes[7].outstanding[3_000_000] = true
	owner.record_probe_ack(7, 3_000_000, 3_000_000 + 20_000 + int((NetworkProtocol.TRANSPORT_CONGESTION_ENTER_MS + NetworkProtocol.TRANSPORT_CONGESTION_EXIT_MS) * 500.0))
	context.expect_true(owner.congested_peers().has(7), "hysteresis keeps a congested stream thinned between the thresholds")
	owner._probes[7].outstanding[4_000_000] = true
	owner.record_probe_ack(7, 4_000_000, 4_021_000)
	context.expect_false(owner.congested_peers().has(7), "a drained stream leaves congestion")
	owner._probes[7].outstanding[5_000_000] = true
	owner._probes[7].next_probe = 9_000_000
	owner._process_probes(5_000_000 + int(NetworkProtocol.TRANSPORT_CONGESTION_ENTER_MS * 1000.0) + 60_000)
	context.expect_true(owner.congested_peers().has(7), "an unanswered probe counts as queueing before its ack arrives")
	owner._probes[7].outstanding.clear()
	owner._probes[7].next_probe = 0
	owner._probes[7].outstanding[6_000_000] = true
	owner.record_probe_ack(7, 6_000_000, 6_021_000)
	context.expect_false(owner.congested_peers().has(7), "a healthy ack clears queueing before the dropped-ack case")
	var expiry_usec := int(NetworkProtocol.TRANSPORT_PROBE_EXPIRY_SECONDS * 1_000_000.0)
	var dropped_probe := 6_030_000
	owner._process_probes(dropped_probe)
	context.expect_true((owner._probes[7].outstanding as Dictionary).has(dropped_probe), "a new probe is outstanding")
	owner._probes[7].next_probe = dropped_probe + expiry_usec * 10
	owner._process_probes(dropped_probe + int(NetworkProtocol.TRANSPORT_CONGESTION_ENTER_MS * 1000.0) + 60_000)
	context.expect_true(owner.congested_peers().has(7), "a probe whose ack was dropped first reads as queueing")
	owner._process_probes(dropped_probe + expiry_usec + 1)
	context.expect_true((owner._probes[7].outstanding as Dictionary).is_empty(), "a probe whose ack never arrives expires")
	var fresh_probe := dropped_probe + expiry_usec + 2
	owner._probes[7].outstanding[fresh_probe] = true
	owner.record_probe_ack(7, fresh_probe, fresh_probe + 21_000)
	context.expect_false(owner.congested_peers().has(7), "a dropped ack cannot hold a healthy peer in congestion")
	owner.forget_admission(7)
	context.expect_true(owner.congested_peers().is_empty() and owner._probes.is_empty(), "departed peers leave the congestion set")
	runtime.free()
	var scheduler := NetworkReplicationScheduler.new()
	var lobby := ServerLobby.new()
	lobby.admit(7, "Slow")
	lobby.admit(8, "Fast")
	lobby.match_active = true
	var world := AuthoritativeWorld.new()
	world.add_peer(7)
	world.add_peer(8)
	var received := {7: 0, 8: 0}
	scheduler.player_snapshot_ready.connect(func(peer_id: int, _packet: PackedByteArray) -> void: received[peer_id] += 1)
	scheduler.set_transport_congested_peers({7: true})
	var snapshot_interval := GameConstants.PHYSICS_TICKS_PER_SECOND / GameConstants.PLAYER_SNAPSHOT_RATE
	for round_index in 8:
		world.server_tick = (round_index + 1) * snapshot_interval
		scheduler.replicate_tick(world.server_tick, lobby, world)
	context.expect_equal(received, {7: 2, 8: 8}, "a congested stream receives one snapshot in four while others are unaffected")
	context.expect_equal(scheduler.payload_metrics().transport_congested_peers, 1, "metrics report transport-congested peers")
	_distant_peer_snapshot_rate(context)


static func _transport_resync(context: TestContext) -> void:
	var runtime := Node.new()
	var owner := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	owner.role = NetworkBridge.Role.SERVER
	var events: Array[String] = []
	owner.log_requested.connect(func(_level: String, event_name: String, _fields: Dictionary) -> void: events.append(event_name))
	owner.complete_handshake(7)
	owner._probes[7].outstanding[1_000_000] = true
	owner.record_probe_ack(7, 1_000_000, 1_020_000)
	var stalled_probe := 2_000_000
	owner._probes[7].outstanding[stalled_probe] = true
	owner._probes[7].next_probe = stalled_probe * 10
	owner._process_probes(stalled_probe + 20_000 + int(NetworkProtocol.TRANSPORT_CONGESTION_ENTER_MS * 1000.0) + 60_000)
	context.expect_false(owner.resyncing_peers().has(7), "ordinary congestion does not pause a stream")
	owner._process_probes(stalled_probe + 20_000 + int(NetworkProtocol.TRANSPORT_RESYNC_ENTER_MS * 1000.0) + 60_000)
	context.expect_true(owner.resyncing_peers().has(7), "a stream far behind its baseline is paused for resync")
	context.expect_equal(owner.resync_count(), 1, "resyncs are counted")
	context.expect_true(events.has("peer_transport_resync"), "a resync is logged")
	owner.record_probe_ack(7, stalled_probe, stalled_probe + 900_000)
	context.expect_true(owner.resyncing_peers().has(7), "the late ack of a probe queued behind the backlog keeps the pause")
	var fresh_probe := 4_000_000
	owner._probes[7].outstanding[fresh_probe] = true
	owner.record_probe_ack(7, fresh_probe, fresh_probe + 21_000)
	context.expect_false(owner.resyncing_peers().has(7), "a probe at baseline round trip ends the resync")
	context.expect_true(events.has("peer_transport_resynced"), "the end of a resync is logged")
	context.expect_equal(owner.resync_count(), 1, "ending a resync does not count another")
	owner._probes[7].outstanding[6_000_000] = true
	owner._process_probes(6_000_000 + int(NetworkProtocol.TRANSPORT_RESYNC_ENTER_MS * 1000.0) + 60_000)
	context.expect_true(owner.resyncing_peers().has(7), "a later backlog starts another resync")
	owner.forget_admission(7)
	context.expect_true(owner.resyncing_peers().is_empty(), "a forgotten admission leaves the resync set")
	owner.complete_handshake(8)
	owner._begin_resync(8, owner._probes[8], 800.0, 7_000_000)
	owner.stop()
	context.expect_true(owner.resyncing_peers().is_empty() and owner.resync_count() == 0, "stop clears resync state")
	runtime.free()

	# Replication pauses every replaceable stream for a resyncing peer, then
	# rebuilds its projectile set with a complete snapshot once it drains.
	var chunks_per_snapshot := ProjectilePacketCodec.correction_chunk_count(300)
	var fixture := RecoveryFixture.new(2, 300)
	fixture.run(1, 60)
	fixture.received.clear()
	fixture.snapshots_by_peer.clear()
	fixture.scheduler.set_transport_resyncing_peers({1: true})
	context.expect_true(fixture.scheduler.correction_excluded_peers().has(1), "a resyncing peer is excluded from periodic corrections")
	context.expect_equal(fixture.scheduler.payload_metrics().synchronized_peers, 1, "a resync forgets the peer's projectile set")
	fixture.run(61, 120)
	context.expect_false(fixture.snapshots_by_peer.has(1), "a resyncing peer receives no player snapshots")
	context.expect_equal(int(fixture.snapshots_by_peer.get(2, 0)), 20, "other peers keep their snapshot rate")
	context.expect_true(fixture.received.is_empty(), "a resyncing peer receives no complete snapshot while paused")
	fixture.scheduler.set_transport_resyncing_peers({})
	context.expect_false(fixture.scheduler.correction_excluded_peers().has(1), "a drained peer receives corrections again")
	fixture.run(121, 132 + chunks_per_snapshot * NetworkReplicationScheduler.RECOVERY_INTERVAL_TICKS)
	context.expect_equal(fixture.received.keys(), [1], "only the drained peer receives a complete snapshot")
	context.expect_true(fixture.is_complete(1, chunks_per_snapshot), "the drained peer's projectile set is rebuilt")
	context.expect_true(int(fixture.snapshots_by_peer.get(1, 0)) > 0, "player snapshots resume after the resync")


static func _distant_peer_snapshot_rate(context: TestContext) -> void:
	# Projectile recovery takes no client input, so nothing on it depends on
	# round-trip time; a paced complete snapshot must never thin snapshots.
	var fixture := RecoveryFixture.new(1, 300)
	var seconds := 3
	fixture.run(1, seconds * GameConstants.PHYSICS_TICKS_PER_SECOND)
	context.expect_true(fixture.chunk_count(1) > 1, "the peer receives a paced complete projectile snapshot")
	context.expect_equal(fixture.snapshots, seconds * GameConstants.PLAYER_SNAPSHOT_RATE, "complete projectile snapshots never thin player snapshots")


static func _proxy_mode(context: TestContext) -> void:
	for address in ["192.0.2.4", "game.example.com", "::1", "wss://game.example.com", "WSS://game.example.com:8443/play", "ws://127.0.0.1:7000"]:
		context.expect_true(NetworkProtocol.is_valid_server_address(address), "%s is a valid server address" % address)
	for address in ["", "has space", "wss://", "wss://:443", "wss://user@game.example.com", "http://game.example.com", "game.example.com/path", "x".repeat(254), "game.example.com:7000", "203.0.113.5:7000", "[game.example.com]", "[2001:db8::1", "2001:db8::1]", "[::1]]", "[[::1]]", "[192.0.2.4]"]:
		context.expect_false(NetworkProtocol.is_valid_server_address(address), "%s is rejected as a server address" % address)
	context.expect_equal(NetworkSessionOwner.transport_url(" wss://game.example.com ", 7000), "wss://game.example.com", "wss:// URLs keep their own port instead of the port field")
	context.expect_true(NetworkProtocol.is_valid_server_address("[2001:db8::1]"), "bracketed IPv6 literals are valid server addresses")
	context.expect_equal(NetworkSessionOwner.transport_url("game.example.com", 7000), "ws://game.example.com:7000", "hostnames are not bracketed")
	context.expect_equal(NetworkSessionOwner.transport_url("2001:db8::1", 7000), "ws://[2001:db8::1]:7000", "unbracketed IPv6 literals are bracketed")
	for address in ["game.example.com:7000", "[2001:db8::1", "2001:db8::1]"]:
		context.expect_equal(NetworkSessionOwner.transport_url(address, 7000), "", "%s does not form a WebSocket URL" % address)
	var runtime := Node.new()
	var owner := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	owner._behind_proxy = true
	context.expect_equal(owner._peer_auth_source(41), "proxied:41", "proxied players are tracked per connection, not by the shared proxy address")
	context.expect_false(owner.operator_block_source("127.0.0.1").ok, "address bans are refused behind a proxy")
	# A proxy-address ban from an older ban file must not block every player.
	owner._blocked_sources["127.0.0.1"] = true
	var challenged: Array[int] = []
	owner.challenge_requested.connect(func(id: int, _challenge: String) -> void: challenged.append(id))
	var now := Time.get_ticks_msec() / 1000.0
	for failure in NetworkProtocol.AUTH_FAILURE_LIMIT:
		owner._proxy_failure_limiter.register_failure("proxy", now)
	for id in [51, 52, 53]:
		owner._peer_auth_sources[id] = owner._peer_auth_source(id)
		owner._pending_handshakes.begin(id, now)
	owner._start_queued_handshakes()
	owner._start_queued_handshakes()
	context.expect_equal(challenged, [51], "repeated wrong passwords throttle proxied challenges to one per interval")
	owner._next_proxy_challenge = now - 0.01
	owner._start_queued_handshakes()
	context.expect_equal(challenged, [51, 52], "throttled proxied players are still admitted in arrival order")
	owner._proxy_failure_limiter.clear()
	owner._start_queued_handshakes()
	context.expect_equal(challenged, [51, 52, 53], "challenges resume at full speed once the failure window clears")
	runtime.free()


static func _admission_queue(context: TestContext) -> void:
	var runtime := Node.new()
	var owner := NetworkSessionOwner.new(runtime, func() -> Dictionary: return {})
	var challenged: Array[int] = []
	var rejected: Array[Dictionary] = []
	owner.challenge_requested.connect(func(id: int, challenge: String) -> void:
		context.expect_true(NetworkProtocol.is_valid_auth_challenge(challenge), "queued admission generates a fresh valid challenge")
		challenged.append(id)
	)
	owner.rejection_requested.connect(func(id: int, reason: StringName, _message: String) -> void: rejected.append({"id": id, "reason": reason}))
	var now := Time.get_ticks_msec() / 1000.0
	for id in range(1, 8):
		owner._peer_auth_sources[id] = "198.51.100.1" if id < 7 else "198.51.100.2"
		owner._pending_handshakes.begin(id, now)
	owner._start_queued_handshakes()
	context.expect_equal(challenged, [1, 2, 7], "shared-address cohort queues without blocking another source")
	context.expect_equal(owner._pending_auth_count_for_source("198.51.100.1", 0), 2, "queue preserves the two-proof per-source budget")
	context.expect_empty(rejected, "legitimate concurrency alone is not a failed-password rejection")
	owner.complete_handshake(1)
	owner.process_pending_connections()
	context.expect_equal(challenged, [1, 2, 7, 3], "completing authentication promotes the oldest waiting peer")
	context.expect_equal(owner._pending_handshakes.expired(now + NetworkProtocol.HANDSHAKE_TIMEOUT_SECONDS), [2, 3, 4, 5, 6, 7], "promotion does not extend the original connection deadline")
	context.expect_false(owner.validate_hello(4, GameConstants.PROTOCOL_VERSION, "Premature", "0".repeat(64), 0, 32), "queued peers cannot authenticate before receiving a challenge")
	context.expect_equal(rejected.back().reason, NetworkProtocol.REJECT_MALFORMED_TRAFFIC, "premature proof is isolated without granting authority")
	owner._pending_handshakes.begin(8, now - NetworkProtocol.HANDSHAKE_TIMEOUT_SECONDS - 1)
	owner._peer_auth_sources[8] = "198.51.100.3"
	owner.process_pending_connections()
	context.expect_false(challenged.has(8), "expired queued peer never receives a challenge")
	context.expect_equal(rejected.back().reason, NetworkProtocol.REJECT_HANDSHAKE_TIMEOUT, "queue wait remains bounded by the handshake timeout")
	owner._blocked_sources["198.51.100.1"] = true
	owner.process_pending_connections()
	context.expect_false(owner._pending_handshakes.has(5) or owner._pending_handshakes.has(6), "source bans also reject waiting handshakes")
	owner.stop()
	context.expect_equal(owner._pending_handshakes.size(), 0, "session stop clears queued and active handshakes")
	runtime.free()


static func _recovery_budget(context: TestContext) -> void:
	# Correction ticks fall every 12 ticks from tick 12; chunks leave every 6.
	var chunks_per_snapshot := ProjectilePacketCodec.correction_chunk_count(1024)
	var fixture := RecoveryFixture.new(32, 1024)
	fixture.scheduler._send_projectile_correction(fixture.lobby, fixture.world)
	context.expect_equal(fixture.total_chunks(), 0, "complete snapshots are queued without a synchronous fan-out burst")
	fixture.scheduler.clear()
	fixture.run(1, 60)
	context.expect_true(fixture.max_chunks_in_one_tick <= 32, "each peer sends at most one complete-snapshot chunk in a tick")
	var complete_for_all := fixture.received.size() == 32
	for peer in fixture.received:
		complete_for_all = complete_for_all and fixture.is_complete(peer, chunks_per_snapshot)
	context.expect_true(complete_for_all, "match start sends every peer exactly one complete projectile snapshot")
	context.expect_equal(fixture.scheduler.payload_metrics().synchronized_peers, 32, "peers are synchronized once every chunk is handed to the transport")
	context.expect_equal(fixture.scheduler.payload_metrics().recovery_active_peers, 0, "no complete snapshot remains queued after delivery")
	context.expect_equal(int(fixture.scheduler.payload_metrics().bytes_by_category.projectile_recovery), fixture.recovery_bytes, "accounting includes actual per-peer complete-snapshot sends")
	# The first correction (tick 12) is the start of the safety interval.
	var safety_tick := 12 + GameConstants.PHYSICS_TICKS_PER_SECOND * NetworkReplicationScheduler.FULL_SNAPSHOT_INTERVAL_SECONDS
	fixture.received.clear()
	fixture.run(61, safety_tick - 1)
	context.expect_equal(fixture.total_chunks(), 0, "synchronized peers receive no complete snapshot before the safety interval")
	fixture.run(safety_tick, safety_tick + chunks_per_snapshot * NetworkReplicationScheduler.RECOVERY_INTERVAL_TICKS)
	complete_for_all = fixture.received.size() == 32
	for peer in fixture.received:
		complete_for_all = complete_for_all and fixture.is_complete(peer, chunks_per_snapshot)
	context.expect_true(complete_for_all, "every peer receives one safety snapshot per interval")

	# A mid-match join or a rejoin (which returns under a new peer id) is
	# synchronized at the next correction tick without resending to others.
	var joining := RecoveryFixture.new(2, 1024)
	joining.run(1, 60)
	joining.received.clear()
	joining.lobby.admit(3, "LateJoiner")
	joining.run(61, 72 + chunks_per_snapshot * NetworkReplicationScheduler.RECOVERY_INTERVAL_TICKS)
	context.expect_equal(joining.received.keys(), [3], "a mid-match joiner alone receives a complete snapshot")
	context.expect_true(joining.is_complete(3, chunks_per_snapshot), "the joiner receives every chunk of its snapshot")
	context.expect_equal(joining.scheduler.payload_metrics().synchronized_peers, 3, "the joiner becomes synchronized")
	joining.received.clear()
	joining.scheduler.request_complete_snapshot(2)
	context.expect_equal(joining.scheduler.payload_metrics().synchronized_peers, 2, "a requested resync forgets the peer's projectile set")
	joining.run(121, 132 + chunks_per_snapshot * NetworkReplicationScheduler.RECOVERY_INTERVAL_TICKS)
	context.expect_equal(joining.received.keys(), [2], "a requested resync sends that peer alone a complete snapshot")
	context.expect_true(joining.is_complete(2, chunks_per_snapshot), "the requested resync delivers every chunk")

	# A congested stream paces chunks four times slower: tick 12, 36 and 60.
	var congested := RecoveryFixture.new(2, 1024)
	congested.scheduler.set_transport_congested_peers({1: true})
	congested.run(1, 60)
	context.expect_equal(congested.chunk_count(1), 3, "a congested stream paces complete-snapshot chunks four times slower")
	context.expect_equal(congested.chunk_count(2), chunks_per_snapshot, "a healthy peer is paced independently of a congested one")
	congested.lobby.remove(1)
	congested.run(61, 61)
	context.expect_equal(congested.scheduler.payload_metrics().recovery_active_peers, 0, "departure releases a queued complete snapshot")

	# A finished match forgets synchronization; the next one starts over.
	fixture.lobby.match_active = false
	fixture.run(700, 700)
	context.expect_equal(fixture.scheduler.payload_metrics().synchronized_peers, 0, "a finished match forgets every synchronized peer")
	fixture.lobby.match_active = true
	fixture.run(701, 708)
	context.expect_equal(fixture.scheduler.payload_metrics().recovery_active_peers, 32, "the next match queues a complete snapshot for every peer")
	fixture.scheduler.clear()
	context.expect_equal(fixture.scheduler.payload_metrics().recovery_pending_chunks, 0, "rematch discards the old complete-snapshot queue")
	context.expect_equal(fixture.scheduler.payload_metrics().recovery_active_peers, 0, "rematch releases every peer")


## The command service decides outcomes from a bare ServerLobby; no bridge,
## world or transport is constructed here.
static func _lobby_commands_without_bridge(context: TestContext) -> void:
	var source := FileAccess.get_file_as_string("res://src/shared/network/lobby_match_commands.gd")
	context.expect_false(source.contains("_bridge"), "lobby command service holds no bridge reference")
	var lobby := ServerLobby.new()
	lobby.admit(2, "Host")
	lobby.admit(3, "Guest")
	var refused := Commands.apply_setting(lobby, 3, &"rounds_to_win", 4)
	context.expect_true(refused.is_rejected() and lobby.config.rounds_to_win != 4, "guests cannot change lobby settings")
	var accepted := Commands.apply_setting(lobby, 2, &"rounds_to_win", 4)
	context.expect_true(not accepted.is_rejected() and accepted.broadcast_lobby and lobby.config.rounds_to_win == 4, "leader setting change applies and republishes")
	context.expect_false(Commands.apply_setting(lobby, 2, &"competitive_view", false).broadcast_lobby, "unchanged flagged setting does not republish")
	context.expect_true(Commands.apply_setting(lobby, 2, &"competitive_view", true).broadcast_lobby, "changed flagged setting republishes")
	var filled := Commands.apply_setting(lobby, 2, &"npcs_enabled", true)
	context.expect_false((filled.added_npc_result.get("added_npcs", []) as Array).is_empty(), "enabling NPCs reports the seats to populate")
	var emptied := Commands.apply_setting(lobby, 2, &"npcs_enabled", false)
	context.expect_false(emptied.removed_npc_ids.is_empty(), "disabling NPCs reports the entities to remove")
	context.expect_true(Commands.request_ready_state(lobby, 3, true).broadcast_lobby, "ready change republishes")
	context.expect_true(Commands.request_rematch(false).is_rejected(), "rematch needs results authority")
	context.expect_true(Commands.request_rematch(true).fresh_rematch, "authorized rematch asks the bridge to prepare one")
	context.expect_true(Commands.request_return_to_lobby(null, true).is_rejected(), "return to lobby needs a finished match")
	context.expect_true(Commands.request_extend_match(null, false).is_rejected(), "match extension needs results authority")
	context.expect_true(Commands.request_match_paused(null, 2, true).is_rejected(), "pause needs a running match")
	var eject := Commands.request_eject_player(lobby, 2, 3)
	context.expect_true(eject.eject_peer_id == 3 and eject.broadcast_lobby, "leader eject names the peer to disconnect")


static func _lobby_setting_descriptors(context: TestContext) -> void:
	var lobby := ServerLobby.new()
	for setting_id: StringName in LobbySettings.SCALAR:
		context.expect_true(lobby.has_method(LobbySettings.SCALAR[setting_id].request), "lobby setting %s names an existing ServerLobby request" % setting_id)
	context.expect_equal(LobbySettings.coerce(&"rounds_to_win", 3.0).get("value"), 3, "integer settings accept whole JSON numbers")
	context.expect_false(LobbySettings.coerce(&"rounds_to_win", 3.5).ok, "integer settings reject fractions")
	context.expect_false(LobbySettings.coerce(&"npcs_enabled", 1).ok, "boolean settings reject numbers")
	context.expect_false(LobbySettings.coerce(&"overtime_start", NAN).ok, "number settings reject non-finite values")
	context.expect_false(LobbySettings.coerce(&"not_a_setting", true).ok, "unknown settings are rejected")
	context.expect_true(LobbySettings.in_bounds(&"overtime_start", 45.0) and not LobbySettings.in_bounds(&"overtime_start", 300.0), "descriptor bounds bracket the lobby range")
	context.expect_true(LobbySettings.in_bounds(&"competitive_view", true), "boolean settings have no bounds")
	var ids := LobbySettings.operator_setting_ids()
	context.expect_true(ids.has(&"rounds_to_win") and ids.has(&"server_name") and ids.has(&"auto_start"), "operator setting list covers lobby and session settings")


static func _server_tick_metrics(context: TestContext) -> void:
	var metrics := ServerTickMetrics.new()
	metrics.start(1_000_000)
	metrics.record_tick(1_000_000, 1_004_000, 1_005_000, 1_006_000, 1_007_000, true)
	metrics.record_tick(1_020_000, 1_030_000, 1_031_000, 1_032_000, 1_040_000, false)
	context.expect_false(metrics.is_due(1_000_000 + ServerTickMetrics.INTERVAL_USEC - 1), "metrics window stays open until its interval")
	context.expect_true(metrics.is_due(1_000_000 + ServerTickMetrics.INTERVAL_USEC), "metrics window closes on wall time")
	var window := metrics.close_window(3_000_000, {"connected_peers": 4, "outbound_bytes": 2000})
	context.expect_equal(window.physics_samples, 2, "metrics count every recorded tick")
	context.expect_equal(window.max_physics_gap_usec, 20_000, "metrics track the longest gap between tick starts")
	context.expect_equal(window.over_budget_ticks, 1, "metrics count ticks above the 60 Hz budget")
	context.expect_equal(window.active_samples, 1, "only ticks with controls enabled are active samples")
	context.expect_equal(window.max_simulation_usec, 20_000, "metrics keep the slowest callback")
	context.expect_approx(window.mean_simulation_usec, 13_500.0, "metrics average callback duration")
	context.expect_approx(window.mean_logging_usec, 4_500.0, "logging phase runs from replication to callback end")
	context.expect_approx(window.outbound_bytes_per_second, 1_000.0, "outbound rate uses the window length")
	context.expect_equal(window.connected_peers, 4, "bridge-observed fields pass through")
	metrics.reset_window(3_000_000)
	context.expect_equal(metrics.close_window(4_000_000, {}).physics_samples, 0, "a reset window starts empty")
	context.expect_equal(metrics.window, 2, "window numbers increase")
	metrics.start(5_000_000)
	context.expect_true(metrics.latest.is_empty() and metrics.window == 0, "a new server run forgets earlier windows")
	context.expect_equal(ServerTickMetrics.percentile_usec([5, 1, 3], 0.5), 3, "percentile uses the nearest-rank sample")


static func _reconnect_reservations(context: TestContext) -> void:
	var reservations := ReconnectReservations.new()
	var token := reservations.issue_token(7)
	context.expect_equal(token.length(), NetworkProtocol.RECONNECT_TOKEN_BYTES * 2, "reconnect tokens are hex of the configured size")
	context.expect_equal(reservations.peer_holding_token(token), 7, "a live peer is found by its token")
	context.expect_equal(reservations.peer_holding_token(""), 0, "an empty token matches nobody")
	var player := PlayerMatchState.new(7, "Pilot7", 1)
	var coordinator := RefCounted.new()
	reservations.hold(token, 7, player, coordinator)
	context.expect_true(reservations.has_reservation(token), "a dropped pilot's seat is held")
	context.expect_equal(reservations.held_seat_count(coordinator), 1, "held seats count against their match")
	context.expect_equal(reservations.held_seat_count(RefCounted.new()), 0, "held seats do not count against another match")
	context.expect_equal(reservations.reserved_names(), PackedStringArray(["Pilot7"]), "held seats reserve their pilot's name")
	context.expect_true(reservations.take(token, null).is_empty(), "a seat from a match that ended cannot be taken")
	context.expect_false(reservations.has_reservation(token), "taking a reservation removes it")
	reservations.restore(token, {"peer_id": 7, "player": player, "coordinator": coordinator})
	context.expect_true(reservations.expire(null) and reservations.is_empty(), "reservations expire once their match is gone")
	reservations.mark_replaced(9)
	context.expect_true(reservations.consume_replaced(9), "a replaced peer's departure is skipped once")
	context.expect_false(reservations.consume_replaced(9), "and only once")
	context.expect_equal(reservations.take_token(7), token, "a departing peer gives up its token")
	context.expect_equal(reservations.peer_holding_token(token), 0, "a given-up token matches nobody")


static func _late_spectators_in_npc_matches(context: TestContext) -> void:
	var small := _npc_match(8)
	for index in 7:
		small.complete_admission(10 + index, "Friend%d" % index)
	context.expect_equal(small.lobby.human_count(), 8, "humans can watch a match whose seats NPCs filled")
	context.expect_equal(small.lobby.npc_count(), 7, "watching a small match removes none of its NPCs")
	context.expect_true((small.lobby.players[10] as PlayerMatchState).spectator and not (small.lobby.players[10] as PlayerMatchState).participant, "a late friend watches")
	context.expect_equal(small.match_coordinator.machine.participant_ids().size(), 8, "a late friend does not change who competes")
	context.expect_equal(small.lobby.admit(30, "TooMany").get("reason"), NetworkProtocol.REJECT_SERVER_FULL, "humans still cannot exceed the player limit")
	var listing := LanDiscoveryProtocol.decode_response(LanDiscoveryProtocol.encode_response("nonce", small._session_status()))
	context.expect_true(listing.ok and listing.human_count == 8 and listing.npc_count == 0, "the LAN listing stays valid with more pilots than seats")
	small.match_coordinator.machine.state = MatchStateMachine.State.MATCH_RESULT
	small._apply_command_outcome(2, Commands.request_return_to_lobby(small.match_coordinator, true))
	context.expect_equal([small.lobby.players.size(), small.lobby.human_count(), small.lobby.participant_count()], [8, 8, 8], "late friends take NPC seats when the match returns to the lobby")
	context.expect_equal(small.world.combatants.size(), 8, "NPCs that made way leave no ships behind")
	small.free()

	# A spectator left alone with the results leads the lobby and can close them.
	var watched := _npc_match(2)
	watched.complete_admission(10, "Friend")
	watched.match_coordinator.machine.state = MatchStateMachine.State.MATCH_RESULT
	watched.match_coordinator.disconnect_peer(int(watched.lobby.players.keys().filter(func(id: int) -> bool: return (watched.lobby.players[id] as PlayerMatchState).is_npc)[0]))
	watched._on_session_peer_departed(2)
	context.expect_true(watched.match_coordinator != null and watched.match_coordinator.state() == MatchStateMachine.State.MATCH_RESULT, "results stay open for the last spectator")
	context.expect_equal(watched.lobby.leader_id, 10, "the last spectator leads the lobby")
	context.expect_true(watched.can_control_results(10) and watched.match_coordinator.return_to_lobby(), "the last spectator can close the results")
	watched.free()

	# NPCs cannot close the results screen on an empty dedicated server.
	var empty := _npc_match(2)
	empty.complete_admission(10, "Friend")
	empty._on_session_peer_departed(2, false)
	context.expect_true(empty.match_coordinator != null and empty.match_coordinator.state() == MatchStateMachine.State.MATCH_RESULT, "a spectator can still read an NPC's forfeit win")
	empty.session.forget_admission(10)
	empty._on_session_peer_departed(10, false)
	empty._physics_process(1.0 / 60.0)
	context.expect_true(empty.match_coordinator == null and not empty.lobby.match_active, "an NPC alone cannot hold the server on final results")
	empty.complete_admission(11, "Next")
	context.expect_true((empty.lobby.players[11] as PlayerMatchState).participant, "the next human joins the waiting lobby")
	empty.free()

	# A held seat must stay claimable however many spectators arrive.
	var held := _npc_match(4)
	held.complete_admission(10, "Friend")
	var returning := held.lobby.remove(2)
	held.lobby.reserved_names = PackedStringArray([returning.display_name])
	context.expect_true(held.lobby.admit(11, "Second").ok and held.lobby.admit(12, "Third").ok, "spectators join beside a held seat")
	context.expect_equal(held.lobby.admit(13, "Fourth").get("reason"), NetworkProtocol.REJECT_SERVER_FULL, "a held seat counts as a human")
	held.lobby.reserved_names = PackedStringArray()
	context.expect_true(held.lobby.admit(14, "Host", returning).ok, "the dropped pilot returns to a match with spectators")
	held.free()

	# Clients reject a roster above MAX_PLAYERS, so there an NPC retires.
	var crowded := _npc_match(GameConstants.MAX_PLAYERS, GameModeRules.Mode.TEAM_DEATH_MATCH)
	crowded.complete_admission(10, "Friend")
	context.expect_equal([crowded.lobby.players.size(), crowded.lobby.npc_count()], [32, 30], "a spectator takes an NPC's place in a full roster")
	context.expect_equal([crowded.match_coordinator.machine.participant_ids().size(), crowded.world.combatants.size()], [31, 32], "the retired NPC leaves the match and the arena")
	context.expect_equal(crowded.match_coordinator.state(), MatchStateMachine.State.DRAFT, "retiring an NPC does not interrupt the match")
	context.expect_true(NetworkBridge._has_valid_authoritative_player_names(crowded._serialized_lobby_state(), true), "clients accept the crowded lobby roster")
	context.expect_true(NetworkBridge._has_valid_authoritative_player_names(crowded.match_coordinator.current_state_payload(), true), "clients accept the crowded match roster")
	context.expect_equal(crowded.match_coordinator.machine.score_snapshot().size(), GameConstants.MAX_PLAYERS, "a spectator replacing an NPC adds no extra standings row")
	for index in 40:
		crowded.complete_admission(100 + index, "Crowd%d" % index)
	var teams := {}
	for peer_id in crowded.match_coordinator.machine.participant_ids():
		teams[(crowded.match_coordinator.machine.players[peer_id] as PlayerMatchState).team_id] = true
	context.expect_true(crowded.lobby.players.size() <= GameConstants.MAX_PLAYERS and teams.size() == 2, "a crowd of spectators cannot empty a team")
	context.expect_equal(crowded.match_coordinator.state(), MatchStateMachine.State.DRAFT, "a crowd of spectators cannot end the match")
	crowded.match_coordinator.machine.state = MatchStateMachine.State.MATCH_RESULT
	var results := crowded.match_coordinator.current_state_payload()
	context.expect_true(NetworkBridge._has_valid_authoritative_player_names(results, true), "the final roster fits the client limit even after NPC retirements")
	context.expect_equal(results.scores.size(), GameConstants.MAX_PLAYERS, "the original competitors retain every place in the results")
	context.expect_true(crowded._prepare_fresh_rematch(2).ok, "two remaining teams can rematch in a crowded lobby")
	context.expect_equal(crowded.match_coordinator.machine.score_snapshot().size(), crowded.lobby.participant_count(), "a fresh rematch leaves spectators out of the standings")
	crowded.free()


static func _npc_match(seats: int, mode: int = GameModeRules.Mode.DEATH_MATCH) -> AdmissionBridge:
	var bridge := AdmissionBridge.new()
	bridge.session.role = NetworkBridge.Role.SERVER
	bridge.lobby = ServerLobby.new()
	bridge.world = AuthoritativeWorld.new()
	bridge.lobby.admit(2, "Host")
	bridge.world.add_peer(2)
	bridge.lobby.request_game_mode(2, mode)
	bridge.lobby.request_player_limit(2, seats)
	bridge._activate_added_npcs(bridge.lobby.request_npcs_enabled(2, true))
	bridge.lobby.request_ready(2, true)
	bridge.lobby.request_start(2)
	bridge.match_coordinator = AuthoritativeMatchCoordinator.new(bridge.lobby, bridge.world, 77)
	bridge.match_coordinator.start(0)
	return bridge


static func _operator_commands(context: TestContext) -> void:
	var lobby := ServerLobby.new()
	lobby.admit(2, "Host")
	var session := NetworkSessionOwner.new(null, Callable())
	var players := OperatorCommands.players_report(lobby, session, true)
	context.expect_true(players.ok and players.players.size() == 1 and players.players[0].display_name == "Host", "operator roster lists connected humans")
	context.expect_true(OperatorCommands.set_setting(lobby, session, "rounds_to_win", 4.0).ok and lobby.config.rounds_to_win == 4, "operator settings accept whole JSON numbers")
	context.expect_true(String(OperatorCommands.set_setting(lobby, session, "rounds_to_win", "four").get("error", "")).contains("requires an integer"), "operator settings reject the wrong type")
	context.expect_true(OperatorCommands.set_setting(lobby, session, "server_name", "Lab Arena").ok and session.configuration_value("server_name") == "Lab Arena", "operator can rename the server")
	context.expect_false(OperatorCommands.set_setting(lobby, session, "port", 7000).ok, "restart-only settings are refused")
	context.expect_false(OperatorCommands.kick(lobby, session, 99, false).ok, "operator cannot kick a peer that is not connected")
	var status := OperatorCommands.status_report(lobby, session, null, ServerTickMetrics.new(), {}, true, 0)
	context.expect_true(status.ok and status.human_count == 1 and not (status.lobby as Dictionary).has("players"), "operator status summarizes the lobby without its roster")


## request_lobby_setting arrives untyped; everything wrong is refused before
## the lobby is touched.
static func _lobby_setting_requests(context: TestContext) -> void:
	var cases := [
		[42, true, "lobby_setting_id_type", "a numeric setting id"],
		["x".repeat(LobbySettings.MAX_SETTING_ID_LENGTH + 1), true, "oversized_lobby_setting_id", "an oversized setting id"],
		[&"server_name", "Arena", "unknown_lobby_setting", "a session setting through the lobby RPC"],
		[&"not_a_setting", true, "unknown_lobby_setting", "an unknown setting id"],
		[&"rounds_to_win", "five", "lobby_setting_value_type", "a string for an integer setting"],
		[&"rounds_to_win", 2.5, "lobby_setting_value_type", "a fraction for an integer setting"],
		[&"npcs_enabled", 1, "lobby_setting_value_type", "a number for a boolean setting"],
		[&"competitive_view", ["x".repeat(4096)], "lobby_setting_value_type", "an array value"],
		[&"game_mode", {"mode": 1}, "lobby_setting_value_type", "a dictionary value"],
		[&"overtime_start", NAN, "non_finite_lobby_setting", "NaN"],
		[&"random_powerup_interval", INF, "non_finite_lobby_setting", "infinity"],
		[&"rounds_to_win", 9, "lobby_setting_out_of_range", "an integer above its bound"],
		[&"player_limit", 1, "lobby_setting_out_of_range", "an integer below its bound"],
		[&"overtime_start", 300.0, "lobby_setting_out_of_range", "a number above its bound"],
	]
	for case in cases:
		var result := LobbySettings.validate_request(case[0], case[1])
		context.expect_true(not result.ok and result.detail == case[2], "lobby setting request refuses %s (%s)" % [case[3], result.get("detail", "accepted")])
	var accepted := LobbySettings.validate_request("player_limit", 4.0)
	context.expect_true(accepted.ok and accepted.setting_id == &"player_limit" and typeof(accepted.value) == TYPE_INT and accepted.value == 4, "a valid lobby setting request arrives typed")
	context.expect_true(LobbySettings.validate_request(&"competitive_view", true).ok, "boolean settings pass validation")
	var bridge := NetworkBridge.new()
	context.expect_true(bridge.has_method(&"request_lobby_setting") and bridge.has_method(&"send_lobby_setting"), "the bridge exposes the single lobby-setting RPC")
	for removed in [&"request_lobby_config", &"request_player_limit", &"request_npcs_enabled", &"request_game_mode", &"request_team_count", &"request_random_spawn_powerups", &"request_all_npc_difficulty", &"request_random_powerup_interval", &"request_random_powerups_permanent", &"request_competitive_view", &"request_overtime_start"]:
		context.expect_false(bridge.has_method(removed), "per-setting RPC %s is gone" % removed)
	bridge.free()
