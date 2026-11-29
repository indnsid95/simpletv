#!/usr/bin/env python3
"""SimpleTV (web test version)

Run:   python3 simpletv_web.py
Then your browser opens http://localhost:8765

This small helper talks to your provider for the browser (browsers can't
send the device ID to a portal themselves). Nothing to install: it only
uses what comes with Python 3.8+.
"""
import ast
import hashlib
import json
import os
import random
import re
import socket
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# Filled in automatically by the GitHub build.
WEB_BUILD = 0  # @@BUILD@@
DEFAULT_REPO = ""  # @@REPO@@

PORT = int(os.environ.get("SIMPLETV_PORT", "8765"))
LAN_PORT = int(os.environ.get("SIMPLETV_LAN_PORT", "8766"))   # home sharing (files)
DISC_PORT = int(os.environ.get("SIMPLETV_DISC_PORT", "8767"))  # home sharing (finding each other)
UPD_DIR = os.path.join(os.path.expanduser("~"), ".simpletv_updates")
PLATFORMS = ("android", "windows", "macos", "linux", "web")
CONFIG = os.path.join(os.path.expanduser("~"), ".simpletv_web.json")
DL_DIR = os.path.join(os.path.expanduser("~"), "Downloads", "SimpleTV")
UA = ("Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) "
      "MAG200 stbapp ver: 2 rev: 250 Safari/533.3")


# ---------------------------------------------------------------- settings

def load_cfg():
    try:
        with open(CONFIG, "r", encoding="utf-8") as f:
            c = json.load(f)
    except Exception:
        c = {}
    if not c.get("mac"):
        c["mac"] = "00:1A:79:" + ":".join("%02X" % random.randint(0, 255) for _ in range(3))
        save_cfg(c)
    return c


def save_cfg(c):
    try:
        with open(CONFIG, "w", encoding="utf-8") as f:
            json.dump(c, f)
    except Exception:
        pass


CFG = load_cfg()


class PortalError(Exception):
    pass


# ------------------------------------------------------------------ portal

class Portal:
    def __init__(self):
        self.lock = threading.Lock()
        self.endpoint = ""
        self.token = ""
        self.key = ""
        self.m3u = None  # dict when using an M3U link

    @staticmethod
    def looks_m3u(url):
        u = url.lower()
        return ".m3u" in u or "get.php" in u or "type=m3u" in u

    def headers(self):
        h = {
            "User-Agent": UA,
            "X-User-Agent": "Model: MAG250; Link: WiFi",
            "Referer": CFG.get("portal", ""),
            "Accept": "*/*",
            "Cookie": "mac=%s; stb_lang=en; timezone=Europe/London" % urllib.parse.quote(CFG.get("mac", "")),
        }
        if self.token:
            h["Authorization"] = "Bearer " + self.token
        return h

    def candidates(self):
        raw = CFG.get("portal", "").strip()
        if not raw.startswith(("http://", "https://")):
            raw = "http://" + raw
        u = urllib.parse.urlparse(raw)
        origin = "%s://%s" % (u.scheme, u.netloc)
        path = u.path.rstrip("/")
        out = []
        if path.endswith(".php"):
            out.append(origin + path)
        if path.endswith("/c"):
            base = path[:-2]
            out += [origin + base + "/server/load.php", origin + base + "/portal.php"]
        if "stalker_portal" in path:
            out.append(origin + "/stalker_portal/server/load.php")
        out += [origin + "/portal.php", origin + "/server/load.php", origin + "/stalker_portal/server/load.php"]
        seen, res = set(), []
        for x in out:
            if x not in seen:
                seen.add(x)
                res.append(x)
        return res

    def call(self, params, retry=True):
        if not self.endpoint:
            raise PortalError("Not connected")
        q = dict(params)
        q["JsHttpRequest"] = "1-xml"
        url = self.endpoint + "?" + urllib.parse.urlencode(q)
        req = urllib.request.Request(url, headers=self.headers())
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                body = r.read().decode("utf-8", "replace")
                status = r.status
        except urllib.error.HTTPError as e:
            status = e.code
            body = e.read().decode("utf-8", "replace") if e.fp else ""
        except Exception as e:
            raise PortalError("Can't reach your provider (%s)" % e)
        if (status in (401, 403) or "Authorization failed" in body) and retry:
            self.handshake()
            return self.call(params, retry=False)
        if status != 200:
            raise PortalError("Provider error (%s)" % status)
        try:
            d = json.loads(body)
        except Exception:
            raise PortalError("Provider sent an unexpected reply")
        if isinstance(d, dict) and "js" in d:
            return d["js"]
        return d

    def handshake(self):
        self.token = ""
        js = self.call({"type": "stb", "action": "handshake", "token": "", "prehash": "0"}, retry=False)
        if isinstance(js, dict) and js.get("token"):
            self.token = str(js["token"])

    def connect(self, force=False):
        with self.lock:
            key = CFG.get("portal", "") + "|" + CFG.get("mac", "")
            if not force and key == self.key and (self.token or self.m3u is not None):
                return
            self.token, self.endpoint, self.m3u = "", "", None
            if not CFG.get("portal"):
                raise PortalError("No provider link set")
            if self.looks_m3u(CFG["portal"]):
                self.load_m3u()
            else:
                last = None
                for ep in self.candidates():
                    try:
                        self.endpoint = ep
                        self.handshake()
                        if self.token:
                            try:
                                self.call({"type": "stb", "action": "get_profile", "hd": "1", "stb_type": "MAG250"}, retry=False)
                            except Exception:
                                pass
                            break
                    except Exception as e:
                        last = e
                if not self.token:
                    self.endpoint = ""
                    raise PortalError("Couldn't connect to your provider. Check the link, and make sure your "
                                      "provider has added this device ID: %s%s" % (CFG.get("mac"), "\n\n(%s)" % last if last else ""))
            self.key = key

    @staticmethod
    def clean(cmd):
        c = (cmd or "").strip()
        if " " in c and "://" not in c.split(" ", 1)[0]:
            c = c.split(" ", 1)[1].strip()
        return c

    def absurl(self, u):
        if not u or u.startswith("http"):
            return u or ""
        if not self.endpoint:
            return ""
        p = urllib.parse.urlparse(self.endpoint)
        return "%s://%s%s%s" % (p.scheme, p.netloc, "" if u.startswith("/") else "/", u)

    # live
    def live(self):
        self.connect()
        if self.m3u is not None:
            return {"genres": self.m3u["genres"], "channels": self.m3u["live"]}
        genres = []
        js = self.call({"type": "itv", "action": "get_genres"})
        for g in js if isinstance(js, list) else []:
            if isinstance(g, dict) and str(g.get("id")) != "*":
                genres.append({"id": str(g.get("id")), "title": str(g.get("title") or g.get("name") or "")})
        js = self.call({"type": "itv", "action": "get_all_channels"})
        data = js.get("data") if isinstance(js, dict) else js
        chans = []
        for c in data if isinstance(data, list) else []:
            if not isinstance(c, dict):
                continue
            try:
                num = int(c.get("number") or 0)
            except Exception:
                num = 0
            chans.append({"id": str(c.get("id")), "name": str(c.get("name") or ""), "number": num,
                          "cmd": str(c.get("cmd") or ""), "genre": str(c.get("tv_genre_id") or ""),
                          "logo": self.absurl(str(c.get("logo") or "")), "direct": False})
        chans.sort(key=lambda x: x["number"])
        return {"genres": genres, "channels": chans}

    def live_url(self, cmd, direct=False):
        if direct:
            return cmd
        self.connect()
        try:
            js = self.call({"type": "itv", "action": "create_link", "cmd": cmd, "series": "",
                            "forced_storage": "undefined", "disable_ad": "0", "download": "0"})
            if isinstance(js, dict) and js.get("cmd"):
                return self.clean(str(js["cmd"]))
        except Exception:
            pass
        return self.clean(cmd)

    def epg(self, ch_id):
        if self.m3u is not None:
            return []
        try:
            js = self.call({"type": "itv", "action": "get_short_epg", "ch_id": ch_id, "size": "4"})
        except Exception:
            return []
        out = []
        for e in js if isinstance(js, list) else []:
            if isinstance(e, dict):
                out.append({"title": str(e.get("name") or ""), "start": int(e.get("start_timestamp") or 0),
                            "end": int(e.get("stop_timestamp") or 0)})
        return out

    # movies & shows
    def vod_cats(self, series):
        self.connect()
        if self.m3u is not None:
            return [{"id": "*", "title": "All"}]
        try:
            js = self.call({"type": "series" if series else "vod", "action": "get_categories"})
        except Exception:
            return []
        return [{"id": str(g.get("id")), "title": str(g.get("title") or g.get("name") or "")}
                for g in (js if isinstance(js, list) else []) if isinstance(g, dict)]

    def vod_items(self, series, cat, page, search):
        self.connect()
        if self.m3u is not None:
            lst = self.m3u["series" if series else "movies"]
            if search:
                lst = [v for v in lst if search.lower() in v["name"].lower()]
            per = 60
            pages = max(1, -(-len(lst) // per))
            return {"items": lst[(page - 1) * per: page * per], "pages": pages}
        p = {"type": "series" if series else "vod", "action": "get_ordered_list", "category": cat,
             "genre": cat, "p": str(page), "sortby": "added"}
        if search:
            p["search"] = search
        js = self.call(p)
        items, pages = [], 1
        if isinstance(js, dict):
            try:
                total = int(js.get("total_items") or 0)
                per = int(js.get("max_page_items") or 14)
                pages = max(1, -(-total // per)) if per else 1
            except Exception:
                pass
            for m in js.get("data") or []:
                if not isinstance(m, dict):
                    continue
                items.append({"id": str(m.get("id")), "name": str(m.get("name") or ""), "cmd": str(m.get("cmd") or ""),
                              "poster": self.absurl(str(m.get("screenshot_uri") or m.get("cover_big") or "")),
                              "year": str(m.get("year") or ""), "description": str(m.get("description") or ""),
                              "series": bool(series or str(m.get("is_series")) == "1"), "direct": False})
        return {"items": items, "pages": pages}

    def seasons(self, show_id, cmd, direct):
        self.connect()
        if self.m3u is not None or direct:
            return [{"id": show_id, "name": "Episode", "cmd": cmd, "episodes": [1]}]
        for t in ("series", "vod"):
            try:
                js = self.call({"type": t, "action": "get_ordered_list", "movie_id": show_id,
                                "season_id": "0", "episode_id": "0", "p": "1"})
            except Exception:
                continue
            data = js.get("data") if isinstance(js, dict) else None
            if data:
                out = []
                for s in data:
                    if not isinstance(s, dict):
                        continue
                    eps = []
                    for e in s.get("series") or []:
                        try:
                            eps.append(int(e))
                        except Exception:
                            pass
                    out.append({"id": str(s.get("id")), "name": str(s.get("name") or "Season"),
                                "cmd": str(s.get("cmd") or ""), "episodes": eps or [1]})
                return out
        return []

    def vod_url(self, cmd, ep=None, direct=False, download=False):
        if direct:
            return cmd
        self.connect()
        js = self.call({"type": "vod", "action": "create_link", "cmd": cmd, "series": str(ep) if ep else "",
                        "forced_storage": "undefined", "disable_ad": "0", "download": "1" if download else "0"})
        if isinstance(js, dict) and js.get("cmd"):
            return self.clean(str(js["cmd"]))
        raise PortalError("This video isn't available right now.")

    # m3u
    def load_m3u(self):
        url = CFG["portal"].strip()
        if not url.startswith("http"):
            url = "http://" + url
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "SimpleTV"}), timeout=40) as r:
                text = r.read().decode("utf-8", "replace")
        except Exception as e:
            raise PortalError("Couldn't load your playlist link (%s)" % e)
        if "#EXT" not in text:
            raise PortalError("That link isn't a playlist.")
        live, movies, shows, groups = [], [], [], {}
        info, n = None, 0
        for line in text.splitlines():
            line = line.strip()
            if line.startswith("#EXTINF"):
                info = line
            elif line and not line.startswith("#") and info:
                name = info.rsplit(",", 1)[-1].strip() if "," in info else "Channel"
                gm = re.search(r'group-title="([^"]*)"', info)
                lm = re.search(r'tvg-logo="([^"]*)"', info)
                group = gm.group(1) if gm else "Other"
                logo = lm.group(1) if lm else ""
                n += 1
                low = line.lower()
                if "/movie/" in low:
                    movies.append({"id": "m%d" % n, "name": name, "cmd": line, "poster": logo, "year": "",
                                   "description": "", "series": False, "direct": True})
                elif "/series/" in low:
                    shows.append({"id": "s%d" % n, "name": name, "cmd": line, "poster": logo, "year": "",
                                  "description": "", "series": True, "direct": True})
                else:
                    gid = groups.setdefault(group, "g%d" % len(groups))
                    live.append({"id": "c%d" % n, "name": name, "number": len(live) + 1, "cmd": line,
                                 "genre": gid, "logo": logo, "direct": True})
                info = None
        self.m3u = {"live": live, "movies": movies, "series": shows,
                    "genres": [{"id": v, "title": k} for k, v in groups.items()]}


PORTAL = Portal()


# --------------------------------------------------------------- downloads

class Downloads:
    def __init__(self):
        self.lock = threading.Lock()
        self.tasks = []  # dicts
        self.running = 0
        self.max = 2
        self._load_done()

    def _load_done(self):
        for t in CFG.get("downloads", []):
            if os.path.exists(t.get("path", "")):
                t["status"] = "done"
                self.tasks.append(t)

    def _save(self):
        CFG["downloads"] = [{k: t[k] for k in ("id", "title", "group", "path")} for t in self.tasks if t["status"] == "done"]
        save_cfg(CFG)

    def add(self, item):
        with self.lock:
            for t in self.tasks:
                if t["id"] == item["id"] and t["status"] not in ("failed", "cancelled"):
                    return False
            self.tasks = [t for t in self.tasks if t["id"] != item["id"]]
            item.update(status="queued", received=0, total=0, error="", path="", cancel=False)
            self.tasks.append(item)
        self._pump()
        return True

    def _pump(self):
        with self.lock:
            while self.running < self.max:
                nxt = next((t for t in self.tasks if t["status"] == "queued"), None)
                if not nxt:
                    break
                nxt["status"] = "downloading"
                self.running += 1
                threading.Thread(target=self._run, args=(nxt,), daemon=True).start()

    @staticmethod
    def safe(s):
        return re.sub(r'[\\/:*?"<>|]', "_", s).strip() or "video"

    def _run(self, t):
        path = ""
        try:
            url = PORTAL.vod_url(t["cmd"], t.get("ep"), t.get("direct", False), download=True)
            if ".m3u8" in url.lower():
                raise PortalError("This one can't be saved: your provider streams it in pieces (HLS).")
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=30) as r:
                if "mpegurl" in (r.headers.get("Content-Type") or "").lower():
                    raise PortalError("This one can't be saved: your provider streams it in pieces (HLS).")
                t["total"] = int(r.headers.get("Content-Length") or 0)
                m = re.search(r"\.(mp4|mkv|avi|mov|ts|m4v|webm)(\?|$)", url.lower())
                ext = "." + m.group(1) if m else ".mp4"
                folder = os.path.join(DL_DIR, self.safe(t["group"]))
                os.makedirs(folder, exist_ok=True)
                path = os.path.join(folder, self.safe(t["title"]) + ext)
                with open(path, "wb") as f:
                    while True:
                        if t["cancel"]:
                            break
                        chunk = r.read(256 * 1024)
                        if not chunk:
                            break
                        f.write(chunk)
                        t["received"] += len(chunk)
            if t["cancel"]:
                t["status"] = "cancelled"
                try:
                    os.remove(path)
                except Exception:
                    pass
            else:
                t["path"] = path
                t["status"] = "done"
        except Exception as e:
            if path:
                try:
                    os.remove(path)
                except Exception:
                    pass
            t["status"] = "failed"
            t["error"] = str(e) if isinstance(e, PortalError) else "Download failed. Check your connection and try again."
        finally:
            with self.lock:
                self.running -= 1
            self._save()
            self._pump()

    def cancel(self, tid):
        for t in self.tasks:
            if t["id"] == tid:
                if t["status"] == "queued":
                    t["status"] = "cancelled"
                elif t["status"] == "downloading":
                    t["cancel"] = True

    def remove(self, tid):
        self.cancel(tid)
        with self.lock:
            for t in list(self.tasks):
                if t["id"] == tid:
                    if t["status"] == "done" and t.get("path"):
                        try:
                            os.remove(t["path"])
                        except Exception:
                            pass
                    self.tasks.remove(t)
        self._save()

    def retry(self, tid):
        for t in self.tasks:
            if t["id"] == tid and t["status"] in ("failed", "cancelled"):
                t.update(status="queued", received=0, total=0, error="", cancel=False)
        self._pump()

    def list(self):
        return [{k: t.get(k) for k in ("id", "title", "group", "status", "received", "total", "error")}
                for t in self.tasks]

    def path_of(self, tid):
        for t in self.tasks:
            if t["id"] == tid and t["status"] == "done":
                return t["path"]
        return None


DL = Downloads()


# ----------------------------------------------------------------- updates
#
# Two places an update can come from:
#  1. GitHub: the latest Release your repository built.
#  2. Your home: another computer on the same Wi-Fi running SimpleTV with
#     "Share updates with my home" on. It downloads each new version from
#     GitHub once and hands it to every device in the house.

def _http_json(url, timeout=15):
    req = urllib.request.Request(url, headers={"User-Agent": "SimpleTV", "Accept": "application/vnd.github+json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def _sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def _platform_of(name):
    n = name.lower()
    if n.endswith(".py"):
        return "web"
    for p in ("android", "windows", "macos", "linux"):
        if p in n:
            return p
    return None


def lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("10.255.255.255", 1))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


class Updates:
    def __init__(self):
        self.lock = threading.Lock()
        self.lan_server = None
        self.udp = None
        self.status = ""

    @property
    def repo(self):
        return (CFG.get("repo") or DEFAULT_REPO or "").strip().strip("/")

    def github_latest(self):
        """Returns {'build': n, 'assets': {platform: {'name', 'url'}}} or None."""
        if not self.repo:
            return None
        d = _http_json("https://api.github.com/repos/%s/releases/latest" % self.repo)
        build = int(re.sub(r"[^0-9]", "", str(d.get("tag_name") or "")) or 0)
        assets = {}
        for a in d.get("assets") or []:
            p = _platform_of(a.get("name", ""))
            if p:
                assets[p] = {"name": a["name"], "url": a["browser_download_url"]}
        return {"build": build, "assets": assets}

    # --- the shared copy kept on this computer
    def manifest(self):
        try:
            with open(os.path.join(UPD_DIR, "manifest.json"), "r", encoding="utf-8") as f:
                m = json.load(f)
        except Exception:
            m = {"builds": {}}
        builds = m.setdefault("builds", {})
        # This computer can always share its own copy of the web version.
        if builds.get("web", {}).get("build", -1) < WEB_BUILD:
            builds["web"] = {"build": WEB_BUILD, "file": "__self__", "sha256": _sha256(os.path.abspath(__file__))}
        m["name"] = socket.gethostname()
        return m

    def refresh_shared(self):
        """Downloads the newest files from GitHub into the shared folder."""
        rel = self.github_latest()
        if not rel:
            raise PortalError("Add your GitHub repository name first (like yourname/simpletv).")
        os.makedirs(UPD_DIR, exist_ok=True)
        try:
            with open(os.path.join(UPD_DIR, "manifest.json"), "r", encoding="utf-8") as f:
                m = json.load(f)
        except Exception:
            m = {"builds": {}}
        builds = m.setdefault("builds", {})
        got = 0
        for p, a in rel["assets"].items():
            if builds.get(p, {}).get("build", -1) >= rel["build"] and os.path.exists(os.path.join(UPD_DIR, builds[p]["file"])):
                continue
            self.status = "Downloading %s…" % a["name"]
            tmp = os.path.join(UPD_DIR, a["name"] + ".part")
            req = urllib.request.Request(a["url"], headers={"User-Agent": "SimpleTV"})
            with urllib.request.urlopen(req, timeout=60) as r, open(tmp, "wb") as f:
                while True:
                    chunk = r.read(1024 * 1024)
                    if not chunk:
                        break
                    f.write(chunk)
            os.replace(tmp, os.path.join(UPD_DIR, a["name"]))
            builds[p] = {"build": rel["build"], "file": a["name"], "sha256": _sha256(os.path.join(UPD_DIR, a["name"]))}
            got += 1
        with open(os.path.join(UPD_DIR, "manifest.json"), "w", encoding="utf-8") as f:
            json.dump(m, f)
        self.status = ""
        return {"build": rel["build"], "downloaded": got}

    # --- sharing on the home network
    def start_sharing(self):
        with self.lock:
            if self.lan_server:
                return
            os.makedirs(UPD_DIR, exist_ok=True)
            srv = ThreadingHTTPServer(("0.0.0.0", LAN_PORT), LanHandler)
            srv.daemon_threads = True
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            self.lan_server = srv
            u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            u.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            u.bind(("0.0.0.0", DISC_PORT))
            self.udp = u
            threading.Thread(target=self._answer, args=(u,), daemon=True).start()
            threading.Thread(target=self._auto_refresh, daemon=True).start()

    def stop_sharing(self):
        with self.lock:
            if self.lan_server:
                self.lan_server.shutdown()
                self.lan_server.server_close()
                self.lan_server = None
            if self.udp:
                try:
                    self.udp.close()
                except Exception:
                    pass
                self.udp = None

    def _answer(self, u):
        while True:
            try:
                data, addr = u.recvfrom(1024)
            except Exception:
                return
            if data.strip() == b"SIMPLETV_DISCOVER":
                reply = json.dumps({"simpletv": 1, "port": LAN_PORT, "name": socket.gethostname()}).encode()
                try:
                    u.sendto(reply, addr)
                except Exception:
                    pass

    def _auto_refresh(self):
        # Keeps the shared copy fresh: checks GitHub every 6 hours while sharing.
        while self.lan_server:
            try:
                if self.repo:
                    self.refresh_shared()
            except Exception:
                self.status = ""
            for _ in range(6 * 3600):
                if not self.lan_server:
                    return
                time.sleep(1)

    @staticmethod
    def discover(wait=1.5):
        """Finds other SimpleTV computers on this Wi-Fi."""
        found = {}
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            s.settimeout(0.3)
            s.bind(("0.0.0.0", 0))
            for target in ("255.255.255.255", "<broadcast>"):
                try:
                    s.sendto(b"SIMPLETV_DISCOVER", (target, DISC_PORT))
                except Exception:
                    pass
            end = time.time() + wait
            while time.time() < end:
                try:
                    data, addr = s.recvfrom(2048)
                except socket.timeout:
                    continue
                except Exception:
                    break
                try:
                    d = json.loads(data.decode())
                    if d.get("simpletv"):
                        found["%s:%s" % (addr[0], d.get("port"))] = {"ip": addr[0], "port": int(d["port"]), "name": d.get("name", addr[0])}
                except Exception:
                    pass
        finally:
            s.close()
        me = lan_ip()
        return [v for v in found.values() if not (v["ip"] in (me, "127.0.0.1") and v["port"] == LAN_PORT and UPD.lan_server)]

    def check(self):
        """Best available update for this web version, from home or GitHub."""
        best = None
        errors = []
        for srv in self.discover():
            try:
                m = _http_json("http://%s:%d/manifest.json" % (srv["ip"], srv["port"]), timeout=5)
                w = (m.get("builds") or {}).get("web")
                if w and int(w.get("build", 0)) > WEB_BUILD and (not best or w["build"] > best["build"]):
                    best = {"build": int(w["build"]), "source": "home", "from": srv["name"],
                            "url": "http://%s:%d/files/web" % (srv["ip"], srv["port"]), "sha256": w.get("sha256")}
            except Exception:
                pass
        try:
            rel = self.github_latest()
            if rel and "web" in rel["assets"] and rel["build"] > WEB_BUILD and (not best or rel["build"] > best["build"]):
                best = {"build": rel["build"], "source": "github", "from": "GitHub",
                        "url": rel["assets"]["web"]["url"], "sha256": None}
        except Exception as e:
            errors.append(str(e))
        return best

    def apply(self, url, sha256=None):
        """Downloads the new version, checks it, swaps it in and restarts."""
        req = urllib.request.Request(url, headers={"User-Agent": "SimpleTV"})
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
        if sha256 and hashlib.sha256(data).hexdigest() != sha256:
            raise PortalError("The update didn't download correctly. Try again.")
        text = data.decode("utf-8")
        if "SimpleTV" not in text or "def main()" not in text:
            raise PortalError("That doesn't look like a SimpleTV update.")
        ast.parse(text)
        me = os.path.abspath(__file__)
        fd, tmp = tempfile.mkstemp(dir=os.path.dirname(me), suffix=".py")
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        try:
            os.replace(me, me + ".old")
        except Exception:
            pass
        os.replace(tmp, me)
        threading.Thread(target=_restart, daemon=True).start()


def _restart():
    # Stops the server loop; main() then starts the new version in its place.
    global RESTART
    time.sleep(0.8)
    RESTART = True
    if SERVER:
        SERVER.shutdown()


UPD = Updates()
SERVER = None
RESTART = False


class LanHandler(BaseHTTPRequestHandler):
    """What other devices in the house can see: the update files, read-only."""
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        m = UPD.manifest()
        if path == "/manifest.json":
            b = json.dumps(m).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)
            return
        mm = re.match(r"^/files/([a-z]+)$", path)
        entry = (m.get("builds") or {}).get(mm.group(1)) if mm else None
        if not entry:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        fpath = os.path.abspath(__file__) if entry["file"] == "__self__" else os.path.join(UPD_DIR, os.path.basename(entry["file"]))
        if not os.path.exists(fpath):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        name = "simpletv_web.py" if entry["file"] == "__self__" else os.path.basename(entry["file"])
        ctype = "application/vnd.android.package-archive" if name.endswith(".apk") else "application/octet-stream"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(os.path.getsize(fpath)))
        self.send_header("Content-Disposition", 'attachment; filename="%s"' % name)
        self.end_headers()
        try:
            with open(fpath, "rb") as f:
                while True:
                    chunk = f.read(256 * 1024)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass


# ------------------------------------------------------------------ server

def proxied(url):
    return "/stream?u=" + urllib.parse.quote(url, safe="")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send_json(self, obj, code=200):
        b = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b)

    def body_json(self):
        n = int(self.headers.get("Content-Length") or 0)
        try:
            return json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return {}

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        try:
            if u.path == "/":
                b = INDEX_HTML.encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)
            elif u.path == "/api/state":
                self.send_json({"mac": CFG.get("mac"), "portal": CFG.get("portal", ""), "folder": DL_DIR, "build": WEB_BUILD})
            elif u.path == "/api/update_info":
                m = UPD.manifest() if UPD.lan_server else {"builds": {}}
                self.send_json({"build": WEB_BUILD, "repo": UPD.repo, "share": bool(UPD.lan_server),
                                "ip": lan_ip(), "port": LAN_PORT, "status": UPD.status,
                                "shared": {k: v.get("build") for k, v in (m.get("builds") or {}).items()}})
            elif u.path == "/api/live":
                self.send_json(PORTAL.live())
            elif u.path == "/api/live_url":
                url = PORTAL.live_url(q.get("cmd", ""), q.get("direct") == "1")
                self.send_json({"url": proxied(url), "raw": url})
            elif u.path == "/api/epg":
                self.send_json(PORTAL.epg(q.get("id", "")))
            elif u.path == "/api/vod_cats":
                self.send_json(PORTAL.vod_cats(q.get("series") == "1"))
            elif u.path == "/api/vod":
                self.send_json(PORTAL.vod_items(q.get("series") == "1", q.get("cat", "*"),
                                                int(q.get("page", "1")), q.get("search", "")))
            elif u.path == "/api/seasons":
                self.send_json(PORTAL.seasons(q.get("id", ""), q.get("cmd", ""), q.get("direct") == "1"))
            elif u.path == "/api/vod_url":
                ep = int(q["ep"]) if q.get("ep") else None
                url = PORTAL.vod_url(q.get("cmd", ""), ep, q.get("direct") == "1")
                self.send_json({"url": proxied(url), "raw": url})
            elif u.path == "/api/downloads":
                self.send_json(DL.list())
            elif u.path == "/stream":
                self.stream(q.get("u", ""))
            elif u.path == "/file":
                self.serve_file(DL.path_of(q.get("id", "")))
            else:
                self.send_json({"error": "not found"}, 404)
        except PortalError as e:
            self.send_json({"error": str(e)}, 502)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:
            try:
                self.send_json({"error": "Something went wrong: %s" % e}, 500)
            except Exception:
                pass

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        d = self.body_json()
        try:
            if u.path == "/api/setup":
                if d.get("mac"):
                    mac = str(d["mac"]).strip().upper()
                    if not re.match(r"^([0-9A-F]{2}:){5}[0-9A-F]{2}$", mac):
                        return self.send_json({"error": "That ID should look like 00:1A:79:12:34:56"}, 400)
                    CFG["mac"] = mac
                if "portal" in d:
                    CFG["portal"] = str(d["portal"]).strip()
                save_cfg(CFG)
                if CFG.get("portal"):
                    PORTAL.connect(force=True)
                self.send_json({"ok": True, "mac": CFG["mac"]})
            elif u.path == "/api/new_mac":
                CFG["mac"] = "00:1A:79:" + ":".join("%02X" % random.randint(0, 255) for _ in range(3))
                save_cfg(CFG)
                self.send_json({"mac": CFG["mac"]})
            elif u.path == "/api/download":
                ok = DL.add({"id": str(d.get("id")), "title": str(d.get("title")), "group": str(d.get("group")),
                             "cmd": str(d.get("cmd")), "ep": d.get("ep"), "direct": bool(d.get("direct"))})
                self.send_json({"added": ok})
            elif u.path == "/api/update_settings":
                if "repo" in d:
                    repo = str(d["repo"]).strip()
                    repo = re.sub(r"^https?://github\.com/", "", repo).strip("/")
                    if repo and not re.match(r"^[\w.-]+/[\w.-]+$", repo):
                        return self.send_json({"error": "Use the form yourname/simpletv"}, 400)
                    CFG["repo"] = repo
                if "share" in d:
                    CFG["share_lan"] = bool(d["share"])
                    try:
                        UPD.start_sharing() if CFG["share_lan"] else UPD.stop_sharing()
                    except OSError as e:
                        CFG["share_lan"] = False
                        save_cfg(CFG)
                        return self.send_json({"error": "Couldn't share on your network (%s). Is another copy already sharing?" % e}, 500)
                save_cfg(CFG)
                self.send_json({"ok": True})
            elif u.path == "/api/update_check":
                best = UPD.check()
                self.send_json({"update": best, "build": WEB_BUILD})
            elif u.path == "/api/update_apply":
                UPD.apply(str(d.get("url")), d.get("sha256"))
                self.send_json({"ok": True})
            elif u.path == "/api/share_refresh":
                self.send_json(UPD.refresh_shared())
            elif u.path == "/api/download_action":
                act, tid = d.get("action"), str(d.get("id"))
                {"cancel": DL.cancel, "remove": DL.remove, "retry": DL.retry}.get(act, lambda _: None)(tid)
                self.send_json({"ok": True})
            else:
                self.send_json({"error": "not found"}, 404)
        except PortalError as e:
            self.send_json({"error": str(e)}, 502)
        except Exception as e:
            self.send_json({"error": "Something went wrong: %s" % e}, 500)

    # Relays the video to the browser, adding the headers the provider wants.
    def stream(self, url):
        if not url.startswith(("http://", "https://")):
            return self.send_json({"error": "bad url"}, 400)
        h = {"User-Agent": UA}
        if self.headers.get("Range"):
            h["Range"] = self.headers["Range"]
        try:
            r = urllib.request.urlopen(urllib.request.Request(url, headers=h), timeout=20)
        except urllib.error.HTTPError as e:
            return self.send_json({"error": "Stream refused (%s)" % e.code}, 502)
        except Exception as e:
            return self.send_json({"error": "Can't open stream (%s)" % e}, 502)
        with r:
            ctype = r.headers.get("Content-Type") or "application/octet-stream"
            final = r.geturl()
            if "mpegurl" in ctype.lower() or final.lower().split("?")[0].endswith(".m3u8"):
                text = r.read().decode("utf-8", "replace")
                out = []
                for line in text.splitlines():
                    s = line.strip()
                    if s and not s.startswith("#"):
                        out.append(proxied(urllib.parse.urljoin(final, s)))
                    elif 'URI="' in s:
                        out.append(re.sub(r'URI="([^"]+)"',
                                          lambda m: 'URI="%s"' % proxied(urllib.parse.urljoin(final, m.group(1))), s))
                    else:
                        out.append(line)
                b = "\n".join(out).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/vnd.apple.mpegurl")
                self.send_header("Content-Length", str(len(b)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(b)
                return
            self.send_response(r.status)
            self.send_header("Content-Type", ctype)
            for k in ("Content-Length", "Content-Range", "Accept-Ranges"):
                if r.headers.get(k):
                    self.send_header(k, r.headers[k])
            chunked = not r.headers.get("Content-Length")
            if chunked:
                self.send_header("Transfer-Encoding", "chunked")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                while True:
                    chunk = r.read(64 * 1024)
                    if not chunk:
                        break
                    if chunked:
                        self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                    else:
                        self.wfile.write(chunk)
                if chunked:
                    self.wfile.write(b"0\r\n\r\n")
            except (BrokenPipeError, ConnectionResetError):
                pass

    def serve_file(self, path):
        if not path or not os.path.exists(path):
            return self.send_json({"error": "file not found"}, 404)
        size = os.path.getsize(path)
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        m = re.match(r"bytes=(\d*)-(\d*)", rng or "")
        if m:
            if m.group(1):
                start = int(m.group(1))
            if m.group(2):
                end = min(int(m.group(2)), size - 1)
        ext = path.rsplit(".", 1)[-1].lower()
        ctype = {"mp4": "video/mp4", "m4v": "video/mp4", "webm": "video/webm", "mkv": "video/x-matroska",
                 "ts": "video/mp2t", "mov": "video/quicktime"}.get(ext, "application/octet-stream")
        self.send_response(206 if m else 200)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if m:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            try:
                while left > 0:
                    chunk = f.read(min(256 * 1024, left))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    left -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass


INDEX_HTML = r"""__INDEX_HTML__"""


def main():
    global SERVER
    srv = None
    for _ in range(20):  # after an update the old copy may need a moment to let go
        try:
            srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
            break
        except OSError:
            time.sleep(0.5)
    if srv is None:
        print("Port %d is busy. Is SimpleTV already running?" % PORT)
        return
    srv.daemon_threads = True
    SERVER = srv
    if CFG.get("share_lan"):
        try:
            UPD.start_sharing()
            print("Sharing updates with your home network at %s:%d" % (lan_ip(), LAN_PORT))
        except OSError as e:
            print("Couldn't share updates on your network: %s" % e)
    url = "http://localhost:%d" % PORT
    print("SimpleTV is running. Open %s in your browser." % url)
    print("Keep this window open while you watch. Press Ctrl+C to stop.")
    if "--no-browser" not in sys.argv:
        threading.Timer(1.0, lambda: webbrowser.open(url)).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
        return
    if RESTART:
        print("Updated. Restarting…")
        try:
            srv.server_close()
            UPD.stop_sharing()
        except Exception:
            pass
        sys.stdout.flush()
        args = [sys.executable, os.path.abspath(__file__), "--no-browser"] + [a for a in sys.argv[1:] if a != "--no-browser"]
        os.execv(sys.executable, args)


if __name__ == "__main__":
    main()
