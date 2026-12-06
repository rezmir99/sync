#!/usr/bin/env bash
# install-aether.sh - install or update Aether (https://github.com/CluvexStudio/Aether)
#
#   ./install-aether.sh      install only if the `aether` command is not found
#   ./install-aether.sh -u   force a reinstall (update to the latest release)
#   ./install-aether.sh -h   show this help
#
# Linux   : downloads the prebuilt static release binary and puts it in $HOME/bin
# Android : (Termux) runs the project's own installer, aether.sh
set -euo pipefail

REPO="CluvexStudio/Aether"
RELEASE_URL="https://github.com/${REPO}/releases/latest/download"
ANDROID_INSTALLER_URL="https://raw.githubusercontent.com/CluvexStudio/aether/main/aether.sh"
BIN_DIR="${HOME}/bin"

FORCE=0
TMP_DIR=""

info() { printf '[*] %s\n' "$*"; }
ok()   { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
err()  { printf '[-] %s\n' "$*" >&2; }

cleanup() { [ -z "${TMP_DIR}" ] || rm -rf "${TMP_DIR}"; }
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: install-aether.sh [-u] [-h]

  (no option)  install Aether only if the `aether` command is not found
  -u           force reinstall / update to the latest release
  -h           show this help
EOF
}

while getopts ":uh" opt; do
  case "${opt}" in
    u) FORCE=1 ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
  esac
done

# fetch URL DEST - download with curl, or wget if curl is missing
fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v wget >/dev/null 2>&1; then
    wget -q "$1" -O "$2"
  else
    err "Need curl or wget to download files."
    exit 1
  fi
}

is_android() {
  [ "$(uname -o 2>/dev/null || true)" = "Android" ] || [ -d /data/data/com.termux/files/usr ]
}

# Always use the fully static -musl build. The regular glibc build needs a very recent
# glibc (the 2.38/2.39 symbols, despite the README saying 2.34) plus libstdc++, and
# fails with "GLIBC_2.38 not found" on e.g. Ubuntu 22.04 / Debian 12. The static
# build runs on any distro.
linux_asset() {
  case "$(uname -m)" in
    x86_64|amd64)   echo "aether-linux-x86_64-musl.tar.gz"  ;;
    aarch64|arm64)  echo "aether-linux-aarch64-musl.tar.gz" ;;
    armv7l|armv8l)  echo "aether-linux-armv7-musl.tar.gz"   ;;
    *) err "Unsupported architecture: $(uname -m)"; exit 1 ;;
  esac
}

verify_checksum() {
  local file="$1" sumfile="$1.sha256" expected actual
  if ! fetch "${RELEASE_URL}/$(basename "${file}").sha256" "${sumfile}" 2>/dev/null; then
    warn "No checksum file found; skipping verification."
    return 0
  fi
  if ! command -v sha256sum >/dev/null 2>&1; then
    warn "sha256sum not found; skipping verification."
    return 0
  fi
  expected="$(awk '{print $1}' "${sumfile}")"
  actual="$(sha256sum "${file}" | awk '{print $1}')"
  if [ -z "${expected}" ] || [ "${expected}" != "${actual}" ]; then
    err "Checksum mismatch (expected ${expected:-<none>}, got ${actual})."
    exit 1
  fi
  ok "Checksum verified."
}

install_linux() {
  local asset extract bin pt
  asset="$(linux_asset)"
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aether-install.XXXXXX")"
  extract="${TMP_DIR}/extract"
  mkdir -p "${extract}"

  info "Downloading ${asset}..."
  fetch "${RELEASE_URL}/${asset}" "${TMP_DIR}/${asset}"
  verify_checksum "${TMP_DIR}/${asset}"

  info "Extracting..."
  tar -xzf "${TMP_DIR}/${asset}" -C "${extract}"

  bin="${extract}/aether"
  if [ ! -f "${bin}" ]; then
    bin="$(find "${extract}" -maxdepth 2 -type f -name aether | head -n1 || true)"
  fi
  if [ -z "${bin}" ] || [ ! -f "${bin}" ]; then
    err "Could not find the 'aether' binary inside the archive."
    exit 1
  fi

  # Make sure the new binary actually runs here before touching the installed one.
  chmod +x "${bin}"
  if ! "${bin}" help >/dev/null 2>&1; then
    err "The downloaded binary does not run on this system:"
    "${bin}" help 2>&1 | head -n 3 >&2 || true
    err "Nothing was changed."
    exit 1
  fi

  mkdir -p "${BIN_DIR}"
  # Copy to a temp name, then rename: works even if aether is currently running.
  cp -f "${bin}" "${BIN_DIR}/aether.new"
  chmod 0755 "${BIN_DIR}/aether.new"
  mv -f "${BIN_DIR}/aether.new" "${BIN_DIR}/aether"

  # Tor / psiphon pluggable transports ship in a pt/ folder that must sit beside the binary.
  pt="${extract}/pt"
  if [ ! -d "${pt}" ]; then
    pt="$(find "${extract}" -maxdepth 2 -type d -name pt | head -n1 || true)"
  fi
  if [ -n "${pt}" ] && [ -d "${pt}" ]; then
    rm -rf "${BIN_DIR}/pt"
    cp -R "${pt}" "${BIN_DIR}/pt"
    chmod +x "${BIN_DIR}"/pt/* 2>/dev/null || true
  else
    warn "This archive has no 'pt' folder, so Tor bridges and psiphon will not work."
  fi

  ok "Installed aether to ${BIN_DIR}/aether"
  case ":${PATH}:" in
    *":${BIN_DIR}:"*) ;;
    *) warn "${BIN_DIR} is not in your PATH. Add this to your shell profile:"
       warn "  export PATH=\"\$HOME/bin:\$PATH\"" ;;
  esac
}

install_android() {
  local prefix="${PREFIX:-/data/data/com.termux/files/usr}"
  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/aether-install.XXXXXX")"

  if [ "${FORCE}" -eq 1 ]; then
    # aether.sh does nothing when the recorded version is already the latest;
    # removing the version record makes it reinstall.
    rm -f "${prefix}/etc/aether.version"
  fi

  info "Downloading the Aether Termux installer..."
  fetch "${ANDROID_INSTALLER_URL}" "${TMP_DIR}/aether.sh"
  chmod +x "${TMP_DIR}/aether.sh"
  bash "${TMP_DIR}/aether.sh" install
}

main() {
  if is_android; then
    if [ "${FORCE}" -eq 0 ] && command -v aether >/dev/null 2>&1; then
      ok "aether is already installed ($(command -v aether)). Use -u to reinstall/update."
      return 0
    fi
    install_android
    return 0
  fi

  if [ "$(uname -s)" != "Linux" ]; then
    err "Unsupported OS: $(uname -s). This script supports Linux and Android (Termux)."
    exit 1
  fi

  if [ "${FORCE}" -eq 0 ]; then
    if command -v aether >/dev/null 2>&1; then
      ok "aether is already installed ($(command -v aether)). Use -u to reinstall/update."
      return 0
    elif [ -x "${BIN_DIR}/aether" ]; then
      ok "aether is already installed at ${BIN_DIR}/aether (not in PATH). Use -u to reinstall/update."
      return 0
    fi
  fi

  install_linux
}

main
