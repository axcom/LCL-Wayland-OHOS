#!/bin/sh
# Run under MSYS2 / Git bash (invoked by build_libwlhost.bat).
# Runs libffi's configure for OHOS x86_64 to generate the headers
# (fficonfig.h, include/ffi.h, include/ffitarget.h) and Makefile in
# build/libffi-x86_64.  The batch script then compiles libffi.a itself.
#
# Usage: configure_libffi_x86_64.sh <openharmony-native-sdk-dir>
#   e.g. configure_libffi_x86_64.sh F:/Huawei/DevEcoStudio/sdk/default/openharmony/native
set -e

SDK_WIN="$1"
if [ -z "$SDK_WIN" ]; then
  echo "usage: $0 <openharmony-native-sdk-dir>" >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build/libffi-x86_64"
SRC="$ROOT/third_party/libffi"
LLVM="$SDK_WIN/llvm/bin"

if [ ! -f "$SRC/configure" ]; then
  echo "[configure_libffi_x86_64] libffi configure not found: $SRC/configure" >&2
  exit 1
fi
if [ ! -f "$LLVM/clang.exe" ]; then
  echo "[configure_libffi_x86_64] clang not found: $LLVM/clang.exe" >&2
  exit 1
fi
if [ ! -d "$SDK_WIN/sysroot" ]; then
  echo "[configure_libffi_x86_64] OHOS sysroot not found: $SDK_WIN/sysroot" >&2
  exit 1
fi

rm -rf "$BUILD"
mkdir -p "$BUILD"
cat > "$BUILD/cc.sh" <<EOF
#!/bin/sh
exec "$LLVM/clang.exe" --target=x86_64-linux-ohos --sysroot="$SDK_WIN/sysroot" "\$@"
EOF
chmod +x "$BUILD/cc.sh"

cd "$BUILD"
CC="$BUILD/cc.sh" \
AR="$LLVM/llvm-ar.exe" \
RANLIB="$LLVM/llvm-ranlib.exe" \
CFLAGS="-Wall -O3 -fexceptions -fPIC" \
  "$SRC/configure" \
    --host=x86_64-linux-gnu \
    --build=x86_64-pc-msys \
    --prefix="$BUILD/install" \
    --disable-shared \
    --enable-static \
    --disable-docs \
    --disable-dependency-tracking
