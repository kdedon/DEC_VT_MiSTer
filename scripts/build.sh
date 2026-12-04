#!/usr/bin/env bash
# Full Quartus compile and an area/timing summary.
# One Quartus fit machine-wide: waits on the shared lock (QUARTUS_LOCK, default
# $TMPDIR/quartus.lock) and refuses to start while another quartus process
# runs.  Uses quartus_sh on PATH, else the pinned Quartus Lite 17.0.2 image.  Output: output_files/DEC_VT.rbf, summary.txt.
set -euo pipefail

repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
docker_opts="${QUARTUS_DOCKER_OPTS:-}"	# e.g. --memory=12g --memory-swap=12g
image="${QUARTUS_IMAGE:-theypsilon/quartus-lite-c5@sha256:f638634df509786bc7507dbcb45673acd6adf32e5278c7b4e64ce67ae8ac2c70}"
lock="${QUARTUS_LOCK:-${TMPDIR:-/tmp}/quartus.lock}"

quartus() {
  if command -v "$1" >/dev/null 2>&1; then
    (cd "${repo}" && "$@")
  else
    # shellcheck disable=SC2086
    docker run --rm ${docker_opts} --user "$(id -u):$(id -g)" --volume "${repo}:/work" --workdir /work \
      "${image}" "/opt/intelFPGA_lite/quartus/bin/$1" "${@:2}"
  fi
}

mkdir -p "${repo}/output_files" "$(dirname "${lock}")"
exec 9>"${lock}"
flock 9
if pgrep -x 'quartus_(map|fit|sta|asm|sh)' >/dev/null; then
  echo "build: another Quartus is running; not starting" >&2; exit 3
fi
nice -n 10 bash -c "$(declare -f quartus); repo='${repo}'; image='${image}'; docker_opts='${docker_opts}'; quartus quartus_sh --flow compile DEC_VT" \
  > "${repo}/output_files/flow.log" 2>&1 || { tail -60 "${repo}/output_files/flow.log"; exit 1; }

out="${repo}/output_files"
{
  echo "DEC_VT $(date -I)"
  grep -E 'Logic utilization|Total registers|Total block memory bits|Total RAM Blocks|Total DSP Blocks|Total PLLs' "${out}/DEC_VT.fit.summary"
  for t in 'Fmax Summary' 'Setup Summary' 'Hold Summary' 'Recovery Summary' 'Removal Summary'; do
    grep -A14 "^; ${t} " "${out}/DEC_VT.sta.rpt" | grep -E '^; ' | grep -v "^; ${t}" || true
  done
} > "${out}/summary.txt"
cat "${out}/summary.txt"
