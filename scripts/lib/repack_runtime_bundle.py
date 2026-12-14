#!/usr/bin/env python3
"""
Repack task-mode-resource/runtime-bundle for Linux ARM64:
1. Replace all 12 ELF binaries/shared libs + 2 .a static libs + python.o inside
   base-<md5>.zip with 100% native ARM aarch64 builds (Node v22.23.2, ripgrep
   15.2.0, CPython 3.14.7+20260901 + Tcl/Tk/Itcl/Thread, realpath), preserving
   all symlinks and Unix permissions.
2. Wrap all 4 static Go x86-64 DLC binaries in dlc-<md5>.zip into single-file
   native ARM aarch64 PIE ELF capsules (XOR 0xA5 masked payload + 32-byte
   DBARM64C footer).
3. Update runtime-bundle/manifest.json (keeping "platform": "linux-x64") and
   dynamically patch old_base_md5 -> new_base_md5 inside guest/doubao.
"""

import argparse
import hashlib
import json
import os
import shutil
import stat
import struct
import subprocess
import tarfile
import urllib.request
import zipfile

NODE_VER = "22.23.2"
NODE_FILE = f"node-v{NODE_VER}-linux-arm64.tar.xz"
NODE_URL = f"https://nodejs.org/dist/v{NODE_VER}/{NODE_FILE}"
NODE_SHA256 = "fff4078c5def658577f92c88db7db3bc0072924bfb93fe52c1e744a54e94abb8"

RG_VER = "15.2.0"
RG_FILE = f"ripgrep-{RG_VER}-aarch64-unknown-linux-gnu.tar.gz"
RG_URL = f"https://github.com/BurntSushi/ripgrep/releases/download/{RG_VER}/{RG_FILE}"
RG_SHA256 = "a740b91c82eaf9914cfedd353572f2791cbe0162c84101ee0951058f4dcbc90d"

PY_FILE = "cpython-3.14.7+20260901-aarch64-unknown-linux-gnu-install_only.tar.gz"
PY_URL = "https://github.com/astral-sh/python-build-standalone/releases/download/20260901/cpython-3.14.7%2B20260901-aarch64-unknown-linux-gnu-install_only.tar.gz"
PY_SHA256 = "30f1cc489be654477d895b441e196bb080738bf0456da82080ad4ab66a22d80f"

CAPSULE_MAGIC = b"DBARM64C"
XOR_TABLE = bytes(i ^ 0xA5 for i in range(256))

JS_TIMEOUT_PATCHES = [
    (
        "resources/js_app/entry-cli-chat/main.js",
        [
            ("t.getDeviceInfo(),2e3)", "t.getDeviceInfo(),15e3)"),
            ("waitReady:()=>n(v,r.signal,32e3)", "waitReady:()=>n(v,r.signal,96e3)"),
            (
                "d=!1,u=!1,h=!1,_=!1,f=Date.now(),p=()=>void 0",
                "d=!1,u=!1,h=!1,_=!1,f=performance.now(),p=()=>void 0",
            ),
            (
                'if((f=Date.now(),_=!0,!h)&&"busy"!==a.reason)',
                'if((f=performance.now(),_=!0,!h)&&"busy"!==a.reason)',
            ),
            (
                'if(u&&Date.now()-f>=1e4)return void w(Error("dispatch_owner_timeout"))',
                'if(u&&performance.now()-f>=12e4)return void w(Error("dispatch_owner_timeout"))',
            ),
            (
                "ownerId:c,sequence:l++})),new AbortController().signal,1e3)",
                "ownerId:c,sequence:l++})),new AbortController().signal,15e3)",
            ),
            (
                'url:"/alice/dispatch/setting/user",method:e,params:this.options.commonParams(),data:t,signal:s.signal}),this.options.signal,5e3)',
                'url:"/alice/dispatch/setting/user",method:e,params:this.options.commonParams(),data:t,signal:s.signal}),this.options.signal,3e4)',
            ),
            (
                'u=await m({signal:R.signal,onProgress:({stage:e})=>{let t="local_runtime"===e?"Starting background services...":"chat_rpc"===e?"Waiting for Dispatch chat...":"Connecting Dispatch...";t!==h&&(h=t,r.emit(`${t}\n`,"stderr").catch(()=>void 0))},onFailure:()=>{r.emit("background_unavailable: Dispatch 与后台的连接已断开，请检查 CLI 日志。\\n","stderr").catch(()=>void 0),D(1).catch(()=>void 0)}})',
                'let _rc=null,_go=()=>{if(_rc||g||R.signal.aborted)return;let a={};_rc=a;(async()=>{try{for(let e=1;!g&&!R.signal.aborted;e++){J("reconnecting",{attempt:e});await Promise.allSettled([u?.dispose(),M.setEnabled(!1)]);u=void 0;if(g||R.signal.aborted)return;await new Promise(t=>{let r=setTimeout(t,Math.min(3e4,3e3*e));R.signal.addEventListener("abort",()=>{clearTimeout(r),t()},{once:!0})});if(g||R.signal.aborted)return;try{d=void 0;await M.setEnabled(!0);if(g||R.signal.aborted)return;if(!M.getState().ready)throw d??Error("dispatch_chat_start_failed");u=await m({signal:R.signal,onProgress:()=>{},onFailure:()=>{_go()}});await u.waitReady();if(g||R.signal.aborted)return;if(_rc===a)_rc=null;J("reconnected",{attempt:e});return}catch(t){if(g||R.signal.aborted)return;let r=(0,o.D9)(t)??i(t);if(["login_required","permission_denied","remote_control_disabled"].includes(r)){J("reconnect_fatal",{attempt:e,reason:r});D(1).catch(()=>void 0);return}J("reconnect_failed",{attempt:e,reason:r})}}}finally{if(_rc===a)_rc=null}})().catch(()=>void 0)};u=await m({signal:R.signal,onProgress:({stage:e})=>{let t="local_runtime"===e?"Starting background services...":"chat_rpc"===e?"Waiting for Dispatch chat...":"Connecting Dispatch...";t!==h&&(h=t,r.emit(`${t}\n`,"stderr").catch(()=>void 0))},onFailure:()=>{_go()}})',
            ),
        ],
    ),
    (
        "resources/js_app/entry-cli-router/main.js",
        [
            ("t.getDeviceInfo(),2e3)", "t.getDeviceInfo(),15e3)"),
        ],
    ),
    (
        "resources/js_app/entry-moa/main.js",
        [
            ("function a(e,t,r=3e4)", "function a(e,t,r=9e4)"),
            ('setTimeout(()=>void p("expired"),1e4)', 'setTimeout(()=>void p("expired"),12e4)'),
            (
                "i.broadcast(l,t,r)),new AbortController().signal,1e3)",
                "i.broadcast(l,t,r)),new AbortController().signal,15e3)",
            ),
            (
                "let i=Date.now()+3e4;for(;!e.aborted&&Date.now()<i;)",
                "let i=performance.now()+9e4;for(;!e.aborted&&performance.now()<i;)",
            ),
            (
                'l=(i=Date.now()+3e4,s=(e,t)=>new n(`${"chat_rpc"===e?"chat_ready":e}_${t?"timeout":"failed"}`),{report:r,async run(e,l){if(t.aborted)throw Error("dispatch_start_cancelled");r({stage:e});let c=i-Date.now();',
                'l=(i=performance.now()+9e4,s=(e,t)=>new n(`${"chat_rpc"===e?"chat_ready":e}_${t?"timeout":"failed"}`),{report:r,async run(e,l){if(t.aborted)throw Error("dispatch_start_cancelled");r({stage:e});let c=i-performance.now();',
            ),
        ],
    ),
]


def patch_js_app_timeouts(guest_dir: str) -> list[dict]:
    """
    Relax hardcoded x64-native cold-start JS timeouts under QEMU user-mode translation.
    Asserts exact 1x matches for version 2.40.2; warns and skips unmatched patterns on
    other upstream versions so parameterized build-arm64.sh [version] remains resilient.
    """
    guest_manifest_path = os.path.join(guest_dir, "manifest.json")
    guest_version = ""
    if os.path.isfile(guest_manifest_path):
        with open(guest_manifest_path, "r", encoding="utf-8") as f:
            guest_version = str(json.load(f).get("version", ""))
    strict = (guest_version == "2.40.2")

    results = []
    for rel_path, replacements in JS_TIMEOUT_PATCHES:
        full_path = os.path.join(guest_dir, rel_path)
        if not os.path.isfile(full_path):
            msg = f"JS app file not found for timeout patch: {rel_path}"
            if strict:
                raise RuntimeError(msg)
            print(f"[js-patch] WARNING: {msg} (version {guest_version or 'unknown'}); skipping")
            results.append({"path": rel_path, "status": "missing_file", "applied": []})
            continue

        old_sha256 = sha256_file(full_path)
        with open(full_path, "r", encoding="utf-8") as f:
            content = f.read()

        applied = []
        skipped = []
        for old_s, new_s in replacements:
            count = content.count(old_s)
            if count == 1:
                content = content.replace(old_s, new_s, 1)
                applied.append({"from": old_s, "to": new_s})
            else:
                msg = (
                    f"{rel_path} (version {guest_version or 'unknown'}): "
                    f"expected 1 occurrence of {old_s!r}, found {count}"
                )
                if strict:
                    raise RuntimeError(msg)
                print(f"[js-patch] WARNING: {msg}; skipping")
                skipped.append({"from": old_s, "to": new_s, "count": count})

        if applied:
            with open(full_path, "w", encoding="utf-8", newline="") as f:
                f.write(content)
            print(f"[js-patch] Patched {rel_path} ({len(applied)} replacement(s))")

        new_sha256 = sha256_file(full_path)
        entry = {
            "path": rel_path,
            "old_sha256": old_sha256,
            "new_sha256": new_sha256,
            "applied": applied,
        }
        if skipped:
            entry["skipped"] = skipped
        results.append(entry)

    return results


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def md5_file(path: str) -> str:
    h = hashlib.md5()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_cached_download(cache_dir: str, filename: str, url: str, expected_sha256: str) -> str:
    os.makedirs(cache_dir, exist_ok=True)
    dst = os.path.join(cache_dir, filename)
    if os.path.isfile(dst) and sha256_file(dst) == expected_sha256:
        print(f"[deps] Using cached {dst}")
        return dst
    print(f"[deps] Downloading {url} ...")
    part = f"{dst}.part.{os.getpid()}"
    subprocess.run(
        ["curl", "-fL", "--retry", "3", "--retry-delay", "2", "-o", part, url],
        check=True,
    )
    actual = sha256_file(part)
    if actual != expected_sha256:
        os.unlink(part)
        raise RuntimeError(f"SHA-256 mismatch for {filename}: expected {expected_sha256}, got {actual}")
    os.replace(part, dst)
    return dst


def obtain_arm64_realpath(cache_dir: str, work_dir: str, fallback_c: str, repo_root: str) -> tuple[str, str]:
    """Obtain native ARM64 realpath from coreutils:arm64 .deb, or compile fallback C source."""
    os.makedirs(cache_dir, exist_ok=True)
    deb_path = None
    for name in sorted(os.listdir(cache_dir)):
        if name.startswith("coreutils_") and name.endswith("_arm64.deb"):
            cand = os.path.join(cache_dir, name)
            r = subprocess.run(["dpkg-deb", "--info", cand], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if r.returncode == 0:
                deb_path = cand
                break

    if deb_path is None:
        dl_dir = os.path.join(work_dir, "dl-coreutils")
        os.makedirs(dl_dir, exist_ok=True)
        r = subprocess.run(["apt-get", "download", "coreutils:arm64"], cwd=dl_dir, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if r.returncode == 0:
            debs = [f for f in os.listdir(dl_dir) if f.endswith(".deb")]
            if debs:
                dst = os.path.join(cache_dir, debs[0])
                os.replace(os.path.join(dl_dir, debs[0]), dst)
                deb_path = dst

    if deb_path is not None:
        ext_dir = os.path.join(work_dir, "coreutils-ext")
        shutil.rmtree(ext_dir, ignore_errors=True)
        os.makedirs(ext_dir, exist_ok=True)
        subprocess.run(["dpkg-deb", "-x", deb_path, ext_dir], check=True)
        for rel in ("usr/bin/realpath", "bin/realpath"):
            cand = os.path.join(ext_dir, rel)
            if os.path.isfile(cand) and not os.path.islink(cand):
                print(f"[deps] Extracted native ARM64 realpath from {os.path.basename(deb_path)}")
                return cand, f"deb:{os.path.basename(deb_path)}:{sha256_file(deb_path)}"

    out_bin = os.path.join(work_dir, "realpath-fallback")
    print(f"[deps] Compiling native ARM64 realpath fallback from {fallback_c}")
    work_run = os.path.dirname(os.path.abspath(work_dir))
    subprocess.run(
        [
            "gcc", "-O2", "-Wall", "-Wextra", "-s",
            f"-ffile-prefix-map={repo_root}=/src",
            f"-ffile-prefix-map={work_run}=/build",
            fallback_c, "-o", out_bin,
        ],
        check=True,
    )
    return out_bin, f"compiled:{os.path.basename(fallback_c)}"


def extract_zip_preserving(zip_path: str, dst_dir: str) -> None:
    """Extract ZIP while faithfully restoring Unix symlinks (0120777) and permission bits."""
    os.makedirs(dst_dir, exist_ok=True)
    with zipfile.ZipFile(zip_path, "r") as z:
        for info in z.infolist():
            name = info.filename
            if name.startswith("/") or ".." in name.split("/"):
                raise RuntimeError(f"Unsafe ZIP member path: {name}")
            out_path = os.path.join(dst_dir, name)
            mode = (info.external_attr >> 16) & 0o177777

            if stat.S_ISLNK(mode):
                target = z.read(info).decode("utf-8")
                os.makedirs(os.path.dirname(out_path), exist_ok=True)
                if os.path.lexists(out_path):
                    os.unlink(out_path)
                os.symlink(target, out_path)
            elif info.is_dir() or name.endswith("/"):
                os.makedirs(out_path, exist_ok=True)
            else:
                os.makedirs(os.path.dirname(out_path), exist_ok=True)
                if os.path.lexists(out_path):
                    os.unlink(out_path)
                with z.open(info, "r") as src, open(out_path, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                perm = mode & 0o7777
                os.chmod(out_path, perm if perm else 0o644)


def create_zip_preserving(src_dir: str, zip_path: str) -> None:
    """Create deterministic ZIP preserving Unix symlinks and executable permissions."""
    part = f"{zip_path}.part.{os.getpid()}"
    fixed_dt = (2026, 1, 1, 0, 0, 0)
    with zipfile.ZipFile(part, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as z:
        for root, dirs, files in os.walk(src_dir, followlinks=False):
            dirs.sort()
            files.sort()
            rel_root = os.path.relpath(root, src_dir)
            if rel_root != ".":
                zi = zipfile.ZipInfo(rel_root.replace(os.sep, "/") + "/", date_time=fixed_dt)
                zi.create_system = 3
                st = os.lstat(root)
                zi.external_attr = ((stat.S_IFDIR | (st.st_mode & 0o7777)) << 16) | 0x10
                z.writestr(zi, b"", compress_type=zipfile.ZIP_STORED)

            # Note: directory symlinks appear in `dirs` when followlinks=False
            real_dirs = []
            for d in dirs:
                full = os.path.join(root, d)
                rel = os.path.relpath(full, src_dir).replace(os.sep, "/")
                st = os.lstat(full)
                if stat.S_ISLNK(st.st_mode):
                    zi = zipfile.ZipInfo(rel, date_time=fixed_dt)
                    zi.create_system = 3
                    zi.external_attr = (stat.S_IFLNK | 0o777) << 16
                    z.writestr(zi, os.readlink(full).encode("utf-8"), compress_type=zipfile.ZIP_STORED)
                else:
                    real_dirs.append(d)
            dirs[:] = real_dirs

            for f in files:
                full = os.path.join(root, f)
                rel = os.path.relpath(full, src_dir).replace(os.sep, "/")
                st = os.lstat(full)
                if stat.S_ISLNK(st.st_mode):
                    zi = zipfile.ZipInfo(rel, date_time=fixed_dt)
                    zi.create_system = 3
                    zi.external_attr = (stat.S_IFLNK | 0o777) << 16
                    z.writestr(zi, os.readlink(full).encode("utf-8"), compress_type=zipfile.ZIP_STORED)
                else:
                    zi = zipfile.ZipInfo(rel, date_time=fixed_dt)
                    zi.create_system = 3
                    zi.external_attr = (stat.S_IFREG | (st.st_mode & 0o7777)) << 16
                    with open(full, "rb") as fp:
                        z.writestr(zi, fp.read(), compress_type=zipfile.ZIP_DEFLATED)
    os.replace(part, zip_path)


def copy_tree_preserving(src_dir: str, dst_dir: str) -> None:
    os.makedirs(dst_dir, exist_ok=True)
    for entry in os.listdir(src_dir):
        s = os.path.join(src_dir, entry)
        d = os.path.join(dst_dir, entry)
        if os.path.islink(s):
            if os.path.lexists(d):
                if os.path.isdir(d) and not os.path.islink(d):
                    shutil.rmtree(d)
                else:
                    os.unlink(d)
            os.symlink(os.readlink(s), d)
        elif os.path.isdir(s):
            copy_tree_preserving(s, d)
        else:
            if os.path.lexists(d):
                os.unlink(d)
            shutil.copy2(s, d)


def verify_no_x86_in_tree(root_dir: str) -> list[str]:
    """Scan every file for x86-64 ELF or x86-64 .o inside .a archives."""
    offenders = []
    for r, _, files in os.walk(root_dir, followlinks=False):
        for f in files:
            p = os.path.join(r, f)
            if os.path.islink(p):
                continue
            try:
                with open(p, "rb") as fp:
                    head = fp.read(20)
            except OSError:
                continue
            if len(head) >= 20 and head[:4] == b"\x7fELF":
                e_machine = struct.unpack("<H", head[18:20])[0]
                if e_machine == 62:  # EM_X86_64
                    offenders.append(f"ELF x86-64: {os.path.relpath(p, root_dir)}")
            elif head.startswith(b"!<arch>\n"):
                # Inspect ar members for ELF x86-64
                with open(p, "rb") as fp:
                    data = fp.read()
                pos = 8
                while pos + 60 <= len(data):
                    hdr = data[pos:pos + 60]
                    size_str = hdr[48:58].decode("ascii", errors="ignore").strip()
                    if not size_str.isdigit():
                        break
                    msize = int(size_str)
                    mstart = pos + 60
                    mdata = data[mstart:mstart + 20]
                    if len(mdata) >= 20 and mdata[:4] == b"\x7fELF":
                        e_machine = struct.unpack("<H", mdata[18:20])[0]
                        if e_machine == 62:
                            offenders.append(f"AR x86-64 member: {os.path.relpath(p, root_dir)}")
                            break
                    pos = mstart + msize + (msize & 1)
    return offenders


def verify_no_build_paths_in_tree(root_dir: str, repo_root: str) -> list[str]:
    """Scan all regular files under root_dir to ensure no local build/repo paths leaked."""
    needles = [b"/work/build/"]
    repo_bytes = os.path.abspath(repo_root).encode("utf-8")
    if repo_bytes:
        needles.append(repo_bytes)
    offenders = []
    for r, dirs, files in os.walk(root_dir, followlinks=False):
        dirs.sort()
        files.sort()
        for f in files:
            p = os.path.join(r, f)
            if os.path.islink(p) or not os.path.isfile(p):
                continue
            try:
                with open(p, "rb") as fp:
                    data = fp.read()
            except OSError:
                continue
            for needle in needles:
                if needle in data:
                    offenders.append(f"{os.path.relpath(p, root_dir)} (matched {needle.decode('utf-8', errors='replace')})")
                    break
    return offenders


def fnv1a_64(data: bytes) -> int:
    h = 14695981039346656037
    mask = 0xFFFFFFFFFFFFFFFF
    for b in data:
        h ^= b
        h = (h * 1099511628211) & mask
    return h


def build_capsule(stub_bytes: bytes, payload_bytes: bytes) -> bytes:
    masked = payload_bytes.translate(XOR_TABLE)
    digest = fnv1a_64(payload_bytes)
    footer = struct.pack("<8sQQQ", CAPSULE_MAGIC, len(stub_bytes), len(payload_bytes), digest)
    return stub_bytes + masked + footer


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo-root", default=os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..")))
    ap.add_argument("--guest-dir", required=True)
    ap.add_argument("--deps-cache", required=True)
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--capsule-stub", required=True)
    ap.add_argument("--realpath-src", required=True)
    ap.add_argument("--report-json", required=True)
    args = ap.parse_args()

    repo_root = os.path.abspath(args.repo_root)
    bundle_dir = os.path.join(args.guest_dir, "task-mode-resource", "runtime-bundle")
    manifest_path = os.path.join(bundle_dir, "manifest.json")
    with open(manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)

    base_cache = os.path.join(args.deps_cache, "base-arm64")
    node_tar = ensure_cached_download(base_cache, NODE_FILE, NODE_URL, NODE_SHA256)
    rg_tar = ensure_cached_download(base_cache, RG_FILE, RG_URL, RG_SHA256)
    py_tar = ensure_cached_download(base_cache, PY_FILE, PY_URL, PY_SHA256)
    realpath_bin, realpath_origin = obtain_arm64_realpath(base_cache, args.work_dir, args.realpath_src, repo_root)

    # 1. Repack base-*.zip
    old_base_md5 = manifest["base"]["checksum"]
    old_base_rel = manifest["base"]["local_path"]
    old_base_zip = os.path.join(bundle_dir, old_base_rel)
    if not os.path.isfile(old_base_zip):
        raise RuntimeError(f"Missing base zip: {old_base_zip}")

    base_dir = os.path.join(args.work_dir, "base-tree")
    shutil.rmtree(base_dir, ignore_errors=True)
    print(f"[base] Extracting {old_base_rel} (preserving symlinks & permissions)...")
    extract_zip_preserving(old_base_zip, base_dir)

    # Extract ARM64 Node bin/node
    node_ext = os.path.join(args.work_dir, "node-arm64")
    shutil.rmtree(node_ext, ignore_errors=True)
    os.makedirs(node_ext, exist_ok=True)
    with tarfile.open(node_tar, "r:xz") as tf:
        member_name = f"node-v{NODE_VER}-linux-arm64/bin/node"
        with tf.extractfile(member_name) as src, open(os.path.join(base_dir, "bin", "node"), "wb") as dst:
            shutil.copyfileobj(src, dst)
    os.chmod(os.path.join(base_dir, "bin", "node"), 0o755)

    # Extract ARM64 ripgrep
    with tarfile.open(rg_tar, "r:gz") as tf:
        member_name = f"ripgrep-{RG_VER}-aarch64-unknown-linux-gnu/rg"
        with tf.extractfile(member_name) as src, open(os.path.join(base_dir, "bin", "rg"), "wb") as dst:
            shutil.copyfileobj(src, dst)
    os.chmod(os.path.join(base_dir, "bin", "rg"), 0o755)

    # Replace bin/realpath
    shutil.copy2(realpath_bin, os.path.join(base_dir, "bin", "realpath"))
    os.chmod(os.path.join(base_dir, "bin", "realpath"), 0o755)

    # Replace Python + Tcl/Tk/Itcl/Thread completely
    py_ext = os.path.join(args.work_dir, "python-arm64")
    shutil.rmtree(py_ext, ignore_errors=True)
    os.makedirs(py_ext, exist_ok=True)
    print("[base] Extracting standalone ARM64 CPython 3.14.7 + Tcl/Tk...")
    with tarfile.open(py_tar, "r:gz") as tf:
        tf.extractall(py_ext, filter="tar")
    py_root = os.path.join(py_ext, "python")

    old_py_bins = [
        "idle3", "idle3.14", "pip", "pip3", "pip3.14",
        "pydoc3", "pydoc3.14", "python", "python3",
        "python3-config", "python3.14", "python3.14-config",
    ]
    for b in old_py_bins:
        p = os.path.join(base_dir, "bin", b)
        if os.path.lexists(p):
            os.unlink(p)

    old_py_libs = [
        "itcl4.3.8", "libpython3.14.so", "libpython3.14.so.1.0",
        "libpython3.so", "libtcl9.0.so", "libtcl9tk9.0.so",
        "pkgconfig", "python3.14", "tcl9", "tcl9.0",
        "thread3.0.6", "tk9.0",
    ]
    for entry in old_py_libs:
        p = os.path.join(base_dir, "lib", entry)
        if os.path.islink(p) or os.path.isfile(p):
            os.unlink(p)
        elif os.path.isdir(p):
            shutil.rmtree(p)

    copy_tree_preserving(os.path.join(py_root, "bin"), os.path.join(base_dir, "bin"))
    copy_tree_preserving(os.path.join(py_root, "lib"), os.path.join(base_dir, "lib"))

    # Verify zero x86-64 binaries/objects remain in base_dir
    offenders = verify_no_x86_in_tree(base_dir)
    if offenders:
        raise RuntimeError(f"Found residual x86-64 binaries in repacked base: {offenders}")

    # Native smoke tests of repacked base tools right here on ARM64 host
    print("[base] Smoke-testing native ARM64 node, python3.14 (_dbm, _tkinter), rg, realpath...")
    env = os.environ.copy()
    env["LD_LIBRARY_PATH"] = os.path.join(base_dir, "lib")
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    subprocess.run([os.path.join(base_dir, "bin", "node"), "--version"], check=True, env=env)
    subprocess.run([os.path.join(base_dir, "bin", "rg"), "--version"], check=True, env=env)
    subprocess.run([os.path.join(base_dir, "bin", "realpath"), "/tmp"], check=True, env=env)
    subprocess.run(
        [os.path.join(base_dir, "bin", "python3.14"), "-B", "-c", "import _dbm, _tkinter, platform; print(platform.machine(), 'OK')"],
        check=True,
        env=env,
    )

    # Verify zero local build or repository paths leaked into base_dir before zipping
    leaked_paths = verify_no_build_paths_in_tree(base_dir, repo_root)
    if leaked_paths:
        raise RuntimeError(f"Found local build/repo path(s) leaked in base-tree: {leaked_paths[:10]}")

    tmp_base_zip = os.path.join(args.work_dir, "base-repacked.zip")
    print("[base] Repacking native ARM64 base zip...")
    create_zip_preserving(base_dir, tmp_base_zip)
    new_base_md5 = md5_file(tmp_base_zip)
    new_base_rel = f"packages/base-{new_base_md5}.zip"
    new_base_zip = os.path.join(bundle_dir, new_base_rel)
    shutil.move(tmp_base_zip, new_base_zip)
    if os.path.abspath(old_base_zip) != os.path.abspath(new_base_zip) and os.path.exists(old_base_zip):
        os.unlink(old_base_zip)

    manifest["base"]["checksum"] = new_base_md5
    manifest["base"]["local_path"] = new_base_rel

    # Patch old_base_md5 -> new_base_md5 dynamically inside guest/doubao
    doubao_bin = os.path.join(args.guest_dir, "doubao")
    with open(doubao_bin, "rb") as f:
        doubao_bytes = f.read()
    old_b = old_base_md5.encode("ascii")
    new_b = new_base_md5.encode("ascii")
    assert len(old_b) == 32 and len(new_b) == 32
    occurrences = doubao_bytes.count(old_b)
    if occurrences == 0:
        raise RuntimeError(f"Could not find old base MD5 ({old_base_md5}) in guest/doubao")
    patched_doubao = doubao_bytes.replace(old_b, new_b)
    assert len(patched_doubao) == len(doubao_bytes)
    with open(doubao_bin, "wb") as f:
        f.write(patched_doubao)
    os.chmod(doubao_bin, 0o755)
    print(f"[base] Patched base MD5 in guest/doubao ({occurrences} occurrence(s)): {old_base_md5} -> {new_base_md5}")

    # 2. Wrap all 4 DLCs in native ARM64 ELF capsules
    with open(args.capsule_stub, "rb") as f:
        stub_bytes = f.read()

    dlc_report = []
    for res in manifest.get("resources", []):
        old_dlc_md5 = res["checksum"]
        old_dlc_rel = res["local_path"]
        old_dlc_zip = os.path.join(bundle_dir, old_dlc_rel)
        if not os.path.isfile(old_dlc_zip):
            raise RuntimeError(f"Missing DLC zip: {old_dlc_zip}")

        with zipfile.ZipFile(old_dlc_zip, "r") as z:
            members = [i for i in z.infolist() if not i.is_dir()]
            if len(members) != 1:
                raise RuntimeError(f"Expected 1 file in {old_dlc_rel}, found {len(members)}")
            member = members[0]
            payload_bytes = z.read(member)

        capsule_bytes = build_capsule(stub_bytes, payload_bytes)

        tmp_dlc_zip = os.path.join(args.work_dir, f"dlc-{res['name']}.zip")
        fixed_dt = (2026, 1, 1, 0, 0, 0)
        with zipfile.ZipFile(tmp_dlc_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as z:
            zi = zipfile.ZipInfo(member.filename, date_time=fixed_dt)
            zi.create_system = 3
            zi.external_attr = (stat.S_IFREG | 0o755) << 16
            z.writestr(zi, capsule_bytes, compress_type=zipfile.ZIP_DEFLATED)

        new_dlc_md5 = md5_file(tmp_dlc_zip)
        new_dlc_rel = f"packages/dlc-{new_dlc_md5}.zip"
        new_dlc_zip = os.path.join(bundle_dir, new_dlc_rel)
        shutil.move(tmp_dlc_zip, new_dlc_zip)
        if os.path.abspath(old_dlc_zip) != os.path.abspath(new_dlc_zip) and os.path.exists(old_dlc_zip):
            os.unlink(old_dlc_zip)

        res["checksum"] = new_dlc_md5
        res["local_path"] = new_dlc_rel
        dlc_report.append({
            "name": res["name"],
            "binary": member.filename,
            "old_md5": old_dlc_md5,
            "new_md5": new_dlc_md5,
            "capsule_size": len(capsule_bytes),
            "capsule_sha256": hashlib.sha256(capsule_bytes).hexdigest(),
        })
        print(f"[dlc] Encapsulated {member.filename} ({res['name']}): {old_dlc_md5} -> {new_dlc_md5}")

    # Keep platform == "linux-x64" for guest matching
    with open(manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")

    # 3. Relax cold-start JS timeouts for QEMU user-mode translation
    js_patches_report = patch_js_app_timeouts(args.guest_dir)

    report = {
        "base": {
            "old_md5": old_base_md5,
            "new_md5": new_base_md5,
            "doubao_md5_patches": occurrences,
            "native_replacements": {
                "node": {"version": NODE_VER, "archive": NODE_FILE, "sha256": NODE_SHA256},
                "ripgrep": {"version": RG_VER, "archive": RG_FILE, "sha256": RG_SHA256},
                "python": {"archive": PY_FILE, "sha256": PY_SHA256},
                "realpath": {"origin": realpath_origin},
            },
        },
        "dlcs": dlc_report,
        "js_timeout_patches": js_patches_report,
    }
    with open(args.report_json, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)
        f.write("\n")
    print("[repack] Completed runtime-bundle native repack and DLC encapsulation.")


if __name__ == "__main__":
    main()
