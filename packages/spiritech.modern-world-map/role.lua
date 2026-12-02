-- This package serves two roles: the world map (prk.planet-map) and the local map
-- (prk.playfield-map). The same scripts run in each instance, so this decides which half
-- applies: only the world map gets the planet-map adapter, so reading a planet-map point
-- succeeds there and raises (caught here) in the local map.
MAP_ROLE = (type(game.planet_map) == "table" and pcall(game.planet_map.point, "character")) and "world" or "local"

-- Shared storage keys (the package store is common to both instances):
--   "waypoint_request" = "<ui.time() ms>|<playfield>|<x>|<z>": written by the world map, applied once by
--   the local map (which remembers the last one in "waypoint_applied").
WAYPOINT_REQUEST, WAYPOINT_APPLIED = "waypoint_request", "waypoint_applied"
