#!/usr/bin/env bash
#
# Build the Mixxx AppImage in the same glibc-2.28 Rocky 8 container as CI.
#
# CI runs this file inside its rockylinux:8 container; on a host the file
# starts that container and re-runs itself, so CI and local builds share one
# implementation. Either way it installs the tools, CMake and the buildenv.
#
# The build directory is fixed by the appimage-rocky8 CMake preset to
# build-appimage below the checkout, because CMake build presets use the
# configure preset's binaryDir. The host wrapper mounts its --build-dir there.
#
# An existing buildenv outside the checkout is reused in place; a buildenv
# inside the checkout is refused, because Qt's QML import scan would pull its
# static FFmpeg media plugin into the link line.
#
# Each stage runs through the CMake presets: configure, build (which selects
# the ccache targets), the ccache statistics, the tests and cpack. On GitHub
# Actions the script wraps every stage in a log group.

set -euo pipefail
export LANG=C.UTF-8 LC_ALL=C.UTF-8

# ===========================================================================
# Container branch: run inside the rockylinux:8 container.
# ===========================================================================
if [ "${MIXXX_APPIMAGE_IN_CONTAINER:-0}" = "1" ]; then
    MIXXX_SOURCE_DIR="${MIXXX_SOURCE_DIR:-/src}"
    MIXXX_CMAKE_DIR="${MIXXX_CMAKE_DIR:-/opt/cmake}"
    if [ -n "${MIXXX_BUILD_DIR:-}" ] &&
            [ "${MIXXX_BUILD_DIR}" != "${MIXXX_SOURCE_DIR}/build-appimage" ]; then
        echo "ERROR: the appimage-rocky8 preset fixes the build directory to" >&2
        echo "${MIXXX_SOURCE_DIR}/build-appimage" >&2
        exit 2
    fi
    MIXXX_BUILD_DIR="${MIXXX_SOURCE_DIR}/build-appimage"
    BUILDENV_BASEPATH="${BUILDENV_BASEPATH:-/tmp/buildenv}"
    export BUILDENV_BASEPATH

    # The host wrapper refuses an in-tree buildenv before it starts the
    # container; direct container runs stop here.
    if [ -d "${MIXXX_SOURCE_DIR}/buildenv" ] &&
            [ -n "$(ls -A "${MIXXX_SOURCE_DIR}/buildenv" 2>/dev/null)" ]; then
        echo "ERROR: a buildenv inside the checkout makes Qt link its static" >&2
        echo "FFmpeg media plugin through the QML import scan, which fails on" >&2
        echo "missing libswscale symbols. Keep the buildenv outside the checkout" >&2
        echo "and reuse it from there with the host wrapper's --buildenv-dir." >&2
        exit 2
    fi

    # GitHub Actions folds each stage in the log between ::group:: and
    # ::endgroup::. The runner parses raw output lines; CMake's message()
    # prefixes are not recognised and ctest hides successful output, so the
    # script emits the markers around each stage.
    group_begin() {
        if [ -n "${GITHUB_ACTIONS:-}" ]; then
            printf '::group::%s\n' "$1"
        else
            printf '===== %s =====\n' "$1"
        fi
    }
    group_end() {
        if [ -n "${GITHUB_ACTIONS:-}" ]; then
            printf '::endgroup::\n'
        fi
    }

    # Install the tools, CMake and the buildenv unless the caller already set
    # up the buildenv (the CI workflow only pre-installs git before checkout).
    if [ -z "${MIXXX_VCPKG_ROOT:-}" ]; then
        group_begin "[Rocky8] Install base tools"
        dnf install -y git python39 curl
        alternatives --set python3 /usr/bin/python3.9

        # The container is root but the checkout belongs to the host user;
        # without this git refuses the dubious ownership dir (e.g. the version
        # describe).
        git config --global --add safe.directory "${MIXXX_SOURCE_DIR}"
        group_end

        group_begin "[AppImage] Set up cmake"
        cmake_is_new_enough() {
            command -v cmake >/dev/null 2>&1 &&
                cmake --version 2>/dev/null |
                    awk -F'[ .]' 'NR==1 {ok=($3>4||($3==4&&$4>=2)); exit !ok}'
        }
        if ! cmake_is_new_enough; then
            # The CPack AppImage generator requires CMake >= 4.2, which dnf
            # does not provide on Rocky 8. Install the pinned release into
            # MIXXX_CMAKE_DIR and put it first on PATH.
            CMAKE_VERSION=4.2.8
            arc=$(uname -m)
            cm_fname="cmake-${CMAKE_VERSION}-linux-${arc}.tar.gz"
            if [ ! -x "${MIXXX_CMAKE_DIR}/v${CMAKE_VERSION}/bin/cmake" ]; then
                curl -fsSL --retry 3 --connect-timeout 15 \
                    -o /tmp/cmake.tar.gz \
                    "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/${cm_fname}"
                csha=$(curl -fsSL --retry 3 --connect-timeout 15 \
                    "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-SHA-256.txt" \
                    | awk -v a="${cm_fname}" '$2 == a {print $1}')
                [ -n "${csha}" ] || { echo "ERROR: no SHA-256 entry for ${cm_fname}" >&2; exit 1; }
                echo "${csha}  /tmp/cmake.tar.gz" | sha256sum -c -
                mkdir -p "${MIXXX_CMAKE_DIR}/v${CMAKE_VERSION}"
                tar -xzf /tmp/cmake.tar.gz -C "${MIXXX_CMAKE_DIR}/v${CMAKE_VERSION}" --strip-components=1
                rm /tmp/cmake.tar.gz
            fi
            export PATH="${MIXXX_CMAKE_DIR}/v${CMAKE_VERSION}/bin:${PATH}"
        fi
        group_end

        group_begin "[macOS/Linux] Set up build environment"
        # Source the buildenv setup so its variables land in this shell.
        # GITHUB_ENV must still be set because the script reads it under
        # set -u; pointing it at /dev/null discards the output meant for CI.
        GITHUB_ENV=/dev/null
        BUILDENV_RELEASE=TRUE
        export GITHUB_ENV BUILDENV_RELEASE
        # shellcheck disable=SC1091
        . "${MIXXX_SOURCE_DIR}/tools/appimage_buildenv.sh" setup
        unset GITHUB_ENV BUILDENV_RELEASE
        group_end

        group_begin "[Rocky8] Config ALSA null device"
        printf 'pcm.!default {\n  type null\n}\npcm.sysdefault null\n' > /etc/asound.conf
        group_end
    fi

    # The wrapper passes the caller's UID/GID so the files the root container
    # wrote, including the dnf and CMake caches, belong to the caller again.
    # The read-only buildenv is skipped; CI does not set the UID/GID.
    if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then
        # shellcheck disable=SC2329
        fix_owner() {
            chown -R "${HOST_UID}:${HOST_GID}" \
                "${MIXXX_BUILD_DIR}" /var/cache/dnf /opt/cmake /cache/ccache \
                2>/dev/null || true
            if [ -w /cache/buildenv ]; then
                chown -R "${HOST_UID}:${HOST_GID}" /cache/buildenv 2>/dev/null || true
            fi
        }
        trap 'fix_owner' EXIT
    fi

    if [ "${WRAPPER_MODE:-build}" = shell ]; then
        mkdir -p "${MIXXX_BUILD_DIR}"
        cd "${MIXXX_BUILD_DIR}"
        bash || true # child, so the EXIT trap still chowns after the session
        exit 0
    fi

    mkdir -p "${MIXXX_BUILD_DIR}"

    group_begin "Configure"
    ( cd "${MIXXX_SOURCE_DIR}" && cmake --preset appimage-rocky8 )
    group_end

    group_begin "Build"
    ( cd "${MIXXX_SOURCE_DIR}" &&
        cmake --build --preset appimage-rocky8-build --parallel "$(nproc)" )
    group_end

    group_begin "[Ubuntu/macOS] Print compiler cache stats"
    ( cd "${MIXXX_SOURCE_DIR}" &&
        cmake --build --preset appimage-rocky8-ccache )
    group_end

    group_begin "Test"
    ( cd "${MIXXX_SOURCE_DIR}" && ctest --preset appimage-tests )
    group_end

    group_begin "Package"
    ( cd "${MIXXX_BUILD_DIR}" && cpack -G AppImage -V )
    group_end

    # The floor-dependency and smoke tests run against the packaged AppImage,
    # so they are registered with the appimage label and run after cpack.  The
    # container has no findutils, so pick the newest AppImage with a glob and
    # pass it to the tests.
    APPIMAGE=
    for candidate in "${MIXXX_BUILD_DIR}"/*.AppImage; do
        [ -e "${candidate}" ] || continue
        if [ -z "${APPIMAGE}" ] || [ "${candidate}" -nt "${APPIMAGE}" ]; then
            APPIMAGE=${candidate}
        fi
    done
    if [ -z "${APPIMAGE}" ]; then
        echo "ERROR: no AppImage found in ${MIXXX_BUILD_DIR}" >&2
        exit 1
    fi

    group_begin "[AppImage] Check floor dependencies"
    ( cd "${MIXXX_SOURCE_DIR}" &&
        APPIMAGE_PATH="${APPIMAGE}" ctest --preset appimage-floor )
    group_end

    group_begin "[AppImage] Smoke test"
    ( cd "${MIXXX_SOURCE_DIR}" &&
        APPIMAGE_PATH="${APPIMAGE}" ctest --preset appimage-smoke )
    group_end

    echo "AppImage: ${APPIMAGE}"
    exit 0
fi

# ===========================================================================
# Host branch: start the container and re-run this same file inside it.
# ===========================================================================
usage() {
    cat <<'EOF'
Usage (host):
  appimage_build.sh [build|shell] [options]
Options:
  --build-dir DIR      build/output dir (default <repo>/build-appimage);
                       mounted at /src/build-appimage in the container
  --cache-dir DIR      dnf/cmake/ccache/buildenv cache base
                       (default ${XDG_CACHE_HOME:-$HOME/.cache}/mixxx-appimage)
  --buildenv-dir DIR   reuse a buildenv base directory (contains mixxx-deps-*)
  --proxy URL          HTTP(S)/SOCKS proxy for downloads inside the container
  --help
EOF
}

need_value() {
    if [ $# -lt 2 ]; then
        echo "ERROR: $1 needs a value" >&2
        usage >&2
        exit 2
    fi
}

MIXXX_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

MODE=build
BUILD_DIR=${MIXXX_ROOT}/build-appimage
CACHE_DIR=${XDG_CACHE_HOME:-${HOME}/.cache}/mixxx-appimage
BUILDENV_DIR=
PROXY_URL=
IMAGE=rockylinux:8

while [ $# -gt 0 ]; do
    case "$1" in
        build|shell) MODE=$1 ;;
        --build-dir) need_value "$@"; BUILD_DIR=$2; shift ;;
        --cache-dir) need_value "$@"; CACHE_DIR=$2; shift ;;
        --buildenv-dir) need_value "$@"; BUILDENV_DIR=$2; shift ;;
        --proxy) need_value "$@"; PROXY_URL=$2; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

HOST_ARCH=$(uname -m)
# Apple Silicon hosts report arm64; the container image provides aarch64.
case "${HOST_ARCH}" in
    x86_64|aarch64|arm64) ;;
    *) echo "ERROR: unsupported architecture for the AppImage buildenv: ${HOST_ARCH}" >&2; exit 2 ;;
esac

mkdir -p \
    "${BUILD_DIR}" \
    "${CACHE_DIR}/dnf" \
    "${CACHE_DIR}/cmake" \
    "${CACHE_DIR}/ccache" \
    "${CACHE_DIR}/buildenv"

# The daemon resolves bind sources in its own namespace, so pass canonical
# absolute paths.
BUILD_DIR="$(cd "${BUILD_DIR}" && pwd -P)"
CACHE_DIR="$(cd "${CACHE_DIR}" && pwd -P)"

# CMake build presets use the configure preset's binaryDir, so the build
# directory inside the container is fixed. Reject a host build directory that
# would mount the checkout (or a parent) under itself.
CONTAINER_BUILD_DIR=/src/build-appimage
if [ "${BUILD_DIR}" = "${MIXXX_ROOT}" ] ||
        [ "${MIXXX_ROOT#"${BUILD_DIR%/}/"}" != "${MIXXX_ROOT}" ]; then
    echo "ERROR: --build-dir must be below ${MIXXX_ROOT}, not it or a parent" >&2
    exit 2
fi
# The mount point must exist in the writable source mount before Docker
# creates it through the container; /build* is gitignored.
mkdir -p "${MIXXX_ROOT}/build-appimage"

# Resolve the buildenv before starting the container; an existing one is reused
# in place instead of downloaded.
if [ -n "${BUILDENV_DIR}" ]; then
    [ -d "${BUILDENV_DIR}" ] || { echo "ERROR: --buildenv-dir ${BUILDENV_DIR} is not a directory" >&2; exit 2; }
    BUILDENV_DIR="$(cd "${BUILDENV_DIR}" && pwd -P)"
    case "${BUILDENV_DIR}" in
        "${MIXXX_ROOT}" | "${MIXXX_ROOT}"/*)
            echo "ERROR: keep the buildenv outside the checkout, not in ${BUILDENV_DIR}" >&2
            exit 2
            ;;
    esac
fi
BUILDENV_NAME=$(GITHUB_ENV=/dev/null BUILDENV_RELEASE=TRUE \
    "${MIXXX_ROOT}/tools/appimage_release_buildenv.sh" name) ||
    { echo "ERROR: cannot determine the buildenv name" >&2; exit 2; }
[ -n "${BUILDENV_NAME}" ] || { echo "ERROR: the buildenv name is empty" >&2; exit 2; }

if [ -d "${MIXXX_ROOT}/buildenv" ] && [ -n "$(ls -A "${MIXXX_ROOT}/buildenv" 2>/dev/null)" ]; then
    cat >&2 <<EOF
ERROR: ${MIXXX_ROOT}/buildenv is inside the checkout.
A Qt installation under the source tree makes Qt link its static FFmpeg media
plugin through the QML import scan, which fails on missing libswscale symbols.
Move it out of the checkout and reuse it from there, for example:
  mv "${MIXXX_ROOT}/buildenv" "${HOME}/mixxx-buildenv"
  tools/appimage_build.sh --buildenv-dir "${HOME}/mixxx-buildenv"
EOF
    exit 2
fi

if [ -n "${BUILDENV_DIR}" ]; then
    [ -d "${BUILDENV_DIR}/${BUILDENV_NAME}" ] ||
        { echo "ERROR: ${BUILDENV_DIR} does not contain ${BUILDENV_NAME}" >&2; exit 2; }
    BUILDENV_SRC=${BUILDENV_DIR}
    buildenv_note="provided with --buildenv-dir"
else
    BUILDENV_SRC="${CACHE_DIR}/buildenv"
    buildenv_note="cache, downloaded if missing"
fi
buildenv_mount_opt=""
[ "${BUILDENV_SRC}" != "${CACHE_DIR}/buildenv" ] && buildenv_mount_opt=":ro"

netproxy_flags=()
if [ -n "${PROXY_URL}" ]; then
    netproxy_flags+=(-e ALL_PROXY="${PROXY_URL}" -e all_proxy="${PROXY_URL}")
    netproxy_flags+=(-e HTTP_PROXY="${PROXY_URL}" -e http_proxy="${PROXY_URL}")
    netproxy_flags+=(-e HTTPS_PROXY="${PROXY_URL}" -e https_proxy="${PROXY_URL}")
else
    for v in HTTP_PROXY http_proxy HTTPS_PROXY https_proxy ALL_PROXY all_proxy; do
        [ -n "${!v:-}" ] && netproxy_flags+=(-e "${v}=${!v}")
    done
fi

# Docker creates empty dirs for bind sources it cannot see, so probe for a
# marker file in the build dir; docker's own output (including the first image
# pull) stays visible. The build dir is mounted at the preset's path.
echo "== Checking docker and the mount points =="
marker=".appimage-mount-probe.$$"
: > "${BUILD_DIR}/${marker}"
probe_build_mount=()
if [ "${BUILD_DIR}" != "${MIXXX_ROOT}/build-appimage" ]; then
    # Mirror the real mount (build-appimage inside the source mount) so the
    # marker check exercises the nested mount, not a parent-mount directory.
    probe_build_mount=(-v "${BUILD_DIR}:/p/src/build-appimage:ro")
fi
probe_status=0
docker run --rm ${netproxy_flags[@]+"${netproxy_flags[@]}"} \
        -v "${MIXXX_ROOT}:/p/src:ro" \
        ${probe_build_mount[@]+"${probe_build_mount[@]}"} \
        -v "${CACHE_DIR}:/p/cache:ro" \
        -v "${BUILDENV_SRC}:/p/buildenv:ro" \
        "${IMAGE}" bash -c "test -f /p/src/CMakeLists.txt -a -f /p/src/build-appimage/${marker} -a -d /p/cache -a -d /p/buildenv" \
        || probe_status=$?
rm -f "${BUILD_DIR}/${marker}"
if [ "${probe_status}" -ne 0 ]; then
    echo "ERROR: docker cannot use ${MIXXX_ROOT}, ${BUILD_DIR}, ${CACHE_DIR} and ${BUILDENV_SRC} with ${IMAGE}." >&2
    echo "Check that the daemon is running, that your user may use it (docker group or sudo), and that it can see these paths." >&2
    exit 2
fi

nested_build_mount=()
if [ "${BUILD_DIR}" != "${MIXXX_ROOT}/build-appimage" ]; then
    nested_build_mount=(-v "${BUILD_DIR}:${CONTAINER_BUILD_DIR}")
fi
run_flags=(
    --rm
    --add-host host.docker.internal:host-gateway
    -v "${MIXXX_ROOT}:/src"
    ${nested_build_mount[@]+"${nested_build_mount[@]}"}
    -v "${CACHE_DIR}/dnf:/var/cache/dnf"
    -v "${CACHE_DIR}/cmake:/opt/cmake"
    -v "${CACHE_DIR}/ccache:/cache/ccache"
    -v "${BUILDENV_SRC}:/cache/buildenv${buildenv_mount_opt}"
    -e MIXXX_SOURCE_DIR=/src
    -e MIXXX_CMAKE_DIR=/opt/cmake
    -e CCACHE_DIR=/cache/ccache
    -e BUILDENV_BASEPATH=/cache/buildenv
    -e HOST_UID="$(id -u)"
    -e HOST_GID="$(id -g)"
    -e MIXXX_APPIMAGE_IN_CONTAINER=1
    -e "WRAPPER_MODE=${MODE}"
)
for v in BUILDENV_NAME BUILDENV_BRANCH BUILDENV_URL BUILDENV_SHA256 VCPKG_TARGET_TRIPLET; do
    [ -n "${!v:-}" ] && run_flags+=(-e "${v}=${!v}")
done
run_flags+=(${netproxy_flags[@]+"${netproxy_flags[@]}"})

echo "== Running ${IMAGE} (mode: ${MODE}) =="
echo "   sources: ${MIXXX_ROOT} (writable, like CI's checkout)"
echo "   build  : ${BUILD_DIR} (at ${CONTAINER_BUILD_DIR} in the container)"
echo "   cache  : ${CACHE_DIR}"
echo "   buildenv: ${BUILDENV_SRC} (${buildenv_note})"
echo "   proxy  : ${PROXY_URL:-<none>}"

if [ "${MODE}" = shell ]; then
    docker run -it "${run_flags[@]}" "${IMAGE}" bash /src/tools/appimage_build.sh
else
    docker run -i "${run_flags[@]}" "${IMAGE}" bash /src/tools/appimage_build.sh
fi
