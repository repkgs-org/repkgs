# One log line per event in Nix's structured-log form ("@nix {json}", libutil/logging.cc), so
# `nix build`/nom show the current phase and `nix log` keeps the text. `phase` events become the
# derivation's phase, everything else an info-level message. Shared by the builder and bootstrap
def note(kind, msg = ""):
    if kind == "phase":
        ev = {"action": "setPhase", "phase": msg}
    else:
        ev = {"action": "msg", "level": 3, "msg": "%s: %s" % (kind, msg)}
    log("@nix " + to_json(ev))
