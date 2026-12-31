#!/usr/bin/env bash
#
# Build the TF2 Object Detection training image and push it to ECR.
#
# Usage: bash ./docker/build_and_push.sh <image_name>
#
# Output:
# - The notebook shows one short line per step, a "still running" line every
#   minute, and a final SUCCESS or ERROR message.
# - The full Docker build/push output goes to docker/build.log. On failure, the
#   end of that log is printed so the error is visible in the notebook.
# - docker/ecr_image_fullname.txt is written only after a successful push.

set -euo pipefail

image=${1:?"Usage: build_and_push.sh <image_name>"}

# Directory this script lives in (the docker/ folder).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG="${SCRIPT_DIR}/build.log"
URI_FILE="${SCRIPT_DIR}/ecr_image_fullname.txt"
# Builds succeeded on a default notebook instance with ~18 GB free after
# `docker system prune -a -f`; a build with ~15.7 GB free ran out of space.
MIN_FREE_GB=16
SCRIPT_START=$(date +%s)

fail() {
    echo ""
    echo "=============================================================="
    echo "ERROR: $1"
    echo "=============================================================="
    shift
    for line in "$@"; do echo "$line"; done
    exit 1
}

minutes_since() { echo $(( ($(date +%s) - $1) / 60 )); }

# Run a step in the background, log its output, print a heartbeat every minute.
run_step() {
    local label="$1"; shift
    local start; start=$(date +%s)
    echo "${label} ..."
    echo "===== ${label} ($(date)) =====" >> "${LOG}"
    "$@" >> "${LOG}" 2>&1 &
    local pid=$! ticks=0
    while kill -0 "${pid}" 2>/dev/null; do
        sleep 5
        ticks=$((ticks + 1))
        if [ $((ticks % 12)) -eq 0 ] && kill -0 "${pid}" 2>/dev/null; then
            echo "    still running ($(minutes_since "${start}") min)"
        fi
    done
    if wait "${pid}"; then
        echo "    OK ($(minutes_since "${start}") min)"
    else
        echo ""
        echo "---------- last 40 lines of docker/build.log ----------"
        tail -n 40 "${LOG}"
        echo "--------------------------------------------------------"
        fail "${label} failed." "Full log: ${LOG}"
    fi
}

# ---------------------------------------------------------------------------
# Pre-checks (fast, no Docker work yet)
# ---------------------------------------------------------------------------
: > "${LOG}"
# Remove the old URI so a failed run can never leave a stale image for training.
rm -f "${URI_FILE}"

echo "[1/5] Checking prerequisites ..."

if [ ! -d "${SCRIPT_DIR}/models/research/object_detection" ]; then
    fail "docker/models/research/object_detection is missing." \
         "Run the earlier notebook cell that clones the TF Models repo, then run this cell again."
fi

# The image must be built from the TF Models commit it was tested with. A newer
# checkout (e.g. master) needs a newer Python than the base image provides.
EXPECTED_COMMIT=40695ad8964145a90ae1abbcc740c086e7364eac
ACTUAL_COMMIT=$(git -C "${SCRIPT_DIR}/models" rev-parse HEAD 2>/dev/null || echo "unknown")
if [ "${ACTUAL_COMMIT}" != "${EXPECTED_COMMIT}" ]; then
    fail "docker/models is at commit ${ACTUAL_COMMIT}, expected ${EXPECTED_COMMIT}." \
         "Re-run the notebook cell that clones the TF Models repo (it pins the correct commit)."
fi

for f in Dockerfile constraints.txt smoke_test.py; do
    [ -f "${SCRIPT_DIR}/${f}" ] || fail "docker/${f} is missing." "Restore it from the starter code."
done

docker info > /dev/null 2>&1 || fail "Docker is not running on this notebook instance." \
    "Open a terminal and run: sudo systemctl start docker"

DOCKER_ROOT=$(docker info -f '{{.DockerRootDir}}')
FREE_GB=$(df -BG --output=avail "${DOCKER_ROOT}" | tail -1 | tr -dc '0-9')
if [ "${FREE_GB}" -lt "${MIN_FREE_GB}" ]; then
    fail "Only ${FREE_GB} GB free for Docker (${DOCKER_ROOT}); the build needs at least ${MIN_FREE_GB} GB." \
         "Free space by removing old images and build cache (images already pushed to ECR are not affected):" \
         "    docker system prune -a -f && docker builder prune -a -f" \
         "Then run this cell again."
fi
echo "    OK (${FREE_GB} GB free for Docker)"

ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text 2>>"${LOG}") \
    || fail "Could not read the AWS account ID." "Check the notebook instance's IAM role. Details: ${LOG}"
# 'aws configure get region' exits non-zero when no region is configured.
AWS_REGION=$(aws configure get region || true)
AWS_REGION=${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
TAG=$(date +%Y%m%d%H%M%S)
fullname="${REGISTRY}/${image}:${TAG}"

# ---------------------------------------------------------------------------
# ECR repository and login
# ---------------------------------------------------------------------------
ecr_setup() {
    if ! aws ecr describe-repositories --region "${AWS_REGION}" --repository-names "${image}" > /dev/null 2>&1; then
        echo "Creating ECR repository ${image}"
        aws ecr create-repository --region "${AWS_REGION}" --repository-name "${image}" > /dev/null
    fi
    aws ecr get-login-password --region "${AWS_REGION}" \
        | docker login --username AWS --password-stdin "${REGISTRY}"
}
run_step "[2/5] Logging in to ECR (${REGISTRY})" ecr_setup

# ---------------------------------------------------------------------------
# Build (includes the smoke test in the last Dockerfile step)
# ---------------------------------------------------------------------------
docker_build() {
    cd "${SCRIPT_DIR}"
    BUILDKIT_PROGRESS=plain docker build --no-cache -t "${image}" -f Dockerfile .
    docker tag "${image}" "${fullname}"
}
run_step "[3/5] Building image (usually 10-20 min)" docker_build

SMOKE=$(grep -E "Python [0-9.]+ \| TensorFlow|TFRecord decode OK" "${LOG}" | sed -E 's/^#[0-9]+ [0-9.]+ //' | tr '\n' ' ' || true)
echo "    Smoke test: ${SMOKE:-see build.log}"

# ---------------------------------------------------------------------------
# Push (retried, because large pushes can hit transient network errors)
# ---------------------------------------------------------------------------
docker_push() {
    local attempt
    for attempt in 1 2 3; do
        echo "Push attempt ${attempt}"
        if docker push "${fullname}"; then
            return 0
        fi
        sleep 10
    done
    return 1
}
run_step "[4/5] Pushing image to ECR (usually 5-15 min)" docker_push

# ---------------------------------------------------------------------------
# Confirm ECR has the image, then save the URI for the training cell
# ---------------------------------------------------------------------------
echo "[5/5] Verifying image in ECR ..."
aws ecr describe-images --region "${AWS_REGION}" --repository-name "${image}" \
    --image-ids imageTag="${TAG}" > /dev/null 2>>"${LOG}" \
    || fail "The push finished but ECR does not list tag ${TAG}." "Run this cell again. Details: ${LOG}"
echo "${fullname}" > "${URI_FILE}"
echo "    OK"

echo ""
echo "=============================================================="
echo "SUCCESS: training image built and pushed to ECR"
echo "  Image: ${fullname}"
echo "  Saved: docker/ecr_image_fullname.txt"
echo "  Time:  $(minutes_since "${SCRIPT_START}") min"
echo "=============================================================="
