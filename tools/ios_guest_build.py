"""Build the iOS ILP32 game image for embedding in the native app (ninja ios_guest).

Reuses upstream OpenCE's ILP32 guest runtime (port/android/guest), game sources,
and platform layer (port/linux/src), lifting guest addressing into a 4 GB-aligned
iOS arena via tools/ios_asm_convert.py and linking with port/ios/guest.ld.
"""

import hashlib
import json
import shutil
import subprocess
from pathlib import Path
from typing import Any, Dict, List

from .android_build import (
    EXPAT_DIR,
    EXPAT_SOURCES,
    GUEST_ABI_FLAGS,
    GUEST_CODE_FLAGS,
    KCP_DIR,
    LINUX_DIR,
    MONOCYPHER_DIR,
    MUSL_DIRECTORIES,
    MUSL_EXCLUDE,
    MUSL_FILES,
    MUSL_SHA256,
    MUSL_THREAD_PREFIXES,
    MUSL_URL,
    MUSL_VERSION,
    PORT_DIR,
    SDL_COMMIT,
    SDL_TAG,
    SDL_URL,
    TOML_DIR,
    VARIADIC_PROTOTYPE_FILES,
    ZLIB_DEFINES,
    ZLIB_DIR,
    ZLIB_SOURCES,
)
from .embed_assets import hud_assets_build, hud_configure_inputs
from .linux_build import (
    LINUX_PROFILE,
    MUSL_MATH_DIR,
    XDK_INCLUDE,
    compile_launcher,
    configuration_defines,
    game_defines_and_includes,
    game_sources,
    musl_math_sources,
    opus_cflags,
    opus_sources,
    pgo_mode,
    pgo_profile,
    profile_use_flags,
    updater_defines,
    xdk_headers,
)
from .ninja_syntax import Writer

BUILD = Path("build/ios")
THIRD_PARTY = Path("build/third_party")
MUSL_DIR = THIRD_PARTY / f"musl-{MUSL_VERSION}"
SDL_DIR = THIRD_PARTY / "SDL3"


def fetch_third_party() -> None:
    """Download pinned musl and SDL3 (configure time, once)."""
    THIRD_PARTY.mkdir(parents=True, exist_ok=True)
    if not MUSL_DIR.is_dir():
        print(f"Downloading {MUSL_URL}")
        archive = THIRD_PARTY / f"musl-{MUSL_VERSION}.tar.gz"
        subprocess.run(["curl", "-sSfL", "-o", str(archive), MUSL_URL], check=True)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        if digest != MUSL_SHA256:
            archive.unlink()
            raise SystemExit(f"{MUSL_URL}: SHA-256 {digest}, not the pinned {MUSL_SHA256}")
        subprocess.run(["tar", "xzf", archive.name], cwd=THIRD_PARTY, check=True)
        archive.unlink()
    if not SDL_DIR.is_dir():
        print(f"Cloning SDL3 {SDL_TAG}")
        subprocess.run(
            ["git", "clone", "-q", "--depth", "1", "--branch", SDL_TAG, SDL_URL, str(SDL_DIR)],
            check=True,
        )
        commit = subprocess.run(
            ["git", "-C", str(SDL_DIR), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        if commit != SDL_COMMIT:
            shutil.rmtree(SDL_DIR)
            raise SystemExit(f"SDL3 {SDL_TAG} is {commit}, not the pinned {SDL_COMMIT}")


def _musl_sources() -> List[Path]:
    src = MUSL_DIR / "src"
    result = set()
    for directory in MUSL_DIRECTORIES:
        for path in (src / directory).glob("*.c"):
            result.add(path)
    for name in MUSL_FILES:
        result.add(src / name)
    for path in (src / "thread").glob("*.c"):
        if path.name.startswith(MUSL_THREAD_PREFIXES):
            result.add(path)
    sources = []
    for path in sorted(result):
        relative = path.relative_to(src).as_posix()
        if relative in MUSL_EXCLUDE or any(relative.startswith(e + "/") for e in MUSL_EXCLUDE):
            continue
        sources.append(path)
    return sources


def ios_guest_configure_inputs() -> List[Path]:
    return [
        Path(__file__),
        PORT_DIR / "guest" / "runtime",
        Path("port/ios/host"),
        LINUX_DIR / "src",
        *hud_configure_inputs(),
    ]


def generate_ios_guest_build(n: Writer, sln: Any) -> None:
    if not getattr(sln, "ios", False):
        return
    config_path = LINUX_DIR / "port.json"
    if not config_path.is_file():
        return
    fetch_third_party()
    config: Dict[str, Any] = json.loads(config_path.read_text(encoding="utf-8"))

    toolchain = Path(sln.ios_llvm)
    sysroot_include = Path("build/ios/gl_include").resolve()
    guest_cc = str(toolchain / "bin/clang")
    converter = "tools/ios_asm_convert.py"

    guest_dir = BUILD / "guest"
    obj_dir = guest_dir / "obj"
    gen_dir = guest_dir / "gen"
    libc_include = guest_dir / "libc_include"
    libc_internal = guest_dir / "libc_internal"
    gl_include = guest_dir / "gl_include"
    arch = PORT_DIR / "guest" / "libc" / "arch" / "arm64_32"
    semantics_header = Path("build/linux/halo_msvc_semantics.h")
    platform_semantics_header = Path("build/linux/platform_msvc_semantics.h")
    prefix_header = LINUX_DIR / "include" / "halo_linux_prefix.h"
    image = BUILD / "halo_guest.elf"
    python = "$python"

    n.comment("iOS guest (ninja ios_guest); see port/ios/README.md")
    n.variable("guest_cc", guest_cc)
    n.variable("guest_tool_bin", str(toolchain / "bin"))
    n.variable("guest_linker", sln.ios_lld)

    # ---------- generated headers and sources

    alltypes = libc_include / "bits" / "alltypes.h"
    syscall_h = libc_include / "bits" / "syscall.h"
    version_h = libc_internal / "version.h"
    n.rule(
        name="ios_alltypes",
        command=f"sed -f {MUSL_DIR}/tools/mkalltypes.sed $in > $out",
        description="IOS MUSL $out",
    )
    n.build(
        outputs=alltypes,
        rule="ios_alltypes",
        inputs=[arch / "bits" / "alltypes.h.in", MUSL_DIR / "include" / "alltypes.h.in"],
    )
    n.rule(
        name="ios_syscall_h",
        command="cp $in $out && sed -n -e s/__NR_/SYS_/p < $in >> $out",
        description="IOS MUSL $out",
    )
    n.build(outputs=syscall_h, rule="ios_syscall_h", inputs=arch / "bits" / "syscall.h.in")
    n.rule(
        name="ios_version_h",
        command=f"echo '#define VERSION \"{MUSL_VERSION}\"' > $out",
        description="IOS MUSL $out",
    )
    n.build(outputs=version_h, rule="ios_version_h")

    gl_stamp = gl_include / "stamp"
    n.rule(
        name="ios_gl_include",
        command=(
            f"mkdir -p {gl_include} && ln -sfn {sysroot_include}/GLES2 {gl_include}/GLES2 && "
            f"ln -sfn {sysroot_include}/GLES3 {gl_include}/GLES3 && "
            f"ln -sfn {sysroot_include}/KHR {gl_include}/KHR && touch $out"
        ),
        description="IOS GL HEADERS",
    )
    n.build(outputs=gl_stamp, rule="ios_gl_include")

    guest_gl_c = gen_dir / "guest_gl.c"
    gl_imports = gen_dir / "gl_imports.list"
    n.rule(
        name="ios_gl_stubs",
        command=(
            f"{python} tools/android_gl_stubs.py {LINUX_DIR}/src/gl.h {sysroot_include}/GLES3/gl32.h "
            f"{sysroot_include}/GLES2/gl2ext.h {guest_gl_c} {gl_imports}"
        ),
        description="IOS GL STUBS",
    )
    n.build(
        outputs=[guest_gl_c, gl_imports],
        rule="ios_gl_stubs",
        implicit=[Path("tools/android_gl_stubs.py"), LINUX_DIR / "src" / "gl.h"],
    )

    guest_posix_c = gen_dir / "guest_posix.c"
    posix_imports = gen_dir / "posix_imports.list"
    n.rule(
        name="ios_posix_stubs",
        command=f"{python} tools/android_posix_stubs.py {LINUX_DIR}/src/posix.h {guest_posix_c} {posix_imports}",
        description="IOS POSIX STUBS",
    )
    n.build(
        outputs=[guest_posix_c, posix_imports],
        rule="ios_posix_stubs",
        implicit=[Path("tools/android_posix_stubs.py"), LINUX_DIR / "src" / "posix.h"],
    )

    imports_s = gen_dir / "imports.s"
    host_table_c = BUILD / "host" / "host_import_table.c"
    host_imports_list = PORT_DIR / "host_imports.list"
    n.rule(
        name="ios_imports",
        command=f"{python} tools/android_imports.py --host-table {host_table_c} {imports_s} $in",
        description="IOS IMPORTS",
    )
    n.build(
        outputs=[imports_s, host_table_c],
        rule="ios_imports",
        inputs=[host_imports_list, posix_imports, gl_imports],
        implicit=[Path("tools/android_imports.py")],
    )

    generated_headers = [
        *xdk_headers(),
        alltypes,
        syscall_h,
        version_h,
        gl_stamp,
        semantics_header,
        platform_semantics_header,
    ]

    # ---------- guest compilation: C -> Darwin assembly -> lifted ELF assembly -> object

    n.rule(
        name="ios_guest_cc",
        command=(
            f"{compile_launcher(sln)}$guest_cc -MMD -MF $out.d $cflags -S $in -o $out.darwin.s && "
            f"{python} {converter} $out.darwin.s $out.s && "
            f"$guest_cc --target=aarch64-none-elf -c $out.s -o $out"
        ),
        description="IOS CC $out",
        depfile="$out.d",
        deps="gcc",
    )
    n.rule(
        name="ios_guest_as",
        command="$guest_cc --target=aarch64-none-elf -c $in -o $out",
        description="IOS AS $out",
    )

    libc_includes = [
        f"-isystem {libc_include}",
        f"-isystem {arch}",
        f"-isystem {MUSL_DIR}/arch/generic",
        f"-isystem {MUSL_DIR}/include",
    ]
    guest_abi = " ".join(
        GUEST_ABI_FLAGS
        + [
            "-DHALO_IOS=1",
            "-ffixed-x15",
            "-ffixed-x27",
            "-mllvm",
            "-aarch64-enable-compress-jump-tables=false",
        ]
        + configuration_defines(sln)
    )
    guest_code = " ".join(GUEST_CODE_FLAGS)
    tool_implicit = [Path(converter), Path("tools/android_asm_convert.py"), *generated_headers]
    profile = pgo_profile(
        sln, LINUX_PROFILE if pgo_mode(sln) == "train" else None, [LINUX_PROFILE], guest_cc
    )
    profile_flags = " ".join(profile_use_flags(profile))
    if profile:
        tool_implicit.append(profile)

    def guest_object(source: Path, cflags: str, prefix: str = "") -> Path:
        obj = obj_dir / prefix / Path(str(source).lstrip("/")).with_suffix(".o")
        if str(source).startswith(str(BUILD)):
            obj = obj_dir / prefix / source.relative_to(BUILD).with_suffix(".o")
        n.build(
            outputs=obj,
            rule="ios_guest_cc",
            inputs=source,
            implicit=tool_implicit,
            variables={"cflags": cflags},
        )
        return obj

    # musl
    musl_cflags = " ".join([
        guest_abi,
        "-std=c99",
        "-ffreestanding",
        "-fno-common",
        "-D_XOPEN_SOURCE=700",
        "-w",
        f"-I{arch}",
        f"-I{MUSL_DIR}/arch/generic",
        f"-I{libc_internal}",
        f"-I{PORT_DIR}/guest/libc/src_include",
        f"-I{MUSL_DIR}/src/include",
        f"-I{MUSL_DIR}/src/internal",
        f"-I{libc_include}",
        f"-I{MUSL_DIR}/include",
    ])
    musl_objects = [guest_object(source, musl_cflags, "musl") for source in _musl_sources()]
    libguestc = guest_dir / "libguestc.a"
    n.rule(
        name="ios_ar",
        command="rm -f $out && $guest_tool_bin/llvm-ar rcs $out @$out.rsp",
        description="IOS AR $out",
        rspfile="$out.rsp",
        rspfile_content="$in_newline",
    )
    n.build(outputs=libguestc, rule="ios_ar", inputs=musl_objects)

    # game sources
    objects: List[Path] = []
    game_flags = [
        "-std=gnu89",
        "-D__STRICT_ANSI__",
        "-w",
        "-Wno-error=incompatible-pointer-types",
        "-Wno-error=incompatible-function-pointer-types",
        "-Wno-error=int-conversion",
        "-Wno-error=implicit-function-declaration",
        "-Wno-error=implicit-int",
        "-Wno-error=return-type",
    ]
    game_cflags = " ".join([
        guest_abi,
        guest_code,
        " ".join(game_flags),
        profile_flags,
        f"-include {prefix_header}",
        f"-include {semantics_header}",
        f"-I{LINUX_DIR}/include",
        f"-iquote {Path(config['game_sources'])}",
        game_defines_and_includes(config),
        *libc_includes,
        f"-idirafter {XDK_INCLUDE}",
    ])
    for source in game_sources(config):
        cflags = game_cflags
        if source.as_posix() == "source/main/main.c":
            cflags += " " + updater_defines(getattr(sln, "port_release", False))
        if source.as_posix() in VARIADIC_PROTOTYPE_FILES:
            cflags += f" -include {PORT_DIR}/include/halo_android_variadic_prototypes.h"
        objects.append(guest_object(source, cflags))
    for source in sorted(Path(config["game_sources"]).glob("*.c")):
        objects.append(guest_object(source, game_cflags))

    # platform layer shared with Linux & Android
    platform_cflags = " ".join([
        guest_abi,
        guest_code,
        "-std=gnu11",
        "-D_GNU_SOURCE",
        "-DHALO_LINUX_PLATFORM_LAYER",
        "-w",
        profile_flags,
        f"-include {prefix_header}",
        f"-include {platform_semantics_header}",
        f"-I{LINUX_DIR}/src",
        f"-I{LINUX_DIR}/include",
        f"-I{PORT_DIR}/guest/runtime",
        f"-I{PORT_DIR}/include",
        f"-I{TOML_DIR}",
        f"-I{EXPAT_DIR}",
        f"-I{KCP_DIR}",
        f"-I{MONOCYPHER_DIR}",
        f"-I{ZLIB_DIR}",
        "-Isource -Isource/cseries",
        f"-I{SDL_DIR}/include",
        f"-I{gl_include}",
        *libc_includes,
        f"-idirafter {XDK_INCLUDE}",
    ])
    guest_host_only = {"memory_watch.c"}
    for source in sorted((LINUX_DIR / "src").glob("*.c")):
        if source.name.startswith("posix_") or source.name in guest_host_only:
            continue
        objects.append(guest_object(source, platform_cflags))
    for source in hud_assets_build(n, "ios", gen_dir / "hud_hires_assets.c"):
        objects.append(guest_object(source, platform_cflags))
    objects.append(guest_object(TOML_DIR / "tomlc17.c", platform_cflags))
    for name in EXPAT_SOURCES:
        objects.append(guest_object(EXPAT_DIR / name, platform_cflags))
    objects.append(guest_object(KCP_DIR / "ikcp.c", platform_cflags))
    for source in opus_sources():
        objects.append(guest_object(source, " ".join([opus_cflags(guest_abi), *libc_includes])))
    for name in ("monocypher.c", "monocypher-ed25519.c"):
        objects.append(guest_object(MONOCYPHER_DIR / name, platform_cflags))
    for name in ZLIB_SOURCES:
        objects.append(
            guest_object(
                ZLIB_DIR / name,
                " ".join([platform_cflags, *ZLIB_DEFINES, "-U__ARM_FEATURE_CRC32"]),
            )
        )
    musl_math_cflags = " ".join([
        guest_abi,
        "-std=gnu11",
        "-w",
        profile_flags,
        *libc_includes,
        f"-I{MUSL_MATH_DIR}/include",
        f"-include {MUSL_MATH_DIR}/include/libm.h",
    ])
    for source in musl_math_sources():
        objects.append(guest_object(source, musl_math_cflags))

    runtime_internal_cflags = " ".join([
        guest_abi,
        "-std=c99",
        "-ffreestanding",
        "-fno-common",
        "-D_XOPEN_SOURCE=700",
        "-D_GNU_SOURCE",
        f"-I{PORT_DIR}/guest/runtime",
        f"-I{PORT_DIR}/include",
        f"-I{arch}",
        f"-I{MUSL_DIR}/arch/generic",
        f"-I{libc_internal}",
        f"-I{PORT_DIR}/guest/libc/src_include",
        f"-I{MUSL_DIR}/src/include",
        f"-I{MUSL_DIR}/src/internal",
        f"-I{libc_include}",
        f"-I{MUSL_DIR}/include",
    ])
    runtime_cflags = " ".join([
        guest_abi,
        guest_code,
        "-std=gnu11",
        "-D_GNU_SOURCE",
        f"-I{PORT_DIR}/guest/runtime",
        f"-I{PORT_DIR}/include",
        f"-I{LINUX_DIR}/src",
        f"-I{SDL_DIR}/include",
        f"-I{gl_include}",
        *libc_includes,
    ])
    runtime_dir = PORT_DIR / "guest" / "runtime"
    for source in sorted(runtime_dir.glob("*.c")):
        if source.name in ("guest_thread.c", "guest_start.c"):
            objects.append(guest_object(source, runtime_internal_cflags))
        elif source.name == "guest_memory_watch.c":
            objects.append(guest_object(source, platform_cflags))
        else:
            objects.append(guest_object(source, runtime_cflags))
    objects.append(guest_object(guest_gl_c, runtime_cflags))
    objects.append(guest_object(guest_posix_c, runtime_cflags))
    imports_o = obj_dir / "gen" / "imports.o"
    n.build(outputs=imports_o, rule="ios_guest_as", inputs=imports_s)
    objects.append(imports_o)

    linker_script = Path("port/ios/guest.ld")
    n.rule(
        name="ios_guest_link",
        command=(
            f"$guest_linker -m aarch64linux -static -nostdlib -T {linker_script} "
            f"-Map $out.map -o $out @$out.rsp {libguestc}"
        ),
        description="IOS LINK $out",
        rspfile="$out.rsp",
        rspfile_content="$in_newline",
    )
    n.build(outputs=image, rule="ios_guest_link", inputs=objects, implicit=[libguestc, linker_script])
    n.build(outputs="ios_guest", rule="phony", inputs=image)
