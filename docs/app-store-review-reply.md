Hello App Review Team,

Thank you for reviewing Planet Render 360. Here is the requested information:

1. Screen Recording (Physical Device)
YouTube link (starts at app launch, shows typical user flow):
[INSERT YOUTUBE URL]
- Accounts/login/deletion: N/A (no accounts or sign-in).
- UGC: N/A (no user-generated content or chat).
- Paid content/IAP: N/A (free app, no paywall).

2. Purpose and Target Audience
Planet Render 360 lets users pick any point on Earth (map tap, search, or coordinates) and builds an interactive 360° 3D view on-device from real terrain, satellite imagery, buildings, roads, climate, and weather. Unlike flat or city-only maps, it renders true-scale 3D views worldwide with accurate sun position, weather, walk/drone modes, horizon labels, landmark info, offline caching, and photo/360° export.
Target audience: General audience (travelers, hikers, geography/architecture fans, educators). Not directed at children.

3. Setup and Access Instructions
No account, credentials, or sample files required.
1) Launch the app and complete/skip onboarding.
2) On the map screen, tap a Featured place or capital city (bundled OSM snapshots), tap anywhere on the map, or search a place/coordinates (e.g., Paris, Interlaken, 60.1699, 24.9384).
3) Wait briefly for loading and scene build.
4) In the 360° view, drag to look and pinch to zoom. Controls include walk/drone mode, time/date/season, time-lapse, horizon labels, mini-map, nearby landmarks (Wikipedia), and photo/360° export. History holds recents/favourites; Settings covers quality, theme, units, storage, Privacy, and About/Licences.

4. External Services, Tools, and Platforms
No developer backend, analytics, ads, or payments. Built with Godot 4.7.2 (MIT). HTTPS requests go directly to public services:
- Maps/Search: tile.openstreetmap.org, tiles.openfreemap.org, nominatim.openstreetmap.org (submit only, no autocomplete).
- Buildings/Roads/POIs: overpass-api.de, z.overpass-api.de, overpass.private.coffee, postpass.geofabrik.de, api.openstreetmap.org.
- Elevation: AWS Terrain Tiles (s3.amazonaws.com) + regional DTMs below.
- Imagery: Esri World Imagery (server.arcgisonline.com); fallbacks: tiles.maps.eox.at, gibs.earthdata.nasa.gov.
- Land Cover/Canopy: esa-worldcover.s3.eu-central-1.amazonaws.com, dataforgood-fb-data.s3.amazonaws.com.
- Climate/Weather: os.zhdk.cloud.switch.ch (CHELSA), api.open-meteo.com, archive-api.open-meteo.com.
- Landmarks: wikipedia.org, commons.wikimedia.org.
- Config: planet-render-360.pages.dev (static config.json for endpoint URLs).

5. Regional Differences
Core features are identical worldwide. Only data resolution varies where open government data exists: higher-res DTMs in Finland (Helsinki), France (IGN), Netherlands (AHN), Switzerland (swisstopo), Sweden (Lantmäteriet/Mapterhorn), and Japan (GSI), plus municipal building/street/tree/orthophoto layers in Helsinki, Espoo, and Turku. Elsewhere, global sources are used.

6. Regulated Industry & Third-Party Material
Not in a regulated industry. All third-party data/assets follow open licenses or service terms, credited in Settings → Data sources and About:
- OSM/Nominatim/OpenFreeMap: ODbL 1.0 / OpenMapTiles.
- GeoNames, CHELSA, Open-Meteo, ESA WorldCover, Meta/WRI Canopy, Finnish city data: CC BY 4.0.
- IGN: Licence Ouverte 2.0; AHN/Lantmäteriet/Poly Haven: CC0; swisstopo/GSI/NASA GIBS: open gov/public domain.
- Wikipedia: CC BY-SA 4.0; Commons photos credited per item.
- Esri World Imagery & EOX Sentinel-2: free noncommercial use with attribution.
- Fonts/Icons: Instrument Sans, IBM Plex Mono (OFL 1.1); Lucide (ISC/MIT).

7. In-App Purchases
None. The app is free with no IAP or subscriptions.

Best regards,
Petri Tuononen
