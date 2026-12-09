#!/usr/bin/env bash

set -e

OPLUS="${OPLUS:-"true"}"
SECONDS=0
USER="builder"
HOSTNAME="github-actions"
DEVICE_TARGET=${DEVICE_TARGET:-"chime"}
TC_DIR="$HOME/clang-22"
OUT_DIR="$(pwd)/out"
BUILD_LOG="${BUILD_LOG:-"$OUT_DIR/build.log"}"
KCFLAGS_W=${KCFLAGS_W:-"false"}
CCACHE_DIR="${HOME}/.ccache"
CCACHE_SIZE=${CCACHE_SIZE:-"7.5G"}
CLEAN_BUILD=${CLEAN_BUILD:-"false"}

if [ "$OPLUS" == "true" ]; then
    KERNELCODE="${KERNELCODE:-"OPlus-kernel"}"
    export IS_OPLUS=true
else
    KERNELCODE="HyperKernel"
fi

KSU="${KSU:-"true"}"
SUSFS="${SUSFS:-"true"}"
CIP="-cip136"

export TERM=xterm
red='\033[0;31m'
green='\033[0;32m'
blue='\033[0;34m'
reset='\033[0m'

msg() { echo -e "${blue}INFO: ${reset}$1"; }
error() {
    echo -e "${red}ERROR: ${reset}$1"
    exit 1
}

filter_build_output() {
    awk 'BEGIN { IGNORECASE = 1 }
         /error|warning|fatal|undefined reference|section mismatch|modpost|make.*\*\*\*/ { print; fflush() }'
}

merge_kernel_configs() {
    local base_defconfig="$1"
    local merged_config="$OUT_DIR/.config"
    local fragment_list=("${@:2}")

    mkdir -p "$OUT_DIR"

    if [[ ${#fragment_list[@]} -eq 0 ]]; then
        msg "No extra fragments, copying base defconfig directly."
        cp "arch/arm64/configs/$base_defconfig" "$merged_config"
        return
    fi

    if [[ ! -x "scripts/kconfig/merge_config.sh" ]]; then
        error "merge_config.sh not found or not executable. Make sure you are in kernel root."
    fi

    msg "Merging defconfig with fragments: ${fragment_list[*]}"
    scripts/kconfig/merge_config.sh -m -O "$OUT_DIR" \
        "arch/arm64/configs/$base_defconfig" \
        "${fragment_list[@]}"

    if [[ ! -f "$merged_config" ]]; then
        error "Merged config not created!"
    fi
    msg "Merged config written to $merged_config"
}

setup_deps() {
    local deps_lists=(aptitude bc bison ccache cpio curl dwarves flex git libbpf-dev libelf-dev lz4 pkg-config perl python-is-python3 tar zlib1g-dev)
    sudo apt update -y
    sudo apt install "${deps_lists[@]}" -y
    sudo aptitude install libssl-dev -y
}

_setup_toolchain() {
    local repo_url="${TOOLCHAIN_REPO:-https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86}"
    local branch="${TOOLCHAIN_BRANCH:-android17-release}"
    local clang_dir="${TOOLCHAIN_DIR_NAME:-clang-r596125}"
    local tmp_repo="/tmp/clang-repo"
    local attempts=5
    local ok=false

    for i in $(seq 1 "$attempts"); do
        msg "Cloning toolchain ($branch/$clang_dir), attempt $i/$attempts..."
        rm -rf "$tmp_repo"
        if git clone -q --depth=1 --filter=blob:none --sparse -b "$branch" "$repo_url" "$tmp_repo" \
            && git -C "$tmp_repo" sparse-checkout set "$clang_dir" \
            && [ -x "$tmp_repo/$clang_dir/bin/clang" ]; then
            ok=true
            break
        fi
        msg "Attempt $i failed, retrying in $((i * 10))s..."
        sleep $((i * 10))
    done

    if [ "$ok" != "true" ]; then
        rm -rf "$tmp_repo"
        error "Failed to fetch toolchain after $attempts attempts"
    fi

    rm -rf "$TC_DIR"
    mkdir -p "$(dirname "$TC_DIR")"
    mv "$tmp_repo/$clang_dir" "$TC_DIR"
    rm -rf "$tmp_repo"

    msg "Toolchain installed to $TC_DIR"
    "$TC_DIR/bin/clang" --version | head -n1
}

setup_toolchain() {
    if [ "$UPDATE_TOOLCHAINS" = "true" ]; then
        msg "Cleaning up old toolchains cache.."
        rm -rf "$TC_DIR"
        rm -rf "$CCACHE_DIR"
        mkdir -p "$CCACHE_DIR"
    fi

    if [ ! -x "$TC_DIR/bin/clang" ]; then
        _setup_toolchain
    else
        msg "Toolchain already exists"
        "$TC_DIR/bin/clang" --version | head -n1
    fi
}

prepare_config() {
    local base_defconfig="chime_defconfig"
    local fragments=()

    if [[ "$SUSFS" == "true" && "$KSU" != "true" ]]; then
        msg "Error: To use SUSFS, you must also enable KSU." >&2
        exit 1
    fi

    if [[ "$KSU" == "true" ]]; then
        msg "KSU enabled: adding vendor/kernelsu.config fragment"
        fragments+=("arch/arm64/configs/vendor/kernelsu.config")
    fi

    if [[ "$SUSFS" == "true" ]]; then
        msg "SuSFS enabled: adding vendor/susfs.config fragment"
        fragments+=("arch/arm64/configs/vendor/susfs.config")
    fi

    if [[ "$OPLUS" == "true" ]]; then
        msg "Oplus build enabled: adding vendor/oplus.config fragment"
        fragments+=("arch/arm64/configs/vendor/oplus.config")
    fi

    if [[ "$APPLY_WORKAROUND" == "true" ]]; then
        local therm_disable="$OUT_DIR/disable-thermal.config"
        mkdir -p "$OUT_DIR"
        cat > "$therm_disable" << EOF
# CONFIG_QCOM_SPMI_TEMP_ALARM is not set
# CONFIG_QTI_ADC_TM is not set
# CONFIG_QTI_VIRTUAL_SENSOR is not set
EOF
        msg "Workaround enabled: adding disable-thermal.config"
        fragments+=("$therm_disable")
    fi

    merge_kernel_configs "$base_defconfig" "${fragments[@]}"
    make $BUILD_FLAGS olddefconfig
}

# ------------------- Main -------------------

case "$1" in
"--setup-deps")
    setup_deps
    exit 0
    ;;
"--fetch-toolchains")
    setup_toolchain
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

export KBUILD_BUILD_USER=$USER
export KBUILD_BUILD_HOST=$HOSTNAME
export PATH="$TC_DIR/bin:$PATH"
export LD_LIBRARY_PATH="$TC_DIR/lib"
export LLVM_IAS=1
export LLVM=1

if [ "$KCFLAGS_W" = "true" ]; then
    export KCFLAGS="-w"
fi

msg "KCFLAGS: $KCFLAGS"

COMMIT_COUNT=$(git rev-list --count HEAD 2>/dev/null || echo "0")
COMMIT_HASH_6=$(git rev-parse --short=6 HEAD 2>/dev/null || echo "untracked")
COMMIT_HASH_SHORT=$(git rev-parse --short HEAD 2>/dev/null || echo "untracked")

if [ "$IS_KSU_ENABLED" = "true" ]; then
    ZIPNAME="$KERNELCODE-KSU-$(date '+%Y%m%d-%H%M')-$COMMIT_HASH_SHORT.zip"
else
    ZIPNAME="$KERNELCODE-vanilla-$(date '+%Y%m%d-%H%M')-$COMMIT_HASH_SHORT.zip"
fi

if [ "$OPLUS" == "true" ]; then
# local version for OPlus
KERNEL_LOCAL_VER="$CIP-g${COMMIT_HASH_SHORT}"
else
KERNEL_LOCAL_VER="-perf-g${COMMIT_HASH_6}"
fi

# kernel build flags
BUILD_FLAGS="O=$OUT_DIR ARCH=arm64 CC=clang CLANG_TRIPLE=aarch64-linux-gnu- CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- LOCALVERSION=$KERNEL_LOCAL_VER -j$(nproc --all)"

mkdir -p "$OUT_DIR"

if [ "$CLEAN_BUILD" = "true" ]; then
    msg "Cleaning output directory..."
    rm -rf "$OUT_DIR"
    mkdir -p "$OUT_DIR"
fi

export CCACHE_DIR="$CCACHE_DIR"
ccache -M "$CCACHE_SIZE"
export CCACHE_SLOPPINESS="time_macros"

msg "Starting compilation for $DEVICE_TARGET..."

prepare_config

msg "Building kernel... full log: $BUILD_LOG"
set +e
make $BUILD_FLAGS 2>&1 | tee "$BUILD_LOG" | filter_build_output
BUILD_STATUS=${PIPESTATUS[0]}
set -e
if [ "$BUILD_STATUS" -ne 0 ]; then
    error "Compilation failed! Full log: $BUILD_LOG"
fi

if [ -f "$OUT_DIR/arch/arm64/boot/Image.gz" ]; then
    msg "Kernel compiled successfully! Packaging..."
    rm -rf AnyKernel3
    git clone -q https://github.com/slakkystar/AnyKernel3.git --single-branch -b "master"
    cp "$OUT_DIR/arch/arm64/boot/Image.gz" AnyKernel3/
    cp "$OUT_DIR/arch/arm64/boot/dts/vendor/qcom/bengal.dtb" AnyKernel3/dtb 2>/dev/null || true
    cp "$OUT_DIR/arch/arm64/boot/dtbo.img" AnyKernel3/ 2>/dev/null || true

    cd AnyKernel3
    zip -r9 "../$ZIPNAME" * -x '.git*' README.md '*placeholder'
    cd ..

    MD5_CHECK=$(md5sum "$ZIPNAME" | cut -d' ' -f1)

    echo -e "\n${green}Build completed in $((SECONDS / 60)) minute(s)!${reset}"
    msg "Output Zip: $ZIPNAME (md5: $MD5_CHECK)"
else
    error "Compilation failed!"
fi
