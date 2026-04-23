#!/usr/bin/env bash
set -Eeuo pipefail

# Builds Docker images from a tree like:
#   <base>/<language>/<lang_version>/<base_version>/<patch>/Dockerfile
#
# Example:
#   alpine/go/1.26/3.23/0/Dockerfile
#
# Produces tags like:
#   alpine-go:latest
#   alpine-go:1.26
#   alpine-go:1.26-3.23
#   alpine-go:1.26-3.23.0
#
# Also works for future bases like:
#   trixie/go/...
#   bookworm/rust/...
#
# Usage:
#   ./build-all-images.sh
#   ./build-all-images.sh --dry-run

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v docker >/dev/null 2>&1; then
  echo "Error: docker is not installed or not in PATH." >&2
  exit 1
fi

# Collect all Dockerfiles that match the expected pattern.
mapfile -t DOCKERFILES < <(
  find "$ROOT_DIR" -type f -name Dockerfile | sort
)

if [[ ${#DOCKERFILES[@]} -eq 0 ]]; then
  echo "No Dockerfiles found."
  exit 0
fi

# We'll store records as:
# repo|lang_version|base_version|patch|dockerfile_dir
declare -a RECORDS=()

for dockerfile in "${DOCKERFILES[@]}"; do
  rel_path="${dockerfile#"$ROOT_DIR"/}"

  # Expect exactly 5 path parts before Dockerfile:
  # base/lang/lang_version/base_version/patch/Dockerfile
  IFS='/' read -r -a parts <<< "$rel_path"

  if [[ ${#parts[@]} -ne 6 ]]; then
    echo "Skipping unexpected path shape: $rel_path" >&2
    continue
  fi

  base="${parts[0]}"
  language="${parts[1]}"
  lang_version="${parts[2]}"
  base_version="${parts[3]}"
  patch="${parts[4]}"

  repo="${base}-${language}"
  context_dir="$(dirname "$dockerfile")"

  RECORDS+=("${repo}|${lang_version}|${base_version}|${patch}|${context_dir}")
done

if [[ ${#RECORDS[@]} -eq 0 ]]; then
  echo "No valid Dockerfile paths matched the expected structure."
  exit 1
fi

# Determine the "latest" target per repo by highest version tuple:
#   lang_version, then base_version, then patch
declare -A LATEST_KEY=()

for record in "${RECORDS[@]}"; do
  IFS='|' read -r repo lang_version base_version patch context_dir <<< "$record"
  version_key="${lang_version}|${base_version}|${patch}"

  if [[ -z "${LATEST_KEY[$repo]:-}" ]]; then
    LATEST_KEY["$repo"]="$version_key"
    continue
  fi

  current="${LATEST_KEY[$repo]}"
  candidate_line="${current//$'|'/ }"$'\n'"${version_key//$'|'/ }"
  highest="$(printf '%s\n' "$current" "$version_key" | tr '|' ' ' | sort -V | tail -n1 | tr ' ' '|')"

  LATEST_KEY["$repo"]="$highest"
done

build_image() {
  local repo="$1"
  local lang_version="$2"
  local base_version="$3"
  local patch="$4"
  local context_dir="$5"

  local full_tag="${lang_version}-${base_version}.${patch}"
  local mid_tag="${lang_version}-${base_version}"
  local short_tag="${lang_version}"

  declare -a tags=(
    "${repo}:${full_tag}"
    "${repo}:${mid_tag}"
    "${repo}:${short_tag}"
  )

  if [[ "${LATEST_KEY[$repo]}" == "${lang_version}|${base_version}|${patch}" ]]; then
    tags+=("${repo}:latest")
  fi

  echo
  echo "Building ${repo}"
  echo "  Context: ${context_dir}"
  echo "  Tags:"
  for tag in "${tags[@]}"; do
    echo "    - ${tag}"
  done

  declare -a cmd=(docker build)
  for tag in "${tags[@]}"; do
    cmd+=(-t "$tag")
  done
  cmd+=("$context_dir")

  if $DRY_RUN; then
    printf 'DRY RUN: '
    printf '%q ' "${cmd[@]}"
    echo
  else
    "${cmd[@]}"
  fi
}

for record in "${RECORDS[@]}"; do
  IFS='|' read -r repo lang_version base_version patch context_dir <<< "$record"
  build_image "$repo" "$lang_version" "$base_version" "$patch" "$context_dir"
done

echo
echo "Done."