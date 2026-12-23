#!/usr/bin/env python3
"""Contract smoke test: replay the app's main GET calls against a real server.

Why: four Jellyfin server changes reached the app without a failing test (Items/Filters going empty,
includeSegmentTypes as one comma value, HasPassword, api_key -> ApiKey). The
mock answers the old shapes, so only the real server can catch drift. This
script sends the same GETs the app sends (same paths, same query shapes as
MovieTime/Core/JellyfinClient.swift), as each named user, and flags:

  FAIL   a non-2xx answer, or a body that isn't the JSON shape the app decodes
  EMPTY  a list that should not be empty on a real library (Views, genres,
         library rows, a series' episodes, ...)
  ok     everything else (lists that may legitimately be empty, e.g. Resume)

It is READ-ONLY: GET requests only. No favorites, watch state, playback
reports or preference writes. PlaybackInfo (a POST) is not replayed.

Usage:
    JELLYFIN_API_KEY=... python3 scripts/jellyfin_smoke.py [--url URL] [--user NAME ...]

    --url      server base (default $JELLYFIN_URL or http://media-server.local:8096)
    --user     user NAME to replay as; repeatable (default: every user)
    --api-key-file PATH   read the key from a file instead of the env var

The key is an admin API key (never commit it).
It is sent as the MediaBrowser Authorization header, and the app's `userId`
query scopes each call to the named user, so parental policy applies as it
does in the app. Against the mock: --url http://127.0.0.1:8097 with
JELLYFIN_API_KEY=demo-token.

Exit status: 0 when nothing FAILed or came back EMPTY, 1 otherwise.
"""

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

# Must match JellyfinClient.defaultFields.
DEFAULT_FIELDS = ("Overview,Genres,Tags,OfficialRating,RunTimeTicks,UserData,"
                  "PrimaryImageAspectRatio,ChildCount,RecursiveItemCount,DateCreated,Taglines")
SEGMENT_TYPES = ["Intro", "Outro", "Recap", "Preview", "Commercial"]
TYPES_FOR_COLLECTION = {"movies": "Movie", "tvshows": "Series", "homevideos": "Video",
                        "boxsets": "BoxSet"}


class Smoke:
    def __init__(self, base, key):
        self.base = base.rstrip("/")
        self.key = key
        self.results = []  # (status, user, label, detail)

    def get(self, path, params=()):
        query = urllib.parse.urlencode(list(params), doseq=True)
        url = "%s/%s%s" % (self.base, path, "?" + query if query else "")
        request = urllib.request.Request(url, headers={
            "Authorization": 'MediaBrowser Client="FinletSmoke", Device="smoke", '
                             'DeviceId="finlet-smoke", Version="1", Token="%s"' % self.key,
            "Accept": "application/json",
        })
        started = time.time()
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                body, status = response.read(), response.status
        except urllib.error.HTTPError as error:
            body, status = error.read(), error.code
        except (urllib.error.URLError, OSError) as error:
            return None, None, time.time() - started, str(error)
        elapsed = time.time() - started
        if not 200 <= status < 300:
            return status, None, elapsed, body[:200].decode("utf-8", "replace")
        try:
            return status, json.loads(body) if body else None, elapsed, ""
        except ValueError:
            return status, None, elapsed, "not JSON"

    def check(self, user, label, path, params=(), shape="items", must_have=False):
        """shape: items (ItemsResult) | array | object | filters2 | filters | any."""
        status, body, elapsed, error = self.get(path, params)
        ms = "%5.0fms" % (elapsed * 1000)
        if status is None or not 200 <= status < 300:
            self.results.append(("FAIL", user, label, "%s %s %s" % (status, ms, error)))
            return None
        count = None
        if shape == "items":
            if not isinstance(body, dict) or not isinstance(body.get("Items"), list):
                self.results.append(("FAIL", user, label, "%s no Items list" % ms))
                return None
            count = len(body["Items"])
        elif shape == "array":
            if not isinstance(body, list):
                self.results.append(("FAIL", user, label, "%s not an array" % ms))
                return None
            count = len(body)
        elif shape in ("filters2", "filters"):
            genres = body.get("Genres") if isinstance(body, dict) else None
            if not isinstance(genres, list):
                self.results.append(("FAIL", user, label, "%s no Genres list" % ms))
                return None
            count = len(genres)
        elif shape == "object" and not isinstance(body, dict):
            self.results.append(("FAIL", user, label, "%s not an object" % ms))
            return None
        detail = ms if count is None else "%s %d" % (ms, count)
        status_word = "EMPTY" if (must_have and count == 0) else "ok"
        self.results.append((status_word, user, label, detail))
        return body

    def image_status(self, path, params=()):
        """Status of an image fetch (not JSON, so not through `get`)."""
        query = urllib.parse.urlencode(list(params))
        url = "%s/%s?%s" % (self.base, path, query)
        request = urllib.request.Request(url, headers={
            "Authorization": 'MediaBrowser Token="%s"' % self.key})
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.status
        except urllib.error.HTTPError as error:
            return error.code
        except (urllib.error.URLError, OSError):
            return None

    def info(self, user, label, detail):
        self.results.append(("info", user, label, detail))


def first(items, predicate=lambda _: True):
    return next((item for item in items if predicate(item)), None)


def replay_user(smoke, user):
    uid, name = user["Id"], user["Name"]
    scope = [("userId", uid)]

    views = smoke.check(name, "Views", "Users/%s/Views" % uid, must_have=True)
    facet_params = scope + [("IncludeItemTypes", "Movie,Series,Video"), ("Recursive", "true")]
    modern = smoke.check(name, "Items/Filters2 genres", "Items/Filters2", facet_params,
                         shape="filters2", must_have=True)
    legacy = smoke.check(name, "Items/Filters (legacy fallback)", "Items/Filters",
                         facet_params, shape="filters")
    if legacy is not None and modern is not None and not legacy.get("Genres") and modern.get("Genres"):
        smoke.info(name, "Items/Filters", "legacy route empty while Filters2 is not (expected on 12.4)")
    smoke.check(name, "Resume", "Users/%s/Items/Resume" % uid, [("Fields", DEFAULT_FIELDS)])
    smoke.check(name, "Latest", "Users/%s/Items/Latest" % uid,
                [("Limit", "16"), ("IncludeItemTypes", "Movie,Series"), ("Fields", DEFAULT_FIELDS)],
                shape="array", must_have=True)
    smoke.check(name, "NextUp", "Shows/NextUp", scope + [("Fields", DEFAULT_FIELDS)])
    smoke.check(name, "Favorites (IsFavorite=true)", "Items", scope + [
        ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Episode,Video,BoxSet"),
        ("SortBy", "SortName"), ("IsFavorite", "true"),
        ("CollapseBoxSetItems", "false"), ("Fields", DEFAULT_FIELDS)])

    movie = series = None
    for view in (views or {}).get("Items", []):
        types = TYPES_FOR_COLLECTION.get(view.get("CollectionType"))
        if not types:
            continue
        rows = smoke.check(name, "Home row: New in %s" % view["Name"], "Items", [
            ("ParentId", view["Id"]), ("userId", uid), ("Recursive", "true"),
            ("IncludeItemTypes", types), ("SortBy", "DateCreated,SortName"),
            ("SortOrder", "Descending,Ascending"), ("Limit", "20"),
            ("CollapseBoxSetItems", "false"), ("Fields", DEFAULT_FIELDS)])
        items = (rows or {}).get("Items", [])
        if rows is not None and not items:
            # A library can genuinely hold nothing of its type (a folder-only
            # "Streams" library on my server); the app drops empty rows.
            smoke.info(name, "Home row: New in %s" % view["Name"], "library has no %s items" % types)
        movie = movie or first(items, lambda i: i.get("Type") == "Movie")
        series = series or first(items, lambda i: i.get("Type") == "Series")

    genres = [g.get("Name") if isinstance(g, dict) else g for g in (modern or {}).get("Genres", [])]
    if genres:
        smoke.check(name, "Genre row: %s" % genres[0], "Items", scope + [
            ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Video"),
            ("Genres", genres[0]), ("SortBy", "SortName"), ("Limit", "20"),
            ("CollapseBoxSetItems", "false"), ("Fields", DEFAULT_FIELDS)], must_have=True)
    smoke.check(name, "Search 'the'", "Items", scope + [
        ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Video"),
        ("SortBy", "SortName"), ("searchTerm", "the"),
        ("CollapseBoxSetItems", "false"), ("Fields", DEFAULT_FIELDS)], must_have=True)

    if movie:
        mid = movie["Id"]
        full = smoke.check(name, "Item (full dto)", "Users/%s/Items/%s" % (uid, mid), shape="object")
        smoke.check(name, "Similar", "Items/%s/Similar" % mid,
                    scope + [("limit", "12"), ("Fields", DEFAULT_FIELDS)])
        smoke.check(name, "SpecialFeatures", "Items/%s/SpecialFeatures" % mid, scope, shape="array")
        smoke.check(name, "LocalTrailers", "Items/%s/LocalTrailers" % mid, scope, shape="array")
        smoke.check(name, "ThemeMedia", "Items/%s/ThemeMedia" % mid,
                    scope + [("InheritFromParent", "true")], shape="object")
        if full:
            people = full.get("People") or []
            studios = full.get("Studios") or []
            if people:
                smoke.check(name, "Person page (PersonIds)", "Items", scope + [
                    ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Video"),
                    ("SortBy", "PremiereDate,SortName"), ("SortOrder", "Descending,Ascending"),
                    ("PersonIds", people[0]["Id"]), ("CollapseBoxSetItems", "false"),
                    ("Fields", DEFAULT_FIELDS)], must_have=True)
            if studios:
                smoke.check(name, "Studio page (StudioIds)", "Items", scope + [
                    ("Recursive", "true"), ("IncludeItemTypes", "Movie,Series,Video"),
                    ("SortBy", "PremiereDate,SortName"), ("SortOrder", "Descending,Ascending"),
                    ("StudioIds", studios[0]["Id"]), ("CollapseBoxSetItems", "false"),
                    ("Fields", DEFAULT_FIELDS)], must_have=True)
            missing = [f for f in ("Taglines", "CommunityRating", "Studios", "RemoteTrailers",
                                   "LocalTrailerCount") if f not in full]
            if missing:
                smoke.info(name, "Item (full dto)", "fields absent on %s: %s"
                           % (movie.get("Name"), ", ".join(missing)))
        status = smoke.image_status("Items/%s/Images/Primary" % mid, [("fillWidth", "300")])
        verdict = "ok" if status == 200 else ("info" if status == 404 else "FAIL")
        smoke.results.append((verdict, name, "Image (Primary)", str(status)))

    if series:
        episodes = smoke.check(name, "Episodes of %s" % series["Name"], "Shows/%s/Episodes" % series["Id"],
                               scope + [("Fields", "Overview,RunTimeTicks,UserData")], must_have=True)
        episode = first((episodes or {}).get("Items", []))
        if episode:
            smoke.check(name, "MediaSegments (repeated types)", "MediaSegments/%s" % episode["Id"],
                        [("includeSegmentTypes", t) for t in SEGMENT_TYPES])

    smoke.check(name, "DisplayPreferences", "DisplayPreferences/usersettings",
                [("userId", uid), ("client", "MovieTime")], shape="object")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--url", default=os.environ.get("JELLYFIN_URL", "http://media-server.local:8096"))
    parser.add_argument("--user", action="append", default=[])
    parser.add_argument("--api-key-file")
    args = parser.parse_args()

    key = os.environ.get("JELLYFIN_API_KEY", "")
    if args.api_key_file:
        with open(args.api_key_file) as handle:
            key = handle.read().strip()
    if not key:
        sys.exit("set JELLYFIN_API_KEY (or --api-key-file)")

    smoke = Smoke(args.url, key)
    status, info, _, error = smoke.get("System/Info/Public")
    if status != 200:
        sys.exit("server did not answer System/Info/Public: %s %s" % (status, error))
    print("Server %s, Jellyfin %s" % (info.get("ServerName"), info.get("Version")))
    smoke.check("-", "QuickConnect/Enabled", "QuickConnect/Enabled", shape="any")

    status, users, _, error = smoke.get("Users")
    if status != 200 or not isinstance(users, list):
        sys.exit("GET /Users failed (an admin API key is needed): %s %s" % (status, error))
    wanted = set(args.user)
    chosen = [u for u in users if not wanted or u.get("Name") in wanted]
    if wanted - {u.get("Name") for u in chosen}:
        sys.exit("unknown user(s): %s" % ", ".join(sorted(wanted - {u.get("Name") for u in chosen})))

    for user in chosen:
        replay_user(smoke, user)

    width = max(len(label) for _, _, label, _ in smoke.results)
    for status_word, user, label, detail in smoke.results:
        print("%-5s  %-10s  %-*s  %s" % (status_word, user, width, label, detail))
    bad = [r for r in smoke.results if r[0] in ("FAIL", "EMPTY")]
    print("\n%d checks, %d FAIL, %d EMPTY" % (
        len(smoke.results),
        sum(1 for r in bad if r[0] == "FAIL"), sum(1 for r in bad if r[0] == "EMPTY")))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
