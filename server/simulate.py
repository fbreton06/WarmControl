#!/usr/bin/python3
"""Local test of the dashboard: Warm + WebServer with simulated radiators, no MQTT.

    python3 simulate.py [port]      then open http://localhost:8765/

Seeds 7 days of synthetic history in a temporary database. The simulated
radiators answer the commands (ping, info, power, temp, orders) like the
firmware does (with the id of the command; the salon one runs V3.0.5: temp
without order), and the salon one toggles its
relay every 2.5 s. Schedules and vacation run on the real clock: see
test_warm.py for the accelerated scenarios.
"""
import json
import math
import os
import queue
import random
import sqlite3
import sys
import tempfile
import threading
import time
import warm
import warm_schedule

HERE = os.path.dirname(os.path.abspath(__file__))
PAGE = os.path.join(HERE, "warm_dashboard.html")
DB = os.path.join(tempfile.gettempdir(), "warm_simulate.db")

DEVICES = {
    "warm/salon": dict(name="salonwarmctrl", version="V3.0.5", ip="192.168.1.40", power=True, eco=False, order=19.5, order_eco=17.0, measure=19.4, heat=False, error=False),
    "warm/hall": dict(name="hallwarmctrl", version="V3.0.3", ip="192.168.1.41", power=True, eco=True, order=19.5, order_eco=17.0, measure=17.2, heat=True, error=False),
    "warm/chambre_amis": dict(name="chambrewarmctrl", version="V3.0.3", ip="192.168.1.42", power=False, eco=False, order=18.0, order_eco=16.0, measure=14.9, heat=False, error=False),
}
OFFLINE = {"warm/bureau": dict(name="bureauwarmctrl", order=20.0, order_eco=17.0, measure=18.0)}


class Trace:
    def info(self, message): print("INFO", message, flush=True)
    def warning(self, message): print("WARN", message, flush=True)
    def exception(self, message): print("EXC", message, flush=True)


def seed():
    if os.path.exists(DB):
        os.remove(DB)
    warm.Warm(DB, lambda topic, payload: None, Trace()).close() # Schema
    db = sqlite3.connect(DB)
    now = time.time()
    start = now - 7*86400
    for source, d in list(DEVICES.items()) + list(OFFLINE.items()):
        gone = 5*3600 if source in OFFLINE else 0
        db.execute("INSERT INTO devices VALUES (?, ?, ?, ?, ?, ?)", (source, d["name"], None, "{}", start, now - gone))
        t, measure = start, d["measure"]
        while t < now - max(gone, 60):
            hour = time.localtime(t).tm_hour
            eco = 1 if hour >= 23 or hour < 6 or 9 <= hour < 17 else 0
            order = d["order_eco"] if eco else d["order"]
            power = 0 if source == "warm/chambre_amis" and t > now - 2*86400 else 1
            target = order if power else 13.5 + 2*math.sin(t / 86400 * 2*math.pi)
            measure += (target - measure) * 0.08 + random.uniform(-0.12, 0.12)
            db.execute("INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (source, t, round(measure, 1), d["order"], d["order_eco"], eco, power, 0))
            for k in range(4):
                duty = max(0.0, min(1.0, (order - measure) * 0.6 + 0.25 + random.uniform(-0.1, 0.1))) if power else 0
                if duty > 0.02:
                    db.execute("INSERT INTO heat VALUES (?, ?, ?)", (source, int((t + k*300) // 300) * 300, round(duty, 3)))
            t += 1200
        if gone:
            db.execute("INSERT INTO history VALUES (?, ?, ?, ?, ?, ?, ?, ?)", (source, now - gone, None, None, None, None, None, None))
    db.commit()
    db.close()


def main():
    seed()
    state = {source: dict(d) for source, d in DEVICES.items()}
    server = {}

    def receive(topic, payload):
        server["warm"].on_message(topic, json.dumps(payload).encode())

    def answer(source, action, message, ident=None):
        d = state[source]
        payload = {key:value for key, value in d.items() if key != "name"}
        payload.update(action=action, source=source, name=d["name"], ok=True, message=message,
                       hostname=d["name"], wifi="connected", mqtt=True, topic=source)
        if ident is not None:
            payload["id"] = ident # Echoed like the firmware
        receive(f"warm/server/{action}", payload)

    def event(source, action, **fields):
        receive(f"warm/server/{source.split('/', 1)[1]}", dict(fields, action=action, source=source, name=state[source]["name"]))

    commands = queue.Queue()

    def publish(topic, payload):
        source, command = topic.rsplit("/", 1)
        if source in state: # Offline radiator: no answer
            commands.put((source, command, payload))

    def radio():
        """Commands handled one by one, in order, like the firmware (answers in order)."""
        while True:
            source, command, payload = commands.get()
            d = state[source]
            ident = payload.get("id")
            time.sleep(0.1)
            if command == "ping":
                receive("warm/server/ping", {"version":d["version"], "ok":True, "message":d["version"], "action":"ping", "source":source, "name":d["name"]})
            elif command == "info":
                answer(source, "info", "État", ident)
            elif command == "power":
                changed = d["power"] != payload["state"]
                d["power"] = payload["state"]
                d["heat"] = d["heat"] and d["power"]
                if changed:
                    event(source, "power", state=d["power"]) # Like the PWR button
                answer(source, "power", "Radiateur allumé" if d["power"] else "Radiateur éteint", ident)
            elif command == "temp":
                if "order" not in payload and warm_schedule.firmware(d) < warm_schedule.FIRMWARE_ECO_ONLY:
                    continue # Older firmware: refused (the server never sends it to them)
                d["eco"] = payload["eco"]
                if "order" not in payload:
                    pass # V3.0.5: eco mode only, orders kept
                elif d["eco"]:
                    d["order_eco"] = min(max(payload["order"], 5.0), d["order"])
                else:
                    d["order"] = max(min(payload["order"], 45.0), d["order_eco"])
                answer(source, "temp", "Consigne appliquée", ident)
            elif command == "orders":
                d["order"] = min(max(payload["order"], 5.0), 45.0)
                d["order_eco"] = min(max(payload["order_eco"], 5.0), d["order"])
                answer(source, "orders", "Consignes appliquées", ident)

    threading.Thread(target=radio, daemon=True).start()

    server["warm"] = warm.Warm(DB, publish, Trace())
    warm.WebServer(server["warm"], int(sys.argv[1]) if len(sys.argv) > 1 else 8765, PAGE, Trace())
    server["warm"].on_connect()
    tick = 0
    while True:
        time.sleep(2.5)
        tick += 1
        d = state["warm/salon"]
        if d["power"]:
            d["heat"] = not d["heat"] # PID window of the firmware
            event("warm/salon", "heat", heat=d["heat"])
        if tick % 8 == 0:
            for source in ("warm/salon", "warm/hall"):
                state[source]["measure"] = round(state[source]["measure"] + random.choice((-0.1, 0.1)), 1)
                event(source, "meas", measure=state[source]["measure"])
        if tick % 12 == 0:
            server["warm"].run()


if __name__ == "__main__":
    main()
