#!/usr/bin/env bash
# Native Linux/aarch64. Requires root for private mounts, Python 3.11+,
# libseccomp.so.2 with user notifications, GNU utilities, unzip, Node/npm.
# Default DELETES work/ and dist/, rebuilds and audits both new packages.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
[[ $# == 0 || ($# == 1 && $1 == --skip-rebuild) ]] || {
    echo "Usage: $0 [--skip-rebuild]" >&2
    exit 2
}
[[ $EUID == 0 && $(uname -m) == aarch64 && -f scripts/build-arm64.sh &&
   ! -L work && ! -L dist ]] || { echo "Expected root, Linux ARM64 and local work/dist" >&2; exit 2; }
exec 9<.
flock -n 9 || { echo "Verification already running" >&2; exit 2; }
ulimit -c 0
tmp=$(mktemp -d /tmp/doubao-verify.XXXXXXXX)
sandbox=
supervisor=
cleanup() {
    if [[ -n $supervisor ]]; then
        kill -TERM "$supervisor" 2>/dev/null || :
        wait "$supervisor" 2>/dev/null || :
    fi
    if [[ -n $sandbox ]]; then
        find "$sandbox" -depth -delete
        rmdir work/verify 2>/dev/null || :
    fi
    if [[ -d $tmp/.specs ]]; then mv -T "$tmp/.specs" work/.specs; fi
    find "$tmp" -depth -delete
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

declare -a names=('' 'ELF / ar / manifests' 'ARM ldd / guest loader' 'install / CLI / update / tools' 'PTY' 'clean rebuild / SHA-256')
declare -a result=('' FAIL FAIL FAIL FAIL FAIL)
summary() {
    local n rc=0
    echo "======== ARM64 verification ========"
    for n in 1 2 3 4 5; do
        printf '%d  %-31s %s\n' "$n" "${names[n]}" "${result[n]}"
        if [[ ${result[n]} == FAIL ]]; then rc=1; fi
    done
    exit "$rc"
}

snapshot() (
    set -euo pipefail
    cd dist
    echo "[$1] $(date -Is)"
    find . -maxdepth 1 -type f -printf '%f %s bytes mode=%m\n' | LC_ALL=C sort
    find . -maxdepth 1 -type f -printf '%f\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum -- | tee "$tmp/$1.sha"
    if [[ ! -f BUILD_MANIFEST.json ]]; then
        echo "No BUILD_MANIFEST.json. Cannot establish byte reproducibility."
        return 0
    fi
    cp BUILD_MANIFEST.json "$tmp/$1.json"
    python3 -I - <<'PY'
import json, pathlib
m = json.loads(pathlib.Path("BUILD_MANIFEST.json").read_text())
for key in ("version", "target_arch", "built_at_utc", "upstream_linux_x64_sha256", "launcher", "qemu"):
    print(key, m.get(key))
print("base MD5", m["runtime_bundle_repack"]["base"]["new_md5"])
PY
)

mkdir -p work dist
if [[ $# == 0 ]]; then
    echo "[5] Pre-build inventory"
    snapshot before
    # Preserve Orca dispatch documents outside the empty build tree.
    if [[ -d work/.specs && ! -L work/.specs ]]; then mv work/.specs "$tmp/"; fi
    # Include dotfiles, never follow symlinks or traverse other filesystems.
    find ./work ./dist -xdev -mindepth 1 -delete
    [[ -z $(find ./work ./dist -mindepth 1 -print -quit) ]]
    echo "[5] work and dist empty. Running bash ./scripts/build-arm64.sh"
    build_rc=0
    bash ./scripts/build-arm64.sh </dev/null || build_rc=$?
    echo "[5] build rc=$build_rc"
    if [[ -d $tmp/.specs ]]; then mv -T "$tmp/.specs" work/.specs; fi
    if (( build_rc )); then summary; fi
    snapshot after
    if cmp -s "$tmp/before.sha" "$tmp/after.sha"; then
        echo '[5] identical SHA-256 inventory'
        result[5]=PASS
    else
        echo '[5] FAIL byte reproducibility. Continuing all fresh-package checks.'
        diff -u "$tmp/before.sha" "$tmp/after.sha" || :
        if [[ -f $tmp/before.json && -f $tmp/after.json ]]; then
            diff -u "$tmp/before.json" "$tmp/after.json" || :
        fi
    fi
else
    result[5]=SKIP
fi

# Require independent coverage of all files listed by the release contract.
if ! (cd dist && python3 -I - <<'PY'
import hashlib, json
from pathlib import Path
m = json.loads(Path("BUILD_MANIFEST.json").read_text())
assert m["version"] == "2.40.2" and m["target_arch"] == "linux-arm64"
stem = "doubao-cli-2.40.2-linux-arm64"
expected = {stem + ".tgz", stem + "-portable.tar.gz", "install-arm64.sh"}
assert set(m["artifacts"]) == expected
assert {p.name for p in Path(".").iterdir()} == expected | {"BUILD_MANIFEST.json", "SHA256SUMS"}
for path, data in m["artifacts"].items():
    with open(path, "rb") as f:
        assert data["size"] == Path(path).stat().st_size and data["sha256"] == hashlib.file_digest(f, "sha256").hexdigest(), path
rows = Path("SHA256SUMS").read_text().splitlines()
assert len(rows) == 4 and {row[66:] for row in rows} == expected | {"BUILD_MANIFEST.json"}
PY
) || ! (cd dist && sha256sum -c SHA256SUMS); then
    echo "Invalid release inventory or SHA256SUMS"
    result[5]=FAIL
    summary
fi
echo "[dist] inventory and sha256sum -c rc=0"
mkdir -p work/verify
sandbox=$(mktemp -d "$PWD/work/verify/run.XXXXXXXX")
mkdir "$sandbox/empty"
chmod 755 "$sandbox/empty"
failures=0

# One mount+network namespace per channel. Never modify global binfmt state.
for channel in A B; do
    echo "======== channel $channel ========"
    room="$sandbox/$channel"
    mkdir -m 1777 "$room"
    mkdir "$room/dist"
    unshare -mn --propagation private bash -euc '
        for target in /lib/x86_64-linux-gnu /usr/lib/x86_64-linux-gnu /lib64 /proc/sys/fs/binfmt_misc; do
            if [[ -d $target ]]; then mount --bind "$1" "$target"; fi
        done
        mount --bind "$2" /tmp
        mount --bind "$PWD/dist" /tmp/dist
        mount -o remount,bind,ro /tmp/dist
        cd /tmp
        exec env -i PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 TERM=xterm-256color \
            python3 -I -u - "$3" "$4"
    ' bash "$sandbox/empty" "$room" "$channel" "$PWD" 9<&- <<'PY' &
import ctypes as C
import errno, fcntl, hashlib, json, os, pty, pwd, re, select, signal, socket
import stat, struct, subprocess as sp, sys, tempfile, termios, time, traceback, zipfile
from pathlib import Path

channel = sys.argv[1]
home = Path("/tmp/home-" + channel)
dist = Path("dist")
audit = Path("audit")
stem = "doubao-cli-2.40.2-linux-arm64"
tree = audit / (stem if channel == "A" else "package")
runtime = tree / "runtime"
capsule = runtime / "x86_64-capsule"
guest = capsule / "guest"
sysroot = capsule / "sysroot"
loader = sysroot / "lib64/ld-linux-x86-64.so.2"
qemu = runtime / "bin/qemu-x86_64"
bundle = Path("x86_64-capsule/guest/task-mode-resource/runtime-bundle")
base = audit / "base"
dlc = audit / "dlc"
tools = ["lark-cli-linux-amd64", "mediakit-cli", "meegle-cli", "design-cli"]
failed = 0

def ensure(ok, message):
    if not ok:
        raise RuntimeError(message)

def check(gate, ok, label):
    global failed
    if not ok:
        failed |= 1 << (gate - 1)
    print(f"[{channel}/{gate}] {'PASS' if ok else 'FAIL'} {label}")

def digest(path, algo="sha256"):
    with path.open("rb") as f:
        return hashlib.file_digest(f, algo).hexdigest()

def extract():
    audit.mkdir()
    if channel == "A":
        sp.run(["tar", "-xzf", dist / (stem + "-portable.tar.gz"), "-C", audit], check=True)
    else:
        sp.run(["tar", "-xzf", dist / (stem + ".tgz"), "-C", audit], check=True)
        ensure((tree/"runtime.sha256").read_text().split() == [digest(tree/"runtime.tar.gz"), "runtime.tar.gz"], "npm runtime SHA")
        runtime.mkdir()
        sp.run(["tar", "-xzf", tree/"runtime.tar.gz", "-C", runtime], check=True)
    packages = runtime / bundle / "packages"
    spec = json.loads((packages.parent / "manifest.json").read_text())
    items = [spec["base"], *spec["resources"]]
    archives = sorted(packages.glob("*.zip"))
    ensure(len(items) == len(archives) == 5 and len(list(packages.glob("dlc-*.zip"))) == 4
           and len(list(packages.glob("base-*.zip"))) == 1, "expected 1 base and 4 DLCs")
    ensure({i["local_path"] for i in items} == {"packages/" + p.name for p in archives}, "bundle ZIP inventory")
    for z in archives:
        target = base if z.name.startswith("base-") else dlc
        md5 = digest(z, "md5")
        ensure(z.stem.endswith("-"+md5) and any(i["checksum"] == md5 and i["local_path"] == "packages/"+z.name
                                              for i in items), f"bundle checksum {z}")
        sp.run(["unzip", "-nq", z, "-d", target], check=True)
        print(f"[{channel}/1] unzip {z.name} rc=0")
    ensure({p.name for p in dlc.iterdir()} == set(tools), "DLC inventory")
    # The Python base includes a pip wheel (ZIP). Inspect nested ZIPs too.
    pending = [p for p in audit.rglob("*") if p.suffix in (".zip", ".whl") and p not in archives]
    for index, archive in enumerate(pending):
        target = audit / f"nested-{index}"
        sp.run(["unzip", "-nq", archive, "-d", target], check=True)
        pending.extend(p for p in target.rglob("*") if p.suffix in (".zip", ".whl"))
        print(f"[{channel}/1] unzip {archive.name} rc=0")

def header(data, path):
    ensure(len(data) >= 20 and data[:6] == b"\x7fELF\x02\x01", f"bad ELF64 LE header {path}")
    return struct.unpack_from("<HH", data, 16)  # e_type, e_machine

def ar_members(path):
    # Read each record, even when two members have identical names.
    count = 0
    with path.open("rb") as f:
        ensure(f.read(8) == b"!<arch>\n", f"unsupported archive {path}")
        while h := f.read(60):
            ensure(len(h) == 60 and h[-2:] == b"\x60\n", f"invalid ar header {path}")
            size = int(h[48:58])
            name = h[:16].strip()
            data = f.read(size)
            ensure(len(data) == size and (size % 2 == 0 or f.read(1) == b"\n"), f"short ar {path}")
            if name in (b"/", b"//", b"/SYM64/"):
                continue
            if name.startswith(b"#1/"):
                data = data[int(name[3:]):]
            ensure(header(data, path) == (1, 183), f"non-ARM64 ar member {path} {name}")
            count += 1
    ensure(count, f"empty ar {path}")
    return count

def check_repack():
    # Pinned to manifest.json from the original 2.40.2 linux-x64 archive.
    provenance = runtime / "PROVENANCE_UPSTREAM_MANIFEST.json"
    ensure(not provenance.is_symlink() and provenance.is_file() and
           digest(provenance) == "5b78515264a08182e19915a5b12689025bee98cca82dfbaadaef700b10f0c70c",
           "missing or altered upstream provenance")
    manifest = guest / "manifest.json"
    ensure(not manifest.is_symlink(), "guest manifest symlink")
    entries = json.loads(manifest.read_text())["files"]
    paths = {p.relative_to(guest).as_posix() for p in guest.rglob("*")
             if p.is_file() and not p.is_symlink()} - {"manifest.json", "README.md"}
    listed = {e["path"] for e in entries}
    ensure(len(entries) == len(listed) and listed == paths,
           f"guest manifest duplicates or inventory mismatch {listed ^ paths}")
    for e in entries:
        p = guest / e["path"]
        ensure(p.stat().st_size == e["size"] and digest(p) == e["sha256"], f"guest size/SHA {p}")
    print(f"[{channel}/1] guest manifest size/SHA={len(entries)}/{len(paths)} provenance SHA=OK")

    # Check the uncompressed data, including bytecode and symlink targets.
    needles = (b"/work/build/", os.fsencode(sys.argv[2]))
    def check_paths(name, data):
        ensure(all(n not in data for n in needles), f"build path in {name}")
    check_paths(qemu, qemu.read_bytes())
    archive, = (runtime / bundle / "packages").glob("base-*.zip")
    with zipfile.ZipFile(archive) as z:
        members = z.infolist()
        check_paths(archive, z.comment)
        for item in members:
            check_paths(item.filename, item.filename.encode() + item.extra + item.comment)
            check_paths(item.filename, z.read(item))
    print(f"[{channel}/1] build paths (/work/build/ or repo) qemu=0 base=0 "
          f"members={len(members)} pyc={sum(i.filename.endswith('.pyc') for i in members)}")

def scan():
    check_repack()
    raw = sp.check_output(["bash", "-o", "pipefail", "-c",
        "find dist audit -type f -print0 | xargs -0 -r file -N -0 -0 --"])
    fields = raw.removesuffix(b"\0").split(b"\0")
    ensure(len(fields) % 2 == 0, "incomplete file output")
    types = {Path(os.fsdecode(k)): v.decode(errors="replace") for k, v in zip(fields[::2], fields[1::2])}
    ensure(len(types)*2 == len(fields), "duplicate file rows")
    ensure(all("ERROR:" not in v and "cannot open" not in v for v in types.values()), "file read error")
    print(f"[{channel}/1] find | xargs file rc=0 files={len(types)}")
    native, x64 = {}, {}
    objects = archives = members = bitcode = 0
    for p in sorted(types):
        with p.open("rb") as f:
            data = f.read(20)
        if data.startswith(b"\x7fELF"):
            kind, arch = header(data, p)
            if arch == 62:
                ensure(p.is_relative_to(capsule) and "x86-64" in types[p], f"wild x86-64 {p}")
                x64[str(p.relative_to(capsule))] = p
            else:
                ensure(arch == 183 and "ARM aarch64" in types[p], f"{p} machine={arch} {types[p]}")
                native[p] = kind
                objects += kind == 1
        elif data.startswith((b"!<arch>\n", b"!<thin>\n")) or p.suffix == ".a":
            archives += 1
            members += ar_members(p)
        elif data.startswith(b"BC\xc0\xde"):
            # CPython ships an LLVM LTO object. Check its target and exact
            # identity against python.o from the pinned ARM64 install_only tar.
            ensure(p.name == "python.o" and "LLVM IR bitcode" in types[p]
                   and b"aarch64-unknown-linux-gnu" in p.read_bytes()
                   and digest(p) == "0a80b61c8e6c2b98477af1b6e4295f8b25a80d93e152a7c25b6fe754a9596b2f",
                   f"unverified LLVM object {p}")
            bitcode += 1
        else:
            ensure(p.suffix != ".o" and not types[p].startswith("ELF "), f"unknown object {p}")
    for p in [tree/"bin/doubao", qemu, *(base/"bin"/t for t in ("node","rg","python3.14","realpath")),
              *(dlc/t for t in tools)]:
        ensure(p in native and os.access(p, os.X_OK), f"expected executable {p}")
        print(f"[{channel}/1] file {p.name} {types[p].split('version 1')[0]}")
    for p in audit.rglob("*"):
        ensure(p.name != "update" and not (p.parent.name == "scripts" and p.name in
               ("run.cjs","install.cjs","runtime.cjs","update.cjs")), f"upstream updater {p}")
        if p.is_symlink() and not p.is_relative_to(capsule):
            ensure(not p.resolve().is_relative_to(capsule.resolve()), f"capsule exposure {p}")
    m = json.loads((capsule/"CAPSULE_MANIFEST.json").read_text())
    entries = {e["path"]:e for e in m["entries"]}
    ensure(len(entries) == len(m["entries"]) == m["total_encapsulated_x86_64_elfs"]
           and entries.keys() == x64.keys(), f"capsule mismatch {entries.keys() ^ x64.keys()}")
    for name, p in x64.items():
        entry = entries[name]
        ensure(entry["arch"] == "x86_64" and entry["sha256"] == digest(p)
               and entry["size"] == p.stat().st_size, f"capsule SHA/size {p}")
    guests = sorted(p for p in x64.values() if p.is_relative_to(guest))
    ensure(len(guests) == m["guest_elf_count"] and guest/"doubao" in guests, "guest coverage")
    build = json.loads((dist/"BUILD_MANIFEST.json").read_text())
    ensure(m["executor_sha256"] == digest(qemu) == build["qemu"]["sha256"]
           and digest(tree/"bin/doubao") == build["launcher"]["sha256"], "executor or launcher SHA")
    check(1, True, f"ARM64={len(native)} (base={sum(p.is_relative_to(base) for p in native)}, "
          f"DLC={sum(p.is_relative_to(dlc) for p in native)}, ET_REL={objects}) "
          f"ar={archives} ARM64 members={members} LLVM-aarch64={bitcode} outside x86 ELF/o/ar=0/0/0 "
          f"capsule SHA={len(x64)}/{len(entries)} guest={len(guests)} upstream updater=0")
    return types, native, guests

def deps(types, native, guests):
    nt = gt = missing = errors = 0
    for p in sorted(native) + guests:
        if native.get(p) == 1:
            continue
        info = sp.check_output(["readelf","-W","-l","-d",p], text=True)
        if p == qemu:
            check(2, "INTERP" not in info and "(NEEDED)" not in info and "static" in types[p],
                  f"{p} readelf rc=0 {types[p]}")
            continue
        if "DYNAMIC" not in info and "INTERP" not in info:
            continue
        env = os.environ.copy()
        if p in native:
            nt += 1
            if p.is_relative_to(base):
                env["LD_LIBRARY_PATH"] = str((base/"lib").absolute())
            cmd = ["ldd", p]
        else:
            gt += 1
            env["QEMU_LD_PREFIX"] = str(sysroot.absolute())
            libs = ":".join(str(v.absolute()) for v in (p.parent, guest, guest/"sbox"))
            cmd = [qemu, loader, "--library-path", libs, "--list", p]
        out = sp.run(cmd, env=env, capture_output=True, text=True, timeout=30)
        text = out.stdout + out.stderr
        misses = text.count("not found")
        missing += misses
        bad = out.returncode != 0 or misses != 0 or not text.strip()
        errors += bad
        print(f"[{channel}/2] {'ldd' if p in native else 'qemu --list'} {p.name} "
              f"rc={out.returncode} not found={misses}")
        if bad:
            print(text)
    check(2, nt > 0 and gt > 0 and not errors, f"ldd={nt} guest --list={gt} missing={missing} errors={errors}")

crash = re.compile(r"service_unavailable|SIG(?:SEGV|ABRT|ILL)|segmentation fault|illegal instruction|exec format error|"
                   r"ioctl.*(?:errno[ =:]*25|inappropriate ioctl)|uncaught target signal|core dumped", re.I)

def run(label, args, expected=0, contains=(), extra=None, stderr_only=False, timeout=90):
    # Never wait for EOF from a detached service or crashpad-handler.
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        try:
            proc = sp.run(args, stdin=sp.DEVNULL, stdout=stdout, stderr=stderr, timeout=timeout,
                          env=os.environ | (extra or {}), start_new_session=True)
        except (sp.TimeoutExpired, OSError) as exc:
            check(3, False, f"{label} {exc}")
            return
        out, err = (os.pread(f.fileno(), 1<<20, 0).decode(errors="replace") for f in (stdout,stderr))
    output = out + err
    ok = (proc.returncode == expected and not crash.search(output)
          and all(t in (err if stderr_only else output) for t in contains))
    excerpt = output.strip().splitlines()[:1] if ok else [output[:1500]]
    check(3, ok, f"{label} rc={proc.returncode} expected={expected} bytes={len(output.encode())} {excerpt}")
    if label == "doubao --help":
        check(3, len(output.splitlines()) >= 100, f"help lines={len(output.splitlines())} tail={output.splitlines()[-1:]}")
    if label == "rg --version":
        print([s for s in output.splitlines() if "+NEON" in s])

def snapshot(roots):
    paths = {}
    for root in roots:
        ensure(root.is_dir(), f"missing install directory {root}")
        for p in sorted(root.rglob("*")):
            mode = p.lstat().st_mode
            if p.is_symlink():
                value = "link:" + os.readlink(p)
            elif stat.S_ISREG(mode):
                value = digest(p)
            else:
                value = "directory"
            paths[str(p)] = (mode, value)
    print(f"[{channel}/3] install entries={len(paths)} files={sum(stat.S_ISREG(m) for m,_ in paths.values())} "
          f"tree SHA-256={hashlib.sha256(json.dumps(paths, sort_keys=True).encode()).hexdigest()}")
    return paths

def smoke():
    ensure(not any(home.iterdir()), "HOME not clean")
    if channel == "A":
        prefix = home / ".local"
        run("install --add-to-path", ["bash","./dist/install-arm64.sh","--add-to-path"], contains=["Installation complete"])
        ensure(str(prefix/"bin") in (home/".profile").read_text(), "missing .profile PATH")
        roots = [prefix/"bin", prefix/"opt/doubao-cli-arm64"]
    else:
        prefix = home / ".npm-global"
        run("npm install -g --offline", ["npm","install","-g","--offline","--prefix",prefix,
            "./dist/"+stem+".tgz"], timeout=180)
        roots = [prefix, home/".local/share/doubao-cli-arm64/runtime"]
    os.environ["PATH"] = str(prefix/"bin") + ":" + os.environ["PATH"]
    ensure((prefix/"bin/doubao").resolve().is_relative_to(prefix)
           and digest((prefix/"bin/doubao").resolve()) == digest(tree/"bin/doubao"), "installed launcher")
    run("doubao --version", ["doubao","--version"], contains=["doubao 2.40.2"])
    run("doubao --help", ["doubao","--help"], contains=["用法：doubao","--list","提示词","ACP 客户端接入","--service-restart","默认确认"])
    run("doubao --service-status", ["doubao","--service-status"], contains=["服务任务状态"])
    for args in (["auth","status"],["--list","--json"]):
        run("doubao "+" ".join(args), ["doubao",*args], 4, ["login_required"])
    probe = home/"probe"
    probe.mkdir()
    npm = probe/"npm"
    npm.write_text('#!/bin/sh\necho invoked >> "$HOME/alarm"\nexit 99\n')
    npm.chmod(0o755)
    fake = {"PATH":str(probe)+":"+os.environ["PATH"], "npm_execpath":str(npm),
            "DOUBAO_CLI_NPM_INSTALLATION":"/tmp/fake", "DOUBAO_CLI_NPM_PACKAGE":"@bytedance/doubao-cli",
            "DOUBAO_CLI_NPM_NODE":str(npm), "DOUBAO_CLI_NO_UPDATE_CHECK":"0",
            "DOUBAO_CLI_UPDATE_YES":"1", "DOUBAO_CLI_UPDATE_JOB":"fake"}
    before = snapshot(roots)
    for args in ("update", "update --yes", "upgrade", "-C /tmp update",
                 "--internal-update foreground fake 0000", "--internal-update-worker=fake"):
        run("doubao "+args, ["doubao",*args.split()], 2, ["ARM64","已拦截"], fake, stderr_only=True)
    run('doubao -p "update readme" --json', ["doubao","-p","update readme","--json"], 4, ["login_required"], fake)
    after = snapshot(roots)
    changed = [k for k in before.keys() | after.keys() if before.get(k) != after.get(k)]
    alarm = home/"alarm"
    calls = len(alarm.read_text().splitlines()) if alarm.exists() else 0
    check(3, not changed and calls == 0, f"npm calls={calls} changed={len(changed)} {changed[:5]}")
    installed = (roots[1]/"current/runtime" if channel=="A" else next(roots[1].glob("2.40.2-*")))
    ensure(digest(installed/"bin/qemu-x86_64")==digest(qemu), "installed qemu SHA")
    for z in (runtime/bundle/"packages").glob("*.zip"):
        ensure(digest(z) == digest(installed/bundle/"packages"/z.name), f"installed {z}")
    print(f"[{channel}/3] installed qemu + five ZIPs identical to audit tree")
    for tool,args,pattern in (
        ("node", ["-e","console.log(process.arch, process.version)"], "arm64 v22.23.2"),
        ("python3.14", ["-c","import platform, _dbm, _tkinter; print(platform.machine())"], "aarch64"),
        ("rg", ["--version"], "+NEON"), ("realpath", ["--version"], "realpath")):
        run(tool+" "+" ".join(args), [base/"bin"/tool,*args], contains=[pattern],
            extra={"LD_LIBRARY_PATH":str((base/"lib").absolute())})
    for tool,pattern in zip(tools, ("lark-cli version", "mediakit-cli version", "1.0.22", "unknown flag: --version")):
        run(tool+" --version", [dlc/tool, "--version"], 2 if tool=="design-cli" else 0, [pattern],
            {"DOUBAO_ARM64_RUNTIME_ROOT":str(installed)})

def terminal(interactive, interrupt=False):
    args = ["doubao"] if interactive else ["doubao","--list","--json"]
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH",24,80,0,0))
    def control():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)
    try:
        p = sp.Popen(args, stdin=slave, stdout=slave, stderr=slave, preexec_fn=control)
    finally:
        os.close(slave)
    output = bytearray()
    start = time.monotonic()
    def observe(seconds):
        until = time.monotonic() + seconds
        while time.monotonic() < until:
            if select.select([master],[],[],0.1)[0]:
                try:
                    data = os.read(master,65536)
                except OSError as e:
                    if e.errno != errno.EIO:
                        raise
                    break
                if not data:
                    break
                output.extend(data)
            elif p.poll() is not None:
                break
        p.poll()
    try:
        observe(3 if interrupt else 5 if interactive else 60)
        # Cold QEMU startup can exceed 5s. Wait for visible output before
        # signalling the TUI, so a stalled launcher cannot count as a render.
        while interactive and not interrupt and p.poll() is None and not output and time.monotonic() - start < 35:
            observe(1)
        elapsed = time.monotonic() - start
        alive = p.poll() is None
        sent = []
        if interactive and alive:
            for sig in (signal.SIGINT, signal.SIGTERM):
                sent.append(sig.name)
                p.send_signal(sig)
                observe(4)
                if p.poll() is not None:
                    break
        try:
            p.wait(timeout=2)
        except sp.TimeoutExpired:
            p.kill()
            p.wait()
    finally:
        os.close(master)
    text = output.decode(errors="replace")
    if interrupt:
        ok = alive and sent and p.returncode in (0,4,-2,-15,130,143)
    elif interactive:
        ok = ((alive and output and elapsed >= 4.9 and p.returncode in (0,4,-2,-15,130,143))
              or (not alive and p.returncode in (0,4) and re.search("登录|login|豆包", text)))
    else:
        ok = p.returncode == 4 and "login_required" in text
    check(4, ok and not crash.search(text),
          f"PTY 80x24 {' '.join(args)} observe={elapsed:.2f}s alive={alive} signals={sent} "
          f"rc={p.returncode} bytes={len(output)} head={text[:200]!r} tail={text[-90:]!r}")

def verify():
    print(f"[{channel}] uid={os.getuid()} HOME={home} TERM={os.environ['TERM']}")
    home.mkdir(mode=0o700)
    extract()
    # Control: directly executing the packaged x86 loader must fail in execve.
    try:
        sp.run([loader, "--version"], timeout=10)
    except OSError as e:
        ensure(e.errno == errno.ENOEXEC, f"canary: {e}")
        print(f"[{channel}] direct x86-64 loader exec errno={e.errno} (expected ENOEXEC)")
    else:
        raise RuntimeError("kernel binfmt fallback active")
    try:
        inventory = scan()
    except Exception:
        traceback.print_exc()
        check(1, False, "archive audit")
        check(2, False, "no trusted inventory")
    else:
        try:
            deps(*inventory)
        except Exception:
            traceback.print_exc()
            check(2, False, "dependency audit")
    try:
        smoke()
    except Exception:
        traceback.print_exc()
        check(3, False, "installed CLI")
    # A logged-out TUI can exit normally after printing login_required.
    # Exercise signal handling separately while a fresh frontend is alive.
    for interactive, interrupt in ((True, False), (True, True), (False, False)):
        try:
            terminal(interactive, interrupt)
        except Exception:
            traceback.print_exc()
            check(4, False, "PTY")
    return 16 + failed   # distinguish gate bits from setup errors

# Hiding binfmt_misc does not undo an F registration (pinned interpreter).
# Simulate an ARM-only host for the test process tree using libseccomp.
# This is a dependency test, not a security boundary against malicious races.
sec = C.CDLL("libseccomp.so.2")
libc = C.CDLL(None)
sec.seccomp_init.restype = C.c_void_p
execve = sec.seccomp_syscall_resolve_name(b"execve")
execveat = sec.seccomp_syscall_resolve_name(b"execveat")

def install_filter(sock):
    ctx = C.c_void_p(sec.seccomp_init(0x7fff0000))  # SCMP_ACT_ALLOW
    for nr in (execve, execveat):
        ensure(nr >= 0 and sec.seccomp_rule_add(ctx, 0x7fc00000, nr, 0) == 0, "SCMP_ACT_NOTIFY")
    ensure(sec.seccomp_load(ctx) == 0, "seccomp_load")
    fd = sec.seccomp_notify_fd(ctx)
    ensure(fd >= 0, "listener")
    socket.send_fds(sock, [b"F"], [fd])
    sock.close()
    os.close(fd)

def handle_exec(fd, denied, executors):
    # Linux struct seccomp_notif and seccomp_notif_resp, AArch64 LP64.
    notif = C.create_string_buffer(80)
    rc = sec.seccomp_notify_receive(fd, notif)
    if rc in (-errno.EINTR, -errno.ENOENT, -errno.ECANCELED):
        return
    ensure(rc == 0, f"notify_receive {rc}")
    seq, pid, _, nr, _, _, addr = struct.unpack_from("=QIIIIQQ", notif)
    name = "execveat"
    deny = True  # execveat not used by the release. Fail closed on any attempt.
    if nr == execve:
        with open(f"/proc/{pid}/mem", "rb", buffering=0) as f:
            name = os.fsdecode(os.pread(f.fileno(),4096,addr).split(b"\0",1)[0])
        dest = Path(name)
        if name.startswith("/proc/self/"):
            dest = Path(f"/proc/{pid}") / dest.relative_to("/proc/self")
        if not dest.is_absolute():
            dest = Path(f"/proc/{pid}/cwd") / dest
        try:
            with dest.open("rb") as f:
                data = f.read(20)
            deny = data.startswith(b"\x7fELF") and data[18:20] == b">\0"
            if dest.resolve().name.startswith("qemu-x86_64"):
                executors.append(dest.resolve())
        except (FileNotFoundError, NotADirectoryError):
            deny = False  # let the kernel return ENOENT during a PATH search
    if deny:
        denied.append(name)
        print(f"[{channel}] ENOEXEC {name}")
    res = struct.pack("=QqiI", seq, 0, -errno.ENOEXEC if deny else 0, int(not deny))
    rc = sec.seccomp_notify_respond(fd, res)
    ensure(rc in (0,-errno.ENOENT), f"notify_respond {rc}")

def reap():
    # PR_SET_CHILD_SUBREAPER also catches setsid + double fork. Only signal
    # our own direct children, then reap their descendants as they reparent.
    start = time.monotonic()
    signalled = set()
    while time.monotonic() - start < 12:
        try:
            while os.waitpid(-1,os.WNOHANG)[0]:
                pass
        except ChildProcessError:
            print(f"[{channel}] cleanup signalled={len(signalled)} children remaining=0")
            return
        for path in Path("/proc").glob("[0-9]*/stat"):
            try:
                info = path.read_bytes().rsplit(b") ",1)[1].split()
                if int(info[1]) != os.getpid():
                    continue
                pid = int(path.parent.name)
                if pid not in signalled:
                    print(f"[{channel}] cleanup pid={pid} cmd={(path.parent/'cmdline').read_bytes()[:350]!r}")
                    signalled.add(pid)
                    os.kill(pid,signal.SIGTERM)
                elif time.monotonic() - start > 2:
                    os.kill(pid,signal.SIGKILL)
            except (ProcessLookupError,FileNotFoundError,PermissionError):
                continue
        time.sleep(0.05)
    raise RuntimeError("child cleanup timeout")

def supervise():
    for name in ("/lib/x86_64-linux-gnu","/usr/lib/x86_64-linux-gnu","/lib64","/proc/sys/fs/binfmt_misc"):
        path = Path(name)
        ensure(not path.exists() or not any(path.iterdir()), f"host leak {path}")
        print(f"[{channel}] masked/absent {path}")
    ensure(libc.prctl(36,1,0,0,0) == 0, "subreaper unavailable")
    ensure(sec.seccomp_api_get() >= 5, "need user notification support")
    a,b = socket.socketpair()
    pid = os.fork()
    if pid == 0:
        a.close()
        user = pwd.getpwnam("nobody")
        os.setgroups([])
        os.setgid(user.pw_gid)
        os.setuid(user.pw_uid)
        ensure(os.getuid()!=0, "still root")
        os.environ.update(HOME=str(home), USER=user.pw_name, LOGNAME=user.pw_name)
        install_filter(b)
        return verify()
    def stop(*_):
        raise InterruptedError("interrupted")
    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, stop)
    denied, executors = [], []
    try:
        b.close()
        a.settimeout(10)
        fd, = socket.recv_fds(a,1,1)[1]
        a.close()
        limit = time.monotonic() + 1200
        while True:
            done, status = os.waitpid(pid, os.WNOHANG)
            if done:
                break
            ensure(time.monotonic() < limit, "channel timeout")
            if select.select([fd],[],[],0.1)[0]:
                handle_exec(fd, denied, executors)
        rc = os.waitstatus_to_exitcode(status)
        print(f"[{channel}] blocked execs={denied} qemu execs={len(executors)} paths={sorted(set(executors))}")
        ensure(denied == [str(loader)] and executors and all(p.is_relative_to(home) or
               p == qemu.resolve() for p in executors), "implicit translation or isolation failure")
        ensure(16 <= rc <= 31, f"test process rc={rc}")
        return rc
    finally:
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
            signal.signal(sig, signal.SIG_IGN)
        reap()

sys.exit(supervise())
PY
    supervisor=$!
    rc=0
    wait "$supervisor" || rc=$?
    supervisor=
    if (( rc >= 16 && rc <= 31 )); then
        failures=$((failures | (rc - 16)))
        echo "[$channel] failed gate bitmask=$((rc-16))"
    else
        echo "[$channel] FAIL isolation / harness rc=$rc"
        failures=15
    fi
done
for n in 1 2 3 4; do
    if (( (failures & (1 << (n-1))) == 0 )); then result[n]=PASS; fi
done
summary
