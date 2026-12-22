#!/usr/bin/env bash
# PiplupMod installer for macOS / Linux / Steam Deck.
# Downloads the latest release directly from GitHub Releases and installs it
# into your Slay the Spire 2 mods folder automatically (no Y/N prompts).
#
# One-line install:
#   curl -fsSL https://raw.githubusercontent.com/KunalB2003/sts2-piplup-releases/main/install_piplup_mod.sh | bash
set -euo pipefail

REPO="KunalB2003/sts2-piplup-releases"
VERSION=""
DOWNLOADS_DIR=""
ZIP_PATH=""
STS2_DIR=""
LOCAL_ONLY=0
FORCE=0
TEMP_ROOT=""

REQUIRED_FILES=(
  "PiplupMod.dll"
  "PiplupMod.pck"
  "PiplupMod.json"
)
COPY_FILES=(
  "PiplupMod.dll"
  "PiplupMod.pdb"
  "PiplupMod.pck"
  "PiplupMod.json"
)

usage() {
  cat <<'EOF'
Usage: install_piplup_mod.sh [OPTIONS]

Downloads the latest PiplupMod release from GitHub and installs it into Slay the Spire 2.

Options:
  --repo OWNER/REPO   GitHub releases repository (default: KunalB2003/sts2-piplup-releases)
  --version TAG       Install a specific release tag (e.g. v0.10.2) instead of latest
  --sts2 DIR          Override Slay the Spire 2 installation folder
  --zip PATH          Install from a specific local .zip archive
  --local             Install from the newest PiplupMod download in Downloads
  --downloads DIR     Override Downloads folder (implies --local)
  --force             Continue even if Slay the Spire 2 appears to be running
  -h, --help          Show this help message
EOF
}

cleanup() {
  if [[ -n "${TEMP_ROOT}" && -d "${TEMP_ROOT}" ]]; then
    rm -rf "${TEMP_ROOT}"
  fi
}
trap cleanup EXIT

file_mtime() {
  local path="$1"
  if stat -c %Y "$path" >/dev/null 2>&1; then
    stat -c %Y "$path"
  else
    stat -f %m "$path"
  fi
}

is_mod_payload() {
  local dir="$1"
  local f
  for f in "${REQUIRED_FILES[@]}"; do
    if [[ ! -s "$dir/$f" ]]; then
      return 1
    fi
  done
  return 0
}

find_payload_in_tree() {
  local root="$1"
  if is_mod_payload "$root"; then
    printf '%s\n' "$root"
    return 0
  fi
  if is_mod_payload "$root/PiplupMod"; then
    printf '%s\n' "$root/PiplupMod"
    return 0
  fi

  local dll dir
  while IFS= read -r dll; do
    [[ -n "$dll" ]] || continue
    dir="$(cd -- "$(dirname -- "$dll")" && pwd)"
    if is_mod_payload "$dir"; then
      printf '%s\n' "$dir"
      return 0
    fi
  done < <(find "$root" -type f -name 'PiplupMod.dll' 2>/dev/null)
  return 1
}

resolve_downloads_dir() {
  if [[ -n "$DOWNLOADS_DIR" ]]; then
    if [[ ! -d "$DOWNLOADS_DIR" ]]; then
      echo "[ERROR] Downloads folder does not exist: $DOWNLOADS_DIR" >&2
      exit 1
    fi
    (cd -- "$DOWNLOADS_DIR" && pwd)
    return 0
  fi

  if [[ -n "${XDG_DOWNLOAD_DIR:-}" && -d "${XDG_DOWNLOAD_DIR}" ]]; then
    (cd -- "$XDG_DOWNLOAD_DIR" && pwd)
    return 0
  fi

  if [[ -f "$HOME/.config/user-dirs.dirs" ]]; then
    local xdg
    xdg="$(sed -n 's/^XDG_DOWNLOAD_DIR=//p' "$HOME/.config/user-dirs.dirs" | tail -n 1 | tr -d '"')"
    xdg="${xdg/#\$HOME/$HOME}"
    if [[ -n "$xdg" && -d "$xdg" ]]; then
      (cd -- "$xdg" && pwd)
      return 0
    fi
  fi

  if [[ -d "$HOME/Downloads" ]]; then
    printf '%s\n' "$HOME/Downloads"
    return 0
  fi

  echo "[ERROR] Could not find your Downloads folder." >&2
  exit 1
}

consider_candidate() {
  local kind="$1"
  local path="$2"
  local stamp_path="$3"
  local mtime
  mtime="$(file_mtime "$stamp_path")"
  if [[ -z "${LATEST_MTIME:-}" || "$mtime" -gt "$LATEST_MTIME" ]]; then
    LATEST_KIND="$kind"
    LATEST_PATH="$path"
    LATEST_MTIME="$mtime"
  fi
}

find_latest_download() {
  local downloads="$1"
  LATEST_KIND=""
  LATEST_PATH=""
  LATEST_MTIME=""

  local zip
  while IFS= read -r zip; do
    [[ -n "$zip" ]] || continue
    consider_candidate "zip" "$zip" "$zip"
  done < <(find "$downloads" -maxdepth 1 -type f -iname 'PiplupMod*.zip' ! -iname '*.crdownload' ! -iname '*.part' ! -iname '*.tmp' 2>/dev/null)

  local dir payload
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    if payload="$(find_payload_in_tree "$dir")"; then
      consider_candidate "folder" "$payload" "$dir"
    fi
  done < <(find "$downloads" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)

  if payload="$(find_payload_in_tree "$downloads")"; then
    consider_candidate "folder" "$payload" "$payload/PiplupMod.dll"
  fi

  if [[ -z "$LATEST_PATH" ]]; then
    return 1
  fi
  return 0
}

download_github_release_zip() {
  local api_url
  if [[ -n "$VERSION" ]]; then
    api_url="https://api.github.com/repos/${REPO}/releases/tags/${VERSION}"
  else
    api_url="https://api.github.com/repos/${REPO}/releases/latest"
  fi

  echo "Checking GitHub Releases (${REPO})..."
  local json
  if ! json="$(curl -fsSL -H "User-Agent: PiplupMod-Installer/2.0" -H "Accept: application/vnd.github+json" "$api_url")"; then
    echo "[ERROR] Could not query GitHub Releases at $api_url." >&2
    return 1
  fi

  local download_url
  download_url="$(printf '%s\n' "$json" | grep -Eo '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*PiplupMod[^"]*\.zip"' | head -n 1 | sed -E 's/^"browser_download_url"[[:space:]]*:[[:space:]]*"([^"]+)"$/\1/')"
  if [[ -z "$download_url" ]]; then
    echo "[ERROR] No PiplupMod .zip asset was found in GitHub release (${api_url})." >&2
    return 1
  fi

  local tag_name
  tag_name="$(printf '%s\n' "$json" | grep -Eo '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | sed -E 's/^"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)"$/\1/')"
  local asset_name
  asset_name="$(basename "$download_url")"

  TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/PiplupModInstall.XXXXXX")"
  DOWNLOADED_ZIP="${TEMP_ROOT}/${asset_name}"
  DOWNLOADED_LABEL="GitHub Release ${tag_name:-latest} (${asset_name})"

  echo "Downloading ${asset_name} (${tag_name:-latest})..."
  if ! curl -fsSL -H "User-Agent: PiplupMod-Installer/2.0" -o "$DOWNLOADED_ZIP" "$download_url"; then
    echo "[ERROR] Failed to download ${download_url}." >&2
    return 1
  fi
}

extract_zip() {
  local archive="$1"
  local dest payload
  if [[ -z "${TEMP_ROOT}" ]]; then
    TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/PiplupModInstall.XXXXXX")"
  fi
  dest="${TEMP_ROOT}/extract"
  mkdir -p "$dest"
  if ! unzip -q -o "$archive" -d "$dest"; then
    echo "[ERROR] Could not extract '$archive'." >&2
    return 1
  fi

  if ! payload="$(find_payload_in_tree "$dest")"; then
    echo "[ERROR] Extracted '$archive', but it did not contain PiplupMod.dll, PiplupMod.pck, and PiplupMod.json." >&2
    return 1
  fi
  EXTRACTED_PAYLOAD="$payload"
}

normalize_sts2_dir() {
  local input_path="$1"
  input_path="${input_path%/}"

  if [[ -d "$input_path/Contents/MacOS" && "$input_path" == *.app ]]; then
    input_path="$(cd -- "$input_path/.." && pwd)"
  elif [[ "$(basename -- "$input_path")" == "MacOS" && -d "$input_path/mods" ]]; then
    input_path="$(cd -- "$input_path/../../.." && pwd)"
  elif [[ "$(basename -- "$input_path")" == "mods" ]]; then
    local parent
    parent="$(cd -- "$input_path/.." && pwd)"
    if [[ "$(basename -- "$parent")" == "MacOS" ]]; then
      input_path="$(cd -- "$parent/../../.." && pwd)"
    else
      input_path="$parent"
    fi
  fi

  printf '%s\n' "$input_path"
}

resolve_mods_dir() {
  local sts2_dir="$1"
  if [[ -d "$sts2_dir/SlayTheSpire2.app/Contents/MacOS" ]]; then
    printf '%s\n' "$sts2_dir/SlayTheSpire2.app/Contents/MacOS/mods"
  elif [[ -d "$sts2_dir/Contents/MacOS" && "$sts2_dir" == *.app ]]; then
    printf '%s\n' "$sts2_dir/Contents/MacOS/mods"
  elif [[ "$(basename -- "$sts2_dir")" == "MacOS" ]]; then
    printf '%s\n' "$sts2_dir/mods"
  else
    printf '%s\n' "$sts2_dir/mods"
  fi
}

find_sts2_dir() {
  local -a steam_roots=(
    "$HOME/Library/Application Support/Steam"
    "$HOME/.local/share/Steam"
    "$HOME/.steam/steam"
    "$HOME/.steam/root"
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"
  )
  local -a candidates=(
    "$HOME/Library/Application Support/Steam/steamapps/common/Slay the Spire 2"
    "$HOME/.local/share/Steam/steamapps/common/Slay the Spire 2"
    "$HOME/.steam/steam/steamapps/common/Slay the Spire 2"
    "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam/steamapps/common/Slay the Spire 2"
  )

  local root vdf lib_path
  for root in "${steam_roots[@]}"; do
    vdf="$root/steamapps/libraryfolders.vdf"
    if [[ -f "$vdf" ]]; then
      while IFS= read -r lib_path; do
        lib_path="${lib_path//\\\\/\/}"
        if [[ -n "$lib_path" ]]; then
          candidates+=("$lib_path/steamapps/common/Slay the Spire 2")
        fi
      done < <(sed -n 's/^[[:space:]]*"path"[[:space:]]*"\([^"]*\)".*/\1/p' "$vdf")
    fi
  done

  local prev_nullglob
  prev_nullglob="$(shopt -p nullglob || true)"
  shopt -s nullglob
  local media_cand
  for media_cand in \
    /run/media/*/*/steamapps/common/"Slay the Spire 2" \
    /run/media/*/steamapps/common/"Slay the Spire 2" \
    /Volumes/*/steamapps/common/"Slay the Spire 2" \
    /Volumes/*/SteamLibrary/steamapps/common/"Slay the Spire 2"
  do
    candidates+=("$media_cand")
  done
  eval "$prev_nullglob"

  local cand
  for cand in "${candidates[@]}"; do
    if [[ -d "$cand" ]]; then
      printf '%s\n' "$cand"
      return 0
    fi
  done
  return 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO="${2:-}"
      shift 2
      ;;
    --version)
      VERSION="${2:-}"
      shift 2
      ;;
    --downloads)
      DOWNLOADS_DIR="${2:-}"
      LOCAL_ONLY=1
      shift 2
      ;;
    --local)
      LOCAL_ONLY=1
      shift
      ;;
    --zip)
      ZIP_PATH="${2:-}"
      shift 2
      ;;
    --sts2)
      STS2_DIR="${2:-}"
      shift 2
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --yes|-y)
      # Accepted for backwards compatibility; installer no longer prompts.
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

echo "============================================================"
echo "  PiplupMod Installer for Slay the Spire 2 (macOS/Linux/Steam Deck)"
echo "============================================================"
echo

if [[ "$FORCE" -ne 1 ]] && command -v pgrep >/dev/null 2>&1 && { pgrep -if "SlayTheSpire2" >/dev/null 2>&1 || pgrep -if "Slay the Spire 2" >/dev/null 2>&1; }; then
  echo "[ERROR] Slay the Spire 2 appears to be running!" >&2
  echo "Please close the game so mod files are not locked, then run this installer again." >&2
  exit 1
fi

if [[ -n "$STS2_DIR" ]]; then
  if [[ ! -d "$STS2_DIR" ]]; then
    echo "[ERROR] Folder does not exist: $STS2_DIR" >&2
    exit 1
  fi
  STS2_DIR="$(normalize_sts2_dir "$STS2_DIR")"
else
  echo "Searching for your Slay the Spire 2 installation..."
  if detected_dir="$(find_sts2_dir)"; then
    STS2_DIR="$detected_dir"
    echo "Found Slay the Spire 2 at: $STS2_DIR"
  else
    if [[ -r /dev/tty ]]; then
      while [[ -z "$STS2_DIR" ]]; do
        echo
        echo "Could not auto-detect Slay the Spire 2."
        echo "Paste your \"Slay the Spire 2\" folder path (or leave blank to cancel):"
        read -r -p "Slay the Spire 2 folder path: " input_path </dev/tty
        if [[ -z "$input_path" ]]; then
          echo "Cancelled."
          exit 0
        fi
        input_path="${input_path%\"}"
        input_path="${input_path#\"}"
        input_path="${input_path%\'}"
        input_path="${input_path#\'}"
        input_path="${input_path/#\~/$HOME}"
        input_path="${input_path%/}"
        if [[ -d "$input_path" ]]; then
          STS2_DIR="$(normalize_sts2_dir "$input_path")"
        else
          echo "[ERROR] Folder does not exist: $input_path"
        fi
      done
    else
      echo "[ERROR] Could not auto-detect Slay the Spire 2. Re-run with --sts2 \"/path/to/Slay the Spire 2\"." >&2
      exit 1
    fi
  fi
fi

PAYLOAD_DIR=""
SOURCE_LABEL=""

if [[ -n "$ZIP_PATH" ]]; then
  if [[ ! -f "$ZIP_PATH" ]]; then
    echo "[ERROR] Zip file does not exist: $ZIP_PATH" >&2
    exit 1
  fi
  echo "Using local zip: $ZIP_PATH"
  extract_zip "$ZIP_PATH"
  PAYLOAD_DIR="$EXTRACTED_PAYLOAD"
  SOURCE_LABEL="$ZIP_PATH"
elif [[ "$LOCAL_ONLY" -eq 1 ]]; then
  DOWNLOADS_DIR="$(resolve_downloads_dir)"
  echo "Looking in Downloads: $DOWNLOADS_DIR"
  if ! find_latest_download "$DOWNLOADS_DIR"; then
    echo "[ERROR] No PiplupMod zip or extracted folder found in Downloads." >&2
    exit 1
  fi
  echo "Using latest local download: $LATEST_PATH"
  if [[ "$LATEST_KIND" == "zip" ]]; then
    extract_zip "$LATEST_PATH"
    PAYLOAD_DIR="$EXTRACTED_PAYLOAD"
  else
    PAYLOAD_DIR="$LATEST_PATH"
  fi
  SOURCE_LABEL="$LATEST_PATH"
else
  download_github_release_zip
  extract_zip "$DOWNLOADED_ZIP"
  PAYLOAD_DIR="$EXTRACTED_PAYLOAD"
  SOURCE_LABEL="$DOWNLOADED_LABEL"
fi

MODS_DIR="$(resolve_mods_dir "$STS2_DIR")"
DEST_DIR="$MODS_DIR/PiplupMod"

BASELIB_MISSING=0
if [[ ! -f "$MODS_DIR/BaseLib/BaseLib.dll" ]]; then
  BASELIB_MISSING=1
  echo
  echo "============================================================"
  echo "  [WARNING] BaseLib was NOT found in:"
  echo "    $MODS_DIR/BaseLib"
  echo "  PiplupMod requires BaseLib to load properly in Slay the Spire 2!"
  echo "  Please install BaseLib into $MODS_DIR/BaseLib/"
  echo "  before launching the game."
  echo "============================================================"
fi

echo
echo "Source: $SOURCE_LABEL"
echo "Installing PiplupMod to:"
echo "  $DEST_DIR"
mkdir -p "$DEST_DIR"

for f in "${COPY_FILES[@]}"; do
  if [[ ! -f "$PAYLOAD_DIR/$f" ]]; then
    if [[ "$f" == "PiplupMod.pdb" ]]; then
      continue
    fi
    echo "[ERROR] Missing required file: $PAYLOAD_DIR/$f" >&2
    exit 1
  fi
  cp -f "$PAYLOAD_DIR/$f" "$DEST_DIR/$f"
  echo "  [OK] $f"
done

echo
echo "============================================================"
echo "  PiplupMod installed successfully!"
if [[ "$BASELIB_MISSING" -eq 1 ]]; then
  echo "  [WARNING] BaseLib is missing! Install BaseLib into:"
  echo "    $MODS_DIR/BaseLib/"
  echo "  before launching Slay the Spire 2."
else
  echo "  BaseLib detected in $MODS_DIR/BaseLib."
fi
echo "  Launch Slay the Spire 2 from Steam to play!"
echo "============================================================"
