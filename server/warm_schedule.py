"""Weekly eco schedule and vacation of the WarmCtrl radiators: pure functions, no I/O.

The radiators have no clock: the server (warm.py) applies these at the right time.

Schedule of a radiator: {"enabled": bool, "days": [ranges of Monday, ..., ranges of Sunday]}.
A range [start, end] is in minutes of local time (Europe/Paris) from midnight of its day:
0 <= start < 1440 and start < end <= start + 1440, so that 22:00 -> 06:30 is [1320, 1830].
Eco inside the ranges, normal outside. Only the eco flag is scheduled, never the orders
nor the power.

The schedule is applied on its edges (changes of mode), not continuously: a manual change
lasts until the next edge. Edges are local wall times turned into timestamps: on the
spring-forward night an edge in the missing hour fires at 03:00; on the fall-back night
an edge in the repeated hour fires once, at its first occurrence.

Vacation: {"id", "start", "end", "preheat_h", "mode": "frost"|"off", "frost", "sources",
"snapshot": {source: state at departure}, "steps": {source: last step applied}}.
Steps: "away" (from start: frost guard or off), "preheat" (from end - preheat_h: back on, eco,
orders restored), "back" (from end: eco mode of the schedule, or the one before departure).
At the return the vacation closes: the radiators it still has to restore (offline) become
"restores" {source: {"id", "mode", "done", "snapshot"}}, applied whenever they come back.
A snapshot marked "frost" comes from a frost guard: its orders are restored in any mode.
"""
import math
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

TZ = ZoneInfo("Europe/Paris")
DAY_MIN = 24*60
WEEK_MIN = 7*DAY_MIN
MAX_RANGES = 8
EDGE_WINDOW_DAYS = 8 # Edges looked for around now: a weekly schedule repeats every 7 days

ORDER_MIN = 5.0
FROST_MIN = 5.0
FROST_MAX = 12.0
FROST_DEFAULT = 8.0
PREHEAT_DEFAULT_H = 12
PREHEAT_MAX_H = 72
VACATION_MAX_DAYS = 120
MODES = ("frost", "off")
STEPS = (None, "away", "preheat", "back") # In order: a step is applied once, never undone by the clock
ORDER_TOLERANCE = 0.01


# Schedule

def validate_schedule(value):
    """Checked copy of a schedule; ValueError when malformed."""
    if not isinstance(value, dict):
        raise ValueError("Programme : objet attendu")
    days = value.get("days")
    if not isinstance(days, list) or len(days) != 7:
        raise ValueError("Programme : 7 jours attendus")
    clean = list()
    for day in days:
        if not isinstance(day, list) or len(day) > MAX_RANGES:
            raise ValueError(f"Programme : au plus {MAX_RANGES} plages par jour")
        ranges = list()
        for item in day:
            if (not isinstance(item, list) or len(item) != 2
                    or not all(isinstance(v, int) and not isinstance(v, bool) for v in item)):
                raise ValueError("Programme : plage [début, fin] en minutes attendue")
            start, end = item
            if not (0 <= start < DAY_MIN and start < end <= start + DAY_MIN):
                raise ValueError(f"Programme : plage invalide {item}")
            ranges.append([start, end])
        clean.append(sorted(ranges))
    return {"enabled":value.get("enabled") is True, "days":clean}

def _intervals(days):
    """Eco intervals in minutes of the week (Monday 00:00 = 0), possibly beyond the week end."""
    return [(d*DAY_MIN + start, d*DAY_MIN + end) for d, ranges in enumerate(days) for start, end in ranges]

def eco_at_minute(days, minute):
    """Eco mode at a minute of the week, according to the ranges."""
    minute %= WEEK_MIN
    return any(start <= m < end for start, end in _intervals(days) for m in (minute, minute + WEEK_MIN))

def _wall(ts):
    return datetime.fromtimestamp(ts, TZ)

def _week_minute(dt):
    return dt.weekday()*DAY_MIN + dt.hour*60 + dt.minute

def local_ts(day, minute):
    """Timestamp of a local wall time (day + minutes, possibly beyond 24 h). A time in the
    spring-forward gap moves to the end of the gap; a repeated time is its first occurrence."""
    for shift in range(0, 4*60):
        dt = datetime(day.year, day.month, day.day, tzinfo=TZ) + timedelta(minutes=minute + shift)
        ts = dt.timestamp()
        if _wall(ts).replace(tzinfo=None) == dt.replace(tzinfo=None):
            return ts
    raise ValueError(f"No valid local time near {day} + {minute} min")

def edges(days, now, window_days=EDGE_WINDOW_DAYS):
    """[(ts, eco), ...] sorted: the mode changes between now - window and now + window."""
    boundaries = set()
    for start, end in _intervals(days):
        boundaries.add(start % WEEK_MIN)
        boundaries.add(end % WEEK_MIN)
    # Real edges only: the mode differs on both sides
    changes = {m: eco_at_minute(days, m) for m in boundaries if eco_at_minute(days, m) != eco_at_minute(days, m - 1)}
    by_weekday = dict()
    for m, eco in changes.items():
        by_weekday.setdefault(m // DAY_MIN, []).append((m % DAY_MIN, eco))
    today = _wall(now).date()
    found = list()
    for offset in range(-window_days, window_days + 1):
        day = today + timedelta(days=offset)
        for minute, eco in by_weekday.get(day.weekday(), ()):
            found.append((local_ts(day, minute), minute + offset*DAY_MIN, eco))
    found.sort() # By time, then wall time: within a DST gap the last edge wins
    return [(ts, eco) for ts, _, eco in found]

def timeline(schedule, now):
    """(mode now, last edge (ts, eco) at or before now or None, next edge after now or None)."""
    days = schedule["days"]
    previous, following = None, None
    for edge in edges(days, now):
        if edge[0] <= now:
            previous = edge
        elif following is None or edge[0] == following[0]:
            following = edge
    mode = previous[1] if previous else eco_at_minute(days, _week_minute(_wall(now)))
    return mode, previous, following


# Vacation

def validate_vacation(value, known_sources, now):
    """Checked new vacation; ValueError when malformed. A start in the past means now."""
    if not isinstance(value, dict):
        raise ValueError("Absence : objet attendu")
    start = _number(value.get("start", now), "départ")
    end = _number(value.get("end"), "retour")
    start = max(start, now)
    if end <= start:
        raise ValueError("Absence : le retour doit suivre le départ")
    if end - start > VACATION_MAX_DAYS*86400:
        raise ValueError(f"Absence : {VACATION_MAX_DAYS} jours au plus")
    mode = value.get("mode", "frost")
    if mode not in MODES:
        raise ValueError(f"Absence : mode inconnu {mode}")
    sources = value.get("sources")
    if not isinstance(sources, list) or not sources or not all(isinstance(s, str) for s in sources):
        raise ValueError("Absence : au moins un radiateur")
    unknown = [s for s in sources if s not in known_sources]
    if unknown:
        raise ValueError(f"Absence : radiateur inconnu {unknown[0]}")
    return {"id":int(now), "start":start, "end":end, "preheat_h":_preheat(value.get("preheat_h", PREHEAT_DEFAULT_H)),
            "mode":mode, "frost":_frost(value.get("frost", FROST_DEFAULT)), "sources":sorted(set(sources)),
            "snapshot":dict(), "steps":dict()}

def _number(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise ValueError(f"Absence : {name} invalide")
    return float(value)

def _preheat(value):
    value = _number(value, "préchauffage")
    if not 0 <= value <= PREHEAT_MAX_H:
        raise ValueError(f"Absence : préchauffage de 0 à {PREHEAT_MAX_H} h")
    return value

def _frost(value):
    value = _number(value, "hors-gel")
    if not FROST_MIN <= value <= FROST_MAX:
        raise ValueError(f"Absence : hors-gel de {FROST_MIN:g} à {FROST_MAX:g} °C")
    return round(value*2) / 2

def edit_vacation(vacation, value, now):
    """Change of the return time / preheat of a vacation (also "back now": end = now).
    Steps already applied beyond the new phase are undone, so that they apply again."""
    vacation = dict(vacation, steps=dict(vacation["steps"]))
    if "end" in value:
        vacation["end"] = max(_number(value["end"], "retour"), now) # Past = now
    if "preheat_h" in value:
        vacation["preheat_h"] = _preheat(value["preheat_h"])
    if vacation["end"] <= vacation["start"]:
        raise ValueError("Absence : le retour doit suivre le départ")
    if vacation["end"] - vacation["start"] > VACATION_MAX_DAYS*86400:
        raise ValueError(f"Absence : {VACATION_MAX_DAYS} jours au plus")
    rank = STEPS.index(phase(vacation, now))
    for source, step in vacation["steps"].items():
        if STEPS.index(step) > rank:
            # Back to the step before: the current one applies again (return postponed while preheating).
            # A step still current is not applied again: manual changes made since are kept
            vacation["steps"][source] = STEPS[max(rank - 1, 0)]
    return vacation

def preheat_at(vacation):
    return max(vacation["start"], vacation["end"] - vacation["preheat_h"]*3600)

def phase(vacation, now):
    """None (planned), "away", "preheat" or "back"."""
    if now < vacation["start"]:
        return None
    if now < preheat_at(vacation):
        return "away"
    if now < vacation["end"]:
        return "preheat"
    return "back"

def snapshot(state):
    """What a vacation restores: power, eco mode and orders before departure."""
    return {key:state.get(key) for key in ("power", "eco", "order", "order_eco")}

def vacation_target(vacation, step, done, snap, schedule_eco):
    """Wanted state of a radiator (subset of power, eco, order, order_eco; {} = leave it) to
    move from the step done to the given step. vacation: the vacation, or a restore (its
    "mode"). schedule_eco: mode of its schedule, or None."""
    frost = vacation["mode"] == "frost"
    was_on = snap.get("power") is not False
    full = frost or snap.get("frost") is True # Orders to restore, power as before departure
    if step == "away":
        if frost:
            # Every radiator, even one off at departure: the house is guarded from frost
            return {"power":True, "eco":True, "order_eco":min(vacation["frost"], snap["order"])}
        if was_on:
            return {"eco":True, "power":False}
        return {"power":False} if full else {} # Off at departure, but left on by a frost guard
    if step == "preheat" or (step == "back" and STEPS.index(done) < STEPS.index("preheat")):
        if full:
            target = {"order":snap["order"], "order_eco":snap["order_eco"]}
            target.update({"power":True, "eco":True} if was_on else {"power":False, "eco":snap["eco"]})
        else:
            target = {"eco":True, "power":True} if was_on else {}
        if step == "preheat":
            return target
    else:
        target = dict()
    # back: radiators on at departure leave the eco of the vacation
    if was_on:
        target["eco"] = snap["eco"] if schedule_eco is None else schedule_eco
    return target


# Commands

def matches(state, target):
    for key, value in target.items():
        current = state.get(key)
        if key in ("order", "order_eco"):
            if not isinstance(current, (int, float)) or isinstance(current, bool) or abs(current - value) > ORDER_TOLERANCE:
                return False
        elif current is not value:
            return False
    return True

FIRMWARE_ECO_ONLY = (3, 0, 5) # temp without order, orders and eco saved to NVS even while off

def firmware(state):
    """Firmware version of a radiator state as a tuple ("V3.0.5" -> (3, 0, 5)), (0,) if unknown."""
    try:
        return tuple(int(part) for part in str(state.get("version", "")).lstrip("Vv").split("."))
    except ValueError:
        return (0,)

def commands(state, target):
    """[(command, payload), ...] taking a radiator from its state to the target. Power on
    first, power off last. Before V3.0.5 the firmware saves orders and eco mode to NVS only
    while on, or when switched off: a radiator to keep off whose settings change is switched
    on for that; and temp needs the order of the chosen mode."""
    modern = firmware(state) >= FIRMWARE_ECO_ONLY
    changes = list()
    order = target.get("order", state["order"])
    order_eco = min(target.get("order_eco", state["order_eco"]), order)
    if not matches(state, {"order":order, "order_eco":order_eco}):
        changes.append(("orders", {"order":order, "order_eco":order_eco}))
    eco = target.get("eco", state.get("eco"))
    if state.get("eco") is not eco:
        changes.append(("temp", {"eco":eco} if modern else {"eco":eco, "order":order_eco if eco else order}))
    power = target.get("power")
    was_on = state.get("power") is True
    on = power is True or (power is False and bool(changes) and not modern)
    return ([("power", {"state":True})] if on and not was_on else []) + changes \
           + ([("power", {"state":False})] if power is False and (was_on or on) else [])
