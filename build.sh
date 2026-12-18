#!/usr/bin/env bash

set -e

SECONDS=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE=${LOG_FILE:-"$SCRIPT_DIR/build.log"}
mkdir -p "$(dirname "$LOG_FILE")"
exec > >(tee -a "$LOG_FILE") 2>&1
trap 'echo "=== build.sh exit code: $? ==="' EXIT
echo "=== $(date -u '+%Y-%m-%d %H:%M:%S UTC') build.sh $* ==="
USER="slakkystar"
HOSTNAME="slakkystar-github"
DEVICE_TARGET=${DEVICE_TARGET:-"lime"}
DEFCONFIG=${DEFCONFIG:-"vendor/lime-perf_defconfig"}
DTB_LIST=${DTB_LIST:-"bengal-1gb bengal-2gb bengal-iot-2gb bengal-iot bengal bengalp-iot-2gb bengalp-iot bengalp scuba-2gb scuba-iot-2gb scuba-iot scuba scubap-iot scubap rtic-mp-data"}
DTBO_LIST=${DTBO_LIST:-"bengal-qrd-overlay bengal-idp-usbc-1gb-overlay scuba-qrd-eldo-overlay scuba-qrd-non-eldo-overlay bengal-iot-idp-usbc-2gb-overlay bengal-idp-1gb-overlay scuba-iot-idp-overlay scuba-idp-overlay bengal-idp-overlay bengalp-iot-idp-2gb-overlay scuba-iot-qrd-eldo-overlay bengalp-iot-idp-usbc-overlay bengal-idp-usbc-overlay scuba-iot-idp-usbc-overlay scuba-idp-usbc-overlay bengalp-iot-idp-overlay bengal-iot-idp-overlay bengal-idp-usbc-2gb-overlay bengal-rumi-overlay bengal-iot-idp-usbc-overlay bengalp-idp-overlay bengal-idp-2gb-overlay scuba-rumi-overlay scuba-iot-qrd-non-eldo-overlay bengal-iot-idp-2gb-overlay bengalp-iot-idp-usbc-2gb-overlay"}
KSU=${KSU:-"false"}
KCFLAGS_W=${KCFLAGS_W:-"true"}
TOOLCHAIN_BASE="/tmp/toolchains"
SDCLANG_VERSION=${SDCLANG_VERSION:-"10.0.7"}
SDCLANG_DIR="$TOOLCHAIN_BASE/sdclang-$SDCLANG_VERSION"
SDCLANG_URL=${SDCLANG_URL:-""}
GCC64_DIR="$TOOLCHAIN_BASE/gcc64"
GCC32_DIR="$TOOLCHAIN_BASE/gcc32"

OUT_DIR="$(pwd)/out"
CCACHE_DIR="${HOME}/.ccache"
CCACHE_SIZE=${CCACHE_SIZE:-"7.5G"}
ZIPNAME=${ZIPNAME:-""}

export TERM=xterm
export DEBIAN_FRONTEND=noninteractive

red='\033[0;31m'
green='\033[0;32m'
blue='\033[0;34m'
reset='\033[0m'

msg() { echo -e "${blue}INFO: ${reset}$1"; }
error() {
    echo -e "${red}ERROR: ${reset}$1"
    exit 1
}

setup_deps() {
    local deps_lists=(aptitude bc bison build-essential ccache cpio curl flex git lz4 make perl python-is-python3 tar unzip wget zip libssl-dev libtinfo5 tzdata)
    apt-get update -y
    apt-get install -y "${deps_lists[@]}"
}

fetch_toolchains() {
    if [ "${UPDATE_TOOLCHAINS:-}" = "true" ]; then
        msg "Cleaning up old toolchains cache..."
        rm -rf "$TOOLCHAIN_BASE"
        rm -rf "$CCACHE_DIR"
        mkdir -p "$CCACHE_DIR"
    fi

    mkdir -p "$TOOLCHAIN_BASE"

    if [ ! -x "$SDCLANG_DIR/bin/clang" ]; then
        msg "Fetching SDLLVM $SDCLANG_VERSION..."
        rm -rf "$SDCLANG_DIR"
        mkdir -p "$SDCLANG_DIR"

        if [ -z "$SDCLANG_URL" ]; then
            if [ "$SDCLANG_VERSION" = "8.0.12" ]; then
                SDCLANG_URL="https://github.com/proprietary-stuff/llvm-arm-toolchain-ship-8.0.git"
            elif [ "$SDCLANG_VERSION" = "10.0.7" ]; then
                SDCLANG_URL="https://github.com/sticpaper/Snapdragon-LLVM-ARM-Compiler-10.0.7-for-Android-NDK.git"
            else
                error "SDCLANG_URL is required for SDLLVM $SDCLANG_VERSION"
            fi
        fi

        case "$SDCLANG_URL" in
        *.tar.gz|*.tgz)
            curl -fL --retry 3 -o /tmp/sdclang.tar.gz "$SDCLANG_URL"
            tar -xzf /tmp/sdclang.tar.gz -C "$SDCLANG_DIR" --strip-components=1
            rm -f /tmp/sdclang.tar.gz
            ;;
        *)
            if git clone --depth=1 --filter=blob:none --no-checkout \
                "$SDCLANG_URL" "$SDCLANG_DIR"; then
                # Only clang, its resource dir and runtime libraries are
                # needed; the repo also ships 1.2 GB of unrelated tools/libs.
                if git -C "$SDCLANG_DIR" sparse-checkout init --no-cone 2>/dev/null || \
                    git -C "$SDCLANG_DIR" sparse-checkout init; then
                    if ! git -C "$SDCLANG_DIR" sparse-checkout set \
                        '/bin/clang' '/lib' '/libexec' '/share'; then
                        git -C "$SDCLANG_DIR" sparse-checkout disable || true
                    fi
                fi
                if ! git -C "$SDCLANG_DIR" checkout; then
                    rm -rf "$SDCLANG_DIR"
                    git clone --depth=1 "$SDCLANG_URL" "$SDCLANG_DIR"
                fi
            else
                rm -rf "$SDCLANG_DIR"
                git clone --depth=1 "$SDCLANG_URL" "$SDCLANG_DIR"
            fi
            ;;
        esac

        [ -x "$SDCLANG_DIR/bin/clang" ] || error "clang not found at $SDCLANG_DIR/bin/clang"
    else
        msg "SDLLVM already exists"
    fi

    if [ ! -d "$GCC64_DIR" ]; then
        msg "Cloning GCC64 (aarch64-linux-android-4.9)..."
        git clone https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9 \
            -b android10-release --depth=1 "$GCC64_DIR"
    else
        msg "GCC64 already exists"
    fi

    if [ ! -d "$GCC32_DIR" ]; then
        msg "Cloning GCC32 (arm-linux-androideabi-4.9)..."
        git clone https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/arm/arm-linux-androideabi-4.9 \
            -b android10-release --depth=1 "$GCC32_DIR"
    else
        msg "GCC32 already exists"
    fi
}

setup_kernelsu() {
    if [ "$KSU" != "true" ]; then
        return
    fi

    msg "Setting up KernelSU v0.9.5..."
    local setup_script
    setup_script=$(mktemp)
    curl -fLSs -o "$setup_script" "https://raw.githubusercontent.com/tiann/KernelSU/v0.9.5/kernel/setup.sh"
    bash "$setup_script" v0.9.5
    rm -f "$setup_script"
    [ -L drivers/kernelsu ] || error "KernelSU setup failed"
    export IS_KSU_ENABLED=true
}

case "$1" in
"--setup-deps")
    setup_deps
    exit 0
    ;;
"--fetch-toolchains")
    fetch_toolchains
    exit 0
    ;;
"--clean")
    msg "Cleaning..."
    rm -rf "$OUT_DIR" AnyKernel3
    make clean mrproper
    exit 0
    ;;
*)
    ;;
esac

if [ ! -x "$SDCLANG_DIR/bin/clang" ] || [ ! -d "$GCC64_DIR" ] || [ ! -d "$GCC32_DIR" ]; then
    fetch_toolchains
fi

export KBUILD_BUILD_USER=$USER
export KBUILD_BUILD_HOST=$HOSTNAME
export PATH="$SDCLANG_DIR/bin:$GCC64_DIR/bin:$GCC32_DIR/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export LD_LIBRARY_PATH="$SDCLANG_DIR/lib:$SDCLANG_DIR/lib64:$LD_LIBRARY_PATH"
export ARCH=arm64
export SUBARCH=arm64

EXTRA_KCFLAGS="-B$GCC64_DIR/bin/aarch64-linux-android-"
if [ "$KCFLAGS_W" = "true" ]; then
    EXTRA_KCFLAGS="$EXTRA_KCFLAGS -w"
fi

BUILD_FLAGS=(
    O="$OUT_DIR"
    ARCH=arm64
    CC="ccache $SDCLANG_DIR/bin/clang"
    CLANG_TRIPLE=aarch64-linux-gnu-
    CROSS_COMPILE=aarch64-linux-android-
    CROSS_COMPILE_ARM32=arm-linux-androideabi-
    KCFLAGS="$EXTRA_KCFLAGS"
    -j"$(nproc --all)"
)

mkdir -p "$OUT_DIR"

export CCACHE_DIR="$CCACHE_DIR"
ccache -M "$CCACHE_SIZE"
export CCACHE_SLOPPINESS="time_macros"

"$SDCLANG_DIR/bin/clang" --version | head -n1 || error "clang is not working"

KERNEL_BASE=$(git rev-parse --short=7 HEAD)
export LOCALVERSION="-g${KERNEL_BASE}"

setup_kernelsu

if [ -z "$ZIPNAME" ]; then
    if [ "$IS_KSU_ENABLED" = "true" ]; then
        ZIPNAME="Kernel-$DEVICE_TARGET-KSU-$(date +%Y%m%d-%H%M).zip"
    else
        ZIPNAME="Kernel-$DEVICE_TARGET-$(date +%Y%m%d-%H%M).zip"
    fi
fi

msg "Starting compilation for $DEVICE_TARGET..."
msg "Generating defconfig ($DEFCONFIG)..."
if [ "$IS_KSU_ENABLED" = "true" ]; then
    [ -f "arch/arm64/configs/vendor/kernelsu.config" ] || error "kernelsu.config not found"
    msg "Merging KernelSU config fragment..."
    scripts/kconfig/merge_config.sh -m -O "$OUT_DIR" "arch/arm64/configs/$DEFCONFIG" "arch/arm64/configs/vendor/kernelsu.config"
else
    make "${BUILD_FLAGS[@]}" "$DEFCONFIG"
fi
make "${BUILD_FLAGS[@]}" olddefconfig

msg "Building kernel..."
make "${BUILD_FLAGS[@]}"

DTB_TARGETS=""
for dtb in $DTB_LIST; do
    DTB_TARGETS="$DTB_TARGETS vendor/qcom/$dtb.dtb"
done

msg "Building the stock DTB table..."
make "${BUILD_FLAGS[@]}" $DTB_TARGETS

msg "Building the stock DTBO table..."
make "${BUILD_FLAGS[@]}" CONFIG_BUILD_ARM64_DT_OVERLAY=y dtbs

DTBO_FILES=()
for dtbo in $DTBO_LIST; do
    DTBO_SRC="$OUT_DIR/arch/arm64/boot/dts/vendor/qcom/$dtbo.dtbo"
    [ -f "$DTBO_SRC" ] || error "DTBO not found: $DTBO_SRC"
    DTBO_FILES+=("$DTBO_SRC")
done

msg "Packing the stock DTBO image..."
python3 "$SCRIPT_DIR/scripts/mkdtboimg.py" create \
    -o "$OUT_DIR/arch/arm64/boot/dtbo.img" \
    --page-size 4096 --pad-size 8388608 "${DTBO_FILES[@]}"

if [ -f "$OUT_DIR/arch/arm64/boot/Image.gz" ] || [ -f "$OUT_DIR/arch/arm64/boot/Image.gz-dtb" ]; then
    msg "Kernel compiled successfully! Packaging..."
    : > "$OUT_DIR/dtb"
    for dtb in $DTB_LIST; do
        DTB_SRC="$OUT_DIR/arch/arm64/boot/dts/vendor/qcom/$dtb.dtb"
        [ -f "$DTB_SRC" ] || error "DTB not found: $DTB_SRC"
        cat "$DTB_SRC" >> "$OUT_DIR/dtb"
    done

    rm -rf AnyKernel3
    git clone -q https://github.com/slakkystar/AnyKernel3.git --single-branch -b "master"

    if [ -f "$OUT_DIR/arch/arm64/boot/Image.gz-dtb" ]; then
        cp "$OUT_DIR/arch/arm64/boot/Image.gz-dtb" AnyKernel3/Image.gz-dtb
    else
        cp "$OUT_DIR/arch/arm64/boot/Image.gz" AnyKernel3/
    fi

    cp "$OUT_DIR/dtb" AnyKernel3/dtb
    cp "$OUT_DIR/arch/arm64/boot/dtbo.img" AnyKernel3/

    cd AnyKernel3
    zip -r9 "../$ZIPNAME" * -x '.git*' README.md '*placeholder'
    cd ..

    MD5_CHECK=$(md5sum "$ZIPNAME" | cut -d' ' -f1)

    echo -e "\n${green}Build completed in $((SECONDS / 60)) minute(s)!${reset}"
    msg "Output Zip: $ZIPNAME (md5: $MD5_CHECK)"
else
    error "Compilation failed! Image.gz not found."
fi
