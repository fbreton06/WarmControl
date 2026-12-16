#!/usr/bin/python3
"""Tests of the weekly eco schedule and the vacation (warm_schedule.py + warm.py).

    python3 -m unittest test_warm -v

The radiators are emulated like the firmware (radiator.cpp, temp.cpp): answers with the
full state under warm/server/<command> (with the id of the command), events under
warm/server/<name>, orders clamped (eco <= normal).
"""
import json
import os
import tempfile
import unittest
from datetime import datetime
import warm
import warm_schedule as ws

TZ = ws.TZ


def at(*args):
    return datetime(*args, tzinfo=TZ).timestamp()

def hm(text):
    h, m = text.split(":")
    return int(h)*60 + int(m)

def week(*ranges, days=range(7)):
    """Same eco ranges ("22:00", "06:30") on the given days (0 = Monday)."""
    result = [[] for _ in range(7)]
    for d in days:
        for start, end in ranges:
            s, e = hm(start), hm(end)
            result[d].append([s, e if e > s else e + ws.DAY_MIN])
    return {"enabled":True, "days":result}


class Trace:
    def __init__(self): self.lines = list()
    def info(self, message): self.lines.append(message)
    def warning(self, message): self.lines.append("WARN " + message)
    def exception(self, message): raise AssertionError(message)


class Firmware:
    """One emulated radiator."""
    def __init__(self, source, power=True, eco=False, order=19.0, order_eco=16.0, version="V3.0.4"):
        self.source, self.name = source, source.split("/", 1)[1] + "warmctrl"
        self.version = version
        self.power, self.eco, self.order, self.order_eco = power, eco, order, order_eco
        self.online = True
        self.received = list()

    def state(self):
        return {"version":self.version, "hostname":self.name, "topic":self.source, "power":self.power, "eco":self.eco,
                "order":self.order, "order_eco":self.order_eco, "measure":18.0, "heat":False, "error":False}

    def command(self, command, payload, out):
        self.received.append((command, {k:v for k, v in payload.items() if k not in ("command", "source", "id")}))
        message = "OK"
        if command == "power":
            changed = payload["state"] != self.power
            self.power = payload["state"]
            if changed:
                self.event("power", out, state=self.power)
        elif command == "temp":
            if "order" not in payload and ws.firmware({"version":self.version}) < ws.FIRMWARE_ECO_ONLY:
                out.append((f"{payload['source']}/{command}", dict(self.state(), action=command, source=self.source,
                            name=self.name, ok=False, message="Commande non supportée : temp", **({"id":payload["id"]} if "id" in payload else {}))))
                return
            self.eco = payload["eco"]
            if "order" not in payload:
                pass # V3.0.5: eco mode only, orders kept
            elif self.eco:
                self.order_eco = min(max(payload["order"], 5.0), self.order)
            else:
                self.order = max(min(payload["order"], 45.0), self.order_eco)
        elif command == "orders":
            self.order = min(max(payload["order"], 5.0), 45.0)
            self.order_eco = min(max(payload["order_eco"], 5.0), self.order)
        answer = dict(self.state(), action=command, source=self.source, name=self.name, ok=True, message=message)
        if command == "ping":
            answer = {"version":"V3.0.4", "action":"ping", "source":self.source, "name":self.name, "ok":True, "message":"V3.0.4"}
        if "id" in payload:
            answer["id"] = payload["id"]
        out.append((f"{payload['source']}/{command}", answer))

    def event(self, action, out, **fields):
        out.append((f"warm/server/{self.source.split('/', 1)[1]}", dict(fields, action=action, source=self.source, name=self.name)))


class Bench:
    """Warm + emulated radiators + fake clock. Messages are delivered by pump()."""
    def __init__(self, test, start, radiators, db=None):
        self.test = test
        self.now = start
        self.radiators = {r.source: r for r in radiators}
        self.db = db or os.path.join(tempfile.mkdtemp(), "warm.db")
        self.trace = Trace()
        self.outbox = list()
        self.inbox = list()
        self.warm = warm.Warm(self.db, self.publish, self.trace, clock=lambda: self.now, clock_ok=lambda: True)
        self.closed = False
        test.addCleanup(self.close)
        self.warm.on_connect()
        for r in radiators:
            r.event("online", self.inbox, version="V3.0.4", power=r.power)
        self.pump()

    def publish(self, topic, payload):
        self.outbox.append((topic, payload))

    def close(self):
        if not self.closed:
            self.closed = True
            self.warm.close()

    def pump(self):
        for _ in range(100):
            if not self.outbox and not self.inbox:
                return
            outbox, self.outbox = self.outbox, list()
            for topic, payload in outbox:
                source, command = topic.rsplit("/", 1)
                radiator = self.radiators.get(source)
                if radiator is not None and radiator.online:
                    radiator.command(command, payload, self.inbox)
            inbox, self.inbox = self.inbox, list()
            for topic, payload in inbox:
                self.warm.on_message(topic, json.dumps(payload).encode())
        raise AssertionError("Messages loop")

    def run(self, until=None, step=30):
        """run() every 30 s up to `until` (or once)."""
        while True:
            self.warm.run()
            self.pump()
            if until is None or self.now >= until:
                return
            self.now = min(self.now + step, until)

    def clear(self):
        for r in self.radiators.values():
            r.received.clear()

    def view(self, source):
        return next(v for v in self.warm.devices() if v["source"] == source)

    def manual(self, source, **changes):
        """Change on the radiator itself (buttons): published as events."""
        r = self.radiators[source]
        if "eco" in changes:
            r.eco = changes["eco"]
            r.event("temp", self.inbox, eco=r.eco, order=r.order_eco if r.eco else r.order)
        if "power" in changes:
            r.power = changes["power"]
            r.event("power", self.inbox, state=r.power)
        self.pump()


# Pure functions

class ScheduleTest(unittest.TestCase):
    def test_validate(self):
        self.assertEqual(ws.validate_schedule(week(("22:00", "06:30"))), week(("22:00", "06:30")))
        for bad in ({"days":[[]]*6}, {"days":[[[0, 0]]] + [[]]*6}, {"days":[[[1400, 1440 + 1400 + 1]]] + [[]]*6},
                    {"days":[[[-1, 10]]] + [[]]*6}, {"days":[[[0, 10.5]]] + [[]]*6}, {"days":[[[True, 10]]] + [[]]*6}):
            with self.assertRaises(ValueError):
                ws.validate_schedule(bad)
        self.assertFalse(ws.validate_schedule({"days":[[]]*7})["enabled"])

    def test_eco_at(self):
        days = week(("22:00", "06:30"), days=[6])["days"] # Sunday night only
        self.assertTrue(ws.eco_at_minute(days, 6*1440 + hm("23:00")))
        self.assertTrue(ws.eco_at_minute(days, hm("06:00"))) # Monday morning: wraps the week
        self.assertFalse(ws.eco_at_minute(days, hm("06:30")))
        self.assertFalse(ws.eco_at_minute(days, 6*1440 + hm("21:59")))

    def test_timeline(self):
        schedule = week(("22:00", "06:30"), ("09:00", "17:00"), days=range(5))
        mode, previous, following = ws.timeline(schedule, at(2026, 12, 8, 7, 0)) # Tuesday
        self.assertFalse(mode)
        self.assertEqual(previous, (at(2026, 12, 8, 6, 30), False))
        self.assertEqual(following, (at(2026, 12, 8, 9, 0), True))
        # Friday night range runs into Saturday; nothing until Monday 09:00
        mode, previous, following = ws.timeline(schedule, at(2026, 12, 12, 12, 0))
        self.assertFalse(mode)
        self.assertEqual(previous, (at(2026, 12, 12, 6, 30), False))
        self.assertEqual(following, (at(2026, 12, 14, 9, 0), True))

    def test_adjacent_ranges_merge(self):
        schedule = {"enabled":True, "days":[[[hm("08:00"), hm("12:00")], [hm("12:00"), hm("14:00")]]] + [[]]*6}
        found = ws.edges(schedule["days"], at(2026, 12, 7, 10, 0), window_days=0)
        self.assertEqual(found, [(at(2026, 12, 7, 8, 0), True), (at(2026, 12, 7, 14, 0), False)])

    def test_constant(self):
        mode, previous, following = ws.timeline({"enabled":True, "days":[[[0, 1440]]]*7}, at(2026, 12, 7, 10, 0))
        self.assertEqual((mode, previous, following), (True, None, None))

    def test_dst_spring(self):
        # 2027-03-28 (Sunday): 02:00 -> 03:00. An edge at 02:30 fires at 03:00 local
        schedule = week(("02:30", "05:00"), days=[6])
        found = ws.edges(schedule["days"], at(2027, 3, 28, 12, 0), window_days=0)
        self.assertEqual(found, [(at(2027, 3, 28, 3, 0), True), (at(2027, 3, 28, 5, 0), False)])
        self.assertEqual(found[0][0] - at(2027, 3, 28, 1, 59), 60) # One minute after 01:59 CET

    def test_dst_spring_next(self):
        # Two edges in the missing hour: the next edge shown is the one that wins at 03:00
        schedule = week(("02:00", "03:00"), days=[6])
        mode, _, following = ws.timeline(schedule, at(2027, 3, 28, 1, 0))
        self.assertEqual((mode, following), (False, (at(2027, 3, 28, 3, 0), False)))

    def test_dst_autumn(self):
        # 2027-10-31 (Sunday): 03:00 -> 02:00. An edge at 02:30 fires once, at its first occurrence
        schedule = week(("02:30", "04:00"), days=[6])
        found = ws.edges(schedule["days"], at(2027, 10, 31, 12, 0), window_days=0)
        self.assertEqual(len(found), 2)
        first = datetime(2027, 10, 31, 2, 30, tzinfo=TZ, fold=0).timestamp()
        self.assertEqual(found[0], (first, True))
        # During the repeated hour, the mode stays the one of the last edge
        mode, previous, _ = ws.timeline(schedule, first + 3600)
        self.assertTrue(mode)
        self.assertEqual(previous[0], first)

    def test_commands_order(self):
        state = {"power":True, "eco":False, "order":19.0, "order_eco":16.0}
        self.assertEqual(ws.commands(state, {"eco":True, "power":False}),
                         [("temp", {"eco":True, "order":16.0}), ("power", {"state":False})])
        off = dict(state, power=False)
        self.assertEqual(ws.commands(off, {"power":True, "eco":True, "order_eco":8.0}),
                         [("power", {"state":True}), ("orders", {"order":19.0, "order_eco":8.0}), ("temp", {"eco":True, "order":8.0})])
        self.assertEqual(ws.commands(state, {"eco":False}), [])

    def test_vacation_validate(self):
        now = at(2026, 12, 7, 10, 0)
        v = ws.validate_vacation({"start":now - 100, "end":now + 86400, "sources":["warm/a"]}, {"warm/a"}, now)
        self.assertEqual((v["start"], v["mode"], v["frost"], v["preheat_h"]), (now, "frost", 8.0, 12))
        for bad in ({"end":now - 1, "sources":["warm/a"]}, {"end":now + 10, "sources":[]}, {"end":now + 10, "sources":["warm/b"]},
                    {"end":now + 10, "sources":["warm/a"], "frost":3}, {"end":now + 10, "sources":["warm/a"], "mode":"x"}):
            with self.assertRaises(ValueError):
                ws.validate_vacation(bad, {"warm/a"}, now)


# Server with emulated radiators

MONDAY_7 = at(2026, 12, 7, 7, 0)

class PlanTest(unittest.TestCase):
    def test_schedule_edges_and_override(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        b.warm.set_schedules({"warm/salon":week(("22:00", "06:30"), ("09:00", "17:00"))})
        b.pump()
        self.assertFalse(salon.eco)
        self.assertEqual([c for c in salon.received if c[0] != "info"], []) # Already in the right mode: nothing sent
        plan = b.view("warm/salon")["plan"]
        self.assertEqual((plan["eco"], plan["next"], plan["override"]), (False, [at(2026, 12, 7, 9, 0), True], False))
        b.clear()
        b.run(until=at(2026, 12, 7, 9, 1))
        self.assertTrue(salon.eco)
        self.assertEqual(salon.order_eco, 16.0)
        self.assertEqual([c for c in salon.received if c[0] != "ping"], [("info", {}), ("temp", {"eco":True, "order":16.0})]) # State read first
        # Manual change: kept until the next edge
        b.manual("warm/salon", eco=False)
        b.run(until=at(2026, 12, 7, 12, 0))
        self.assertFalse(salon.eco)
        self.assertTrue(b.view("warm/salon")["plan"]["override"])
        # Resume
        b.warm.resume("warm/salon")
        b.pump()
        self.assertTrue(salon.eco)
        self.assertFalse(b.view("warm/salon")["plan"]["override"])
        b.run(until=at(2026, 12, 7, 17, 1))
        self.assertFalse(salon.eco)
        b.run(until=at(2026, 12, 7, 22, 1))
        self.assertTrue(salon.eco)

    def test_offline_at_edge(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        b.warm.set_schedules({"warm/salon":week(("09:00", "17:00"))})
        b.pump()
        salon.online = False
        b.run(until=at(2026, 12, 7, 9, 30))
        self.assertFalse(salon.eco)
        self.assertFalse(b.view("warm/salon")["online"])
        # Meanwhile, its eco order was changed over Bluetooth: must not be undone
        salon.order_eco = 15.0
        salon.online = True
        salon.event("online", b.inbox, version="V3.0.4", power=True)
        b.pump()
        self.assertTrue(salon.eco)
        self.assertEqual(salon.order_eco, 15.0)

    def test_restart_catch_up(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        b.warm.set_schedules({"warm/salon":week(("09:00", "17:00"))})
        b.pump()
        b.close()
        # Server down over 09:00
        b2 = Bench(self, at(2026, 12, 7, 10, 0), [salon], db=b.db)
        b2.run()
        self.assertTrue(salon.eco)

    def test_vacation_frost(self):
        salon = Firmware("warm/salon", eco=False, order=20.0, order_eco=17.0)
        bed2 = Firmware("warm/bed2", power=False, eco=True, order=19.0, order_eco=16.0)
        test = Firmware("warm/test", order=19.0, order_eco=18.75)
        b = Bench(self, MONDAY_7, [salon, bed2, test])
        end = at(2026, 12, 10, 18, 0)
        b.warm.vacation({"action":"set", "end":end, "sources":["warm/salon", "warm/bed2"]})
        b.pump()
        for r in (salon, bed2):
            self.assertEqual((r.power, r.eco, r.order_eco), (True, True, 8.0), r.source)
        self.assertEqual((salon.order, bed2.order), (20.0, 19.0))
        self.assertEqual((test.power, test.eco, test.order_eco), (True, False, 18.75))
        self.assertEqual(b.view("warm/salon")["plan"]["vacation"], "away")
        # A manual change during the absence is respected
        b.manual("warm/salon", eco=False)
        b.run(until=at(2026, 12, 10, 5, 59))
        self.assertFalse(salon.eco)
        # Preheat 12 h before the return: orders restored, in eco; bed2 back off
        b.run(until=at(2026, 12, 10, 6, 1))
        self.assertEqual((salon.power, salon.eco, salon.order, salon.order_eco), (True, True, 20.0, 17.0))
        self.assertEqual((bed2.power, bed2.eco, bed2.order, bed2.order_eco), (False, True, 19.0, 16.0))
        self.assertEqual([c for c in bed2.received if c[0] != "ping"][-1], ("power", {"state":False})) # Last: saves eco + orders in NVS
        # Return: the mode before departure (no schedule)
        b.run(until=end + 60)
        self.assertFalse(salon.eco)
        self.assertEqual(bed2.power, False)
        self.assertIsNone(b.warm.plan()["vacation"])
        self.assertIsNone(b.view("warm/salon")["plan"]["vacation"])

    def test_vacation_off_with_schedule(self):
        salon = Firmware("warm/salon", eco=False)
        bed2 = Firmware("warm/bed2", power=False)
        b = Bench(self, MONDAY_7, [salon, bed2])
        b.warm.set_schedules({"warm/salon":week(("09:00", "17:00"))})
        start = at(2026, 12, 7, 8, 0)
        end = at(2026, 12, 9, 12, 0) # Wednesday noon: the schedule says eco
        b.warm.vacation({"action":"set", "start":start, "end":end, "mode":"off", "preheat_h":6, "sources":["warm/salon", "warm/bed2"]})
        b.pump()
        self.assertEqual(b.warm.plan()["vacation"]["phase"], None)
        b.run(until=start + 60)
        self.assertEqual((salon.power, salon.eco), (False, True))
        self.assertEqual([c[0] for c in salon.received if c[0] in ws.STEPS + ("temp", "power")][-2:], ["temp", "power"])
        self.assertFalse(bed2.power)
        self.assertEqual([c for c in bed2.received if c[0] not in ("info", "ping")], [])
        # The schedule edges are not applied during the absence
        b.run(until=at(2026, 12, 9, 6, 1))
        self.assertEqual((salon.power, salon.eco), (True, True))
        self.assertFalse(bed2.power)
        b.run(until=end + 60)
        self.assertEqual((salon.power, salon.eco), (True, True)) # Schedule: eco on Wednesday noon
        b.run(until=at(2026, 12, 9, 17, 1))
        self.assertFalse(salon.eco) # Schedule edges again
        self.assertFalse(bed2.power)

    def test_vacation_back_now_and_restart(self):
        salon = Firmware("warm/salon", eco=False, order=20.0, order_eco=17.0)
        b = Bench(self, MONDAY_7, [salon])
        b.warm.vacation({"action":"set", "end":at(2026, 12, 20, 18, 0), "sources":["warm/salon"]})
        b.pump()
        self.assertEqual(salon.order_eco, 8.0)
        b.close()
        # Restart during the absence: the snapshot survives
        b2 = Bench(self, at(2026, 12, 8, 7, 0), [salon], db=b.db)
        b2.run()
        self.assertEqual(salon.order_eco, 8.0)
        b2.warm.vacation({"action":"back"})
        b2.pump()
        self.assertEqual((salon.power, salon.eco, salon.order, salon.order_eco), (True, False, 20.0, 17.0))
        b2.run()
        self.assertIsNone(b2.warm.plan()["vacation"])

    def test_vacation_postponed_during_preheat(self):
        salon = Firmware("warm/salon", order=20.0, order_eco=17.0)
        b = Bench(self, MONDAY_7, [salon])
        b.warm.vacation({"action":"set", "end":at(2026, 12, 8, 7, 0), "preheat_h":12, "sources":["warm/salon"]})
        b.pump()
        b.run(until=at(2026, 12, 7, 19, 1))
        self.assertEqual(salon.order_eco, 17.0) # Preheat
        b.warm.vacation({"action":"edit", "end":at(2026, 12, 12, 7, 0)})
        b.pump()
        self.assertEqual(salon.order_eco, 8.0) # Away again
        self.assertEqual(b.warm.plan()["vacation"]["phase"], "away")

    def test_vacation_offline_radiator(self):
        salon = Firmware("warm/salon")
        bed1 = Firmware("warm/bed1")
        b = Bench(self, MONDAY_7, [salon, bed1])
        bed1.online = False # Unreachable during the whole absence: never touched
        b.run(until=MONDAY_7 + 300)
        b.warm.vacation({"action":"set", "end":at(2026, 12, 8, 7, 0), "sources":["warm/salon", "warm/bed1"]})
        b.pump()
        self.assertEqual(salon.order_eco, 8.0)
        b.run(until=at(2026, 12, 8, 7, 1))
        self.assertEqual(salon.order_eco, 16.0)
        self.assertIsNone(b.warm.plan()["vacation"]) # Closed: bed1 has nothing to restore
        bed1.online = True
        bed1.event("online", b.inbox, version="V3.0.4", power=True)
        b.run()
        self.assertEqual([c for c in bed1.received if c[0] not in ("info", "ping")], [])

    def unrestored(self):
        """Frost absence for salon (20/17) and hall; salon goes offline before the return."""
        salon = Firmware("warm/salon", order=20.0, order_eco=17.0)
        hall = Firmware("warm/hall")
        b = Bench(self, MONDAY_7, [salon, hall])
        b.warm.set_schedules({"warm/hall":week(("09:00", "17:00"))})
        b.warm.vacation({"action":"set", "end":at(2026, 12, 8, 7, 0), "sources":["warm/salon", "warm/hall"]})
        b.pump()
        self.assertEqual(salon.order_eco, 8.0)
        salon.online = False
        b.run(until=at(2026, 12, 8, 7, 1))
        self.assertIsNone(b.warm.plan()["vacation"]) # Closed at the return
        self.assertEqual(b.warm.plan()["restores"], ["warm/salon"])
        self.assertEqual(b.view("warm/salon")["plan"]["vacation"], "restore")
        return b, salon, hall

    def reconnect(self, b, radiator):
        radiator.online = True
        radiator.event("online", b.inbox, version="V3.0.4", power=radiator.power)
        b.pump()

    def test_unrestored_does_not_block_schedules(self):
        b, salon, hall = self.unrestored()
        b.run(until=at(2026, 12, 8, 9, 1))
        self.assertTrue(hall.eco) # Its schedule runs while salon is awaited
        self.reconnect(b, salon)
        b.run()
        self.assertEqual((salon.eco, salon.order, salon.order_eco), (False, 20.0, 17.0))
        self.assertEqual(b.warm.plan()["restores"], [])

    def test_unrestored_restored_before_next_vacation(self):
        b, salon, hall = self.unrestored()
        b.warm.vacation({"action":"set", "start":at(2026, 12, 20, 7, 0), "end":at(2026, 12, 27, 7, 0), "sources":["warm/hall"]})
        b.warm.vacation({"action":"cancel"}) # The restore survives
        self.assertEqual(b.warm.plan()["restores"], ["warm/salon"])
        self.reconnect(b, salon)
        b.run()
        self.assertEqual((salon.order, salon.order_eco), (20.0, 17.0))

    def test_unrestored_joins_next_vacation_off(self):
        b, salon, hall = self.unrestored()
        # Still offline at the next departure, in "off" mode: its first state is kept
        b.warm.vacation({"action":"set", "end":at(2026, 12, 10, 7, 0), "mode":"off", "sources":["warm/salon", "warm/hall"]})
        b.pump()
        self.reconnect(b, salon)
        b.run()
        self.assertEqual((salon.power, salon.eco), (False, True))
        self.assertEqual(b.warm.plan()["restores"], [])
        b.run(until=at(2026, 12, 10, 7, 1))
        self.assertEqual((salon.power, salon.eco, salon.order, salon.order_eco), (True, False, 20.0, 17.0))

    def test_forget_restores(self):
        b, salon, hall = self.unrestored()
        b.warm.vacation({"action":"forget"})
        self.assertEqual(b.warm.plan()["restores"], [])
        self.reconnect(b, salon)
        b.run()
        self.assertEqual(salon.order_eco, 8.0) # Left as it is

    def test_edit_keeps_manual_changes(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        b.warm.vacation({"action":"set", "end":at(2026, 12, 12, 7, 0), "mode":"off", "sources":["warm/salon"]})
        b.pump()
        self.assertFalse(salon.power)
        b.manual("warm/salon", power=True) # Someone came home early
        b.warm.vacation({"action":"edit", "preheat_h":24})
        b.pump()
        self.assertTrue(salon.power)
        with self.assertRaises(ValueError):
            b.warm.vacation({"action":"edit", "end":float("inf")})

    def test_restore_off_radiator_saved(self):
        # Off at departure, guarded from frost, switched off by hand: its orders are restored
        # while switched on, then off again (the firmware saves them to NVS when switched off)
        bed2 = Firmware("warm/bed2", power=False, eco=False, order=19.0, order_eco=16.0)
        b = Bench(self, MONDAY_7, [bed2])
        b.warm.vacation({"action":"set", "end":at(2026, 12, 9, 7, 0), "sources":["warm/bed2"]})
        b.pump()
        b.manual("warm/bed2", power=False)
        b.clear()
        b.run(until=at(2026, 12, 8, 19, 1))
        self.assertEqual([c for c in bed2.received if c[0] not in ("info", "ping")],
                         [("power", {"state":True}), ("orders", {"order":19.0, "order_eco":16.0}),
                          ("temp", {"eco":False, "order":19.0}), ("power", {"state":False})])
        self.assertEqual((bed2.power, bed2.eco, bed2.order_eco), (False, False, 16.0))
        self.assertFalse(b.view("warm/bed2")["plan"]["pending"])

    def test_firmware_305(self):
        # V3.0.5: temp without order, and no power cycle to save the orders of a radiator kept off
        bed2 = Firmware("warm/bed2", power=False, eco=False, order=19.0, order_eco=16.0, version="V3.0.5")
        b = Bench(self, MONDAY_7, [bed2])
        b.warm.vacation({"action":"set", "end":at(2026, 12, 9, 7, 0), "sources":["warm/bed2"]})
        b.pump()
        self.assertEqual([c for c in bed2.received if c[0] not in ("info", "ping")],
                         [("power", {"state":True}), ("orders", {"order":19.0, "order_eco":8.0}), ("temp", {"eco":True})])
        b.manual("warm/bed2", power=False)
        b.clear()
        b.run(until=at(2026, 12, 8, 19, 1))
        self.assertEqual([c for c in bed2.received if c[0] not in ("info", "ping")],
                         [("orders", {"order":19.0, "order_eco":16.0}), ("temp", {"eco":False})])
        self.assertEqual((bed2.power, bed2.eco, bed2.order, bed2.order_eco), (False, False, 19.0, 16.0))
        self.assertEqual(ws.firmware({"version":"V3.0.10"}), (3, 0, 10))
        self.assertEqual(ws.firmware({}), (0,))

    def test_bluetooth_change_not_undone(self):
        salon = Firmware("warm/salon", order=20.0, order_eco=17.0)
        b = Bench(self, MONDAY_7, [salon])
        salon.order, salon.order_eco = 21.5, 18.0 # Over Bluetooth: nothing published on MQTT
        b.warm.vacation({"action":"set", "end":at(2026, 12, 8, 7, 0), "sources":["warm/salon"]})
        b.pump()
        self.assertEqual((salon.order, salon.order_eco), (21.5, 8.0))
        b.run(until=at(2026, 12, 8, 7, 1))
        self.assertEqual((salon.order, salon.order_eco), (21.5, 18.0))

    def test_cancel_planned(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        b.warm.vacation({"action":"set", "start":at(2026, 12, 8, 7, 0), "end":at(2026, 12, 9, 7, 0), "sources":["warm/salon"]})
        with self.assertRaises(ValueError):
            b.warm.vacation({"action":"set", "start":at(2026, 12, 8, 7, 0), "end":at(2026, 12, 8, 6, 0), "sources":["warm/salon"]})
        b.warm.vacation({"action":"cancel"})
        self.assertIsNone(b.warm.plan()["vacation"])
        with self.assertRaises(ValueError):
            b.warm.vacation({"action":"cancel"})
        with self.assertRaises(ValueError):
            b.warm.vacation({"action":"set", "end":1e309, "sources":["warm/salon"]})

    def test_unresponsive_gives_up(self):
        salon = Firmware("warm/salon")
        b = Bench(self, MONDAY_7, [salon])
        salon.command = lambda command, payload, out: out.append((f"{payload['source']}/{command}", dict(
            salon.state(), action=command, source=salon.source, name=salon.name, ok=True, message="",
            **({"id":payload["id"]} if "id" in payload else {})))) # Answers but ignores everything
        b.warm.set_schedules({"warm/salon":week(("06:00", "12:00"))})
        b.pump()
        b.run(until=MONDAY_7 + 600)
        view = b.view("warm/salon")
        self.assertFalse(view["plan"]["pending"])
        self.assertFalse(view["ok"])
        self.assertEqual(len([l for l in b.trace.lines if "sch True: échec" in l]), 1)


if __name__ == "__main__":
    unittest.main()
