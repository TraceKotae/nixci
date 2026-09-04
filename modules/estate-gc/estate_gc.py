#!/usr/bin/env python3
"""estate-gc — the estate's one garbage collector (ADR-0079, [[docker-retention-90d]]).

Two stores rot on a host and nothing collected either: the nix store (only msa2
ever had a `nix.gc`, 30d) and docker's image store (never GC'd anywhere —
measured 2026-08-16 on msa2: 293 images, 314 GB, 84% reclaimable). One rule for
both, one clock for every host (Mon 02:30, Persistent):

  * a profile GENERATION is kept while it is younger than 90 days OR among the
    newest 2 of its profile — current + one back always survive (Daniel's
    floor, 2026-08-22); everything else goes, then `nix-store --gc`;
  * a docker IMAGE is kept while any RETAINED generation can ask for it — the
    rendered <NAME>_IMAGE env of a pod unit (store-loaded, ADR-0075) or of the
    CI images loader unit (hosts/msa2/ci-images.nix, 2026-09-03 — its images
    have no container between jobs and a 1970 creation date, so this walk is
    all that stands between them and the belt), or a
    literal compose `image:` pin (sidecars + unmigrated residue) — or an
    existing container uses it, or it was tagged/loaded less than 90 days ago.
    The keep-set is DERIVED from the surviving generations, so "the prune can
    never eat a rollback" is true by construction, not by two numbers that
    happen to agree. NB: docker's own `--filter until=` keys on the image's
    vendor BUILD date, so a freshly pulled rollback image can look ancient —
    that filter is exactly the trap this script exists to avoid.
  * VOLUMES are never pruned — a volume prune while a pod is down would eat
    nb-state, a mesh peer identity. They are counted into the receipt instead.

Fail-closed the soft way (the press picker's discipline): an unreadable input
holds THAT phase by name — a held phase deletes nothing more, writes its reason
into the receipt, and the unit exits red so the failed-units check sees it. A
hold is never silent and never a green "stuck".

The receipt (STATE_DIR/receipt.json, single-line JSON so the nas/kopia hubstats
printf-writers can embed it verbatim) is part of the delivery, not a log: the
wall's cleanup rows render exactly this file, per host.

Test seams (the sad paths are CI-forced, not trusted): ESTATE_GC_PROFILES_DIR,
ESTATE_GC_EXTRA_ROOTS, ESTATE_GC_NOW, --dry-run. `--dry-run` computes and
writes a receipt marked dry_run and deletes nothing — the summonable proof.
"""

from __future__ import annotations

import argparse
import calendar
import glob
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

MAX_AGE_DAYS = 90        # generation horizon; the Pi lane overrides per box
DOCKER_BELT_DAYS = 90    # docker's LastTagTime belt — estate-wide, NOT per-box
KEEP_MIN = 2  # current + one back, always — the rollback floor
DAY_S = 86400

PROFILES_DIR = os.environ.get("ESTATE_GC_PROFILES_DIR", "/nix/var/nix/profiles")
STATE_DIR = os.environ.get("STATE_DIRECTORY", "/var/lib/estate-gc")


def _now() -> float:
    override = os.environ.get("ESTATE_GC_NOW")
    return float(override) if override else time.time()


def _iso(epoch: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(epoch))


def _run(cmd: list[str], timeout: float = 600) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


class Hold(Exception):
    """A phase refuses to proceed and says why (never a silent no-op)."""


# ---------------------------------------------------------------- pure helpers
# Everything below up to the phase runners is pure and pinned by the unit tests.


def select_generation_victims(gens: list[tuple[int, float]], current: int | None,
                              now: float, keep_min: int = KEEP_MIN,
                              max_age_days: int = MAX_AGE_DAYS) -> list[int]:
    """Which generation numbers of ONE profile to delete.

    gens: (number, mtime) pairs. Protected: the current generation (whatever
    its age — deleting it is never legal) and the keep_min newest by number.
    Deleted: everything else older than max_age_days.
    """
    if not gens:
        return []
    newest = {n for n, _ in sorted(gens, key=lambda g: g[0], reverse=True)[:keep_min]}
    protected = newest | ({current} if current is not None else set())
    cutoff = now - max_age_days * DAY_S
    return sorted(n for n, mt in gens if n not in protected and mt < cutoff)


_ENV_IMAGE_RE = re.compile(r'\b([A-Z][A-Z0-9_]*_IMAGE)=("?)([^"\s]+)\2')
_WORKDIR_RE = re.compile(r"^WorkingDirectory=(\S+)$", re.M)
_COMPOSE_F_RE = re.compile(r"-f\s+(\S+/compose\.yaml)")


def parse_pod_unit(text: str) -> tuple[set[str], set[str]]:
    """(image refs, compose.yaml paths) out of one rendered pod unit file.

    The refs are the module's rendered `<NAME>_IMAGE=name:tag` environment
    (modules/service-pod.nix `imageEnv`); the compose paths come from
    WorkingDirectory (the pod src) and the ExecStart `-f` argument — both are
    read so a future module reshuffle of either one keeps the other working.
    """
    refs = {m.group(3) for m in _ENV_IMAGE_RE.finditer(text)}
    files = {m.group(1) for m in _COMPOSE_F_RE.finditer(text)}
    files |= {os.path.join(m.group(1), "compose.yaml")
              for m in _WORKDIR_RE.finditer(text)}
    return refs, files


_COMPOSE_IMAGE_RE = re.compile(r"^\s*image:\s*['\"]?([^\s'\"#]+)", re.M)


def parse_compose_images(text: str) -> set[str]:
    """Literal image pins in a compose file; `${VAR}` interpolations are the
    store-loaded seats — those arrive via the unit env, not here."""
    return {m.group(1) for m in _COMPOSE_IMAGE_RE.finditer(text)
            if "$" not in m.group(1)}


def pin_keys(ref: str) -> set[str]:
    """Every docker-side spelling one pin can match.

    `name:tag@sha256:d` pulled by compose keeps ONLY the digest docker-side
    (the tag never sticks — the 16 orphaned whisper images), so a digest pin
    must match RepoDigests `name@sha256:d` AND RepoTags `name:tag`.
    """
    keys = set()
    if "@" in ref:
        named, digest = ref.split("@", 1)
        base = named.rsplit(":", 1)[0] if _has_tag(named) else named
        keys.add(f"{base}@{digest}")
        if _has_tag(named):
            keys.add(named)
    else:
        keys.add(ref if _has_tag(ref) else f"{ref}:latest")
    return keys


def _has_tag(named: str) -> bool:
    # a colon after the last slash is a tag; before it, a registry port
    last = named.rsplit("/", 1)[-1]
    return ":" in last


_DOCKER_TIME_RE = re.compile(
    r"^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$")


def parse_docker_time(s: str | None) -> float | None:
    """Docker's LastTagTime → epoch; None = no usable stamp (treat as ancient).

    Digest-pulled images carry the zero time `0001-01-01T00:00:00Z`; nanosecond
    fractions and ±HH:MM offsets both appear — hence hand-rolled, not
    fromisoformat.
    """
    if not s:
        return None
    m = _DOCKER_TIME_RE.match(s.strip())
    if not m or m.group(1) == "0001":
        return None
    y, mo, d, h, mi, sec = (int(m.group(i)) for i in range(1, 7))
    epoch = float(calendar.timegm((y, mo, d, h, mi, sec)))
    tz = m.group(7)
    if tz and tz != "Z":
        digits = tz.replace(":", "")
        off = int(digits[1:3]) * 3600 + int(digits[3:5]) * 60
        epoch += off if tz[0] == "-" else -off
    return epoch


def image_verdict(meta: dict, keep_refs: set[str], keep_ids: set[str],
                  now: float, max_age_days: int = DOCKER_BELT_DAYS) -> str:
    """keep-referenced | keep-young | delete, for one `docker image inspect`."""
    if meta.get("Id") in keep_ids:
        return "keep-referenced"
    for ref in (meta.get("RepoTags") or []) + (meta.get("RepoDigests") or []):
        if ref in keep_refs:
            return "keep-referenced"
    tagged = parse_docker_time((meta.get("Metadata") or {}).get("LastTagTime"))
    if tagged is not None and now - tagged < max_age_days * DAY_S:
        return "keep-young"
    return "delete"


_GC_FREED_RE = re.compile(r"(\d+) store paths deleted, ([\d.]+) ([KMGT])iB freed")
_MIB_FACTOR = {"K": 1 / 1024, "M": 1.0, "G": 1024.0, "T": 1024.0 * 1024}


def parse_gc_freed(text: str) -> tuple[int | None, float | None]:
    """nix's summary line, normalized to MiB. The unit VARIES with the amount
    (`0.0 KiB` on a clean store, GiB on a real reclaim) — the first live run
    proved a MiB-only match reads every real reclaim as None."""
    m = _GC_FREED_RE.search(text)
    if not m:
        return None, None
    return int(m.group(1)), round(float(m.group(2)) * _MIB_FACTOR[m.group(3)], 2)


_HUMAN_SIZE_RE = re.compile(r"([\d.]+)\s*([kKMGT]?)B")


def human_to_bytes(s: str | None) -> int | None:
    m = _HUMAN_SIZE_RE.search(s or "")
    if not m:
        return None
    return int(float(m.group(1)) * 1000 ** " KMGT".index(m.group(2).upper() or " "))


# ---------------------------------------------------------------- nix phase


_GEN_LINK_RE = re.compile(r"^(?P<base>.+)-(?P<num>\d+)-link$")


def scan_profiles(profiles_dir: str) -> dict[str, dict]:
    """Every profile under the dir: {base_path: {gens: [(n, mtime)], current}}.

    Generation links are symlinks TO DIRECTORIES, so os.walk reports them in
    dirnames, not filenames (it does not descend them with followlinks=False —
    but a link whose target is GONE classifies as a file). Both lists are
    scanned; missing either is the zero-profiles hold this module's first live
    dry-run actually hit.
    """
    profiles: dict[str, dict] = {}
    for dirpath, dirnames, filenames in os.walk(profiles_dir):
        for fname in list(dirnames) + filenames:
            m = _GEN_LINK_RE.match(fname)
            path = os.path.join(dirpath, fname)
            if not m or not os.path.islink(path):
                continue
            base = os.path.join(dirpath, m.group("base"))
            entry = profiles.setdefault(base, {"gens": [], "current": None})
            entry["gens"].append((int(m.group("num")), os.lstat(path).st_mtime))
    for base, entry in profiles.items():
        try:
            cur = _GEN_LINK_RE.match(os.readlink(base))
            entry["current"] = int(cur.group("num")) if cur else None
        except OSError:
            entry["current"] = None
    return profiles


def nix_phase(dry_run: bool, now: float,
              max_age_days: int = MAX_AGE_DAYS) -> dict:
    out: dict = {"status": "ok", "reasons": [], "profiles": {},
                 "generations_deleted": 0, "generations_kept": 0,
                 "store_paths_deleted": None, "freed_mib": None}
    profiles = scan_profiles(PROFILES_DIR)
    if not profiles:
        out.update(status="held")
        out["reasons"].append(f"no profiles found under {PROFILES_DIR} — "
                              "wrong dir? holding, nothing deleted")
        return out
    for base, entry in sorted(profiles.items()):
        victims = select_generation_victims(entry["gens"], entry["current"], now,
                                            max_age_days=max_age_days)
        kept = len(entry["gens"]) - len(victims)
        out["profiles"][base] = {"kept": kept, "deleted": len(victims)}
        out["generations_kept"] += kept
        if not victims:
            continue
        if dry_run:
            out["generations_deleted"] += len(victims)
            continue
        res = _run(["nix-env", "--profile", base, "--delete-generations",
                    *map(str, victims)])
        if res.returncode != 0:
            out["status"] = "held"
            out["reasons"].append(
                f"{base}: nix-env --delete-generations failed: "
                f"{res.stderr.strip()[-200:]}")
        else:
            out["generations_deleted"] += len(victims)
    if dry_run:
        return out
    res = _run(["nix-store", "--gc"], timeout=3600)
    if res.returncode != 0:
        out["status"] = "held"
        out["reasons"].append(f"nix-store --gc failed: {res.stderr.strip()[-200:]}")
    else:
        # The summary line lands on STDOUT (progress on stderr) — measured on
        # msa2 after two live runs recorded null; parse both to stay version-proof.
        out["store_paths_deleted"], out["freed_mib"] = parse_gc_freed(
            res.stdout + res.stderr)
    return out


# ---------------------------------------------------------------- docker phase


def system_roots() -> list[str]:
    roots = sorted(glob.glob(os.path.join(PROFILES_DIR, "system-*-link")))
    extra = os.environ.get("ESTATE_GC_EXTRA_ROOTS",
                           "/run/current-system:/run/booted-system")
    roots += [r for r in extra.split(":") if r]
    seen: dict[str, str] = {}
    for r in roots:
        try:
            seen.setdefault(os.path.realpath(r), r)
        except OSError:
            continue
    return list(seen.values())


# The units whose rendered Environment= carries `<NAME>_IMAGE=name:tag` lines: every
# pod unit (modules/service-pod.nix) and the CI tool images' loader
# (hosts/msa2/ci-images.nix), which renders the same lines for exactly this walk.
CI_IMAGES_UNIT = "manamesh-ci-images.service"


def is_image_unit(name: str) -> bool:
    return name == CI_IMAGES_UNIT or (
        name.startswith("manamesh-pod-") and name.endswith(".service"))


def collect_keep_refs(roots: list[str]) -> tuple[set[str], int]:
    """(pin match-keys, image-declaring units seen — pod units and the CI images
    loader) across every retained generation."""
    refs: set[str] = set()
    units = 0
    compose_files: set[str] = set()
    for root in roots:
        unit_dir = os.path.join(root, "etc", "systemd", "system")
        try:
            names = os.listdir(unit_dir)
        except OSError:
            continue
        for name in names:
            if not is_image_unit(name):
                continue
            try:
                text = open(os.path.join(unit_dir, name)).read()
            except OSError as e:
                raise Hold(f"unreadable pod unit {root}/{name}: {e}") from e
            units += 1
            env_refs, files = parse_pod_unit(text)
            for ref in env_refs:
                refs |= pin_keys(ref)
            compose_files |= files
    for path in sorted(compose_files):
        try:
            text = open(path).read()
        except OSError as e:
            raise Hold(f"unreadable compose file {path}: {e}") from e
        for ref in parse_compose_images(text):
            refs |= pin_keys(ref)
    return refs, units


def _docker_json(args: list[str]) -> list[dict]:
    res = _run(["docker", *args])
    if res.returncode != 0:
        raise Hold(f"docker {' '.join(args[:2])} failed: {res.stderr.strip()[-200:]}")
    return [json.loads(line) for line in res.stdout.splitlines() if line.strip()]


def _docker_df() -> dict[str, dict]:
    return {row.get("Type"): row
            for row in _docker_json(["system", "df", "--format", "{{json .}}"])}


def docker_phase(dry_run: bool, now: float) -> dict:
    out: dict = {"status": "ok", "reasons": [], "kept_referenced": 0,
                 "kept_young": 0, "deleted": 0, "held_in_use": [],
                 "freed_b": None, "volumes": None}
    try:
        roots = system_roots()
        keep_refs, units = collect_keep_refs(roots)
        if units == 0 or not keep_refs:
            raise Hold(f"keep-set empty ({units} pod units, {len(keep_refs)} pins "
                       f"across {len(roots)} generations) — parser or roots broken; "
                       "holding, nothing deleted")

        ps = _run(["docker", "ps", "-aq", "--no-trunc"])
        if ps.returncode != 0:
            raise Hold(f"docker ps failed: {ps.stderr.strip()[-200:]}")
        keep_ids: set[str] = set()
        cids = ps.stdout.split()
        if cids:
            keep_ids = {c.get("Image") for c in
                        _docker_json(["container", "inspect",
                                      "--format", "{{json .}}", *cids])
                        if c.get("Image")}

        ls = _run(["docker", "image", "ls", "-q", "--no-trunc"])
        if ls.returncode != 0:
            raise Hold(f"docker image ls failed: {ls.stderr.strip()[-200:]}")
        image_ids = sorted(set(ls.stdout.split()))
        images = _docker_json(["image", "inspect", "--format", "{{json .}}",
                               *image_ids]) if image_ids else []

        df_before = _docker_df()
        victims = []
        for meta in images:
            verdict = image_verdict(meta, keep_refs, keep_ids, now)
            if verdict == "delete":
                victims.append(meta)
            else:
                out["kept_referenced" if verdict == "keep-referenced"
                    else "kept_young"] += 1

        for meta in victims:
            if dry_run:
                out["deleted"] += 1
                continue
            # untag every name, then the id if it had none; no -f ever — an
            # image a (stopped) container still references is docker's to keep,
            # and the refusal lands in the receipt, not in a force flag.
            refs = ((meta.get("RepoTags") or []) + (meta.get("RepoDigests") or [])
                    ) or [meta["Id"]]
            failed = None
            for ref in refs:
                res = _run(["docker", "rmi", ref], timeout=300)
                if res.returncode != 0:
                    failed = res.stderr.strip().splitlines()[-1][:160] if res.stderr else "rmi failed"
            if failed:
                out["held_in_use"].append({"id": meta["Id"][:19], "why": failed})
            else:
                out["deleted"] += 1

        if not dry_run:
            df_after = _docker_df()
            before = human_to_bytes((df_before.get("Images") or {}).get("Size"))
            after = human_to_bytes((df_after.get("Images") or {}).get("Size"))
            if before is not None and after is not None:
                out["freed_b"] = max(0, before - after)
            vol = df_after.get("Local Volumes") or {}
        else:
            vol = df_before.get("Local Volumes") or {}
        out["volumes"] = {"count": vol.get("TotalCount"), "active": vol.get("Active"),
                          "size": vol.get("Size")}
    except Hold as e:
        out["status"] = "held"
        out["reasons"].append(str(e))
    except (subprocess.TimeoutExpired, OSError, ValueError, KeyError) as e:
        out["status"] = "held"
        out["reasons"].append(f"unexpected: {e.__class__.__name__}: {e}")
    return out


# ------------------------------------------------------- gatus verdict + waiting


def gatus_push_params(key: str, held: list[str], reason: str | None) -> str:
    """Path+query for Gatus's external-endpoint push, verdict-honest:
    success=false carries the first hold reason (URL-encoded)."""
    ok = not held
    q = f"success={'true' if ok else 'false'}"
    if not ok:
        q += "&error=" + urllib.parse.quote((reason or "gc held")[:120])
    return f"/api/v1/endpoints/{key}/external?{q}"


def gatus_push(key: str, held: list[str], reason: str | None) -> None:
    """POST the run's verdict to Gatus (the Pi lane's visibility half,
    ADR-0079/[[pi-gc-rollout]]). Fail-open like every health publisher: a
    push that cannot land is swallowed — the row's heartbeat leash is the
    backstop, and this run's own status is already in the receipt."""
    url = os.environ.get("GATUS_URL")
    token_file = os.environ.get("GATUS_TOKEN_FILE")
    if not url or not token_file:
        print("gatus push skipped: GATUS_URL/GATUS_TOKEN_FILE unset", file=sys.stderr)
        return
    try:
        token = open(token_file).read().strip()
        req = urllib.request.Request(
            url.rstrip("/") + gatus_push_params(key, held, reason),
            method="POST", headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            print(f"gatus push {key}: HTTP {resp.status}", file=sys.stderr)
    except OSError as e:
        print(f"gatus push {key} failed (leash is the backstop): {e}",
              file=sys.stderr)


def wait_inactive(spec: str, now_fn=time.monotonic, sleep_fn=time.sleep) -> str | None:
    """Bounded defer on a busy unit (buildpi: never GC under a live build).

    spec = "unit.service:max_seconds". Returns None once the unit is not
    active/activating, or a hold reason after the bound — the wait is visible
    (logged per poll-minute) and bounded, never a silent green stall.
    """
    unit, _, secs = spec.partition(":")
    deadline = now_fn() + float(secs or 0)
    while True:
        res = _run(["systemctl", "is-active", unit], timeout=30)
        state = res.stdout.strip() or "unknown"
        if state not in ("active", "activating", "reloading"):
            return None
        if now_fn() >= deadline:
            return (f"{unit} still {state} after the {secs}s wait — "
                    "holding, nothing deleted")
        print(f"waiting: {unit} is {state}; GC defers", file=sys.stderr)
        sleep_fn(60)


# ---------------------------------------------------------------- receipt + main


def write_receipt(receipt: dict, path: str) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = os.path.join(os.path.dirname(path), f".{os.path.basename(path)}.tmp")
    with open(tmp, "w") as fh:
        json.dump(receipt, fh, separators=(",", ":"))  # one line — printf-embeddable
        fh.write("\n")
    os.replace(tmp, path)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--docker", action="store_true",
                    help="also prune docker images (msa2 — the only docker host)")
    ap.add_argument("--dry-run", action="store_true",
                    help="decide + write receipt, delete nothing (the proving lever)")
    ap.add_argument("--output", default=os.path.join(STATE_DIR, "receipt.json"))
    ap.add_argument("--max-age-days", type=int, default=MAX_AGE_DAYS,
                    help="generation horizon — the Pi lane keeps its local, "
                         "measured numbers (ADR-0079; docker's belt stays 90d)")
    ap.add_argument("--gatus-push", metavar="KEY",
                    help="push the run's verdict to $GATUS_URL as this "
                         "external-endpoint key (token from $GATUS_TOKEN_FILE)")
    ap.add_argument("--wait-inactive", metavar="UNIT:SECS",
                    help="bounded defer while UNIT is active (buildpi: never "
                         "GC under a live build); past the bound, hold")
    args = ap.parse_args(argv)

    started = _now()
    wait_hold = wait_inactive(args.wait_inactive) if args.wait_inactive else None
    if wait_hold:
        nix = {"status": "held", "reasons": [wait_hold], "profiles": {},
               "generations_deleted": 0, "generations_kept": 0,
               "store_paths_deleted": None, "freed_mib": None}
        docker = None
    else:
        nix = nix_phase(args.dry_run, started, args.max_age_days)
        docker = docker_phase(args.dry_run, started) if args.docker else None

    receipt = {
        "schema": "estate-gc/v1",
        "host": os.uname().nodename,
        "finished_at": _iso(_now()),
        "duration_s": round(_now() - started),
        "max_age_days": args.max_age_days,
        "keep_min": KEEP_MIN,
        "dry_run": args.dry_run,
        "nix": nix,
        "docker": docker,
    }
    write_receipt(receipt, args.output)
    print(json.dumps(receipt, indent=2))

    held = [p for p in ("nix", "docker")
            if receipt[p] and receipt[p]["status"] != "ok"]
    if args.gatus_push and not args.dry_run:
        reasons = (nix.get("reasons") or []) + ((docker or {}).get("reasons") or [])
        gatus_push(args.gatus_push, held, reasons[0] if reasons else None)
    if held:
        print(f"HELD: {', '.join(held)} — see reasons above; receipt written, "
              "unit red on purpose", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
