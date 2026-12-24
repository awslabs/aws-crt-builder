#!/usr/bin/env bash
#
# run.sh - Run the ABI check with no registry or AWS credentials: build the
# toolchain image from the Dockerfile next to this action, then run the
# check-abi scripts inside it. Works in a GitHub job or on any host with docker.
#
# Inputs (env):
#   ABI_LIB_NAME       library name, e.g. aws-c-common (required)
#   GITHUB_WORKSPACE   existing checkout of the head, with full history. When
#                      unset, the library is cloned from ABI_REPO_URL.
#   ABI_REPO_URL       clone URL when GITHUB_WORKSPACE is unset
#                      (default https://github.com/awslabs/<ABI_LIB_NAME>)
#   ABI_HEAD_REF       ref to check out after cloning (default main)
#   ABI_BASE_REF       ref to compare against (default: merge-base with the
#                      default branch)
#   BUILDER_VERSION    builder.pyz version or channel (default latest)
#   BUILDER_SOURCE     releases | channels (default releases)
#   BUILDER_HOST       builder artifact host
#   ABI_BASE_IMAGE     base image for the toolchain image (default ubuntu:22.04)
#   ABI_KEEP_CLONE     set to keep a clone this script made
#
# Prints "ABI_LABEL_RESULT::<label>" and, under GitHub Actions, writes
# label= and rc= to $GITHUB_OUTPUT. Exit code is the check's exit code.

set -uo pipefail

ACTION_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ACTIONS_ROOT="$(cd "${ACTION_DIR}/.." && pwd)"
LIB_NAME="${ABI_LIB_NAME:?ABI_LIB_NAME must be set}"
IMAGE="abi-check-no-creds:local"

CLONE_DIR=""
if [[ -z "${GITHUB_WORKSPACE:-}" ]]; then
  CLONE_DIR="$(mktemp -d)"
  GITHUB_WORKSPACE="${CLONE_DIR}/${LIB_NAME}"
  git clone -q "${ABI_REPO_URL:-https://github.com/awslabs/${LIB_NAME}}" "$GITHUB_WORKSPACE" || exit 2
  git -C "$GITHUB_WORKSPACE" checkout -q "${ABI_HEAD_REF:-main}" || exit 2
  ABI_DEFAULT_BRANCH="${ABI_DEFAULT_BRANCH:-$(git -C "$GITHUB_WORKSPACE" symbolic-ref -q --short refs/remotes/origin/HEAD | sed 's|^origin/||')}"
fi
export GITHUB_WORKSPACE

docker build -q -t "$IMAGE" --build-arg "BASE_IMAGE=${ABI_BASE_IMAGE:-ubuntu:22.04}" "$ACTION_DIR" >/dev/null || exit 2

SUMMARY_MOUNT=()
SUMMARY_ENV=()
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  SUMMARY_MOUNT=(-v "${GITHUB_STEP_SUMMARY}:${GITHUB_STEP_SUMMARY}")
  SUMMARY_ENV=(--env "GITHUB_STEP_SUMMARY=${GITHUB_STEP_SUMMARY}")
fi

OUT="$(mktemp)"
docker run --rm \
  -v "${GITHUB_WORKSPACE}:${GITHUB_WORKSPACE}" \
  -v "${ACTIONS_ROOT}:/opt/actions:ro" \
  "${SUMMARY_MOUNT[@]}" \
  --env "GITHUB_WORKSPACE=${GITHUB_WORKSPACE}" \
  --env "GITHUB_BASE_REF=${GITHUB_BASE_REF:-}" \
  --env "GITHUB_HEAD_REF=${GITHUB_HEAD_REF:-}" \
  --env "ABI_BASE_REF=${ABI_BASE_REF:-}" \
  --env "ABI_DEFAULT_BRANCH=${ABI_DEFAULT_BRANCH:-}" \
  --env "GITHUB_RUN_ID=${GITHUB_RUN_ID:-}" \
  --env "GITHUB_RUN_NUMBER=${GITHUB_RUN_NUMBER:-}" \
  --env "ABI_LIB_NAME=${LIB_NAME}" \
  --env "BUILDER_VERSION=${BUILDER_VERSION:-latest}" \
  --env "BUILDER_SOURCE=${BUILDER_SOURCE:-releases}" \
  --env "BUILDER_HOST=${BUILDER_HOST:-https://d19elf31gohf1l.cloudfront.net}" \
  "${SUMMARY_ENV[@]}" \
  --entrypoint bash \
  "$IMAGE" \
  /opt/actions/check-abi/scripts/abi_check.sh | tee "$OUT"
RC="${PIPESTATUS[0]}"

# The container ran as root; give the checkout back to the caller.
docker run --rm -v "${GITHUB_WORKSPACE}:${GITHUB_WORKSPACE}" --entrypoint chown "$IMAGE" \
  -R "$(id -u):$(id -g)" "$GITHUB_WORKSPACE" || true

LABEL="$(grep -o 'ABI_LABEL_RESULT::[a-zA-Z0-9_-]*' "$OUT" | tail -n1 | cut -d: -f3 || true)"
rm -f "$OUT"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  [[ -n "$LABEL" ]] && echo "label=${LABEL}" >> "$GITHUB_OUTPUT"
  echo "rc=${RC}" >> "$GITHUB_OUTPUT"
fi
if [[ -n "$CLONE_DIR" && -z "${ABI_KEEP_CLONE:-}" ]]; then
  rm -rf "$CLONE_DIR"
fi
exit "$RC"
