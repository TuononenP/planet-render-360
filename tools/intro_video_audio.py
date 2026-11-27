#!/usr/bin/env python3
"""Generate natural studio-grade narration (local Kokoro-82M MLX or Edge Multilingual v2),
master 30-chapter ~10-minute timeline, and evolving cinematic ambient score for
the Planet Render 360 introduction video.

Outputs under build/intro_video/:
  - narration/<shot_id>.wav       individual 24 kHz / 48 kHz voiceover takes
  - timeline.json                 exact durations, frame counts (60 fps), and audio cues
  - audio/narration_master.wav    time-aligned voiceover track
  - audio/music_bed.wav           synthesized cinematic ambient underscore + weather cues
  - audio/master_audio.m4a        ducked, broadcast-normalized (EBU R128) master stereo mix
"""

from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "build" / "intro_video"
NARR_DIR = OUT_DIR / "narration"
AUDIO_DIR = OUT_DIR / "audio"

DEFAULT_ENGINE = "kokoro"
KOKORO_MODEL = "mlx-community/Kokoro-82M-bf16"
KOKORO_VOICE = "af_heart"
KOKORO_SPEED = 1.04
EDGE_VOICE = "en-US-AvaMultilingualNeural"

SAMPLE_RATE = 48000
FPS = 60
XFADE_S = 0.75

# 30 seamless chapters (~10 minutes total).
# Existing 19 clip IDs are preserved verbatim so already-rendered supersampled Ultra clips are reused.
SHOTS = [
    {
        "id": "00_intro",
        "kind": "card_intro",
        "title": "Planet Render 360",
        "subtitle": "Render any point on the map as a 3D, 360° view.",
        "coords": "",
        "lead_in_s": 1.3,
        "tail_s": 1.4,
        "min_s": 10.0,
        "mood": "wonder",
        "text": (
            "Imagine picking any spot on Earth—a sunlit harbour, a dramatic alpine ridge, "
            "or a bustling city square—and stepping right inside it in three hundred and sixty degrees. "
            "Welcome to Planet Render Three-Sixty!"
        ),
    },
    {
        "id": "01_globe_map",
        "kind": "globe",
        "title": "ANY POINT ON EARTH",
        "subtitle": "3D GLOBE · VECTOR MAP · 200+ CAPITALS",
        "coords": "60.1680° N  24.9530° E",
        "lead_in_s": 1.2,
        "tail_s": 1.8,
        "min_s": 20.0,
        "mood": "wonder",
        "text": (
            "Every journey starts on a turning globe. Spin across continents, search by place name, "
            "choose from over two hundred world capitals, or drop a pin on any coordinate you like. "
            "Everything builds right on your device from free, public data—real elevation, satellite imagery, "
            "OpenStreetMap architecture, climate records, and live weather. No servers, and no paywalls."
        ),
    },
    {
        "id": "02_hel_harbour_morning",
        "kind": "drone",
        "place": "helsinki",
        "title": "HELSINKI · SOUTH HARBOUR",
        "subtitle": "SUMMER · GOLDEN MORNING · CLEAR",
        "coords": "60.1680° N  24.9530° E",
        "lead_in_s": 1.8,
        "tail_s": 2.2,
        "min_s": 30.0,
        "mood": "bright",
        "text": (
            "Let's dive right into Helsinki, built to true metre scale! "
            "Rising above the South Harbour, look at those moored Baltic ferries, sailboats, "
            "the bright orange tents of Market Square, Allas Sea Pool, the SkyWheel, "
            "and the gilded domes of Uspenski Cathedral perched on Katajanokka's granite ridge. "
            "Switch to drone mode, and you can soar up to five hundred metres over the city, "
            "gliding effortlessly with smooth momentum and obstacle-aware flight."
        ),
    },
    {
        "id": "03_hel_esplanadi_ui",
        "kind": "drone_ui",
        "place": "helsinki",
        "title": "ESPLANADI & SENATE SQUARE",
        "subtitle": "INTERACTIVE 360° · LANDMARK CALLOUTS · MINI-MAP",
        "coords": "60.1695° N  24.9522° E",
        "lead_in_s": 1.6,
        "tail_s": 2.2,
        "min_s": 28.0,
        "mood": "ui",
        "text": (
            "The interface stays wonderfully clean—smoked glass floating lightly over the view. "
            "Landmark callouts identify architecture right where you look, opening Wikipedia summaries and photos. "
            "A live compass tracks your bearing, the mini-map projects your exact view cone, "
            "and anytime you like, you can land on foot to stroll down Esplanadi "
            "or across Senate Square beneath Helsinki Cathedral."
        ),
    },
    {
        "id": "04_hel_timelapse_day_to_night",
        "kind": "drone",
        "place": "helsinki",
        "title": "24-HOUR SOLAR TIME-LAPSE",
        "subtitle": "NOAA TRUE SUN · GOLDEN HOUR TO MILKY WAY",
        "coords": "60.1680° N  24.9530° E",
        "lead_in_s": 1.8,
        "tail_s": 2.8,
        "min_s": 30.0,
        "mood": "timelapse",
        "text": (
            "Every single ray of light comes from real astronomy! "
            "Using NOAA solar positioning for your exact latitude and calendar date, "
            "you can play an entire day as a breathtaking time-lapse. "
            "Crisp afternoon melts into warm Nordic golden hour, twilight washes the sky in rose and indigo, "
            "and as night arrives, thousands of apartment windows, street lamps, and floodlit facades "
            "come alive beneath the stars and the Milky Way!"
        ),
    },
    {
        "id": "05_hel_night_flight",
        "kind": "drone",
        "place": "helsinki",
        "title": "HELSINKI BY NIGHT",
        "subtitle": "SUMMER · 23:15 · ARCHITECTURAL FLOODLIGHTING",
        "coords": "60.1678° N  24.9540° E",
        "lead_in_s": 1.6,
        "tail_s": 2.4,
        "min_s": 22.0,
        "mood": "night",
        "text": (
            "Gliding over the waterfront after dark reveals a whole different magic: "
            "warm city skyglow above the avenues, reflections shimmering across the harbour basin, "
            "and Helsinki's neoclassical skyline bathed in golden architectural light."
        ),
    },
    {
        "id": "06_hel_spring_toolo",
        "kind": "drone",
        "place": "helsinki_toolo",
        "title": "CENTRAL STATION, OODI & TÖÖLÖNLAHTI",
        "subtitle": "SPRING · MORNING · FAIR CUMULUS",
        "coords": "60.1726° N  24.9375° E",
        "lead_in_s": 1.6,
        "tail_s": 2.2,
        "min_s": 28.0,
        "mood": "spring",
        "text": (
            "Now let's sweep northwest into Helsinki's cultural heart on a sparkling spring morning! "
            "Past the pink granite clock tower of Central Station, the curved zinc shell of Kiasma, "
            "and the sweeping spruce canopy of Oodi Central Library, "
            "we bank past Finland's monumental Parliament House and white-marble Finlandia Hall "
            "overlooking the shimmering waters of Töölönlahti Bay."
        ),
    },
    {
        "id": "07_hel_autumn_olympic_kallio",
        "kind": "drone",
        "place": "helsinki_olympic",
        "title": "OLYMPIC STADIUM, LINNANMÄKI & KALLIO",
        "subtitle": "AUTUMN · CRISP AFTERNOON · PARTLY CLOUDY",
        "coords": "60.1869° N  24.9272° E",
        "lead_in_s": 1.6,
        "tail_s": 2.2,
        "min_s": 25.0,
        "mood": "autumn",
        "text": (
            "Flip the season to autumn, and the whole landscape transforms! "
            "Climate-driven foliage turns parks and avenues into rich golds and russets "
            "under a lower, crisper Nordic sun—framing the iconic white tower of the Olympic Stadium, "
            "Linnanmäki hill, and the granite spire of Kallio Church."
        ),
    },
    {
        "id": "08_hel_storm_suomenlinna",
        "kind": "drone",
        "place": "helsinki_suomenlinna",
        "title": "SUOMENLINNA & HARBOUR APPROACHES",
        "subtitle": "COASTAL THUNDERSTORM · RAIN & LIGHTNING",
        "coords": "60.1479° N  24.9864° E",
        "lead_in_s": 1.6,
        "tail_s": 2.6,
        "min_s": 27.0,
        "mood": "storm",
        "text": (
            "Weather here doesn't just tint the sky—it reshapes the entire world! "
            "Follow live conditions from Open-Meteo, or dial up a dramatic coastal thunderstorm: "
            "brooding clouds roll overhead, rain streaks past the camera, "
            "wet streets gleam with reflections, and real-time lightning flashes across the horizon "
            "above the sea bastions of Suomenlinna Fortress!"
        ),
    },
    {
        "id": "09_hel_winter_snowfall",
        "kind": "drone",
        "place": "helsinki",
        "title": "HELSINKI IN WINTER",
        "subtitle": "WINTER · NORDIC TWILIGHT · SNOWFALL",
        "coords": "60.1680° N  24.9530° E",
        "lead_in_s": 1.8,
        "tail_s": 2.6,
        "min_s": 27.0,
        "mood": "winter",
        "text": (
            "And then comes Finnish winter! "
            "Fresh snow blankets every rooftop and square, the harbour chills into ice, "
            "and soft low-angle sunlight washes the city in silver light while snowflakes drift past the drone. "
            "Inside, warm glowing windows light up the twilight across Market Square and Helsinki Cathedral."
        ),
    },
    {
        "id": "10_hel_bridges_kalasatama",
        "kind": "drone",
        "place": "helsinki_east",
        "title": "KRUUNUVUORENSILTA & KALASATAMA",
        "subtitle": "SUMMER · LATE EVENING SUN · CLEAR",
        "coords": "60.1736° N  25.0022° E",
        "lead_in_s": 1.5,
        "tail_s": 2.2,
        "min_s": 22.0,
        "mood": "modern",
        "text": (
            "Flying east across Kruunuvuorenselkä shows off contemporary Helsinki—soaring beside "
            "the dramatic diamond pylon of Kruunuvuorensilta bridge and the gleaming glass towers of Kalasatama, "
            "aglow in the long golden light of a northern summer evening."
        ),
    },
    # --- EUROPE WORLD TOUR ---
    {
        "id": "11_london",
        "kind": "drone",
        "place": "london",
        "title": "LONDON · UNITED KINGDOM",
        "subtitle": "GOLDEN HOUR · WESTMINSTER & THE THAMES",
        "coords": "51.5018° N  0.1196° W",
        "lead_in_s": 1.5,
        "tail_s": 2.5,
        "min_s": 21.0,
        "mood": "world",
        "text": (
            "Yet Helsinki is only the beginning! The exact same on-device engine brings the entire planet to life. "
            "Take off over the River Thames in London as golden hour illuminates Westminster Bridge, "
            "the Gothic spires of the Palace of Westminster, and Big Ben rising proudly above the water!"
        ),
    },
    {
        "id": "11a_paris",
        "kind": "drone",
        "place": "paris",
        "title": "PARIS · FRANCE",
        "subtitle": "GOLDEN HOUR · EIFFEL TOWER & SEINE",
        "coords": "48.8622° N  2.2887° E",
        "lead_in_s": 1.0,
        "tail_s": 1.6,
        "min_s": 12.0,
        "mood": "world",
        "text": (
            "Hop across the Channel to Paris—gliding over the Trocadéro fountains and the Seine "
            "straight toward the Eiffel Tower in warm evening sun!"
        ),
    },
    {
        "id": "11_amsterdam",
        "kind": "drone",
        "place": "amsterdam",
        "title": "AMSTERDAM · THE NETHERLANDS",
        "subtitle": "LATE AFTERNOON · DAM SQUARE & CANALS",
        "coords": "52.3740° N  4.8897° E",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "bright",
        "text": (
            "Continue north to Amsterdam, sweeping over Dam Square, the Royal Palace, and the historic "
            "concentric canal ring—with gabled brick facades and treelined waterways stretching out to the horizon."
        ),
    },
    {
        "id": "11_stockholm",
        "kind": "drone",
        "place": "stockholm",
        "title": "STOCKHOLM · SWEDEN",
        "subtitle": "SUMMER MORNING · RIDDARFJÄRDEN & GAMLA STAN",
        "coords": "59.3207° N  18.0604° E",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "spring",
        "text": (
            "Soar across Stockholm's Riddarfjärden from the cliffs of Monteliusvägen, "
            "taking in the red-brick tower of Stockholm City Hall, Riddarholmen, and the medieval rooftops of Gamla Stan!"
        ),
    },
    {
        "id": "11b_alps",
        "kind": "drone",
        "place": "alps",
        "title": "INTERLAKEN · SWISS ALPS",
        "subtitle": "SUMMER NOON · EIGER, MÖNCH & JUNGFRAU",
        "coords": "46.6900° N  7.8580° E",
        "lead_in_s": 1.0,
        "tail_s": 1.8,
        "min_s": 12.0,
        "mood": "world",
        "text": (
            "Climb high above Interlaken in the Swiss Alps, gazing across glacial valleys "
            "toward the towering snow-capped peaks of Eiger, Mönch, and Jungfrau!"
        ),
    },
    {
        "id": "11c_venice",
        "kind": "drone",
        "place": "venice",
        "title": "VENICE · ITALY",
        "subtitle": "WARM DUSK · GRAND CANAL & LAGOON",
        "coords": "45.4318° N  12.3290° E",
        "lead_in_s": 1.0,
        "tail_s": 1.8,
        "min_s": 12.0,
        "mood": "world",
        "text": (
            "Drift down the Grand Canal of Venice past sunlit palazzi and vaporetti "
            "toward the domes of Santa Maria della Salute."
        ),
    },
    {
        "id": "11_rome",
        "kind": "drone",
        "place": "rome",
        "title": "ROME · ITALY",
        "subtitle": "GOLDEN HOUR · THE COLOSSEUM",
        "coords": "41.8916° N  12.4916° E",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "autumn",
        "text": (
            "Head south to Rome and circle the monumental arches of the Colosseum in warm Mediterranean light—"
            "nearly two thousand years of history reconstructed right in the heart of the Eternal City."
        ),
    },
    # --- AMERICAS WORLD TOUR ---
    {
        "id": "12_san_francisco",
        "kind": "drone",
        "place": "san_francisco",
        "title": "SAN FRANCISCO · UNITED STATES",
        "subtitle": "CRISP AFTERNOON · RUSSIAN HILL & GOLDEN GATE",
        "coords": "37.8040° N  122.4195° W",
        "lead_in_s": 1.5,
        "tail_s": 2.5,
        "min_s": 22.0,
        "mood": "bright",
        "text": (
            "Now cross the Atlantic to California! Rising above the steep hills of San Francisco, "
            "glide out past Hyde Street and Aquatic Park across the sparkling bay—with Alcatraz Island "
            "and the unmistakable red towers of the Golden Gate Bridge framing the Pacific!"
        ),
    },
    {
        "id": "12_big_sur",
        "kind": "drone",
        "place": "big_sur",
        "title": "BIG SUR · CALIFORNIA",
        "subtitle": "GOLDEN HOUR · BIXBY CREEK BRIDGE",
        "coords": "36.3740° N  121.9022° W",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "world",
        "text": (
            "Follow Highway One south to Big Sur, sweeping past the graceful concrete arch of Bixby Creek Bridge "
            "where rugged coastal cliffs plunge straight into the Pacific Ocean."
        ),
    },
    {
        "id": "12_banff",
        "kind": "drone",
        "place": "banff",
        "title": "BANFF · CANADA",
        "subtitle": "AUTUMN MORNING · BOW VALLEY & ROCKIES",
        "coords": "51.1720° N  115.5640° W",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "autumn",
        "text": (
            "Venture north into the Canadian Rockies at Banff—gliding above the winding Bow River "
            "and autumn evergreens toward the castle-like Banff Springs Hotel and towering alpine peaks."
        ),
    },
    {
        "id": "12a_new_york",
        "kind": "drone",
        "place": "new_york",
        "title": "NEW YORK · LOWER MANHATTAN",
        "subtitle": "MORNING SUNRISE · BROOKLYN BRIDGE & EAST RIVER",
        "coords": "40.7060° N  74.0040° W",
        "lead_in_s": 1.0,
        "tail_s": 1.6,
        "min_s": 12.0,
        "mood": "world",
        "text": (
            "Catch morning light igniting Lower Manhattan across the East River, "
            "from Brooklyn Bridge to One World Trade Center!"
        ),
    },
    {
        "id": "12_ny_midtown",
        "kind": "drone",
        "place": "new_york_midtown",
        "title": "MIDTOWN MANHATTAN · NEW YORK",
        "subtitle": "GOLDEN DUSK · EMPIRE STATE & CHRYSLER",
        "coords": "40.7535° N  73.9825° W",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "modern",
        "text": (
            "Then climb three hundred metres above Midtown Manhattan, soaring down the canyon of skyscrapers "
            "toward the Art Deco silhouettes of the Empire State and Chrysler Buildings at golden dusk."
        ),
    },
    {
        "id": "12_miami",
        "kind": "drone",
        "place": "miami",
        "title": "MIAMI · UNITED STATES",
        "subtitle": "MORNING SUN · BISCAYNE BAY & DOWNTOWN",
        "coords": "25.7743° N  80.1855° W",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "bright",
        "text": (
            "Fly south to sunny Miami, skimming across the turquoise waters of Biscayne Bay "
            "toward palm-lined Bayfront Park and the gleaming glass skyline of Downtown."
        ),
    },
    # --- MIDDLE EAST & ASIA WORLD TOUR ---
    {
        "id": "12_dubai",
        "kind": "drone",
        "place": "dubai",
        "title": "DUBAI · UNITED ARAB EMIRATES",
        "subtitle": "WARM TWILIGHT · BURJ KHALIFA",
        "coords": "25.1925° N  55.2741° E",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "modern",
        "text": (
            "Across the globe in Dubai, climb alongside the world's tallest skyscraper—watching the eight-hundred-metre "
            "spire of Burj Khalifa pierce the warm desert twilight above Downtown!"
        ),
    },
    {
        "id": "12_bangkok",
        "kind": "drone",
        "place": "bangkok",
        "title": "BANGKOK · THAILAND",
        "subtitle": "GOLDEN AFTERNOON · THE GRAND PALACE",
        "coords": "13.7540° N  100.5014° E",
        "lead_in_s": 1.4,
        "tail_s": 2.4,
        "min_s": 20.0,
        "mood": "world",
        "text": (
            "Glide over Sanam Luang in Bangkok, where the white crenellated walls and gilded spires "
            "of the Grand Palace and Wat Phra Kaew shimmer in the tropical afternoon sun."
        ),
    },
    {
        "id": "12b_tokyo",
        "kind": "drone",
        "place": "tokyo",
        "title": "TOKYO · JAPAN",
        "subtitle": "CLEAR NIGHT · SHIBUYA CROSSING",
        "coords": "35.6595° N  139.7005° E",
        "lead_in_s": 1.0,
        "tail_s": 1.6,
        "min_s": 12.0,
        "mood": "night",
        "text": (
            "Hover above Tokyo's neon-lit Shibuya Crossing beneath a starry Pacific night!"
        ),
    },
    {
        "id": "12c_singapore",
        "kind": "drone",
        "place": "singapore",
        "title": "SINGAPORE",
        "subtitle": "GOLDEN HOUR · MARINA BAY",
        "coords": "1.2897° N  103.8501° E",
        "lead_in_s": 1.0,
        "tail_s": 2.0,
        "min_s": 14.0,
        "mood": "world",
        "text": (
            "And sweep across Singapore's Marina Bay! Whenever a view takes your breath away, "
            "save a crisp photo, export a true three-sixty panorama, record smooth video, "
            "share an exact view link, or save any destination for offline exploration."
        ),
    },
    {
        "id": "13a_hel_finale",
        "kind": "drone",
        "place": "helsinki",
        "title": "HELSINKI · FINLAND",
        "subtitle": "TWILIGHT FINALE · 60° NORTH",
        "coords": "60.1680° N  24.9530° E",
        "lead_in_s": 1.4,
        "tail_s": 2.8,
        "min_s": 15.0,
        "mood": "finale",
        "text": (
            "Crafted for explorers, travellers, architects, and the endlessly curious—"
            "available across macOS, iOS, and Android."
        ),
    },
    {
        "id": "13b_outro",
        "kind": "card_outro",
        "title": "Planet Render 360",
        "subtitle": "Render any point on the map as a 3D, 360° view.",
        "coords": "macOS · iOS · Android · Free & Open Data",
        "lead_in_s": 0.9,
        "tail_s": 3.0,
        "min_s": 9.0,
        "mood": "finale",
        "text": "Planet Render Three-Sixty. The whole world, from every angle!",
    },
]


def probe_duration(path: Path) -> float:
    out = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "csv=p=0",
            str(path),
        ],
        text=True,
    ).strip()
    return float(out)


def _synthesize_kokoro_batch(jobs: list[tuple[str, str, Path]], voice: str, speed: float) -> None:
    """Synthesize all narration clips in one fast local MLX Kokoro-82M process."""
    manifest = [{"id": sid, "text": txt, "out": str(path)} for sid, txt, path in jobs]
    manifest_path = NARR_DIR / "_kokoro_jobs.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    runner = f"""
import json, numpy as np, soundfile as sf
from mlx_audio.tts.utils import load_model

jobs = json.loads(open({str(manifest_path)!r}, encoding='utf-8').read())
model = load_model({KOKORO_MODEL!r})
for job in jobs:
    chunks = [np.array(r.audio, dtype=np.float32) for r in model.generate(
        text=job['text'], voice={voice!r}, speed={speed!r}
    )]
    audio = np.concatenate(chunks)
    # Trim trailing dead air beyond 120ms while keeping natural tail breath
    peak = float(np.max(np.abs(audio))) if audio.size else 1.0
    if peak > 1e-4:
        nz = np.where(np.abs(audio) > peak * 0.008)[0]
        if nz.size:
            end = min(audio.size, int(nz[-1]) + 2880)
            audio = audio[:end]
    sf.write(job['out'], audio, 24000)
    print(f"[KOKORO] {{job['id']}} -> {{len(audio)/24000.0:.2f}}s", flush=True)
"""
    subprocess.run(
        [
            "uvx",
            "--from",
            "mlx-audio",
            "--with",
            "misaki[en]",
            "--with",
            "soundfile",
            "python",
            "-c",
            runner,
        ],
        check=True,
    )
    manifest_path.unlink(missing_ok=True)


def generate_narration(engine: str, voice: str, speed: float, redo: bool = False, keep_timing: bool = False) -> list[dict]:
    NARR_DIR.mkdir(parents=True, exist_ok=True)
    prev_frames: dict[str, int] = {}
    tl_path = OUT_DIR / "timeline.json"
    if keep_timing and tl_path.exists():
        old = json.loads(tl_path.read_text(encoding="utf-8"))
        prev_frames = {s["id"]: int(s["frames"]) for s in old.get("shots", [])}

    ext = ".wav" if engine == "kokoro" else ".mp3"
    if engine == "kokoro":
        jobs = []
        for shot in SHOTS:
            out_path = NARR_DIR / f"{shot['id']}{ext}"
            if redo or not out_path.exists() or out_path.stat().st_size < 1000:
                jobs.append((shot["id"], shot["text"], out_path))
        if jobs:
            print(f"[KOKORO] Synthesizing {len(jobs)} takes locally (voice={voice}, speed={speed})...", flush=True)
            _synthesize_kokoro_batch(jobs, voice, speed)
    else:
        for shot in SHOTS:
            out_path = NARR_DIR / f"{shot['id']}{ext}"
            if redo or not out_path.exists() or out_path.stat().st_size < 1000:
                print(f"[EDGE-TTS] {shot['id']} ({voice})...", flush=True)
                subprocess.run(
                    [
                        "uvx",
                        "--from",
                        "edge-tts",
                        "edge-tts",
                        "--voice",
                        voice,
                        "--rate=+2%",
                        "--pitch=+0Hz",
                        "--text",
                        shot["text"],
                        "--write-media",
                        str(out_path),
                    ],
                    check=True,
                )

    timeline = []
    cursor_s = 0.0
    for idx, shot in enumerate(SHOTS):
        audio_path = NARR_DIR / f"{shot['id']}{ext}"
        speech_s = probe_duration(audio_path)
        if shot["id"] in prev_frames:
            frames = prev_frames[shot["id"]]
            dur_s = frames / FPS
            slack = max(0.35, dur_s - speech_s)
            lead_in = min(shot["lead_in_s"], slack * 0.42)
        else:
            raw_dur = max(shot["min_s"], shot["lead_in_s"] + speech_s + shot["tail_s"])
            frames = int(math.ceil(raw_dur * FPS))
            dur_s = frames / FPS
            lead_in = shot["lead_in_s"]
        start_s = cursor_s if idx == 0 else cursor_s - XFADE_S
        speech_start_s = start_s + lead_in
        entry = {
            **shot,
            "narration_file": str(audio_path),
            "speech_s": round(speech_s, 3),
            "duration_s": round(dur_s, 4),
            "frames": frames,
            "timeline_start_s": round(start_s, 4),
            "speech_start_s": round(speech_start_s, 4),
            "timeline_end_s": round(start_s + dur_s, 4),
        }
        timeline.append(entry)
        cursor_s = start_s + dur_s
    return timeline


def midi_to_hz(midi: float) -> float:
    return 440.0 * (2.0 ** ((midi - 69.0) / 12.0))


def one_pole_lowpass(x: np.ndarray, cutoff_hz: float, sr: int) -> np.ndarray:
    n = x.shape[0]
    freqs = np.fft.rfftfreq(n, d=1.0 / sr)
    ratio = freqs / max(cutoff_hz, 20.0)
    h = 1.0 / np.sqrt(1.0 + np.power(ratio, 4.0))
    return np.fft.irfft(np.fft.rfft(x) * h, n=n).astype(np.float32)


def add_stereo_reverb(left: np.ndarray, right: np.ndarray, sr: int, mix: float = 0.34) -> tuple[np.ndarray, np.ndarray]:
    n = left.shape[0]
    wet_l = np.zeros(n, dtype=np.float32)
    wet_r = np.zeros(n, dtype=np.float32)
    taps = [
        (0.037, 0.24, 0.14),
        (0.071, 0.16, 0.23),
        (0.113, 0.20, 0.12),
        (0.179, 0.11, 0.19),
        (0.257, 0.15, 0.10),
        (0.373, 0.09, 0.14),
        (0.521, 0.11, 0.08),
        (0.739, 0.06, 0.09),
        (1.031, 0.07, 0.05),
        (1.427, 0.04, 0.06),
    ]
    for delay_s, gl, gr in taps:
        d = int(delay_s * sr)
        if d < n:
            wet_l[d:] += left[:-d] * gl + right[:-d] * (gr * 0.45)
            wet_r[d:] += right[:-d] * gr + left[:-d] * (gl * 0.45)
    wet_l = one_pole_lowpass(wet_l, 2600.0, sr)
    wet_r = one_pole_lowpass(wet_r, 2600.0, sr)
    return left + wet_l * mix, right + wet_r * mix


def synthesize_music_bed(timeline: list[dict], out_wav: Path) -> None:
    total_s = timeline[-1]["timeline_end_s"] + 1.5
    n = int(math.ceil(total_s * SAMPLE_RATE))
    left = np.zeros(n, dtype=np.float32)
    right = np.zeros(n, dtype=np.float32)

    palettes = {
        "wonder": [[38, 50, 57, 64, 66], [35, 47, 54, 61, 66], [43, 55, 59, 66, 69], [45, 57, 61, 64, 69]],
        "bright": [[38, 50, 54, 57, 64], [43, 55, 59, 62, 66], [45, 57, 61, 64, 69], [38, 50, 57, 62, 66]],
        "ui": [[43, 55, 59, 64, 66], [38, 50, 57, 62, 64], [35, 47, 54, 59, 62], [45, 57, 61, 64, 66]],
        "timelapse": [[38, 50, 57, 64, 66], [42, 54, 57, 61, 64], [43, 55, 59, 62, 66], [35, 47, 54, 57, 62]],
        "night": [[35, 47, 54, 57, 61], [31, 43, 50, 54, 59], [33, 45, 52, 57, 61], [35, 47, 54, 59, 64]],
        "spring": [[38, 50, 54, 61, 64], [43, 55, 59, 64, 69], [45, 57, 62, 64, 69], [38, 50, 57, 61, 66]],
        "autumn": [[33, 45, 52, 55, 60], [29, 41, 48, 52, 57], [31, 43, 50, 55, 59], [33, 45, 52, 57, 60]],
        "storm": [[26, 38, 45, 50, 53], [34, 46, 50, 53, 57], [31, 43, 46, 50, 55], [33, 45, 50, 52, 57]],
        "winter": [[38, 50, 57, 64, 69], [33, 45, 52, 59, 64], [35, 47, 54, 61, 66], [38, 50, 57, 62, 69]],
        "modern": [[43, 55, 59, 66, 69], [45, 57, 61, 64, 69], [35, 47, 54, 61, 64], [38, 50, 57, 64, 66]],
        "world": [[38, 50, 57, 64, 66], [43, 55, 59, 66, 69], [45, 57, 61, 64, 69], [35, 47, 54, 61, 66]],
        "finale": [[43, 55, 59, 66, 71], [45, 57, 61, 64, 69], [38, 50, 57, 62, 66], [38, 50, 57, 64, 66]],
    }

    rng = np.random.default_rng(202604)
    chord_step_s = 6.0

    t_pos = 0.0
    bar_idx = 0
    while t_pos < total_s - 0.5:
        mid = t_pos + chord_step_s * 0.5
        mood = "wonder"
        for s in timeline:
            if s["timeline_start_s"] <= mid <= s["timeline_end_s"]:
                mood = s["mood"]
                break
        chords = palettes.get(mood, palettes["wonder"])
        notes = chords[bar_idx % len(chords)]

        seg_start = max(0, int((t_pos - 1.2) * SAMPLE_RATE))
        seg_end = min(n, int((t_pos + chord_step_s + 1.8) * SAMPLE_RATE))
        if seg_end <= seg_start:
            break
        local_t = np.arange(seg_end - seg_start, dtype=np.float32) / SAMPLE_RATE
        seg_len = local_t[-1]
        env = np.maximum(0.0, np.sin(np.pi * np.clip(local_t / max(seg_len, 0.1), 0.0, 1.0))) ** 1.4

        pad_l = np.zeros_like(local_t)
        pad_r = np.zeros_like(local_t)
        for ni, midi in enumerate(notes):
            f0 = midi_to_hz(midi)
            gain = 0.095 if ni == 0 else (0.055 if ni < 3 else 0.038)
            pan = 0.5 if ni == 0 else (0.28 + 0.44 * ((ni % 3) / 2.0))
            for detune, w in [(-0.0022, 0.42), (0.0, 0.58), (0.0024, 0.42)]:
                ph = 2.0 * np.pi * f0 * (1.0 + detune) * local_t + rng.uniform(0, 2 * np.pi)
                sig = np.sin(ph) + 0.24 * np.sin(2.0 * ph) + 0.07 * np.sin(3.0 * ph)
                pad_l += sig * (gain * w * (1.0 - pan))
                pad_r += sig * (gain * w * pan)

        breath = 0.86 + 0.14 * np.sin(2.0 * np.pi * 0.16 * local_t + bar_idx)
        left[seg_start:seg_end] += pad_l * env * breath
        right[seg_start:seg_end] += pad_r * env * breath

        if mood != "storm":
            arp_notes = [notes[2] + 12, notes[3] + 12, notes[4] + 12, notes[1] + 24]
            for beat in range(3):
                onset_s = t_pos + beat * 2.0 + 0.3
                if onset_s >= total_s - 2.0:
                    continue
                p_start = int(onset_s * SAMPLE_RATE)
                p_len = min(n - p_start, int(3.2 * SAMPLE_RATE))
                if p_len <= 100:
                    continue
                pt = np.arange(p_len, dtype=np.float32) / SAMPLE_RATE
                pf = midi_to_hz(arp_notes[(bar_idx + beat) % len(arp_notes)])
                penv = (1.0 - np.exp(-pt * 35.0)) * np.exp(-pt * 1.45)
                pluck = (np.sin(2.0 * np.pi * pf * pt) + 0.18 * np.sin(4.0 * np.pi * pf * pt)) * penv * 0.034
                pan_p = 0.32 if beat % 2 == 0 else 0.68
                left[p_start : p_start + p_len] += pluck * (1.0 - pan_p)
                right[p_start : p_start + p_len] += pluck * pan_p

        t_pos += chord_step_s
        bar_idx += 1

    for s in timeline:
        s0 = int(s["timeline_start_s"] * SAMPLE_RATE)
        s1 = min(n, int(s["timeline_end_s"] * SAMPLE_RATE))
        if s1 <= s0:
            continue
        length = s1 - s0
        fade = np.minimum(1.0, np.arange(length, dtype=np.float32) / (1.5 * SAMPLE_RATE))
        fade *= np.minimum(1.0, np.arange(length - 1, -1, -1, dtype=np.float32) / (1.5 * SAMPLE_RATE))
        if s["mood"] == "storm":
            rain_l = one_pole_lowpass(rng.standard_normal(length).astype(np.float32), 2200.0, SAMPLE_RATE) * 0.032
            rain_r = one_pole_lowpass(rng.standard_normal(length).astype(np.float32), 2200.0, SAMPLE_RATE) * 0.032
            left[s0:s1] += rain_l * fade
            right[s0:s1] += rain_r * fade
            for cue_s in (7.8, 17.8):
                ts = s0 + int(cue_s * SAMPLE_RATE)
                tl = min(n - ts, int(4.5 * SAMPLE_RATE))
                if tl > 1000:
                    tt = np.arange(tl, dtype=np.float32) / SAMPLE_RATE
                    rumble_env = (1.0 - np.exp(-tt * 6.0)) * np.exp(-tt * 0.95)
                    rumble = one_pole_lowpass(rng.standard_normal(tl).astype(np.float32), 145.0, SAMPLE_RATE)
                    rumble = rumble * rumble_env * 0.34
                    left[ts : ts + tl] += rumble
                    right[ts : ts + tl] += rumble * 0.94
        elif s["mood"] == "winter":
            breeze = one_pole_lowpass(rng.standard_normal(length).astype(np.float32), 700.0, SAMPLE_RATE) * 0.015
            left[s0:s1] += breeze * fade
            right[s0:s1] += breeze * fade

    left = one_pole_lowpass(left, 3400.0, SAMPLE_RATE)
    right = one_pole_lowpass(right, 3400.0, SAMPLE_RATE)
    left, right = add_stereo_reverb(left, right, SAMPLE_RATE, mix=0.38)

    fi = min(n, int(2.5 * SAMPLE_RATE))
    fo = min(n, int(4.5 * SAMPLE_RATE))
    left[:fi] *= np.linspace(0.0, 1.0, fi, dtype=np.float32)
    right[:fi] *= np.linspace(0.0, 1.0, fi, dtype=np.float32)
    left[-fo:] *= np.linspace(1.0, 0.0, fo, dtype=np.float32) ** 1.6
    right[-fo:] *= np.linspace(1.0, 0.0, fo, dtype=np.float32) ** 1.6

    peak = max(float(np.max(np.abs(left))), float(np.max(np.abs(right))), 1e-6)
    scale = 0.24 / peak
    stereo = np.stack([left * scale, right * scale], axis=1)
    pcm = np.clip(stereo * 32767.0, -32768, 32767).astype(np.int16)

    out_wav.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(out_wav), "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        wf.writeframes(pcm.tobytes())
    print(f"[MUSIC] Wrote {out_wav} ({total_s:.1f}s)", flush=True)


def build_master_audio(timeline: list[dict], music_wav: Path, narr_wav: Path, master_m4a: Path) -> None:
    total_s = timeline[-1]["timeline_end_s"]
    inputs = ["-f", "lavfi", "-t", f"{total_s:.3f}", "-i", f"anullsrc=r={SAMPLE_RATE}:cl=stereo"]
    filters = []
    mix_labels = ["[0:a]"]
    for i, entry in enumerate(timeline, start=1):
        inputs += ["-i", entry["narration_file"]]
        delay_ms = int(round(entry["speech_start_s"] * 1000.0))
        filters.append(
            f"[{i}:a]aresample={SAMPLE_RATE},aformat=channel_layouts=stereo,"
            f"highpass=f=70,equalizer=f=2800:t=q:w=1.2:g=1.2,"
            f"adelay={delay_ms}|{delay_ms}[v{i}]"
        )
        mix_labels.append(f"[v{i}]")

    filters.append(
        f"{''.join(mix_labels)}amix=inputs={len(mix_labels)}:duration=first:normalize=0,"
        f"alimiter=limit=0.92[narr]"
    )
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "warning",
            *inputs,
            "-filter_complex",
            ";".join(filters),
            "-map",
            "[narr]",
            "-c:a",
            "pcm_s16le",
            str(narr_wav),
        ],
        check=True,
    )
    print(f"[VOICE] Wrote {narr_wav}", flush=True)

    mix_filter = (
        f"[0:a]asplit=2[voice_mix][voice_sc];"
        f"[1:a]atrim=0:{total_s:.3f},volume=0.88[music_in];"
        f"[music_in][voice_sc]sidechaincompress=threshold=0.018:ratio=4.5:attack=140:release=650:makeup=1[music_duck];"
        f"[voice_mix][music_duck]amix=inputs=2:duration=first:normalize=0,"
        f"loudnorm=I=-16:TP=-1.5:LRA=11[out]"
    )
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-v",
            "warning",
            "-i",
            str(narr_wav),
            "-i",
            str(music_wav),
            "-filter_complex",
            mix_filter,
            "-map",
            "[out]",
            "-c:a",
            "aac",
            "-b:a",
            "192k",
            "-ar",
            str(SAMPLE_RATE),
            str(master_m4a),
        ],
        check=True,
    )
    dur = probe_duration(master_m4a)
    print(f"[MASTER AUDIO] Wrote {master_m4a} ({dur:.2f}s / {dur / 60.0:.2f} min)", flush=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--engine", choices=["kokoro", "edge"], default=DEFAULT_ENGINE)
    ap.add_argument("--voice", default="")
    ap.add_argument("--speed", type=float, default=KOKORO_SPEED)
    ap.add_argument("--redo-tts", action="store_true")
    ap.add_argument("--keep-timing", action="store_true")
    args = ap.parse_args()

    voice = args.voice or (KOKORO_VOICE if args.engine == "kokoro" else EDGE_VOICE)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    AUDIO_DIR.mkdir(parents=True, exist_ok=True)

    timeline = generate_narration(args.engine, voice, args.speed, redo=args.redo_tts, keep_timing=args.keep_timing)
    total_s = timeline[-1]["timeline_end_s"]
    total_frames = sum(s["frames"] for s in timeline)
    meta = {
        "fps": FPS,
        "width": 1920,
        "height": 1080,
        "xfade_s": XFADE_S,
        "engine": args.engine,
        "voice": voice,
        "total_duration_s": round(total_s, 3),
        "total_shot_frames": total_frames,
        "shots": timeline,
    }
    tl_path = OUT_DIR / "timeline.json"
    tl_path.write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print(
        f"[TIMELINE] {len(timeline)} shots, final duration = {total_s:.2f}s ({total_s / 60.0:.2f} min), "
        f"total raw frames = {total_frames}",
        flush=True,
    )

    music_wav = AUDIO_DIR / "music_bed.wav"
    narr_wav = AUDIO_DIR / "narration_master.wav"
    master_m4a = AUDIO_DIR / "master_audio.m4a"
    synthesize_music_bed(timeline, music_wav)
    build_master_audio(timeline, music_wav, narr_wav, master_m4a)
    return 0


if __name__ == "__main__":
    sys.exit(main())
