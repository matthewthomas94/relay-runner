#!/bin/bash
# build-git.sh — build the pinned Git that Relay Runner ships inside the app,
# so a Mac without Apple's command line developer tools never meets the
# /usr/bin/git launcher and its install dialog (RR-569). Prints the build
# folder, which holds:
#
#   git/                      the tree build-dmg.sh copies to
#                             Contents/Resources/git: bin/git, libexec/git-core,
#                             share/git-core/templates, COPYING, LGPL-2.1 and
#                             SOURCE.txt (version, source link and checksum)
#   git-<version>.tar.xz      the verified source the binaries were built
#                             from, published beside each release (GPLv2 §3)
#
# The source tarball is checked against the SHA-256 pinned below, taken from
# kernel.org's signed sha256sums.asc, before anything is extracted. The build
# links only macOS system libraries (checked with otool), is relocatable
# (RUNTIME_PREFIX), and is cached under .build/git/ until the pin, the build
# revision or the deployment target changes.
#
#   GIT_SOURCE_ARCHIVE   Optional local copy of the tarball to use instead of
#                        downloading. It must still match the pinned checksum.
#   GIT_BUILD_CACHE_DIR  Optional cache root (default .build/git).

set -euo pipefail

GIT_VERSION="2.56.1"
GIT_SOURCE_SHA256="f0b0bf89264b9bd2e1c640363e7529643989da76281600473c50745cd34a607f"
GIT_SOURCE_URL="https://www.kernel.org/pub/software/scm/git/git-${GIT_VERSION}.tar.xz"
# Bump when the flags or the pruning below change, so cached builds rebuild.
GIT_BUILD_REVISION="1"
# Matches LSMinimumSystemVersion in Info.plist. The app is arm64-only.
DEPLOYMENT_TARGET="14.0"
ARCH="arm64"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CACHE_ROOT="${GIT_BUILD_CACHE_DIR:-$PROJECT_ROOT/.build/git}"
BUILD_KEY="v${GIT_VERSION}-r${GIT_BUILD_REVISION}-macos${DEPLOYMENT_TARGET}-${ARCH}"
OUTPUT_DIR="$CACHE_ROOT/$BUILD_KEY"
TREE="$OUTPUT_DIR/git"
TARBALL="$OUTPUT_DIR/git-${GIT_VERSION}.tar.xz"
MARKER="$OUTPUT_DIR/.verified"
MARKER_TEXT="$GIT_SOURCE_SHA256 $BUILD_KEY"

# The programs Relay keeps. Everything else the install drops (Perl, Python
# and Tcl stand-ins, servers, mail and IMAP tools, Scalar) is removed.
KEPT_PROGRAMS=(
    bin/git
    libexec/git-core/git-remote-http
    libexec/git-core/git-sh-i18n--envsubst
)

if [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$MARKER_TEXT" ] \
    && [ -x "$TREE/bin/git" ] && [ -f "$TARBALL" ]; then
    echo "$OUTPUT_DIR"
    exit 0
fi

rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"

if [ -n "${GIT_SOURCE_ARCHIVE:-}" ]; then
    cp "$GIT_SOURCE_ARCHIVE" "$TARBALL"
else
    echo "==> Downloading git-${GIT_VERSION}.tar.xz" >&2
    curl -fsSL --retry 3 --retry-delay 2 -o "$TARBALL" "$GIT_SOURCE_URL"
fi
ACTUAL_SHA256="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$GIT_SOURCE_SHA256" ]; then
    echo "error: git-${GIT_VERSION}.tar.xz checksum mismatch" >&2
    echo "  expected: $GIT_SOURCE_SHA256" >&2
    echo "  actual:   $ACTUAL_SHA256" >&2
    rm -rf "$OUTPUT_DIR"
    exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/relay-git-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
tar -xf "$TARBALL" -C "$WORK"
SOURCE="$WORK/git-${GIT_VERSION}"
STAGE="$WORK/stage"

# No Homebrew, Fink or MacPorts libraries, no gettext, Perl, Python, Tcl,
# expat or OpenSSL: the result must run on a Mac that has none of them.
# RUNTIME_PREFIX finds libexec/ and share/ from the executable's own folder,
# so the tree works wherever the app is. Only git, upload-pack, receive-pack
# and upload-archive keep dashed names.
echo "==> Building Git ${GIT_VERSION} (${ARCH}, macOS ${DEPLOYMENT_TARGET}+)" >&2
make -C "$SOURCE" -j"$(/usr/sbin/sysctl -n hw.ncpu)" \
    prefix=/ \
    RUNTIME_PREFIX=YesPlease \
    NO_HOMEBREW=YesPlease NO_FINK=YesPlease NO_DARWIN_PORTS=YesPlease \
    NO_GETTEXT=YesPlease NO_PERL=YesPlease NO_PYTHON=YesPlease NO_TCLTK=YesPlease \
    NO_EXPAT=YesPlease NO_OPENSSL=YesPlease \
    SKIP_DASHED_BUILT_INS=YesPlease INSTALL_SYMLINKS=YesPlease \
    CFLAGS="-O2 -arch $ARCH -mmacosx-version-min=$DEPLOYMENT_TARGET" \
    LDFLAGS="-arch $ARCH -mmacosx-version-min=$DEPLOYMENT_TARGET" \
    DESTDIR="$STAGE" \
    install >"$WORK/build.log" 2>&1 || {
        tail -40 "$WORK/build.log" >&2
        echo "error: the Git build failed" >&2
        exit 1
    }

# Keep the Git Relay uses; drop the rest of the install.
for path in \
    bin/git-cvsserver bin/git-shell bin/scalar \
    libexec/git-core/git-archimport libexec/git-core/git-cvsexportcommit \
    libexec/git-core/git-cvsimport libexec/git-core/git-cvsserver \
    libexec/git-core/git-daemon libexec/git-core/git-http-backend \
    libexec/git-core/git-http-fetch libexec/git-core/git-imap-send \
    libexec/git-core/git-instaweb libexec/git-core/git-p4 \
    libexec/git-core/git-send-email libexec/git-core/git-shell \
    libexec/git-core/git-svn libexec/git-core/scalar \
    share/bash-completion; do
    rm -rf "${STAGE:?}/$path"
done
# Local clones and pushes start upload-pack and receive-pack by name, from
# Git's own exec path; SKIP_DASHED_BUILT_INS leaves those in bin/ only.
for name in git-upload-pack git-receive-pack git-upload-archive; do
    ln -sf ../../bin/git "$STAGE/libexec/git-core/$name"
done

# Every Mach-O must be one Relay keeps, and link only macOS's own libraries.
while IFS= read -r file; do
    relative="${file#"$STAGE"/}"
    kept=false
    for program in "${KEPT_PROGRAMS[@]}"; do
        [ "$relative" = "$program" ] && kept=true
    done
    if [ "$kept" != true ]; then
        echo "error: unexpected program in the Git build: $relative" >&2
        exit 1
    fi
    foreign="$(otool -L "$file" | tail -n +2 | awk '{print $1}' \
        | grep -v -E '^(/usr/lib/|/System/Library/)' || true)"
    if [ -n "$foreign" ]; then
        echo "error: $relative links outside macOS: $foreign" >&2
        exit 1
    fi
done < <(find "$STAGE" -type f -perm +111 -exec sh -c 'file "$1" | grep -q Mach-O && echo "$1"' _ {} \;)

cp "$SOURCE/COPYING" "$STAGE/COPYING"
cp "$SOURCE/LGPL-2.1" "$STAGE/LGPL-2.1"
cat > "$STAGE/SOURCE.txt" <<SOURCE_EOF
Git ${GIT_VERSION}, as shipped in Relay Runner

Git is free software, distributed under the GNU General Public License
version 2 (COPYING; some parts under LGPL-2.1). Relay Runner runs it as a
separate program for Macs without Apple's command line developer tools.

Source: ${GIT_SOURCE_URL}
SHA-256: ${GIT_SOURCE_SHA256}
The same tarball is published with each Relay Runner release as
git-${GIT_VERSION}.tar.xz.

Built unmodified for macOS ${DEPLOYMENT_TARGET} or later (${ARCH}) with:
  make prefix=/ RUNTIME_PREFIX=YesPlease NO_HOMEBREW=YesPlease NO_FINK=YesPlease
  NO_DARWIN_PORTS=YesPlease NO_GETTEXT=YesPlease NO_PERL=YesPlease
  NO_PYTHON=YesPlease NO_TCLTK=YesPlease NO_EXPAT=YesPlease NO_OPENSSL=YesPlease
  SKIP_DASHED_BUILT_INS=YesPlease INSTALL_SYMLINKS=YesPlease install
Servers, mail tools, Scalar and the Perl, Python and Tcl commands were left
out of the installed tree.
SOURCE_EOF

# The relocated tree answers for itself and makes a commit.
REPORTED="$("$STAGE/bin/git" --version)"
if [ "$REPORTED" != "git version ${GIT_VERSION}" ]; then
    echo "error: the built Git reports '$REPORTED'" >&2
    exit 1
fi
SMOKE="$WORK/smoke"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$WORK" \
    "$STAGE/bin/git" -c init.defaultBranch=main init -q "$SMOKE"
GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$WORK" \
    "$STAGE/bin/git" -C "$SMOKE" -c user.name=Relay -c user.email=relay@localhost \
    commit -q --allow-empty -m smoke

mv "$STAGE" "$TREE"
printf '%s\n' "$MARKER_TEXT" > "$MARKER"
echo "$OUTPUT_DIR"
