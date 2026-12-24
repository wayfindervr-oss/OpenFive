"""Train data parsers on synthetic files (no game data)."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from gta5 import trains  # noqa: E402

TRACKS = """<?xml version = "1.0" encoding = "UTF-8"?>
<!-- comment -->
<train_tracks version = "1">
	<train_track
		filename="common:/data/levels/gta5/trains1.dat"
		trainConfigName="freight_group"
		isPingPongTrack="false"
		stopsAtStations="true"
		speed="15"
		brakingDist="20"/>
	<train_track filename="common:/data/levels/gta5/trains2.dat" trainConfigName="metro_group"
		isPingPongTrack="true" stopsAtStations="false" speed="8" brakingDist="10"/>
</train_tracks>"""

DAT = "3\r\n0 0 10 0 \r\n3 4 10 4 \r\n3 4 22 1 \r\n"

CONFIGS = """<?xml version = "1.0" encoding = "UTF-8"?>
<!--Vertical offset is now set per carriage -->
<train_configs version = "1">
	<train_config name = "freight_config0" populate_train_dist = "40.0" no_random_spawn = "true" carriage_gap = "0.1">
		<carriage model_name = "freight" max_peds_per_carriage = "0" flip_model_dir = "false"
			do_interior_lights = "true" carriage_vert_offset = "1.65" repeat_count = "1" />
		<carriage model_name = "freightcar" max_peds_per_carriage = "0" flip_model_dir = "true"
			do_interior_lights = "true" carriage_vert_offset = "0.70" repeat_count = "2" />
	</train_config>
	<train_config_group name = "freight_group">
		<train_config_ref name = "freight_config0" />
	</train_config_group>
</train_configs>"""


def test_tracks_xml():
    t = trains.parse_tracks_xml(TRACKS)
    assert [x.filename for x in t] == ["trains1.dat", "trains2.dat"]
    assert t[0].config_group == "freight_group" and t[0].stops_at_stations and not t[0].ping_pong
    assert t[1].ping_pong and t[1].speed == 8.0 and t[0].braking_dist == 20.0


def test_track_dat():
    pts = trains.parse_track_dat(DAT)
    assert pts == [(0.0, 0.0, 10.0, 0), (3.0, 4.0, 10.0, 4), (3.0, 4.0, 22.0, 1)]
    tr = trains.Track(0, "x", "g", False, False, 8.0, 10.0, pts)
    assert abs(tr.length - 17.0) < 1e-9


def test_trains_xml():
    configs, groups = trains.parse_trains_xml(CONFIGS)
    c = configs["freight_config0"]
    assert c.carriage_gap == 0.1 and c.populate_dist == 40.0 and c.no_random_spawn
    assert [(k.model, k.repeat, k.flip) for k in c.carriages] == [("freight", 1, False), ("freightcar", 2, True)]
    assert c.carriages[0].vert_offset == 1.65
    assert groups == {"freight_group": ["freight_config0"]}
