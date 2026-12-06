#!/usr/bin/env python3
"""Writes the query parameter and body field names Silo's OpenAPI declares for the routes
Sodalite calls, and which of them are required, to SodaliteTests/Fixtures/Silo/openapi-params.json,
and the properties of the nested playback start body schemas to openapi-schemas.json.

Silo answers any parameter it does not declare with 422 unknown_parameter, and refuses a body
key a schema does not declare at any depth (additionalProperties: false), so
SiloQueryEncodingTests and SiloPlaybackTests check every request Sodalite builds against these
lists. Run it again when Silo's contract moves or Sodalite calls a new route:

    python3 Scripts/silo-openapi-params.py /path/to/silo/server/contracts/api/v2/openapi.json
"""

import json
import os
import sys

# The operations Sodalite sends. Add the id here when a new route is called.
OPERATIONS = [
    "listUserLibraries",
    "queryCatalogItems",
    "getCatalogItem",
    "listSeriesSeasons",
    "listCatalogItemEpisodes",
    "listSimilar",
    "getCatalogItemBoxSet",
    "getCatalogBoxSet",
    "listPeople",
    "getCatalogFilters",
    "getCatalogSearchCapabilities",
    "listHomeSections",
    "listCatalogItems",
    "getCalendar",
    "addFavorite",
    "deleteFavorite",
    "markWatched",
    "unmarkWatched",
    "setRating",
    "deleteRating",
    "clearResumePosition",
    "dismissHomeItem",
    "undismissHomeItem",
    "getWatchState",
    "getPlaybackCapabilities",
    "startPlayback",
    "updatePlaybackProgress",
    "stopPlayback",
    "getWatchTrickplay",
    "getItemMarkers",
    "listStoredSubtitles",
    "searchSubtitles",
    "downloadSubtitle",
    "getViewerSubtitleMetadata",
    "deleteStoredSubtitle",
    "getThemeSongsCapability",
    "createThemeSongPlayback",
    "getDownloadCapability",
    "createDownloads",
    "listDownloads",
    "reportDownloadStatus",
    "deleteDownload",
    "downloadFile",
    "getDownloadManifest",
    "prepareDownloadAgain",
    "getDownloadSubtitle",
    "getDownloadArtwork",
    "syncProgress",
    "updateAdminItemMetadata",
    "searchAdminItemMatches",
    "applyAdminItemMatch",
    "refreshAdminItemMetadata",
]

# The start body is checked one object at a time; these are the schemas it nests.
SCHEMAS = [
    "PlaybackStartBody",
    "ClientCodecCapabilitiesV3",
    "HDRCapabilitiesV3",
    "ClientPlaybackContextV3",
    "DeviceContextV3",
    "OutputContextV3",
    "DeliveryCapabilityV3",
    "DeliverySubtitleCapabilitiesV3",
    "ClientCapabilities",
    "ProgressSyncItem",
]

PREFIX = "/api/v2/"


def resolve(spec, node):
    while "$ref" in node:
        parts = node["$ref"].lstrip("#/").split("/")
        node = spec
        for part in parts:
            node = node[part]
    return node


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    with open(sys.argv[1], encoding="utf-8") as handle:
        spec = json.load(handle)

    found = {}
    for path, item in spec["paths"].items():
        shared = item.get("parameters", [])
        for method, operation in item.items():
            if not isinstance(operation, dict) or operation.get("operationId") not in OPERATIONS:
                continue
            params = [resolve(spec, p) for p in shared + operation.get("parameters", [])]
            body = (operation.get("requestBody", {}).get("content", {})
                    .get("application/json", {}).get("schema"))
            body_schema = resolve(spec, body) if body else {}
            body_fields = sorted(body_schema.get("properties", {}).keys())
            found[operation["operationId"]] = {
                "method": method.upper(),
                "path": path[len(PREFIX):] if path.startswith(PREFIX) else path,
                "query": sorted(p["name"] for p in params if p["in"] == "query"),
                "body": body_fields,
                "requiredQuery": sorted(p["name"] for p in params if p["in"] == "query" and p.get("required")),
                "requiredBody": sorted(body_schema.get("required", [])),
            }

    missing = [name for name in OPERATIONS if name not in found]
    if missing:
        sys.exit("not in the contract: " + ", ".join(missing))

    fixtures = os.path.join(os.path.dirname(__file__), "..", "SodaliteTests", "Fixtures", "Silo")
    out = os.path.join(fixtures, "openapi-params.json")
    with open(out, "w", encoding="utf-8") as handle:
        json.dump({name: found[name] for name in sorted(found)}, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print("wrote", os.path.normpath(out))

    schemas = {}
    for name in SCHEMAS:
        schema = spec["components"]["schemas"][name]
        schemas[name] = {
            "properties": sorted(schema.get("properties", {}).keys()),
            "required": sorted(schema.get("required", [])),
        }
    out = os.path.join(fixtures, "openapi-schemas.json")
    with open(out, "w", encoding="utf-8") as handle:
        json.dump(schemas, handle, indent=2, sort_keys=True)
        handle.write("\n")
    print("wrote", os.path.normpath(out))


if __name__ == "__main__":
    main()
