#!/usr/bin/env bash
set -euo pipefail

# CheckMate — packaging manifest validation.
#
# Packaging defects have a characteristic shape: invisible locally, invisible
# in CI, and discovered by a user on a platform the author does not own, hours
# after a tag was pushed. The release workflow only runs on tags, so a cask
# pointing at an app bundle no build produces stays green until someone tries
# to install it — which is exactly what the previous cask did.
#
# This moves the cheap subset of those checks to a point before the tag. It
# does not build packages; it checks the inputs that would be used to.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

FAILURES=0
ok()   { echo "  ✔ $*"; }
fail() { echo "  ✖ $*" >&2; FAILURES=$((FAILURES + 1)); }

echo "Validating packaging manifests"

for f in \
  Taskfile.yml \
  build/config.yml \
  build/Taskfile.yml \
  build/appicon.png \
  build/darwin/Taskfile.yml \
  build/darwin/icons.icns \
  build/darwin/Info.plist \
  build/darwin/Info.dev.plist \
  build/linux/Taskfile.yml \
  build/windows/Taskfile.yml \
  build/windows/icon.ico \
  build/windows/info.json \
  build/windows/wails.exe.manifest \
  build/windows/nsis/project.nsi \
  build/windows/nsis/wails_tools.nsh \
  packaging/linux/nfpm.yaml \
  packaging/linux/checkmate-app.desktop \
  packaging/linux/checkmate-app.png \
  packaging/homebrew/checkmate-app.rb \
  .github/workflows/release.yml \
  .nvmrc \
  Dockerfile
do
  [ -f "$f" ] && ok "$f" || fail "missing: $f"
done

python3 - <<'PY' || exit 1
import glob, json, os, plistlib, re, sys

failures = 0

def check(label, fn):
    global failures
    try:
        fn()
        print(f"  ✔ {label}")
    except Exception as e:
        print(f"  ✖ {label}: {e}", file=sys.stderr)
        failures += 1

check("build/windows/info.json is valid JSON",
      lambda: json.load(open("build/windows/info.json")))

def product_name():
    try:
        import yaml
        cfg = yaml.safe_load(open("build/config.yml"))
        name = cfg.get("info", {}).get("productName", "")
        if not name:
            raise ValueError("build/config.yml missing info.productName")
        return name
    except ImportError:
        text = open("build/config.yml").read()
        m = re.search(r'^\s*productName:\s*"([^"]+)"', text, re.MULTILINE)
        if not m:
            raise ValueError("build/config.yml missing info.productName")
        return m.group(1)

check("build/config.yml defines info.productName", product_name)

def plist_files():
    for p in ("build/darwin/Info.plist", "build/darwin/Info.dev.plist"):
        with open(p, "rb") as fh:
            data = plistlib.load(fh)
        ident = data.get("CFBundleIdentifier", "")
        if ident.startswith("com.wails."):
            raise ValueError(f"{p}: still uses the com.wails.* default bundle identifier")
        if not ident.startswith("com.adedayo.checkmate"):
            raise ValueError(f"{p}: missing the com.adedayo.checkmate bundle identifier")
check("darwin plists are valid XML and correctly identified", plist_files)

# The specific defect this catches: the cask used to declare
# app "checkmate-app.app" while build/config.yml produces CheckMate.app, so
# the cask could never have linked the application it installed.
def cask():
    text = open("packaging/homebrew/checkmate-app.rb").read()
    if re.search(r"^\s*sha256\s+:no_check", text, re.MULTILINE):
        raise ValueError("cask uses sha256 :no_check, which disables integrity verification")
    if not re.search(r'^\s*sha256\s+"[0-9a-f]{64}"', text, re.MULTILINE):
        raise ValueError("cask has no 64-character sha256 placeholder or value")

    expected = product_name()
    m = re.search(r'^\s*app\s+"([^"]+)"', text, re.MULTILINE)
    if not m:
        raise ValueError("cask declares no app stanza")
    if m.group(1) != f"{expected}.app":
        raise ValueError(
            f"cask installs {m.group(1)!r} but wails builds {expected}.app"
        )
check("homebrew cask verifies and installs what wails builds", cask)

# Homebrew removes cask DSL, and a removed stanza is not a warning: it aborts
# `brew install` for every user of the tap. That is not hypothetical — 6.0.22
# disabled `depends_on macos: :catalina` and the published cask became
# uninstallable, with no signal from this repository, because nothing here
# read the cask for stanzas Homebrew had retired.
#
# Each entry is (pattern, why). Keep the list additive: when Homebrew warns,
# fix the cask *and* add the old form here, so a revert cannot go out quietly.
def cask_dsl_currency():
    text = open("packaging/homebrew/checkmate-app.rb").read()
    retired = [
        (r"^\s*depends_on\s+macos:\s*[\":>]",
         "versioned `depends_on macos:` is disabled by Homebrew; use bare `depends_on :macos`"),
        (r"^\s*verified:",
         "the `verified:` url parameter is deprecated; Homebrew derives it"),
        (r"^\s*(pre|post)flight\s+do",
         "arbitrary-Ruby `preflight`/`postflight` are deprecated; use `*flight_steps`"),
        (r"^\s*sha256\s+:no_check",
         "`sha256 :no_check` removes the only integrity check in the macOS install path"),
    ]
    for pattern, why in retired:
        if re.search(pattern, text, re.MULTILINE):
            raise ValueError(f"cask uses retired Homebrew DSL: {why}")
check("homebrew cask uses no retired DSL", cask_dsl_currency)

# The reproducibility rule, asserted rather than documented. This is the defect
# that made every previous release un-attestable.
def reproducible():
    gomod = open("go.mod").read()
    if re.search(r"^replace\s+github.com/adedayo/checkmate", gomod, re.MULTILINE):
        raise ValueError("go.mod replaces checkmate; releases must build the tree as committed")
    if not re.search(r"github.com/adedayo/checkmate\s+v\d+\.\d+\.\d+", gomod):
        raise ValueError("checkmate is not pinned to a released version in go.mod")

    for p in ("Dockerfile", ".github/workflows/release.yml"):
        for line in open(p):
            stripped = line.strip()
            if stripped.startswith("#"):
                continue  # commentary explaining why this is gone
            if "go mod edit" in stripped or "checkmate@main" in stripped:
                raise ValueError(f"{p}: still rewrites the module graph at build time")
check("release builds are reproducible", reproducible)

def nfpm_binary_matches_wails():
    try:
        import yaml
    except ImportError:
        print("  ~ PyYAML not installed; skipping nfpm check")
        return
    d = yaml.safe_load(open("packaging/linux/nfpm.yaml"))
    for key in ("name", "arch", "version", "contents", "depends"):
        if key not in d:
            raise ValueError(f"missing key: {key}")
    expected = product_name()
    src = d["contents"][0]["src"]
    if not src.endswith(expected):
        raise ValueError(f"nfpm source {src!r} does not match build/config.yml productName {expected!r}")
check("nfpm manifest is coherent with build/config.yml", nfpm_binary_matches_wails)

def desktop_entry():
    text = open("packaging/linux/checkmate-app.desktop").read()
    for key in ("Type=", "Name=", "Exec=", "Icon="):
        if key not in text:
            raise ValueError(f"missing {key}")
check("linux desktop entry has the required keys", desktop_entry)

def png_size(path):
    """Read width and height from a PNG IHDR chunk.

    Stdlib only: this runs on release runners, and a validator that skips
    itself when an image library is absent is a validator that passes when it
    matters least.
    """
    with open(path, "rb") as f:
        header = f.read(24)
    if header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"{path}: not a PNG")
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")

def linux_icon_is_what_everything_claims():
    """The Linux icon is described in three places. They must agree.

    This check exists because they did not. build/appicon.png is 1024x1024,
    which linuxdeploy rejects outright — no AppImage was ever produced — while
    nfpm installed that same file into hicolor/512x512, so the .deb and .rpm
    shipped an icon whose directory misdescribed it. Neither failure was
    visible in a release artefact list.
    """
    import yaml

    icon = "packaging/linux/checkmate-app.png"
    w, h = png_size(icon)
    if (w, h) != (512, 512):
        raise ValueError(f"{icon} is {w}x{h}; linuxdeploy requires a hicolor size (512x512)")

    # linuxdeploy names the installed icon after the file's basename, so a
    # mismatch with Icon= yields an AppImage with no icon and no error.
    desktop = open("packaging/linux/checkmate-app.desktop").read()
    icon_key = next(
        (l.split("=", 1)[1].strip() for l in desktop.splitlines() if l.startswith("Icon=")),
        None,
    )
    stem = os.path.splitext(os.path.basename(icon))[0]
    if icon_key != stem:
        raise ValueError(f"desktop Icon={icon_key!r} does not match icon basename {stem!r}")

    # The hicolor directory is a claim about the pixels, not a resize request.
    d = yaml.safe_load(open("packaging/linux/nfpm.yaml"))
    for entry in d["contents"]:
        dst = entry.get("dst", "")
        m = re.search(r"/icons/hicolor/(\d+)x(\d+)/", dst)
        if not m:
            continue
        claimed = (int(m.group(1)), int(m.group(2)))
        sw, sh = png_size(entry["src"].lstrip("./"))
        if (sw, sh) != claimed:
            raise ValueError(
                f"nfpm installs {entry['src']} ({sw}x{sh}) into {dst} "
                f"which claims {claimed[0]}x{claimed[1]}"
            )

    # And the workflow must actually use it.
    wf = open(".github/workflows/release.yml").read()
    if f"--icon-file {icon}" not in wf:
        raise ValueError(f"release workflow does not pass {icon} to linuxdeploy")

try:
    import yaml  # noqa: F401
    check("linux icon is 512x512 and consistent everywhere it is referenced",
          linux_icon_is_what_everything_claims)
except ImportError:
    print("  ~ PyYAML not installed; skipping linux icon check")

try:
    import yaml
    def workflow():
        d = yaml.safe_load(open(".github/workflows/release.yml"))
        if not d.get("jobs"):
            raise ValueError("no jobs defined")
    check("release workflow is valid YAML", workflow)
except ImportError:
    print("  ~ PyYAML not installed; skipping YAML checks")

# Every `uses:` ref must resolve to a real tag.
#
# v2.3.1 built all seven platforms and then failed to publish, because
# `sigstore/cosign-installer@v4` does not exist: sigstore ships only exact
# patch tags, with no moving major. GitHub resolves an action when it sets the
# job up, so the failure lands after every build has already succeeded — the
# slowest and most misleading place to discover a bad ref.
#
# `mislav/bump-homebrew-formula-action@v4` had the same defect and was worse:
# the package-manager job may fail without failing the release, so it would
# have surfaced as a tap that quietly stopped updating.
#
# Network-dependent, so it is skipped rather than failed when gh is missing or
# unauthenticated. A check that could not run must not print as one that
# passed.
def action_refs_resolve():
    import subprocess
    try:
        authed = subprocess.run(["gh", "auth", "status"],
                                capture_output=True).returncode == 0
    except FileNotFoundError:
        raise RuntimeError("gh not installed")
    if not authed:
        raise RuntimeError("gh not authenticated")

    refs = set()
    for wf in glob.glob(".github/workflows/*.yml"):
        for line in open(wf):
            s = line.strip()
            if s.startswith("#") or "uses:" not in s:
                continue
            ref = s.split("uses:", 1)[1].strip()
            # Local and container actions are not tag refs.
            if ref.startswith("./") or ref.startswith("docker://") or "@" not in ref:
                continue
            refs.add(ref)

    broken = []
    for ref in sorted(refs):
        repo, tag = ref.rsplit("@", 1)
        # A full commit SHA is a legitimate, and stronger, pin.
        if len(tag) == 40 and all(c in "0123456789abcdef" for c in tag):
            continue
        if subprocess.run(["gh", "api", f"repos/{repo}/git/ref/tags/{tag}"],
                          capture_output=True).returncode != 0:
            broken.append(ref)

    if broken:
        raise ValueError(
            "unresolvable action refs — the tag does not exist, so the action "
            "probably publishes no moving major tag and needs an exact "
            "version: " + ", ".join(broken))

try:
    action_refs_resolve()
    print("  ✔ every workflow action ref resolves to a real tag")
except RuntimeError as e:
    print(f"  ~ {e}; skipping action ref check")
except Exception as e:
    print(f"  ✖ every workflow action ref resolves to a real tag: {e}",
          file=sys.stderr)
    failures += 1

# Scoop was removed because its manifest existed but no release job published
# it, so the documentation advertised an install path that could not work. An
# orphaned manifest is worse than a missing one: it reads to a user as a
# supported route, and nothing fails to tell you otherwise. This check makes
# that condition loud.
def every_manifest_is_published():
    workflows = ""
    for wf in glob.glob(".github/workflows/*.yml"):
        workflows += open(wf).read()

    orphans = []
    for manifest in glob.glob("packaging/**/*.*", recursive=True):
        if not os.path.isfile(manifest):
            continue
        name = os.path.basename(manifest)
        # Some manifests are referenced by directory (the linux job passes a
        # path to nfpm) rather than by filename, so accept either form.
        if name in workflows or os.path.dirname(manifest) in workflows:
            continue
        orphans.append(manifest)

    if orphans:
        raise ValueError("no release job publishes: " + ", ".join(sorted(orphans)))
check("every packaging manifest has a publisher", every_manifest_is_published)

sys.exit(1 if failures else 0)
PY

if [ "${FAILURES}" -ne 0 ]; then
  echo "" >&2
  echo "✖ ${FAILURES} packaging problem(s)." >&2
  exit 1
fi

echo "✔ packaging manifests validate"
