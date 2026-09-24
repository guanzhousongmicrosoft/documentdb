#!/bin/bash

# fail if trying to reference a variable that is not set.
set -u

# exit immediately if a command exits with a non-zero status
set -e

source="${BASH_SOURCE[0]}"
while [[ -h $source ]]; do
   scriptroot="$( cd -P "$( dirname "$source" )" && pwd )"
   source="$(readlink "$source")"

   # if $source was a relative symlink, we need to resolve it relative to the path where the
   # symlink file was located
   [[ $source != /* ]] && source="$scriptroot/$source"
done
scriptDir="$( cd -P "$( dirname "$source" )" && pwd )"
echo "scriptDir: $scriptDir"

. $scriptDir/setup_versions.sh
MATH_LIB_VERSION=$(GetIntelDecimalMathLibVersion)

MATH_LIB_WITH_VERSION="IntelRDFPMathLib"$MATH_LIB_VERSION

pushd $INSTALL_DEPENDENCIES_ROOT

# If not set only then set below variables
if [ -z ${DESTINSTALLDIR+x} ]; then
    DESTINSTALLDIR="/usr"
fi

if [ -z ${CLEANUP_SETUP+x} ]; then
    CLEANUP_SETUP="0"
fi

if [ -z ${PKG_CONFIG_INSTALL_PATH+x} ]; then

    PkgConfigInstallDirectories="$(pkg-config pkg-config --variable=pc_path)";
    # take the first path
    PKG_CONFIG_INSTALL_PATH=${PkgConfigInstallDirectories%%:*}
fi

if [ -z ${PKG_CONFIG_INSTALL_PATH+x} ]; then
    echo "PKG_CONFIG_INSTALL_PATH must be specified"
    exit 1;
fi

# Create the folders and download Intel RDF MathLib
rm -rf $MATH_LIB_WITH_VERSION
mkdir -p $MATH_LIB_WITH_VERSION/lib/intelmathlib
mkdir -p $PKG_CONFIG_INSTALL_PATH

# Pipeline is not copying the files properly, so creating the structure upfront
mkdir -p $DESTINSTALLDIR/lib/intelmathlib

echo "Moving to $MATH_LIB_WITH_VERSION/lib/intelmathlib"
cd $MATH_LIB_WITH_VERSION/lib/intelmathlib

# Called under if !, which suspends set -e, so every step is chained explicitly.

# This repo is based on Intel Decimal Floating-Point Math Library, with patches applied to support more architecture types
FetchFromLaunchpad()
{
    git init && git remote add origin https://git.launchpad.net/ubuntu/+source/intelrdfpmath || return 1

    # launchpad.net occasionally returns transient HTTP 503/504s.
    for attempt in 1 2 3; do
        git fetch --depth 1 origin "$MATH_LIB_VERSION" && git checkout FETCH_HEAD && return 0
        [ "$attempt" -eq 3 ] && break
        echo "git fetch failed (attempt $attempt), retrying in 5s..."
        sleep 5
    done

    echo "git fetch failed after 3 attempts"
    return 1
}

# Launchpad's tag is Debian's upstream tarball with debian/patches applied, so rebuild the same tree from Debian's CDN.
FetchFromDebian()
{
    local debianVersion=${MATH_LIB_VERSION#applied/}
    local baseUrl=https://deb.debian.org/debian/pool/main/i/intelrdfpmath
    local origTar=intelrdfpmath_${debianVersion%-*}.orig.tar.gz
    local debianTar=intelrdfpmath_${debianVersion}.debian.tar.xz
    local downloadDir=$(mktemp -d)

    echo "Falling back to $baseUrl"
    # git init so git apply resolves patch paths here, not in an enclosing checkout.
    find . -mindepth 1 -delete &&
        git init &&
        curl -fsSL --retry 3 -o $downloadDir/$origTar $baseUrl/$origTar &&
        curl -fsSL --retry 3 -o $downloadDir/$debianTar $baseUrl/$debianTar &&
        echo "$INTEL_DECIMAL_MATH_LIB_ORIG_SHA256  $downloadDir/$origTar" | sha256sum -c - &&
        echo "$INTEL_DECIMAL_MATH_LIB_DEBIAN_SHA256  $downloadDir/$debianTar" | sha256sum -c - &&
        tar -xzf $downloadDir/$origTar &&
        tar -xJf $downloadDir/$debianTar &&
        grep -Ev '^(#|$)' debian/patches/series | while read -r patch; do
            git apply -p1 debian/patches/$patch || exit 1
        done
    local status=$?

    rm -rf $downloadDir
    return $status
}

if ! FetchFromLaunchpad && ! FetchFromDebian; then
    echo "Could not download Intel Decimal Math Library $MATH_LIB_VERSION"
    exit 1
fi

# Build the library with -fPIC so that it is linked properly and also other variables are defined to configure the library
cd LIBRARY
make -sj$(cat /proc/cpuinfo | grep -c "processor") _CFLAGS_OPT=-fPIC CC=gcc CALL_BY_REF=0 GLOBAL_RND=0 GLOBAL_FLAGS=0 UNCHANGED_BINARY_FLAGS=0

# Create a package config file to easily locate the lib
cd $INSTALL_DEPENDENCIES_ROOT/$MATH_LIB_WITH_VERSION
touch intelmathlib.pc
echo "prefix=$DESTINSTALLDIR/lib/intelmathlib" >> intelmathlib.pc
echo 'libdir=${prefix}/LIBRARY' >> intelmathlib.pc
echo 'includedir=${prefix}/LIBRARY/src' >> intelmathlib.pc
echo '' >> intelmathlib.pc
echo 'Name: intelmathlib' >> intelmathlib.pc
echo 'Description: Intel Decimal Floating point math library' >> intelmathlib.pc
echo 'Version: 2.0 Update 2' >> intelmathlib.pc
echo 'Cflags: -I${includedir}' >> intelmathlib.pc
echo 'Libs: -L${libdir} -lbid' >> intelmathlib.pc

# Copy Library to Destination
cd $INSTALL_DEPENDENCIES_ROOT
cp -R -v $MATH_LIB_WITH_VERSION/* $DESTINSTALLDIR/
cp -v $MATH_LIB_WITH_VERSION/intelmathlib.pc $PKG_CONFIG_INSTALL_PATH


popd

if [ "$CLEANUP_SETUP" == "1" ]; then
    rm -rf $INSTALL_DEPENDENCIES_ROOT/$MATH_LIB_WITH_VERSION
fi
