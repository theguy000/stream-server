#!/usr/bin/env bash
set -euo pipefail

readonly libtorrent_version="2.1.1"
readonly archive="libtorrent-rasterbar-${libtorrent_version}.tar.gz"
readonly archive_sha256="0f163516ecef2e3331500266751de3098835a3c3ae0c2290448046c632bc0e93"
readonly source_url="https://github.com/arvidn/libtorrent/releases/download/v${libtorrent_version}/${archive}"

build_root="$(mktemp -d)"
trap 'rm -rf "${build_root}"' EXIT

curl --fail --location --retry 5 --output "${build_root}/${archive}" "${source_url}"
if command -v sha256sum >/dev/null 2>&1; then
  echo "${archive_sha256}  ${build_root}/${archive}" | sha256sum --check --strict
else
  echo "${archive_sha256}  ${build_root}/${archive}" | shasum -a 256 --check
fi
tar --extract --gzip --file "${build_root}/${archive}" --directory "${build_root}"

cmake_args=(
  -S "${build_root}/libtorrent-rasterbar-${libtorrent_version}"
  -B "${build_root}/build"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX=/usr/local
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  -DBUILD_SHARED_LIBS=OFF
  -Ddeprecated-functions=OFF
  -Dwebtorrent=OFF
  -Dbuild_tests=OFF
  -Dbuild_examples=OFF
  -Dbuild_tools=OFF
  -Dpython-bindings=OFF
)

if [ "$(uname -s)" = "Darwin" ]; then
  openssl_root="${OPENSSL_ROOT_DIR:-$(brew --prefix openssl@3)}"
  boost_root="${BOOST_ROOT:-$(brew --prefix boost)}"
  cmake_args+=(
    "-DCMAKE_OSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET:-12.0}"
    "-DOPENSSL_ROOT_DIR=${openssl_root}"
    "-DOPENSSL_USE_STATIC_LIBS=ON"
    "-DCMAKE_PREFIX_PATH=${boost_root};${openssl_root}"
  )
fi

cmake "${cmake_args[@]}"
jobs="$(nproc 2>/dev/null || sysctl -n hw.ncpu)"
cmake --build "${build_root}/build" --parallel "${jobs}"
if command -v sudo >/dev/null 2>&1; then
  sudo cmake --install "${build_root}/build"
else
  cmake --install "${build_root}/build"
fi

if [ "$(uname -s)" = "Darwin" ]; then
  # Copy static OpenSSL archives into a dylib-free directory so rustc/ld cannot
  # pick up Homebrew's libcrypto.3.dylib / libssl.3.dylib at link time.
  openssl_root="${OPENSSL_ROOT_DIR:-$(brew --prefix openssl@3)}"
  static_ssl_dir="/usr/local/lib/openssl-static"
  sudo mkdir -p "${static_ssl_dir}"
  sudo cp "${openssl_root}/lib/libssl.a" "${openssl_root}/lib/libcrypto.a" "${static_ssl_dir}/"
  pc_file="/usr/local/lib/pkgconfig/libtorrent-rasterbar.pc"
  sudo python3 - "${pc_file}" "${static_ssl_dir}" <<'PY'
import pathlib, re, sys
pc = pathlib.Path(sys.argv[1])
ssl_dir = sys.argv[2]
text = pc.read_text(encoding="utf-8")
text = re.sub(r"(?m)^Requires\.private:.*$", "", text)
text = re.sub(r"-L[^\s]*openssl[^\s]*", "", text)
text = re.sub(r"(?:[^\s]*/)?lib(ssl|crypto)\.a", "", text)
text = re.sub(r"-l(?:ssl|crypto)\b", "", text)
if re.search(r"(?m)^Libs\.private:", text):
    text = re.sub(r"(?m)^(Libs\.private:.*)$", rf"\1 -L{ssl_dir} -lssl -lcrypto", text, count=1)
else:
    text = text.rstrip() + f"\nLibs.private: -L{ssl_dir} -lssl -lcrypto\n"
pc.write_text(text, encoding="utf-8")
PY
  cat "${pc_file}"
fi

test "$(PKG_CONFIG_PATH=/usr/local/lib/pkgconfig pkg-config --modversion libtorrent-rasterbar)" = "${libtorrent_version}"
