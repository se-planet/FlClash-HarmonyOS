#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
mode=release
ui=false
lab=false
matrix=false
dual=false
verify_only=false
for flag in "$@"; do
  case "$flag" in
    --dual) dual=true ;;
    --debug) mode=debug ;;
    --ui) ui=true ;;
    --verify-only) verify_only=true ;;
    --matrix) matrix=true ;;
    --lab) lab=true; mode=debug ;;
    *) echo "usage: $0 [--debug] [--dual] [--ui] [--lab [--matrix]] [--verify-only]" >&2; exit 2 ;;
  esac
done
if [[ "$matrix" == true && "$lab" != true ]]; then
  echo "--matrix requires an isolated --lab build" >&2
  exit 2
fi
if [[ "$dual" == true ]]; then
  [[ "$mode" == debug && "$lab" == false && "$verify_only" == true ]] || {
    echo "Dual core requires --debug --verify-only without --lab" >&2
    exit 2
  }
  candidate=$(cd "${FLCLASH_CANDIDATE_DIR:?use the output of candidate_75f4014f.sh}" && pwd -P)
fi
source tools/harmony/env.sh
cache="${FLOW_BUILD_DIR:-$HOME/.cache/flclash-openharmony}"
if [[ "$lab" == true ]]; then
  cache="$cache/v2-lab"
fi
mkdir -p "$cache"
cache="$(cd "$cache" && pwd -P)"
python3 tools/harmony/verify.py
target="$cache/stage/target/$TRIPLE/release"
if [[ "$ui" == false ]]; then
  pin=$(git rev-parse HEAD:concord)
  revision=$(printf '%s' "$pin:$(shasum -a 256 tools/harmony/concord.patch)" | shasum -a 256 | cut -d' ' -f1)
  if [[ ! -f "$cache/stage/.revision" || "$(cat "$cache/stage/.revision")" != "$revision" ]]; then
    next=$(mktemp -d "$cache/upstream.XXXXXXXX")
    git -C concord archive "$pin" | tar xf - -C "$next"
    (cd "$next" && git apply --whitespace=nowarn "$root/tools/harmony/concord.patch")
    cert="$next/assets/ca-certificates.crt"
    saved="$cache/stage/assets/ca-certificates.crt"
    if [[ -f "$saved" ]] && echo "a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505  $saved" | shasum -a 256 -c - >/dev/null; then
      cp "$saved" "$cert"
    else
      curl -fsSL --retry 3 https://curl.se/ca/cacert-2026-09-25.pem -o "$cert"
    fi
    echo "a41b5d356aea97a529fe27e0f7316d2f9d946d75927476cf9cf1b90637d00505  $cert" | shasum -a 256 -c -
    echo "$revision" > "$next/.revision"
    if [[ -e "$cache/stage" ]]; then
      old=$(mktemp -d "$cache/previous.XXXXXXXX")
      mv "$cache/stage" "$old/src"
      if [[ -d "$old/src/target" ]]; then mv "$old/src/target" "$next/"; fi
    fi
    mv "$next" "$cache/stage"
  fi
  mkdir -p "$cache/stage/bins/ohos"
  rsync -a --delete tools/harmony/host/ "$cache/stage/bins/ohos/"
  python3 -B tools/harmony/geo_asset.py "$cache/stage/bins/ohos/GEOIP.metadb"
  # Rust source locations and native __FILE__ strings survive stripping.
  if [[ "$mode" == release ]]; then
    map_sources() {
      local from=$1 to=$2
      [[ -n "$from" && "$from" != / ]] || return 0
      if [[ -n "${CARGO_ENCODED_RUSTFLAGS:-}" ]]; then
        export CARGO_ENCODED_RUSTFLAGS="$CARGO_ENCODED_RUSTFLAGS"$'\x1f'"--remap-path-prefix=$from=$to"
      else
        export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$from=$to"
      fi
      export CFLAGS_aarch64_unknown_linux_ohos="${CFLAGS_aarch64_unknown_linux_ohos:-} -ffile-prefix-map=$from=$to"
      export CXXFLAGS_aarch64_unknown_linux_ohos="${CXXFLAGS_aarch64_unknown_linux_ohos:-} -ffile-prefix-map=$from=$to"
    }
    map_sources "${CARGO_HOME:-$HOME/.cargo}" /src/cargo
    map_sources "$cache/stage" /src/concord
  fi
  if [[ "$lab" == true ]]; then
    python3 -B tools/harmony/lab_proof.py core-before "$cache"
    (cd "$cache/stage" && cargo build -p flcore --release --locked --target "$TRIPLE" --features s0-probes,bundled-geo)
    python3 -B tools/harmony/lab_proof.py core-after "$cache"
  else
    (cd "$cache/stage" && cargo build -p flcore --release --locked --target "$TRIPLE" --features bundled-geo)
  fi
fi
test -s "$target/libflcore.so"
selector="$cache/stage/vendor/mio/src/sys/unix/selector/epoll.rs"
if [[ $(grep -Fc 'cfg(all(target_os = "linux", not(target_env = "ohos")))' "$selector") != 2 ]]; then
  echo "OHOS requires the epoll_wait timer implementation. Rebuild without --ui." >&2
  exit 1
fi
mkdir -p "$cache/app"
rsync -a --delete --exclude '.hvigor' --exclude 'oh_modules' --exclude 'build' --exclude '.idea' --exclude 'local.properties' ohos/ "$cache/app/"
if [[ "$lab" == true ]]; then
  action=prepare
  if [[ "$matrix" == true ]]; then action=prepare-matrix; fi
  python3 -B tools/harmony/lab_build.py "$action" "$cache/app"
fi
cd "$cache/app"
mkdir -p entry/libs/arm64-v8a entry/src/main/resources/rawfile
cp "$root/LICENSE" "$root/concord/THIRD_PARTY_NOTICES.md" entry/src/main/resources/rawfile/
python3 -B "$root/tools/harmony/license_notices.py" "$cache/stage" entry/src/main/resources/rawfile/RUST_NOTICES.txt
lib=entry/libs/arm64-v8a
cp "$target/libflcore.so" "$lib/"
kernel_flags=()
check_args=()
if [[ "$dual" == true ]]; then
  python3 -B "$root/tools/harmony/dual_core.py" "$candidate" "$PWD"
  kernel_flags=(-DFL_DUAL -ldl)
  check_args=("$candidate")
fi
"$CC_aarch64_unknown_linux_ohos" -shared -O2 -fPIC ${kernel_flags[@]+"${kernel_flags[@]}"} -Wl,--no-undefined,-z,relro,-z,now -o "$lib/libflclash.so" entry/src/main/cpp/bridge.c -L"$lib" -lflcore -lace_napi.z
if [[ "$lab" == false && "$verify_only" == false ]]; then
  mkdir -p "$root/ohos/$lib" "$root/ohos/entry/src/main/resources/rawfile"
  cp "$lib/libflclash.so" "$lib/libflcore.so" "$root/ohos/$lib/"
  cp entry/src/main/resources/rawfile/{LICENSE,THIRD_PARTY_NOTICES.md,RUST_NOTICES.txt} "$root/ohos/entry/src/main/resources/rawfile/"
fi
ohpm install
# Release output must not inherit resource IDs or partial ArkTS bytecode
# from an incremental build with a different set of media files.
if [[ "$mode" == release ]]; then
  hvigorw clean --no-daemon
fi
if [[ "$lab" == true ]]; then
  python3 -B "$root/tools/harmony/lab_proof.py" before "$cache"
fi
hvigorw --mode module -p module=entry@default -p product=default -p buildMode="$mode" assembleHap --no-daemon
if [[ "$lab" == true ]]; then
  hvigorw --mode module -p module=entry@ohosTest -p product=default -p buildMode=debug assembleHap --no-daemon
  python3 -B "$root/tools/harmony/lab_proof.py" after "$cache"
  exit 0
fi
hap=entry/build/default/outputs/default/entry-default-unsigned.hap
unzip -tq "$hap"
for name in libflcore.so libflclash.so; do unzip -Z1 "$hap" | grep -Fx "libs/arm64-v8a/$name"; done
out="$root/dist/harmony"
if [[ "$mode" == debug ]]; then out="$out/debug"; fi
python3 -B "$root/tools/harmony/check_hap.py" "$hap" "$mode" ${check_args[@]+"${check_args[@]}"}
if [[ "$verify_only" == true ]]; then
  shasum -a 256 "$hap"
  exit 0
fi
mkdir -p "$out"
version=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["app"]["versionName"])' "$root/ohos/AppScope/app.json5")
cp "$hap" "$out/FlClash-OpenHarmony-$version-arm64-unsigned.hap"
cd "$out"
shasum -a 256 FlClash-OpenHarmony-*-arm64-unsigned.hap | tee SHA256SUMS
