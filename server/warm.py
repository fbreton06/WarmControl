#!/usr/bin/python3
"""Warm Control server side: discovers the radiators on MQTT, keeps their state
and history (SQLite) and serves the web dashboard.

Protocol: WarmControl/esp32/WarmCtrl/MQTT.md. The radiators publish their events
under warm/server/<name> (and warm/app/<name>) and answer the commands of the
server under warm/server/<command>.

Also applies the weekly eco schedules and the vacation (warm_schedule.py): the
commands it sends carry an id "plan-<n>", which tells their answers from the
manual changes (buttons, app, dashboard).
"""
import os
import json
import math
import time
import queue
import sqlite3
import itertools
from threading import RLock, Thread
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs
import warm_schedule as ws

WARM_SERVER = "warm/server"
WARM_APP = "warm/app"
WARM_TOPICS = "warm/#"

PING_PERIOD_S = 60
OFFLINE_S = 2*PING_PERIOD_S + 10
INFO_RETRY_S = 30
PROBE_RETRY_S = 3600
# The PID switches the relay in 5 s windows: heating is stored as a duty per bucket
HEAT_BUCKET_S = 300
HISTORY_KEEP_DAYS = 400
ORDER_MIN = 5.0
ORDER_MAX = 45.0
REQUEST_MAX_BYTES = 32768 # Schedules of every radiator in one request
# Schedule / vacation commands: resent while the radiator doesn't reach the wanted state
PLAN_RETRY_S = 60
PLAN_TRIES = 5
PLAN_ID = "plan-"
POWER_EVENT_S = 15 # Power event without id within this delay after a plan power command: its echo
# No schedule before the clock is set by NTP (no RTC on the Pi), unless it never is
CLOCK_SYNCED = "/run/systemd/timesync/synchronized"
CLOCK_WAIT_S = 600

# State field -> history column (booleans stored as 0/1, unknown as NULL)
TRACKED = (("measure", "measure"), ("order", "order_normal"), ("order_eco", "order_eco"),
           ("eco", "eco"), ("power", "power"), ("error", "error"))
UNKNOWN = (None,) * len(TRACKED)
# Message fields that are not part of the radiator state
META = ("action", "source", "name", "ok", "message", "command", "id")
# Commands whose answers and events are changes of the state a plan job wants
CHANGES = ("temp", "power", "orders")


def _db_value(value):
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, (int, float)) and math.isfinite(value):
        return value
    return None

def _order(value):
    if isinstance(value, bool) or not isinstance(value, (int, float, str)):
        raise ValueError(f"Unexpected order: {value}")
    value = float(value)
    if not math.isfinite(value):
        raise ValueError(f"Unexpected order: {value}")
    return round(min(max(value, ORDER_MIN), ORDER_MAX), 2)

def _label(source):
    label = source.rsplit('/', 1)[-1].replace('_', ' ')
    return label[:1].upper() + label[1:]

def _own(topic):
    return topic in (WARM_SERVER, WARM_APP) or topic.startswith((WARM_SERVER + "/", WARM_APP + "/"))

def _clock_synced():
    # Without systemd-timesyncd (test machine), the clock is trusted
    return os.path.exists(CLOCK_SYNCED) or not os.path.isdir(os.path.dirname(CLOCK_SYNCED))


class Warm:
    def __init__(self, db_path, publish, trace, clock=time.time, clock_ok=_clock_synced):
        self.__publish = publish
        self.__trace = trace
        self.__clock = clock
        self.__clock_ok = clock_ok
        self.__started = time.monotonic()
        self.__clock_ready = False
        self.__lock = RLock()
        self.__listeners = set()
        self.__devices = dict()
        self.__last = dict() # source -> last tracked values written in history
        self.__probed = dict() # candidate topic -> last probe
        self.__next_ping = 0
        self.__next_purge = 0
        self.__ids = itertools.count(1)
        self.__columns = ", ".join(column for _, column in TRACKED)
        # Committed by run(): one SD card write every 30 s at most (settings: at once)
        self.__db = sqlite3.connect(db_path, check_same_thread=False)
        self.__db.executescript("""
            CREATE TABLE IF NOT EXISTS devices(source TEXT PRIMARY KEY, name TEXT, label TEXT,
                state TEXT, first_seen REAL, last_seen REAL);
            CREATE TABLE IF NOT EXISTS history(source TEXT NOT NULL, ts REAL NOT NULL,
                measure REAL, order_normal REAL, order_eco REAL, eco INTEGER, power INTEGER, error INTEGER);
            CREATE INDEX IF NOT EXISTS history_source_ts ON history(source, ts);
            CREATE TABLE IF NOT EXISTS heat(source TEXT NOT NULL, ts REAL NOT NULL, duty REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS heat_source_ts ON heat(source, ts);
            CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        """)
        settings = dict(self.__db.execute("SELECT key, value FROM settings").fetchall())
        self.__schedules = json.loads(settings.get("schedules", "{}")) # source -> schedule
        # source -> timestamp of the last schedule edge applied (0: none); missing: apply the current mode
        self.__marks = json.loads(settings.get("marks", "{}"))
        self.__vacation = json.loads(settings.get("vacation", "null"))
        self.__restores = json.loads(settings.get("restores", "{}")) # source -> state to restore after a vacation
        now = self.__clock()
        rows = self.__db.execute("SELECT source, name, label, state, first_seen, last_seen FROM devices").fetchall()
        for source, name, label, state, first_seen, last_seen in rows:
            self.__devices[source] = self.__new_device(source, name, label, json.loads(state or "{}"), first_seen, last_seen, now)
            last = self.__db.execute(f"SELECT {self.__columns} FROM history WHERE source=? ORDER BY ts DESC LIMIT 1", (source,)).fetchone()
            self.__last[source] = tuple(last) if last else None
            # State unknown until the radiator answers: gap in the curves
            self.__record(source, now, UNKNOWN)
        self.__db.commit()
        self.__refresh_plans(now)

    @staticmethod
    def __new_device(source, name, label, state, first_seen, last_seen, now):
        state.pop("heat", None) # Unknown until the radiator answers
        state.pop("id", None) # Stored by older versions
        # fresh: full state received since the radiator (or the broker link) came back, so
        # that a command built from it doesn't undo a change made meanwhile (Bluetooth, buttons)
        return {"source":source, "name":name, "label":label or _label(source), "state":state,
                "first_seen":first_seen, "last_seen":last_seen, "online":False, "ok":True, "message":"",
                "info_at":0, "heat_on":False, "heat_since":now, "heat_time":0.0, "bucket":int(now // HEAT_BUCKET_S),
                "measure_ok":True, "fresh":False, "job":None, "plan":dict(), "plan_sig":None}

    @staticmethod
    def __view(device):
        view = {key:device[key] for key in ("source", "name", "label", "online", "last_seen", "ok", "message")}
        view["state"] = dict(device["state"])
        plan = dict(device["plan"])
        plan["pending"] = device["job"] is not None
        # Override: the eco mode differs from the schedule (manual change until the next edge)
        plan["override"] = (plan.get("eco") is not None and not plan["pending"] and device["online"]
                            and isinstance(device["state"].get("eco"), bool) and device["state"]["eco"] != plan["eco"])
        view["plan"] = plan
        return view

    def __record(self, source, stamp, values):
        last = self.__last.get(source)
        if values == last or (last is None and values == UNKNOWN):
            return
        self.__db.execute(f"INSERT INTO history(source, ts, {self.__columns}) VALUES (?, ?{', ?' * len(TRACKED)})", (source, stamp, *values))
        self.__last[source] = values

    def __heat(self, device, now):
        """Accumulates the heating time up to now and stores the elapsed buckets."""
        since = device["heat_since"]
        while True:
            end = (device["bucket"] + 1) * HEAT_BUCKET_S
            upto = min(now, end)
            if device["heat_on"] and upto > since:
                device["heat_time"] += upto - since
            since = upto
            if now < end:
                break
            if device["heat_time"] > 0:
                self.__db.execute("INSERT INTO heat(source, ts, duty) VALUES (?, ?, ?)",
                                  (device["source"], device["bucket"] * HEAT_BUCKET_S, round(min(device["heat_time"] / HEAT_BUCKET_S, 1.0), 3)))
            device["heat_time"] = 0.0
            device["bucket"] = device["bucket"] + 1 if device["heat_on"] else max(device["bucket"] + 1, int(now // HEAT_BUCKET_S))
        device["heat_since"] = now

    def __send(self, source, command, **args):
        try:
            self.__publish(f"{source}/{command}", {"command":command, "source":WARM_SERVER, **args})
        except Exception as exception:
            self.__trace.exception(f"Warm: {command} to {source} failed: {exception}")

    def __notify(self, view, event=None):
        for listener in list(self.__listeners):
            try:
                listener.put_nowait((event, view))
            except queue.Full:
                pass # Stalled client: it resyncs on reconnection

    def __save(self, key, value):
        """Settings: committed at once (rare changes that must survive a restart)."""
        self.__db.execute("INSERT INTO settings(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                          (key, json.dumps(value)))
        self.__db.commit()
        if key != "marks":
            self.__notify(self.__plan_config(self.__clock()), "plan")

    # MQTT side

    def on_connect(self):
        with self.__lock:
            for source, device in self.__devices.items():
                device["fresh"] = False # Messages may have been lost meanwhile
                device["info_at"] = self.__clock()
                self.__send(source, "info")

    def on_message(self, topic, payload):
        try:
            data = json.loads(payload.decode())
        except (UnicodeDecodeError, json.JSONDecodeError):
            return
        if not isinstance(data, dict):
            return
        if "action" not in data:
            self.__probe(topic, data)
            return # Command, not a radiator message
        source = data.get("source")
        if not isinstance(source, str) or not source or _own(source):
            return
        to_server = topic.startswith(WARM_SERVER + "/")
        if not to_server and not (topic.startswith(WARM_APP + "/") and "ok" in data):
            return # Event: also received under warm/server
        try:
            self.__update(source, data, to_server)
        except Exception as exception:
            # Not raised in the MQTT network thread: it would stop every subscription of garage.py
            self.__trace.exception(f"Warm: message from {source} failed: {exception}")

    def __probe(self, topic, data):
        # Retained <topic>/<hostname>/state of older firmwares: maybe a silent radiator
        levels = topic.split('/')
        if len(levels) < 3 or levels[-1] != "state" or "hostname" not in data:
            return
        candidate = '/'.join(levels[:-2])
        now = self.__clock()
        with self.__lock:
            if _own(candidate) or candidate in self.__devices or now - self.__probed.get(candidate, 0) < PROBE_RETRY_S:
                return
            self.__probed[candidate] = now
            self.__send(candidate, "ping")

    def __update(self, source, data, to_server):
        action = data["action"]
        now = self.__clock()
        with self.__lock:
            device = self.__devices.get(source)
            if device is None:
                device = self.__new_device(source, data.get("name"), None, dict(), now, now, now)
                self.__devices[source] = device
                self.__trace.info(f"Warm: discover {source} ({data.get('name')})")
            elif not device["online"]:
                self.__trace.info(f"Warm: {source} online")
            was_online = device["online"]
            state = device["state"]
            job = device["job"]
            ident = data.get("id")
            ours = job is not None and isinstance(ident, str) and ident in job["ids"]
            before = {key:state.get(key) for key in job["target"]} if job is not None and job["target"] else None
            if action == "power" and "power" not in data:
                state["power"] = data.get("state")
            elif action == "temp" and "order_eco" not in data:
                # Event: active order, according to the eco mode
                state["eco"] = data.get("eco")
                state["order_eco" if data.get("eco") is True else "order"] = data.get("order")
            else:
                fields = {key:value for key, value in data.items() if key not in META}
                if action == "meas":
                    device["measure_ok"] = True
                elif not device["measure_ok"]:
                    fields.pop("measure", None)
                state.update(fields)
            if action == "online":
                # Rebooted: the firmware reports 0 °C until its first reading, which comes as a meas event
                device["measure_ok"] = False
                state["measure"] = None
            if isinstance(data.get("name"), str):
                device["name"] = data["name"]
            device["online"] = True
            device["last_seen"] = now
            if action == "online":
                device["fresh"] = False # Reconnected: changes made meanwhile were not published
                device["info_at"] = 0
            elif all(key in data for key in ("power", "eco", "order", "order_eco")):
                device["fresh"] = True # Full state: answer to a command or to info
            elif not was_online:
                device["fresh"] = False
            if to_server and "ok" in data and action not in ("ping", "info"):
                device["ok"] = data["ok"] is True
                message = str(data.get("message", ""))
                device["message"] = f"Programmation : {message}" if ours else message
            self.__heat(device, now)
            device["heat_on"] = state.get("heat") is True
            self.__record(source, now, tuple(_db_value(state.get(key)) for key, _ in TRACKED))
            self.__db.execute("INSERT INTO devices(source, name, label, state, first_seen, last_seen) VALUES (?, ?, ?, ?, ?, ?)"
                              " ON CONFLICT(source) DO UPDATE SET name=excluded.name, state=excluded.state, last_seen=excluded.last_seen",
                              (source, device["name"], device["label"], json.dumps(state), device["first_seen"], now))
            if not device["fresh"] and now - device["info_at"] > INFO_RETRY_S:
                # Discovered by an event, or back: full state wanted
                device["info_at"] = now
                self.__send(source, "info")
            echo = action == "power" and "power" not in data and now - job["power_at"] < POWER_EVENT_S if job is not None else False
            if before is not None and not ours and not echo and action in CHANGES and device["job"] is job:
                # Manual change (buttons, app, dashboard) against the job: it has the last word
                if any(state.get(key) != before[key] and not ws.matches(state, {key:value}) for key, value in job["target"].items()):
                    self.__done(source, device, "changement manuel", now)
            if device["job"] is not None:
                self.__drive(source, device, now)
            view = self.__view(device)
        self.__notify(view)

    def run(self):
        """Called every 30 s: ping, offline detection, heat buckets, schedules and vacation, commit, purge."""
        now = self.__clock()
        with self.__lock:
            offline = set()
            for source, device in self.__devices.items():
                self.__heat(device, now)
                if device["online"] and now - device["last_seen"] > OFFLINE_S:
                    device["online"] = False
                    device["fresh"] = False
                    device["heat_on"] = False
                    device["state"].pop("heat", None)
                    self.__trace.info(f"Warm: {source} offline")
                    self.__record(source, now, UNKNOWN)
                    offline.add(source)
            changed = self.__plan(now)
            changed = [self.__view(device) for source, device in self.__devices.items() if source in offline or source in changed]
            if now >= self.__next_ping:
                self.__next_ping = now + PING_PERIOD_S
                for source in self.__devices:
                    self.__send(source, "ping")
            if now >= self.__next_purge:
                self.__next_purge = now + 24*3600
                for table in ("history", "heat"):
                    self.__db.execute(f"DELETE FROM {table} WHERE ts < ?", (now - HISTORY_KEEP_DAYS*24*3600,))
            self.__db.commit()
        for view in changed:
            self.__notify(view)

    def close(self):
        with self.__lock:
            now = self.__clock()
            for source, device in self.__devices.items():
                self.__heat(device, now)
                self.__record(source, now, UNKNOWN)
            self.__db.commit()
            self.__db.close()

    # Schedules and vacation (under the lock)

    def __plan(self, now):
        """Starts / drives the jobs that apply the schedule edges, the vacation steps and the
        restores after a vacation. Returns the sources whose plan view changed."""
        if not self.__clock_ready:
            if not (self.__clock_ok() or time.monotonic() - self.__started > CLOCK_WAIT_S):
                return self.__refresh_plans(now)
            self.__clock_ready = True
        vacation = self.__vacation
        if vacation is not None and ws.phase(vacation, now) == "back":
            self.__close_vacation(vacation)
        for source, device in self.__devices.items():
            self.__want(source, device, now)
            if device["job"] is not None:
                self.__drive(source, device, now)
        return self.__refresh_plans(now)

    def __close_vacation(self, vacation):
        """Return: the radiators reached during the absence and not restored yet are to be
        restored (at once, or when they come back), the vacation is over."""
        for source in vacation["sources"]:
            snap = vacation["snapshot"].get(source)
            if snap is None or vacation["steps"].get(source) == "back":
                continue # Never reached (offline all along): nothing to restore
            frost = snap.get("frost") is True or vacation["mode"] == "frost"
            self.__restores[source] = {"id":vacation["id"], "mode":vacation["mode"], "done":vacation["steps"].get(source),
                                       "snapshot":dict(snap, frost=frost)}
        self.__trace.info(f"Warm: vacation over, to restore: {', '.join(sorted(self.__restores)) or 'none'}")
        self.__vacation = None
        self.__save("restores", self.__restores)
        self.__save("vacation", None)

    def __in_vacation(self, source, now):
        """Step of the vacation in progress for this radiator ("away", "preheat"), else None."""
        vacation = self.__vacation
        if vacation is None or source not in vacation["sources"]:
            return None
        step = ws.phase(vacation, now)
        return step if step in ("away", "preheat") else None

    def __want(self, source, device, now):
        """Job wanted for a radiator: ("vac", vacation id, step), ("rst", vacation id, "back")
        or ("sch", edge ts, eco). Priority: vacation, restore, schedule."""
        want = None
        step = self.__in_vacation(source, now)
        schedule = self.__schedules.get(source)
        if step is not None:
            # The schedule is suspended until the return
            if ws.STEPS.index(self.__vacation["steps"].get(source)) < ws.STEPS.index(step):
                want = ("vac", self.__vacation["id"], step)
        elif source in self.__restores:
            want = ("rst", self.__restores[source]["id"], "back")
        elif schedule is not None and schedule["enabled"]:
            mode, previous, _ = ws.timeline(schedule, now)
            mark = self.__marks.get(source)
            if mark is None or (previous is not None and previous[0] > mark):
                want = ("sch", previous[0] if previous else None, mode)
        job = device["job"]
        if want is None:
            if job is not None:
                self.__trace.info(f"Warm: {source} {job['key'][0]} {job['key'][2]} dropped")
                device["job"] = None
        elif job is None or job["key"] != want:
            device["job"] = {"key":want, "target":{"eco":want[2]} if want[0] == "sch" else None,
                             "synced":False, "tries":0, "sent_at":0, "power_at":0, "ids":set()}

    def __schedule_mode(self, source, now):
        schedule = self.__schedules.get(source)
        if schedule is None or not schedule["enabled"]:
            return None
        return ws.timeline(schedule, now)[0]

    def __drive(self, source, device, now):
        """Reads the radiator state once (info), then sends the job commands, and resends them
        while it doesn't reach the target."""
        job = device["job"]
        kind, key, step = job["key"]
        if (kind == "vac" and (self.__vacation is None or self.__vacation["id"] != key)) or \
           (kind == "rst" and self.__restores.get(source, {}).get("id") != key):
            device["job"] = None # Vacation / restore gone meanwhile
            return
        if not device["online"]:
            return
        if not job["synced"]:
            # Changes over Bluetooth or the radiator web portal are not published on MQTT:
            # current state wanted before building commands or a snapshot from it
            job["synced"] = True
            device["fresh"] = False
            device["info_at"] = now
            self.__send(source, "info")
            return
        if not device["fresh"]:
            return # Until its answer to info
        state = device["state"]
        if job["target"] is None:
            if kind == "vac":
                vacation = self.__vacation
                snap = vacation["snapshot"].get(source)
                if snap is None:
                    # Not restored from a previous vacation: its state before that one
                    restore = self.__restores.pop(source, None)
                    snap = restore["snapshot"] if restore is not None else ws.snapshot(state)
                    vacation["snapshot"][source] = snap
                    if restore is not None:
                        self.__save("restores", self.__restores)
                    self.__save("vacation", vacation) # Before any command: needed to restore the radiator
                job["target"] = ws.vacation_target(vacation, step, vacation["steps"].get(source), snap, self.__schedule_mode(source, now))
            else:
                restore = self.__restores[source]
                job["target"] = ws.vacation_target(restore, "back", restore["done"], restore["snapshot"], self.__schedule_mode(source, now))
        if ws.matches(state, job["target"]):
            self.__done(source, device, "ok", now)
            return
        if not all(isinstance(state.get(k), (int, float)) and not isinstance(state.get(k), bool) for k in ("order", "order_eco")):
            return # Orders unknown: nothing safe to send
        if now - job["sent_at"] < PLAN_RETRY_S:
            return
        if job["tries"] >= PLAN_TRIES:
            device["ok"] = False
            device["message"] = "Programmation : le radiateur n'a pas suivi"
            self.__done(source, device, "échec", now)
            return
        job["sent_at"] = now
        job["tries"] += 1
        for command, payload in ws.commands(state, job["target"]):
            ident = f"{PLAN_ID}{next(self.__ids)}"
            job["ids"].add(ident)
            if command == "power":
                job["power_at"] = now # The firmware also publishes a power event, without id
            self.__trace.info(f"Warm: {source} <- {command} {payload} ({kind} {step})")
            self.__send(source, command, id=ident, **payload)

    def __done(self, source, device, result, now):
        kind, key, what = device["job"]["key"]
        device["job"] = None
        self.__trace.info(f"Warm: {source} {kind} {what}: {result}")
        if kind == "sch":
            self.__marks[source] = key or 0
            self.__save("marks", self.__marks)
        elif kind == "vac":
            if self.__vacation is not None and self.__vacation["id"] == key:
                self.__vacation["steps"][source] = what
                self.__save("vacation", self.__vacation)
        elif self.__restores.get(source, {}).get("id") == key:
            del self.__restores[source]
            self.__save("restores", self.__restores)
            # The schedule takes over from its last edge
            schedule = self.__schedules.get(source)
            if schedule is not None and schedule["enabled"]:
                previous = ws.timeline(schedule, now)[1]
                self.__marks[source] = previous[0] if previous else 0
                self.__save("marks", self.__marks)
        self.__refresh_plan(source, device, now)

    def __refresh_plan(self, source, device, now):
        """Plan part of the view: schedule mode, next edge, vacation step. True if changed."""
        vacation = self.__in_vacation(source, now) or ("restore" if source in self.__restores else None)
        plan = {"scheduled":False, "eco":None, "next":None, "vacation":vacation}
        schedule = self.__schedules.get(source)
        if schedule is not None and schedule["enabled"]:
            plan["scheduled"] = True
            if vacation is None:
                mode, _, following = ws.timeline(schedule, now)
                plan["eco"] = mode
                plan["next"] = list(following) if following else None
        signature = (plan, device["job"] is not None)
        if signature == device["plan_sig"]:
            return False
        device["plan"] = plan
        device["plan_sig"] = signature
        return True

    def __refresh_plans(self, now):
        return {source for source, device in self.__devices.items() if self.__refresh_plan(source, device, now)}

    def __plan_config(self, now):
        vacation = None
        if self.__vacation is not None:
            vacation = {key:self.__vacation[key] for key in ("id", "start", "end", "preheat_h", "mode", "frost", "sources", "steps")}
            vacation["phase"] = ws.phase(self.__vacation, now)
            vacation["preheat_at"] = ws.preheat_at(self.__vacation)
        return json.loads(json.dumps({
            "now":now, "schedules":self.__schedules, "vacation":vacation, "restores":sorted(self.__restores),
            "limits":{"frost":ws.FROST_DEFAULT, "frost_min":ws.FROST_MIN, "frost_max":ws.FROST_MAX,
                      "preheat_h":ws.PREHEAT_DEFAULT_H, "preheat_max_h":ws.PREHEAT_MAX_H, "max_ranges":ws.MAX_RANGES}}))

    def __replan(self, now):
        """After a change of the settings: apply at once, views to notify (outside the lock)."""
        changed = self.__plan(now)
        return [self.__view(device) for source, device in self.__devices.items() if source in changed or device["job"] is not None]

    # Web side

    def add_listener(self):
        listener = queue.Queue(maxsize=100)
        with self.__lock:
            self.__listeners.add(listener)
        return listener

    def remove_listener(self, listener):
        with self.__lock:
            self.__listeners.discard(listener)

    def devices(self):
        with self.__lock:
            return sorted((self.__view(device) for device in self.__devices.values()), key=lambda view: view["label"].lower())

    def history(self, source, hours):
        hours = min(max(float(hours), 1.0), HISTORY_KEEP_DAYS*24.0)
        now = self.__clock()
        start = now - hours*3600
        with self.__lock:
            before = self.__db.execute(f"SELECT ts, {self.__columns} FROM history WHERE source=? AND ts<? ORDER BY ts DESC LIMIT 1", (source, start)).fetchone()
            rows = self.__db.execute(f"SELECT ts, {self.__columns} FROM history WHERE source=? AND ts>=? ORDER BY ts", (source, start)).fetchall()
            heat = self.__db.execute("SELECT ts, duty FROM heat WHERE source=? AND ts>=? ORDER BY ts", (source, start - HEAT_BUCKET_S)).fetchall()
        if before:
            rows.insert(0, before)
        return {"source":source, "start":start, "end":now, "columns":["ts"] + [key for key, _ in TRACKED],
                "rows":[list(row) for row in rows], "heat_bucket":HEAT_BUCKET_S, "heat":[list(row) for row in heat]}

    def command(self, source, command, args):
        with self.__lock:
            if source not in self.__devices:
                raise ValueError(f"Unknown radiator: {source}")
        if command == "power":
            payload = {"state":args.get("state") is True}
        elif command == "temp":
            payload = {"eco":args.get("eco") is True, "order":_order(args.get("order"))}
        elif command == "orders":
            order = _order(args.get("order"))
            payload = {"order":order, "order_eco":min(_order(args.get("order_eco")), order)}
        elif command in ("info", "ping"):
            payload = dict()
        else:
            raise ValueError(f"Unexpected command: {command}")
        self.__trace.info(f"Warm: {source} <- {command} {payload}")
        self.__send(source, command, **payload)

    def rename(self, source, label):
        with self.__lock:
            device = self.__devices.get(source)
            if device is None:
                raise ValueError(f"Unknown radiator: {source}")
            device["label"] = label.strip()[:40] or _label(source)
            self.__db.execute("UPDATE devices SET label=? WHERE source=?", (device["label"], source))
            self.__db.commit()
            view = self.__view(device)
        self.__notify(view)
        return view

    def plan(self):
        with self.__lock:
            return self.__plan_config(self.__clock())

    def set_schedules(self, schedules):
        """{source: schedule}: saved, then applied at once (current mode of each one)."""
        if not isinstance(schedules, dict) or not schedules:
            raise ValueError("Programmes attendus")
        now = self.__clock()
        with self.__lock:
            clean = dict()
            for source, value in schedules.items():
                if source not in self.__devices:
                    raise ValueError(f"Unknown radiator: {source}")
                clean[source] = ws.validate_schedule(value)
            for source, schedule in clean.items():
                self.__schedules[source] = schedule
                self.__marks.pop(source, None)
                self.__trace.info(f"Warm: {source} schedule {'on' if schedule['enabled'] else 'off'} {schedule['days']}")
            self.__save("marks", self.__marks)
            self.__save("schedules", self.__schedules)
            views = self.__replan(now)
            config = self.__plan_config(now)
        for view in views:
            self.__notify(view)
        return config

    def resume(self, source):
        """Back to the schedule after a manual change, without waiting for the next edge."""
        now = self.__clock()
        with self.__lock:
            if source not in self.__devices:
                raise ValueError(f"Unknown radiator: {source}")
            self.__marks.pop(source, None)
            self.__save("marks", self.__marks)
            views = self.__replan(now)
            config = self.__plan_config(now)
        for view in views:
            self.__notify(view)
        return config

    def vacation(self, data):
        """action: "set" (new or planned one replaced), "edit" (end, preheat_h), "back" (now), "cancel" (planned),
        "forget" (radiators still to restore after a vacation)."""
        action = data.get("action")
        now = self.__clock()
        with self.__lock:
            current = self.__vacation
            phase = ws.phase(current, now) if current is not None else None
            started = phase is not None # A vacation at its return is closed by __plan
            if action == "forget":
                # Radiators that will never come back: no more restore waiting for them
                self.__trace.info(f"Warm: restores forgotten: {', '.join(sorted(self.__restores))}")
                self.__restores.clear()
                self.__save("restores", self.__restores)
                vacation = current
            elif action == "set":
                if started:
                    raise ValueError("Absence en cours : changer le retour, ou « Je rentre »")
                vacation = ws.validate_vacation(data, set(self.__devices), now)
                if current is not None:
                    vacation["id"] = max(vacation["id"], current["id"] + 1)
            elif current is None:
                raise ValueError("Aucune absence programmée")
            elif action == "edit":
                if not started:
                    raise ValueError("Seule une absence en cours se modifie ; sinon, la reprogrammer")
                vacation = ws.edit_vacation(current, data, now)
            elif action == "back":
                vacation = ws.edit_vacation(current, {"end":now}, now) if started else None
            elif action == "cancel":
                if started:
                    raise ValueError("Absence commencée : « Je rentre » pour l'arrêter")
                vacation = None
            else:
                raise ValueError(f"Unexpected action: {action}")
            self.__trace.info(f"Warm: vacation {action} {json.dumps(vacation)}")
            self.__vacation = vacation
            self.__save("vacation", vacation)
            views = self.__replan(now)
            config = self.__plan_config(now)
        for view in views:
            self.__notify(view)
        return config


class WebServer:
    def __init__(self, warm, port, page, trace):
        handler = type("Handler", (_Handler,), {"warm":warm, "page":page})
        self.__server = ThreadingHTTPServer(("", port), handler)
        self.__server.daemon_threads = True
        Thread(target=self.__server.serve_forever, name="web", daemon=True).start()
        trace.info(f"Web dashboard on port {port}")

    def close(self):
        self.__server.shutdown()
        self.__server.server_close()


class _Handler(BaseHTTPRequestHandler):
    warm = None
    page = None
    server_version = "WarmServer/1.0"

    def log_message(self, format, *args):
        pass # Requests not traced

    def __send(self, body, content_type, status=200):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def __send_json(self, value, status=200):
        self.__send(json.dumps(value).encode(), "application/json; charset=utf-8", status)

    def do_GET(self):
        url = urlparse(self.path)
        query = parse_qs(url.query)
        try:
            if url.path in ("/", "/index.html"):
                with open(self.page, "rb") as handle:
                    self.__send(handle.read(), "text/html; charset=utf-8")
            elif url.path == "/api/devices":
                self.__send_json({"devices":self.warm.devices()})
            elif url.path == "/api/history":
                self.__send_json(self.warm.history(query["source"][0], query.get("hours", ["24"])[0]))
            elif url.path == "/api/plan":
                self.__send_json(self.warm.plan())
            elif url.path == "/api/events":
                self.__events()
            else:
                self.__send_json({"error":"Not found"}, 404)
        except (KeyError, ValueError) as exception:
            self.__send_json({"error":str(exception)}, 400)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        url = urlparse(self.path)
        try:
            # JSON only: a cross-site form can't post it without a CORS preflight
            if self.headers.get_content_type() != "application/json":
                self.__send_json({"error":"JSON expected"}, 415)
                return
            length = int(self.headers.get("Content-Length", 0))
            if length > REQUEST_MAX_BYTES:
                raise ValueError("Request too large")
            data = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(data, dict):
                raise ValueError("JSON object expected")
            if url.path == "/api/command":
                self.warm.command(str(data["source"]), str(data["command"]), data)
                self.__send_json({"ok":True})
            elif url.path == "/api/label":
                self.__send_json(self.warm.rename(str(data["source"]), str(data.get("label", ""))))
            elif url.path == "/api/schedule":
                self.__send_json(self.warm.set_schedules(data["schedules"]))
            elif url.path == "/api/schedule/resume":
                self.__send_json(self.warm.resume(str(data["source"])))
            elif url.path == "/api/vacation":
                self.__send_json(self.warm.vacation(data))
            else:
                self.__send_json({"error":"Not found"}, 404)
        except (KeyError, ValueError) as exception:
            self.__send_json({"error":str(exception)}, 400)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def __events(self):
        """Server-Sent Events: all the radiators, then each change."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        listener = self.warm.add_listener()
        try:
            self.wfile.write(f"retry: 3000\nevent: devices\ndata: {json.dumps(self.warm.devices())}\n\n".encode())
            self.wfile.write(f"event: plan\ndata: {json.dumps(self.warm.plan())}\n\n".encode())
            while True:
                try:
                    event, data = listener.get(timeout=20)
                    self.wfile.write(f"{'event: ' + event + chr(10) if event else ''}data: {json.dumps(data)}\n\n".encode())
                except queue.Empty:
                    self.wfile.write(b": keepalive\n\n")
        except OSError:
            pass # Client gone
        finally:
            self.warm.remove_listener(listener)
