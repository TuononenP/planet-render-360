extends SceneTree

## Deterministic 1080p60 cinematic capture tool for the Planet Render 360 intro video.
## Launch off-screen via tools/godot_bg.sh:
##   tools/godot_bg.sh --path . --script tools/intro_video_capture.gd --position 4000,4000 \
##     -- [--shots=id,id] [--redo] [--preset=3] [--fps=60]

const WIDTH := 1920
const HEIGHT := 1080
const BITRATE := 45_000_000
const SUPERSAMPLE_SCALE := 1.5
const PLACE_TIMEOUT_S := 600.0
const WEATHER_WAIT_S := 15.0
const SETTLE_FRAMES := 160
const SHOT_SETTLE_FRAMES := 50

const PLACES := {
	"helsinki": {"name": "Helsinki, Finland", "lat": 60.1680, "lon": 24.9530},
	"helsinki_toolo": {"name": "Helsinki, Finland", "lat": 60.1726, "lon": 24.9375},
	"helsinki_olympic": {"name": "Helsinki, Finland", "lat": 60.1855, "lon": 24.9360},
	"helsinki_suomenlinna": {"name": "Suomenlinna, Helsinki", "lat": 60.1510, "lon": 24.9830},
	"helsinki_east": {"name": "Kruunuvuorensilta, Helsinki", "lat": 60.1760, "lon": 24.9920},
	"paris": {"name": "Paris, France", "lat": 48.8622, "lon": 2.2887},
	"alps": {"name": "Interlaken, Switzerland", "lat": 46.6900, "lon": 7.8580},
	"venice": {"name": "Venice, Italy", "lat": 45.4318, "lon": 12.3290},
	"new_york": {"name": "New York, United States", "lat": 40.7060, "lon": -74.0040},
	"tokyo": {"name": "Tokyo, Japan", "lat": 35.6595, "lon": 139.7005},
	"singapore": {"name": "Singapore", "lat": 1.28967, "lon": 103.85007},
	"london": {"name": "London, United Kingdom", "lat": 51.5018, "lon": -0.1196},
	"amsterdam": {"name": "Amsterdam, The Netherlands", "lat": 52.37403, "lon": 4.88969},
	"stockholm": {"name": "Stockholm, Sweden", "lat": 59.3207, "lon": 18.0604},
	"rome": {"name": "Rome, Italy", "lat": 41.8916, "lon": 12.4916},
	"san_francisco": {"name": "San Francisco, United States", "lat": 37.8040, "lon": -122.4195},
	"big_sur": {"name": "Big Sur, United States", "lat": 36.3740, "lon": -121.9022},
	"banff": {"name": "Banff, Canada", "lat": 51.1720, "lon": -115.5640},
	"new_york_midtown": {"name": "Midtown Manhattan, United States", "lat": 40.7535, "lon": -73.9825},
	"miami": {"name": "Miami, United States", "lat": 25.7743, "lon": -80.1855},
	"dubai": {"name": "Dubai, United Arab Emirates", "lat": 25.1925, "lon": 55.2741},
	"bangkok": {"name": "Bangkok, Thailand", "lat": 13.75398, "lon": 100.50144},
}

## Camera choreography per shot.
## Waypoints: [lat, lon, agl_m, look_lat, look_lon, look_alt_m, zoom]
const SPECS := {
	"02_hel_harbour_morning": {
		"place": "helsinki", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 8.4, "hour_end": 8.75, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.028,
		"waypoints": [
			[60.1636, 24.9582, 34.0, 60.1684, 24.9548, 22.0, 1.05],
			[60.1648, 24.9568, 48.0, 60.1689, 24.9545, 24.0, 1.02],
			[60.1658, 24.9554, 68.0, 60.1695, 24.9542, 26.0, 1.0],
			[60.1666, 24.9574, 92.0, 60.1701, 24.9530, 28.0, 0.96],
		],
	},
	"03_hel_esplanadi_ui": {
		"place": "helsinki", "season": 1, "weather": 0, "cloud": 22.0,
		"hour_start": 17.6, "hour_end": 18.0, "date": {"year": 2026, "month": 7, "day": 15},
		"ui": true, "bank": 0.018,
		"waypoints": [
			[60.1666, 24.9440, 62.0, 60.1680, 24.9522, 18.0, 1.0],
			[60.1674, 24.9478, 56.0, 60.1692, 24.9524, 22.0, 1.0],
			[60.1679, 24.9508, 52.0, 60.1702, 24.9522, 26.0, 1.05],
			[60.1683, 24.9522, 46.0, 60.1704, 24.9522, 30.0, 1.12],
		],
	},
	"04_hel_timelapse_day_to_night": {
		"place": "helsinki", "season": 1, "weather": 0, "cloud": 26.0,
		"hour_start": 16.0, "hour_end": 23.2, "date": {"year": 2026, "month": 8, "day": 25},
		"bank": 0.012,
		"waypoints": [
			[60.1642, 24.9564, 68.0, 60.1694, 24.9532, 24.0, 1.05],
			[60.1650, 24.9556, 62.0, 60.1698, 24.9528, 26.0, 1.06],
			[60.1658, 24.9546, 56.0, 60.1701, 24.9524, 28.0, 1.08],
			[60.1663, 24.9538, 52.0, 60.1704, 24.9522, 30.0, 1.1],
		],
	},
	"05_hel_night_flight": {
		"place": "helsinki", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 23.2, "hour_end": 23.35, "date": {"year": 2026, "month": 8, "day": 25},
		"bank": 0.024,
		"waypoints": [
			[60.1648, 24.9574, 30.0, 60.1686, 24.9538, 18.0, 1.04],
			[60.1659, 24.9562, 36.0, 60.1695, 24.9530, 22.0, 1.05],
			[60.1670, 24.9544, 44.0, 60.1702, 24.9523, 26.0, 1.06],
			[60.1680, 24.9526, 48.0, 60.1704, 24.9522, 30.0, 1.08],
		],
	},
	"13a_hel_finale": {
		"place": "helsinki", "season": 1, "weather": 0, "cloud": 28.0,
		"hour_start": 20.2, "hour_end": 20.65, "date": {"year": 2026, "month": 8, "day": 25},
		"bank": 0.016,
		"waypoints": [
			[60.1681, 24.9526, 62.0, 60.1704, 24.9522, 28.0, 1.08],
			[60.1666, 24.9544, 92.0, 60.1698, 24.9532, 22.0, 1.0],
			[60.1646, 24.9568, 132.0, 60.1690, 24.9540, 16.0, 0.94],
			[60.1626, 24.9592, 168.0, 60.1685, 24.9545, 10.0, 0.9],
		],
	},
	"09_hel_winter_snowfall": {
		"place": "helsinki", "season": 3, "weather": 73, "cloud": 88.0,
		"hour_start": 14.3, "hour_end": 15.1, "date": {"year": 2026, "month": 1, "day": 18},
		"bank": 0.02,
		"waypoints": [
			[60.1646, 24.9568, 28.0, 60.1686, 24.9540, 20.0, 1.06],
			[60.1656, 24.9558, 44.0, 60.1694, 24.9532, 24.0, 1.05],
			[60.1668, 24.9542, 64.0, 60.1700, 24.9526, 26.0, 1.03],
			[60.1678, 24.9526, 82.0, 60.1704, 24.9522, 28.0, 1.0],
		],
	},
	"06_hel_spring_toolo": {
		"place": "helsinki_toolo", "season": 0, "weather": 2, "cloud": 38.0,
		"hour_start": 9.5, "hour_end": 9.8, "date": {"year": 2026, "month": 5, "day": 14},
		"bank": 0.024,
		"waypoints": [
			[60.1705, 24.9436, 56.0, 60.1716, 24.9408, 26.0, 1.05],
			[60.1720, 24.9402, 62.0, 60.1732, 24.9372, 22.0, 1.02],
			[60.1746, 24.9388, 68.0, 60.1730, 24.9336, 24.0, 1.0],
			[60.1770, 24.9380, 76.0, 60.1752, 24.9334, 20.0, 0.98],
		],
	},
	"07_hel_autumn_olympic_kallio": {
		"place": "helsinki_olympic", "season": 2, "weather": 2, "cloud": 42.0,
		"hour_start": 15.1, "hour_end": 15.5, "date": {"year": 2026, "month": 10, "day": 10},
		"bank": 0.022,
		"waypoints": [
			[60.1816, 24.9310, 76.0, 60.1869, 24.9275, 42.0, 1.04],
			[60.1842, 24.9332, 86.0, 60.1872, 24.9300, 38.0, 1.0],
			[60.1860, 24.9368, 98.0, 60.1876, 24.9395, 34.0, 0.96],
			[60.1868, 24.9412, 108.0, 60.1844, 24.9488, 36.0, 0.95],
		],
	},
	"08_hel_storm_suomenlinna": {
		"place": "helsinki_suomenlinna", "season": 2, "weather": 95, "cloud": 100.0,
		"hour_start": 16.25, "hour_end": 16.75, "date": {"year": 2026, "month": 9, "day": 18},
		"bank": 0.026, "lightning_cues": [7.8, 17.8],
		"waypoints": [
			[60.1436, 24.9792, 42.0, 60.1479, 24.9864, 22.0, 1.05],
			[60.1466, 24.9804, 52.0, 60.1484, 24.9862, 24.0, 1.02],
			[60.1498, 24.9802, 64.0, 60.1518, 24.9840, 22.0, 1.0],
			[60.1536, 24.9788, 74.0, 60.1640, 24.9580, 26.0, 0.96],
		],
	},
	"10_hel_bridges_kalasatama": {
		"place": "helsinki_east", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 19.8, "hour_end": 20.1, "date": {"year": 2026, "month": 7, "day": 20},
		"bank": 0.025,
		"waypoints": [
			[60.1698, 24.9975, 58.0, 60.1742, 25.0012, 44.0, 1.02],
			[60.1732, 24.9958, 72.0, 60.1765, 24.9965, 42.0, 1.0],
			[60.1766, 24.9930, 84.0, 60.1845, 24.9825, 46.0, 0.98],
			[60.1802, 24.9888, 94.0, 60.1872, 24.9795, 52.0, 0.96],
		],
	},
	"11a_paris": {
		"place": "paris", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 19.3, "hour_end": 19.55, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[48.8628, 2.2874, 34.0, 48.8584, 2.2945, 115.0, 1.15],
			[48.8618, 2.2886, 48.0, 48.8584, 2.2945, 120.0, 1.18],
			[48.8608, 2.2898, 62.0, 48.8584, 2.2945, 128.0, 1.2],
			[48.8600, 2.2912, 74.0, 48.8584, 2.2945, 135.0, 1.2],
		],
	},
	"11b_alps": {
		"place": "alps", "season": 1, "weather": 0, "cloud": 24.0,
		"hour_start": 13.0, "hour_end": 13.25, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.015, "asl_floor": 1340.0,
		"waypoints": [
			[46.6986, 7.8542, 28.0, 46.6820, 7.8680, 1180.0, 1.08],
			[46.6978, 7.8554, 42.0, 46.6800, 7.8700, 1190.0, 1.06],
			[46.6968, 7.8568, 56.0, 46.6780, 7.8720, 1200.0, 1.04],
			[46.6956, 7.8582, 72.0, 46.6760, 7.8740, 1210.0, 1.02],
		],
	},
	"11c_venice": {
		"place": "venice", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 19.35, "hour_end": 19.65, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.018,
		"waypoints": [
			[45.4318, 12.3286, 22.0, 45.4307, 12.3347, 22.0, 1.1],
			[45.4315, 12.3300, 28.0, 45.4307, 12.3347, 24.0, 1.1],
			[45.4312, 12.3316, 36.0, 45.4307, 12.3347, 26.0, 1.08],
			[45.4310, 12.3332, 46.0, 45.4308, 12.3368, 22.0, 1.05],
		],
	},
	"12a_new_york": {
		"place": "new_york", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 7.6, "hour_end": 7.9, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[40.7024, -73.9964, 28.0, 40.7105, -74.0110, 130.0, 1.05],
			[40.7032, -73.9972, 48.0, 40.7112, -74.0118, 145.0, 1.04],
			[40.7040, -73.9982, 72.0, 40.7120, -74.0126, 160.0, 1.02],
			[40.7048, -73.9992, 98.0, 40.7127, -74.0134, 175.0, 1.0],
		],
	},
	"12b_tokyo": {
		"place": "tokyo", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 21.8, "hour_end": 22.0, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.018,
		"waypoints": [
			[35.6589, 139.7015, 58.0, 35.6596, 139.7003, 18.0, 1.02],
			[35.6591, 139.7013, 62.0, 35.6596, 139.7003, 18.0, 1.04],
			[35.6593, 139.7011, 68.0, 35.6596, 139.7002, 16.0, 1.04],
			[35.6595, 139.7009, 76.0, 35.6598, 139.6998, 16.0, 1.0],
		],
	},
	"12c_singapore": {
		"place": "singapore", "season": 1, "weather": 0, "cloud": 22.0,
		"hour_start": 18.2, "hour_end": 18.45, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[1.2860, 103.8542, 34.0, 1.2842, 103.8602, 65.0, 1.05],
			[1.2868, 103.8550, 48.0, 1.2840, 103.8604, 72.0, 1.04],
			[1.2876, 103.8560, 62.0, 1.2838, 103.8606, 78.0, 1.02],
			[1.2886, 103.8572, 76.0, 1.2836, 103.8607, 84.0, 1.0],
		],
	},
	"11_london": {
		"place": "london", "season": 1, "weather": 0, "cloud": 22.0,
		"hour_start": 19.3, "hour_end": 19.6, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[51.5026, -0.1180, 34.0, 51.5005, -0.1246, 36.0, 1.08],
			[51.5018, -0.1194, 48.0, 51.5002, -0.1246, 38.0, 1.06],
			[51.5008, -0.1206, 62.0, 51.4998, -0.1248, 36.0, 1.04],
			[51.4996, -0.1214, 78.0, 51.4996, -0.1248, 34.0, 1.0],
		],
	},
	"11_amsterdam": {
		"place": "amsterdam", "season": 1, "weather": 2, "cloud": 35.0,
		"hour_start": 17.4, "hour_end": 17.7, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[52.3726, 4.8946, 44.0, 52.3732, 4.8913, 20.0, 1.06],
			[52.3731, 4.8932, 54.0, 52.3734, 4.8902, 22.0, 1.04],
			[52.3739, 4.8918, 66.0, 52.3740, 4.8886, 20.0, 1.0],
			[52.3748, 4.8904, 78.0, 52.3748, 4.8868, 18.0, 0.98],
		],
	},
	"11_stockholm": {
		"place": "stockholm", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 9.4, "hour_end": 9.7, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.022,
		"waypoints": [
			[59.3212, 18.0596, 52.0, 59.3274, 18.0550, 38.0, 1.12],
			[59.3224, 18.0604, 64.0, 59.3270, 18.0590, 32.0, 1.06],
			[59.3238, 18.0616, 76.0, 59.3260, 18.0645, 28.0, 1.02],
			[59.3252, 18.0630, 88.0, 59.3250, 18.0705, 24.0, 0.98],
		],
	},
	"11_rome": {
		"place": "rome", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 18.8, "hour_end": 19.1, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.022,
		"waypoints": [
			[41.8918, 12.4906, 42.0, 41.8902, 12.4922, 24.0, 1.12],
			[41.8916, 12.4920, 54.0, 41.8902, 12.4922, 24.0, 1.1],
			[41.8908, 12.4938, 68.0, 41.8902, 12.4922, 22.0, 1.06],
			[41.8894, 12.4946, 82.0, 41.8902, 12.4922, 20.0, 1.02],
		],
	},
	"12_san_francisco": {
		"place": "san_francisco", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 15.8, "hour_end": 16.1, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.022,
		"waypoints": [
			[37.8020, -122.4196, 46.0, 37.8085, -122.4230, 20.0, 1.1],
			[37.8042, -122.4202, 64.0, 37.8130, -122.4350, 30.0, 1.12],
			[37.8064, -122.4214, 82.0, 37.8170, -122.4550, 45.0, 1.18],
			[37.8084, -122.4232, 98.0, 37.8199, -122.4783, 60.0, 1.25],
		],
	},
	"12_big_sur": {
		"place": "big_sur", "season": 1, "weather": 0, "cloud": 18.0,
		"hour_start": 18.2, "hour_end": 18.5, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[36.3738, -121.9006, 40.0, 36.3714, -121.9017, 25.0, 1.08],
			[36.3728, -121.9014, 54.0, 36.3710, -121.9022, 20.0, 1.05],
			[36.3718, -121.9024, 68.0, 36.3700, -121.9035, 16.0, 1.02],
			[36.3708, -121.9036, 82.0, 36.3685, -121.9055, 12.0, 0.98],
		],
	},
	"12_banff": {
		"place": "banff", "season": 2, "weather": 2, "cloud": 32.0,
		"hour_start": 10.2, "hour_end": 10.5, "date": {"year": 2026, "month": 10, "day": 6},
		"bank": 0.018,
		"waypoints": [
			[51.1678, -115.5588, 42.0, 51.1643, -115.5620, 35.0, 1.15],
			[51.1668, -115.5598, 58.0, 51.1640, -115.5625, 40.0, 1.12],
			[51.1658, -115.5608, 74.0, 51.1636, -115.5632, 48.0, 1.08],
			[51.1648, -115.5618, 92.0, 51.1628, -115.5648, 56.0, 1.04],
		],
	},
	"12_ny_midtown": {
		"place": "new_york_midtown", "season": 1, "weather": 0, "cloud": 20.0,
		"hour_start": 19.2, "hour_end": 19.5, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.016, "asl_floor": 265.0,
		"waypoints": [
			[40.7586, -73.9794, 14.0, 40.7484, -73.9857, 210.0, 1.12],
			[40.7570, -73.9804, 30.0, 40.7484, -73.9857, 220.0, 1.12],
			[40.7554, -73.9816, 48.0, 40.7484, -73.9857, 235.0, 1.1],
			[40.7538, -73.9828, 66.0, 40.7484, -73.9857, 245.0, 1.06],
		],
	},
	"12_miami": {
		"place": "miami", "season": 1, "weather": 2, "cloud": 28.0,
		"hour_start": 8.4, "hour_end": 8.7, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[25.7740, -80.1780, 34.0, 25.7755, -80.1885, 68.0, 1.05],
			[25.7750, -80.1798, 50.0, 25.7758, -80.1888, 76.0, 1.04],
			[25.7760, -80.1816, 68.0, 25.7762, -80.1890, 84.0, 1.02],
			[25.7772, -80.1832, 86.0, 25.7765, -80.1892, 90.0, 1.0],
		],
	},
	"12_dubai": {
		"place": "dubai", "season": 1, "weather": 0, "cloud": 12.0,
		"hour_start": 18.25, "hour_end": 18.55, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.015,
		"waypoints": [
			[25.1978, 55.2830, 36.0, 25.1972, 55.2744, 240.0, 1.08],
			[25.1976, 55.2816, 86.0, 25.1972, 55.2744, 320.0, 1.06],
			[25.1973, 55.2804, 150.0, 25.1972, 55.2744, 400.0, 1.04],
			[25.1968, 55.2794, 220.0, 25.1972, 55.2744, 460.0, 1.0],
		],
	},
	"12_bangkok": {
		"place": "bangkok", "season": 1, "weather": 2, "cloud": 30.0,
		"hour_start": 16.8, "hour_end": 17.1, "date": {"year": 2026, "month": 7, "day": 15},
		"bank": 0.02,
		"waypoints": [
			[13.7532, 100.4932, 36.0, 13.7500, 100.4914, 24.0, 1.1],
			[13.7524, 100.4927, 48.0, 13.7500, 100.4914, 26.0, 1.08],
			[13.7516, 100.4922, 62.0, 13.7500, 100.4914, 28.0, 1.06],
			[13.7508, 100.4918, 76.0, 13.7498, 100.4913, 28.0, 1.02],
		],
	},
}

## Capture order grouped by world & season so Helsinki Summer builds once for all 5 shots.
const SHOT_ORDER := [
	"01_globe_map",
	"02_hel_harbour_morning",
	"03_hel_esplanadi_ui",
	"04_hel_timelapse_day_to_night",
	"05_hel_night_flight",
	"13a_hel_finale",
	"09_hel_winter_snowfall",
	"06_hel_spring_toolo",
	"07_hel_autumn_olympic_kallio",
	"08_hel_storm_suomenlinna",
	"10_hel_bridges_kalasatama",
	"11_london",
	"11a_paris",
	"11_amsterdam",
	"11_stockholm",
	"11b_alps",
	"11c_venice",
	"11_rome",
	"12_san_francisco",
	"12_big_sur",
	"12_banff",
	"12a_new_york",
	"12_ny_midtown",
	"12_miami",
	"12_dubai",
	"12_bangkok",
	"12b_tokyo",
	"12c_singapore",
]

var _weather_in := false
var _fps := 60
var _out_dir := ""
var _clips_dir := ""
var _qc_dir := ""
var _timeline: Dictionary = {}
var _active_place := ""
var _active_season := -1


func _init() -> void:
	_run()


func _args() -> Dictionary:
	var a := {"preset": 3, "fps": 60, "shots": "", "redo": false}
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--") and arg.contains("="):
			var kv := arg.substr(2).split("=", true, 1)
			a[kv[0]] = kv[1]
		elif arg == "--redo":
			a["redo"] = true
	return a


func _load_timeline() -> Dictionary:
	var path := _out_dir.path_join("timeline.json")
	if not FileAccess.file_exists(path):
		printerr("INTRO CAPTURE: missing timeline.json at ", path)
		return {}
	var raw := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return {}
	var by_id := {}
	for entry in (parsed as Dictionary).get("shots", []):
		by_id[str(entry["id"])] = entry
	return by_id


func _run() -> void:
	var a := _args()
	_fps = int(a["fps"])
	_out_dir = ProjectSettings.globalize_path("res://").path_join("build/intro_video")
	_clips_dir = _out_dir.path_join("clips")
	_qc_dir = _out_dir.path_join("qc")
	DirAccess.make_dir_recursive_absolute(_clips_dir)
	DirAccess.make_dir_recursive_absolute(_qc_dir)
	_timeline = _load_timeline()
	if _timeline.is_empty():
		quit(1)
		return
	if not VideoRecorder.encoder_available():
		printerr("INTRO CAPTURE: native VideoEncoder is not available!")
		quit(1)
		return

	CacheStore.eviction_suppressed = true
	RenderSettings.path_override = "user://intro-video-settings-%d.json" % OS.get_process_id()
	DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
	await process_frame

	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	main.capture_mode = true
	main._store.entries.clear()
	if root.size_changed.is_connected(main._fit_content_scale):
		root.size_changed.disconnect(main._fit_content_scale)
	root.content_scale_mode = Window.CONTENT_SCALE_MODE_DISABLED
	root.content_scale_factor = 1.0
	root.size = Vector2i(WIDTH, HEIGHT)
	await create_timer(0.4).timeout
	root.size = Vector2i(WIDTH, HEIGHT)
	for child in main.get_children():
		if child is OnboardingScreen:
			child.queue_free()
	UiPrefs.reduce_motion = false
	main._settings.preset = int(a["preset"])
	main._apply_preset(int(a["preset"]))

	var view: View360 = main._view
	view.set_quality_preset(int(a["preset"]))
	view._governor.set_process(false)
	view._weather.succeeded.connect(func(_t: float, _l: String, _c: float, _code: int) -> void: _weather_in = true)
	view._weather.failed.connect(func(_r: String) -> void: _weather_in = true)

	var want: PackedStringArray = str(a["shots"]).split(",", false)
	var redo := bool(a["redo"])
	var todo: Array[String] = []
	for sid in SHOT_ORDER:
		if not want.is_empty() and not want.has(sid):
			continue
		if not _timeline.has(sid):
			continue
		var clip_path := _clips_dir.path_join(sid + ".mp4")
		if not redo and FileAccess.file_exists(clip_path) and VideoRecorder.is_finished_mp4(clip_path):
			print("INTRO SKIP (exists) ", sid)
			continue
		todo.append(sid)

	print("INTRO CAPTURE: %d shots queued @ %dx%d %dfps (preset=%d)" % [todo.size(), WIDTH, HEIGHT, _fps, int(a["preset"])])
	var t_all := Time.get_ticks_msec()
	for sid in todo:
		var frames := int(_timeline[sid]["frames"])
		if sid == "01_globe_map":
			await _capture_globe(main, sid, frames)
		else:
			await _capture_drone(main, view, sid, SPECS[sid], frames)

	print("INTRO CAPTURE ALL DONE in %.1f s" % ((Time.get_ticks_msec() - t_all) / 1000.0))
	quit(0)


func _capture_globe(main: Node, sid: String, frames: int) -> void:
	print("INTRO START ", sid, " (", frames, " frames)")
	root.content_scale_factor = 1.25
	main._show(main._picker)
	var picker: MapPicker = main._picker
	# 3 = Expanded desktop layout (left glass side panel, unobstructed globe on the right)
	picker.set_layout_override(3)
	MapHome.show_globe(picker, true)
	var globe: GlobeView = picker._globe
	if globe != null:
		globe.spin = 0.0
		globe.centre = Vector2(28.0, -35.0)
		globe.pin = Vector2(60.1680, 24.9530)
	# Wait for globe z2 tiles to settle
	for _i in 60:
		await process_frame

	var clip_path := _clips_dir.path_join(sid + ".mp4")
	var enc := _open_encoder(clip_path)
	if enc == null:
		return
	var qc_imgs: Array[Image] = []
	var qc_indices := _qc_frame_indices(frames)
	var t0 := Time.get_ticks_msec()
	for f in frames:
		var u := float(f) / float(maxi(frames - 1, 1))
		var e := _smootherstep(u)
		if globe != null:
			# Smooth spin across Atlantic & Europe locking onto Helsinki (60.1680, 24.9530)
			globe.centre = Vector2(lerpf(24.0, 60.1680, e), lerpf(-48.0, 24.9530, e))
			globe.queue_redraw()
		await process_frame
		var img := _grab_viewport_image(root)
		_push_frame(enc, img, f)
		if f in qc_indices:
			qc_imgs.append(img.duplicate())
		if f > 0 and f % 300 == 0:
			print("  %s %d/%d (%.1fs)" % [sid, f, frames, (Time.get_ticks_msec() - t0) / 1000.0])
	_close_encoder(enc, sid, t0, frames)
	_save_qc_sheet(sid, qc_imgs)


func _ensure_world(main: Node, view: View360, place_key: String, season: int) -> bool:
	var p: Dictionary = PLACES[place_key]
	if _active_place != place_key:
		_weather_in = false
		main._picker.selected_name = str(p["name"])
		main._start_generation(float(p["lat"]), float(p["lon"]))
		var start := Time.get_ticks_msec()
		while (main._generating or not view.visible) \
				and Time.get_ticks_msec() - start < int(PLACE_TIMEOUT_S * 1000.0):
			await process_frame
		if not view.visible or main._generating:
			printerr("INTRO BUILD FAILED ", place_key)
			return false
		print("INTRO WORLD %s built in %.1fs" % [place_key, (Time.get_ticks_msec() - start) / 1000.0])
		main._notice.visible = false
		view._governor.set_process(false)
		view._governor.set_preset(int(main._settings.preset))
		var wait := Time.get_ticks_msec()
		while not _weather_in and Time.get_ticks_msec() - wait < int(WEATHER_WAIT_S * 1000.0):
			await process_frame
		_active_place = place_key
		_active_season = view._data.season

	if view._data.season != season:
		print("INTRO SEASON %s -> %d" % [place_key, season])
		await ViewConditions._select_season(view, season)
		_active_season = season
	return true


func _capture_drone(main: Node, view: View360, sid: String, spec: Dictionary, frames: int) -> void:
	var place_key := str(spec["place"])
	var season := int(spec["season"])
	if not await _ensure_world(main, view, place_key, season):
		return

	var show_ui := bool(spec.get("ui", false))
	if show_ui:
		root.content_scale_factor = 1.25
		view._container.stretch = true
		view._viewport.size = Vector2i(WIDTH, HEIGHT)
		view._hud.visible = true
		view._hud_hidden = false
		view._inspector_open = true
		if view._idle_timer != null:
			view._idle_timer.stop()
		if view._fade != null:
			view._fade.visible = true
			view._fade.modulate.a = 1.0
		if view._minimap != null:
			view._minimap.visible = true
		if view._callouts != null:
			view._callouts.visible = true
		if view._hint != null:
			view._hint.visible = false
		ViewChrome.layout(view)
	else:
		root.content_scale_factor = 1.0
		view._container.stretch = false
		view._viewport.size = Vector2i(WIDTH, HEIGHT)
		view._hud.visible = false

	# Lock Ultra desktop photoreal quality + 1.5x internal supersampling (2880x1620 -> 1920x1080)
	view.set_quality_preset(RenderSettings.Preset.ULTRA)
	view._governor.set_process(false)
	view._viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	view._viewport.scaling_3d_scale = SUPERSAMPLE_SCALE
	view._viewport.msaa_3d = Viewport.MSAA_4X
	view._viewport.anisotropic_filtering_level = Viewport.ANISOTROPY_16X
	if view._atmos != null and view._atmos.environment != null:
		print("INTRO ULTRA CHECK %s: size=%s scale=%.2f sdfgi=%s ssil=%s ssr=%s vol_fog=%s" % [
			sid, str(view._viewport.size), view._viewport.scaling_3d_scale,
			str(view._atmos.environment.sdfgi_enabled),
			str(view._atmos.environment.ssil_enabled),
			str(view._atmos.environment.ssr_enabled),
			str(view._atmos.environment.volumetric_fog_enabled),
		])

	# Configure date, weather, initial hour, and surface dressing
	var weather_code := int(spec["weather"])
	var cloud := float(spec["cloud"])
	var date_dict: Dictionary = spec.get("date", {})
	var hour_start := float(spec["hour_start"])
	var hour_end := float(spec["hour_end"])
	view._live_time = false
	view._spawn_golden = false
	view._date = date_dict
	view._atmos.set_season(season)
	view._atmos.set_time(hour_start, view._data.latitude, date_dict)
	view._atmos.set_weather(weather_code, cloud)
	ViewConditions._apply_precip(view, weather_code)
	ViewConditions.apply_surface_state(view)

	# Pre-convert waypoints to world XZ and place camera at start pose before SDFGI settle
	var wps := _resolve_waypoints(view, spec["waypoints"], float(spec.get("asl_floor", -10000.0)))
	_apply_spline_pose(view, wps, 0.0, 0.0)
	view._atmos.set_probe_origin(view._rig.position)
	if show_ui:
		view._on_look_changed()

	var settle_n := SETTLE_FRAMES if _active_place == place_key else SHOT_SETTLE_FRAMES
	for _s in settle_n:
		await process_frame
	if show_ui:
		if view._idle_timer != null:
			view._idle_timer.stop()
		if view._fade != null:
			view._fade.visible = true
			view._fade.modulate.a = 1.0
		view._inspector_open = true
		view._time_hour = hour_start
		ViewConditions._sync_time_ui(view)
		ViewChrome.layout(view)
		view._on_look_changed()
		await process_frame

	print("INTRO START ", sid, " (", frames, " frames, ui=", show_ui, ")")
	var clip_path := _clips_dir.path_join(sid + ".mp4")
	var enc := _open_encoder(clip_path)
	if enc == null:
		return

	var qc_imgs: Array[Image] = []
	var qc_indices := _qc_frame_indices(frames)
	var bank_max := float(spec.get("bank", 0.02))
	var lightning_cues: Array = spec.get("lightning_cues", [])
	var fired_cues := {}
	var dt := 1.0 / float(_fps)
	# Pause AtmosphereRig._process during deterministic capture so its 4 Hz
	# wall-clock cloud drift never fights our per-frame drift (which caused sky flicker).
	view._atmos.set_process(false)
	var drift: float = view._atmos._drift
	var t0 := Time.get_ticks_msec()
	var prev_yaw := view._rig.yaw

	for f in frames:
		var t_s := float(f) * dt
		var u := float(f) / float(maxi(frames - 1, 1))
		var e := _ease_in_out_cubic(u)

		# Step time of day (smooth 24h solar timelapse or subtle sun progression)
		if absf(hour_end - hour_start) > 0.001:
			var cur_hour := lerpf(hour_start, hour_end, u)
			view._atmos.set_time(cur_hour, view._data.latitude, date_dict)
			# Update night lighting (street lamps, windows, floodlights) smoothly
			var night_amt := CityLights.amount_for(view._atmos.night_amount, view._atmos.twilight_amount)
			CityLights.apply(view._generated, night_amt)
			if f % 3 == 0:
				ViewConditions._precip_tint(view)
				if show_ui:
					view._time_hour = cur_hour
					ViewConditions._sync_time_ui(view)

		# Deterministic cloud drift (AtmosphereRig._process is paused during capture)
		drift = fmod(drift + dt * lerpf(0.004, 0.008, cloud / 100.0), 1000.0)
		view._atmos._drift = drift
		if view._atmos.sky_material != null:
			view._atmos.sky_material.set_shader_parameter("drift", drift)
		RenderingServer.global_shader_parameter_set("cloud_shadow_drift", drift)

		# Timed lightning bolts during thunderstorm shot
		if not lightning_cues.is_empty() and view._atmos.lightning != null:
			for ci in lightning_cues.size():
				if not fired_cues.has(ci) and t_s >= float(lightning_cues[ci]):
					fired_cues[ci] = true
					view._atmos.lightning.centre = view._rig.position
					view._atmos.lightning.force_strike(true)
			view._atmos.lightning.step(dt)
			view._atmos._push_flash()

		# Evaluate camera spline & gentle cinema drone banking
		_apply_spline_pose(view, wps, e, 0.0)
		var dyaw := wrapf(view._rig.yaw - prev_yaw, -PI, PI)
		prev_yaw = view._rig.yaw
		var target_bank := clampf(dyaw * float(_fps) * 0.45, -bank_max, bank_max)
		if view._rig.camera != null:
			view._rig.camera.rotation.z = lerpf(view._rig.camera.rotation.z, target_bank, 0.08)

		if show_ui:
			view._on_look_changed()

		await process_frame
		var vp: Viewport = root if show_ui else view._viewport
		var img := _grab_viewport_image(vp)
		_push_frame(enc, img, f)
		if f in qc_indices:
			qc_imgs.append(img.duplicate())
		if f > 0 and f % 300 == 0:
			print("  %s %d/%d (%.1fs)" % [sid, f, frames, (Time.get_ticks_msec() - t0) / 1000.0])

	view._atmos.set_process(true)
	if view._rig.camera != null:
		view._rig.camera.rotation.z = 0.0
	_close_encoder(enc, sid, t0, frames)
	_save_qc_sheet(sid, qc_imgs)


func _resolve_waypoints(view: View360, raw: Array, asl_floor: float) -> Array:
	var out: Array = []
	var m := WorldScale.metres_to_units()
	for w in raw:
		var pxz := WorldScale.xz_from_latlon(float(w[0]), float(w[1]), view._data.latitude, view._data.longitude)
		var lxz := WorldScale.xz_from_latlon(float(w[3]), float(w[4]), view._data.latitude, view._data.longitude)
		var g_y := maxf(view._ground.height_at_world(pxz.x, pxz.y), view._ground.water_level_at(pxz.x, pxz.y))
		if asl_floor > -9000.0:
			g_y = maxf(g_y, view._ground.render_y(asl_floor))
		var py := g_y + float(w[2]) * m
		var lg_y := maxf(view._ground.height_at_world(lxz.x, lxz.y), view._ground.water_level_at(lxz.x, lxz.y))
		var ly := lg_y + float(w[5]) * m
		if asl_floor > -9000.0 and float(w[5]) > 500.0:
			ly = view._ground.render_y(float(w[5]))
		out.append({
			"pos": Vector3(pxz.x, py, pxz.y),
			"look": Vector3(lxz.x, ly, lxz.y),
			"zoom": float(w[6]),
		})
	return out


func _apply_spline_pose(view: View360, wps: Array, u: float, _bank: float) -> void:
	var pos := _catmull_v3(wps, "pos", u)
	var target := _catmull_v3(wps, "look", u)
	var zoom := _catmull_f(wps, "zoom", u)
	# Programmatic open-space floor & roof clearance guard
	var ground_floor := maxf(view._ground.height_at_world(pos.x, pos.z), view._ground.water_level_at(pos.x, pos.z))
	var obs_floor := DroneObstacles.floor_among(view._data.buildings, view._ground, Vector2(pos.x, pos.z))
	pos.y = maxf(pos.y, maxf(ground_floor + 14.0, obs_floor + 10.0))
	view._rig.position = pos
	var aim := View360.aim(pos, target)
	view._rig.set_look(aim.x, aim.y)
	view._rig.set_zoom(zoom)


static func _catmull_v3(wps: Array, key: String, u: float) -> Vector3:
	var n := wps.size()
	if n == 1:
		return wps[0][key]
	var scaled := clampf(u, 0.0, 1.0) * float(n - 1)
	var i1 := mini(int(floor(scaled)), n - 2)
	var t := scaled - float(i1)
	var p0: Vector3 = wps[maxi(i1 - 1, 0)][key]
	var p1: Vector3 = wps[i1][key]
	var p2: Vector3 = wps[mini(i1 + 1, n - 1)][key]
	var p3: Vector3 = wps[mini(i1 + 2, n - 1)][key]
	var t2 := t * t
	var t3 := t2 * t
	return 0.5 * (
		(2.0 * p1)
		+ (-p0 + p2) * t
		+ (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
		+ (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
	)


static func _catmull_f(wps: Array, key: String, u: float) -> float:
	var n := wps.size()
	if n == 1:
		return float(wps[0][key])
	var scaled := clampf(u, 0.0, 1.0) * float(n - 1)
	var i1 := mini(int(floor(scaled)), n - 2)
	var t := scaled - float(i1)
	return lerpf(float(wps[i1][key]), float(wps[mini(i1 + 1, n - 1)][key]), t)


static func _ease_in_out_cubic(u: float) -> float:
	var x := clampf(u, 0.0, 1.0)
	# Gentle blend: 70% linear cruise + 30% smoothstep ease at endpoints so drone feels smooth and continuous
	var s := x * x * (3.0 - 2.0 * x)
	return lerpf(x, s, 0.45)


static func _smootherstep(u: float) -> float:
	var x := clampf(u, 0.0, 1.0)
	return x * x * x * (x * (x * 6.0 - 15.0) + 10.0)


func _open_encoder(path: String) -> Object:
	var enc: Object = ClassDB.instantiate("VideoEncoder")
	if enc == null or not bool(enc.call("start", path, WIDTH, HEIGHT, _fps, BITRATE)):
		printerr("INTRO ENCODER START FAILED ", path, " -> ", enc.call("get_last_error") if enc != null else "null")
		return null
	return enc


func _grab_viewport_image(vp: Viewport) -> Image:
	var img := vp.get_texture().get_image()
	if img.get_width() != WIDTH or img.get_height() != HEIGHT:
		img.resize(WIDTH, HEIGHT, Image.INTERPOLATE_BILINEAR)
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	return img


func _push_frame(enc: Object, img: Image, frame_idx: int) -> void:
	var pts_us := int(round(float(frame_idx) * 1_000_000.0 / float(_fps)))
	var bytes := img.get_data()
	var tries := 0
	while not bool(enc.call("push_frame", bytes, WIDTH, HEIGHT, pts_us, VideoRecorder.FORMAT_RGBA8)):
		if bool(enc.call("is_failed")):
			printerr("INTRO ENCODER FAILED frame=", frame_idx, " err=", enc.call("get_last_error"))
			return
		OS.delay_msec(3)
		tries += 1
		if tries > 2000:
			printerr("INTRO ENCODER TIMEOUT frame=", frame_idx)
			return


func _close_encoder(enc: Object, sid: String, t0: int, frames: int) -> void:
	var ok := bool(enc.call("finish"))
	var elapsed := (Time.get_ticks_msec() - t0) / 1000.0
	var enc_n := int(enc.call("get_encoded_frames"))
	var drop_n := int(enc.call("get_dropped_frames"))
	print("INTRO DONE %s ok=%s frames=%d/%d dropped=%d in %.1fs (%.1f fps)" % [
		sid, str(ok), enc_n, frames, drop_n, elapsed, float(frames) / maxf(elapsed, 0.1)
	])


static func _qc_frame_indices(frames: int) -> Array[int]:
	var out: Array[int] = []
	for p in [0.02, 0.22, 0.42, 0.62, 0.80, 0.96]:
		out.append(clampi(int(round(float(frames - 1) * p)), 0, frames - 1))
	return out


func _save_qc_sheet(sid: String, imgs: Array[Image]) -> void:
	if imgs.is_empty():
		return
	var tw := 640
	var th := 360
	var sheet := Image.create(tw * 3, th * 2, false, Image.FORMAT_RGB8)
	sheet.fill(Color(0.024, 0.035, 0.059))
	for i in mini(imgs.size(), 6):
		var tile := imgs[i].duplicate()
		tile.convert(Image.FORMAT_RGB8)
		tile.resize(tw, th, Image.INTERPOLATE_BILINEAR)
		var col := i % 3
		var row := i / 3
		sheet.blit_rect(tile, Rect2i(0, 0, tw, th), Vector2i(col * tw, row * th))
	sheet.save_jpg(_qc_dir.path_join(sid + "_sheet.jpg"), 0.88)
