class_name MobileLuts
extends RefCounted

## Small tileable procedural LUT textures baked once per session for mobile
## fragment shader fast paths:
##  - water_lut(): 256x256 RGBA8 seamless texture (RG = wave slope normal,
##    B = foam lace, A = fine chop) replacing ~16 procedural noise/sine calls
##    per water pixel on Mobile TBDR GPUs.
##  - cloud_lut(): 256x256 RGBA8 seamless texture (R = 4-octave FBM,
##    G = 2-octave low base, BA = domain warp XY) replacing 32+ procedural
##    hash/noise calls per sky pixel on Mobile TBDR GPUs.

const SIZE := 256

static var _water_tex: Texture2D
static var _cloud_tex: Texture2D
static var _mutex := Mutex.new()

static func clear_cache() -> void:
	_mutex.lock()
	_water_tex = null
	_cloud_tex = null
	_mutex.unlock()

static func water_lut() -> Texture2D:
	_mutex.lock()
	if _water_tex != null:
		var cached := _water_tex
		_mutex.unlock()
		return cached
	_mutex.unlock()
	var tex: Texture2D = SharedTexture.keep("mobile_water_lut", func() -> Texture2D:
		var n1 := FastNoiseLite.new()
		n1.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n1.fractal_type = FastNoiseLite.FRACTAL_FBM
		n1.fractal_octaves = 3
		n1.frequency = 0.035
		n1.seed = 4109
		var n2 := FastNoiseLite.new()
		n2.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		n2.fractal_type = FastNoiseLite.FRACTAL_RIDGED
		n2.fractal_octaves = 2
		n2.frequency = 0.06
		n2.seed = 7919
		var h_img := n1.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var f_img := n2.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var out := PackedByteArray()
		out.resize(SIZE * SIZE * 4)
		var idx := 0
		for y in SIZE:
			var ym := (y - 1 + SIZE) % SIZE
			var yp := (y + 1) % SIZE
			for x in SIZE:
				var xm := (x - 1 + SIZE) % SIZE
				var xp := (x + 1) % SIZE
				var hx := (h_img.get_pixel(xp, y).r - h_img.get_pixel(xm, y).r) * 2.5
				var hy := (h_img.get_pixel(x, yp).r - h_img.get_pixel(x, ym).r) * 2.5
				var foam := clampf(f_img.get_pixel(x, y).r, 0.0, 1.0)
				var chop := clampf(h_img.get_pixel(x, y).r, 0.0, 1.0)
				out[idx] = clampi(int((hx * 0.5 + 0.5) * 255.0), 0, 255)
				out[idx + 1] = clampi(int((hy * 0.5 + 0.5) * 255.0), 0, 255)
				out[idx + 2] = clampi(int(foam * 255.0), 0, 255)
				out[idx + 3] = clampi(int(chop * 255.0), 0, 255)
				idx += 4
		var img := Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, out)
		img.generate_mipmaps()
		return ImageTexture.create_from_image(img))
	_mutex.lock()
	if _water_tex == null:
		_water_tex = tex
	var res := _water_tex
	_mutex.unlock()
	return res

static func cloud_lut() -> Texture2D:
	_mutex.lock()
	if _cloud_tex != null:
		var cached := _cloud_tex
		_mutex.unlock()
		return cached
	_mutex.unlock()
	var tex: Texture2D = SharedTexture.keep("mobile_cloud_lut", func() -> Texture2D:
		var hi := FastNoiseLite.new()
		hi.noise_type = FastNoiseLite.TYPE_VALUE_CUBIC
		hi.fractal_type = FastNoiseLite.FRACTAL_FBM
		hi.fractal_octaves = 4
		hi.frequency = 0.025
		hi.seed = 1337
		var lo := FastNoiseLite.new()
		lo.noise_type = FastNoiseLite.TYPE_VALUE_CUBIC
		lo.fractal_type = FastNoiseLite.FRACTAL_FBM
		lo.fractal_octaves = 2
		lo.frequency = 0.025
		lo.seed = 1337
		var wx := FastNoiseLite.new()
		wx.noise_type = FastNoiseLite.TYPE_VALUE_CUBIC
		wx.fractal_type = FastNoiseLite.FRACTAL_NONE
		wx.frequency = 0.014
		wx.seed = 2029
		var wy := FastNoiseLite.new()
		wy.noise_type = FastNoiseLite.TYPE_VALUE_CUBIC
		wy.fractal_type = FastNoiseLite.FRACTAL_NONE
		wy.frequency = 0.014
		wy.seed = 4057
		var i_hi := hi.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var i_lo := lo.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var i_wx := wx.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var i_wy := wy.get_seamless_image(SIZE, SIZE, false, false, 0.25)
		var out := PackedByteArray()
		out.resize(SIZE * SIZE * 4)
		var idx := 0
		for y in SIZE:
			for x in SIZE:
				out[idx] = clampi(int(i_hi.get_pixel(x, y).r * 255.0), 0, 255)
				out[idx + 1] = clampi(int(i_lo.get_pixel(x, y).r * 255.0), 0, 255)
				out[idx + 2] = clampi(int(i_wx.get_pixel(x, y).r * 255.0), 0, 255)
				out[idx + 3] = clampi(int(i_wy.get_pixel(x, y).r * 255.0), 0, 255)
				idx += 4
		var img := Image.create_from_data(SIZE, SIZE, false, Image.FORMAT_RGBA8, out)
		img.generate_mipmaps()
		return ImageTexture.create_from_image(img))
	_mutex.lock()
	if _cloud_tex == null:
		_cloud_tex = tex
	var res := _cloud_tex
	_mutex.unlock()
	return res
