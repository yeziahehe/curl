#!/bin/bash
set -e
set -o pipefail

ROOT_DIR="$(pwd)"
SOURCE_DIR="$ROOT_DIR/source"
BUILD_DIR="$ROOT_DIR/build"
FRAMEWORK_DIR="$ROOT_DIR/frameworks"
XCFRAMEWORK_OUTPUT="$ROOT_DIR/curl.xcframework"
IOS_MIN_SDK="11.0"

OPENSSL_REPO="https://github.com/openssl/openssl"
NGHTTP2_REPO="https://github.com/nghttp2/nghttp2.git"
NGHTTP3_REPO="https://github.com/ngtcp2/nghttp3.git"
NGTCP2_REPO="https://github.com/ngtcp2/ngtcp2.git"
CURL_REPO="https://github.com/curl/curl.git"
BROTLI_REPO="https://github.com/google/brotli.git"
TAG_OPENSSL="openssl-3.6.0"
TAG_NGHTTP2="v1.68.0"
TAG_NGHTTP3="v1.12.0"
TAG_NGTCP2="v1.17.0"   # 指定ngtcp2版本
TAG_CURL="curl-8_17_0"
TAG_BROTLI="v1.2.0"

# ============ 工具检测 ============

function ensure_brew_pkg {
    if ! brew list "$1" >/dev/null 2>&1; then
        echo "安装 $1 ..."
        brew install "$1"
    else
        echo "$1 已安装"
    fi
}
echo "检测依赖工具..."
for pkg in cmake autoconf automake libtool pkg-config; do
    ensure_brew_pkg "$pkg"
done

# ============ 目录准备 ============
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# 删除现有源码目录
rm -rf "$SOURCE_DIR"
mkdir -p "$SOURCE_DIR"

cd "$SOURCE_DIR"

# ============ 下载源码 ============

function clone_repo() {
    local dir="$1"
    local repo="$2"
    local tag="$3"
    echo "克隆 $dir 版本 $tag ..."
    
    # 如果目录已存在，先删除
    if [ ! -d "$dir" ]; then
        # 使用 --depth=1 和 --single-branch 加速克隆
        git clone --depth=1 "$repo" "$dir"
        
        if [ $? -ne 0 ]; then
            echo "克隆 $dir 失败"
            exit 1
        fi
        
        cd "$dir"
        # 获取标签
        git fetch --tags --depth=1
        
        if [ $? -ne 0 ]; then
            echo "获取 $dir 标签失败"
            exit 1
        fi
        
        # 检出指定标签
        git checkout "$tag"
        
        if [ $? -ne 0 ]; then
            echo "检出 $dir 标签 $tag 失败"
            exit 1
        fi
        cd ..
    fi
}

clone_repo "openssl" "$OPENSSL_REPO" "$TAG_OPENSSL"
clone_repo "nghttp2" "$NGHTTP2_REPO" "$TAG_NGHTTP2"
clone_repo "nghttp3" "$NGHTTP3_REPO" "$TAG_NGHTTP3"
clone_repo "ngtcp2" "$NGTCP2_REPO" "$TAG_NGTCP2"
clone_repo "curl" "$CURL_REPO" "$TAG_CURL"
clone_repo "brotli" "$BROTLI_REPO" "$TAG_BROTLI"

# ========== ngtcp2 子模块修复 ==========
if [ -d "$SOURCE_DIR/ngtcp2" ]; then
    cd "$SOURCE_DIR/ngtcp2"
    # 清理冲突目录
    git submodule update --init
    autoreconf -i
    cd "$SOURCE_DIR"
fi

if [ -d "$SOURCE_DIR/nghttp3" ]; then
    cd "$SOURCE_DIR/nghttp3"
    # 清理冲突目录
    git submodule update --init
    autoreconf -i
    cd "$SOURCE_DIR"
fi

# 架构与平台
ARCHS=("arm64" "x86_64" "arm64")
PLATFORMS=("iphoneos" "iphonesimulator" "iphonesimulator")
HOSTS=("arm64-apple-darwin" "x86_64-apple-darwin" "arm64-apple-darwin")

# 检查依赖工具（仅当需要 autoreconf 时）
function check_autotools() {
    local missing=()
    for tool in autoconf automake libtool pkg-config; do
        if ! command -v $tool >/dev/null 2>&1; then
            missing+=($tool)
        fi
    done
    if [ ${#missing[@]} -ne 0 ]; then
        echo "❌ 缺少依赖工具: ${missing[*]}"
        echo "请运行: brew install ${missing[*]}"
        exit 1
    fi
    # macOS 下 GNU libtoolize 是 glibtoolize
    if ! command -v glibtoolize >/dev/null 2>&1; then
        echo "❌ 缺少 glibtoolize (GNU libtool)"
        echo "请运行: brew install libtool"
        exit 1
    fi
}

# 清理旧构建
rm -rf "$BUILD_DIR" "$FRAMEWORK_DIR"
mkdir -p "$BUILD_DIR" "$FRAMEWORK_DIR"

for i in "${!ARCHS[@]}"; do
    ARCH="${ARCHS[$i]}"
    PLATFORM="${PLATFORMS[$i]}"
    HOST="${HOSTS[$i]}"

    echo "======== 构建 $PLATFORM $ARCH ========"

    SDK_PATH="$(xcrun --sdk $PLATFORM --show-sdk-path)"
    CC="$(xcrun --sdk $PLATFORM -f clang)"
    CFLAGS="-arch $ARCH -isysroot $SDK_PATH -mios-version-min=$IOS_MIN_SDK"
    LDFLAGS="-arch $ARCH -isysroot $SDK_PATH"

    PREFIX="$BUILD_DIR/install-$PLATFORM-$ARCH"
    mkdir -p "$PREFIX"

    # -------- OpenSSL --------
    cd "$SOURCE_DIR/openssl"
    make clean || true
    if [[ "$PLATFORM" == "iphoneos" ]]; then
        ./Configure ios64-cross no-shared enable-tls1_3 enable-quic no-dso no-tests --prefix="$PREFIX" \
         CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS"
    else
        ./Configure iossimulator-xcrun no-shared enable-tls1_3 enable-quic no-dso no-tests --prefix="$PREFIX" \
         CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS"
    fi
    make -j$(sysctl -n hw.logicalcpu) && make install_sw && make clean
    cd "$SOURCE_DIR"

    # -------- Brotli --------
    cd "$SOURCE_DIR/brotli"
    rm -rf build && mkdir build && cd build
    cmake .. \
        -DCMAKE_SYSTEM_NAME=Darwin \
        -DCMAKE_OSX_ARCHITECTURES=$ARCH \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MIN_SDK \
        -DCMAKE_OSX_SYSROOT=$SDK_PATH \
        -DCMAKE_C_COMPILER="$CC" \
        -DCMAKE_INSTALL_PREFIX=$PREFIX \
        -DBUILD_SHARED_LIBS=OFF
    make -j$(sysctl -n hw.logicalcpu) && make install
    cd "$SOURCE_DIR"

    # -------- nghttp3 --------
    cd "$SOURCE_DIR/nghttp3"
    make clean || true
    autoreconf -i
    ./configure --host="$HOST" --enable-lib-only --disable-shared --prefix="$PREFIX" \
        CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS"
    make -j$(sysctl -n hw.logicalcpu) && make install && make clean
    cd "$SOURCE_DIR"

    # -------- nghttp2 --------
    cd "$SOURCE_DIR/nghttp2"
    make clean || true
    autoreconf -i
    ./configure --host="$HOST" --enable-lib-only --disable-shared --prefix="$PREFIX" \
        CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS"
    make -j$(sysctl -n hw.logicalcpu) && make install && make clean
    cd "$SOURCE_DIR"

    # -------- ngtcp2 --------
    cd "$SOURCE_DIR/ngtcp2"
    make clean || true
    autoreconf -i
    ./configure --host="$HOST" --enable-lib-only --disable-shared --enable-static \
        --prefix="$PREFIX" \
        --with-openssl="$PREFIX" \
        --with-nghttp3="$PREFIX" \
        CC="$CC" CFLAGS="$CFLAGS -DNGTCP2_ENABLE_BBR" LDFLAGS="$LDFLAGS" \
        PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" \
        OPENSSL_CFLAGS="-I$PREFIX/include" \
        OPENSSL_LIBS="-L$PREFIX/lib -lssl -lcrypto"
    make -j$(sysctl -n hw.logicalcpu) && make install && make clean
    cd "$SOURCE_DIR"

    # -------- curl --------
    cd "$SOURCE_DIR/curl"
    make clean || true
    autoreconf -i
    ./configure --host="$HOST" \
        --with-openssl="$PREFIX" \
        --with-nghttp2="$PREFIX" \
        --with-ngtcp2="$PREFIX" \
        --with-nghttp3="$PREFIX" \
        --with-brotli="$PREFIX" \
        --enable-sectrust --enable-alt-svc --enable-http2 --enable-http3 \
        --disable-shared --enable-static \
        --disable-ldap --disable-ldaps \
        --disable-manual --disable-libcurl-option \
        --without-libpsl \
        --prefix="$PREFIX" \
        CC="$CC" CFLAGS="$CFLAGS" LDFLAGS="$LDFLAGS" \
        PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig" \
    make -j$(sysctl -n hw.logicalcpu) && make install && make clean
    cd "$SOURCE_DIR"

    # -------- 合并静态库 --------
    FRAMEWORK_PATH="$FRAMEWORK_DIR/$PLATFORM-$ARCH/curl.framework"
    mkdir -p "$FRAMEWORK_PATH/Headers"
    libtool -static -o "$FRAMEWORK_PATH/curl" "$PREFIX/lib/"*.a
    cp -R "$PREFIX/include/"* "$FRAMEWORK_PATH/Headers/"
done

# -------- 合并模拟器架构 --------
SIM_UNI="$FRAMEWORK_DIR/iphonesimulator-universal/curl.framework"
mkdir -p "$SIM_UNI"
cp -R "$FRAMEWORK_DIR/iphonesimulator-arm64/curl.framework/Headers" "$SIM_UNI/"
lipo -create \
    "$FRAMEWORK_DIR/iphonesimulator-x86_64/curl.framework/curl" \
    "$FRAMEWORK_DIR/iphonesimulator-arm64/curl.framework/curl" \
    -output "$SIM_UNI/curl"

# -------- 生成 XCFramework --------
xcodebuild -create-xcframework \
  -framework "$FRAMEWORK_DIR/iphoneos-arm64/curl.framework" \
  -framework "$SIM_UNI" \
  -output "$XCFRAMEWORK_OUTPUT"

echo "✅ XCFramework 构建完成: $XCFRAMEWORK_OUTPUT"

