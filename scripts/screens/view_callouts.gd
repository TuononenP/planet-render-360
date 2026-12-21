class_name ViewCallouts
extends Control

## Landmark callouts over the 360 view (design system Callout): when a
## known landmark sits within 8° of the view centre for 400 ms, a float-
## glass label (accent-soft icon tile, display-s name, body-s meta line)
## appears above it, tied to it by a 1px ink leader line. At most two at
## once; the nearer to the centre wins. Esc closes them until they leave
## the view centre. Sites come from the place's curated landmark, its
## named OSM landmark candidates, nearby articles (add_sites) and the
## landmark the viewer came to see (LocationData.focus). Each site is a
## LandmarkVisit site plus its world `pos`; tapping a callout opens it in
## the landmark panel (site_tapped), while tapping the landmark itself
## in the scene toggles its callout (toggle_site / toggle_at).

signal site_tapped(site: Dictionary)

const CONE_DEG := 8.0
const DWELL_S := 0.4
const MAX_SHOWN := 2
const LIFT := 72.0
const TAP_MAX_PX := 14.0
## A scene tap this close (screen px) to a landmark's projected body
## counts as clicking that landmark.
const PICK_PX := 80.0
## Two sites this close (metres) are one place: the first one wins.
const SAME_SITE_M := 60.0

var enabled := true
var _view: View360
var _data: LocationData
var _ground: GroundTruth
var _sites: Array = []  # LandmarkVisit site + {pos: Vector3}
var _since := {}  # id -> seconds inside the cone
const SHEET_HYSTERESIS := 24.0
var _dismissed := {}  # id -> true until it leaves the cone
## Shown by a click on the landmark itself: stays up outside the cone
## until clicked again (or Esc), unlike an automatic callout.
var _pinned := {}  # id -> true
## Hidden by a click on the landmark itself: the automatic callout
## stays away until the landmark is clicked again.
var _suppressed := {}  # id -> true
var _cards := {}  # id -> PanelContainer
var _anchors := {}  # id -> screen point

func _init(view: View360) -> void:
	_view = view
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_preset(Control.PRESET_FULL_RECT)

## New place: collect its sites (world metres; WorldScale is 1 unit/m).
func set_place(data: LocationData, ground: GroundTruth) -> void:
	clear()
	_sites.clear()
	_data = data
	_ground = ground
	if data == null:
		return
	if data.landmark_type != "none":
		var lp := TerrainBuilder.landmark_world_pos(data)
		var entry := LocationData.landmark_entry(data.landmark_lat, data.landmark_lon,
			LocationData.landmark_name(data.landmark_type))
		var s := LandmarkVisit.from_registry(entry) if not entry.is_empty() \
			else LandmarkVisit.site(LocationData.landmark_name(data.landmark_type), 0.0, 0.0, "Landmark", "curated")
		_add(s, lp, 60.0)
	for i in data.landmark_candidates.size():
		var c: Dictionary = data.landmark_candidates[i]
		var n := str(c.get("name", ""))
		if n == "":
			continue
		var xz := Vector2(float(c.get("x", 0.0)), float(c.get("z", 0.0)))
		if not _find(n, xz).is_empty():
			continue  # "Tour Eiffel" is the curated Eiffel Tower
		if c.has("type"):
			var reg := LocationData.entry_for_type(str(c["type"]))
			if not reg.is_empty():
				_add(LandmarkVisit.from_registry(reg), xz, float(c.get("height", 20.0)) * 0.5)
				continue
		var kind := str(c.get("archetype", "landmark")).replace("_", " ").capitalize()
		var s := LandmarkVisit.site(n, 0.0, 0.0, kind, "osm", float(c.get("height", 0.0)))
		s["kind"] = kind
		s["wikipedia"] = str(c.get("wikipedia", ""))
		_add(s, xz, float(c.get("height", 20.0)) * 0.5)
	if not data.focus.is_empty():
		add_sites([data.focus])

## More sites by lat/lon (nearby articles, the focus): placed on the
## ground out to the far rings; a site already shown (same name or
## within SAME_SITE_M) only lends it its article.
func add_sites(sites: Array) -> void:
	if _data == null:
		return
	for s in sites:
		var xz := WorldScale.xz_from_latlon(float(s["lat"]), float(s["lon"]), _data.latitude, _data.longitude)
		if xz.length() > TerrainBuilder.LANDMARK_MAX_M:
			continue
		var known := _find(str(s["name"]), xz)
		if not known.is_empty():
			if str(known.get("wiki_title", "")) == "" and str(known.get("wikipedia", "")) == "":
				known["wiki_title"] = str(s.get("wiki_title", ""))
				known["wiki_lang"] = str(s.get("wiki_lang", ""))
				if str(known.get("description", "")) in ["", known.get("kind", "")]:
					known["description"] = str(s.get("description", ""))
			continue
		var lift := 0.0 if str(s.get("kind", "")) == "Peak" else maxf(float(s.get("height_m", 0.0)) * 0.5, 20.0)
		_add(s.duplicate(), xz, lift)

func _find(name: String, xz: Vector2) -> Dictionary:
	var by_name := WikiParse.match_name(name, _sites)
	if not by_name.is_empty():
		return by_name
	for s in _sites:
		var p: Vector3 = s["pos"]
		if Vector2(p.x, p.z).distance_to(xz) < SAME_SITE_M:
			return s
	return {}

func _add(s: Dictionary, xz: Vector2, lift: float) -> void:
	if float(s.get("lat", 0.0)) == 0.0 and float(s.get("lon", 0.0)) == 0.0 and _data != null:
		var ll := WorldScale.latlon_from_xz(xz.x, xz.y, _data.latitude, _data.longitude)
		s["lat"] = ll.x
		s["lon"] = ll.y
		# LandmarkVisit.site made the id from the 0, 0 it was given: every
		# such site shared it, and the card, callouts and article fetch
		# (all keyed by id) mixed them up.
		s["id"] = "%s:%.5f,%.5f" % [s.get("source", "osm"), ll.x, ll.y]
	var y := 0.0
	if _ground != null:
		y = TerrainBuilder.site_ground_y(_data, _ground, xz.x, xz.y) \
			if not _ground.is_inside(xz.x, xz.y) else _ground.height_at_world(xz.x, xz.y)
	s["pos"] = Vector3(xz.x, y + lift, xz.y)
	# The ground the landmark stands on: a click picks its body from
	# here to its top, not just the floating anchor at `pos`.
	s["base_y"] = y
	_sites.append(s)

func sites() -> Array:
	return _sites

func clear() -> void:
	for id in _cards:
		(_cards[id] as Node).queue_free()
	_cards.clear()
	_anchors.clear()
	_since.clear()
	_dismissed.clear()
	_pinned.clear()
	_suppressed.clear()
	queue_redraw()

func set_enabled(on: bool) -> void:
	enabled = on
	visible = on
	if not on:
		clear()

## Esc: close the open callouts. Returns false when none were open.
func dismiss() -> bool:
	if _cards.is_empty():
		return false
	for id in _cards:
		_dismissed[id] = true
		_pinned.erase(id)
	for id in _cards.keys():
		(_cards[id] as Node).queue_free()
	_cards.clear()
	_anchors.clear()
	queue_redraw()
	return true

## Clicking a landmark toggles its callout: shown (pinned, so it stays
## up outside the view-centre cone) when it was hidden, hidden (and kept
## from auto-showing) when it was up. Returns whether it is shown now.
func toggle_site(s: Dictionary) -> bool:
	var id := str(s.get("id", ""))
	if not enabled or id == "":
		return false
	if _cards.has(id) or _pinned.has(id):
		if _cards.has(id):
			(_cards[id] as Node).queue_free()
			_cards.erase(id)
			_anchors.erase(id)
		_pinned.erase(id)
		_suppressed[id] = true
		queue_redraw()
		return false
	_suppressed.erase(id)
	_dismissed.erase(id)
	_pinned[id] = true
	if not _sites.any(func(other: Dictionary) -> bool: return str(other.get("id", "")) == id) and s.has("pos"):
		_sites.append(s)
	_cards[id] = _make_card(s, distance_to(s))
	queue_redraw()
	return true

## Whether `s`'s callout is up (automatic, or pinned by a click).
func is_shown(s: Dictionary) -> bool:
	return _cards.has(str(s.get("id", "")))

## The landmark under screen point `pt` (viewport pixels, as
## Camera3D.unproject_position gives), {} for none: the nearest site
## whose projected body comes close enough. The body is the vertical
## span from the ground it stands on (`base_y`, set in _add) to its
## top — the anchor at `pos` floats up to 60 m above a low landmark,
## so a click on the building itself lands well below it. The reach
## around that span grows with its projected height (a tall, near
## landmark is wide on screen too), at least PICK_PX.
func site_at(pt: Vector2) -> Dictionary:
	if _view == null or _view._rig == null or _view._rig.camera == null:
		return {}
	var cam := _view._rig.camera
	var best: Dictionary = {}
	var best_score := 1.0
	for s in _sites:
		if not s.has("pos"):
			continue
		var pos: Vector3 = s["pos"]
		if cam.is_position_behind(pos):
			continue
		var base_y := float(s.get("base_y",
			pos.y - maxf(float(s.get("height_m", 0.0)), 40.0) * 0.5))
		var top_y := maxf(base_y + maxf(float(s.get("height_m", 0.0)), 20.0), pos.y)
		var a := cam.unproject_position(Vector3(pos.x, base_y, pos.z))
		var b := cam.unproject_position(Vector3(pos.x, top_y, pos.z))
		var reach := clampf(a.distance_to(b) * 0.6, PICK_PX, 280.0)
		var score := _segment_distance(pt, a, b) / reach
		if score <= best_score:
			best = s
			best_score = score
	return best

static func _segment_distance(pt: Vector2, a: Vector2, b: Vector2) -> float:
	return pt.distance_to(Geometry2D.get_closest_point_to_segment(pt, a, b))

## A scene tap at `pt`: toggles the landmark under it, if any. Returns
## true when a landmark took the tap (so it does not also walk there).
func toggle_at(pt: Vector2) -> bool:
	if not enabled:
		return false
	var s := site_at(pt)
	if s.is_empty():
		return false
	toggle_site(s)
	return true

## A landmark behind the controls sheet waits until it is in view: no card,
## no slot among the shown ones, no announcement. A card already up stays
## until its point is well inside, so panning along the edge doesn't flicker.
func _behind_sheet(cam: Camera3D, s: Dictionary) -> bool:
	var grow := -SHEET_HYSTERESIS if _cards.has(s.get("id", "")) else 0.0
	return _view._sheet.is_visible_in_tree() \
		and _view._sheet.get_global_rect().grow(grow).has_point(global_position + cam.unproject_position(s["pos"]))

var _last_cam_xf := Transform3D()
var _poll_accum := 0.0

func _process(delta: float) -> void:
	if not enabled or not is_visible_in_tree() or _sites.is_empty() or _view == null or _view._rig == null:
		return
	var cam := _view._rig.camera
	if cam == null:
		return
	if OS.has_feature("mobile") and cam.global_transform == _last_cam_xf:
		_poll_accum += delta
		if _poll_accum < 0.1:
			return
		delta = _poll_accum
		_poll_accum = 0.0
	else:
		_last_cam_xf = cam.global_transform
		_poll_accum = 0.0
	var origin := cam.global_position
	var forward := -cam.global_transform.basis.z
	var inside: Array = []
	for s in _sites:
		var to: Vector3 = (s["pos"] as Vector3) - origin
		var ang := rad_to_deg(forward.angle_to(to.normalized()))
		var id: String = s["id"]
		if ang <= CONE_DEG:
			_since[id] = float(_since.get(id, 0.0)) + delta
			if float(_since[id]) >= DWELL_S and not _dismissed.has(id) and not _suppressed.has(id) \
					and not _behind_sheet(cam, s):
				inside.append([ang, s, to.length()])
		else:
			_since.erase(id)
			_dismissed.erase(id)
	inside.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) < float(b[0]))
	# Automatic callouts (nearest the centre, at most MAX_SHOWN), plus
	# any a click pinned: those stay up wherever the landmark is on
	# screen, not only in the cone.
	var want := {}
	for item in inside.slice(0, MAX_SHOWN):
		var s: Dictionary = item[1]
		want[s["id"]] = [s, float(item[2])]
	for s in _sites:
		var id: String = s["id"]
		if not _pinned.has(id) or want.has(id) or _dismissed.has(id) or _suppressed.has(id) \
				or _behind_sheet(cam, s) or cam.is_position_behind(s["pos"]):
			continue
		if not Rect2(Vector2(-80, -80), size + Vector2(160, 160)).has_point(cam.unproject_position(s["pos"])):
			continue
		want[id] = [s, origin.distance_to(s["pos"] as Vector3)]
	var dirty := false
	for id in want:
		var s: Dictionary = want[id][0]
		var fresh := not _cards.has(id)
		if fresh:
			_cards[id] = _make_card(s, float(want[id][1]))
			(_cards[id] as PanelContainer).reset_size()
			ViewChrome.announce(_view, str(s["name"]))
			dirty = true
		var pt := cam.unproject_position(s["pos"])
		var prev_pt: Variant = _anchors.get(id)
		if fresh or prev_pt == null or (prev_pt as Vector2).distance_squared_to(pt) > 0.25:
			_anchors[id] = pt
			var card := _cards[id] as PanelContainer
			card.position = Vector2(clampf(pt.x - card.size.x / 2.0, 8.0, size.x - card.size.x - 8.0),
				clampf(pt.y - LIFT - card.size.y, 8.0, size.y - card.size.y - 8.0))
			dirty = true
	for id in _cards.keys():
		if not want.has(id):
			(_cards[id] as Node).queue_free()
			_cards.erase(id)
			_anchors.erase(id)
			dirty = true
	if dirty:
		queue_redraw()

func _make_card(s: Dictionary, distance_m: float) -> PanelContainer:
	var card := PanelContainer.new()
	# A tap opens the landmark (design system Callout); a drag that
	# starts on the card still looks around.
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	card.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	card.tooltip_text = "Show details"
	# The whole card is the button: reachable by keyboard and named for
	# screen readers, with the focus ring on keyboard focus.
	card.focus_mode = Control.FOCUS_ALL
	card.accessibility_name = "%s, %s. Show details" % [s["name"], s["kind"]]
	card.focus_entered.connect(card.queue_redraw)
	card.focus_exited.connect(card.queue_redraw)
	card.draw.connect(func() -> void:
		if card.has_focus():
			card.draw_style_box(UiTheme._focus_ring(UiTheme.RADIUS_M), Rect2(Vector2.ZERO, card.size)))
	card.gui_input.connect(func(e: InputEvent) -> void: _card_input(card, s, e))
	var st := UiTheme.style(UiTheme.CARD, UiTheme.RADIUS_M, UiTheme.GLASS_EDGE, true)
	st.content_margin_left = 8
	st.content_margin_top = 8
	st.content_margin_bottom = 8
	st.content_margin_right = 16
	card.add_theme_stylebox_override("panel", st)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 12)
	card.add_child(row)
	var tile := PanelContainer.new()
	tile.custom_minimum_size = Vector2(36, 36)
	tile.mouse_filter = Control.MOUSE_FILTER_IGNORE  # the icon taps through to the card
	tile.add_theme_stylebox_override("panel", UiTheme.style(UiTheme.TEAL_SOFT, UiTheme.RADIUS_S))
	var icon := UiIcon.rect(str(s["icon"]), 20, UiTheme.TEAL)
	icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	tile.add_child(icon)
	row.add_child(tile)
	var col := VBoxContainer.new()
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_theme_constant_override("separation", 0)
	row.add_child(col)
	col.add_child(UiTheme.display_label(str(s["name"]), 22))
	col.add_child(UiTheme.label("%s · %s" % [s["kind"], distance_text(distance_m)], 14, UiTheme.MUTED))
	card.modulate.a = 0.0
	add_child(card)
	# Enters with ease-enter over duration-standard.
	create_tween().set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT) \
		.tween_property(card, "modulate:a", 1.0, UiPrefs.motion(0.24))
	return card

func _card_input(card: Control, s: Dictionary, e: InputEvent) -> void:
	if e is InputEventKey and (e as InputEventKey).pressed and not (e as InputEventKey).echo \
			and (e as InputEventKey).keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		site_tapped.emit(s)
		card.accept_event()
		return
	var press := e is InputEventMouseButton and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT
	if not press and not e is InputEventScreenTouch:
		if e is InputEventMouseMotion or e is InputEventScreenDrag:
			_view._gui_input(e)  # keep looking around across the card
		return
	var pos: Vector2 = e.position
	if e.is_pressed():
		card.set_meta("down", pos)
	elif card.has_meta("down"):
		var moved := (card.get_meta("down") as Vector2).distance_to(pos)
		card.remove_meta("down")
		if moved <= TAP_MAX_PX:
			site_tapped.emit(s)
	card.accept_event()

## Metres from the camera to a site.
func distance_to(s: Dictionary) -> float:
	if _view == null or _view._rig == null or not s.has("pos"):
		return -1.0
	return (s["pos"] as Vector3).distance_to(_view._rig.global_position)

## The sites nearest the camera, nearest first, as LandmarkList rows.
func nearest(limit: int = LandmarkList.MAX_ROWS) -> Array:
	if _view._rig == null:
		return []
	return LandmarkList.rank(_sites, _view._rig.global_position, limit)

## Search rows for `query` from `from`, nearest first: every site in
## range plus every other curated landmark of this city (the registry
## entries covering the viewpoint, even those the preset's candidate
## cap left unbuilt), so a search finds any landmark in the city, not
## only the nearest twelve. Empty query reads as the nearest list.
func search_rows(query: String, from: Vector3, limit: int = LandmarkList.MAX_ROWS) -> Array:
	var pool := _sites.duplicate()
	if _data != null:
		var seen := {}
		for s in pool:
			seen[str(s.get("id", ""))] = true
		var entries: Array = []
		var primary := LocationData.entry_for_type(_data.landmark_type)
		if not primary.is_empty():
			entries.append(primary)
		entries.append_array(LocationData.registry_extras(
			_data.latitude, _data.longitude, _data.landmark_type))
		for entry in entries:
			var s := LandmarkVisit.from_registry(entry as Dictionary)
			if seen.has(str(s.get("id", ""))):
				continue
			seen[str(s.get("id", ""))] = true
			var xz := WorldScale.xz_from_latlon(float((entry as Dictionary)["lat"]),
				float((entry as Dictionary)["lon"]), _data.latitude, _data.longitude)
			var y := 0.0
			if _ground != null and _ground.is_inside(xz.x, xz.y):
				y = _ground.height_at_world(xz.x, xz.y)
			var lift := maxf(float((entry as Dictionary).get("height_m", 0.0)) * 0.5, 20.0)
			s["pos"] = Vector3(xz.x, y + lift, xz.y)
			s["base_y"] = y
			pool.append(s)
	var q := query.strip_edges()
	if q == "":
		return LandmarkList.rank(pool, from, limit)
	var kept: Array = []
	for s in pool:
		if LandmarkList.matches_query(s as Dictionary, q):
			kept.append(s)
	return LandmarkList.rank(kept, from, limit)

## "450 m" below a kilometre, "6.2 km" above.
static func distance_text(m: float) -> String:
	if m < 1000.0:
		return "%d m" % roundi(m)
	return "%.1f km" % (m / 1000.0)

func _draw() -> void:
	for id in _cards:
		if not _anchors.has(id):
			continue
		var card := _cards[id] as PanelContainer
		var from := card.position + Vector2(card.size.x / 2.0, card.size.y)
		draw_line(from, _anchors[id], Color(UiTheme.INK, card.modulate.a), 1.0, true)
