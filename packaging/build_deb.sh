#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Builds Debian's newest chrony with this branch's patches added, for an
# older release, in a container of that release: CHRONY_SOURCE_RELEASE's
# source package, each commit since CHRONY_BASE outside packaging/ and
# .github/ appended to its debian/patches.
#
# Usage: packaging/build_deb.sh RELEASE [OUTPUT_DIRECTORY]   (default dist)
#        RELEASE: the Debian release to build for, e.g. trixie
#
# packaging/debian-version sets CHRONY_SOURCE, CHRONY_SOURCE_RELEASE,
# CHRONY_BASE and CHRONY_REVISION.

set -euo pipefail

PACKAGING=$(cd "$(dirname "$0")" && pwd)
readonly PACKAGING
# shellcheck source=packaging/debian-version
source "${PACKAGING}/debian-version"
readonly CHRONY_SOURCE CHRONY_SOURCE_RELEASE CHRONY_BASE CHRONY_REVISION

# Runs in the container, as root, in an empty directory: /patches holds
# the patches, /output is the output directory, $1 the caller's uid:gid.
build() {
  local owner=$1 patch release version
  export DEBIAN_FRONTEND=noninteractive
  # shellcheck source=/dev/null
  release=$(source /etc/os-release && echo "${VERSION_CODENAME}")
  # shellcheck source=/dev/null
  version="${CHRONY_SOURCE}~${CHRONY_REVISION}+deb$(source /etc/os-release && echo "${VERSION_ID}")"
  printf '%s\n' "Types: deb-src" "URIs: http://deb.debian.org/debian" \
    "Suites: ${CHRONY_SOURCE_RELEASE}" "Components: main" \
    "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg" \
    > /etc/apt/sources.list.d/source.sources
  apt-get update -q
  apt-get install -q -y --no-install-recommends build-essential devscripts quilt
  apt-get source -q "chrony=${CHRONY_SOURCE}"
  cd chrony-*/
  # What an older release cannot meet: its debhelper's newest stable level
  # is 13, and bookworm's libseccomp is older than asked for.  Level 13
  # wants what 14 does unasked: the substitution variables in Depends, and
  # dh_installsysusers, which makes the _chrony user.
  sed -i -e 's/debhelper-compat (= 14)/debhelper-compat (= 13)/' \
    -e 's/libseccomp-dev (>= [^)]*)/libseccomp-dev/' \
    -e "/^Package: chrony\$/,/^Depends:\$/ s/^Depends:\$/Depends:\\n \${misc:Depends},\\n \${shlibs:Depends},/" \
    debian/control
  sed -i 's/^\tdh \$@$/\tdh $@ --with installsysusers/' debian/rules
  grep -q 'shlibs:Depends' debian/control
  grep -q 'with installsysusers' debian/rules
  # $(DH_OVERRIDDEN_COMMAND), the dh_X of an override_dh_X target, is
  # newer than these releases' debhelper.
  awk '/^override_dh_[a-z_]+:/ { command = $0; sub(/^override_/, "", command);
         sub(/:.*/, "", command) }
       { gsub(/\$\(DH_OVERRIDDEN_COMMAND\)/, command); print }' \
    debian/rules > debian/rules.new
  chmod --reference=debian/rules debian/rules.new
  mv debian/rules.new debian/rules
  apt-get build-dep -q -y .
  for patch in /patches/*.patch; do
    cp "${patch}" debian/patches/
    basename "${patch}" >> debian/patches/series
  done
  DEBEMAIL=ch@murgatroid.com DEBFULLNAME="Christopher Hoover" \
    dch --force-bad-version --newversion "${version}" --distribution "${release}" \
    --force-distribution "tempcomp: add tau option; built for ${release}."
  dpkg-buildpackage -b -us -uc
  cp ../chrony_*.deb /output/
  chown "${owner}" /output/chrony_*.deb
}

main() {
  local release=${1:?usage: build_deb.sh RELEASE [OUTPUT_DIRECTORY]}
  local output=${2:-dist}
  mkdir -p "${output}"
  output=$(cd "${output}" && pwd)
  # Global: the EXIT trap runs after main has returned.
  patches=$(mktemp -d)
  trap 'rm -rf "${patches}"' EXIT
  chmod 755 "${patches}"
  git -C "${PACKAGING}/.." format-patch --quiet -o "${patches}" \
    "${CHRONY_BASE}..HEAD" -- . ':!packaging' ':!.github'
  if ! compgen -G "${patches}/*.patch" > /dev/null; then
    echo "no patches since ${CHRONY_BASE}" >&2
    exit 1
  fi
  chmod 644 "${patches}"/*.patch
  docker run --rm \
    -v "${patches}:/patches:ro" -v "${output}:/output" \
    -v "${PACKAGING}:/packaging:ro" -w /build \
    "debian:${release}" /packaging/build_deb.sh --in-container \
    "$(id -u):$(id -g)"
}

if [[ ${1:-} == --in-container ]]; then
  build "$2"
else
  main "$@"
fi
