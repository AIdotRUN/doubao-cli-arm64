#!/usr/bin/env python3
"""
Audit assembled ARM64 runtime tree, generate CAPSULE_MANIFEST.json,
package portable tar.gz + offline npm .tgz + install-arm64.sh +
BUILD_MANIFEST.json + SHA256SUMS into dist/.
"""

import argparse
import hashlib
import json
import os
import shutil
import struct
import subprocess
import tarfile
import time


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def detect_elf_machine(path: str):
    """Return (e_machine, is_dynamic) if path is an ELF file, else None."""
    if os.path.islink(path) or not os.path.isfile(path):
        return None
    try:
        with open(path, "rb") as f:
            head = f.read(20)
    except OSError:
        return None
    if len(head) < 20 or head[:4] != b"\x7fELF":
        return None
    e_machine = struct.unpack("<H", head[18:20])[0]
    return e_machine


def verify_guest_elFs_via_qemu(runtime_dir: str) -> list[dict]:
    """
    Enumerate every x86-64 ELF inside runtime/x86_64-capsule/guest/ and verify
    0 missing dynamic libraries using the bundled static qemu-x86_64 + sysroot loader.
    """
    qemu_bin = os.path.join(runtime_dir, "bin", "qemu-x86_64")
    sysroot_dir = os.path.join(runtime_dir, "x86_64-capsule", "sysroot")
    loader = os.path.join(sysroot_dir, "lib64", "ld-linux-x86-64.so.2")
    guest_dir = os.path.join(runtime_dir, "x86_64-capsule", "guest")

    env = os.environ.copy()
    env["QEMU_LD_PREFIX"] = sysroot_dir

    capsule_entries = []
    for root, dirs, files in os.walk(guest_dir, followlinks=False):
        dirs.sort()
        files.sort()
        for f in files:
            p = os.path.join(root, f)
            mach = detect_elf_machine(p)
            if mach is None:
                continue
            rel_from_capsule = os.path.relpath(p, os.path.join(runtime_dir, "x86_64-capsule"))
            if mach != 62:
                raise RuntimeError(f"Unexpected non-x86_64 ELF in guest/: {rel_from_capsule} (e_machine={mach})")

            # Verify dynamic dependencies via qemu + sysroot ld-linux-x86-64.so.2 --list
            guest_lib_path = f"{guest_dir}:{os.path.join(guest_dir, 'sbox')}"
            r = subprocess.run(
                [qemu_bin, loader, "--library-path", guest_lib_path, "--list", p],
                env=env,
                capture_output=True,
                text=True,
            )
            if r.returncode != 0 or "not found" in r.stdout or "not found" in r.stderr:
                raise RuntimeError(
                    f"Missing dynamic library for guest ELF {rel_from_capsule}:\n"
                    f"rc={r.returncode}\nstdout:\n{r.stdout}\nstderr:\n{r.stderr}"
                )

            capsule_entries.append({
                "path": rel_from_capsule.replace(os.sep, "/"),
                "arch": "x86_64",
                "size": os.path.getsize(p),
                "sha256": sha256_file(p),
                "executor": "runtime/bin/qemu-x86_64",
                "sysroot": "runtime/x86_64-capsule/sysroot",
            })

    # Also register all x86_64 sysroot libraries in CAPSULE_MANIFEST.json
    for root, dirs, files in os.walk(sysroot_dir, followlinks=False):
        dirs.sort()
        files.sort()
        for f in files:
            p = os.path.join(root, f)
            mach = detect_elf_machine(p)
            if mach == 62:
                rel_from_capsule = os.path.relpath(p, os.path.join(runtime_dir, "x86_64-capsule"))
                capsule_entries.append({
                    "path": rel_from_capsule.replace(os.sep, "/"),
                    "arch": "x86_64",
                    "size": os.path.getsize(p),
                    "sha256": sha256_file(p),
                    "role": "sysroot-library",
                    "executor": "runtime/bin/qemu-x86_64",
                    "sysroot": "runtime/x86_64-capsule/sysroot",
                })

    return capsule_entries


def verify_outer_arm64_only(portable_root: str) -> None:
    """Ensure 0 x86-64 ELFs exist anywhere outside runtime/x86_64-capsule/."""
    capsule_prefix = os.path.abspath(os.path.join(portable_root, "runtime", "x86_64-capsule"))
    for root, dirs, files in os.walk(portable_root, followlinks=False):
        abs_root = os.path.abspath(root)
        if abs_root == capsule_prefix or abs_root.startswith(capsule_prefix + os.sep):
            dirs[:] = []
            continue
        for f in files:
            p = os.path.join(root, f)
            mach = detect_elf_machine(p)
            if mach is None:
                continue
            if mach != 183:  # EM_AARCH64
                raise RuntimeError(f"Non-AArch64 ELF outside x86_64-capsule: {os.path.relpath(p, portable_root)} (e_machine={mach})")


def refresh_guest_manifest(runtime_dir: str) -> None:
    """
    Preserve the upstream guest/manifest.json as runtime/PROVENANCE_UPSTREAM_MANIFEST.json
    and refresh runtime/x86_64-capsule/guest/manifest.json to accurately list all current
    files in guest/ (excluding manifest.json and README.md).
    """
    guest_dir = os.path.join(runtime_dir, "x86_64-capsule", "guest")
    guest_manifest_path = os.path.join(guest_dir, "manifest.json")
    provenance_path = os.path.join(runtime_dir, "PROVENANCE_UPSTREAM_MANIFEST.json")

    if not os.path.isfile(guest_manifest_path):
        raise RuntimeError(f"Expected upstream guest manifest not found: {guest_manifest_path}")

    # Backup original upstream manifest as provenance record
    shutil.copy2(guest_manifest_path, provenance_path)
    os.chmod(provenance_path, 0o644)

    with open(guest_manifest_path, "r", encoding="utf-8") as f:
        manifest = json.load(f)

    old_entries_by_path = {}
    for item in manifest.get("files", []):
        if isinstance(item, dict) and "path" in item:
            old_entries_by_path[item["path"]] = item

    rel_paths = []
    for root, dirs, files in os.walk(guest_dir, followlinks=False):
        dirs.sort()
        files.sort()
        for fname in files:
            full_path = os.path.join(root, fname)
            if os.path.islink(full_path) or not os.path.isfile(full_path):
                continue
            rel = os.path.relpath(full_path, guest_dir).replace(os.sep, "/")
            if rel in ("manifest.json", "README.md"):
                continue
            rel_paths.append((rel, full_path))

    rel_paths.sort(key=lambda x: x[0])

    new_files = []
    for rel, full_path in rel_paths:
        old_item = old_entries_by_path.get(rel, {})
        entry = {
            "path": rel,
            "size": os.path.getsize(full_path),
            "sha256": sha256_file(full_path),
        }
        for k, v in old_item.items():
            if k in entry:
                continue
            if k == "executable":
                entry[k] = bool(os.stat(full_path).st_mode & 0o111)
            else:
                entry[k] = v
        new_files.append(entry)

    manifest["files"] = new_files
    with open(guest_manifest_path, "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
        f.write("\n")
    os.chmod(guest_manifest_path, 0o644)
    print(f"[package] Saved upstream manifest to {os.path.basename(provenance_path)} and refreshed guest/manifest.json ({len(new_files)} files).")


def create_reproducible_targz(src_dir: str, out_tar_gz: str, arcname_prefix: str = "", mtime: str = "2026-01-01 00:00:00Z") -> None:
    """Create a deterministic tar.gz preserving symlinks and permissions."""
    part = f"{out_tar_gz}.part.{os.getpid()}"
    # Use GNU tar with deterministic ordering & gzip -n
    if arcname_prefix:
        parent = os.path.dirname(src_dir)
        base = os.path.basename(src_dir)
        cmd = [
            "tar", "--sort=name", "--owner=0", "--group=0", "--numeric-owner",
            f"--mtime={mtime}", "-C", parent, "-cf", "-", base,
        ]
    else:
        cmd = [
            "tar", "--sort=name", "--owner=0", "--group=0", "--numeric-owner",
            f"--mtime={mtime}", "-C", src_dir, "-cf", "-", ".",
        ]
    with open(part, "wb") as out_f:
        p1 = subprocess.Popen(cmd, stdout=subprocess.PIPE)
        p2 = subprocess.Popen(["gzip", "-n", "-6"], stdin=p1.stdout, stdout=out_f)
        p1.stdout.close()
        rc2 = p2.wait()
        rc1 = p1.wait()
        if rc1 != 0 or rc2 != 0:
            raise RuntimeError(f"tar/gzip failed for {out_tar_gz}: tar={rc1}, gzip={rc2}")
    os.replace(part, out_tar_gz)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", required=True)
    ap.add_argument("--portable-dir", required=True)
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--dist-dir", required=True)
    ap.add_argument("--install-script", required=True)
    ap.add_argument("--readme-arm64", required=True)
    ap.add_argument("--license-file", required=True)
    ap.add_argument("--repack-report", required=True)
    ap.add_argument("--sysroot-debs", required=True)
    ap.add_argument("--upstream-sha256", required=True)
    args = ap.parse_args()

    version = args.version
    portable_dir = os.path.abspath(args.portable_dir)
    runtime_dir = os.path.join(portable_dir, "runtime")
    dist_dir = os.path.abspath(args.dist_dir)
    os.makedirs(dist_dir, exist_ok=True)

    source_date_epoch = int(os.environ.get("SOURCE_DATE_EPOCH", "1767225600"))
    built_at_utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(source_date_epoch))
    tar_mtime = time.strftime("%Y-%m-%d %H:%M:%SZ", time.gmtime(source_date_epoch))

    # Copy README-ARM64.md and LICENSE into portable dir
    shutil.copy2(args.readme_arm64, os.path.join(portable_dir, "README-ARM64.md"))
    os.chmod(os.path.join(portable_dir, "README-ARM64.md"), 0o644)
    shutil.copy2(args.license_file, os.path.join(portable_dir, "LICENSE"))
    os.chmod(os.path.join(portable_dir, "LICENSE"), 0o644)

    # 0. Preserve upstream guest/manifest.json and refresh guest/manifest.json
    refresh_guest_manifest(runtime_dir)

    # 1. Verify guest x86-64 ELFs via bundled qemu + sysroot loader --list
    print("[package] Verifying all guest x86-64 ELFs via bundled qemu-x86_64 + sysroot loader...")
    capsule_entries = verify_guest_elFs_via_qemu(runtime_dir)
    guest_elf_count = sum(1 for e in capsule_entries if e.get("role") != "sysroot-library")
    print(f"[package] Verified {guest_elf_count} guest ELFs (0 missing libs) and {len(capsule_entries) - guest_elf_count} sysroot ELFs.")

    # Write runtime/x86_64-capsule/CAPSULE_MANIFEST.json
    capsule_manifest = {
        "schema_version": 1,
        "version": version,
        "host_arch": "linux-arm64",
        "guest_arch": "linux-x86_64",
        "executor": "runtime/bin/qemu-x86_64",
        "executor_sha256": sha256_file(os.path.join(runtime_dir, "bin", "qemu-x86_64")),
        "sysroot": "runtime/x86_64-capsule/sysroot",
        "guest_elf_count": guest_elf_count,
        "total_encapsulated_x86_64_elfs": len(capsule_entries),
        "entries": capsule_entries,
    }
    capsule_manifest_path = os.path.join(runtime_dir, "x86_64-capsule", "CAPSULE_MANIFEST.json")
    with open(capsule_manifest_path, "w", encoding="utf-8") as f:
        json.dump(capsule_manifest, f, indent=2)
        f.write("\n")

    # 2. Verify 0 x86-64 ELFs exist outside runtime/x86_64-capsule/
    verify_outer_arm64_only(portable_dir)
    print("[package] Verified 0 x86-64 ELFs outside runtime/x86_64-capsule/.")

    # 3. Build portable tar.gz
    portable_name = f"doubao-cli-{version}-linux-arm64-portable.tar.gz"
    portable_out = os.path.join(dist_dir, portable_name)
    print(f"[package] Creating {portable_name} ...")
    create_reproducible_targz(portable_dir, portable_out, arcname_prefix=os.path.basename(portable_dir), mtime=tar_mtime)

    # 4. Build deterministic offline npm .tgz (standard package/ layout)
    npm_stage_parent = os.path.join(args.work_dir, "npm-stage-root")
    npm_stage = os.path.join(npm_stage_parent, "package")
    shutil.rmtree(npm_stage_parent, ignore_errors=True)
    os.makedirs(os.path.join(npm_stage, "bin"), exist_ok=True)
    os.chmod(npm_stage, 0o755)
    os.chmod(os.path.join(npm_stage, "bin"), 0o755)

    shutil.copy2(os.path.join(portable_dir, "bin", "doubao"), os.path.join(npm_stage, "bin", "doubao"))
    os.chmod(os.path.join(npm_stage, "bin", "doubao"), 0o755)
    shutil.copy2(args.readme_arm64, os.path.join(npm_stage, "README-ARM64.md"))
    os.chmod(os.path.join(npm_stage, "README-ARM64.md"), 0o644)
    shutil.copy2(args.license_file, os.path.join(npm_stage, "LICENSE"))
    os.chmod(os.path.join(npm_stage, "LICENSE"), 0o644)

    runtime_tgz = os.path.join(npm_stage, "runtime.tar.gz")
    print("[package] Creating embedded runtime.tar.gz for offline npm package...")
    create_reproducible_targz(runtime_dir, runtime_tgz, arcname_prefix="", mtime=tar_mtime)
    os.chmod(runtime_tgz, 0o644)
    runtime_sha = sha256_file(runtime_tgz)
    runtime_sha_path = os.path.join(npm_stage, "runtime.sha256")
    with open(runtime_sha_path, "w", encoding="utf-8") as f:
        f.write(f"{runtime_sha}  runtime.tar.gz\n")
    os.chmod(runtime_sha_path, 0o644)

    pkg_json = {
        "name": "@bytedance/doubao-cli",
        "version": version,
        "description": "Doubao CLI for Linux ARM64 (aarch64) - offline self-contained package",
        "license": "SEE LICENSE IN LICENSE",
        "os": ["linux"],
        "cpu": ["arm64"],
        "bin": {
            "doubao": "bin/doubao"
        },
        "files": [
            "bin/doubao",
            "runtime.tar.gz",
            "runtime.sha256",
            "README-ARM64.md",
            "LICENSE"
        ]
    }
    pkg_json_path = os.path.join(npm_stage, "package.json")
    with open(pkg_json_path, "w", encoding="utf-8") as f:
        json.dump(pkg_json, f, indent=2)
        f.write("\n")
    os.chmod(pkg_json_path, 0o644)

    tgz_name = f"doubao-cli-{version}-linux-arm64.tgz"
    tgz_out = os.path.join(dist_dir, tgz_name)
    print(f"[package] Creating deterministic npm tarball {tgz_name} ...")
    create_reproducible_targz(npm_stage, tgz_out, arcname_prefix="package", mtime=tar_mtime)

    # 5. Copy install-arm64.sh
    install_out = os.path.join(dist_dir, "install-arm64.sh")
    shutil.copy2(args.install_script, install_out)
    os.chmod(install_out, 0o755)

    # 6. Write BUILD_MANIFEST.json
    with open(args.repack_report, "r", encoding="utf-8") as f:
        repack_report = json.load(f)
    with open(args.sysroot_debs, "r", encoding="utf-8") as f:
        sysroot_debs = json.load(f)

    artifacts_meta = {}
    for fname in (tgz_name, portable_name, "install-arm64.sh"):
        fpath = os.path.join(dist_dir, fname)
        artifacts_meta[fname] = {
            "size": os.path.getsize(fpath),
            "sha256": sha256_file(fpath),
        }

    build_manifest = {
        "schema_version": 1,
        "package": "@bytedance/doubao-cli",
        "version": version,
        "target_arch": "linux-arm64",
        "built_at_utc": built_at_utc,
        "upstream_linux_x64_sha256": args.upstream_sha256,
        "artifacts": artifacts_meta,
        "launcher": {
            "path": "bin/doubao",
            "arch": "aarch64",
            "sha256": sha256_file(os.path.join(portable_dir, "bin", "doubao")),
        },
        "qemu": {
            "path": "runtime/bin/qemu-x86_64",
            "arch": "aarch64-static",
            "sha256": capsule_manifest["executor_sha256"],
        },
        "runtime_bundle_repack": repack_report,
        "sysroot_debs_count": len(sysroot_debs),
        "sysroot_debs": sysroot_debs,
        "x86_64_capsule_summary": {
            "manifest": "runtime/x86_64-capsule/CAPSULE_MANIFEST.json",
            "guest_elf_count": guest_elf_count,
            "total_encapsulated_x86_64_elfs": len(capsule_entries),
        },
    }
    manifest_out = os.path.join(dist_dir, "BUILD_MANIFEST.json")
    with open(manifest_out, "w", encoding="utf-8") as f:
        json.dump(build_manifest, f, indent=2)
        f.write("\n")

    # 7. Write SHA256SUMS
    sums_lines = []
    for fname in sorted([tgz_name, portable_name, "install-arm64.sh", "BUILD_MANIFEST.json"]):
        fpath = os.path.join(dist_dir, fname)
        sums_lines.append(f"{sha256_file(fpath)}  {fname}\n")
    sums_out = os.path.join(dist_dir, "SHA256SUMS")
    with open(sums_out, "w", encoding="utf-8") as f:
        f.writelines(sums_lines)

    print(f"[package] All artifacts written to {dist_dir}:")
    for line in sums_lines:
        print(" ", line.strip())


if __name__ == "__main__":
    main()
