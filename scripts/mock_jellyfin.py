#!/usr/bin/env python3
"""Mock Jellyfin server for Finlet (Movie Time) UI tests and the rental store.

Run:
    python3 scripts/mock_jellyfin.py [--port 8096] [--host 0.0.0.0]

Point the app at it:
    UI tests launch the app with `--mt-demo-server=<url>` (RootView seeds a
    ready session: server id "demo-server", token "demo-token", kid profile
    "demo-kid"/Maya — or "demo-parent"/Alex with --mt-demo-grownup). The test
    schemes read the URL from TEST_RUNNER_MT_MOCK_URL, e.g.:

        TEST_RUNNER_MT_MOCK_URL=http://127.0.0.1:8096 xcodebuild test ...

    MockPlaybackUITests and PhoneDownloadsUITests skip unless that variable
    is set.

What it serves (Python 3 standard library only — no pip deps):
  * Auth & users: /System/Info/Public, /Users/Public, /Users,
    /Users/AuthenticateByName, QuickConnect (Enabled/Initiate/Connect +
    /Users/AuthenticateWithQuickConnect).
  * Library: /Users/{uid}/Views (Movies + Shows), /Items (ParentId,
    IncludeItemTypes, searchTerm, Genres, Tags, Ids, SortBy, SortOrder,
    StartIndex, Limit, Filters=IsFavorite/IsResumable, IsFavorite=true,
    PersonIds, StudioIds; IncludeItemTypes=Person searches PEOPLE by name;
    unknown params ignored), /Items/Filters2 (genre/
    tag facets in the Jellyfin 12.4 shape: Genres are {Name, Id}) and the
    legacy /Items/Filters (plain strings), /Users/{uid}/Items/{id} (full dto
    with Chapters/Trickplay/People/Studios/RemoteTrailers/LocalTrailerCount),
    /Items/{id}/LocalTrailers (bare array), /Users/{uid}/Items/Resume,
    GET|POST /UserItems/{id}/UserData (Home shelf block, near the end),
    /Users/{uid}/Items/Latest (bare array), /Shows/NextUp,
    /Shows/{id}/Episodes, /Items/{id}/Similar, /Items/{id}/SpecialFeatures,
    /Items/{id}/ThemeMedia.
  * Catalog: 30 deterministic movies across 9 genres (Action, Comedy,
    Horror, Sci-Fi, Animation, Family, Drama, Documentary, Adventure) with a
    ratings spread (mostly G/PG, six PG-13, two R, two unrated, one with no
    Primary image at all — "Backyard Volcano Lab"), plus two kid series with
    playable episodes. As on the real server, Junior Rangers' episodes carry
    NO rating of their own (the series is TV-Y7): the kid gate must judge
    them by the series. Movies and series carry taglines, community
    and critic scores and a Logo image; episodes carry ParentLogo*/
    ParentBackdrop* pointing at their series. Episode 1 of "Sunny Harbor" (ep-101) and one movie
    (movie-003) are seeded as in-progress so Keep Watching/Resume have rows.
    ep-101's position is 3s — below the player's 5s resume floor — so
    playback starts at 0 and crosses the 1s–9s intro segment (the
    skip-intro pill tests depend on this).
  * Playback: POST /Items/{id}/PlaybackInfo (direct-play mp4 source with an
    embedded text subtitle, an external SRT "English (SRT)" and a PGS
    "English (PGS)" stream), GET /Videos/{id}/stream[.ext] with HTTP Range
    support, /MediaSegments/{id} (episodes: Intro 1s–9s, Outro 126s–177s;
    like Jellyfin 12.4 it answers 400 when includeSegmentTypes arrives as
    one comma-joined value — the client must repeat the key),
    /Videos/{id}/Trickplay/{width}/{index}.jpg tile sheets, playback report
    sinks (/Sessions/Playing[/Progress|/Stopped]) that update resume state.
  * Downloads: GET /Items/{id}/Download — THROTTLED on purpose (~35s for the
    whole file, chunked) so PhoneDownloadsUITests can watch a live "Saving
    now" percentage move.
  * Test reset: POST /Mock/Reset restores the seeded state (block near the
    end); UI tests call it in setUp.
  * State toggles: /Users/{uid}/FavoriteItems/{id} and
    /Users/{uid}/PlayedItems/{id} (POST/DELETE), /DisplayPreferences/
    usersettings (GET/POST, in-memory CustomPrefs).
  * Images: /Items/{id}/Images/{kind} and /Users/{id}/Images/Primary —
    solid-color PNGs generated in-memory (zlib/struct), one deterministic
    color per item id, honoring fillWidth/width/maxWidth. Posters are 2:3,
    episode primaries and Backdrop/Thumb are 16:9.

The demo video is a real 180-second H.264 MP4 (320x180, static color, silent
AAC) generated once with ffmpeg and embedded below as base64 — AVPlayer
plays it for real, so playhead-driven UI (skip pills, scrubbing, Up Next)
works. Trickplay tile sheets are PNG bytes served under a .jpg path; the
client decodes via UIImage(data:), which sniffs content, so this is fine.

Known limitations (documented contract gaps):
  * No real HLS. When the client re-requests PlaybackInfo with a subtitle
    stream selected (EnableDirectPlay=false), the mock answers with a
    directStream-classified source whose TranscodingUrl is just the
    progressive MP4 — playback keeps working and the picker updates, but the
    chosen subtitle is never actually rendered/burned in.
  * /Audio/{id}/universal (theme songs) answers 404 — ThemeMedia is empty.
  * Authentication is permissive: Maya signs in with any password, Alex with
    any NON-empty password. Tokens are never validated.
"""

import argparse
import base64
import hashlib
import io
import json
import re
import struct
import threading
import time
import zlib
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

TICKS_PER_SECOND = 10_000_000
SERVER_ID = "demo-server"
SERVER_NAME = "Finlet Mock Server"
TOKEN = "demo-token"
EPISODE_RUNTIME_SECONDS = 180
DOWNLOAD_THROTTLE_SECONDS = 35.0
DOWNLOAD_CHUNK_INTERVAL = 0.25

# A known-valid blurhash (decodes to a soft gradient) reused for every item
# that has art — the client only needs SOME decodable placeholder.
BLURHASH = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"

# ---------------------------------------------------------------------------
# Catalog — fully deterministic. IDs, order, and art colors never change.
# ---------------------------------------------------------------------------

# (num, name, year, genres, rating|None, runtime_minutes, has_art, tags)
_MOVIE_ROWS = [
    (1, "Rocket Pups", 2021, ["Animation", "Family"], "G", 78, True, ["Sing-along"]),
    (2, "The Great Garden Caper", 2019, ["Comedy", "Family"], "G", 84, True, ["Movie night"]),
    (3, "Starlight Lullaby", 2020, ["Animation", "Family"], "G", 71, True, []),
    (4, "Puddle Jumpers", 2018, ["Comedy", "Family"], "G", 75, True, []),
    (5, "The Littlest Lighthouse", 2022, ["Drama", "Family"], "G", 82, True, []),
    (6, "Snail Mail", 2023, ["Animation", "Comedy"], "G", 69, True, ["Sing-along"]),
    (7, "A Day at the Dino Museum", 2021, ["Documentary", "Family"], "G", 58, True, []),
    (8, "The Kindness Machine", 2024, ["Sci-Fi", "Family"], "G", 88, True, []),
    (9, "Captain Starbeam", 2022, ["Action", "Sci-Fi"], "PG", 95, True, []),
    (10, "The Map of Whispering Woods", 2020, ["Adventure", "Family"], "PG", 92, True, ["Movie night"]),
    (11, "Robot Roundup", 2019, ["Action", "Comedy"], "PG", 90, True, []),
    (12, "The Secret Recipe Club", 2021, ["Comedy", "Drama"], "PG", 87, True, []),
    (13, "Moonbase Bakery", 2023, ["Sci-Fi", "Comedy"], "PG", 81, True, []),
    (14, "Thunder Paws", 2018, ["Action", "Family"], "PG", 86, True, ["Movie night"]),
    (15, "The Paper Kingdom", 2022, ["Animation", "Adventure"], "PG", 94, True, []),
    (16, "Wind Chasers", 2024, ["Documentary", "Adventure"], "PG", 66, True, []),
    (17, "The Clockmaker's Apprentice", 2017, ["Drama", "Family"], "PG", 99, True, []),
    (18, "Galaxy Grange", 2025, ["Sci-Fi", "Animation"], "PG", 89, True, ["Sing-along"]),
    (19, "Midnight Motocross", 2021, ["Action"], "PG-13", 104, True, []),
    (20, "The Last Trolley", 2019, ["Drama"], "PG-13", 112, True, []),
    (21, "Static", 2023, ["Horror", "Sci-Fi"], "PG-13", 96, True, []),
    (22, "Cliffhangers", 2022, ["Action", "Adventure"], "PG-13", 108, True, []),
    (23, "The Comedy of Errors Tour", 2020, ["Comedy"], "PG-13", 101, True, []),
    (24, "Deep Signal", 2024, ["Sci-Fi", "Horror"], "PG-13", 109, True, []),
    (25, "The Hollow Orchard", 2022, ["Horror"], "R", 98, True, []),
    (26, "Iron Ledger", 2023, ["Action", "Drama"], "R", 121, True, []),
    (27, "Fieldnotes", 2021, ["Documentary"], None, 74, True, []),
    (28, "The Marble Season", 2018, ["Drama"], None, 93, True, []),
    (29, "Backyard Volcano Lab", 2020, ["Documentary", "Family"], "G", 61, False, []),  # art-less
    (30, "The Snowdrift Express", 2024, ["Adventure", "Animation", "Family"], "PG", 90, True, ["Movie night"]),
]

MOVIES = []
for _num, _name, _year, _genres, _rating, _minutes, _has_art, _tags in _MOVIE_ROWS:
    MOVIES.append({
        "id": "movie-%03d" % _num,
        "name": _name,
        "type": "Movie",
        "overview": "%s (%d) — a mock catalog movie served by scripts/mock_jellyfin.py." % (_name, _year),
        "genres": _genres,
        "tags": _tags,
        "rating": _rating,
        "runtime_ticks": _minutes * 60 * TICKS_PER_SECOND,
        "year": _year,
        "has_art": _has_art,
        "added": _num,  # DateCreated ordinal: higher = newer
    })

SERIES = [
    {
        "id": "series-1",
        "name": "Sunny Harbor",
        "type": "Series",
        "overview": "Gentle harbor-town adventures with Captain Sunny and her crew.",
        "genres": ["Animation", "Family"],
        "tags": [],
        "rating": "TV-Y",
        "runtime_ticks": EPISODE_RUNTIME_SECONDS * TICKS_PER_SECOND,
        "year": 2022,
        "has_art": True,
        "added": 40,
        "child_count": 1,
        "recursive_count": 4,
        "episodes": ["Tide Pool Treasure", "The Lighthouse Picnic", "Gull Trouble", "The Big Regatta"],
    },
    {
        "id": "series-2",
        "name": "Junior Rangers",
        "type": "Series",
        "overview": "Three young rangers learn the ropes of Big Pine Park.",
        "genres": ["Adventure", "Family"],
        "tags": [],
        "rating": "TV-Y7",
        "runtime_ticks": EPISODE_RUNTIME_SECONDS * TICKS_PER_SECOND,
        "year": 2023,
        "has_art": True,
        "added": 41,
        "child_count": 1,
        "recursive_count": 3,
        "episodes": ["Trail Markers", "The Lost Compass", "Campfire Stories"],
        # Like most kids' episodes on the real server: no rating of their own.
        "episodes_unrated": True,
    },
]

EPISODES = []
for _s_index, _series in enumerate(SERIES, start=1):
    for _e_index, _ep_name in enumerate(_series["episodes"], start=1):
        EPISODES.append({
            "id": "ep-%d%02d" % (_s_index, _e_index),
            "name": _ep_name,
            "type": "Episode",
            "overview": "Episode %d of %s." % (_e_index, _series["name"]),
            "genres": _series["genres"],
            "tags": [],
            "rating": None if _series.get("episodes_unrated") else _series["rating"],
            "runtime_ticks": EPISODE_RUNTIME_SECONDS * TICKS_PER_SECOND,
            "year": _series["year"],
            "has_art": True,
            "added": 50 + _s_index * 10 + _e_index,
            "series_id": _series["id"],
            "series_name": _series["name"],
            "season_id": "season-%d" % _s_index,
            "index_number": _e_index,
            "parent_index_number": 1,
        })

ITEMS = {i["id"]: i for i in MOVIES + SERIES + EPISODES}

VIEWS = [
    {"id": "lib-movies", "name": "Movies", "collection_type": "movies"},
    {"id": "lib-shows", "name": "Shows", "collection_type": "tvshows"},
]

STUDIOS = [
    {"Name": "Harbor Lights Animation", "Id": "studio-harbor"},
    {"Name": "Big Pine Pictures", "Id": "studio-pine"},
]


def studios_of(item):
    """Deterministic studio per title (series-1 and odd movies: Harbor)."""
    if item["type"] == "Episode":
        return []
    num = int(re.sub(r"\D", "", item["id"]) or 0)
    return [STUDIOS[0] if num % 2 else STUDIOS[1]]


# Titles with one trailer stored next to the media (LocalTrailers).
LOCAL_TRAILERS = {"movie-001": {
    "id": "trailer-movie-001", "name": "Rocket Pups — Trailer", "type": "Trailer",
    "overview": "Trailer.", "genres": [], "tags": [], "rating": None,
    "runtime_ticks": 90 * TICKS_PER_SECOND, "year": 2021, "has_art": True,
}}

PEOPLE = [
    {"Id": "person-milo", "Name": "Milo Finch", "Role": "Captain Sunny", "Type": "Actor",
     "PrimaryImageTag": "art-person-milo"},
    {"Id": "person-ada", "Name": "Ada Reyes", "Role": "Director", "Type": "Director",
     "PrimaryImageTag": "art-person-ada"},
]

USERS = [
    {"Id": "demo-kid", "Name": "Maya", "HasPassword": False,
     "PrimaryImageTag": "art-user-demo-kid",
     "Policy": {"IsAdministrator": False}},
    {"Id": "demo-parent", "Name": "Alex", "HasPassword": True,
     "PrimaryImageTag": "art-user-demo-parent",
     "Policy": {"IsAdministrator": True}},
]

# ---------------------------------------------------------------------------
# Mutable state (favorites / played / resume positions / prefs / QuickConnect)
# ---------------------------------------------------------------------------

_STATE_LOCK = threading.Lock()
STATE = {
    "favorites": set(),
    "played": set(),
    # item id -> (position_ticks, iso last-played date)
    "positions": {
        "ep-101": (3 * TICKS_PER_SECOND, "2026-08-01T20:00:00.0000000Z"),
        "movie-003": (int(0.4 * 71 * 60) * TICKS_PER_SECOND, "2026-07-30T19:30:00.0000000Z"),
    },
    "display_prefs": {},
    "qc_polls": {},  # secret -> poll count
}

QC_SECRET = "demo-qc-secret"
QC_CODE = "314159"


def user_data(item_id):
    with _STATE_LOCK:
        pos, last = STATE["positions"].get(item_id, (0, None))
        played = item_id in STATE["played"]
        favorite = item_id in STATE["favorites"]
    data = {
        "PlaybackPositionTicks": pos,
        "Played": played,
        "IsFavorite": favorite,
    }
    runtime = ITEMS.get(item_id, {}).get("runtime_ticks") or 0
    if pos and runtime:
        data["PlayedPercentage"] = round(100.0 * pos / runtime, 2)
    if last:
        data["LastPlayedDate"] = last
    return data


# ---------------------------------------------------------------------------
# DTO builders (field casing MUST match JellyfinModels.swift)
# ---------------------------------------------------------------------------

def trickplay_manifest():
    return {
        "Width": 320, "Height": 180,
        "TileWidth": 4, "TileHeight": 4,
        "ThumbnailCount": 18,     # 180s @ 10s interval
        "Interval": 10000,        # ms between thumbnails
        "Bandwidth": 100000,
    }


def item_dto(item, full=False):
    dto = {
        "Id": item["id"],
        "Name": item["name"],
        "Type": item["type"],
        "Overview": item["overview"],
        "Genres": item["genres"],
        "Tags": item["tags"],
        "RunTimeTicks": item["runtime_ticks"],
        "ProductionYear": item["year"],
        "UserData": user_data(item["id"]),
    }
    if "added" in item:
        # DateCreated in Jellyfin's .NET ISO-8601 flavor; the "added"
        # ordinal maps to one day each so ordering is unambiguous.
        dto["DateCreated"] = "2025-%02d-%02dT12:00:00.0000000Z" % (
            1 + item["added"] // 28, 1 + item["added"] % 28)
    if item.get("rating"):
        dto["OfficialRating"] = item["rating"]
    if item["type"] in ("Movie", "Series"):
        num = int(re.sub(r"\D", "", item["id"]) or 0)
        dto["Taglines"] = ["%s: the mock tagline." % item["name"]]
        dto["CommunityRating"] = round(5.0 + (num % 50) / 10.0, 1)
        dto["CriticRating"] = 40 + (num * 7) % 60
    if item["has_art"]:
        tag = "art-" + item["id"]
        dto["ImageTags"] = {"Primary": tag}
        if item["type"] in ("Movie", "Series"):
            dto["ImageTags"]["Logo"] = "logo-" + item["id"]
        dto["BackdropImageTags"] = ["backdrop-" + item["id"]]
        dto["ImageBlurHashes"] = {
            "Primary": {tag: BLURHASH},
            "Backdrop": {"backdrop-" + item["id"]: BLURHASH},
        }
    if item["type"] == "Episode":
        dto["SeriesId"] = item["series_id"]
        dto["SeriesName"] = item["series_name"]
        dto["SeasonId"] = item["season_id"]
        dto["IndexNumber"] = item["index_number"]
        dto["ParentIndexNumber"] = item["parent_index_number"]
        dto["ParentLogoItemId"] = item["series_id"]
        dto["ParentLogoImageTag"] = "logo-" + item["series_id"]
        dto["ParentBackdropItemId"] = item["series_id"]
        dto["ParentBackdropImageTags"] = ["backdrop-" + item["series_id"]]
        dto["PrimaryImageAspectRatio"] = 1.7777777777777777
    else:
        dto["PrimaryImageAspectRatio"] = 0.6666666666666666
    if item["type"] == "Series":
        dto["ChildCount"] = item["child_count"]
        dto["RecursiveItemCount"] = item["recursive_count"]
    if full and item["type"] in ("Movie", "Episode"):
        dto["Chapters"] = [
            {"Name": "Opening", "StartPositionTicks": 0, "ImageIndex": 0},
            {"Name": "Middle", "StartPositionTicks": 60 * TICKS_PER_SECOND, "ImageIndex": 1},
            {"Name": "Finale", "StartPositionTicks": 120 * TICKS_PER_SECOND, "ImageIndex": 2},
        ]
        dto["Trickplay"] = {"ms-" + item["id"]: {"320": trickplay_manifest()}}
        dto["People"] = PEOPLE
    if full and item["type"] in ("Movie", "Series", "Episode"):
        dto["Studios"] = studios_of(item)
        dto["RemoteTrailers"] = [] if item["type"] == "Episode" else [
            {"Url": "https://www.youtube.com/watch?v=mock-%s" % item["id"], "Name": "Trailer"}]
        dto["LocalTrailerCount"] = 1 if item["id"] in LOCAL_TRAILERS else 0
    return dto


def view_dto(view):
    return {
        "Id": view["id"],
        "Name": view["name"],
        "Type": "CollectionFolder",
        "CollectionType": view["collection_type"],
        "ImageTags": {"Primary": "art-" + view["id"]},
        "UserData": {"PlaybackPositionTicks": 0, "Played": False, "IsFavorite": False},
    }


def items_result(dtos, total=None):
    return {"Items": dtos, "TotalRecordCount": total if total is not None else len(dtos), "StartIndex": 0}


# Titles stored as several files merged into one item (a 2D and a 3D cut, as
# on the real server). movie-013 "Moonbase Bakery" has both. The primary
# version's source id is "ms-<item>"; the alternate's is "alt-<item>" and is
# valid wherever the real server accepts a version's own id (MediaSourceId,
# Items/<id>/Download).
MULTI_VERSION = {"movie-013": [("ms-", "2D"), ("alt-", "3D")]}


def media_sources(item_id, requested=None):
    """Every source for the item; just the requested one when one is named."""
    versions = MULTI_VERSION.get(item_id)
    if not versions:
        return [media_source(item_id)]
    sources = []
    for prefix, name in versions:
        source = media_source(item_id)
        source["Id"] = prefix + item_id
        source["Name"] = name
        if prefix == "alt-":
            source["Size"] = len(video_bytes()) - 1024  # told apart by size
        sources.append(source)
    if requested:
        chosen = [x for x in sources if x["Id"] == requested]
        if chosen:
            return chosen
    return sources


def media_source(item_id):
    return {
        "Id": "ms-" + item_id,
        "Container": "mp4",
        "Size": len(video_bytes()),
        "SupportsDirectPlay": True,
        "SupportsDirectStream": True,
        "SupportsTranscoding": True,
        "MediaStreams": [
            {"Type": "Video", "Codec": "h264", "Index": 0, "DisplayTitle": "180p H264",
             "Width": 320, "Height": 180, "IsDefault": True},
            {"Type": "Audio", "Codec": "aac", "Index": 1, "Language": "eng",
             "DisplayTitle": "English (Stereo)", "Channels": 2, "IsDefault": True},
            {"Type": "Subtitle", "Codec": "subrip", "Index": 2, "Language": "eng",
             "DisplayTitle": "English (Embedded)", "IsExternal": False, "IsDefault": False},
            {"Type": "Subtitle", "Codec": "subrip", "Index": 3, "Language": "eng",
             "DisplayTitle": "English (SRT)", "IsExternal": True, "IsDefault": False},
            {"Type": "Subtitle", "Codec": "pgssub", "Index": 4, "Language": "eng",
             "DisplayTitle": "English (PGS)", "IsExternal": False, "IsDefault": False},
        ],
    }


# ---------------------------------------------------------------------------
# /Items query engine
# ---------------------------------------------------------------------------

def _q(qs, name, default=None):
    """Case-insensitive single query value."""
    lname = name.lower()
    for key, values in qs.items():
        if key.lower() == lname and values:
            return values[0]
    return default


def episodes_of(series_id):
    return sorted(
        (e for e in EPISODES if e["series_id"] == series_id),
        key=lambda e: e["index_number"],
    )


def run_items_query(qs):
    ids = _q(qs, "Ids")
    if ids:
        wanted = [i.strip() for i in ids.split(",") if i.strip()]
        pool = [ITEMS[i] for i in wanted if i in ITEMS]
        return pool, len(pool)

    parent = _q(qs, "ParentId")
    if parent == "lib-movies":
        pool = list(MOVIES)
    elif parent == "lib-shows":
        pool = list(SERIES)
    elif parent in ITEMS and ITEMS[parent]["type"] == "Series":
        pool = episodes_of(parent)
    elif parent:
        pool = []
    else:
        pool = MOVIES + SERIES + EPISODES

    types = _q(qs, "IncludeItemTypes")
    if types:
        allowed = {t.strip() for t in types.split(",") if t.strip()}
        pool = [i for i in pool if i["type"] in allowed]

    term = _q(qs, "searchTerm")
    if term:
        needle = term.lower()
        pool = [i for i in pool if needle in i["name"].lower()]

    genres = _q(qs, "Genres")
    if genres:
        wanted_genres = {g for g in genres.split("|") if g}
        pool = [i for i in pool if wanted_genres & set(i["genres"])]

    tags = _q(qs, "Tags")
    if tags:
        wanted_tags = {t for t in tags.split("|") if t}
        pool = [i for i in pool if wanted_tags & set(i["tags"])]

    if (_q(qs, "IsFavorite") or "").lower() == "true":
        with _STATE_LOCK:
            favs = set(STATE["favorites"])
        pool = [i for i in pool if i["id"] in favs]

    person_ids = _q(qs, "PersonIds")
    if person_ids:
        # Every PEOPLE entry is credited on every movie and episode.
        wanted_people = {p.strip() for p in person_ids.split(",") if p.strip()}
        known = {p["Id"] for p in PEOPLE}
        pool = [i for i in pool if wanted_people & known and i["type"] in ("Movie", "Episode")]

    studio_ids = _q(qs, "StudioIds")
    if studio_ids:
        wanted_studios = {x.strip() for x in studio_ids.split(",") if x.strip()}
        pool = [i for i in pool if wanted_studios & {st["Id"] for st in studios_of(i)}]

    filters = _q(qs, "Filters")
    if filters:
        active = {f.strip() for f in filters.split(",")}
        with _STATE_LOCK:
            favs = set(STATE["favorites"])
            resumable = {k for k, (p, _) in STATE["positions"].items() if p > 0}
        if "IsFavorite" in active:
            pool = [i for i in pool if i["id"] in favs]
        if "IsResumable" in active:
            pool = [i for i in pool if i["id"] in resumable]

    sort_by = (_q(qs, "SortBy") or "SortName").split(",")[0]
    if sort_by == "ProductionYear":
        pool.sort(key=lambda i: (i["year"], i["name"].lower()))
    elif sort_by == "DateCreated":
        pool.sort(key=lambda i: i["added"])
    elif sort_by == "IndexNumber":
        pool.sort(key=lambda i: i.get("index_number", 0))
    elif sort_by == "Random":
        # Deterministic "random": stable hash order (no test flake).
        pool.sort(key=lambda i: hashlib.md5(i["id"].encode()).hexdigest())
    else:  # SortName and anything unknown
        pool.sort(key=lambda i: i["name"].lower())
    # One SortOrder per SortBy field; the first one decides here (the mock
    # sorts by the first field only).
    if (_q(qs, "SortOrder") or "").split(",")[0].strip().lower() == "descending":
        pool.reverse()

    total = len(pool)
    start = int(_q(qs, "StartIndex") or 0)
    pool = pool[start:]
    limit = _q(qs, "Limit")
    if limit:
        pool = pool[: int(limit)]
    return pool, total


def resume_items():
    with _STATE_LOCK:
        rows = [
            (item_id, last or "")
            for item_id, (pos, last) in STATE["positions"].items()
            if pos > 0 and item_id in ITEMS
            and pos < 0.95 * (ITEMS[item_id]["runtime_ticks"] or 1)
        ]
    rows.sort(key=lambda r: r[1], reverse=True)  # most recently played first
    return [ITEMS[item_id] for item_id, _ in rows]


def next_up(series_id=None):
    """First unwatched episode after the last one with activity, per series."""
    results = []
    for series in SERIES:
        if series_id and series["id"] != series_id:
            continue
        eps = episodes_of(series["id"])
        with _STATE_LOCK:
            active = [
                e["index_number"] for e in eps
                if e["id"] in STATE["played"] or STATE["positions"].get(e["id"], (0, None))[0] > 0
            ]
        if not active:
            continue
        last_active = max(active)
        with _STATE_LOCK:
            nxt = next(
                (e for e in eps
                 if e["index_number"] > last_active and e["id"] not in STATE["played"]),
                None,
            )
        if nxt:
            results.append(nxt)
    return results


# ---------------------------------------------------------------------------
# PNG generation (stdlib only)
# ---------------------------------------------------------------------------

def _png_chunk(tag, payload):
    chunk = tag + payload
    return struct.pack(">I", len(payload)) + chunk + struct.pack(">I", zlib.crc32(chunk) & 0xFFFFFFFF)


def make_png(width, height, row_for_y):
    """row_for_y(y) -> bytes of length width*3 (RGB)."""
    raw = b"".join(b"\x00" + row_for_y(y) for y in range(height))
    return b"".join([
        b"\x89PNG\r\n\x1a\n",
        _png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)),
        _png_chunk(b"IDAT", zlib.compress(raw, 6)),
        _png_chunk(b"IEND", b""),
    ])


def color_for(seed):
    """Deterministic saturated RGB for a string seed."""
    digest = hashlib.md5(seed.encode()).digest()
    hue = digest[0] / 255.0
    # Simple HSV->RGB with s=0.55, v=0.75 (avoids the colorsys import churn).
    h6 = hue * 6.0
    sector = int(h6) % 6
    frac = h6 - int(h6)
    v = 0.75
    p, q, t = v * 0.45, v * (1 - 0.55 * frac), v * (1 - 0.55 * (1 - frac))
    rgb = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][sector]
    return bytes(int(c * 255) for c in rgb)


@lru_cache(maxsize=512)
def solid_png(seed, width, height):
    row = color_for(seed) * width
    return make_png(width, height, lambda y: row)


@lru_cache(maxsize=64)
def trickplay_sheet_png(item_id, sheet_index):
    """4x4 grid of 320x180 tiles, each tile a distinct color per thumbnail."""
    info = trickplay_manifest()
    tile_w, tile_h = info["Width"], info["Height"]
    grid_w, grid_h = info["TileWidth"], info["TileHeight"]
    rows_cache = {}

    def row_for_y(y):
        tile_row = y // tile_h
        cached = rows_cache.get(tile_row)
        if cached is None:
            parts = []
            for col in range(grid_w):
                thumb = sheet_index * grid_w * grid_h + tile_row * grid_w + col
                parts.append(color_for("%s-thumb-%d" % (item_id, thumb)) * tile_w)
            cached = rows_cache[tile_row] = b"".join(parts)
        return cached

    return make_png(tile_w * grid_w, tile_h * grid_h, row_for_y)


def requested_width(qs, default=300):
    for key in ("fillWidth", "width", "maxWidth"):
        value = _q(qs, key)
        if value:
            try:
                return max(8, min(1200, int(value)))
            except ValueError:
                pass
    return default


# ---------------------------------------------------------------------------
# Embedded demo video (see module docstring). Base64 of a real MP4.
# ---------------------------------------------------------------------------

_VIDEO_CACHE = None
_LIVE_TS_CACHE = None


def live_ts_bytes():
    """MOCK_LIVE_TS=<file.ts>: live channels stream that recording (a capture
    of a real broadcast, say) instead of the demo MP4, so the VLCKit Live TV
    player decodes real MPEG-2/AC-3. Unset: None, and the demo MP4 is served."""
    global _LIVE_TS_CACHE
    import os
    path = os.environ.get("MOCK_LIVE_TS")
    if not path:
        return None
    if _LIVE_TS_CACHE is None:
        with open(path, "rb") as f:
            _LIVE_TS_CACHE = f.read()
    return _LIVE_TS_CACHE


def video_bytes():
    global _VIDEO_CACHE
    if _VIDEO_CACHE is None:
        _VIDEO_CACHE = base64.b64decode(_VIDEO_B64)
    return _VIDEO_CACHE


# ---------------------------------------------------------------------------
# HTTP handler
# ---------------------------------------------------------------------------

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "MockJellyfin/1.0"

    # -- plumbing ----------------------------------------------------------

    def log_message(self, fmt, *args):  # quieter: skip image/tile spam
        if "/Images/" in self.path or "/Trickplay/" in self.path:
            return
        super().log_message(fmt, *args)

    def send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_bytes(self, data, content_type, status=200, extra=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        for key, value in (extra or {}).items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def send_empty(self, status=204):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def read_body_json(self):
        if getattr(self, "_live_body", None) is not None:  # already parsed by the Live TV block
            body, self._live_body = self._live_body, None
            return body
        raw = self.read_body()
        if not raw:
            return {}
        try:
            return json.loads(raw)
        except (ValueError, UnicodeDecodeError):
            return {}

    def read_body(self):
        """The request body, read once. Every POST/DELETE drains it before
        answering (see do_POST): on a keep-alive connection an unread body
        is parsed as the NEXT request line, which then fails with 400 — the
        player's /MediaSegments GET after PlaybackInfo hit this at random."""
        if getattr(self, "_body", None) is None:
            length = int(self.headers.get("Content-Length") or 0)
            self._body = self.rfile.read(length) if length else b""
        return self._body

    # -- routing -----------------------------------------------------------

    def route(self):
        parsed = urlparse(self.path)
        path = parsed.path.strip("/")
        return path, parse_qs(parsed.query)

    def do_GET(self):
        try:
            self.handle_get(write_body=True)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_HEAD(self):
        try:
            self.handle_get(write_body=False)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_get(self, write_body=True):
        path, qs = self.route()
        if live_tv_get(self, path, qs, write_body):  # Live TV block, near the end
            return
        if home_shelf_get(self, path, qs):  # Home shelf block, near the end
            return

        if re.fullmatch(r"System/Info/Public", path, re.I):
            return self.send_json({
                "Id": SERVER_ID, "ServerName": SERVER_NAME,
                "Version": "10.10.3", "LocalAddress": "http://%s" % self.headers.get("Host", ""),
            })

        if re.fullmatch(r"Users/Public", path, re.I) or re.fullmatch(r"Users", path, re.I):
            return self.send_json(USERS)

        if re.fullmatch(r"QuickConnect/Enabled", path, re.I):
            return self.send_json(True)

        if re.fullmatch(r"QuickConnect/Connect", path, re.I):
            secret = _q(qs, "secret")
            if secret != QC_SECRET:
                return self.send_json({"error": "unknown secret"}, 404)
            with _STATE_LOCK:
                STATE["qc_polls"][secret] = STATE["qc_polls"].get(secret, 0) + 1
                polls = STATE["qc_polls"][secret]
            return self.send_json({
                "Secret": QC_SECRET, "Code": QC_CODE, "Authenticated": polls >= 3,
            })

        m = re.fullmatch(r"Users/([^/]+)/Views", path, re.I)
        if m:
            return self.send_json(items_result([view_dto(v) for v in VIEWS]))

        m = re.fullmatch(r"Users/[^/]+/Items/Resume", path, re.I)
        if m:
            return self.send_json(items_result([item_dto(i) for i in resume_items()]))

        m = re.fullmatch(r"Users/[^/]+/Items/Latest", path, re.I)
        if m:
            pool = MOVIES + SERIES
            types = _q(qs, "IncludeItemTypes")
            if types:
                allowed = {t.strip() for t in types.split(",")}
                pool = [i for i in pool if i["type"] in allowed]
            pool = sorted(pool, key=lambda i: i["added"], reverse=True)
            limit = _q(qs, "Limit")
            if limit:
                pool = pool[: int(limit)]
            return self.send_json([item_dto(i) for i in pool])  # bare array

        m = re.fullmatch(r"Users/([^/]+)/Items/([^/]+)", path, re.I)
        if m:
            item = ITEMS.get(m.group(2))
            if not item:
                return self.send_json({"error": "no such item"}, 404)
            return self.send_json(item_dto(item, full=True))

        if re.fullmatch(r"Items/Filters2", path, re.I):
            # The Jellyfin 12.4 shape: Genres as {Name, Id}, Tags as strings.
            genres, tags = set(), set()
            for item in MOVIES + SERIES:
                genres.update(item["genres"])
                tags.update(item["tags"])
            return self.send_json({
                "Genres": [{"Name": g, "Id": "genre-" + hashlib.md5(g.encode()).hexdigest()[:12]}
                           for g in sorted(genres)],
                "Tags": sorted(tags),
            })

        if re.fullmatch(r"Items/Filters", path, re.I):
            genres, tags = set(), set()
            for item in MOVIES + SERIES:
                genres.update(item["genres"])
                tags.update(item["tags"])
            return self.send_json({"Genres": sorted(genres), "Tags": sorted(tags)})

        if re.fullmatch(r"Items", path, re.I):
            # --- batch-e: person search (IncludeItemTypes=Person) -----------
            # Grown-up Search asks for people on their own; answer from
            # PEOPLE (name substring), as the real server's Items does.
            if (_q(qs, "IncludeItemTypes") or "").strip().lower() == "person":
                needle = (_q(qs, "searchTerm") or "").lower()
                people = [
                    {"Id": p["Id"], "Name": p["Name"], "Type": "Person",
                     "ImageTags": {"Primary": p["PrimaryImageTag"]}}
                    for p in PEOPLE if needle in p["Name"].lower()
                ]
                return self.send_json(items_result(people))
            # --- end batch-e -------------------------------------------------
            pool, total = run_items_query(qs)
            return self.send_json(items_result([item_dto(i) for i in pool], total))

        if re.fullmatch(r"Shows/NextUp", path, re.I):
            eps = next_up(_q(qs, "seriesId"))
            return self.send_json(items_result([item_dto(e) for e in eps]))

        m = re.fullmatch(r"Shows/([^/]+)/Episodes", path, re.I)
        if m:
            eps = episodes_of(m.group(1))
            return self.send_json(items_result([item_dto(e) for e in eps]))

        m = re.fullmatch(r"Items/([^/]+)/SpecialFeatures", path, re.I)
        if m:
            return self.send_json([])  # bare array

        m = re.fullmatch(r"Items/([^/]+)/LocalTrailers", path, re.I)
        if m:
            trailer = LOCAL_TRAILERS.get(m.group(1))
            return self.send_json([item_dto(trailer)] if trailer else [])  # bare array

        m = re.fullmatch(r"Items/([^/]+)/Similar", path, re.I)
        if m:
            item = ITEMS.get(m.group(1))
            if not item:
                return self.send_json(items_result([]))
            same_genre = [
                movie for movie in MOVIES
                if movie["id"] != item["id"] and set(movie["genres"]) & set(item["genres"])
            ]
            limit = int(_q(qs, "limit") or 12)
            return self.send_json(items_result([item_dto(i) for i in same_genre[:limit]]))

        m = re.fullmatch(r"Items/([^/]+)/ThemeMedia", path, re.I)
        if m:
            empty = items_result([])
            return self.send_json({
                "ThemeSongsResult": empty, "ThemeVideosResult": empty,
            })

        m = re.fullmatch(r"Items/([^/]+)/Images/([^/]+)(?:/\d+)?", path, re.I)
        if m:
            item_id, kind = m.group(1), m.group(2)
            item = ITEMS.get(item_id)
            if item is not None and not item["has_art"]:
                return self.send_json({"error": "no image"}, 404)
            width = requested_width(qs)
            if kind.lower() == "primary" and (item is None or item["type"] != "Episode"):
                height = int(width * 1.5)  # poster 2:3 (people/views too)
            else:
                height = max(1, int(width * 9 / 16))  # 16:9
            png_bytes = solid_png("%s|%s" % (item_id, kind.lower()), width, height)
            if not write_body:
                return self.send_empty(200)
            return self.send_bytes(png_bytes, "image/png")

        m = re.fullmatch(r"Users/([^/]+)/Images/Primary(?:/\d+)?", path, re.I)
        if m:
            width = requested_width(qs)
            png_bytes = solid_png("user|%s" % m.group(1), width, width)  # square avatar
            if not write_body:
                return self.send_empty(200)
            return self.send_bytes(png_bytes, "image/png")

        m = re.fullmatch(r"Videos/([^/]+)/Trickplay/(\d+)/(\d+)\.jpg", path, re.I)
        if m:
            sheet = trickplay_sheet_png(m.group(1), int(m.group(3)))
            # PNG bytes under a .jpg path — the client decodes via
            # UIImage(data:), which sniffs content, so this is fine.
            return self.send_bytes(sheet, "image/png")

        m = re.fullmatch(r"Videos/([^/]+)/(?:stream(?:\.[A-Za-z0-9]+)?|main\.m3u8)", path, re.I)
        if m:
            if (self.headers.get("Range") or "").startswith("bytes=0-"):
                print("stream %s mediaSourceId=%s" % (m.group(1), _q(qs, "mediaSourceId")), flush=True)
            live_ts = live_ts_bytes()
            if live_ts is not None and m.group(1).startswith("chan-") and path.lower().endswith(".ts"):
                return self.serve_video(write_body=write_body, data=live_ts, content_type="video/mp2t")
            return self.serve_video(write_body=write_body)

        m = re.fullmatch(r"MediaSegments/([^/]+)", path, re.I)
        if m:
            # Jellyfin 12.4 binds includeSegmentTypes as an array of enum
            # values: a comma-joined single value is a 400.
            for key, values in qs.items():
                if key.lower() == "includesegmenttypes" and any("," in v for v in values):
                    return self.send_json({
                        "errors": {"includeSegmentTypes": [
                            "The value '%s' is invalid." % values[0]]},
                        "status": 400,
                    }, 400)
            item = ITEMS.get(m.group(1))
            segments = []
            if item and item["type"] == "Episode":
                segments = [
                    {"Id": "seg-intro-" + item["id"], "Type": "Intro",
                     "StartTicks": 1 * TICKS_PER_SECOND, "EndTicks": 9 * TICKS_PER_SECOND},
                    {"Id": "seg-outro-" + item["id"], "Type": "Outro",
                     "StartTicks": 126 * TICKS_PER_SECOND, "EndTicks": 177 * TICKS_PER_SECOND},
                ]
            return self.send_json({"Items": segments})

        m = re.fullmatch(r"Items/([^/]+)/Download", path, re.I)
        if m:
            return self.serve_throttled_download()

        if re.fullmatch(r"DisplayPreferences/[^/]+", path, re.I):
            with _STATE_LOCK:
                stored = dict(STATE["display_prefs"])
            if not stored:
                stored = {"Id": "usersettings", "Client": "MovieTime", "CustomPrefs": {}}
            return self.send_json(stored)

        if re.match(r"Audio/", path, re.I):
            return self.send_json({"error": "no audio on the mock"}, 404)

        return self.send_json({"error": "unhandled GET /%s" % path}, 404)

    def do_POST(self):
        try:
            self._body = None
            self.read_body()
            self.handle_post()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_post(self):
        path, qs = self.route()
        self._live_body = None
        if mock_reset_post(self, path):  # Test reset block, near the end
            return
        if live_tv_post(self, path, qs):  # Live TV block, near the end
            return
        if home_shelf_post(self, path, qs):  # Home shelf block, near the end
            return

        if re.fullmatch(r"Users/AuthenticateByName", path, re.I):
            body = self.read_body_json()
            username = (body.get("Username") or "").strip().lower()
            password = body.get("Pw") or ""
            user = None
            if username in ("maya", "demo-kid"):
                user = USERS[0]
            elif username in ("alex", "demo-parent"):
                # Permissive mock rule: any NON-empty password signs Alex in.
                user = USERS[1] if password else None
            if user is None:
                return self.send_json({"error": "invalid credentials"}, 401)
            return self.send_json({
                "AccessToken": TOKEN, "ServerId": SERVER_ID, "User": user,
            })

        if re.fullmatch(r"QuickConnect/Initiate", path, re.I):
            with _STATE_LOCK:
                STATE["qc_polls"][QC_SECRET] = 0
            return self.send_json({
                "Secret": QC_SECRET, "Code": QC_CODE, "Authenticated": False,
            })

        if re.fullmatch(r"Users/AuthenticateWithQuickConnect", path, re.I):
            body = self.read_body_json()
            if body.get("Secret") != QC_SECRET:
                return self.send_json({"error": "unknown secret"}, 404)
            return self.send_json({
                "AccessToken": TOKEN, "ServerId": SERVER_ID, "User": USERS[0],
            })

        m = re.fullmatch(r"Items/([^/]+)/PlaybackInfo", path, re.I)
        if m:
            item_id = m.group(1)
            if item_id not in ITEMS:
                return self.send_json({"error": "no such item"}, 404)
            requested = _q(qs, "MediaSourceId")
            sources = media_sources(item_id, requested)
            print("PlaybackInfo %s MediaSourceId=%s -> %s"
                  % (item_id, requested, [x["Id"] for x in sources]), flush=True)
            source = sources[0]
            direct_disabled = (_q(qs, "EnableDirectPlay") or "").lower() == "false"
            if direct_disabled:
                # Documented gap: no real HLS. Answer with a directStream-
                # classified source whose "transcode" URL is the same
                # progressive MP4 — playback continues, the selected
                # subtitle is simply never rendered.
                source["SupportsDirectPlay"] = False
                source["TranscodeReasons"] = ["ContainerNotSupported"]
                source["TranscodingUrl"] = (
                    "/Videos/%s/stream.mp4?static=true&mediaSourceId=ms-%s&api_key=%s"
                    % (item_id, item_id, TOKEN)
                )
            return self.send_json({
                "MediaSources": sources,
                "PlaySessionId": "ps-" + item_id,
            })

        if re.fullmatch(r"Sessions/Playing(/Progress|/Stopped)?", path, re.I):
            body = self.read_body_json()
            item_id = body.get("ItemId")
            ticks = body.get("PositionTicks")
            if item_id in ITEMS and isinstance(ticks, int):
                runtime = ITEMS[item_id]["runtime_ticks"] or 1
                now = time.strftime("%Y-%m-%dT%H:%M:%S.0000000Z", time.gmtime())
                with _STATE_LOCK:
                    if path.lower().endswith("/stopped") and ticks >= 0.95 * runtime:
                        STATE["played"].add(item_id)
                        STATE["positions"].pop(item_id, None)
                    else:
                        STATE["positions"][item_id] = (ticks, now)
            return self.send_empty(204)

        m = re.fullmatch(r"Users/[^/]+/FavoriteItems/([^/]+)", path, re.I)
        if m:
            with _STATE_LOCK:
                STATE["favorites"].add(m.group(1))
            return self.send_json(user_data(m.group(1)))

        m = re.fullmatch(r"Users/[^/]+/PlayedItems/([^/]+)", path, re.I)
        if m:
            with _STATE_LOCK:
                STATE["played"].add(m.group(1))
                STATE["positions"].pop(m.group(1), None)
            return self.send_json(user_data(m.group(1)))

        if re.fullmatch(r"DisplayPreferences/[^/]+", path, re.I):
            body = self.read_body_json()
            with _STATE_LOCK:
                STATE["display_prefs"] = body
            return self.send_empty(204)

        return self.send_json({"error": "unhandled POST /%s" % path}, 404)

    def do_DELETE(self):
        try:
            self.handle_delete()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_delete(self):
        path, _ = self.route()

        m = re.fullmatch(r"Users/[^/]+/FavoriteItems/([^/]+)", path, re.I)
        if m:
            with _STATE_LOCK:
                STATE["favorites"].discard(m.group(1))
            return self.send_json(user_data(m.group(1)))

        m = re.fullmatch(r"Users/[^/]+/PlayedItems/([^/]+)", path, re.I)
        if m:
            with _STATE_LOCK:
                STATE["played"].discard(m.group(1))
            return self.send_json(user_data(m.group(1)))

        return self.send_json({"error": "unhandled DELETE /%s" % path}, 404)

    # -- media -------------------------------------------------------------

    def serve_video(self, write_body=True, data=None, content_type="video/mp4"):
        """Progressive MP4 (or a live .ts) with single-range support (AVPlayer needs 206s)."""
        data = video_bytes() if data is None else data
        range_header = self.headers.get("Range")
        if range_header:
            m = re.match(r"bytes=(\d*)-(\d*)", range_header)
            if m:
                start = int(m.group(1)) if m.group(1) else 0
                end = int(m.group(2)) if m.group(2) else len(data) - 1
                if not m.group(1):  # suffix range: bytes=-N
                    start = max(0, len(data) - int(m.group(2)))
                    end = len(data) - 1
                end = min(end, len(data) - 1)
                if start > end or start >= len(data):
                    return self.send_bytes(
                        b"", content_type, 416,
                        extra={"Content-Range": "bytes */%d" % len(data)},
                    )
                chunk = data[start:end + 1]
                self.send_response(206)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(chunk)))
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, len(data)))
                self.send_header("Accept-Ranges", "bytes")
                self.end_headers()
                if write_body:
                    self.wfile.write(chunk)
                return
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        if write_body:
            self.wfile.write(data)

    def serve_throttled_download(self):
        """The whole file over ~DOWNLOAD_THROTTLE_SECONDS, in small chunks,
        with an honest Content-Length so URLSession reports live progress
        (PhoneDownloadsUITests watches the percentage move)."""
        data = video_bytes()
        chunk_count = max(1, int(DOWNLOAD_THROTTLE_SECONDS / DOWNLOAD_CHUNK_INTERVAL))
        chunk_size = max(1, (len(data) + chunk_count - 1) // chunk_count)
        self.send_response(200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Disposition", 'attachment; filename="demo.mp4"')
        self.end_headers()
        for offset in range(0, len(data), chunk_size):
            self.wfile.write(data[offset:offset + chunk_size])
            self.wfile.flush()
            time.sleep(DOWNLOAD_CHUNK_INTERVAL)


# ---------------------------------------------------------------------------
# Live TV, in one block. The only hooks elsewhere are the two `live_tv_*` calls at the top
# of handle_get / handle_post.
#
#   * The "Live TV" view (CollectionType livetv) is listed ONLY for the
#     grown-up demo user ("demo-parent"), so kid sessions and the other apps'
#     UI tests see the same library list as before. MOCK_LIVE_TV=0 hides it.
#   * GET /LiveTv/Channels — six channels, out of numeric order on purpose
#     ("4.10" before "4.2", as Jellyfin sorts them as text); 5.1 is a
#     favourite; 9.1 has no guide data; 8.1 always reports a busy tuner.
#   * GET /LiveTv/Programs — a deterministic guide from 2 h ago to 7 days out
#     (30/60/90-minute programmes), filtered by ChannelIds, MinEndDate and
#     MaxStartDate.
#   * POST /Items/{channel}/PlaybackInfo — opens a mock "live stream". A
#     profile that direct-plays MPEG-TS (the VLCKit Live TV player, since
#     2026-11-11) gets SupportsDirectPlay, as my server answers, and plays
#     /Videos/<channel>/stream.ts (the demo MP4); any other profile gets a
#     TranscodingUrl pointing at the demo MP4 (no real HLS); 8.1 answers
#     500, the way Jellyfin reports "no tuners available".
#   * Sessions/Playing/Stopped with a LiveStreamId closes that stream.
#     GET /MockLive/State reports open streams and the report counts, so UI
#     tests can prove the tuner was released.
# ---------------------------------------------------------------------------

import os as _live_os
from datetime import datetime as _live_dt, timedelta as _live_td, timezone as _live_tz

LIVE_TV_ENABLED = _live_os.environ.get("MOCK_LIVE_TV", "1") != "0"
LIVE_VIEW = {"id": "lib-livetv", "name": "Live TV", "collection_type": "livetv"}
LIVE_CHANNELS = [
    {"Id": "chan-news", "Name": "Harbor News", "Number": "2.1"},
    {"Id": "chan-sports10", "Name": "Sunny Sports Two", "Number": "4.10"},
    {"Id": "chan-sports", "Name": "Sunny Sports", "Number": "4.2"},
    {"Id": "chan-movies", "Name": "Classic Movies", "Number": "5.1", "Favorite": True},
    {"Id": "chan-busy", "Name": "Busy Tuner", "Number": "8.1"},
    {"Id": "chan-noguide", "Name": "Community Access", "Number": "9.1"},
]
LIVE_BY_ID = {c["Id"]: c for c in LIVE_CHANNELS}
LIVE_SHOWS = [
    ("Morning Harbor", 30, "News"), ("Weather Watch", 30, "News"),
    ("Tide Tables Live", 60, "Sports"), ("The Lighthouse Hour", 60, "Drama"),
    ("Classic Feature", 90, "Movie"), ("Kitchen Cove", 30, "Cooking"),
]
LIVE_STATE = {"open": set(), "started": 0, "stopped": 0}


def _live_iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%S.0000000Z")


def _live_parse(text):
    if not text:
        return None
    text = re.sub(r"\.\d+", "", text).replace("Z", "+00:00")
    try:
        dt = _live_dt.fromisoformat(text)
    except ValueError:
        return None
    return dt if dt.tzinfo else dt.replace(tzinfo=_live_tz.utc)


def _live_channel_dto(channel):
    return {
        "Id": channel["Id"], "Name": channel["Name"], "Type": "TvChannel",
        "Number": channel["Number"], "ChannelNumber": channel["Number"],
        "ChannelType": "TV", "MediaType": "Video",
        "ImageTags": {"Primary": "art-" + channel["Id"]},
        "UserData": {"IsFavorite": bool(channel.get("Favorite")), "Played": False,
                     "PlaybackPositionTicks": 0},
    }


def _live_programs(channel_id):
    if channel_id == "chan-noguide":
        return []
    now = _live_dt.now(_live_tz.utc)
    start = now.replace(minute=0, second=0, microsecond=0) - _live_td(hours=2)
    end = start + _live_td(days=7, hours=2)
    seed = sum(ord(c) for c in channel_id)
    programs, cursor, index = [], start, 0
    while cursor < end:
        name, minutes, genre = LIVE_SHOWS[(seed + index) % len(LIVE_SHOWS)]
        stop = cursor + _live_td(minutes=minutes)
        pid = "prog-%s-%d" % (channel_id, int(cursor.timestamp()))
        programs.append({
            "Id": pid, "ChannelId": channel_id, "Name": name, "Type": "Program",
            "Overview": "%s on %s." % (name, LIVE_BY_ID[channel_id]["Name"]),
            "Genres": [genre], "StartDate": _live_iso(cursor), "EndDate": _live_iso(stop),
            "ImageTags": {"Primary": "art-" + pid}, "IsLive": genre == "Sports",
            "IsNews": genre == "News", "IsMovie": genre == "Movie",
            "IsSports": genre == "Sports", "IsRepeat": index % 3 == 2,
        })
        cursor, index = stop, index + 1
    return programs


def live_tv_get(handler, path, qs, write_body=True):
    """Answers Live TV GETs; returns True when it handled the request."""
    m = re.fullmatch(r"Users/([^/]+)/Views", path, re.I)
    if m and LIVE_TV_ENABLED and m.group(1) == "demo-parent":
        return handler.send_json(items_result([view_dto(v) for v in VIEWS + [LIVE_VIEW]])) or True
    if re.fullmatch(r"LiveTv/Channels", path, re.I):
        return handler.send_json(items_result([_live_channel_dto(c) for c in LIVE_CHANNELS])) or True
    if re.fullmatch(r"LiveTv/Programs", path, re.I):
        wanted = [x for x in (_q(qs, "ChannelIds") or "").split(",") if x] or list(LIVE_BY_ID)
        min_end = _live_parse(_q(qs, "MinEndDate"))
        max_start = _live_parse(_q(qs, "MaxStartDate"))
        out = []
        for channel_id in wanted:
            if channel_id not in LIVE_BY_ID:
                continue
            for p in _live_programs(channel_id):
                if min_end and _live_parse(p["EndDate"]) <= min_end:
                    continue
                if max_start and _live_parse(p["StartDate"]) >= max_start:
                    continue
                out.append(p)
        out.sort(key=lambda p: p["StartDate"])
        return handler.send_json(items_result(out)) or True
    if re.fullmatch(r"MockLive/State", path, re.I):
        with _STATE_LOCK:
            state = {"OpenStreams": sorted(LIVE_STATE["open"]),
                     "Started": LIVE_STATE["started"], "Stopped": LIVE_STATE["stopped"]}
        return handler.send_json(state) or True
    return False


def live_tv_post(handler, path, qs):
    """Answers Live TV POSTs; returns True when it handled the request."""
    m = re.fullmatch(r"Items/([^/]+)/PlaybackInfo", path, re.I)
    if m and m.group(1) in LIVE_BY_ID:
        channel_id = m.group(1)
        body = handler.read_body_json() or {}
        if channel_id == "chan-busy":
            return handler.send_json({"error": "No tuners available"}, 500) or True
        stream_id = "live-%s-%d" % (channel_id, int(time.time() * 1000))
        with _STATE_LOCK:
            LIVE_STATE["open"].add(stream_id)
        # Like Jellyfin: a profile that direct-plays MPEG-TS (the VLCKit
        # player's) gets the tuner's stream as is; anything else gets the
        # transcode. The client builds /Videos/<channel>/stream.ts from the
        # ids, which the generic stream route below answers with the demo
        # video (VLC sniffs the content, the extension does not matter).
        profile = (body.get("DeviceProfile") or {}) if isinstance(body, dict) else {}
        direct = any("ts" in (p.get("Container") or "").split(",")
                     for p in profile.get("DirectPlayProfiles") or [])
        source = {
            "Id": "ms-" + channel_id, "Protocol": "Http", "Container": "ts",
            "Path": "http://192.0.2.1:8096/LiveTv/LiveStreamFiles/%s/stream.ts" % stream_id,
            "IsInfiniteStream": True, "RequiresOpening": True, "RequiresClosing": True,
            "SupportsDirectPlay": direct, "SupportsDirectStream": direct,
            "SupportsTranscoding": True, "LiveStreamId": stream_id,
            "MediaStreams": [{"Type": "Video", "Codec": "mpeg2video", "Index": 0},
                             {"Type": "Audio", "Codec": "ac3", "Index": 1}],
        }
        if not direct:
            source.update({
                "TranscodingUrl": "/Videos/movie-001/stream.mp4?static=true&mediaSourceId=ms-movie-001"
                                  "&LiveStreamId=%s&api_key=%s&TranscodeReasons=VideoCodecNotSupported"
                                  % (stream_id, TOKEN),
                "TranscodingSubProtocol": "hls", "TranscodingContainer": "ts",
            })
        print("LiveTV PlaybackInfo %s -> %s (%s)" % (channel_id, stream_id, "direct" if direct else "transcode"), flush=True)
        return handler.send_json({"MediaSources": [source], "PlaySessionId": "ps-" + stream_id}) or True
    m = re.fullmatch(r"Sessions/Playing(/Progress|/Stopped)?", path, re.I)
    if m:
        body = handler.read_body_json()
        if body.get("ItemId") not in LIVE_BY_ID:
            # Not ours: hand the parsed body back for the VOD handler.
            handler._live_body = body
            return False
        with _STATE_LOCK:
            if m.group(1) is None:
                LIVE_STATE["started"] += 1
            elif m.group(1).lower() == "/stopped":
                LIVE_STATE["stopped"] += 1
                LIVE_STATE["open"].discard(body.get("LiveStreamId"))
        return handler.send_empty(204) or True
    return False


def main():
    parser = argparse.ArgumentParser(description="Mock Jellyfin server for Finlet UI tests")
    parser.add_argument("--port", type=int, default=8096)
    parser.add_argument("--host", default="0.0.0.0")
    args = parser.parse_args()
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    print("mock_jellyfin: serving on http://%s:%d  (server id %r, token %r)"
          % (args.host, args.port, SERVER_ID, TOKEN))
    print("mock_jellyfin: %d movies, %d series, %d episodes; download throttle %.0fs"
          % (len(MOVIES), len(SERIES), len(EPISODES), DOWNLOAD_THROTTLE_SECONDS))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


# 180s H.264 MP4 (320x180, silent AAC), generated once with:
#   ffmpeg -f lavfi -i "color=c=0x2E5E8C:size=320x180:rate=5:duration=180" \
#          -f lavfi -i "anullsrc=r=22050:cl=mono:d=180" \
#          -c:v libx264 -preset veryslow -crf 30 -pix_fmt yuv420p -g 25 \
#          -c:a aac -b:a 8k -shortest -movflags +faststart demo180.mp4
_VIDEO_B64 = "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAJWHbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AACvyAAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwAALhB0cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAACvyAAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAUAAAAC0AAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAAr8gAAAQAAABAAAAAC2IbWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAoAAAcIABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAAtM21pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAALPNzdGJsAAAAw3N0c2QAAAAAAAAAAQAAALNhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAUAAtABIAAAASAAAAAAAAAABFUxhdmM2Mi4yOC4xMDAgbGlieDI2NAAAAAAAAAAAAAAAGP//AAAAOWF2Y0MBZAAV/+EAG2dkABWscgRBQZ+fARAAAAMAEAAAAwCg8WLYRgEAB2joQ4RLIsD9+PgAAAAAEHBhc3AAAAABAAAAAQAAABRidHJ0AAAAAAAAAscAAAAAAAAAGHN0dHMAAAAAAAAAAQAAA4QAAAgAAAAAoHN0c3MAAAAAAAAAJAAAAAEAAAAaAAAAMwAAAEwAAABlAAAAfgAAAJcAAACwAAAAyQAAAOIAAAD7AAABFAAAAS0AAAFGAAABXwAAAXgAAAGRAAABqgAAAcMAAAHcAAAB9QAAAg4AAAInAAACQAAAAlkAAAJyAAACiwAAAqQAAAK9AAAC1gAAAu8AAAMIAAADIQAAAzoAAANTAAADbAAADrBjdHRzAAAAAAAAAdQAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAAABAAAQAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAAA4AAAAAAEAABgAAAAAAgAAAAAAAAACAAAIAAAAAAEAABAAAAAAAQAAUAAAAAABAAAgAAAAAAMAAAAAAAAABAAACAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAADgAAAAAAQAAGAAAAAACAAAAAAAAAAIAAAgAAAAAAQAAEAAAAAABAABQAAAAAAEAACAAAAAAAwAAAAAAAAAEAAAIAAAAAAEAAFAAAAAAAQAAIAAAAAADAAAAAAAAAAQAAAgAAAAAAQAAOAAAAAABAAAYAAAAAAIAAAAAAAAAAgAACAAAAACsc3RzYwAAAAAAAAANAAAAAQAAAAIAAAABAAAAAgAAAAEAAAABAAADLgAAAAMAAAABAAADLwAAAAEAAAABAAADMwAAAAMAAAABAAADNAAAAAEAAAABAAADOAAAAAIAAAABAAADOQAAAAMAAAABAAADOgAAAAEAAAABAAADQAAAAAMAAAABAAADQQAAAAEAAAABAAADRQAAAAMAAAABAAADRgAAAAEAAAABAAAOJHN0c3oAAAAAAAAAAAAAA4QAAAL0AAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAAQwAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEQAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABDAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAAQwAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEQAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABDAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAAQwAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEQAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABDAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAAQwAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEQAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABDAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAAQwAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEQAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABDAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAFwAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAAGAAAAA4AAAAOAAAADgAAAA4AAAAOAAAARAAAABEAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABcAAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAABgAAAAOAAAADgAAAA4AAAAOAAAADgAAAEMAAAARAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAXAAAADgAAAA4AAAAOAAAADgAAAA4AAAAOAAAADgAAAA4AAAAYAAAADgAAAA4AAAAOAAAADgAAAA4AAABEAAAAEQAAAA4AAAAOAAAADgAAAA4AAAAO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AADLogAAy8AAAMviAADMAAAAzB4AAMxAAADMXgAAzIUAAMynAADMxQAAzOMAAM0BAADNIwAAzUEAAM1fAADNgQAAzakAAM3HAADN6QAAzgcAAM4lAADORwAAzpoAAM67AADO2QAAzvsAAM8ZAADPNwAAz1kAAM93AADPlQAAz7cAAM/eAADP/AAA0B4AANA8AADQWgAA0HgAANCaAADQyQAA0OcAANETAADRMQAA0U8AANFxAADRjwAA0a0AANIFAADSJgAA0kQAANJiAADShAAA0qIAANLAAADS4gAA0wAAANMeAADTSQAA02cAANOFAADTpwAA08UAANPjAADUAQAA1CMAANRBAADUaQAA1IsAANSpAADUxwAA1OkAANUHAADVWgAA1XsAANWdAADVuwAA1dkAANX7AADWGQAA1jcAANZZAADWdwAA1p4AANbAAADW3gAA1vwAANcaAADXPAAA11oAANd4AADXmgAA18IAANfgAADYAgAA2CAAANg+AADYYAAA2LQAANjVAADZBAAA2SYAANlEAADZYgAA2YQAANmiAADZwAAA2eIAANoJAADaJwAA2kkAANpnAADahQAA2qMAANrFAADa4wAA2wEAANstAADbSwAA22kAANuLAADbqQAA28cAANweAADcPwAA3F0AANx7AADcnQAA3LsAANzZAADc+wAA3RkAAN03AADdYgAA3YAAAN2eAADdvAAA3d4AAN38AADeGgAA3jwAAN5aAADeggAA3qQAAN7CAADe4AAA3wIAAN8gAADfdAAA35UAAN+3AADf1QAA3/MAAOAVAADgMwAA4FEAAOBzAADgkQAA4LgAAODrAADhCQAA4ScAAOFFAADhZwAA4YUAAOGjAADhxQAA4e0AAOILAADiLQAA4ksAAOJpAADiiwAA4t4AAOL/AADjHQAA4z8AAONdAADjewAA450AAOO7AADj2QAA4/sAAOQiAADkQAAA5GIAAOSAAADkngAA5LwAAOTeAADk/AAA5RoAAOVGAADlZAAA5YIAAOWkAADlwgAA5eAAAOY4AADmWQAA5ncAAOaVAADmtwAA5tUAAObzAADnFQAA5zMAAOdRAADnfAAA55oAAOe4AADn1gAA5/gAAOgWAADoNAAA6FYAAOh0AADonAAA6L4AAOjtAADpCwAA6S0AAOlLAADpngAA6b8AAOnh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AAAEAAAAAQAAABwAAAAFAAAAAQAAAB0AAAAEAAAAAQAAAB8AAAAFAAAAAQAAACAAAAAEAAAAAQAAACIAAAAFAAAAAQAAACMAAAAEAAAAAQAAACUAAAAFAAAAAQAAACYAAAAEAAAAAQAAACkAAAAFAAAAAQAAACoAAAAEAAAAAQAAACwAAAAFAAAAAQAAAC0AAAAEAAAAAQAAAC8AAAAFAAAAAQAAADAAAAAEAAAAAQAAADIAAAAFAAAAAQAAADMAAAAEAAAAAQAAADYAAAAFAAAAAQAAADcAAAAEAAAAAQAAADkAAAAFAAAAAQAAADoAAAAEAAAAAQAAADwAAAAFAAAAAQAAAD0AAAAEAAAAAQAAAD8AAAAFAAAAAQAAAEAAAAAEAAAAAQAAAEMAAAAFAAAAAQAAAEQAAAAEAAAAAQAAAEYAAAAFAAAAAQAAAEcAAAAEAAAAAQAAAEkAAAAFAAAAAQAAAEoAAAAEAAAAAQAAAE0AAAAFAAAAAQAAAE4AAAAEAAAAAQAAAFAAAAAFAAAAAQAAAFEAAAAEAAAAAQAAAFMAAAAFAAAAAQAAAFQAAAAEAAAAAQAAAFYAAAAFAAAAAQAAAFcAAAAEAAAAAQAAAFoAAAAFAAAAAQAAAFsAAAAEAAAAAQAAAF0AAAAFAAAAAQAAAF4AAAAEAAAAAQAAAGAAAAAFAAAAAQAAAGEAAAAEAAAAAQAAAGMAAAAFAAAAAQAAAGQAAAAEAAAAAQAAAGcAAAAFAAAAAQAAAGgAAAAEAAAAAQAAAGoAAAAFAAAAAQAAAGsAAAAEAAAAAQAAAG0AAAAFAAAAAQAAAG4AAAAEAAAAAQAAAHAAAAAFAAAAAQAAAHEAAAAEAAAAAQAAAHQAAAAFAAAAAQAAAHUAAAAEAAAAAQAAAHcAAAAFAAAAAQAAAHgAAAAEAAAAAQAAAHoAAAAFAAAAAQAAAHsAAAAEAAAAAQAAAH0AAAAFAAAAAQAAAH4AAAAEAAAAAQAAAIEAAAAFAAAAAQAAAIIAAAAEAAAAAQAAAIQAAAAFAAAAAQAAAIUAAAAEAAAAAQAAAIcAAAAFAAAAAQAAAIgAAAAEAAAAAQAAAIoAAAAFAAAAAQAAAIsAAAAEAAAAAQAAAI4AAAAFAAAAAQAAAI8AAAAEAAAAAQAAAJEAAAAFAAAAAQAAAJIAAAAEAAAAAQAAAJQAAAAFAAAAAQAAAJUAAAAEAAAAAQAAAJgAAAAFAAAAAQAAAJkAAAAEAAAAAQAAAJsAAAAFAAAAAQAAAJwAAAAEAAAAAQAAAJ4AAAAFAAAAAQAAAJ8AAAAEAAAAAQAAAKEAAAAFAAAAAQAAAKIAAAAEAAAAAQAAAKUAAAAFAAAAAQAAAKYAAAAEAAAAAQAAAKgAAAAFAAAAAQAAAKkAAAAEAAAAAQAAAKsAAAAFAAAAAQAAAKwAAAAEAAAAAQAAAK4AAAAFAAAAAQAAAK8AAAAEAAAAAQAAALIAAAAFAAAAAQAAALMAAAAEAAAAAQAAALUAAAAFAAAAAQAAALYAAAAEAAAAAQAAALgAAAAFAAAAAQAAALkAAAAEAAAAAQAAALsAAAAFAAAAAQAAALwAAAAEAAAAAQAAAL8AAAAFAAAAAQAAAMAAAAAEAAAAAQAAAMIAAAAFAAAAAQAAAMMAAAAEAAAAAQAAAMUAAAAFAAAAAQAAAMYAAAAEAAAAAQAAAMgAAAAFAAAAAQAAAMkAAAAEAAAAAQAAAMwAAAAFAAAAAQAAAM0AAAAEAAAAAQAAAM8AAAAFAAAAAQAAANAAAAAEAAAAAQAAANIAAAAFAAAAAQAAANMAAAAEAAAAAQAAANUAAAAFAAAAAQAAANYAAAAEAAAAAQAAANkAAAAFAAAAAQAAANoAAAAEAAAAAQAAANwAAAAFAAAAAQAAAN0AAAAEAAAAAQAAAN8AAAAFAAAAAQAAAOAAAAAEAAAAAQAAAOMAAAAFAAAAAQAAAOQAAAAEAAAAAQAAAOYAAAAFAAAAAQAAAOcAAAAEAAAAAQAAAOkAAAAFAAAAAQAAAOoAAAAEAAAAAQAAAOwAAAAFAAAAAQAAAO0AAAAEAAAAAQAAAPAAAAAFAAAAAQAAAPEAAAAEAAAAAQAAAPMAAAAFAAAAAQAAAPQAAAAEAAAAAQAAAPYAAAAFAAAAAQAAAPcAAAAEAAAAAQAAAPkAAAAFAAAAAQAAAPoAAAAEAAAAAQAAAP0AAAAFAAAAAQAAAP4AAAAEAAAAAQAAAQAAAAAFAAAAAQAAAQEAAAAEAAAAAQAAAQMAAAAFAAAAAQAAAQQAAAAEAAAAAQAAAQYAAAAFAAAAAQAAAQcAAAAEAAAAAQAAAQoAAAAFAAAAAQAAAQsAAAAEAAAAAQAAAQ0AAAAFAAAAAQAAAQ4AAAAEAAAAAQAAARAAAAAFAAAAAQAAAREAAAAEAAAAAQAAARMAAAAFAAAAAQAAARQAAAAEAAAAAQAAARcAAAAFAAAAAQAAARgAAAAEAAAAAQAAARoAAAAFAAAAAQAAARsAAAAEAAAAAQAAAR0AAAAFAAAAAQAAAR4AAAAEAAAAAQAAASAAAAAFAAAAAQAAASEAAAAEAAAAAQAAASQAAAAFAAAAAQAAASUAAAAEAAAAAQAAAScAAAAFAAAAAQAAASgAAAAEAAAAAQAAASoAAAAFAAAAAQAAASsAAAAEAAAAAQAAAS4AAAAFAAAAAQAAAS8AAAAEAAAAAQAAATEAAAAFAAAAAQAAATIAAAAEAAAAAQAAATQAAAAFAAAAAQAAATUAAAAEAAAAAQAAATcAAAAFAAAAAQAAATgAAAAEAAAAAQAAATsAAAAFAAAAAQAAATwAAAAEAAAAAQAAAT4AAAAFAAAAAQAAAT8AAAAEAAAAAQAAAUEAAAAFAAAAAQAAAUIAAAAEAAAAAQAAAUQAAAAFAAAAAQAAAUUAAAAEAAAAAQAAAUgAAAAFAAAAAQAAAUkAAAAEAAAAAQAAAUsAAAAFAAAAAQAAAUwAAAAEAAAAAQAAAU4AAAAFAAAAAQAAAU8AAAAEAAAAAQAAAVEAAAAFAAAAAQAAAVIAAAAEAAAAAQAAAVUAAAAFAAAAAQAAAVYAAAAEAAAAAQAAAVgAAAAFAAAAAQAAAVkAAAAEAAAAAQAAAVsAAAAFAAAAAQAAAVwAAAAEAAAAAQAAAV4AAAAFAAAAAQAAAV8AAAAEAAAAAQAAAWIAAAAFAAAAAQAAAWMAAAAEAAAAAQAAAWUAAAAFAAAAAQAAAWYAAAAEAAAAAQAAAWgAAAAFAAAAAQAAAWkAAAAEAAAAAQAAAWsAAAAFAAAAAQAAAWwAAAAEAAAAAQAAAW8AAAAFAAAAAQAAAXAAAAAEAAAAAQAAAXIAAAAFAAAAAQAAAXMAAAAEAAAAAQAAAXUAAAAFAAAAAQAAAXYAAAAEAAAAAQAAAXkAAAAFAAAAAQAAAXoAAAAEAAAAAQAAAXwAAAAFAAAAAQAAAX0AAAAEAAAAAQAAAX8AAAAFAAAAAQAAAYAAAAAEAAAAAQAAAYIAAAAFAAAAAQAAAYMAAAAEAAAAAQAAAYYAAAAFAAAAAQAAAYcAAAAEAAAAAQAAAYkAAAAFAAAAAQAAAYoAAAAEAAAAAQAAAYwAAAAFAAAAAQAAAY0AAAAEAAAAAQAAAY8AAAAFAAAAAQAAAZAAAAAEAAAAAQAAAZMAAAAFAAAAAQAAAZQAAAAEAAAAAQAAAZYAAAAFAAAAAQAAAZcAAAAEAAAAAQAAAZkAAAAFAAAAAQAAAZoAAAAEAAAAAQAAAZwAAAAFAAAAAQAAAZ0AAAAEAAAAAQAAAaAAAAAFAAAAAQAAAaEAAAAEAAAAAQAAAaMAAAAFAAAAAQAAAaQAAAAEAAAAAQAAAaYAAAAFAAAAAQAAAacAAAAEAAAAAQAAAakAAAAFAAAAAQAAAaoAAAAEAAAAAQAAAa0AAAAFAAAAAQAAAa4AAAAEAAAAAQAAAbAAAAAFAAAAAQAAAbEAAAAEAAAAAQAAAbMAAAAFAAAAAQAAAbQAAAAEAAAAAQAAAbYAAAAFAAAAAQAAAbcAAAAEAAAAAQAAAboAAAAFAAAAAQAAAbsAAAAEAAAAAQAAAb0AAAAFAAAAAQAAAb4AAAAEAAAAAQAAAcAAAAAFAAAAAQAAAcEAAAAEAAAAAQAAAcQAAAAFAAAAAQAAAcUAAAAEAAAAAQAAAccAAAAFAAAAAQAAAcgAAAAEAAAAAQAAAcoAAAAFAAAAAQAAAcsAAAAEAAAAAQAAAc0AAAAFAAAAAQAAAc4AAAAEAAAAAQAAAdEAAAAFAAAAAQAAAdIAAAAEAAAAAQAAAdQAAAAFAAAAAQAAAdUAAAAEAAAAAQAAAdcAAAAFAAAAAQAAAdgAAAAEAAAAAQAAAdoAAAAFAAAAAQAAAdsAAAAEAAAAAQAAAd4AAAAFAAAAAQAAAd8AAAAEAAAAAQAAAeEAAAAFAAAAAQAAAeIAAAAEAAAAAQAAAeQAAAAFAAAAAQAAAeUAAAAEAAAAAQAAAecAAAAFAAAAAQAAAegAAAAEAAAAAQAAAesAAAAFAAAAAQAAAewAAAAEAAAAAQAAAe4AAAAFAAAAAQAAAe8AAAAEAAAAAQAAAfEAAAAFAAAAAQAAAfIAAAAEAAAAAQAAAfQAAAAFAAAAAQAAAfUAAAAEAAAAAQAAAfgAAAAFAAAAAQAAAfkAAAAEAAAAAQAAAfsAAAAFAAAAAQAAAfwAAAAEAAAAAQAAAf4AAAAFAAAAAQAAAf8AAAAEAAAAAQAAAgIAAAAFAAAAAQAAAgMAAAAEAAAAAQAAAgUAAAAFAAAAAQAAAgYAAAAEAAAAAQAAAggAAAAFAAAAAQAAAgkAAAAEAAAAAQAAAgsAAAAFAAAAAQAAAgwAAAAEAAAAAQAAAg8AAAAFAAAAAQAAAhAAAAAEAAAAAQAAAhIAAAAFAAAAAQAAAhMAAAAEAAAAAQAAAhUAAAAFAAAAAQAAAhYAAAAEAAAAAQAAAhgAAAAFAAAAAQAAAhkAAAAEAAAAAQAAAhwAAAAFAAAAAQAAAh0AAAAEAAAAAQAAAh8AAAAFAAAAAQAAAiAAAAAEAAAAAQAAAiIAAAAFAAAAAQAAAiMAAAAEAAAAAQAAAiUAAAAFAAAAAQAAAiYAAAAEAAAAAQAAAikAAAAFAAAAAQAAAioAAAAEAAAAAQAAAiwAAAAFAAAAAQAAAi0AAAAEAAAAAQAAAi8AAAAFAAAAAQAAAjAAAAAEAAAAAQAAAjIAAAAFAAAAAQAAAjMAAAAEAAAAAQAAAjYAAAAFAAAAAQAAAjcAAAAEAAAAAQAAAjkAAAAFAAAAAQAAAjoAAAAEAAAAAQAAAjwAAAAFAAAAAQAAAj0AAAAEAAAAAQAAAj8AAAAFAAAAAQAAAkAAAAAEAAAAAQAAAkMAAAAFAAAAAQAAAkQAAAAEAAAAAQAAAkYAAAAFAAAAAQAAAkcAAAAEAAAAAQAAAkkAAAAFAAAAAQAAAkoAAAAEAAAAAQAAAk0AAAAFAAAAAQAAAk4AAAAEAAAAAQAAAlAAAAAFAAAAAQAAAlEAAAAEAAAAAQAAAlMAAAAFAAAAAQAAAlQAAAAEAAAAAQAAAlYAAAAFAAAAAQAAAlcAAAAEAAAAAQAAAloAAAAFAAAAAQAAAlsAAAAEAAAAAQAAAl0AAAAFAAAAAQAAAl4AAAAEAAAAAQAAAmAAAAAFAAAAAQAAAmEAAAAEAAAAAQAAAmMAAAAFAAAAAQAAAmQAAAAEAAAAAQAAAmcAAAAFAAAAAQAAAmgAAAAEAAAAAQAAAmoAAAAFAAAAAQAAAmsAAAAEAAAAAQAAAm0AAAAFAAAAAQAAAm4AAAAEAAAAAQAAAnAAAAAFAAAAAQAAAnEAAAAEAAAAAQAAAnQAAAAFAAAAAQAAAnUAAAAEAAAAAQAAAncAAAAFAAAAAQAAAngAAAAEAAAAAQAAAnoAAAAFAAAAAQAAAnsAAAAEAAAAAQAAAn0AAAAFAAAAAQAAAn4AAAAEAAAAAQAAAoEAAAAFAAAAAQAAAoIAAAAEAAAAAQAAAoQAAAAFAAAAAQAAAoUAAAAEAAAAAQAAAocAAAAFAAAAAQAAAogAAAAEAAAAAQAAAooAAAAFAAAAAQAAAosAAAAEAAAAAQAAAo4AAAAFAAAAAQAAAo8AAAAEAAAAAQAAApEAAAAFAAAAAQAAApIAAAAEAAAAAQAAApQAAAAFAAAAAQAAApUAAAAEAAAAAQAAApgAAAAFAAAAAQAAApkAAAAEAAAAAQAAApsAAAAFAAAAAQAAApwAAAAEAAAAAQAAAp4AAAAFAAAAAQAAAp8AAAAEAAAAAQAAAqEAAAAFAAAAAQAAAqIAAAAEAAAAAQAAAqUAAAAFAAAAAQAAAqYAAAAEAAAAAQAAAqgAAAAFAAAAAQAAAqkAAAAEAAAAAQAAAqsAAAAFAAAAAQAAAqwAAAAEAAAAAQAAAq4AAAAFAAAAAQAAAq8AAAAEAAAAAQAAArIAAAAFAAAAAQAAArMAAAAEAAAAAQAAArUAAAAFAAAAAQAAArYAAAAEAAAAAQAAArgAAAAFAAAAAQAAArkAAAAEAAAAAQAAArsAAAAFAAAAAQAAArwAAAAEAAAAAQAAAr8AAAAFAAAAAQAAAsAAAAAEAAAAAQAAAsIAAAAFAAAAAQAAAsMAAAAEAAAAAQAAAsUAAAAFAAAAAQAAAsYAAAAEAAAAAQAAAsgAAAAFAAAAAQAAAskAAAAEAAAAAQAAAswAAAAFAAAAAQAAAs0AAAAEAAAAAQAAAs8AAAAFAAAAAQAAAtAAAAAEAAAAAQAAAtIAAAAFAAAAAQAAAtMAAAAEAAAAAQAAAtUAAAAFAAAAAQAAAtYAAAAEAAAAAQAAAtkAAAAFAAAAAQAAAtoAAAAEAAAAAQAAAtwAAAAFAAAAAQAAAt0AAAAEAAAAAQAAAt8AAAAFAAAAAQAAAuAAAAAEAAAAAQAAAuMAAAAFAAAAAQAAAuQAAAAEAAAAAQAAAuYAAAAFAAAAAQAAAucAAAAEAAAAAQAAAukAAAAFAAAAAQAAAuoAAAAEAAAAAQAAAuwAAAAFAAAAAQAAAu0AAAAEAAAAAQAAAvAAAAAFAAAAAQAAAvEAAAAEAAAAAQAAAvMAAAAFAAAAAQAAAvQAAAAEAAAAAQAAAvYAAAAFAAAAAQAAAvcAAAAEAAAAAQAAAvkAAAAFAAAAAQAAAvoAAAAEAAAAAQAAAv0AAAAFAAAAAQAAAv4AAAAEAAAAAQAAAwAAAAAFAAAAAQAAAwEAAAAEAAAAAQAAAwMAAAAFAAAAAQAAAwQAAAAEAAAAAQAAAwYAAAAFAAAAAQAAAwcAAAAEAAAAAQAAAwoAAAAFAAAAAQAAAwsAAAAEAAAAAQAAAw0AAAAFAAAAAQAAAw4AAAAEAAAAAQAAAxAAAAAFAAAAAQAAAxEAAAAEAAAAAQAAAxMAAAAFAAAAAQAAAxQAAAAEAAAAAQAAAxcAAAAFAAAAAQAAAxgAAAAEAAAAAQAAAxoAAAAFAAAAAQAAAxsAAAAEAAAAAQAAAx0AAAAFAAAAAQAAAx4AAAAEAAAAAQAAAyAAAAAFAAAAAQAAAyEAAAAEAAAAAQAAAyQAAAAFAAAAAQAAAyUAAAAEAAAAAQAAAycAAAAFAAAAAQAAAygAAAAEAAAAAQAAAyoAAAAFAAAAAQAAAysAAAAEAAAAAQAAAy0AAAAOAAAAAQAAAy4AAAADAAAAAQAAAy8AAAAFAAAAAQAAAzAAAAAEAAAAAQAAAzEAAAAOAAAAAQAAAzIAAAAEAAAAAQAAAzQAAAAKAAAAAQAAAzUAAAABAAAAAQAAAzYAAAAKAAAAAQAAAzcAAAAFAAAAAQAAAzgAAAAJAAAAAQAAAzkAAAADAAAAAQAAAzoAAAAFAAAAAQAAAzsAAAAEAAAAAQAAAz0AAAAFAAAAAQAAAz4AAAAEAAAAAQAAAz8AAAANAAAAAQAAA0AAAAAEAAAAAQAAA0IAAAAFAAAAAQAAA0MAAAANAAAAAQAAA0QAAAAFAAAAAQAAA0UAAAADAAAAAQAAA0YAAAAIAAAAAQAAA0cAAAAEAAAAAQAAA0gAAAABAAAAAQAAA0kAAAAEAAAAAQAAA0oAAAAFAAAAAQAAA0sAAAAEAAAAAQAAA00AAAAFAAAAAQAAA04AAAAEAAAAAQAAA1AAAAAFAAAAAQAAA1EAAAAEAAAAAQAAA1MAAAAFAAAAAQAAA1QAAAAEAAAAAQAAA1cAAAAFAAAAAQAAA1gAAAAEAAAAAQAAA1oAAAAFAAAAAQAAA1sAAAAEAAAAAQAAA10AAAAFAAAAAQAAA14AAAAEAAAAAQAAA2AAAAAFAAAAAQAAA2EAAAAEAAAAAQAAA2QAAAAFAAAAAQAAA2UAAAAEAAAAAQAAA2cAAAAFAAAAAQAAA2gAAAAEAAAAAQAAA2oAAAAFAAAAAQAAA2sAAAAEAAAAAQAAA24AAAAFAAAAAQAAA28AAAAEAAAAAQAAA3EAAAAFAAAAAQAAA3IAAAAEAAAAAQAAA3QAAAAFAAAAAQAAA3UAAAAEAAAAAQAAA3cAAAAFAAAAAQAAA3gAAAAMAAAAAQAAPKhzdHN6AAAAAAAAAAAAAA8lAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABUAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABUAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABUAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABUAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFQAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAABUAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAVAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAABAAAAAQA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AMdzAADHxgAAx+sAAMgJAADIJwAAyEUAAMhnAADIhQAAyKMAAMjFAADI9AAAyRsAAMk9AADJWwAAyXkAAMmbAADJuQAAydcAAMn1AADKFwAAyj8AAMpdAADKfwAAyp0AAMq7AADK3QAAyzEAAMtSAADLcAAAy5IAAMuwAADLzgAAy/AAAMwOAADMLAAAzE4AAMx1AADMkwAAzLUAAMzTAADM8QAAzQ8AAM0xAADNTwAAzW0AAM2ZAADNtwAAzdUAAM33AADOFQAAzjMAAM6KAADOqwAAzskAAM7nAADPCQAAzycAAM9FAADPZwAAz4UAAM+jAADPzgAAz+wAANAKAADQLAAA0EoAANBoAADQhgAA0KgAANDXAADQ/wAA0SEAANE/AADRXQAA0X8AANGdAADR8QAA0hYAANI0AADSUgAA0nAAANKSAADSsAAA0s4AANLwAADTDgAA0zUAANNXAADTdQAA05MAANO1AADT0wAA0/EAANQPAADUMQAA1FkAANR3AADUmQAA1LcAANTVAADU9wAA1UoAANVrAADViQAA1asAANXJAADV5wAA1gkAANYnAADWRQAA1mcAANaOAADWrAAA1s4AANbsAADXCgAA1ygAANdKAADXaAAA14YAANeyAADX0AAA1+4AANgQAADYLgAA2EwAANikAADYxQAA2OMAANkSAADZNAAA2VIAANlwAADZkgAA2bAAANnOAADZ+QAA2hcAANo1AADaVwAA2nUAANqTAADasQAA2tMAANrxAADbGQAA2zsAANtZAADbdwAA25kAANu3AADcCgAA3C8AANxNAADcawAA3IkAANyrAADcyQAA3OcAAN0JAADdJwAA3U4AAN1wAADdjgAA3awAAN3KAADd7AAA3goAAN4oAADeSgAA3nIAAN6QAADesgAA3tAAAN7uAADfEAAA32QAAN+FAADfowAA38UAAN/jAADgAQAA4CMAAOBBAADgXwAA4IEAAOCoAADgxgAA4PkAAOEXAADhNQAA4VMAAOF1AADhkwAA4bEAAOHdAADh+wAA4hkAAOI7AADiWQAA4ncAAOLOAADi7wAA4w0AAOMrAADjTQAA42sAAOOJAADjqwAA48kAAOPnAADkEgAA5DAAAOROAADkcAAA5I4AAOSsAADkygAA5OwAAOUKAADlMgAA5VQAAOVyAADlkAAA5bIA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/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm8BGCAHARggBwEYIAcBGCAHAAAACgGeGCaIf/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhitSH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4ZDUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm8BGCAHARggBwEYIAcBGCAHAAAACgGeKUWiH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBninMkh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBninskh//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4qLJIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAUQZorCbUCAtrRMpgBD//94QAA7oEBGCAHARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUlARggBwEYIAfeAgBMYXZjNjIuMjguMTAwAAIwQA4BGCAHAAAACgGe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AAAKAZ467NIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAAQGWIgIAAv//+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm4BGCAHARggBwEYIAcBGCAHAAAACgGeGCaIf/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUk3gIATGF2YzYyLjI4LjEwMAACMEAOARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjNSH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAATQZoaSTUCAtEymBBP//6eEAAPmAEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKWWiH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUlARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJvARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6AARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46zNIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAAQGWIgIAAv//+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm4BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm4BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAfeAgBMYXZjNjIuMjguMTAwAAIwQA4BGCAHAAAACgGeKcySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBninskh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAUQZorCbUCAtrRMpgBD//94QAA7oABGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjqEqIf/AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAA/ZYiBAAL//ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyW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AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhitSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhjNSH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJQEYIAfeAgBMYXZjNjIuMjguMTAwAAIwQA4BGCAHARggBwAAAAoBnhkNSH//AAUlARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbgEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugAEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAEBliICAAL///ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpdARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJuARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUlARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJvARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm8BGCAHARggBwEYIAcBGCAHAAAACgGeGCaIf/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhitSH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4ZDUh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm4BGCAHARggBwEYIAcBGCAHAAAACgGeKUWiH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBninMkh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBninskh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggB94CAExhdmM2Mi4yOC4xMDAAAjBADgAAAAoBnioskh//AAUlARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugAEYIAcBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAEBliICAAL///ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpcARggBwEYIAcBGCAHARggBwEYIAcAAAANQZoJLYgn//6eEAAPmQEYIAcBGCAHARggBwEYIAcAAAAKQZ4QhxBL/wACbgEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGGaIf/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUlARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbgEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm8BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm8BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBninMkh//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4qLJIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6BARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnjpkqIf/AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46zNIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ467NIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAAQGWIgIAAv//+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm8BGCAH3gIATGF2YzYyLjI4LjEwMAACMEAOARggBwEYIAcAAAAKAZ4YJoh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGEaIf/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGGaIf/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjNSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAATQZoaSTUCAtEymBBP//6eEAAPmQEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKWWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUlARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5gBGCAHARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6BARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46zNIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHAAAAQGWIgIAAv//+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm8BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm8BGCAHARggBwEYIAfeAgBMYXZjNjIuMjguMTAwAAIwQA4BGCAHAAAACgGeKUWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKWWiH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBninskh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAUQZorCbUCAtrRMpgBD//94QAA7oEBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjqEqIf/AAUkARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAA/ZYiBAAL//ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpdARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6AARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHAAAAQGWIgIAAv//+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGlwBGCAHARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5gBGCAHARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJvARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6BARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJN4CAExhdmM2Mi4yOC4xMDAAAjBADgEYIAcBGCAHARggBwAAAAoBnjqEqIf/AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ467NIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAA/ZYiBAAL//ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpdARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJvARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUkARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugAEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAEBliICAAL///ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpcARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJvARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6BARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHAAAAP2WIgQAC//7mwPmWUbTt/rpq5/Q7SLlJeKTDK3g+nEAy5DQ8ufAAJ6lOvcXEQixXC2AiwAAB0Q2ICtlMlm8aXQEYIAcBGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5gBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm4BGCAHARggBwEYIAcBGCAHAAAACgGeGCaIf/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGEaIf/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUlARggBwEYIAfeAgBMYXZjNjIuMjguMTAwAAIwQA4BGCAHAAAACgGeGK1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUkARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUlARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUlARggBwEYIAcBGCAHARggBwAAAEBliICAAL///ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpcARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJvARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUkARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+ZARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJvARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugAEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm4BGCAHARggBwEYIAcBGCAHAAAACgGeGCaIf/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhitSH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4ZDUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm8BGCAHARggBwEYIAcBGCAHAAAACgGeKUWiH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBninMkh//AAUk3gIATGF2YzYyLjI4LjEwMAACMEAOARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUlARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAEBliICAAL///ubA+ZZRtO3+umrn9DtIuUl4pMMreD6cQDLkNDy58AAnqU69xcRCLFcLYCLAAAHRDYgK2UyWbxpdARggBwEYIAcBGCAHARggBwEYIAcAAAANQZoJLYgn//6eEAAPmAEYIAcBGCAHARggBwEYIAcAAAAKQZ4QhxBL/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YRoh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGGaIf/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGM1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUkARggBwEYIAcBGCAHARggBwAAABNBmhpJNQIC0TKYEE///p4QAA+YARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4pZaIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKgySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUlARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugAEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOszSH/8ABSQBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUlARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHAAAADUGaCS2IJ//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeEIcQS/8AAm4BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhmiH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4Y7Uh//wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSUBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHAAAACkGeIaXEEv8AAm4BGCAHARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBninMkh//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4qLJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6AARggBwEYIAcBGCAHARggBwAAAApBnjKksQ//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjpkqIf/AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ46hKiH/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ46zNIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ467NIf/wAFJQEYIAcBGCAH3gIATGF2YzYyLjI4LjEwMAACMEAOARggBwEYIAcAAABAZYiAgAC///7mwPmWUbTt/rpq5/Q7SLlJeKTDK3g+nEAy5DQ8ufAAJ6lOvcXEQixXC2AiwAAB0Q2ICtlMlm8aXQEYIAcBGCAHARggBwEYIAcAAAANQZoJLYgn//6eEAAPmAEYIAcBGCAHARggBwEYIAcAAAAKQZ4QhxBL/wACbgEYIAcBGCAHARggBwEYIAcAAAAKAZ4YJoh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGEaIf/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGGaIf/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGK1If/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnhjNSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhjtSH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhkNSH//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAATQZoaSTUCAtEymBBP//6eEAAPmAEYIAcBGCAHARggBwEYIAcAAAAKQZ4hpcQS/wACbwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pRaIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKWWiH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKYWiH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeKcySH/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeKeySH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnioMkh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnioskh//AAUkARggBwEYIAcBGCAHARggBwAAABRBmisJtQIC2tEymAEP//3hAADugQEYIAcBGCAHARggBwEYIAcBGCAHAAAACkGeMqSxD/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeOmSoh/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOoSoh/8ABSUBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnjrs0h//AAUkARggBwEYIAcBGCAHARggBwAAAD9liIEAAv/+5sD5llG07f66auf0O0i5SXikwyt4PpxAMuQ0PLnwACepTr3FxEIsVwtgIsAAAdENiArZTJZvGl0BGCAHARggBwEYIAcBGCAHARggBwAAAA1BmgktiCf//p4QAA+YARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJvARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUkARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4phaIf/wAFJQAAAAoBninMkh//AAUlAAAACgGeKeySH/8ABSQBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAHARggBwEYIAcBGCAHAAAAFEGaKwm1AgLa0TKYAQ///eEAAO6AARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcAAAAKQZ4ypLEP/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ46ZKiH/wAFJQAAAAoBnjqEqIf/AAUkAAAACgGeOszSH/8ABSUBGCAHARggBwEYIAcBGCAHAAAACgGeOuzSH/8ABSUBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcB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mgktiCn//qeEAAP8ARggBwEYIAcBGCAHARggBwAAAApBnhCHEEv/AAJvARggBwEYIAcBGCAHARggBwAAAAoBnhgmiH//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnhhGiH//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4YZoh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YrUh//wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4YzUh//wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeGO1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAACgGeGQ1If/8ABSQBGCAHARggBwEYIAcBGCAHAAAAE0GaGkk1AgLRMpgQT//+nhAAD5kBGCAHARggBwEYIAcBGCAHARggBwAAAApBniGlxBL/AAJuARggBwEYIAcBGCAHARggBwAAAAoBnilFoh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnilloh//AAUlARggBwEYIAcBGCAHARggBwAAAAoBnimFoh//AAUkARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ4pzJIf/wAFJQEYIAcBGCAHARggBwEYIAcAAAAKAZ4p7JIf/wAFJAEYIAcBGCAHARggBwEYIAcAAAAKAZ4qDJIf/wAFJQEYIAcBGCAHARggBwEYIAcBGCAHAAAACgGeKiySH/8ABSUBGCAH3gIATGF2YzYyLjI4LjEwMAACMEAOARggBwEYIAcAAAAUQZorCbUCAtrRMpgBD//94QAA7oABGCAHARggBwEYIAcBGCAHAAAACkGeMqSxBH8AA1IBGCAHARggBwEYIAcBGCAHARggBwAAAAoBnjpkqIf/AAUlARggBwEYIAcBGCAHARggBwAAAAoBnjqEqIf/AAUkARggBwEYIAcBGCAHARggBwAAAAoBnjrM0h//AAUlARggBwEYIAcBGCAHARggBwEYIAcAAAAKAZ467NIf/wAFJAEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBw=="


# ---------------------------------------------------------------------------
# Home shelf user data. One block; the only
# hooks elsewhere are the `home_shelf_*` calls at the top of handle_get /
# handle_post.
#
#   * POST /UserItems/{id}/UserData?userId= (Jellyfin 10.9+ UpdateItemUserData)
#     applies PlaybackPositionTicks (0 drops the item from /Items/Resume;
#     LastPlayedDate, if sent, dates a non-zero position),
#     Played and IsFavorite from the body; other fields are ignored. Answers
#     the item's UserData.
#   * GET /UserItems/{id}/UserData?userId= answers the item's UserData.
# ---------------------------------------------------------------------------

def home_shelf_get(handler, path, qs):
    m = re.fullmatch(r"UserItems/([^/]+)/UserData", path, re.I)
    if not m:
        return False
    item_id = m.group(1)
    if item_id not in ITEMS:
        handler.send_json({"error": "no such item"}, 404)
        return True
    handler.send_json(user_data(item_id))
    return True


def home_shelf_post(handler, path, qs):
    m = re.fullmatch(r"UserItems/([^/]+)/UserData", path, re.I)
    if not m:
        return False
    item_id = m.group(1)
    if item_id not in ITEMS:
        handler.send_json({"error": "no such item"}, 404)
        return True
    body = handler.read_body_json()
    now = time.strftime("%Y-%m-%dT%H:%M:%S.0000000Z", time.gmtime())
    with _STATE_LOCK:
        ticks = body.get("PlaybackPositionTicks")
        if isinstance(ticks, int):
            if ticks <= 0:
                STATE["positions"].pop(item_id, None)
            else:
                STATE["positions"][item_id] = (ticks, body.get("LastPlayedDate") or now)
        if isinstance(body.get("Played"), bool):
            (STATE["played"].add if body["Played"] else STATE["played"].discard)(item_id)
        if isinstance(body.get("IsFavorite"), bool):
            (STATE["favorites"].add if body["IsFavorite"] else STATE["favorites"].discard)(item_id)
    handler.send_json(user_data(item_id))
    return True


# ---------------------------------------------------------------------------
# Test reset block. Mock-only; no Jellyfin equivalent.
#   * POST /Mock/Reset puts every piece of mutable state (resume positions,
#     played, favorites, display prefs, Quick Connect polls, Live TV streams
#     and counters) back to how the mock started. UI test classes call it
#     in setUp, so a test sees the seeded catalog no matter what ran before
#     it on the same server. scripts/test-all.sh shares one mock between the
#     iOS and tvOS UI suites, and the iOS MockPlaybackUITests leave ep-101
#     past its 3 s seed position.
# ---------------------------------------------------------------------------
import copy as _reset_copy

_INITIAL_STATE = _reset_copy.deepcopy(STATE)
_INITIAL_LIVE_STATE = _reset_copy.deepcopy(LIVE_STATE)


def mock_reset_post(handler, path):
    if not re.fullmatch(r"Mock/Reset", path, re.I):
        return False
    with _STATE_LOCK:
        STATE.clear()
        STATE.update(_reset_copy.deepcopy(_INITIAL_STATE))
        LIVE_STATE.clear()
        LIVE_STATE.update(_reset_copy.deepcopy(_INITIAL_LIVE_STATE))
    handler.send_empty(204)
    return True


if __name__ == "__main__":
    main()
