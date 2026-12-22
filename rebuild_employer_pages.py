"""
Rebuild the static employer pages, and publish them if publishing is switched on.

admin_server.py runs this by itself two minutes after the last change to a review in the admin
page, and once shortly after it starts (which catches anything a shutdown interrupted).

    python rebuild_employer_pages.py            # rebuild; publish only if switched on in .env
    python rebuild_employer_pages.py --publish  # rebuild and publish this once

Publishing means: commit the changed files in employers/ and push them to GitHub, which updates
the live site. It is on only when .env contains  AUTO_PUBLISH_EMPLOYER_PAGES=1

It never publishes anything else. It stops, and says why, if the repo is not on main, has staged
changes, is behind GitHub, or has unpushed commits that touch anything outside employers/, and if
more than 10 pages would be deleted at once. The secret-guard hooks run as usual.

The last result is kept in backups/.employer_pages_status.json (the admin page shows it) and
every run is logged to backups/employer_pages.log. backups/ is gitignored.
"""

import json
import os
import shutil
import subprocess
import sys
import threading
from datetime import datetime
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "backups"
STATUS_FILE = DATA_DIR / ".employer_pages_status.json"
LOG_FILE = DATA_DIR / "employer_pages.log"
MAX_DELETED = 10
# Name the account and never prompt: this runs unattended, so a sign-in window nobody sees
# would make the push wait forever.
GITHUB_USER = "jfraz757"
NO_PROMPT = {"GCM_INTERACTIVE": "never", "GIT_TERMINAL_PROMPT": "0"}
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
_lock = threading.Lock()


class Held(Exception):
    """Publishing was not safe, so nothing was pushed."""


def publish_switched_on():
    env = BASE_DIR / ".env"
    if not env.exists():
        return False
    for line in env.read_text(encoding="utf-8").splitlines():
        name, _, value = line.partition("=")
        if name.strip() == "AUTO_PUBLISH_EMPLOYER_PAGES":
            return value.strip().strip("\"'") == "1"
    return False


def run(args, timeout=120, stdin=None):
    p = subprocess.run(args, cwd=BASE_DIR, input=stdin, capture_output=True, text=True,
                       encoding="utf-8", errors="replace", timeout=timeout, creationflags=NO_WINDOW,
                       env={**os.environ, **NO_PROMPT})
    if p.returncode:
        raise RuntimeError(f"{Path(args[0]).stem} {args[5] if args[0] == "git" else args[1]} failed: {(p.stderr or p.stdout).strip()[-400:]}")
    return p.stdout


def git(*args, **kw):
    return run(["git", "-c", "core.quotepath=off",
                "-c", f"credential.https://github.com.username={GITHUB_USER}", *args], **kw)


def changed_pages():
    """[(status, path)] for everything uncommitted in employers/."""
    out = git("status", "--porcelain", "--untracked-files=all", "--", "employers")
    return [(line[:2], line[3:].strip('"')) for line in out.splitlines()]


def check_safe_to_publish():
    if git("branch", "--show-current").strip() != "main":
        raise Held("the repo is not on the main branch")
    if git("diff", "--cached", "--name-only").strip():
        raise Held("other changes are staged in the repo")
    git("fetch", "-q", "origin", "main")
    behind = int(git("rev-list", "--count", "HEAD..origin/main"))
    if behind:
        raise Held("GitHub has commits this PC doesn't have yet")
    unpushed = git("log", "--name-only", "--format=", "origin/main..HEAD").split("\n")
    if any(f and not f.startswith("employers/") for f in unpushed):
        raise Held("there are other commits waiting to be pushed")


def publish(changes):
    deleted = sum("D" in s for s, _ in changes)
    if deleted > MAX_DELETED:
        raise Held(f"{deleted} pages would be deleted; check them first")
    check_safe_to_publish()
    if changes:
        paths = "\n".join(p for _, p in changes) + "\n"
        try:
            git("add", "--pathspec-from-file=-", stdin=paths)
            git("commit", "-q", "-m", "Regenerate employer SEO pages")
        except Exception:
            subprocess.run(["git", "reset", "-q", "--", "employers"], cwd=BASE_DIR, creationflags=NO_WINDOW)
            raise
    if int(git("rev-list", "--count", "origin/main..HEAD")):
        git("push", "-q", "origin", "main")
        return True
    return False


def rebuild(force_publish=False):
    """Returns {"time", "ok", "message"}; never raises."""
    with _lock:
        ok, message = True, ""
        try:
            node = shutil.which("node")
            if not node:
                raise RuntimeError("Node.js was not found")
            run([node, "generate-employer-pages.js"])
            changes = changed_pages()
            pages = sum(p.endswith(".html") for _, p in changes)
            if force_publish or publish_switched_on():
                try:
                    message = f"Employer pages published ({pages} changed)" if publish(changes) else "Employer pages are up to date"
                except Held as why:
                    ok, message = False, f"Employer pages rebuilt but not published: {why}"
            elif changes:
                message = f"Employer pages rebuilt ({pages} changed), not published yet"
            else:
                message = "Employer pages are up to date"
        except Exception as e:
            ok, message = False, f"Employer page rebuild failed: {e}"
        result = {"time": datetime.now().strftime("%Y-%m-%d %H:%M"), "ok": ok, "message": message}
        try:
            DATA_DIR.mkdir(exist_ok=True)
            STATUS_FILE.write_text(json.dumps(result), encoding="utf-8")
            with LOG_FILE.open("a", encoding="utf-8") as f:
                f.write(f"{result['time']}  {'OK  ' if ok else 'FAIL'}  {message}\n")
        except OSError:
            pass
        return result


class Scheduler:
    """Runs one rebuild after things go quiet, however many reviews were just approved."""

    def __init__(self):
        self._timer = None
        self._guard = threading.Lock()

    def after(self, seconds):
        with self._guard:
            if self._timer:
                self._timer.cancel()
            self._timer = threading.Timer(seconds, rebuild)
            self._timer.daemon = True
            self._timer.start()


if __name__ == "__main__":
    r = rebuild(force_publish="--publish" in sys.argv)
    print(r["message"])
    sys.exit(0 if r["ok"] else 1)
