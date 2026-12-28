#!/usr/bin/env bash
export IDE="${IDE:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$IDE/sdk}"
export NDK="${NDK:-$DEVECO_SDK_HOME/default/openharmony/native}"
export JAVA_HOME="${JAVA_HOME:-$IDE/jbr}"
if [ -x "$IDE/jbr/Contents/Home/bin/java" ]; then export JAVA_HOME="$IDE/jbr/Contents/Home"; fi
export PATH="$JAVA_HOME/bin:$PATH"
export PATH="$IDE/tools/node/bin:$IDE/tools/ohpm/bin:$IDE/tools/hvigor/bin:$NDK/build-tools/cmake/bin:$NDK/llvm/bin:$PATH"
if [[ -x "$HOME/.local/share/flclash-openharmony/cargo/bin/cargo" && -z "${CARGO_HOME:-}" ]]; then
  export CARGO_HOME="$HOME/.local/share/flclash-openharmony/cargo"
  export RUSTUP_HOME="$HOME/.local/share/flclash-openharmony/rustup"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
export RUSTUP_TOOLCHAIN=1.100.0
export TRIPLE=aarch64-unknown-linux-ohos
export CC_aarch64_unknown_linux_ohos="$NDK/llvm/bin/$TRIPLE-clang"
export CXX_aarch64_unknown_linux_ohos="$NDK/llvm/bin/$TRIPLE-clang++"
export AR_aarch64_unknown_linux_ohos="$NDK/llvm/bin/llvm-ar"
export RANLIB_aarch64_unknown_linux_ohos="$NDK/llvm/bin/llvm-ranlib"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$CC_aarch64_unknown_linux_ohos"
export CMAKE_TOOLCHAIN_FILE_aarch64_unknown_linux_ohos="$NDK/build/cmake/ohos.toolchain.cmake"
export CMAKE_GENERATOR_aarch64_unknown_linux_ohos=Ninja
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_unknown_linux_ohos="--target=aarch64-linux-ohos --sysroot=$NDK/sysroot -D__MUSL__"
export CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-5}"
export CMAKE_BUILD_PARALLEL_LEVEL=5
if [ "$(uname -s)" = Darwin ]; then export LIBCLANG_PATH="$(xcode-select -p)/usr/lib"; fi
export CONCORD_PRODUCT_NAME=FlClash
