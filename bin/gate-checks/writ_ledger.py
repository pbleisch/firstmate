"""A writ ledger as the landing gate's run checks read it. Not a check itself.

approved-rules.py and decisions-ratified.py import this. The ledger is the writer
clone `writ init` made (writ's README); this only reads it, through `writ` and git,
and never fetches or writes. A commit the clone lacks, such as a pull request's merge
base, is read from the gate's own repository through git's alternate object
directories. Relative paths resolve against FM_HOME, else the firstmate home this
file sits in. The corpus binary is $CORPUS, or `corpus` on PATH.
"""
import json
import os
import re
import subprocess
import tarfile
import tempfile
import io
from pathlib import Path

HOME = Path(os.environ.get("FM_HOME") or Path(__file__).resolve().parents[2])


class Unreadable(Exception):
    """The ledger, the corpus or a tool could not be read: no result, never a pass."""


def at_home(path):
    return str(path if os.path.isabs(path) else HOME / path)


def git(repo, *args, env=None):
    r = subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, env=env)
    if r.returncode:
        raise Unreadable(f"git {args[0]} failed in {repo}")
    return r.stdout


def merge_base(repo, base, head):
    for rev in (base, head):
        git(repo, "cat-file", "-e", rev + "^{commit}")
    return git(repo, "merge-base", base, head).strip()


def show(repo, rev, path):
    r = subprocess.run(["git", "-C", repo, "show", f"{rev}:{path}"], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None


class Ledger:
    def __init__(self, clone, writ, signers, repo=None, root="docs"):
        self.clone, self.writ, self.signers, self.root = at_home(clone), at_home(writ), at_home(signers), root
        self.env = dict(os.environ)
        if repo:                                       # read the repository's own commits without fetching them
            objects = git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir").strip() + "/objects"
            self.env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = os.pathsep.join(
                filter(None, [objects, os.environ.get("GIT_ALTERNATE_OBJECT_DIRECTORIES")]))

    def rev(self, name):
        return git(self.clone, "rev-parse", "--verify", "-q", name + "^{commit}", env=self.env).strip()

    def writ_run(self, *args):
        try:
            return subprocess.run([self.writ, "-C", self.clone, *args], capture_output=True, text=True, env=self.env, timeout=8)
        except OSError as e:
            raise Unreadable(f"writ could not run ({type(e).__name__})") from e

    def check(self, entry, at):
        """-> (a grant is in force for the entry as it is at <at>, writ's first line)"""
        r = self.writ_run("check", entry, "--at", at, "--signers", self.signers)
        line = (r.stdout.strip().splitlines() or r.stderr.strip().splitlines() or [""])[0]
        if r.returncode not in (0, 10):
            raise Unreadable(f"writ check {entry} exited {r.returncode}: {line}")
        return r.returncode == 0, line

    def status(self, at):
        """-> {entry: (state, word)} at <at>; writ owns the states"""
        r = self.writ_run("status", "--at", at, "--signers", self.signers, "--json")
        if r.returncode not in (0, 1):                 # 1: something granted was edited since its grant
            raise Unreadable(f"writ status exited {r.returncode}: {(r.stderr.strip().splitlines() or [''])[0]}")
        return {e["entry"]: (e["state"], e["word"]) for e in json.loads(r.stdout)["entries"]}

    def show(self, at, path):
        r = subprocess.run(["git", "-C", self.clone, "show", f"{at}:{path}"], capture_output=True, text=True, env=self.env)
        return r.stdout if r.returncode == 0 else None

    def binds(self, kind, field, at):
        """Whether <kind>'s schema at <at> lists <field> in its hash, so an approval covers it."""
        m = re.search(r"^hash:\s*\[([^\]]*)\]", self.show(at, f"{self.root}/_schema/{kind}.yaml") or "", re.M)
        return bool(m) and field in [f.strip() for f in m[1].split(",")]

    def entries(self, at):
        """{entry id: export row} for the corpus at <at>, as `corpus export --json` reads it"""
        arc = subprocess.run(["git", "-C", self.clone, "archive", at, self.root], capture_output=True, env=self.env)
        if arc.returncode:
            raise Unreadable(f"the corpus at {at[:12]} could not be read")
        with tempfile.TemporaryDirectory() as d:
            tarfile.open(fileobj=io.BytesIO(arc.stdout)).extractall(d, filter="data")
            try:
                r = subprocess.run([os.environ.get("CORPUS") or "corpus", "export", "--json", "--corpus", os.path.join(d, self.root)],
                                   capture_output=True, text=True, timeout=8)
            except OSError as e:
                raise Unreadable(f"corpus could not run ({type(e).__name__})") from e
        try:
            return {e["id"]: e for e in json.loads(r.stdout).get("entries") or []}
        except ValueError as e:
            raise Unreadable("corpus export gave no JSON") from e
