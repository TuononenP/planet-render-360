class_name SettlementMap
extends RefCounted

## T5.4 / T4.5 — where a place is built up, from real data only.
## A CELL_M grid around the viewpoint out to RADIUS_M scores each cell
## 0..1 as settlement from two free sources:
##  - far OSM built-up landuse (LocationData.far_landuse: residential /
##    commercial / industrial / retail polygons from FarCityFetcher's one
##    ring query): a score floor and the fabric class (industrial sheds
##    vs apartment blocks) imagery cannot tell;
##  - the far imagery drapes (LocationData.far_drapes, Esri ~12 m/px to
##    9.5 km, ~50 m/px beyond): per cell a SAMPLES² pixel probe gives
##    mean luminance L, greenness G = g − (r+b)/2 and luminance texture.
##    Esri mosaics carry a per-scene colour cast (Paris reads green-grey
##    everywhere), so cells are judged RELATIVE to the drape's own
##    medians L0/G0: built = less green than typical, not dark, busy
##    (roofs + streets + shadows); vegetation = greener than typical;
##    water / deep shadow = dark and not green. Calibrated on the Paris
##    z13 drape (inner city G 0.047 / L 0.37 / std 0.17, Bois de
##    Boulogne G 0.077 / L 0.28, Seine L 0.21, forest G 0.079 / std
##    0.06; medians L0 0.33, G0 0.05).
## Vegetation- or water-dominated cells are blocked outright (parks,
## forest, rivers, sea) even inside a landuse polygon. With neither
## source the map is empty — the distant city then does not continue
## (absence, never invented).

const CELL_M := 100.0
const RADIUS_M := 12000.0
const SAMPLES := 5
## OSM landuse floors under the imagery score. Residential sits below
## FarCityBuilder's 0.42 apartment threshold so sparse rural villages stay
## low houses while dense urban fabric (imagery ≥ 0.42) builds apartments.
const OSM_SCORE := {"residential": 0.36, "commercial": 0.75,
	"retail": 0.75, "industrial": 0.65}
enum Cls { NONE, RESIDENTIAL, COMMERCIAL, INDUSTRIAL }
const DRAPE_ONLY := 0.25
## Ceilings/floors on drape-relative medians so forested countryside cannot
## shift the greenness/luminance baseline into farmland and clearings.
const MAX_G_REF := 0.055
const MIN_L_REF := 0.25

## Older or absent native libraries keep the equivalent script sampler.
static var _native := ClassDB.class_exists("CityKernels") \
	and ClassDB.class_has_method("CityKernels", "settlement_features") \
	and ClassDB.class_has_method("CityKernels", "settlement_finish")

var n := 0
var half := 0
var score := PackedFloat32Array()
var cls := PackedByteArray()
## 0 open, 1 vegetation, 2 water / dark
var blocked := PackedByteArray()
## Per-cell drape features cached for FarCanopy (empty when no drapes).
var cell_l := PackedFloat64Array()
var cell_g := PackedFloat64Array()
var cell_br := PackedFloat64Array()
var cell_present := PackedByteArray()
## "drape+osm" | "drape" | "osm" | "" (no source → empty map)
var source := ""
## Grid offset (m, 0..CELL_M): cell edges fall on whole CELL_M of the
## world's continuous map (LocationData.origin_m), so a streamed world's
## cells are the last one's, not a grid re-centred on each world.
var shift := Vector2.ZERO

## The map of the last `data` built: the buildings and the vegetation
## stages of one world build each ask for it, at once.
static var _last: SettlementMap = null
static var _last_key: Array = []
static var _last_mutex := Mutex.new()

static func build(data: LocationData) -> SettlementMap:
	var key := [data.get_instance_id(), data.origin_m, data.far_drapes.hash(),
		data.far_landuse.hash(), data.far_city_loaded, not data.far_water_mask.is_empty(), _native]
	_last_mutex.lock()
	if _last == null or _last_key != key:
		_last = _build(data)
		_last_key = key
	var m := _last
	_last_mutex.unlock()
	return m

static func _build(data: LocationData) -> SettlementMap:
	var m := SettlementMap.new()
	m.half = int(ceil(RADIUS_M / CELL_M))
	m.n = m.half * 2
	m.shift = Vector2(fposmod(data.origin_m.x, CELL_M), fposmod(data.origin_m.y, CELL_M))
	m.score.resize(m.n * m.n)
	m.cls.resize(m.n * m.n)
	m.blocked.resize(m.n * m.n)
	var has_drape := false
	for d in data.far_drapes:
		if d is Dictionary and (d as Dictionary).get("image", null) is Image:
			has_drape = true
	var started := Time.get_ticks_msec()
	if has_drape:
		m._from_drapes(data)
	var drapes_ms := Time.get_ticks_msec() - started
	if not data.far_water_mask.is_empty():
		var m2u := WorldScale.metres_to_units()
		for j in m.n:
			for i in m.n:
				var k := m.index(i, j)
				if m.blocked[k] == 2:
					continue
				var cc := m.centre(i, j)
				if FarWaterMask.sample(data, cc.x * m2u, cc.y * m2u) > FarWaterMask.LAND:
					m.blocked[k] = 2
					m.score[k] = 0.0
					m.cls[k] = Cls.NONE
	started = Time.get_ticks_msec()
	var has_osm := not data.far_landuse.is_empty()
	if has_osm:
		var in_osm := m._from_landuse(data)
		# Where OSM maps landuse at all, imagery alone is weaker evidence
		# (dry grass, scree and rock read busy and un-green too): cells
		# outside every polygon keep DRAPE_ONLY of their imagery score.
		for k in m.score.size():
			if in_osm[k] == 0:
				m.score[k] *= DRAPE_ONLY
	elif data.far_city_loaded:
		# OSM far-city query succeeded and found no built-up landuse in the
		# 12 km ring (uninhabited countryside): suppress uncorroborated drape
		# texture the same way as outside OSM polygons.
		for k in m.score.size():
			m.score[k] *= DRAPE_ONLY
	m.source = ("drape" if has_drape else "") \
		+ ("+osm" if has_drape and has_osm else ("osm" if has_osm else ""))
	print("SETTLEMENT timings ms imagery=", drapes_ms, " landuse=", Time.get_ticks_msec() - started,
		" native=", _native)
	return m

func index(i: int, j: int) -> int:
	return j * n + i

## Cell (column i east, row j south) containing metre XZ; (-1,-1) outside.
func cell_of(x: float, z: float) -> Vector2i:
	var i := int(floor((x + shift.x) / CELL_M)) + half
	var j := int(floor((z + shift.y) / CELL_M)) + half
	if i < 0 or j < 0 or i >= n or j >= n:
		return Vector2i(-1, -1)
	return Vector2i(i, j)

func centre(i: int, j: int) -> Vector2:
	return Vector2((float(i - half) + 0.5) * CELL_M - shift.x, (float(j - half) + 0.5) * CELL_M - shift.y)

func score_at(x: float, z: float) -> float:
	var c := cell_of(x, z)
	return 0.0 if c.x < 0 else score[index(c.x, c.y)]

func class_at(x: float, z: float) -> int:
	var c := cell_of(x, z)
	return Cls.NONE if c.x < 0 else cls[index(c.x, c.y)]

func blocked_at(x: float, z: float) -> int:
	var c := cell_of(x, z)
	return 0 if c.x < 0 else blocked[index(c.x, c.y)]

func is_empty() -> bool:
	return source == ""

## Built score from cell features relative to the drape medians.
static func built_score(l: float, g: float, std: float, l0: float, g0: float) -> float:
	var g_ref := minf(g0, MAX_G_REF)
	var l_ref := maxf(l0, MIN_L_REF)
	var not_green := clampf((g_ref + 0.02 - g) / 0.03, 0.0, 1.0)
	var not_dark := clampf((l - 0.75 * l_ref) / maxf(0.25 * l_ref, 0.01), 0.0, 1.0)
	var busy := clampf((std - 0.06) / 0.06, 0.0, 1.0)
	return not_green * not_dark * busy

## 1 vegetation, 2 water/dark, 0 neither (relative to the medians;
## br = mean b − r flags bright lake/sea blue-cyan absolutely).
static func cover_of(l: float, g: float, l0: float, g0: float, br: float = 0.0) -> int:
	var g_ref := minf(g0, MAX_G_REF)
	var l_ref := maxf(l0, MIN_L_REF)
	if br > 0.06:
		return 2
	if g > g_ref + 0.025:
		return 1
	if l < 0.7 * l_ref and g < g_ref + 0.01:
		return 2
	return 0

## Cell features {l, g, std} from the finest drape covering metre XZ,
## plus the drape index, or {} where no drape covers it.
static func probe(data: LocationData, bytes: Array, x: float, z: float,
		size_m: float) -> Dictionary:
	for di in data.far_drapes.size():
		var d: Dictionary = data.far_drapes[di]
		var img: Variant = d.get("image", null)
		if not (img is Image):
			continue
		var uv := FarSurface.drape_uv(data, d, x, z)
		if uv.x <= 0.0 or uv.y <= 0.0 or uv.x >= 1.0 or uv.y >= 1.0:
			continue
		var w := (img as Image).get_width()
		var h := (img as Image).get_height()
		var mpp := DemFetcher.metres_per_px(data.latitude, int(d["zoom"]))
		var step := size_m / float(SAMPLES) / maxf(mpp, 0.01)
		var px0 := uv.x * float(w) - step * float(SAMPLES - 1) * 0.5
		var pz0 := uv.y * float(h) - step * float(SAMPLES - 1) * 0.5
		var buf: PackedByteArray = bytes[di]
		var sl := 0.0
		var sl2 := 0.0
		var sg := 0.0
		var sbr := 0.0
		for sj in SAMPLES:
			var pz := clampi(int(pz0 + step * float(sj)), 0, h - 1)
			for si in SAMPLES:
				var px := clampi(int(px0 + step * float(si)), 0, w - 1)
				var o := (pz * w + px) * 3
				var r := float(buf[o]) / 255.0
				var g := float(buf[o + 1]) / 255.0
				var b := float(buf[o + 2]) / 255.0
				var l := 0.299 * r + 0.587 * g + 0.114 * b
				sl += l
				sl2 += l * l
				sg += g - (r + b) * 0.5
				sbr += b - r
		var k := float(SAMPLES * SAMPLES)
		var mean := sl / k
		return {"l": mean, "g": sg / k, "std": sqrt(maxf(sl2 / k - mean * mean, 0.0)),
			"br": sbr / k, "drape": di}
	return {}

## RGB8 byte views of the drapes (no per-pixel Color allocation).
static func drape_bytes(data: LocationData) -> Array:
	var out: Array = []
	for d in data.far_drapes:
		var img: Variant = (d as Dictionary).get("image", null)
		if img is Image and (img as Image).get_format() == Image.FORMAT_RGB8:
			out.append((img as Image).get_data())
		elif img is Image:
			var copy := (img as Image).duplicate() as Image
			copy.clear_mipmaps()
			copy.convert(Image.FORMAT_RGB8)
			out.append(copy.get_data())
		else:
			out.append(PackedByteArray())
	return out

func _from_drapes(data: LocationData) -> void:
	var bytes := drape_bytes(data)
	# Per-row/column drape UVs: U depends only on X (lon), V only on Z (lat),
	# so col/row UVs are computed once and reused for every cell.
	var xs := PackedFloat32Array()
	xs.resize(n)
	for i in n:
		xs[i] = (float(i - half) + 0.5) * CELL_M - shift.x
	var zs := PackedFloat32Array()
	zs.resize(n)
	for j in n:
		zs[j] = (float(j - half) + 0.5) * CELL_M - shift.y
	var infos: Array = []
	for di in data.far_drapes.size():
		var d: Dictionary = data.far_drapes[di]
		var img: Variant = d.get("image", null)
		if not (img is Image):
			continue
		var w := (img as Image).get_width()
		var h := (img as Image).get_height()
		var origin: Vector2 = d.get("origin_px", Vector2.ZERO)
		var size_px: Vector2i = d.get("size_px", Vector2i(w, h))
		var zoom := int(d.get("zoom", 0))
		var mpp := DemFetcher.metres_per_px(data.latitude, zoom)
		var step := CELL_M / float(SAMPLES) / maxf(mpp, 0.01)
		var col_uv := PackedFloat32Array()
		col_uv.resize(n)
		for i in n:
			var ll := WorldScale.latlon_from_xz(xs[i], 0.0, data.latitude, data.longitude)
			var px := TileFetcher.global_pixel(ll.x, ll.y, zoom)
			col_uv[i] = (px.x - origin.x) / float(maxi(size_px.x, 1))
		var row_uv := PackedFloat32Array()
		row_uv.resize(n)
		for j in n:
			var ll2 := WorldScale.latlon_from_xz(0.0, zs[j], data.latitude, data.longitude)
			var py := TileFetcher.global_pixel(ll2.x, ll2.y, zoom)
			row_uv[j] = (py.y - origin.y) / float(maxi(size_px.y, 1))
		var buf: PackedByteArray = bytes[di] if di < bytes.size() else PackedByteArray()
		infos.append({"di": di, "w": w, "h": h, "step": step,
			"col_uv": col_uv, "row_uv": row_uv, "buf": buf})
	var ls := {}
	var gs := {}
	var r2 := RADIUS_M * RADIUS_M
	var l_vals := PackedFloat64Array()
	l_vals.resize(n * n)
	var g_vals := PackedFloat64Array()
	g_vals.resize(n * n)
	var std_vals := PackedFloat64Array()
	std_vals.resize(n * n)
	var br_vals := PackedFloat64Array()
	br_vals.resize(n * n)
	var drape_of := PackedByteArray()
	drape_of.resize(n * n)
	var has_feat := PackedByteArray()
	has_feat.resize(n * n)
	var features := {}
	if _native:
		features = ClassDB.class_call_static("CityKernels", "settlement_features", infos, n, half, shift)
		l_vals = features["l"]
		g_vals = features["g"]
		std_vals = features["std"]
		br_vals = features["br"]
		drape_of = features["drape"]
		has_feat = features["present"]
		for k in n * n:
			if has_feat[k] == 0:
				continue
			var di := int(drape_of[k])
			if not ls.has(di):
				ls[di] = []
				gs[di] = []
			(ls[di] as Array).append(l_vals[k])
			(gs[di] as Array).append(g_vals[k])
	else:
		for j in n:
			var zf := zs[j]
			for i in n:
				var xf := xs[i]
				if xf * xf + zf * zf > r2:
					continue
				var found_di := -1
				var fl := 0.0
				var fg := 0.0
				var fstd := 0.0
				var fbr := 0.0
				for info in infos:
					var cuv: float = (info["col_uv"] as PackedFloat32Array)[i]
					if cuv <= 0.0 or cuv >= 1.0:
						continue
					var ruv: float = (info["row_uv"] as PackedFloat32Array)[j]
					if ruv <= 0.0 or ruv >= 1.0:
						continue
					var w2: int = info["w"]
					var h2: int = info["h"]
					var step2: float = info["step"]
					var buf2: PackedByteArray = info["buf"]
					if buf2.is_empty():
						continue
					var px0 := cuv * float(w2) - step2 * 2.0
					var pz0 := ruv * float(h2) - step2 * 2.0
					var sl := 0.0
					var sl2 := 0.0
					var sg := 0.0
					var sbr := 0.0
					for sj in SAMPLES:
						var pz := clampi(int(pz0 + step2 * float(sj)), 0, h2 - 1)
						for si in SAMPLES:
							var px := clampi(int(px0 + step2 * float(si)), 0, w2 - 1)
							var o := (pz * w2 + px) * 3
							var rcol := float(buf2[o]) / 255.0
							var gcol := float(buf2[o + 1]) / 255.0
							var bcol := float(buf2[o + 2]) / 255.0
							var lcol := 0.299 * rcol + 0.587 * gcol + 0.114 * bcol
							sl += lcol
							sl2 += lcol * lcol
							sg += gcol - (rcol + bcol) * 0.5
							sbr += bcol - rcol
					var k2 := float(SAMPLES * SAMPLES)
					var mean2 := sl / k2
					fl = mean2
					fg = sg / k2
					fstd = sqrt(maxf(sl2 / k2 - mean2 * mean2, 0.0))
					fbr = sbr / k2
					found_di = int(info["di"])
					break
				if found_di < 0:
					continue
				var kidx := j * n + i
				l_vals[kidx] = fl
				g_vals[kidx] = fg
				std_vals[kidx] = fstd
				br_vals[kidx] = fbr
				drape_of[kidx] = found_di
				has_feat[kidx] = 1
				if not ls.has(found_di):
					ls[found_di] = []
					gs[found_di] = []
				(ls[found_di] as Array).append(fl)
				(gs[found_di] as Array).append(fg)
	cell_l = l_vals
	cell_g = g_vals
	cell_br = br_vals
	cell_present = has_feat
	var l0 := {}
	var g0 := {}
	for di in ls:
		l0[di] = _median(ls[di])
		g0[di] = _median(gs[di])
	if _native:
		var result: Dictionary = ClassDB.class_call_static("CityKernels", "settlement_finish", features, l0, g0, n)
		score = result["score"]
		blocked = result["blocked"]
		cls = result["cls"]
		return
	var raw := PackedFloat32Array()
	raw.resize(n * n)
	for k in n * n:
		if has_feat[k] == 0:
			continue
		var di := int(drape_of[k])
		var cover := cover_of(float(l_vals[k]), float(g_vals[k]), l0[di], g0[di],
			float(br_vals[k]))
		blocked[k] = cover
		if cover == 0:
			raw[k] = built_score(float(l_vals[k]), float(g_vals[k]), float(std_vals[k]),
				l0[di], g0[di])
	# 3x3 smoothing (blocked cells stay 0): settlements are contiguous,
	# a lone grey cluster in a field is not a town.
	for j in n:
		for i in n:
			var k := index(i, j)
			if blocked[k] != 0:
				continue
			var s := 0.0
			var w := 0.0
			for dj in range(-1, 2):
				for di in range(-1, 2):
					var ii := i + di
					var jj := j + dj
					if ii < 0 or jj < 0 or ii >= n or jj >= n:
						continue
					var wt := 4.0 if di == 0 and dj == 0 else 1.0
					s += raw[index(ii, jj)] * wt
					w += wt
			score[k] = s / w
			if score[k] > 0.0:
				cls[k] = Cls.RESIDENTIAL

static func _median(a: Array) -> float:
	if a.is_empty():
		return 0.0
	a.sort()
	return float(a[a.size() / 2])

## Rasterises the landuse polygons; returns the per-cell "inside OSM
## landuse" mask.
func _from_landuse(data: LocationData) -> PackedByteArray:
	if _native and ClassDB.class_has_method("CityKernels", "settlement_landuse"):
		var res: Dictionary = ClassDB.class_call_static("CityKernels", "settlement_landuse",
			data.far_landuse, n, half, shift, CELL_M, RADIUS_M, blocked, score, cls, OSM_SCORE)
		score = res["score"]
		cls = res["cls"]
		return res["in_osm"]
	var in_osm := PackedByteArray()
	in_osm.resize(n * n)
	for poly in data.far_landuse:
		if not (poly is Dictionary):
			continue
		var pd := poly as Dictionary
		var pts: PackedVector2Array = pd.get("points", PackedVector2Array())
		if pts.size() < 3:
			continue
		var kind := str(pd.get("class", "residential"))
		var floor_s := float(OSM_SCORE.get(kind, 0.5))
		var c := Cls.INDUSTRIAL if kind == "industrial" \
			else (Cls.COMMERCIAL if kind in ["commercial", "retail"] else Cls.RESIDENTIAL)
		var bb := RingGeometry.aabb(pts)
		if bb.end.x < -RADIUS_M or bb.end.y < -RADIUS_M \
				or bb.position.x > RADIUS_M or bb.position.y > RADIUS_M:
			continue
		var i0 := clampi(int(floor((bb.position.x + shift.x) / CELL_M)) + half, 0, n - 1)
		var j0 := clampi(int(floor((bb.position.y + shift.y) / CELL_M)) + half, 0, n - 1)
		var i1 := clampi(int(floor((bb.end.x + shift.x) / CELL_M)) + half, 0, n - 1)
		var j1 := clampi(int(floor((bb.end.y + shift.y) / CELL_M)) + half, 0, n - 1)
		# Banded index: a big landuse polygon with many holes is otherwise
		# a full vertex + hole walk per cell (same lagoon-scale hang).
		var poly_index := PolygonIndex.new(pts, pd.get("holes", []))
		for j in range(j0, j1 + 1):
			for i in range(i0, i1 + 1):
				var p := centre(i, j)
				if not poly_index.contains(p):
					continue
				var k := index(i, j)
				in_osm[k] = 1
				# Imagery water/vegetation still wins: a river, park or
				# wood inside a landuse polygon stays open.
				if blocked[k] != 0:
					continue
				score[k] = maxf(score[k], floor_s)
				if c != Cls.RESIDENTIAL or cls[k] == Cls.NONE:
					cls[k] = c
	return in_osm
