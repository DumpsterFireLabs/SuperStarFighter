extends RefCounted

const SettingsStore = preload("res://src/client/settings_store.gd")

const DEFAULTS: Dictionary = {
	"hud_scale": 1.0,
	"reduced_shake": false,
	"reduced_flashes": false,
	"constrain_hud": true,
	"high_contrast": false,
	"toggle_fire": false,
	"toggle_shield": false,
	# Lets measured connection jitter raise the remote-ship delay (100-175 ms).
	"adaptive_smoothing": true,
}

var values: Dictionary = DEFAULTS.duplicate()
var settings_path: String = SettingsStore.active_path


func load_settings() -> void:
	var config := ConfigFile.new()
	if SettingsStore.load_into(config, settings_path) != OK:
		return
	var loaded := {}
	for key in DEFAULTS:
		loaded[key] = config.get_value("accessibility", key, DEFAULTS[key])
	set_values(loaded)


func set_values(changes: Dictionary) -> void:
	for key in DEFAULTS:
		if changes.has(key):
			values[key] = changes[key]
	var requested_scale := float(values.hud_scale)
	values.hud_scale = clampf(requested_scale, 1.0, 1.5) if is_finite(requested_scale) else 1.0
	for key in ["reduced_shake", "reduced_flashes", "constrain_hud", "high_contrast", "toggle_fire", "toggle_shield", "adaptive_smoothing"]:
		values[key] = bool(values[key])


func save_settings() -> Error:
	return SettingsStore.update(func(config: ConfigFile) -> void:
		for key in DEFAULTS:
			config.set_value("accessibility", key, values[key])
	, settings_path)


static func hud_safe_rect(viewport_size: Vector2, constrained: bool = true) -> Rect2:
	var safe_width := minf(viewport_size.x, viewport_size.y * 16.0 / 9.0) if constrained else viewport_size.x
	return Rect2(Vector2((viewport_size.x - safe_width) * 0.5, 0.0), Vector2(safe_width, viewport_size.y))
