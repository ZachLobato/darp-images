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
# Usage:
#   ./build-all-images.sh
#   ./build-all-images.sh --dry-run

DRY_RUN=false

case "${1:-}" in
  --dry-run|-n)
    DRY_RUN=true
    ;;
  "" )
    ;;
  --help|-h)
    echo "Usage: $0 [--dry-run]"
    exit 0
    ;;
  *)
    echo "Unknown argument: $1" >&2
    echo "Usage: $0 [--dry-run]" >&2
    exit 1
    ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v docker >/dev/null 2>&1; then
  echo "Error: docker is not installed or not in PATH." >&2
  exit 1
fi

# Bash 3.2 compatible arrays.
DOCKERFILES=()
RECORDS=()
LATEST_REPOS=()
LATEST_KEYS=()

# Compare dotted numeric versions.
# Returns success if $1 > $2.
version_gt() {
  local a="$1"
  local b="$2"
  local old_ifs="$IFS"
  local i av bv max

  IFS='.'
  # shellcheck disable=SC2206
  local a_parts=($a)
  # shellcheck disable=SC2206
  local b_parts=($b)
  IFS="$old_ifs"

  max="${#a_parts[@]}"
  if [[ "${#b_parts[@]}" -gt "$max" ]]; then
    max="${#b_parts[@]}"
  fi

  i=0
  while [[ "$i" -lt "$max" ]]; do
    av="${a_parts[$i]:-0}"
    bv="${b_parts[$i]:-0}"

    # Force base-10 numeric comparison.
    av=$((10#$av))
    bv=$((10#$bv))

    if [[ "$av" -gt "$bv" ]]; then
      return 0
    fi

    if [[ "$av" -lt "$bv" ]]; then
      return 1
    fi

    i=$((i + 1))
  done

  return 1
}

# Compare keys shaped like:
#   lang_version|base_version|patch
# Returns success if key $1 > key $2.
version_key_gt() {
  local left="$1"
  local right="$2"

  local left_lang left_base left_patch
  local right_lang right_base right_patch

  IFS='|' read -r left_lang left_base left_patch <<EOF
$left
EOF

  IFS='|' read -r right_lang right_base right_patch <<EOF
$right
EOF

  if version_gt "$left_lang" "$right_lang"; then
    return 0
  fi

  if version_gt "$right_lang" "$left_lang"; then
    return 1
  fi

  if version_gt "$left_base" "$right_base"; then
    return 0
  fi

  if version_gt "$right_base" "$left_base"; then
    return 1
  fi

  if version_gt "$left_patch" "$right_patch"; then
    return 0
  fi

  return 1
}

latest_index_for_repo() {
  local repo="$1"
  local i=0

  while [[ "$i" -lt "${#LATEST_REPOS[@]}" ]]; do
    if [[ "${LATEST_REPOS[$i]}" == "$repo" ]]; then
      echo "$i"
      return 0
    fi

    i=$((i + 1))
  done

  echo "-1"
}

set_latest_for_repo() {
  local repo="$1"
  local version_key="$2"
  local idx

  idx="$(latest_index_for_repo "$repo")"

  if [[ "$idx" == "-1" ]]; then
    LATEST_REPOS+=("$repo")
    LATEST_KEYS+=("$version_key")
    return 0
  fi

  if version_key_gt "$version_key" "${LATEST_KEYS[$idx]}"; then
    LATEST_KEYS[$idx]="$version_key"
  fi
}

get_latest_for_repo() {
  local repo="$1"
  local idx

  idx="$(latest_index_for_repo "$repo")"

  if [[ "$idx" == "-1" ]]; then
    echo ""
  else
    echo "${LATEST_KEYS[$idx]}"
  fi
}

# Collect all Dockerfiles.
while IFS= read -r dockerfile; do
  DOCKERFILES+=("$dockerfile")
done <<EOF
$(find "$ROOT_DIR" -type f -name Dockerfile | sort)
EOF

if [[ "${#DOCKERFILES[@]}" -eq 0 ]]; then
  echo "No Dockerfiles found."
  exit 0
fi

for dockerfile in "${DOCKERFILES[@]}"; do
  rel_path="${dockerfile#"$ROOT_DIR"/}"

  # Expect exactly:
  # base/lang/lang_version/base_version/patch/Dockerfile
  old_ifs="$IFS"
  IFS='/'
  # shellcheck disable=SC2206
  parts=($rel_path)
  IFS="$old_ifs"

  if [[ "${#parts[@]}" -ne 6 ]]; then
    echo "Skipping unexpected path shape: $rel_path" >&2
    continue
  fi

  base="${parts[0]}"
  language="${parts[1]}"
  lang_version="${parts[2]}"
  base_version="${parts[3]}"
  patch="${parts[4]}"
  filename="${parts[5]}"

  if [[ "$filename" != "Dockerfile" ]]; then
    echo "Skipping non-Dockerfile path: $rel_path" >&2
    continue
  fi

  repo="${base}-${language}"
  context_dir="$(dirname "$dockerfile")"

  record="${repo}|${lang_version}|${base_version}|${patch}|${context_dir}"
  RECORDS+=("$record")

  version_key="${lang_version}|${base_version}|${patch}"
  set_latest_for_repo "$repo" "$version_key"
done

if [[ "${#RECORDS[@]}" -eq 0 ]]; then
  echo "No valid Dockerfile paths matched the expected structure."
  exit 1
fi

build_image() {
  local repo="$1"
  local lang_version="$2"
  local base_version="$3"
  local patch="$4"
  local context_dir="$5"

  local full_tag="${lang_version}-${base_version}.${patch}"
  local mid_tag="${lang_version}-${base_version}"
  local short_tag="${lang_version}"
  local latest_key

  tags=(
    "${repo}:${full_tag}"
    "${repo}:${mid_tag}"
    "${repo}:${short_tag}"
  )

  latest_key="$(get_latest_for_repo "$repo")"

  if [[ "$latest_key" == "${lang_version}|${base_version}|${patch}" ]]; then
    tags+=("${repo}:latest")
  fi

  echo
  echo "Building ${repo}"
  echo "  Context: ${context_dir}"
  echo "  Tags:"

  for tag in "${tags[@]}"; do
    echo "    - ${tag}"
  done

  cmd=(docker build)

  for tag in "${tags[@]}"; do
    cmd+=(-t "$tag")
  done

  cmd+=("$context_dir")

  if [[ "$DRY_RUN" == true ]]; then
    printf 'DRY RUN: '
    printf '%q ' "${cmd[@]}"
    echo
  else
    "${cmd[@]}"
  fi
}

for record in "${RECORDS[@]}"; do
  IFS='|' read -r repo lang_version base_version patch context_dir <<EOF
$record
EOF

  build_image "$repo" "$lang_version" "$base_version" "$patch" "$context_dir"
done

echo
echo "Done."