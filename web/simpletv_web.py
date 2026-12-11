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
import base64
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

# Running as a one-file Windows program (made by the GitHub build)?
FROZEN = bool(getattr(sys, "frozen", False))
if sys.stdout is None:  # no console window: send messages nowhere
    sys.stdout = open(os.devnull, "w")
if sys.stderr is None:
    sys.stderr = open(os.devnull, "w")

import collections
LOG = collections.deque(maxlen=80)  # recent messages, shown in Settings > Problem log


def log(msg):
    line = time.strftime("%H:%M:%S ") + msg
    LOG.append(line)
    try:
        print(line)
    except Exception:
        pass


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


def find_vlc():
    import shutil
    c = [shutil.which("vlc")]
    if sys.platform == "win32":
        for env in ("ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "LOCALAPPDATA"):
            if os.environ.get(env):
                c.append(os.path.join(os.environ[env], "VideoLAN", "VLC", "vlc.exe"))
    elif sys.platform == "darwin":
        c.append("/Applications/VLC.app/Contents/MacOS/VLC")
    else:
        c += ["/usr/bin/vlc", "/snap/bin/vlc", "/var/lib/flatpak/exports/bin/org.videolan.VLC"]
    return next((x for x in c if x and os.path.exists(x)), None)


def _norm(t):
    import unicodedata
    t = unicodedata.normalize("NFKD", str(t)).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+", " ", t).strip()


def name_match(q, name):
    """Every word typed appears in the name (in any order, any case, accents ignored)."""
    n = " " + _norm(name) + " "
    words = _norm(q).split()
    return all(w in n for w in words) if words else True


class PortalError(Exception):
    pass


class _Done(Exception):
    """A download finished early (saved another way)."""


# ------------------------------------------------------------- remembering
# Folder lists, channel lists and movie pages are kept on disk, so they show
# instantly (even right after starting) and are refreshed in the background.
CACHE_FILE = os.path.join(os.path.expanduser("~"), ".simpletv_cache.json")


class Cache:
    def __init__(self):
        self.lock = threading.Lock()
        self.data = {}
        self.busy = set()
        self.timer = None
        try:
            with open(CACHE_FILE, "r", encoding="utf-8") as f:
                self.data = json.load(f)
        except Exception:
            self.data = {}

    def _save_later(self):
        if self.timer:
            return

        def save():
            self.timer = None
            with self.lock:
                snap = dict(self.data)
            try:
                tmp = CACHE_FILE + ".tmp"
                with open(tmp, "w", encoding="utf-8") as f:
                    json.dump(snap, f)
                os.replace(tmp, CACHE_FILE)
            except Exception:
                pass
        self.timer = threading.Timer(2.0, save)
        self.timer.daemon = True
        self.timer.start()

    def put(self, key, value):
        with self.lock:
            self.data[key] = [time.time(), value]
            if len(self.data) > 4000:  # keep it from growing forever
                for k in sorted(self.data, key=lambda k: self.data[k][0])[:1000]:
                    del self.data[k]
        self._save_later()

    def get(self, key):
        with self.lock:
            return self.data.get(key)

    def remember(self, key, fetch, max_age=600, keep=lambda v: bool(v)):
        """Returns the remembered value right away (refreshing it in the
        background when older than max_age), or fetches it the first time."""
        hit = self.get(key)
        if hit is not None:
            if time.time() - hit[0] > max_age and key not in self.busy:
                self.busy.add(key)

                def refresh():
                    try:
                        v = fetch()
                        if keep(v):
                            self.put(key, v)
                    except Exception:
                        pass
                    finally:
                        self.busy.discard(key)
                threading.Thread(target=refresh, daemon=True).start()
            return hit[1]
        v = fetch()
        if keep(v):
            self.put(key, v)
        return v


CACHE = Cache()


# ------------------------------------------------------------------ portal

class Portal:
    def __init__(self):
        self.lock = threading.Lock()
        self.endpoint = ""
        self.token = ""
        self.key = ""
        self.m3u = None  # dict when using an M3U link
        self.xt = None   # Xtream when using a username and password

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
        what = "%s/%s" % (params.get("type", ""), params.get("action", ""))
        for attempt in range(4):
            # Ask gently: a few questions at a time, a short gap between them.
            # Providers block devices that ask too fast ("429").
            with Portal.GATE:
                with Portal.PACE:
                    wait = max(Portal.next_ok - time.time(), 0)
                    Portal.next_ok = max(Portal.next_ok, time.time()) + (0.5 if time.time() < Portal.slow_until else 0.15)
                if wait:
                    time.sleep(wait)
                req = urllib.request.Request(self.endpoint + "?" + urllib.parse.urlencode(q), headers=self.headers())
                t0 = time.time()
                retry_after = 0
                try:
                    with urllib.request.urlopen(req, timeout=25) as r:
                        body = r.read().decode("utf-8", "replace")
                        status = r.status
                except urllib.error.HTTPError as e:
                    status = e.code
                    body = e.read().decode("utf-8", "replace") if e.fp else ""
                    try:
                        retry_after = float(e.headers.get("Retry-After") or 0)
                    except Exception:
                        retry_after = 0
                except Exception as e:
                    log("[provider] %s failed after %.1fs: %s" % (what, time.time() - t0, e))
                    raise PortalError("Your provider didn't answer (%s). Try again in a moment." % e)
            took = time.time() - t0
            if took > 2 or status != 200:
                log("[provider] %s took %.1fs (status %s)" % (what, took, status))
            if status != 429 or attempt == 3:
                break
            # Too many questions: everyone waits, then this one asks again.
            pause = min(retry_after or (2 * 2 ** attempt), 15)
            with Portal.PACE:
                Portal.next_ok = max(Portal.next_ok, time.time() + pause)
                Portal.slow_until = time.time() + 90  # ask more slowly for a while
        if status == 429:
            raise PortalError("Your provider is busy (it says SimpleTV asked too fast). Wait a few seconds and try again.")
        if (status in (401, 403) or "Authorization failed" in body) and retry:
            self.handshake()
            return self.call(params, retry=False)
        if status != 200:
            raise PortalError("Provider error (%s)" % status)
        try:
            d = json.loads(body)
        except Exception:
            d = None
            # Some portals put a PHP warning or other text before the data.
            for mark in ('{"js"', "{"):
                i = body.find(mark)
                while d is None and i != -1:
                    try:
                        d, _ = json.JSONDecoder().raw_decode(body[i:])
                    except Exception:
                        i = body.find(mark, i + 1) if mark != "{" else -1
                if d is not None:
                    break
            if d is None:
                log("[provider] %s sent something that isn't data: %r" % (what, body[:300]))
                raise PortalError("Provider sent an unexpected reply")
        if isinstance(d, dict) and "js" in d:
            return d["js"]
        return d

    GATE = threading.BoundedSemaphore(3)
    PACE = threading.Lock()
    next_ok = 0.0
    slow_until = 0.0

    def handshake(self):
        self.token = ""
        js = self.call({"type": "stb", "action": "handshake", "token": "", "prehash": "0"}, retry=False)
        if isinstance(js, dict) and js.get("token"):
            self.token = str(js["token"])

    def connect(self, force=False):
        with self.lock:
            xt = CFG.get("kind") == "xtream"
            m3u = CFG.get("kind") == "m3u"
            key = ("xt|%s|%s" % (CFG.get("xt_url", ""), CFG.get("xt_user", ""))) if xt else ("m3u|" + CFG.get("m3u_url", "")) if m3u else CFG.get("portal", "") + "|" + CFG.get("mac", "")
            if not force and key == self.key and (self.token or self.m3u is not None or self.xt):
                return
            self.token, self.endpoint, self.m3u, self.xt = "", "", None, None
            if xt:
                x = Xtream(CFG.get("xt_url", ""), CFG.get("xt_user", ""), CFG.get("xt_pass", ""))
                x.login()
                self.xt = x
                self.key = key
                threading.Thread(target=self.warm_up, daemon=True).start()
                return
            if m3u:
                # A playlist link chosen on the setup screen: always read as a playlist.
                if not CFG.get("m3u_url"):
                    raise PortalError("No playlist link set")
                self.load_m3u(CFG["m3u_url"])
                self.key = key
                return
            if not CFG.get("portal"):
                raise PortalError("No provider link set")
            if self.looks_m3u(CFG["portal"]):
                self.load_m3u()
            else:
                last = None
                cands = list(self.candidates())
                good = CFG.get("_endpoint")  # the address that worked last time goes first
                if good in cands:
                    cands.remove(good)
                    cands.insert(0, good)
                for ep in cands:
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
                if self.token and CFG.get("_endpoint") != self.endpoint:
                    CFG["_endpoint"] = self.endpoint
                    save_cfg(CFG)
                if not self.token and "busy" in str(last):
                    self.endpoint = ""
                    raise last
                if not self.token:
                    self.endpoint = ""
                    raise PortalError("Couldn't connect to your provider. Check the link, and make sure your "
                                      "provider has added this device ID: %s%s" % (CFG.get("mac"), "\n\n(%s)" % last if last else ""))
            self.key = key
        if self.m3u is None:
            self.all_channels()  # start fetching every channel in the background
            threading.Thread(target=self.warm_up, daemon=True).start()

    def warm_up(self):
        """Gets Movies and TV Shows ready before they're opened."""
        try:
            if self.xt:
                self.xt.live_genres()
                self.xt.channels()
                for series in (False, True):
                    self.xt.vod_cats(series)
                return
            self.live_genres()
            for series in (False, True):
                cats = self.vod_cats(series)
                if cats:
                    self.vod_items(series, cats[0]["id"], 1, "")
        except Exception:
            pass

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

    def _chan(self, c):
        try:
            num = int(c.get("number") or 0)
        except Exception:
            num = 0
        return {"id": str(c.get("id")), "name": str(c.get("name") or ""), "number": num,
                "cmd": str(c.get("cmd") or ""), "genre": str(c.get("tv_genre_id") or ""),
                "logo": self.absurl(str(c.get("logo") or "")), "direct": False}

    def live_genres(self):
        self.connect()
        if self.xt:
            return self.xt.live_genres()
        if self.m3u is not None:
            return self.m3u["genres"]

        def fetch():
            js = self.call({"type": "itv", "action": "get_genres"})
            return [{"id": str(g.get("id")), "title": str(g.get("title") or g.get("name") or "")}
                    for g in (js if isinstance(js, list) else []) if isinstance(g, dict) and str(g.get("id")) != "*"]
        return CACHE.remember("%s|genres" % self.key, fetch)

    def all_channels(self):
        """Every channel, fetched once in the background and kept, so folders open instantly.
        Returns None if it isn't ready (or the provider doesn't allow it)."""
        key = self.key
        cache = getattr(self, "_all", None)
        if cache and cache[0] == key:
            return cache[1]
        disk = CACHE.get("%s|allch" % key)
        if disk and disk[1]:
            self._all = (key, disk[1])
            if time.time() - disk[0] > 600:
                self._all_loading = None  # refresh below, in the background
            else:
                return disk[1]
        if getattr(self, "_all_loading", None) != key:
            self._all_loading = key

            def load():
                try:
                    js = self.call({"type": "itv", "action": "get_all_channels"})
                    data = js.get("data") if isinstance(js, dict) else js
                    chans = [self._chan(c) for c in (data or []) if isinstance(c, dict)]
                    chans.sort(key=lambda c: c["number"])
                    if chans and self.key == key:
                        self._all = (key, chans)
                        CACHE.put("%s|allch" % key, chans)
                except Exception:
                    pass
            threading.Thread(target=load, daemon=True).start()
        cache = getattr(self, "_all", None)
        return cache[1] if cache and cache[0] == key else None

    def live_page(self, genre, page, search=""):
        """One page of channels in a folder ('*' = all), like a MAG box asks for them."""
        self.connect()
        if self.xt:
            allc = self.xt.channels()
        else:
            allc = self.all_channels() if self.m3u is None else None
        if allc:
            lst = allc if genre in ("*", "") else [c for c in allc if c["genre"] == genre]
            if search:
                lst = [c for c in lst if search.lower() in c["name"].lower()]
            per = 500
            return {"items": lst[(page - 1) * per: page * per], "pages": max(1, -(-len(lst) // per))}
        if self.m3u is not None:
            lst = self.m3u["live"]
            if genre != "*":
                lst = [c for c in lst if c["genre"] == genre]
            if search:
                lst = [c for c in lst if search.lower() in c["name"].lower()]
            per = 200
            return {"items": lst[(page - 1) * per: page * per], "pages": max(1, -(-len(lst) // per))}
        p = {"type": "itv", "action": "get_ordered_list", "genre": genre, "p": str(page), "fav": "0", "sortby": "number"}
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
            items = [self._chan(c) for c in (js.get("data") or []) if isinstance(c, dict)]
        return {"items": items, "pages": pages}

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
        if self.xt:
            return self.xt.epg(ch_id)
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
    SHOW_WORDS = re.compile(r"series|serie|\bshows?\b|tv ?shows?|\btv\b|season|episod|novela|dizi|anime|docuseries|sitcom|k-?drama", re.I)

    def is_show_folder(self, title):
        return bool(self.SHOW_WORDS.search(title)) and not re.search(r"movie|film|cinema", title, re.I)

    def _cats(self, t):
        return CACHE.remember("%s|cats|%s" % (self.key, t), lambda: self._cats_now(t))

    def _cats_now(self, t):
        try:
            js = self.call({"type": t, "action": "get_categories"})
        except Exception:
            return []
        return [{"id": str(g.get("id")), "title": str(g.get("title") or g.get("name") or "")}
                for g in (js if isinstance(js, list) else []) if isinstance(g, dict)]

    def vod_cats(self, series):
        """Every folder the provider has, so nothing goes missing.
        Movies: the whole movie section.
        TV Shows: the shows section, plus any show folders the provider keeps
        in the movie section (ids start with "v:"). With no shows section at
        all, every movie-section folder is listed, show-like ones first."""
        self.connect()
        if self.xt:
            return [{"id": "*", "title": "All"}] + self.xt.vod_cats(series)
        if self.m3u is not None:
            return [{"id": "*", "title": "All"}]
        vod = self._cats("vod")
        shows = [c for c in self._cats("series")]
        if not series:
            # Show folders kept in the movie section are listed under TV Shows
            # instead, so Movies only has movies.
            return [c for c in vod if c["id"] == "*" or not self.is_show_folder(c["title"])] or vod
        seen = {c["title"].strip().lower() for c in shows}
        showish = [c for c in vod if c["id"] != "*" and self.is_show_folder(c["title"])]
        other = [c for c in vod if c["id"] != "*" and not self.is_show_folder(c["title"])]
        extra = showish if [c for c in shows if c["id"] != "*"] else showish + other
        return shows + [{"id": "v:" + c["id"], "title": c["title"]} for c in extra if c["title"].strip().lower() not in seen]

    def vod_items(self, series, cat, page, search, byname=False):
        """Pages are kept for 20 minutes, so going back into a folder is instant."""
        self.connect()
        if self.xt:
            return self.xt.vod_items(series, cat, page, search, byname)
        if search:
            return self._vod_items(series, cat, page, search, byname)
        key = "%s|vod|%d|%s|%d|%d" % (self.key, 1 if series else 0, cat, page, 1 if byname else 0)
        return CACHE.remember(key, lambda: self._vod_items(series, cat, page, search, byname),
                              keep=lambda v: bool(v and v.get("items")))

    def _vod_items(self, series, cat, page, search, byname=False):
        self.connect()
        if self.m3u is not None:
            lst = self.m3u["series" if series else "movies"]
            if search:
                lst = [v for v in lst if search.lower() in v["name"].lower()]
            if byname:
                lst = sorted(lst, key=lambda v: v["name"].lower())
            per = 60
            pages = max(1, -(-len(lst) // per))
            return {"items": lst[(page - 1) * per: page * per], "pages": pages}
        t = "series" if series else "vod"
        if cat.startswith("v:"):  # a show folder that lives in the movie section
            t, cat = "vod", cat[2:]
        # The same details a real MAG box sends; some providers stall without them.
        p = {"type": t, "action": "get_ordered_list", "category": cat, "genre": "*",
             "movie_id": "0", "season_id": "0", "episode_id": "0", "row": "0", "fav": "0",
             "hd": "0", "not_ended": "0", "abc": "*", "p": str(page),
             "sortby": "name" if byname else "added"}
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
                              "series": bool(t == "series" or str(m.get("is_series")) == "1"), "direct": False})
        if search:
            # Providers often search descriptions too (or not at all): keep the
            # titles whose name has what was typed.
            items = [v for v in items if name_match(search, v["name"])]
            # Best matches first: the exact title, then titles that start with it.
            ql = search.strip().lower()
            def rank(v):
                n = re.sub(r"\s*\(.*?\)\s*$", "", v["name"]).strip().lower()
                return 0 if n == ql else 1 if n.startswith(ql) else 2 if re.search(r"\b" + re.escape(ql) + r"\b", n) else 3
            items.sort(key=rank)
        return {"items": items, "pages": pages}

    def season_episodes(self, show_id, season_id):
        """One season's episode numbers and names (newer portals)."""
        self.connect()
        if self.xt:
            for x in self.xt.seasons(show_id):
                if x["id"] == str(season_id):
                    return {"episodes": x["episodes"], "titles": x["titles"]}
            return {"episodes": [1], "titles": {}}
        lst = self._list_all(show_id, season_id)
        nums = self._ep_numbers(lst)
        pairs = sorted(zip(nums, lst), key=lambda x: x[0])
        return {"episodes": [n for n, _ in pairs] or [1], "titles": {str(n): str(e.get("name") or "") for n, e in pairs}}

    def seasons(self, show_id, cmd, direct, lazy=False):
        self.connect()
        if self.xt:
            return self.xt.seasons(show_id)
        if self.m3u is not None or direct:
            return [{"id": show_id, "name": "Episode", "cmd": cmd, "episodes": [1]}]
        data = self._list_all(show_id)
        if data:
            out = []
            need = []
            for s in data:
                eps = []
                for e in s.get("series") or [] if isinstance(s.get("series"), list) else []:
                    try:
                        eps.append(int(e))
                    except Exception:
                        pass
                out.append({"id": str(s.get("id")), "name": str(s.get("name") or "Season"),
                            "cmd": str(s.get("cmd") or ""), "episodes": eps})
                if not eps:
                    need.append(out[-1])
            # Newer portals: each season has its own list of episodes.
            def fill(season):
                try:
                    season.update(self.season_episodes(show_id, season["id"]))
                except Exception:
                    season["episodes"] = [1]
            if lazy:
                # Open the show right away: the first season (and any already
                # known) now, the rest one by one in the background.
                for i, x in enumerate(need):
                    if i == 0 or CACHE.get("%s|list|%s|%s" % (self.key, show_id, x["id"])) is not None:
                        fill(x)
                    else:
                        x["episodes"] = None
                rest = [x["id"] for x in need if x["episodes"] is None]
                if rest:
                    def bg():
                        for sid in rest:
                            try:
                                self._list_all(show_id, sid)
                            except Exception:
                                pass
                    threading.Thread(target=bg, daemon=True).start()
                return out
            import concurrent.futures as cf
            with cf.ThreadPoolExecutor(2) as pool:
                list(pool.map(fill, need))
            for x in out:
                x["episodes"] = x.get("episodes") or [1]
            return out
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

    def _create(self, cmd, ep, download):
        """Asks the provider for a play link. Returns (link, error)."""
        last_err = ""
        for extra in ({"forced_storage": "undefined"}, {"forced_storage": ""}):
            try:
                js = self.call(dict({"type": "vod", "action": "create_link", "cmd": cmd, "series": str(ep) if ep else "",
                                     "disable_ad": "0", "download": "1" if download else "0"}, **extra))
            except PortalError as e:
                last_err = str(e)
                continue
            if isinstance(js, dict) and js.get("cmd"):
                link = self.clean(str(js["cmd"]))
                if "://" in link:
                    return link, ""
                if link.startswith("/"):  # some providers give only the path
                    return self.absurl(link), ""
            if isinstance(js, dict) and js.get("error"):
                last_err = str(js.get("error"))
            log("[provider] create_link (cmd=%s, ep=%s) gave no link: %s" % (str(cmd)[:90], ep, json.dumps(js)[:200] if js is not None else "nothing"))
            if last_err in ("nothing_to_play", "limit"):
                break  # asking again the same way won't help
        return None, last_err

    def _list_all(self, movie_id, season_id="0"):
        """Every season / episode of a show, across all pages (kept 20 minutes)."""
        def fetch():
            out = []
            for t in ("vod", "series"):
                page, pages = 1, 1
                while page <= pages and page <= 40:
                    try:
                        js = self.call({"type": t, "action": "get_ordered_list", "movie_id": movie_id,
                                        "season_id": season_id, "episode_id": "0", "row": "0", "p": str(page),
                                        "sortby": "added", "fav": "0", "hd": "0", "not_ended": "0",
                                        "abc": "*", "genre": "*", "category": "*"})
                    except PortalError:
                        break
                    data = [d for d in (js.get("data") or []) if isinstance(d, dict)] if isinstance(js, dict) else []
                    if not data:
                        break
                    out += data
                    try:
                        total, per = int(js.get("total_items") or 0), int(js.get("max_page_items") or 0)
                        pages = -(-total // per) if per else 1
                    except Exception:
                        pages = 1
                    page += 1
                if out:
                    return out
            return out
        return CACHE.remember("%s|list|%s|%s" % (self.key, movie_id, season_id), fetch, keep=bool)

    def _list(self, movie_id, season_id="0", episode_id="0"):
        """What's inside a title: its files, seasons or episodes (newer portals)."""
        for t in ("vod", "series"):
            try:
                js = self.call({"type": t, "action": "get_ordered_list", "movie_id": movie_id, "season_id": season_id,
                                "episode_id": episode_id, "row": "0", "p": "1", "sortby": "added", "fav": "0",
                                "hd": "0", "not_ended": "0", "abc": "*", "genre": "*", "category": "*"})
            except PortalError:
                continue
            data = js.get("data") if isinstance(js, dict) else None
            if data:
                return [d for d in data if isinstance(d, dict)]
        return []

    def _play_files(self, files, download):
        """A title's video files: ask for each the way MAG boxes do,
        /media/file_<file id>.mpg, then by the file's own address."""
        err = ""
        for f in [f for f in files if "series" not in f or not isinstance(f.get("series"), list)][:4]:
            fid = str(f.get("id") or "")
            tries = (["/media/file_%s.mpg" % fid] if fid else []) + ([str(f["cmd"])] if f.get("cmd") else [])
            for c in tries:
                link, e = self._create(c, None, download)
                if link:
                    return link, ""
                err = e or err
        return None, err

    def _ep_numbers(self, lst):
        """Episode numbers for a season's list; plain 1, 2, 3… when the names
        don't give one clear number per episode."""
        nums = [self._ep_number(e, i) for i, e in enumerate(lst)]
        return nums if len(set(nums)) == len(nums) else list(range(1, len(lst) + 1))

    @staticmethod
    def _ep_number(item, index):
        for k in ("series_number", "episode_number", "number", "episode"):
            try:
                n = int(item.get(k) or 0)
                if n > 0:
                    return n
            except Exception:
                pass
        name = str(item.get("name") or "")
        m = re.search(r"(?:\bE|episode\s*|ep\.?\s*)(\d+)", name, re.I) or re.search(r"(\d+)", name)
        return int(m.group(1)) if m else index + 1

    def vod_url(self, cmd, ep=None, direct=False, download=False, movie_id="", season_id=""):
        if direct:
            return cmd
        self.connect()
        if self.xt:
            if ep and movie_id:
                return self.xt.episode_url(movie_id, season_id, ep)
            if cmd:
                return cmd
            raise PortalError("This video isn't available right now.")
        err = ""
        # 1. The classic way: the title's own command (skipped once we know
        #    this provider only answers the file way).
        if cmd and not (movie_id and getattr(self, "_files_only", False)):
            link, err = self._create(cmd, ep, download)
            if link:
                return link
        # 2. The newer way (what most current boxes do): look inside the title
        #    for its files, or the season for its episodes, and play that.
        if movie_id:
            if ep and season_id:
                eps = self._list_all(movie_id, season_id)
                match = None
                for n, e in zip(self._ep_numbers(eps), eps):
                    if n == int(ep):
                        match = e
                        break
                if match is None and 0 < int(ep) <= len(eps):
                    match = eps[int(ep) - 1]
                if match is not None:
                    if match.get("cmd"):
                        link, err2 = self._create(str(match["cmd"]), None, download)
                        if link:
                            return link
                        err = err2 or err
                    link, err2 = self._play_files(self._list(movie_id, season_id, str(match.get("id"))), download)
                    if link:
                        if err == "nothing_to_play":
                            self._files_only = True
                        return link
                    # some providers name the episode itself as the file
                    link, err3 = self._create("/media/file_%s.mpg" % match.get("id"), None, download)
                    if link:
                        return link
                    err = err2 or err3 or err
            else:
                link, err2 = self._play_files(self._list(movie_id), download)
                if link:
                    if err == "nothing_to_play":
                        self._files_only = True
                    return link
                err = err2 or err
        # 3. Some providers already put the full video address in the list itself.
        direct_cmd = self.clean(cmd)
        if "://" in direct_cmd:
            return direct_cmd
        msg = {"nothing_to_play": "the provider has no file for this title",
               "limit": "your account is already watching on another screen",
               "link_fault": "the provider couldn't make a link for it"}.get(err, err)
        raise PortalError("This video isn't available right now%s." % ((" (" + msg + ")") if msg else ""))

    # m3u
    def load_m3u(self, link=None):
        url = (link or CFG["portal"]).strip()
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


class Xtream:
    """Providers that give a server link, a username and a password
    (the "Xtream Codes" login that Kodi, TiviMate and others use)."""
    UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"

    def __init__(self, url, user, pw):
        u = url.strip()
        if not u.startswith("http"):
            u = "http://" + u
        p = urllib.parse.urlparse(u)
        self.base = "%s://%s" % (p.scheme, p.netloc)
        self.user, self.pw = user.strip(), pw.strip()
        self.key = "xt|%s|%s" % (self.base, self.user)
        self.fmt = "ts"
        self.mem = {}

    def api(self, action=None, **params):
        q = {"username": self.user, "password": self.pw}
        if action:
            q["action"] = action
        q.update({k: str(v) for k, v in params.items()})
        url = "%s/player_api.php?%s" % (self.base, urllib.parse.urlencode(q))
        last = None
        for attempt in range(4):
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": self.UA}), timeout=40) as r:
                    body = r.read().decode("utf-8", "replace")
                break
            except urllib.error.HTTPError as e:
                last = e
                if e.code == 429 and attempt < 3:
                    time.sleep(2 * 2 ** attempt)
                    continue
                if e.code in (401, 403):
                    raise PortalError("Your provider didn't accept that username and password.")
                raise PortalError("Provider error (%s)" % e.code)
            except Exception as e:
                raise PortalError("Your provider didn't answer (%s). Try again in a moment." % e)
        else:
            raise PortalError("Your provider is busy. Wait a few seconds and try again.")
        try:
            return json.loads(body)
        except Exception:
            i = body.find("{") if body.find("{") != -1 and (body.find("[") == -1 or body.find("{") < body.find("[")) else body.find("[")
            try:
                return json.JSONDecoder().raw_decode(body[i:])[0] if i >= 0 else None
            except Exception:
                log("[xtream] %s sent something that isn't data: %r" % (action or "login", body[:300]))
                raise PortalError("Provider sent an unexpected reply")

    def login(self):
        js = self.api()
        ui = js.get("user_info") if isinstance(js, dict) else None
        if not isinstance(ui, dict) or str(ui.get("auth", "1")) == "0":
            raise PortalError("Your provider didn't accept that username and password.")
        st = str(ui.get("status") or "Active")
        if st.lower() not in ("active", ""):
            raise PortalError("Your provider says this account is %s." % st.lower())
        fmts = [str(f) for f in (ui.get("allowed_output_formats") or [])]
        self.fmt = "ts" if not fmts or "ts" in fmts else fmts[0]
        si = js.get("server_info") if isinstance(js, dict) else None
        if isinstance(si, dict) and si.get("url") and si.get("port") and str(si.get("url")) not in self.base:
            pass  # keep the address the user typed; it's the one that works for them
        self.info = {"exp": ui.get("exp_date"), "max": ui.get("max_connections"), "status": st}

    def remember(self, name, fetch):
        return CACHE.remember("%s|%s" % (self.key, name), fetch, max_age=1800)

    @staticmethod
    def cats(js):
        return [{"id": str(c.get("category_id")), "title": str(c.get("category_name") or "")}
                for c in (js or []) if isinstance(c, dict)]

    # live
    def live_genres(self):
        return self.remember("lcats", lambda: self.cats(self.api("get_live_categories")))

    def channels(self):
        def fetch():
            out = []
            for i, c in enumerate(self.api("get_live_streams") or []):
                if not isinstance(c, dict):
                    continue
                sid = str(c.get("stream_id"))
                try:
                    num = int(c.get("num") or i + 1)
                except Exception:
                    num = i + 1
                out.append({"id": sid, "name": str(c.get("name") or ""), "number": num,
                            "cmd": "%s/live/%s/%s/%s.%s" % (self.base, self.user, self.pw, sid, self.fmt),
                            "genre": str(c.get("category_id") or ""), "logo": str(c.get("stream_icon") or ""),
                            "direct": True})
            return out
        got = self.mem.get("live")
        if got is None:
            got = self.mem["live"] = self.remember("live", fetch)
        return got

    def epg(self, ch_id):
        try:
            js = self.api("get_short_epg", stream_id=ch_id, limit=4)
        except Exception:
            return []
        out = []
        for e in (js.get("epg_listings") if isinstance(js, dict) else None) or []:
            t = str(e.get("title") or "")
            try:
                t = base64.b64decode(t).decode("utf-8", "replace")
            except Exception:
                pass
            try:
                out.append({"title": t, "start": int(e.get("start_timestamp") or 0), "end": int(e.get("stop_timestamp") or 0)})
            except Exception:
                pass
        return out

    # movies & shows
    def vod_cats(self, series):
        if series:
            return self.remember("scats", lambda: self.cats(self.api("get_series_categories")))
        return self.remember("vcats", lambda: self.cats(self.api("get_vod_categories")))

    def _items(self, series, cat):
        name = "%s|%s" % ("s" if series else "v", cat)
        got = self.mem.get(name)
        if got is not None:
            return got

        def fetch():
            args = {} if cat in ("*", "") else {"category_id": cat}
            js = self.api("get_series" if series else "get_vod_streams", **args) or []
            out = []
            for m in js if isinstance(js, list) else []:
                if not isinstance(m, dict):
                    continue
                if series:
                    out.append({"id": str(m.get("series_id")), "name": str(m.get("name") or ""), "cmd": "",
                                "poster": str(m.get("cover") or ""), "year": str(m.get("releaseDate") or m.get("year") or "")[:4],
                                "description": str(m.get("plot") or ""), "series": True, "direct": False})
                else:
                    sid = str(m.get("stream_id"))
                    ext = str(m.get("container_extension") or "mp4")
                    out.append({"id": sid, "name": str(m.get("name") or ""),
                                "cmd": "%s/movie/%s/%s/%s.%s" % (self.base, self.user, self.pw, sid, ext),
                                "poster": str(m.get("stream_icon") or ""), "year": str(m.get("year") or ""),
                                "description": "", "series": False, "direct": True, "added": m.get("added") or 0})
            return out
        got = self.remember("items|" + name, fetch)
        if len(self.mem) > 40:
            self.mem.clear()
        self.mem[name] = got
        return got

    def vod_items(self, series, cat, page, search, byname=False):
        lst = self._items(series, cat)
        if search:
            ql = search.strip().lower()
            lst = [v for v in lst if name_match(search, v["name"])]

            def rank(v):
                n = re.sub(r"\s*\(.*?\)\s*$", "", v["name"]).strip().lower()
                return 0 if n == ql else 1 if n.startswith(ql) else 2
            lst = sorted(lst, key=rank)
        elif byname:
            lst = sorted(lst, key=lambda v: v["name"].lower())
        else:
            try:
                lst = sorted(lst, key=lambda v: -int(v.get("added") or 0))
            except Exception:
                pass
        per = 60
        return {"items": lst[(page - 1) * per: page * per], "pages": max(1, -(-len(lst) // per))}

    def _show(self, show_id):
        return CACHE.remember("%s|show|%s" % (self.key, show_id), lambda: self.api("get_series_info", series_id=show_id) or {}, max_age=1800)

    def seasons(self, show_id):
        js = self._show(show_id)
        eps = js.get("episodes") if isinstance(js, dict) else None
        if isinstance(eps, list):  # some panels send a list of lists
            eps = {str(i + 1): v for i, v in enumerate(eps)}
        out = []
        for key in sorted((eps or {}).keys(), key=lambda k: int(k) if str(k).isdigit() else 999):
            lst = [e for e in eps[key] if isinstance(e, dict)]
            nums, titles = [], {}
            for i, e in enumerate(lst):
                try:
                    n = int(e.get("episode_num") or i + 1)
                except Exception:
                    n = i + 1
                if n in nums:
                    n = max(nums) + 1
                nums.append(n)
                titles[str(n)] = str(e.get("title") or "")
            order = sorted(range(len(nums)), key=lambda i: nums[i])
            out.append({"id": str(key), "name": "Season %s" % key, "cmd": "",
                        "episodes": [nums[i] for i in order] or [1], "titles": titles})
        return out

    def episode_url(self, show_id, season, ep):
        js = self._show(show_id)
        eps = js.get("episodes") if isinstance(js, dict) else None
        if isinstance(eps, list):
            eps = {str(i + 1): v for i, v in enumerate(eps)}
        lst = [e for e in (eps or {}).get(str(season)) or [] if isinstance(e, dict)]
        pick = None
        for i, e in enumerate(lst):
            try:
                n = int(e.get("episode_num") or i + 1)
            except Exception:
                n = i + 1
            if n == int(ep):
                pick = e
                break
        if pick is None and 0 < int(ep) <= len(lst):
            pick = lst[int(ep) - 1]
        if pick is None:
            raise PortalError("Couldn't find that episode.")
        return "%s/series/%s/%s/%s.%s" % (self.base, self.user, self.pw, pick.get("id"), pick.get("container_extension") or "mp4")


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
            args = dict(movie_id=t.get("movie_id", ""), season_id=t.get("season_id", ""))
            # The playing link first: some providers' download links answer "Not Found".
            r = None
            for dl in (False, True):
                try:
                    url = PORTAL.vod_url(t["cmd"], t.get("ep"), t.get("direct", False), download=dl, **args)
                    r = urllib.request.urlopen(urllib.request.Request(url, headers=self.headers()), timeout=30)
                    break
                except Exception as e:
                    log("[download] %s: %s link failed: %r" % (t.get("title"), "download" if dl else "playing", e))
                    if dl:
                        raise
            with r:
                if ".m3u8" in url.lower().split("?")[0] or "mpegurl" in (r.headers.get("Content-Type") or "").lower():
                    # Streamed in pieces: fetch every piece and join them into one video file.
                    text = r.read().decode("utf-8", "replace")
                    path = self._hls(t, r.geturl(), text)
                    raise _Done()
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
            self._finish(t, path)
        except _Done:
            self._finish(t, path)
        except Exception as e:
            log("[download] %s failed: %r" % (t.get("title"), e))
            path = path or t.get("_partial", "")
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

    def _finish(self, t, path):
        if t["cancel"]:
            t["status"] = "cancelled"
            try:
                os.remove(path)
            except Exception:
                pass
        else:
            t["path"] = path
            t["status"] = "done"

    @staticmethod
    def headers():
        if CFG.get("kind") == "xtream":
            return {"User-Agent": Xtream.UA}
        return {"User-Agent": UA, "X-User-Agent": "Model: MAG250; Link: WiFi",
                "Cookie": "mac=%s; stb_lang=en; timezone=Europe/London" % urllib.parse.quote(CFG.get("mac", ""))}

    def _get(self, url, tries=4):
        err = None
        for i in range(tries):
            try:
                with urllib.request.urlopen(urllib.request.Request(url, headers=self.headers()), timeout=30) as r:
                    return r.read(), r.geturl()
            except urllib.error.HTTPError as e:
                err = e
                if e.code in (401, 403, 404, 410):
                    break
            except Exception as e:
                err = e
            time.sleep(1 + i * 2)
        raise err

    def _hls(self, t, base, text):
        """Save a stream that comes in pieces (HLS) as one .ts video file."""
        # A list of qualities: take the best one.
        if "#EXT-X-STREAM-INF" in text:
            best, bw = None, -1
            lines = text.splitlines()
            for i, line in enumerate(lines):
                if line.startswith("#EXT-X-STREAM-INF"):
                    m = re.search(r"BANDWIDTH=(\d+)", line)
                    b = int(m.group(1)) if m else 0
                    nxt = next((x.strip() for x in lines[i + 1:] if x.strip() and not x.startswith("#")), None)
                    if nxt and b > bw:
                        best, bw = nxt, b
            if not best:
                raise PortalError("Your provider sent an empty stream list.")
            data, base = self._get(urllib.parse.urljoin(base, best))
            text = data.decode("utf-8", "replace")
        if re.search(r"#EXT-X-KEY:.*METHOD=(?!NONE)", text):
            raise PortalError("This one can't be saved: your provider locks (encrypts) it.")
        init = None
        m = re.search(r'#EXT-X-MAP:.*URI="([^"]+)"', text)
        if m:
            init = urllib.parse.urljoin(base, m.group(1))
        segs = [urllib.parse.urljoin(base, x.strip()) for x in text.splitlines() if x.strip() and not x.startswith("#")]
        if not segs:
            raise PortalError("Your provider sent an empty stream.")
        folder = os.path.join(DL_DIR, self.safe(t["group"]))
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, self.safe(t["title"]) + (".mp4" if init else ".ts"))
        t["_partial"] = path
        import concurrent.futures as cf
        done_bytes = 0
        with open(path, "wb") as f, cf.ThreadPoolExecutor(4) as pool:
            if init:
                f.write(self._get(init)[0])
            # Fetch 4 pieces at a time, write them in order.
            q = collections.deque()
            it = iter(segs)
            for u in it:
                q.append(pool.submit(self._get, u))
                if len(q) >= 6:
                    break
            n = 0
            while q:
                if t["cancel"]:
                    for fu in q:
                        fu.cancel()
                    break
                data = q.popleft().result()[0]
                f.write(data)
                n += 1
                done_bytes += len(data)
                t["received"] = done_bytes
                t["total"] = int(done_bytes / n * len(segs))  # estimate from pieces so far
                nxt = next(it, None)
                if nxt:
                    q.append(pool.submit(self._get, nxt))
        if not t["cancel"]:
            t["total"] = t["received"]
        return path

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
        return [dict({k: t.get(k) for k in ("id", "title", "group", "status", "received", "total", "error")},
                     ext=os.path.splitext(t.get("path") or "")[1])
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
    if "linux" in n and not n.endswith(".appimage"):
        return None  # share the one-file AppImage, not the .tar.gz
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
        self.installed_build = 0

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
        if not FROZEN and builds.get("web", {}).get("build", -1) < WEB_BUILD:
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
        if FROZEN:
            return None  # the .exe is updated by downloading the new one from Releases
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
        self.install(data)

    def install(self, data):
        """Checks a new version of this file, swaps it in and restarts."""
        if FROZEN:
            raise PortalError("This is the .exe version: download the new .exe instead.")
        try:
            text = data.decode("utf-8")
        except Exception:
            raise PortalError("That doesn't look like a SimpleTV update file.")
        if "SimpleTV" not in text or "def main()" not in text or "INDEX_HTML" not in text:
            raise PortalError("That doesn't look like a SimpleTV update file.")
        try:
            ast.parse(text)
        except SyntaxError:
            raise PortalError("That update file is damaged. Download it again.")
        m = re.search(r"^WEB_BUILD = (\d+)", text, re.M)
        UPD.installed_build = int(m.group(1)) if m else 0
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
                self.send_json({"mac": CFG.get("mac"), "portal": CFG.get("portal", ""), "kind": CFG.get("kind") or "mac",
                                "xt_url": CFG.get("xt_url", ""), "xt_user": CFG.get("xt_user", ""), "xt_saved": bool(CFG.get("xt_pass")),
                                "m3u_url": CFG.get("m3u_url", ""),
                                "ready": bool(CFG.get("xt_url") if CFG.get("kind") == "xtream" else CFG.get("m3u_url") if CFG.get("kind") == "m3u" else CFG.get("portal")), "folder": DL_DIR, "build": WEB_BUILD,
                                "hidden": CFG.get("hidden") or {}, "vlc": bool(find_vlc())})
            elif u.path == "/api/update_info":
                m = UPD.manifest() if UPD.lan_server else {"builds": {}}
                self.send_json({"build": WEB_BUILD, "repo": UPD.repo, "share": bool(UPD.lan_server),
                                "ip": lan_ip(), "port": LAN_PORT, "status": UPD.status,
                                "shared": {k: v.get("build") for k, v in (m.get("builds") or {}).items()}})
            elif u.path == "/api/live":
                self.send_json(PORTAL.live())
            elif u.path == "/api/live_genres":
                self.send_json(PORTAL.live_genres())
            elif u.path == "/api/live_page":
                self.send_json(PORTAL.live_page(q.get("genre", "*"), int(q.get("page", "1")), q.get("search", "")))
            elif u.path == "/api/live_url":
                url = PORTAL.live_url(q.get("cmd", ""), q.get("direct") == "1")
                self.send_json({"url": proxied(url), "raw": url})
            elif u.path == "/api/epg":
                self.send_json(PORTAL.epg(q.get("id", "")))
            elif u.path == "/api/vod_cats":
                self.send_json(PORTAL.vod_cats(q.get("series") == "1"))
            elif u.path == "/api/vod":
                self.send_json(PORTAL.vod_items(q.get("series") == "1", q.get("cat", "*"),
                                                int(q.get("page", "1")), q.get("search", ""), q.get("byname") == "1"))
            elif u.path == "/api/seasons":
                self.send_json(PORTAL.seasons(q.get("id", ""), q.get("cmd", ""), q.get("direct") == "1", lazy=q.get("lazy") == "1"))
            elif u.path == "/api/episodes":
                self.send_json(PORTAL.season_episodes(q.get("id", ""), q.get("sid", "")))
            elif u.path == "/api/vod_url":
                ep = int(q["ep"]) if q.get("ep") else None
                url = PORTAL.vod_url(q.get("cmd", ""), ep, q.get("direct") == "1",
                                     movie_id=q.get("id", ""), season_id=q.get("sid", ""))
                self.send_json({"url": proxied(url), "raw": url})
            elif u.path == "/api/log":
                self.send_json({"build": WEB_BUILD, "lines": list(LOG)})
            elif u.path == "/api/downloads":
                self.send_json(DL.list())
            elif u.path == "/stream":
                self.stream(q.get("u", ""))
            elif u.path == "/file":
                self.serve_file(DL.path_of(q.get("id", "")))
            else:
                self.send_json({"error": "not found"}, 404)
        except PortalError as e:
            log("[error] %s: %s" % (u.path, e))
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
        if u.path == "/api/update_upload":
            # A new version of SimpleTV picked from the computer (Settings).
            n = int(self.headers.get("Content-Length") or 0)
            if n <= 0 or n > 20 * 1024 * 1024:
                return self.send_json({"error": "That doesn't look like a SimpleTV update file."}, 400)
            data = self.rfile.read(n)
            try:
                UPD.install(data)
                return self.send_json({"ok": True, "build": UPD.installed_build})
            except PortalError as e:
                return self.send_json({"error": str(e)}, 400)
        d = self.body_json()
        try:
            if u.path == "/api/setup":
                if d.get("mac"):
                    mac = str(d["mac"]).strip().upper()
                    if not re.match(r"^([0-9A-F]{2}:){5}[0-9A-F]{2}$", mac):
                        return self.send_json({"error": "That ID should look like 00:1A:79:12:34:56"}, 400)
                    CFG["mac"] = mac
                old = {k: CFG.get(k) for k in ("kind", "portal", "xt_url", "xt_user", "xt_pass", "m3u_url")}
                if d.get("m3u_url"):
                    CFG.update(kind="m3u", m3u_url=str(d["m3u_url"]).strip())
                if "portal" in d:
                    CFG["portal"] = str(d["portal"]).strip()
                    CFG["kind"] = "mac"
                if d.get("xt_url"):
                    CFG.update(kind="xtream", xt_url=str(d["xt_url"]).strip(), xt_user=str(d.get("xt_user") or "").strip(),
                               xt_pass=str(d.get("xt_pass") or "").strip())
                if d.get("kind") in ("mac", "xtream"):
                    CFG["kind"] = d["kind"]
                if CFG.get("portal") or CFG.get("kind") == "xtream":
                    try:
                        PORTAL.connect(force=True)
                    except Exception:
                        CFG.update(old)  # keep what worked before
                        save_cfg(CFG)
                        PORTAL.key = ""
                        raise
                save_cfg(CFG)
                self.send_json({"ok": True, "mac": CFG["mac"]})
            elif u.path == "/api/new_mac":
                CFG["mac"] = "00:1A:79:" + ":".join("%02X" % random.randint(0, 255) for _ in range(3))
                save_cfg(CFG)
                self.send_json({"mac": CFG["mac"]})
            elif u.path == "/api/download":
                ok = DL.add({"id": str(d.get("id")), "title": str(d.get("title")), "group": str(d.get("group")),
                             "cmd": str(d.get("cmd") or ""), "ep": d.get("ep"), "direct": bool(d.get("direct")),
                             "movie_id": str(d.get("movie_id") or ""), "season_id": str(d.get("season_id") or "")})
                self.send_json({"added": ok})
            elif u.path == "/api/open_vlc":
                # Play in VLC (smooth 4K). Only our own stream/file addresses.
                path = str(d.get("url") or "")
                if not path.startswith(("/stream?", "/file?")):
                    return self.send_json({"error": "bad url"}, 400)
                vlc = find_vlc()
                if not vlc:
                    return self.send_json({"error": "VLC isn't installed on this computer. Get it free at videolan.org, then try again.", "novlc": True}, 404)
                import subprocess
                subprocess.Popen([vlc, "--fullscreen", "--meta-title=%s" % str(d.get("title") or "SimpleTV"),
                                  "http://127.0.0.1:%d%s" % (PORT, path)],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
                self.send_json({"ok": True})
            elif u.path == "/api/hidden":
                # Folders the user chose to hide, per section (live, movies, shows).
                sec = str(d.get("sec") or "")
                if sec not in ("live", "movies", "shows"):
                    return self.send_json({"error": "Unknown section"}, 400)
                h = CFG.get("hidden") or {}
                h[sec] = [str(x) for x in (d.get("ids") or [])][:5000]
                CFG["hidden"] = h
                save_cfg(CFG)
                self.send_json({"ok": True, "hidden": h})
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
            elif u.path == "/api/quit":
                self.send_json({"ok": True})
                threading.Thread(target=lambda: (time.sleep(0.5), SERVER.shutdown()), daemon=True).start()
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
        h = {"User-Agent": UA, "X-User-Agent": "Model: MAG250; Link: WiFi",
             "Cookie": "mac=%s; stb_lang=en; timezone=Europe/London" % urllib.parse.quote(CFG.get("mac", ""))}
        if CFG.get("kind") == "xtream":
            h = {"User-Agent": Xtream.UA}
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
                # read1: hand over whatever has arrived right away (no waiting
                # to fill a big buffer), so the picture starts sooner.
                reader = getattr(r, "read1", r.read)
                while True:
                    chunk = reader(64 * 1024)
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
    url = "http://localhost:%d" % PORT
    # Already running? Open it again, unless it's an older copy: then close
    # that one and start this newer one in its place.
    try:
        with urllib.request.urlopen(url + "/api/state", timeout=1.5) as r:
            running = json.loads(r.read().decode("utf-8"))
        if int(running.get("build") or 0) >= WEB_BUILD:
            if "--no-browser" not in sys.argv:
                webbrowser.open(url)
            return
        req = urllib.request.Request(url + "/api/quit", data=b"{}", headers={"Content-Type": "application/json"})
        try:
            urllib.request.urlopen(req, timeout=3).read()
        except Exception:
            pass
        time.sleep(1.5)
    except Exception:
        pass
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
        print("Updated. Restarting...")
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
