#!/bin/bash
# this is part of https://github.com/DeveloperMindset-com/openmp-mobile
# MIT License
# Author: Eugene Hauptmann eugene@reactivelions.com

set -e

NAME="openmp"
VERSION="23.1.7"
DIST="dist"
BUILD="build"
LLVM_PROJECT="llvm-project"
BUILD_SHARED_LIBS=OFF
CMAKE_BUILD_TYPE=Release
CPU_CORES=$(sysctl -n hw.ncpu)
CMAKE_TOOLCHAIN_FILE="$PWD/extra/ios.toolchain.cmake"
ENABLE_ARC=0
ENABLE_BITCODE=0
ENABLE_VISIBILITY=1
NODE=$(which node)
PARALLEL=OFF # ON|OFF
# TARGETS=("13.1")
# ARCHS=("Catalyst;arm64")
# PLATFORMS=("MAC_CATALYST_ARM64")

# oldest deployment targets and archs supported by Xcode 27
TARGETS=("15.0" "15.0" "12.0" "9.0" "9.0" "15.0" "15.0" "1.0" "1.0")
ARCHS=("arm64;arm64e" "arm64;x86_64" "arm64;arm64e;x86_64" "arm64_32;arm64" "arm64;x86_64" "arm64" "arm64;x86_64" "arm64" "arm64")
PLATFORMS=("OS64" "SIMULATOR64" "MAC_UNIVERSAL" "WATCHOS" "SIMULATOR_WATCHOS" "TVOS" "SIMULATOR_TVOS" "VISIONOS" "SIMULATOR_VISIONOS")

ROOT=$PWD
LOGS="$ROOT/logs"
FRAMEWORK_OUTPUT="$ROOT/$DIST/$NAME.xcframework"
CHECKSUM_FILE="$FRAMEWORK_OUTPUT.sha256"

function print()
{
    echo "=============================="
    echo $1
    echo "=============================="
}

function replace()
{
  local NUMBER=$1
  local LINE=$2
  local FILE=$3

  /usr/bin/perl -n -i -e "print unless $. == $NUMBER" $FILE
  /usr/bin/perl -pi -e "print \"\n\" if $. == $NUMBER" $FILE
  /usr/bin/perl -pi -e "print '$LINE' if $. == $NUMBER" $FILE
}

function fail()
{
    echo "ERROR: $1" >&2
    exit 1
}

# verify_zip <zip> - fails unless the zip has a root Info.plist and one libomp.a per platform
function verify_zip()
{
    local ZIP=$1
    local ENTRIES

    ENTRIES=$(unzip -Z1 "$ZIP") || fail "$ZIP is not a valid zip"
    echo "$ENTRIES" | grep -qx "$NAME.xcframework/Info.plist" || fail "$ZIP has no $NAME.xcframework/Info.plist"

    local COUNT=$(echo "$ENTRIES" | grep -c "/libomp\.a$")
    [ "$COUNT" -eq "${#PLATFORMS[@]}" ] || fail "$ZIP contains $COUNT/${#PLATFORMS[@]} copies of libomp.a"
}

function clear()
{
    rm -rf "$ROOT/$NAME"
    rm -rf "$ROOT/$LLVM_PROJECT"
    rm -rf "$ROOT/$BUILD"
    rm -rf "$ROOT/$DIST"

    rm -rf $LOGS
    mkdir -p $LOGS
}

function download()
{
    # since LLVM 17 OpenMP is no longer released as a standalone tarball and
    # since LLVM 21 it can only be built through <llvm-project>/runtimes
    print "Downloading LLVM $VERSION source code"
    FILENAME="llvm-project-$VERSION.src.tar.xz"
    SOURCE="llvm-project-$VERSION.src"
    curl -fL -O "https://github.com/llvm/llvm-project/releases/download/llvmorg-$VERSION/$FILENAME"
    mkdir -p $LLVM_PROJECT
    tar xf $FILENAME --strip-components=1 -C $LLVM_PROJECT \
        "$SOURCE/openmp" \
        "$SOURCE/cmake" \
        "$SOURCE/runtimes" \
        "$SOURCE/llvm/cmake" \
        "$SOURCE/llvm/utils/llvm-lit" \
        "$SOURCE/third-party"
    rm -f "$FILENAME"

    print "Downloading ios.toolchain.cmake"
    cd extra
    rm -rf ios.toolchain.cmake
    curl -fL -O https://raw.githubusercontent.com/leetal/ios-cmake/master/ios.toolchain.cmake
    cd $ROOT
}

# Ninja can only target a single arch per configure with ios.toolchain.cmake
# (and the Xcode generator doesn't produce libomp.a from its object library),
# so every arch is built on its own and merged with lipo
function configure()
{
    ARCH=$1
    PLATFORM=$2
    TARGET=$3
    SLICE=$4
    BUILD_DIR="$ROOT/$BUILD/$NAME/$SLICE"
    OUTPUT="$ROOT/$BUILD/$NAME/install/$SLICE"

    echo "Configuring $NAME for $ARCH in $OUTPUT"

    rm -rf $BUILD_DIR
    mkdir -p $BUILD_DIR

    cmake "$ROOT/$LLVM_PROJECT/runtimes"\
        -G Ninja\
        -B $BUILD_DIR\
        -DLLVM_ENABLE_RUNTIMES=openmp\
        -DLLVM_INCLUDE_TESTS=OFF\
        -DLLVM_INCLUDE_DOCS=OFF\
        -DOPENMP_ENABLE_LIBOMPTARGET=OFF\
        -DBUILD_SHARED_LIBS=$BUILD_SHARED_LIBS\
        -DCMAKE_TOOLCHAIN_FILE=$CMAKE_TOOLCHAIN_FILE\
        -DCMAKE_BUILD_TYPE=$CMAKE_BUILD_TYPE\
        -DCMAKE_INSTALL_PREFIX=$OUTPUT\
        -DPLATFORM=$PLATFORM\
        -DENABLE_BITCODE=$ENABLE_BITCODE\
        -DENABLE_ARC=$ENABLE_ARC\
        -DENABLE_VISIBILITY=$ENABLE_VISIBILITY\
        -DDEPLOYMENT_TARGET=$TARGET\
        -DARCHS=$ARCH\
        -DLIBOMP_ENABLE_SHARED=OFF\
        -DLIBOMP_USE_HWLOC=OFF\
        -DLIBOMP_FORTRAN_MODULES=OFF
}

function build()
{
    SLICE=$1
    BUILD_DIR="$ROOT/$BUILD/$NAME/$SLICE"

    cmake --build $BUILD_DIR -j $CPU_CORES
}

function install()
{
    SLICE=$1
    BUILD_DIR="$ROOT/$BUILD/$NAME/$SLICE"
    OUTPUT="$ROOT/$BUILD/$NAME/install/$SLICE"

    rm -rf "$OUTPUT"
    mkdir -p $OUTPUT

    cmake --build $BUILD_DIR --target install
}

# merge_slices <platform> <slice>... - lipo the slices into install/<platform>
function merge_slices()
{
    local PLATFORM=$1
    shift
    local INSTALL="$ROOT/$BUILD/$NAME/install"
    local OUTPUT="$INSTALL/$PLATFORM"
    local INPUTS=()

    rm -rf "$OUTPUT"
    mkdir -p "$OUTPUT/lib"
    cp -R "$INSTALL/$1/include" "$OUTPUT/"

    for SLICE in "$@"; do
        INPUTS+=("$INSTALL/$SLICE/lib/libomp.a")
    done

    lipo -create "${INPUTS[@]}" -output "$OUTPUT/lib/libomp.a"
    lipo -info "$OUTPUT/lib/libomp.a"
}

function framework()
{
    echo "Preparing framework for $NAME"

    # xcodebuild must create the output itself, don't pre-create it
    rm -rf "$FRAMEWORK_OUTPUT" "$FRAMEWORK_OUTPUT.zip"
    mkdir -p "$ROOT/$DIST"

    command="xcodebuild -create-xcframework"
    for PLATFORM in ${PLATFORMS[@]}; do
        OUTPUT="$ROOT/$BUILD/$NAME/install/$PLATFORM"
        [ -f "$OUTPUT/lib/libomp.a" ] || fail "missing $OUTPUT/lib/libomp.a, see $LOGS/$PLATFORM-*.log"
        command+=" -library $OUTPUT/lib/libomp.a -headers $OUTPUT/include"
    done

    command+=" -output $FRAMEWORK_OUTPUT"

    $command || fail "xcodebuild -create-xcframework failed"
    [ -s "$FRAMEWORK_OUTPUT/Info.plist" ] || fail "$FRAMEWORK_OUTPUT has no Info.plist"

    ditto -c -k --sequesterRsrc --keepParent "$FRAMEWORK_OUTPUT" "$FRAMEWORK_OUTPUT.zip"
    verify_zip "$FRAMEWORK_OUTPUT.zip"
    # openssl dgst -sha256 "$XCFRAMEWORK_FOLDER.zip"

    CHECKSUM=$(swift package compute-checksum "$FRAMEWORK_OUTPUT.zip")
    echo $CHECKSUM > $CHECKSUM_FILE
    echo "$CHECKSUM"
    update $CHECKSUM
}

function update()
{
    print "Updating the versions in SPM, Cocoapods"
    CHECKSUM=$1

    # SPM via Package.swift
    replace 4 "let version = \"$VERSION\"" "./Package.swift"
    replace 5 "let checksum = \"$CHECKSUM\"" "./Package.swift"

    # Cocoapods via OpenMP.podspec
    replace 2 "  version              = \"$VERSION\"" "./OpenMP.podspec"

    # Carthage via carthage/openmp-static-xcframework.json
    $NODE extra/update-carthage.js $VERSION
}

function single_platform()
{
    ARCH=$1
    PLATFORM=$2
    TARGET=$3
    LOG="$LOGS/$PLATFORM-$TARGET.log"

    print "Preparing single platform: $NAME for $ARCH on $PLATFORM:$TARGET"

    set +e
    (
        set -e
        SLICES=()

        for SINGLE_ARCH in ${ARCH//;/ }; do
            SLICE="$PLATFORM-$SINGLE_ARCH"
            SLICES+=("$SLICE")

            print "Configuring $NAME for $SINGLE_ARCH on $PLATFORM:$TARGET"
            configure $SINGLE_ARCH $PLATFORM $TARGET $SLICE

            print "Building $NAME for $SINGLE_ARCH on $PLATFORM:$TARGET"
            build $SLICE

            print "Installing $NAME for $SINGLE_ARCH on $PLATFORM:$TARGET"
            install $SLICE
        done

        print "Merging ${SLICES[*]} into $PLATFORM"
        merge_slices $PLATFORM "${SLICES[@]}"
    ) >> "$LOG" 2>&1
    STATUS=$?
    set -e

    if [ $STATUS -ne 0 ]; then
        tail -n 100 "$LOG" >&2
        fail "$NAME failed on $PLATFORM:$TARGET($ARCH), full log in $LOG"
    fi
}

function start()
{
    clear
    download

    PIDS=()
    for index in ${!ARCHS[@]}; do
        ARCH=${ARCHS[$index]}
        PLATFORM=${PLATFORMS[$index]}
        TARGET=${TARGETS[$index]}

        if [ $PARALLEL == "ON" ]
        then
            single_platform $ARCH $PLATFORM $TARGET & # ampersand enables platfrom runs in parallel
            PIDS+=($!)
        else
            single_platform $ARCH $PLATFORM $TARGET
        fi
    done

    for PID in ${PIDS[@]}; do
        wait $PID || fail "a parallel platform build failed, see $LOGS"
    done

    framework
}

function release()
{
    print "Releasing $VERSION"

    TAG="v$VERSION"
    NOTES="$ROOT/notes.txt"
    CHECKSUM=$(cat $CHECKSUM_FILE)

    verify_zip "$FRAMEWORK_OUTPUT.zip"
    [ "$(swift package compute-checksum "$FRAMEWORK_OUTPUT.zip")" == "$CHECKSUM" ] || fail "$FRAMEWORK_OUTPUT.zip doesn't match $CHECKSUM_FILE"

    # the tag must point at a pushed commit whose Package.swift has this checksum
    grep -qx "let checksum = \"$CHECKSUM\"" Package.swift || fail "Package.swift doesn't contain $CHECKSUM"
    git diff --quiet HEAD -- Package.swift OpenMP.podspec carthage/ || fail "commit the updated manifests first"
    git fetch -q origin && git merge-base --is-ancestor HEAD "@{u}" || fail "push HEAD before releasing"
    TARGET_COMMIT=$(git rev-parse HEAD)

    cd $FRAMEWORK_OUTPUT
    cd ../

    echo "# Release $VERSION" > $NOTES
    echo "" >> $NOTES
    echo "\`\`\`shell" >> $NOTES
    tree "$NAME.xcframework" >> $NOTES
    echo "\`\`\`" >> $NOTES
    echo "" >> $NOTES
    echo "Checksum - \`$CHECKSUM\`" >> $NOTES

    cd $ROOT

    if [ $(git tag -l "v$VERSION") ]; then
        git tag -d "v$VERSION"
    fi

    gh release create -d \
        -t "$VERSION" \
        -F $NOTES \
        --target $TARGET_COMMIT \
        $TAG \
        "$FRAMEWORK_OUTPUT.zip" \
        $CHECKSUM_FILE

    rm $NOTES

    gh release view $TAG -w
}

# start

if [ "$1" == "release" ]
then
    release
else
    start
fi
