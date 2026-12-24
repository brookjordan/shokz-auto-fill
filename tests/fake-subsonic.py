#!/usr/bin/env python3
"""A stand-in for Navidrome, so the installer and fill logic can be tested without a server.

    fake-subsonic.py ok <port>       answers 200 with subsonic status "ok" + playlists/tracks
    fake-subsonic.py many <port>     like ok, but returns 24 playlists (>15 threshold)
    fake-subsonic.py failed <port>   answers 200 with subsonic status "failed"
    fake-subsonic.py hang <port>     accepts the connection and never replies

The hang mode exists because "the server accepted the connection and then sent
nothing" is a distinct failure from "nothing is listening", and the installer's
diagnostics are supposed to tell them apart.
"""

import http.server
import json
import socket
import sys
import urllib.parse

BASE_PLAYLISTS = [
    {"id": "pl-gym-1", "name": "gym 1", "songCount": 88},
    {"id": "pl-gym-mot", "name": "Gym Motivation - Rock, Metal & Indie", "songCount": 12},
    {"id": "pl-pump", "name": "pumpin'", "songCount": 5},
    {"id": "pl-run", "name": "running", "songCount": 6},
    {"id": "pl-empty", "name": "Empty List", "songCount": 0},
]

PLAYLIST_ENTRIES = {
    "pl-gym-1": [{"id": f"g1-{i:02d}", "title": f"Gym One {i}"} for i in range(1, 9)],
    "pl-gym-mot": [{"id": f"gym-{i:02d}", "title": f"Gym Track {i}"} for i in range(1, 13)],
    "pl-pump": [{"id": f"pump-{i:02d}", "title": f"Pump Track {i}"} for i in range(1, 6)],
    "pl-run": [{"id": f"run-{i:02d}", "title": f"Run Track {i}"} for i in range(1, 7)],
    "pl-empty": [],
}


def serve_http(mode, port):
    playlists = list(BASE_PLAYLISTS)
    if mode == "many":
        for idx in range(1, 20):
            playlists.append({"id": f"pl-extra-{idx:02d}", "name": f"Archive Mix {idx:02d}", "songCount": 20})

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            if mode not in ("ok", "many"):
                body = {
                    "subsonic-response": {
                        "status": "failed",
                        "version": "1.16.1",
                        "error": {"code": 40, "message": "Wrong username or password"},
                    }
                }
            elif parsed.path.endswith("/getPlaylists.view"):
                body = {
                    "subsonic-response": {
                        "status": "ok",
                        "version": "1.16.1",
                        "playlists": {"playlist": playlists},
                    }
                }
            elif parsed.path.endswith("/getPlaylist.view"):
                pid = (qs.get("id") or [""])[0]
                if pid in PLAYLIST_ENTRIES:
                    meta = next((p for p in playlists if p["id"] == pid), {"id": pid, "name": pid})
                    body = {
                        "subsonic-response": {
                            "status": "ok",
                            "version": "1.16.1",
                            "playlist": {
                                "id": pid,
                                "name": meta["name"],
                                "songCount": len(PLAYLIST_ENTRIES[pid]),
                                "entry": PLAYLIST_ENTRIES[pid],
                            },
                        }
                    }
                else:
                    body = {
                        "subsonic-response": {
                            "status": "failed",
                            "version": "1.16.1",
                            "error": {"code": 70, "message": "Playlist not found"},
                        }
                    }
            elif parsed.path.endswith("/getRandomSongs.view"):
                size = int((qs.get("size") or ["5"])[0])
                songs = [{"id": f"rnd-{i:02d}", "title": f"Random {i}"} for i in range(1, size + 1)]
                body = {
                    "subsonic-response": {
                        "status": "ok",
                        "version": "1.16.1",
                        "randomSongs": {"song": songs},
                    }
                }
            else:
                body = {"subsonic-response": {"status": "ok", "version": "1.16.1"}}
            raw = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, *args):
            pass

    http.server.HTTPServer(("127.0.0.1", port), Handler).serve_forever()


def serve_hang(port):
    sock = socket.socket()
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", port))
    sock.listen(5)
    held = []
    while True:
        conn, _ = sock.accept()
        held.append(conn)  # accepted, then deliberately never answered


if __name__ == "__main__":
    mode_arg, port_arg = sys.argv[1], int(sys.argv[2])
    if mode_arg == "hang":
        serve_hang(port_arg)
    else:
        serve_http(mode_arg, port_arg)
