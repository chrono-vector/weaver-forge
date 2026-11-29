#!/usr/bin/env bash
# Independent Witness host orchestrator — Grok Build narrow clean rebuild.
# Author-only helper: do not execute from owner remediation sessions without Witness independence.
#
# Package version 1.0.0-rc8 (rc8 next-candidate generation; host-orchestrator).
#
# Canonical identity constants are immutable and separate from the "effective" values actually
# used for a run. Any effective value that differs from its canonical counterpart requires the
# explicit --noncanonical-deviation flag; without it the script refuses to run rather than
# silently accepting an environment-variable override.
#
# Pipeline stages are numbered STEP 1..STEP 22 in comments and in mark_stage() labels below, for
# unambiguous cross-reference between this file, evidence, and remediation records. STEP 10 is
# the host-side ENVIRONMENT.txt generator (dual-owned; the container appends toolchain facts).
#
# Outcome authority (RC3B-008 / Phase 3D): once the container has run, the single source of truth
# for `outcome` is the container-written BUILD_EXIT_CODE.txt. The host NEVER reconstructs an
# ordinary outcome from cargo_started/artifact-presence/raw Docker exit code alone, and NEVER
# overwrites a valid container-owned BUILD_EXIT_CODE.txt after Docker. Missing/invalid container
# results are recorded in host-owned HOST_OUTCOME_INGESTION.txt (see parse_container_result_tuple
# and finalize_post_docker_host_failure). preliminary_success_eligible remains NO (Phase 3F-A/B).
# Phase 3F-B: after preliminary manifest finalization the host invokes the repository validator in
# --host-preliminary mode, records host-owned VALIDATOR_RESULT.txt outside EVIDENCE_DIR, and
# requires validator process exit 0 plus exact STRUCTURAL VALIDATION: PASS before host exit 0.
set -Eeuo pipefail

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# Weaver Forge repo root when this script lives in the published package path.
WEAVER_FORGE_PACKAGE_REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"

# ---------------------------------------------------------------------------
# Canonical constants (immutable; never assigned from the environment)
# ---------------------------------------------------------------------------
readonly PACKAGE_VERSION="1.0.0-rc8"
readonly CANONICAL_WEAVER_FORGE_URL="https://github.com/chrono-vector/weaver-forge.git"
readonly CANONICAL_WEAVER_FORGE_TAG="grok-build-witness-v1.0.0-rc8"
# Package commit identity is derived at runtime from the annotated tag
# (refs/tags/${CANONICAL_WEAVER_FORGE_TAG}^{commit}). The tagged package MUST
# NOT embed its own future commit hash — that creates a self-referential
# commit problem. Do not reintroduce CANONICAL_WEAVER_FORGE_EXPECTED_COMMIT.
readonly CANONICAL_GROK_BUILD_URL="https://github.com/xai-org/grok-build.git"
readonly CANONICAL_GROK_BUILD_COMMIT="98c3b2438aa922fbbe6178a5c0a4c48f85edc8ce"
readonly CANONICAL_RUST_IMAGE="docker.io/library/rust@sha256:6ca5ad23231207874325a751b9df584d51cd42c066c74c6963c264e3233c3e8e"
readonly CANONICAL_IMAGE_DIGEST="sha256:6ca5ad23231207874325a751b9df584d51cd42c066c74c6963c264e3233c3e8e"
readonly CANONICAL_CARGO_LOCK_SHA256="1512bb4fef0c1166c6a15a3398da9593903be1759b759ce78d9958913e61b421"
readonly CANONICAL_BUILD_CMD="cargo build -p xai-grok-pager-bin --locked"
readonly CANONICAL_EXPECTED_RUSTC_VERSION="1.92.0"
readonly CANONICAL_EXPECTED_DOTSLASH_VERSION="0.5.7"

# Defensive self-check: CANONICAL_IMAGE_DIGEST must be embedded verbatim in CANONICAL_RUST_IMAGE.
# A drift here would silently desynchronize two constants that must always agree.
if [[ "${CANONICAL_RUST_IMAGE}" != *"@${CANONICAL_IMAGE_DIGEST}" ]]; then
  echo "FATAL[self-check]: CANONICAL_IMAGE_DIGEST is not embedded in CANONICAL_RUST_IMAGE; refusing to run with inconsistent constants" >&2
  exit 2
fi

# ---------------------------------------------------------------------------
# Effective values (default = canonical; overridable via environment, but
# any actual deviation is refused unless --noncanonical-deviation is given).
# ---------------------------------------------------------------------------
EFFECTIVE_WEAVER_FORGE_URL="${WEAVER_FORGE_URL:-${CANONICAL_WEAVER_FORGE_URL}}"
EFFECTIVE_WEAVER_FORGE_TAG="${WEAVER_FORGE_TAG:-${CANONICAL_WEAVER_FORGE_TAG}}"
EFFECTIVE_GROK_BUILD_URL="${GROK_BUILD_URL:-${CANONICAL_GROK_BUILD_URL}}"
EFFECTIVE_GROK_BUILD_COMMIT="${GROK_BUILD_COMMIT:-${CANONICAL_GROK_BUILD_COMMIT}}"
EFFECTIVE_RUST_IMAGE="${RUST_IMAGE:-${CANONICAL_RUST_IMAGE}}"
EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256="${EXPECTED_CARGO_LOCK_SHA256:-${CANONICAL_CARGO_LOCK_SHA256}}"
EFFECTIVE_BUILD_CMD="${BUILD_CMD:-${CANONICAL_BUILD_CMD}}"
EFFECTIVE_EXPECTED_RUSTC_VERSION="${EXPECTED_RUSTC_VERSION:-${CANONICAL_EXPECTED_RUSTC_VERSION}}"
EFFECTIVE_EXPECTED_DOTSLASH_VERSION="${EXPECTED_DOTSLASH_VERSION:-${CANONICAL_EXPECTED_DOTSLASH_VERSION}}"

# Optional ADDITIONAL verification input only. Not a canonical constant.
# When non-empty, the resolved tag commit (and detached HEAD) must equal it.
# Absence does not weaken tag→HEAD consistency checks. Never store a
# placeholder for this value inside the fixed tagged package.
WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT="${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT:-}"

# ---------------------------------------------------------------------------
# Mandatory automated evidence files. init_mandatory_evidence writes a
# NOT_REACHED placeholder only for the host-owned names. The container-owned
# names below are not created by the host.
# ---------------------------------------------------------------------------
readonly MANDATORY_EVIDENCE_FILES=(
  WEAVER_FORGE_PACKAGE_IDENTITY.txt
  ENVIRONMENT.txt
  SOURCE_ACQUISITION.txt
  SOURCE_IDENTITY.txt
  IMAGE_IDENTITY.txt
  BOOTSTRAP.txt
  CLEAN_TARGET_PROOF.txt
  BUILD_COMMAND.txt
  BUILD_ENVIRONMENT.txt
  CONTAINER_STDOUT.txt
  CONTAINER_STDERR.txt
  DOCKER_EXIT_CODE.txt
  BUILD_STDOUT.txt
  BUILD_STDERR.txt
  BUILD_EXIT_CODE.txt
  BUILD_TIMING.txt
  ARTIFACT_IDENTITY.txt
  STATIC_ARTIFACT_INSPECTION.txt
  POST_BUILD_INTEGRITY.txt
)

# Same ten names skipped by finalize_pre_docker_infrastructure_failure.
# Host does not generate, fill, or overwrite these files.
readonly CONTAINER_OWNED_EVIDENCE_FILES=(
  BOOTSTRAP.txt
  CLEAN_TARGET_PROOF.txt
  BUILD_COMMAND.txt
  BUILD_ENVIRONMENT.txt
  BUILD_STDOUT.txt
  BUILD_STDERR.txt
  BUILD_EXIT_CODE.txt
  BUILD_TIMING.txt
  ARTIFACT_IDENTITY.txt
  STATIC_ARTIFACT_INSPECTION.txt
)

# Closed auxiliary-file allow-list (RC3B-021): the ONLY host-written files under
# EVIDENCE_DIR that are not in MANDATORY_EVIDENCE_FILES and not a manual Witness
# file (WITNESS_STATEMENT.md / WITNESS_VERDICT.md / DEVIATIONS.txt / REDACTIONS.md /
# EVIDENCE_MANIFEST.sha256, none of which this script writes to completion). Any
# other regular file found under EVIDENCE_DIR at the end of the automated run is a
# structural violation (see enforce_closed_aux_inventory()).
readonly ALLOWED_AUX_EVIDENCE_FILES=(
  HOST_RUN_METADATA.txt
  IMAGE_PULL_STDOUT.txt
  IMAGE_PULL_STDERR.txt
  CARGO_LOCK_INTEGRITY.txt
  HOST_OUTCOME_INGESTION.txt
)

# Required (not "aux") file this script also writes directly, outside the
# NOT_REACHED-initialized MANDATORY_EVIDENCE_FILES loop.
readonly DEVIATIONS_FILE_NAME="DEVIATIONS.txt"

# Fixed outcome vocabulary (must match container_narrow_build.sh and
# templates/validate_witness_evidence.py exactly).
readonly OUTCOME_ALLOWED_VALUES=(
  BUILD_NOT_STARTED
  CARGO_FAILED
  CARGO_SUCCEEDED_ARTIFACT_MISSING
  CARGO_SUCCEEDED_ARTIFACT_PRESENT
  INFRASTRUCTURE_FAILURE
)

# Nonterminal sentinels — never accepted as terminal container outcomes (Phase 3B contract).
readonly OUTCOME_NONTERMINAL_SENTINELS=(
  NOT_REACHED
  NOT_STARTED
  NOT_APPLICABLE
  RECORDED
  CHECKED
  pending
  pending_container_toolchain_capture
  bootstrap_complete
)

readonly HOST_OUTCOME_INGESTION_SCHEMA_VERSION="1"
readonly HOST_OUTCOME_INGESTION_FILE_NAME="HOST_OUTCOME_INGESTION.txt"
readonly POST_BUILD_INTEGRITY_FILE_NAME="POST_BUILD_INTEGRITY.txt"
readonly FINAL_BINDING_FILE_NAME="WEAVER_FORGE_FINAL_BINDING.txt"
# Phase 3F-B host-owned validator observation (outside EVIDENCE_DIR; never in manifest).
readonly VALIDATOR_RESULT_SCHEMA_VERSION="1"
readonly VALIDATOR_RESULT_FILE_NAME="VALIDATOR_RESULT.txt"
readonly VALIDATOR_STDOUT_FILE_NAME="VALIDATOR_STDOUT.txt"
readonly VALIDATOR_STDERR_FILE_NAME="VALIDATOR_STDERR.txt"
readonly VALIDATOR_HOST_DIR_NAME="host-validator"
readonly VALIDATOR_STRUCTURAL_PASS_PREFIX="STRUCTURAL VALIDATION: PASS"
readonly VALIDATOR_STRUCTURAL_FAIL_PREFIX="STRUCTURAL VALIDATION: FAIL"
readonly VALIDATOR_GATE_EXIT_CODE=12
# RC6-R2: Host-owned incomplete-package marker (outside EVIDENCE_DIR; not Witness
# evidence; not schema-register bound; runtime-only Host control record).
readonly PACKAGE_INCOMPLETE_SCHEMA_VERSION="1"
readonly PACKAGE_INCOMPLETE_FILE_NAME="PACKAGE_INCOMPLETE.txt"
readonly HOST_INCOMPLETE_DIR_NAME="host-incomplete"
readonly PACKAGE_INCOMPLETE_PACKAGE_STATE="INCOMPLETE_NOT_FINAL_SUBMISSION"
# Exact Phase 3E/4-S3 note string (non-circular completeness sequencing).
# Completeness fields are finalized before final manifest generation; the automated
# host run always records evidence_inventory_complete=no.
readonly FULL_INTEGRITY_GATE_NOTE="evidence_inventory_complete may become yes only after required final structural inputs (WITNESS_STATEMENT.md, WITNESS_VERDICT.md, DEVIATIONS.txt, REDACTIONS.md) are present and completeness fields are finalized; the final manifest is then generated exactly once and the evidence tree is immutable for validation; the automated host run always records evidence_inventory_complete=no"

readonly SYSTEM_PREFIXES=(
  /bin /boot /dev /etc /lib /lib64 /proc /root /run /sbin /sys
  /usr /usr/bin /usr/sbin /usr/lib /usr/lib64 /usr/local /var
)

# ---------------------------------------------------------------------------
# Mutable run state
# ---------------------------------------------------------------------------
WITNESS_ID=""
WORK_ROOT="${WORK_ROOT:-}"
WORK_ROOT_RESOLVED=""
ALLOW_NONEMPTY_WORK_ROOT=0
FORCE_WORK_ROOT_RESET=0
NONCANONICAL_DEVIATION_ACCEPTED=0
NONCANONICAL_RUN=0
VERDICT_CEILING="PASS"
declare -a CHANGED_IDENTITY_FIELDS=()
declare -a CHANGED_IDENTITY_FIELD_NAMES=()

CURRENT_STAGE="startup"
SPECIFIC_FAILURE_RECORDED=0
CARGO_STARTED="NO"
DOCKER_STARTED_UTC=""
DOCKER_FINISHED_UTC=""
DOCKER_STARTED_EPOCH=""
DOCKER_FINISHED_EPOCH=""
DOCKER_EXIT=""
OUTCOME="BUILD_NOT_STARTED"
FAILURE_STAGE="none"

WF_TAG_RAW_OBJECT_TYPE=""
WF_TAG_REF=""
WF_TAG_OBJECT_ID=""
BASE_PACKAGE_IDENTITY_CLOSED="no"
EVIDENCE_DIR=""
# Pre-Docker source integrity snapshot (Phase 2B); filled before docker run.
PRE_DOCKER_SRC_HEAD=""
PRE_DOCKER_SRC_CLEAN=""
# Load-bearing gate: every Docker CLI invocation (including docker version /
# docker context show metadata) is refused until identity closure sets this to
# exactly "yes" (RC4B-004 / Phase 2A).
IDENTITY_GATE_CLOSED="no"

# Phase 3D host outcome-ingestion state (reset by main; safe defaults for sourced tests).
HOST_FINALIZING_IN_PROGRESS="NO"
HOST_OUTCOME_INGESTION_WRITTEN="NO"
HOST_OUTCOME_INGESTION_FINGERPRINT=""
HOST_MAIN_ACTIVE="NO"
HOST_EVIDENCE_PHASE="OPEN"
HOST_ADAPTER_PID=""
HOST_BOUND_TIMER_PID=""
HOST_BOUND_WAIT_STATUS=""
# Pids this shell has observed alive. Cleared when that pid is judged finished.
HOST_PIDS_SEEN_ALIVE=""
HOST_NATIVE_PARENT_PID=""
HOST_NATIVE_PARENT_CREATION=""
HOST_BOUND_OBSERVATION="no"
HOST_TERMINAL_HANDLED="NO"
HOST_SIGNAL_NAME="NONE"
HOST_INCOMPLETE_MARKER_PATH=""
CONTAINER_RESULT_PRESENCE="MISSING"
CONTAINER_RESULT_VALID="NO"
CONTAINER_RESULT_ERROR="none"
PARSED_CONTAINER_OUTCOME=""
PARSED_CARGO_STARTED=""
PARSED_CARGO_EXIT_CODE=""
PARSED_ARTIFACT_PRESENT=""
PARSED_ARTIFACT_IDENTITY_COMPLETE=""
PARSED_STATIC_INSPECTION_COMPLETE=""
PARSED_SCHEMA_VERSION=""
PARSED_FAILURE_STAGE=""
PARSED_RUN_ID=""
HOST_INFRASTRUCTURE_STATUS="OK"
HOST_SOURCE_INTEGRITY_STATUS="OK"
HOST_POST_BUILD_INTEGRITY_STATUS="OK"
HOST_EVIDENCE_COMPLETENESS_STATUS="INCOMPLETE"
PRELIMINARY_SUCCESS_ELIGIBLE="NO"
POST_BUILD_INTEGRITY_OK="no"
POST_BUILD_STATUS="NOT_REACHED"
# Phase 3F-B host-owned validator gate state (safe defaults for sourced tests).
HOST_VALIDATOR_DIR=""
VALIDATOR_SCRIPT=""
HOST_PYTHON=""
VALIDATOR_PROCESS_EXIT_CODE=""
VALIDATOR_STRUCTURAL_STATUS="ABSENT"
VALIDATOR_STRUCTURAL_PASS="no"
VALIDATOR_FAILURE_STAGE="NOT_REACHED"
VALIDATOR_ERROR_REASON="none"
VALIDATOR_INVOCATION_STARTED_UTC=""
VALIDATOR_INVOCATION_FINISHED_UTC=""
VALIDATOR_STDOUT_PATH=""
VALIDATOR_STDERR_PATH=""
VALIDATOR_STDOUT_SHA256=""
VALIDATOR_STDERR_SHA256=""
VALIDATOR_MANIFEST_SHA256=""
VALIDATOR_COMMAND=""
VALIDATOR_RESULT_PATH=""
HOST_VALIDATOR_GATE_OK="no"
SOURCE_HEAD_UNCHANGED="no"
SOURCE_CLEAN_BEFORE="no"
SOURCE_CLEAN_AFTER="no"
CARGO_LOCK_UNCHANGED="no"
CARGO_LOCK_POST_MATCHES_EXPECTED="no"
SOURCE_OR_LOCK_CHANGED="no"
EVIDENCE_INVENTORY_COMPLETE="no"
FULL_INTEGRITY_GATE_ALL_FOUR_YES="no"
ARTIFACT_EXISTS="no"
ARTIFACT_PATH=""

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------
utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

sha256_of() { sha256sum "$1" | awk '{print $1}'; }

mark_stage() { CURRENT_STAGE="$1"; }

die_arg() {
  echo "FATAL[args]: $*" >&2
  usage >&2
  exit 2
}

# abort(): caller MUST have already written specific evidence describing the
# failure. This marks the failure as "specific" so the ERR trap does not
# clobber it with generic classification output.
abort() {
  local ec="$1"
  shift
  echo "FATAL[stage=${CURRENT_STAGE}]: $*" >&2
  SPECIFIC_FAILURE_RECORDED=1
  exit "${ec}"
}

write_not_reached() {
  local path="$1"
  {
    echo "evidence_schema_version=1"
    echo "status=NOT_REACHED"
    echo "applicable=no"
    echo "reason=stage_not_reached"
    echo "product_executed=NO"
    echo "ldd_used=NO"
  } > "${path}"
}

# Host-owned mandatory placeholders only. Container-owned files stay absent
# until the container script creates them. Safe to call from a sourced test.
init_mandatory_evidence() {
  local f co skip
  for f in "${MANDATORY_EVIDENCE_FILES[@]}"; do
    skip=0
    for co in "${CONTAINER_OWNED_EVIDENCE_FILES[@]}"; do
      [[ "${f}" == "${co}" ]] && skip=1 && break
    done
    [[ "${skip}" -eq 1 ]] && continue
    write_not_reached "${EVIDENCE_DIR}/${f}"
  done
}

# Phase 4-S2: outcome-specific NOT_APPLICABLE terminal for BOOTSTRAP /
# BUILD_COMMAND / BUILD_ENVIRONMENT. Initialization may still use
# write_not_reached; finalized S2 packages must not retain raw NOT_REACHED.
write_s2_not_applicable_terminal() {
  local path="$1"
  local outcome="$2"
  local stage="$3"
  local reason="$4"
  {
    echo "evidence_schema_version=1"
    echo "status=NOT_APPLICABLE"
    echo "applicability=not_applicable"
    echo "reason=${reason}"
    echo "authoritative_outcome=${outcome}"
    echo "failure_stage=${stage}"
    echo "product_executed=NO"
    echo "ldd_used=NO"
  } > "${path}"
}

# Phase 4-S2: exact HOST_RUN_METADATA append-entry grammar (owner=host).
# Required key order is normative; unknown keys are rejected by the validator.
append_host_run_metadata_entry() {
  [[ "${HOST_EVIDENCE_PHASE:-OPEN}" == "OPEN" ]] || return 1
  local entry_kind="$1"
  local payload="$2"
  local target="${EVIDENCE_DIR}/HOST_RUN_METADATA.txt"
  [[ -n "${EVIDENCE_DIR}" ]] || return 0
  {
    echo "BEGIN_HOST_RUN_METADATA_ENTRY"
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID:-}"
    echo "witness_id=${WITNESS_ID:-}"
    echo "entry_kind=${entry_kind}"
    echo "entry_utc=$(utc_now)"
    echo "payload=${payload}"
    echo "END_HOST_RUN_METADATA_ENTRY"
  } >> "${target}"
}

# Read the first "key=value" line from a file, tolerant of no match (never
# trips `set -e`). Returns `default` when the key is absent or the file is
# missing.
read_first_kv() {
  local file="$1" key="$2" default="${3:-NOT_RECORDED}"
  local line=""
  if [[ -f "${file}" ]]; then
    line="$(grep -m1 "^${key}=" "${file}" 2>/dev/null)" || true
  fi
  if [[ -n "${line}" ]]; then
    printf '%s' "${line#*=}"
  else
    printf '%s' "${default}"
  fi
}

# Symlink-safe reset of a single managed scratch/child path (RC3B-010): a
# symlink is unlinked directly and NEVER followed into `rm -rf`. This is
# independent of, and in addition to, the WORK_ROOT-level guard below.
safe_reset_managed_path() {
  local p="$1"
  if [[ -L "${p}" ]]; then
    rm -f -- "${p}"
    return 0
  fi
  if [[ -e "${p}" ]]; then
    rm -rf -- "${p}"
  fi
}

is_allowed_outcome() {
  local v="$1" o
  for o in "${OUTCOME_ALLOWED_VALUES[@]}"; do
    [[ "${v}" == "${o}" ]] && return 0
  done
  return 1
}

is_nonterminal_outcome_sentinel() {
  local v="$1" s
  for s in "${OUTCOME_NONTERMINAL_SENTINELS[@]}"; do
    [[ "${v}" == "${s}" ]] && return 0
  done
  return 1
}

reject_field_newlines() {
  local label="$1"
  local value="$2"
  if [[ "${value}" == *$'\n'* || "${value}" == *$'\r'* ]]; then
    echo "FATAL: field ${label} contains CR/LF; refusing to write" >&2
    return 1
  fi
  return 0
}

# Safe token grammar (matches validate_witness_evidence.is_safe_token):
# non-empty, ^[a-zA-Z0-9._-]+$, no whitespace, no path separators, no "..".
is_safe_token() {
  local value="$1"
  if [[ -z "${value}" ]]; then
    return 1
  fi
  if [[ "${value}" == *$'\n'* || "${value}" == *$'\r'* || "${value}" == *" "* || "${value}" == *$'\t'* ]]; then
    return 1
  fi
  if [[ "${value}" == *"/"* || "${value}" == *"\\"* || "${value}" == *".."* ]]; then
    return 1
  fi
  [[ "${value}" =~ ^[a-zA-Z0-9._-]+$ ]]
}

# Atomic same-directory write + rename for host-owned evidence. No eval.
write_evidence_file_atomic() {
  local dest="$1"
  local dir base tmp
  if [[ "${HOST_EVIDENCE_PHASE:-OPEN}" != "OPEN" ]]; then
    [[ "${HOST_EVIDENCE_PHASE}" == "MANIFEST_READY" && "${dest##*/}" == "${FINAL_BINDING_FILE_NAME}" ]] || return 1
  fi
  if [[ -z "${dest}" ]]; then
    echo "write_evidence_file_atomic: empty destination" >&2
    return 1
  fi
  dir="$(dirname -- "${dest}")"
  base="$(basename -- "${dest}")"
  if [[ ! -d "${dir}" ]]; then
    echo "write_evidence_file_atomic: evidence directory missing: ${dir}" >&2
    return 1
  fi
  tmp="${dir}/.tmp.${base}.$$.${RANDOM}"
  if ! cat > "${tmp}"; then
    rm -f -- "${tmp}" 2>/dev/null || true
    echo "write_evidence_file_atomic: write failed for ${dest}" >&2
    return 1
  fi
  if ! mv -f -- "${tmp}" "${dest}"; then
    rm -f -- "${tmp}" 2>/dev/null || true
    echo "write_evidence_file_atomic: rename failed for ${dest}" >&2
    return 1
  fi
  return 0
}

# Count exact key= occurrences in a file (literal key prefix).
count_kv_key() {
  local file="$1" key="$2"
  local count=0
  local line
  if [[ ! -f "${file}" ]]; then
    printf '0'
    return 0
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${line}" == "${key}="* ]]; then
      count=$((count + 1))
    fi
  done < "${file}"
  printf '%s' "${count}"
}

# Read first key= value; empty string if absent (no default substitution).
read_kv_strict() {
  local file="$1" key="$2"
  local line val
  if [[ -f "${file}" ]]; then
    while IFS= read -r line || [[ -n "${line}" ]]; do
      # Strip trailing CR from CRLF files before key match.
      line="${line%$'\r'}"
      if [[ "${line}" == "${key}="* ]]; then
        val="${line#*=}"
        printf '%s' "${val}"
        return 0
      fi
    done < "${file}"
  fi
  printf ''
  return 0
}

# Validate a single evidence file for malformed lines / duplicate keys among
# the supplied key list. Sets CONTAINER_RESULT_ERROR on failure.
_validate_kv_file_keys() {
  local file="$1"
  shift
  local -a keys=("$@")
  local line key val k count
  local seen_keys=""

  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    # Skip blanks and comments / schema markers.
    [[ -z "${line}" ]] && continue
    [[ "${line}" == \#* ]] && continue
    [[ "${line}" == BEGIN_SCHEMA_BLOCK* ]] && continue
    [[ "${line}" == END_SCHEMA_BLOCK ]] && continue
    if [[ "${line}" != *=* ]]; then
      CONTAINER_RESULT_ERROR="malformed_key_line"
      return 1
    fi
    key="${line%%=*}"
    val="${line#*=}"
    if [[ -z "${key}" ]]; then
      CONTAINER_RESULT_ERROR="malformed_key_line"
      return 1
    fi
    if [[ "${key}" == *$'\n'* || "${key}" == *$'\r'* || "${val}" == *$'\n'* || "${val}" == *$'\r'* ]]; then
      CONTAINER_RESULT_ERROR="crlf_injection"
      return 1
    fi
    # Track duplicate keys for any key= line in the file.
    case " ${seen_keys} " in
      *" ${key} "*)
        CONTAINER_RESULT_ERROR="duplicate_tuple_key_${key}"
        return 1
        ;;
    esac
    seen_keys="${seen_keys} ${key}"
  done < "${file}"

  for k in "${keys[@]}"; do
    count="$(count_kv_key "${file}" "${k}")"
    if [[ "${count}" -gt 1 ]]; then
      CONTAINER_RESULT_ERROR="duplicate_tuple_key_${k}"
      return 1
    fi
  done
  return 0
}

_reset_parsed_container_result() {
  CONTAINER_RESULT_PRESENCE="MISSING"
  CONTAINER_RESULT_VALID="NO"
  CONTAINER_RESULT_ERROR="none"
  PARSED_CONTAINER_OUTCOME=""
  PARSED_CARGO_STARTED=""
  PARSED_CARGO_EXIT_CODE=""
  PARSED_ARTIFACT_PRESENT=""
  PARSED_ARTIFACT_IDENTITY_COMPLETE=""
  PARSED_STATIC_INSPECTION_COMPLETE=""
  PARSED_SCHEMA_VERSION=""
  PARSED_FAILURE_STAGE=""
  PARSED_RUN_ID=""
}

# Apply Phase 3B tuple consistency rules. Reject contradictions; never normalize.
_validate_container_result_tuple_consistency() {
  local outcome="${PARSED_CONTAINER_OUTCOME}"
  local cargo_started="${PARSED_CARGO_STARTED}"
  local cargo_exit="${PARSED_CARGO_EXIT_CODE}"
  local artifact_present="${PARSED_ARTIFACT_PRESENT}"
  local identity_complete="${PARSED_ARTIFACT_IDENTITY_COMPLETE}"
  local static_complete="${PARSED_STATIC_INSPECTION_COMPLETE}"

  case "${outcome}" in
    BUILD_NOT_STARTED)
      if [[ "${cargo_started}" != "NO" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_BUILD_NOT_STARTED_cargo_started"
        return 1
      fi
      if [[ "${artifact_present}" != "NO" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_BUILD_NOT_STARTED_artifact_present"
        return 1
      fi
      ;;
    CARGO_FAILED)
      if [[ "${cargo_started}" != "YES" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_started"
        return 1
      fi
      if [[ "${cargo_exit}" == "0" || "${cargo_exit}" == "NOT_APPLICABLE" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_exit_code"
        return 1
      fi
      if ! [[ "${cargo_exit}" =~ ^[0-9]+$ ]]; then
        CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_exit_code"
        return 1
      fi
      if [[ "${cargo_exit}" -eq 0 ]]; then
        CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_exit_code"
        return 1
      fi
      ;;
    CARGO_SUCCEEDED_ARTIFACT_MISSING)
      if [[ "${cargo_started}" != "YES" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_MISSING_cargo_started"
        return 1
      fi
      if [[ "${cargo_exit}" != "0" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_MISSING_cargo_exit_code"
        return 1
      fi
      if [[ "${artifact_present}" != "NO" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_MISSING_artifact_present"
        return 1
      fi
      ;;
    CARGO_SUCCEEDED_ARTIFACT_PRESENT)
      if [[ "${cargo_started}" != "YES" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_PRESENT_cargo_started"
        return 1
      fi
      if [[ "${cargo_exit}" != "0" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_PRESENT_cargo_exit_code"
        return 1
      fi
      if [[ "${artifact_present}" != "YES" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_PRESENT_artifact_present"
        return 1
      fi
      if [[ -z "${identity_complete}" ]]; then
        CONTAINER_RESULT_ERROR="missing_artifact_identity_complete"
        return 1
      fi
      if [[ -z "${static_complete}" ]]; then
        CONTAINER_RESULT_ERROR="missing_static_inspection_complete"
        return 1
      fi
      ;;
    INFRASTRUCTURE_FAILURE)
      if [[ "${cargo_started}" != "YES" && "${cargo_started}" != "NO" ]]; then
        CONTAINER_RESULT_ERROR="contradiction_INFRASTRUCTURE_FAILURE_cargo_started"
        return 1
      fi
      if [[ -z "${PARSED_FAILURE_STAGE}" || "${PARSED_FAILURE_STAGE}" == "NOT_REACHED" || "${PARSED_FAILURE_STAGE}" == "NOT_STARTED" ]]; then
        CONTAINER_RESULT_ERROR="missing_infrastructure_failure_stage"
        return 1
      fi
      ;;
    *)
      CONTAINER_RESULT_ERROR="unsupported_outcome"
      return 1
      ;;
  esac

  # Cross-outcome rejections independent of case branch.
  if [[ "${artifact_present}" == "YES" && "${outcome}" == "CARGO_SUCCEEDED_ARTIFACT_MISSING" ]]; then
    CONTAINER_RESULT_ERROR="contradiction_ARTIFACT_MISSING_artifact_present"
    return 1
  fi
  if [[ "${cargo_exit}" == "0" && "${outcome}" == "CARGO_FAILED" ]]; then
    CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_exit_code"
    return 1
  fi
  if [[ "${cargo_started}" == "NO" && "${outcome}" == "CARGO_FAILED" ]]; then
    CONTAINER_RESULT_ERROR="contradiction_CARGO_FAILED_cargo_started"
    return 1
  fi
  if [[ "${cargo_started}" == "NO" && ( "${outcome}" == "CARGO_SUCCEEDED_ARTIFACT_MISSING" || "${outcome}" == "CARGO_SUCCEEDED_ARTIFACT_PRESENT" ) ]]; then
    CONTAINER_RESULT_ERROR="contradiction_success_outcome_cargo_started"
    return 1
  fi
  return 0
}

# Centralized host parser for the explicit container result tuple.
# Performs no filesystem writes, invokes no validator, invokes no external tool.
# Populates PARSED_* / CONTAINER_RESULT_* globals. Returns 0 when valid, 1 otherwise.
parse_container_result_tuple() {
  local build_exit_file="${EVIDENCE_DIR}/BUILD_EXIT_CODE.txt"
  local artifact_file="${EVIDENCE_DIR}/ARTIFACT_IDENTITY.txt"
  local static_file="${EVIDENCE_DIR}/STATIC_ARTIFACT_INSPECTION.txt"
  local outcome_count
  local raw_outcome
  local line key val

  _reset_parsed_container_result

  if [[ ! -e "${build_exit_file}" ]]; then
    CONTAINER_RESULT_PRESENCE="MISSING"
    CONTAINER_RESULT_ERROR="build_exit_code_file_missing"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if [[ ! -s "${build_exit_file}" ]]; then
    CONTAINER_RESULT_PRESENCE="EMPTY"
    CONTAINER_RESULT_ERROR="build_exit_code_file_empty"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  CONTAINER_RESULT_PRESENCE="PRESENT"

  if ! _validate_kv_file_keys "${build_exit_file}"; then
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi

  outcome_count="$(count_kv_key "${build_exit_file}" "outcome")"
  if [[ "${outcome_count}" -eq 0 ]]; then
    CONTAINER_RESULT_ERROR="outcome_field_missing"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if [[ "${outcome_count}" -gt 1 ]]; then
    CONTAINER_RESULT_ERROR="outcome_field_duplicated"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi

  raw_outcome="$(read_kv_strict "${build_exit_file}" "outcome")"
  if is_nonterminal_outcome_sentinel "${raw_outcome}"; then
    CONTAINER_RESULT_ERROR="terminal_sentinel_rejected_${raw_outcome}"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if ! is_allowed_outcome "${raw_outcome}"; then
    CONTAINER_RESULT_ERROR="unsupported_outcome_${raw_outcome:-EMPTY}"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  PARSED_CONTAINER_OUTCOME="${raw_outcome}"

  # Required keys from BUILD_EXIT_CODE — never default/infer.
  if [[ "$(count_kv_key "${build_exit_file}" "cargo_started")" -eq 0 ]]; then
    CONTAINER_RESULT_ERROR="missing_cargo_started"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if [[ "$(count_kv_key "${build_exit_file}" "cargo_exit_code")" -eq 0 ]]; then
    CONTAINER_RESULT_ERROR="missing_cargo_exit_code"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  PARSED_CARGO_STARTED="$(read_kv_strict "${build_exit_file}" "cargo_started")"
  PARSED_CARGO_EXIT_CODE="$(read_kv_strict "${build_exit_file}" "cargo_exit_code")"
  PARSED_SCHEMA_VERSION="$(read_kv_strict "${build_exit_file}" "evidence_schema_version")"
  PARSED_FAILURE_STAGE="$(read_kv_strict "${build_exit_file}" "failure_stage")"
  PARSED_RUN_ID="$(read_kv_strict "${build_exit_file}" "run_id")"
  # RC6-R3: no Host RUN_ID fallback — container must emit run_id explicitly.
  if [[ -z "${PARSED_RUN_ID}" ]]; then
    CONTAINER_RESULT_ERROR="missing_run_id"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if ! is_safe_token "${PARSED_RUN_ID}"; then
    CONTAINER_RESULT_ERROR="invalid_run_id"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi
  if [[ "${PARSED_RUN_ID}" != "${RUN_ID}" ]]; then
    CONTAINER_RESULT_ERROR="mismatch_run_id"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi

  # artifact_present: explicit only — BUILD_EXIT_CODE or ARTIFACT_IDENTITY.
  if [[ "$(count_kv_key "${build_exit_file}" "artifact_present")" -gt 0 ]]; then
    if [[ "$(count_kv_key "${build_exit_file}" "artifact_present")" -gt 1 ]]; then
      CONTAINER_RESULT_ERROR="duplicate_tuple_key_artifact_present"
      CONTAINER_RESULT_VALID="NO"
      return 1
    fi
    PARSED_ARTIFACT_PRESENT="$(read_kv_strict "${build_exit_file}" "artifact_present")"
  elif [[ -f "${artifact_file}" ]]; then
    if ! _validate_kv_file_keys "${artifact_file}"; then
      CONTAINER_RESULT_VALID="NO"
      return 1
    fi
    if [[ "$(count_kv_key "${artifact_file}" "artifact_present")" -eq 0 ]]; then
      CONTAINER_RESULT_ERROR="missing_artifact_present"
      CONTAINER_RESULT_VALID="NO"
      return 1
    fi
    if [[ "$(count_kv_key "${artifact_file}" "artifact_present")" -gt 1 ]]; then
      CONTAINER_RESULT_ERROR="duplicate_tuple_key_artifact_present"
      CONTAINER_RESULT_VALID="NO"
      return 1
    fi
    PARSED_ARTIFACT_PRESENT="$(read_kv_strict "${artifact_file}" "artifact_present")"
  else
    CONTAINER_RESULT_ERROR="missing_artifact_present"
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi

  # Normalize common lowercase artifact_present from older writers to YES/NO
  # only when already yes/no — do not invent from other fields.
  case "${PARSED_ARTIFACT_PRESENT}" in
    yes) PARSED_ARTIFACT_PRESENT="YES" ;;
    no) PARSED_ARTIFACT_PRESENT="NO" ;;
    YES|NO) ;;
    *)
      CONTAINER_RESULT_ERROR="unsupported_artifact_present_${PARSED_ARTIFACT_PRESENT}"
      CONTAINER_RESULT_VALID="NO"
      return 1
      ;;
  esac

  # Identity / static completion: explicit keys only (no inference from SHA/status).
  if [[ "$(count_kv_key "${build_exit_file}" "artifact_identity_complete")" -gt 0 ]]; then
    PARSED_ARTIFACT_IDENTITY_COMPLETE="$(read_kv_strict "${build_exit_file}" "artifact_identity_complete")"
  elif [[ -f "${artifact_file}" && "$(count_kv_key "${artifact_file}" "artifact_identity_complete")" -gt 0 ]]; then
    PARSED_ARTIFACT_IDENTITY_COMPLETE="$(read_kv_strict "${artifact_file}" "artifact_identity_complete")"
  fi

  if [[ "$(count_kv_key "${build_exit_file}" "static_inspection_complete")" -gt 0 ]]; then
    PARSED_STATIC_INSPECTION_COMPLETE="$(read_kv_strict "${build_exit_file}" "static_inspection_complete")"
  elif [[ -f "${artifact_file}" && "$(count_kv_key "${artifact_file}" "static_inspection_complete")" -gt 0 ]]; then
    PARSED_STATIC_INSPECTION_COMPLETE="$(read_kv_strict "${artifact_file}" "static_inspection_complete")"
  elif [[ -f "${static_file}" && "$(count_kv_key "${static_file}" "static_inspection_complete")" -gt 0 ]]; then
    PARSED_STATIC_INSPECTION_COMPLETE="$(read_kv_strict "${static_file}" "static_inspection_complete")"
  fi

  if ! _validate_container_result_tuple_consistency; then
    CONTAINER_RESULT_VALID="NO"
    return 1
  fi

  CONTAINER_RESULT_VALID="YES"
  CONTAINER_RESULT_ERROR="none"
  return 0
}

# Build HOST_OUTCOME_INGESTION.txt content on stdout (caller pipes to atomic writer).
# Exact field order (RC6-R3): schema_version, status, container_result_presence,
# container_result_valid, container_result_error, container_outcome,
# container_exit_code, cargo_started, cargo_exit_code, artifact_present,
# artifact_identity_complete, static_inspection_complete,
# host_infrastructure_status, host_source_integrity_status,
# post_build_integrity_status, evidence_completeness_status,
# preliminary_success_eligible, record_owner, container_run_id, run_id,
# failure_stage.
_host_outcome_ingestion_body() {
  local status="$1"
  local container_outcome_field="${PARSED_CONTAINER_OUTCOME}"
  if [[ "${CONTAINER_RESULT_VALID}" != "YES" ]]; then
    # Preserve missing/invalid visibility — never invent a terminal container outcome.
    if [[ -z "${container_outcome_field}" ]]; then
      container_outcome_field=""
    elif ! is_allowed_outcome "${container_outcome_field}"; then
      container_outcome_field="INVALID"
    fi
  fi
  printf '%s\n' "schema_version=${HOST_OUTCOME_INGESTION_SCHEMA_VERSION}"
  printf '%s\n' "status=${status}"
  printf '%s\n' "container_result_presence=${CONTAINER_RESULT_PRESENCE}"
  printf '%s\n' "container_result_valid=${CONTAINER_RESULT_VALID}"
  printf '%s\n' "container_result_error=${CONTAINER_RESULT_ERROR}"
  printf '%s\n' "container_outcome=${container_outcome_field}"
  printf '%s\n' "container_exit_code=${DOCKER_EXIT:-}"
  printf '%s\n' "cargo_started=${PARSED_CARGO_STARTED}"
  printf '%s\n' "cargo_exit_code=${PARSED_CARGO_EXIT_CODE}"
  printf '%s\n' "artifact_present=${PARSED_ARTIFACT_PRESENT}"
  printf '%s\n' "artifact_identity_complete=${PARSED_ARTIFACT_IDENTITY_COMPLETE}"
  printf '%s\n' "static_inspection_complete=${PARSED_STATIC_INSPECTION_COMPLETE}"
  printf '%s\n' "host_infrastructure_status=${HOST_INFRASTRUCTURE_STATUS}"
  printf '%s\n' "host_source_integrity_status=${HOST_SOURCE_INTEGRITY_STATUS}"
  printf '%s\n' "post_build_integrity_status=${HOST_POST_BUILD_INTEGRITY_STATUS}"
  printf '%s\n' "evidence_completeness_status=${HOST_EVIDENCE_COMPLETENESS_STATUS}"
  printf '%s\n' "preliminary_success_eligible=NO"
  printf '%s\n' "record_owner=HOST"
  # RC6-R3: container_run_id from parsed container only (may be empty when invalid);
  # run_id is Host RUN_ID only — never PARSED_RUN_ID fallback.
  printf '%s\n' "container_run_id=${PARSED_RUN_ID}"
  printf '%s\n' "run_id=${RUN_ID}"
  printf '%s\n' "failure_stage=${FAILURE_STAGE:-none}"
}

_host_outcome_ingestion_fingerprint() {
  local status="$1"
  printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' \
    "${status}" \
    "${CONTAINER_RESULT_PRESENCE}" \
    "${CONTAINER_RESULT_VALID}" \
    "${CONTAINER_RESULT_ERROR}" \
    "${PARSED_CONTAINER_OUTCOME}" \
    "${HOST_INFRASTRUCTURE_STATUS}" \
    "${HOST_SOURCE_INTEGRITY_STATUS}" \
    "${HOST_POST_BUILD_INTEGRITY_STATUS}" \
    "${HOST_EVIDENCE_COMPLETENESS_STATUS}" \
    "${DOCKER_EXIT:-}" \
    "${FAILURE_STAGE:-none}"
}

# Atomic writer for HOST_OUTCOME_INGESTION.txt. Fail-closed on write errors.
# Same-value repeat is idempotent; conflicting repeat fails closed.
write_host_outcome_ingestion_record() {
  local status="$1"
  local dest fingerprint prior
  dest="${EVIDENCE_DIR}/${HOST_OUTCOME_INGESTION_FILE_NAME}"

  reject_field_newlines "status" "${status}" || return 1
  reject_field_newlines "container_result_error" "${CONTAINER_RESULT_ERROR}" || return 1
  reject_field_newlines "container_outcome" "${PARSED_CONTAINER_OUTCOME}" || return 1
  reject_field_newlines "failure_stage" "${FAILURE_STAGE:-none}" || return 1
  reject_field_newlines "host_infrastructure_status" "${HOST_INFRASTRUCTURE_STATUS}" || return 1
  reject_field_newlines "host_source_integrity_status" "${HOST_SOURCE_INTEGRITY_STATUS}" || return 1
  reject_field_newlines "run_id" "${RUN_ID:-}" || return 1

  # RC6-R3: when container result is valid, require non-empty PARSED_RUN_ID == Host RUN_ID
  # before writing success-path records. container_outcome remains parsed-only.
  if [[ "${CONTAINER_RESULT_VALID}" == "YES" ]]; then
    if [[ -z "${PARSED_RUN_ID}" || "${PARSED_RUN_ID}" != "${RUN_ID}" ]]; then
      echo "write_host_outcome_ingestion_record: valid container requires PARSED_RUN_ID equal to Host RUN_ID" >&2
      return 1
    fi
    if [[ -z "${PARSED_CONTAINER_OUTCOME}" ]] || ! is_allowed_outcome "${PARSED_CONTAINER_OUTCOME}"; then
      echo "write_host_outcome_ingestion_record: valid container requires parsed container_outcome" >&2
      return 1
    fi
  fi

  fingerprint="$(_host_outcome_ingestion_fingerprint "${status}")"
  if [[ "${HOST_OUTCOME_INGESTION_WRITTEN}" == "YES" ]]; then
    if [[ "${HOST_OUTCOME_INGESTION_FINGERPRINT}" == "${fingerprint}" ]]; then
      return 0
    fi
    echo "write_host_outcome_ingestion_record: conflicting host finalization" >&2
    return 1
  fi

  if [[ -z "${EVIDENCE_DIR}" || ! -d "${EVIDENCE_DIR}" ]]; then
    echo "write_host_outcome_ingestion_record: evidence directory unavailable" >&2
    return 1
  fi

  if ! _host_outcome_ingestion_body "${status}" | write_evidence_file_atomic "${dest}"; then
    echo "write_host_outcome_ingestion_record: atomic write failed for ${dest}" >&2
    return 1
  fi
  HOST_OUTCOME_INGESTION_WRITTEN="YES"
  HOST_OUTCOME_INGESTION_FINGERPRINT="${fingerprint}"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  return 0
}

# ---------------------------------------------------------------------------
# Phase 3E: centralized host-owned POST_BUILD_INTEGRITY finalization.
# Container is a non-writer. Validator is schema consumer only in Phase 3E.
# status=OK iff post_build_integrity_ok=yes; otherwise status=FAILED.
# NOT_APPLICABLE is prohibited as a final POST_BUILD status.
# Exact ordered field set (must match template / validator / fixtures):
#   evidence_schema_version, run_id, status, outcome, authoritative_outcome,
#   source_head_before, source_head_after, source_head_unchanged,
#   source_clean_before, source_clean_after, cargo_lock_sha256_before,
#   cargo_lock_sha256_after, cargo_lock_unchanged, cargo_lock_post_matches_expected,
#   source_or_lock_changed, artifact_path, artifact_exists, docker_exit_code,
#   failure_stage, evidence_inventory_complete,
#   full_integrity_gate_all_four_yes, full_integrity_gate_note,
#   post_build_integrity_ok
# ---------------------------------------------------------------------------

# Apply status vocabulary from the technical ok flag. Fail-closed.
apply_host_post_build_status_policy() {
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  if [[ "${POST_BUILD_INTEGRITY_OK}" == "yes" ]]; then
    POST_BUILD_STATUS="OK"
    HOST_POST_BUILD_INTEGRITY_STATUS="OK"
  else
    POST_BUILD_INTEGRITY_OK="no"
    POST_BUILD_STATUS="FAILED"
    HOST_POST_BUILD_INTEGRITY_STATUS="FAILED"
  fi
}

# Fill fail-closed defaults for incomplete measurement globals before a
# FAILED POST_BUILD finalization (pre-Docker / post-Docker host failure paths).
prepare_failed_host_post_build_defaults() {
  POST_BUILD_INTEGRITY_OK="no"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  EVIDENCE_INVENTORY_COMPLETE="${EVIDENCE_INVENTORY_COMPLETE:-no}"
  FULL_INTEGRITY_GATE_ALL_FOUR_YES="no"
  SOURCE_HEAD_UNCHANGED="${SOURCE_HEAD_UNCHANGED:-no}"
  SOURCE_CLEAN_BEFORE="${SOURCE_CLEAN_BEFORE:-no}"
  SOURCE_CLEAN_AFTER="${SOURCE_CLEAN_AFTER:-no}"
  CARGO_LOCK_UNCHANGED="${CARGO_LOCK_UNCHANGED:-no}"
  CARGO_LOCK_POST_MATCHES_EXPECTED="${CARGO_LOCK_POST_MATCHES_EXPECTED:-no}"
  if [[ -z "${SRC_HEAD:-}" ]]; then
    SRC_HEAD="${PRE_DOCKER_SRC_HEAD:-NOT_REACHED}"
  fi
  if [[ -z "${SRC_HEAD_AFTER:-}" ]]; then
    SRC_HEAD_AFTER="NOT_REACHED"
  fi
  if [[ -z "${CARGO_LOCK_BEFORE:-}" ]]; then
    CARGO_LOCK_BEFORE="NOT_REACHED"
  fi
  if [[ -z "${CARGO_LOCK_AFTER:-}" ]]; then
    CARGO_LOCK_AFTER="NOT_REACHED"
  fi
  if [[ -z "${ARTIFACT_PATH:-}" ]]; then
    if [[ -n "${CARGO_TARGET_DIR:-}" ]]; then
      ARTIFACT_PATH="${CARGO_TARGET_DIR}/debug/xai-grok-pager"
    else
      ARTIFACT_PATH="NOT_REACHED"
    fi
  fi
  ARTIFACT_EXISTS="${ARTIFACT_EXISTS:-no}"
  if [[ "${SOURCE_HEAD_UNCHANGED}" == "yes" && "${CARGO_LOCK_UNCHANGED}" == "yes" ]]; then
    SOURCE_OR_LOCK_CHANGED="no"
  else
    SOURCE_OR_LOCK_CHANGED="yes"
  fi
  if [[ -z "${DOCKER_EXIT:-}" ]]; then
    DOCKER_EXIT="NOT_STARTED"
  fi
  if [[ -z "${OUTCOME:-}" ]]; then
    OUTCOME="INFRASTRUCTURE_FAILURE"
  fi
  if [[ -z "${FAILURE_STAGE:-}" || "${FAILURE_STAGE}" == "none" ]]; then
    : # keep caller stage when set to a real stage; 'none' is valid for some paths
  fi
}

# Write one complete host-owned POST_BUILD_INTEGRITY.txt. Fail-closed.
# Never creates, replaces, or mutates BUILD_EXIT_CODE.txt.
write_host_post_build_integrity_record() {
  local dest
  local source_or_lock_changed
  local authoritative_outcome
  if [[ -z "${EVIDENCE_DIR:-}" || ! -d "${EVIDENCE_DIR}" ]]; then
    echo "write_host_post_build_integrity_record: evidence directory unavailable" >&2
    return 1
  fi
  dest="${EVIDENCE_DIR}/${POST_BUILD_INTEGRITY_FILE_NAME}"
  reject_field_newlines "outcome" "${OUTCOME:-}" || return 1
  reject_field_newlines "failure_stage" "${FAILURE_STAGE:-none}" || return 1
  reject_field_newlines "artifact_path" "${ARTIFACT_PATH:-}" || return 1
  reject_field_newlines "run_id" "${RUN_ID:-}" || return 1

  if [[ "${SOURCE_HEAD_UNCHANGED}" == "yes" && "${CARGO_LOCK_UNCHANGED}" == "yes" ]]; then
    source_or_lock_changed="no"
  else
    source_or_lock_changed="yes"
  fi
  SOURCE_OR_LOCK_CHANGED="${source_or_lock_changed}"
  apply_host_post_build_status_policy

  # RC6-R3: authoritative_outcome from parsed container when valid; else OUTCOME.
  if [[ "${CONTAINER_RESULT_VALID}" == "YES" && -n "${PARSED_CONTAINER_OUTCOME}" ]]; then
    authoritative_outcome="${PARSED_CONTAINER_OUTCOME}"
  else
    authoritative_outcome="${OUTCOME}"
  fi
  reject_field_newlines "authoritative_outcome" "${authoritative_outcome}" || return 1

  if ! {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "status=${POST_BUILD_STATUS}"
    echo "outcome=${OUTCOME}"
    echo "authoritative_outcome=${authoritative_outcome}"
    echo "source_head_before=${SRC_HEAD}"
    echo "source_head_after=${SRC_HEAD_AFTER}"
    echo "source_head_unchanged=${SOURCE_HEAD_UNCHANGED}"
    echo "source_clean_before=${SOURCE_CLEAN_BEFORE}"
    echo "source_clean_after=${SOURCE_CLEAN_AFTER}"
    echo "cargo_lock_sha256_before=${CARGO_LOCK_BEFORE}"
    echo "cargo_lock_sha256_after=${CARGO_LOCK_AFTER}"
    echo "cargo_lock_unchanged=${CARGO_LOCK_UNCHANGED}"
    echo "cargo_lock_post_matches_expected=${CARGO_LOCK_POST_MATCHES_EXPECTED}"
    echo "source_or_lock_changed=${source_or_lock_changed}"
    echo "artifact_path=${ARTIFACT_PATH}"
    echo "artifact_exists=${ARTIFACT_EXISTS}"
    echo "docker_exit_code=${DOCKER_EXIT}"
    echo "failure_stage=${FAILURE_STAGE}"
    echo "evidence_inventory_complete=${EVIDENCE_INVENTORY_COMPLETE}"
    echo "full_integrity_gate_all_four_yes=${FULL_INTEGRITY_GATE_ALL_FOUR_YES}"
    echo "full_integrity_gate_note=${FULL_INTEGRITY_GATE_NOTE}"
    echo "post_build_integrity_ok=${POST_BUILD_INTEGRITY_OK}"
  } | write_evidence_file_atomic "${dest}"; then
    echo "write_host_post_build_integrity_record: write failed for ${dest}" >&2
    return 1
  fi
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  return 0
}

# RC6-R3: write WEAVER_FORGE_FINAL_BINDING.txt atomically once after a successful
# preliminary EVIDENCE_MANIFEST.sha256 write. Not written on R2 incomplete-marker paths.
write_weaver_forge_final_binding() {
  local dest manifest_path artifact_file
  local final_manifest_sha256 authoritative_outcome
  local artifact_sha256 artifact_byte_size artifact_applicable
  local raw_sha raw_size

  if [[ -z "${EVIDENCE_DIR:-}" || ! -d "${EVIDENCE_DIR}" ]]; then
    echo "write_weaver_forge_final_binding: evidence directory unavailable" >&2
    return 1
  fi
  manifest_path="${EVIDENCE_DIR}/EVIDENCE_MANIFEST.sha256"
  if [[ ! -f "${manifest_path}" ]]; then
    echo "write_weaver_forge_final_binding: EVIDENCE_MANIFEST.sha256 missing" >&2
    return 1
  fi
  if [[ -z "${WF_TAG_OBJECT_ID:-}" || "${WF_TAG_OBJECT_ID}" == "UNKNOWN" || ! "${WF_TAG_OBJECT_ID}" =~ ^[0-9a-f]{40}$ ]]; then
    echo "write_weaver_forge_final_binding: WF_TAG_OBJECT_ID missing or invalid" >&2
    return 1
  fi

  dest="${EVIDENCE_DIR}/${FINAL_BINDING_FILE_NAME}"
  if [[ -e "${dest}" ]]; then
    echo "write_weaver_forge_final_binding: refusing to overwrite existing ${FINAL_BINDING_FILE_NAME}" >&2
    return 1
  fi

  final_manifest_sha256="$(sha256_of "${manifest_path}")"
  if [[ -z "${final_manifest_sha256}" || ! "${final_manifest_sha256}" =~ ^[0-9a-f]{64}$ ]]; then
    echo "write_weaver_forge_final_binding: could not hash EVIDENCE_MANIFEST.sha256" >&2
    return 1
  fi

  if [[ "${CONTAINER_RESULT_VALID}" == "YES" && -n "${PARSED_CONTAINER_OUTCOME}" ]]; then
    authoritative_outcome="${PARSED_CONTAINER_OUTCOME}"
  else
    authoritative_outcome="${OUTCOME}"
  fi

  artifact_sha256="NOT_APPLICABLE"
  artifact_byte_size="NOT_APPLICABLE"
  artifact_file="${EVIDENCE_DIR}/ARTIFACT_IDENTITY.txt"
  if [[ -f "${artifact_file}" ]]; then
    artifact_applicable="$(read_kv_strict "${artifact_file}" "applicable")"
    if [[ "${artifact_applicable}" == "yes" ]]; then
      raw_sha="$(read_kv_strict "${artifact_file}" "artifact_sha256")"
      raw_size="$(read_kv_strict "${artifact_file}" "artifact_size_bytes")"
      if [[ -n "${raw_sha}" ]]; then
        artifact_sha256="${raw_sha}"
      fi
      if [[ -n "${raw_size}" ]]; then
        artifact_byte_size="${raw_size}"
      fi
    fi
  fi

  reject_field_newlines "run_id" "${RUN_ID}" || return 1
  reject_field_newlines "authoritative_outcome" "${authoritative_outcome}" || return 1
  reject_field_newlines "artifact_sha256" "${artifact_sha256}" || return 1
  reject_field_newlines "artifact_byte_size" "${artifact_byte_size}" || return 1

  if ! {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "package_version=${PACKAGE_VERSION}"
    echo "canonical_tag=${EFFECTIVE_WEAVER_FORGE_TAG}"
    echo "tag_object_id=${WF_TAG_OBJECT_ID}"
    echo "peeled_commit=${WEAVER_FORGE_RESOLVED_COMMIT}"
    echo "grok_build_source_commit=${EFFECTIVE_GROK_BUILD_COMMIT}"
    echo "authoritative_outcome=${authoritative_outcome}"
    echo "artifact_sha256=${artifact_sha256}"
    echo "artifact_byte_size=${artifact_byte_size}"
    echo "final_manifest_sha256=${final_manifest_sha256}"
    echo "package_identity_ref=WEAVER_FORGE_PACKAGE_IDENTITY.txt"
    echo "build_exit_code_ref=BUILD_EXIT_CODE.txt"
    echo "host_outcome_ingestion_ref=HOST_OUTCOME_INGESTION.txt"
    echo "post_build_integrity_ref=POST_BUILD_INTEGRITY.txt"
    echo "source_identity_ref=SOURCE_IDENTITY.txt"
    echo "artifact_identity_ref=ARTIFACT_IDENTITY.txt"
    echo "evidence_manifest_ref=EVIDENCE_MANIFEST.sha256"
  } | write_evidence_file_atomic "${dest}"; then
    echo "write_weaver_forge_final_binding: atomic write failed for ${dest}" >&2
    return 1
  fi
  return 0
}

# Allow one HOST_OUTCOME_INGESTION refresh after final POST_BUILD so
# post_build_integrity_status matches the finalized POST_BUILD record.
sync_host_outcome_ingestion_post_build_status() {
  local ingestion_status="$1"
  HOST_OUTCOME_INGESTION_WRITTEN="NO"
  HOST_OUTCOME_INGESTION_FINGERPRINT=""
  write_host_outcome_ingestion_record "${ingestion_status}"
}

# ---------------------------------------------------------------------------
# Phase 3F-B: host-preliminary validator invocation + host-owned VALIDATOR_RESULT
# Location decision: ${WORK_ROOT}/tmp/host-validator/ (or HOST_VALIDATOR_DIR override
# for isolated tests). Outside EVIDENCE_DIR; never listed in EVIDENCE_MANIFEST.sha256.
# No separate schema template: field set is defined here, matching inline host-owned
# record conventions (HOST_OUTCOME_INGESTION / POST_BUILD), not HOST_RUN_METADATA.
# ---------------------------------------------------------------------------
resolve_host_validator_dir() {
  if [[ -n "${HOST_VALIDATOR_DIR:-}" ]]; then
    printf '%s' "${HOST_VALIDATOR_DIR}"
    return 0
  fi
  if [[ -n "${TMP_DIR:-}" ]]; then
    printf '%s' "${TMP_DIR}/${VALIDATOR_HOST_DIR_NAME}"
    return 0
  fi
  if [[ -n "${WORK_ROOT:-}" ]]; then
    printf '%s' "${WORK_ROOT}/tmp/${VALIDATOR_HOST_DIR_NAME}"
    return 0
  fi
  echo "resolve_host_validator_dir: WORK_ROOT/TMP_DIR/HOST_VALIDATOR_DIR unset" >&2
  return 1
}

resolve_validator_script() {
  if [[ -n "${VALIDATOR_SCRIPT:-}" ]]; then
    printf '%s' "${VALIDATOR_SCRIPT}"
    return 0
  fi
  printf '%s' "${SCRIPT_DIR}/validate_witness_evidence.py"
}

resolve_host_python() {
  if [[ -n "${HOST_PYTHON:-}" ]]; then
    printf '%s' "${HOST_PYTHON}"
    return 0
  fi
  if command -v python3 >/dev/null 2>&1; then
    command -v python3
    return 0
  fi
  if command -v python >/dev/null 2>&1; then
    command -v python
    return 0
  fi
  return 1
}

# Atomic write for host-owned files outside EVIDENCE_DIR (same rename pattern).
write_host_file_atomic() {
  local dest="$1"
  local dir base tmp
  if [[ -z "${dest}" ]]; then
    echo "write_host_file_atomic: empty destination" >&2
    return 1
  fi
  dir="$(dirname -- "${dest}")"
  base="$(basename -- "${dest}")"
  if [[ ! -d "${dir}" ]]; then
    echo "write_host_file_atomic: directory missing: ${dir}" >&2
    return 1
  fi
  tmp="${dir}/.tmp.${base}.$$.${RANDOM}"
  if ! cat > "${tmp}"; then
    rm -f -- "${tmp}" 2>/dev/null || true
    echo "write_host_file_atomic: write failed for ${dest}" >&2
    return 1
  fi
  if ! mv -f -- "${tmp}" "${dest}"; then
    rm -f -- "${tmp}" 2>/dev/null || true
    echo "write_host_file_atomic: rename failed for ${dest}" >&2
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# RC6-R2: Host-owned PACKAGE_INCOMPLETE.txt (outside EVIDENCE_DIR).
# Path: ${WORK_ROOT}/tmp/host-incomplete/${RUN_ID}/PACKAGE_INCOMPLETE.txt
# Runtime-only Host control record (not schema-register bound; not Witness evidence).
# Container / Witness / validator must never write or modify this marker.
# ---------------------------------------------------------------------------
resolve_host_incomplete_marker_path() {
  local dir
  if [[ -z "${WORK_ROOT:-}" || -z "${RUN_ID:-}" ]]; then
    echo "resolve_host_incomplete_marker_path: WORK_ROOT/RUN_ID unset" >&2
    return 1
  fi
  # Exact fixed path only: ${WORK_ROOT}/tmp/host-incomplete/${RUN_ID}/PACKAGE_INCOMPLETE.txt
  # No environment variable may override this namespace.
  dir="${WORK_ROOT}/tmp/${HOST_INCOMPLETE_DIR_NAME}/${RUN_ID}"
  printf '%s' "${dir}/${PACKAGE_INCOMPLETE_FILE_NAME}"
}

_is_allowed_incomplete_reason() {
  case "$1" in
    signal_interrupted|exit_before_terminal_finalization|finalizer_write_failure|missing_build_exit_code|empty_build_exit_code|malformed_build_exit_code|contradictory_build_exit_code|unexpected_host_post_docker_failure|incomplete_terminal_evidence)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

_is_allowed_incomplete_signal_name() {
  case "$1" in
    INT|TERM|HUP|NONE)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

_normalize_incomplete_exit_code_field() {
  local raw="$1"
  if [[ -z "${raw}" || "${raw}" == "NOT_STARTED" || "${raw}" == "NOT_APPLICABLE" || "${raw}" == "UNKNOWN" ]]; then
    printf 'UNKNOWN'
    return 0
  fi
  if [[ "${raw}" =~ ^-?[0-9]+$ ]]; then
    printf '%s' "${raw}"
    return 0
  fi
  printf 'UNKNOWN'
}

map_incomplete_package_reason_from_container_result_error() {
  case "${CONTAINER_RESULT_ERROR}" in
    build_exit_code_file_missing)
      printf '%s' 'missing_build_exit_code'
      ;;
    build_exit_code_file_empty)
      printf '%s' 'empty_build_exit_code'
      ;;
    contradiction_*)
      printf '%s' 'contradictory_build_exit_code'
      ;;
    malformed_key_line|crlf_injection|outcome_field_missing|outcome_field_duplicated|duplicate_tuple_key_*|unsupported_outcome*|terminal_sentinel_rejected_*|missing_cargo_started|missing_cargo_exit_code|missing_artifact_present|missing_artifact_identity_complete|missing_static_inspection_complete|missing_infrastructure_failure_stage|unsupported_artifact_present_*)
      printf '%s' 'malformed_build_exit_code'
      ;;
    docker_run_launch_failure_exit_125)
      printf '%s' 'unexpected_host_post_docker_failure'
      ;;
    *)
      printf '%s' 'incomplete_terminal_evidence'
      ;;
  esac
}

_package_incomplete_marker_body() {
  local reason="$1"
  local signal_name="$2"
  local failure_stage="$3"
  local container_exit_code="$4"
  local docker_exit_code="$5"
  local authoritative_outcome_available="$6"
  local evidence_dir_value="$7"
  local host_ts
  host_ts="$(utc_now)"
  printf '%s\n' "record_schema_version=${PACKAGE_INCOMPLETE_SCHEMA_VERSION}"
  printf '%s\n' "record_owner=host"
  printf '%s\n' "run_id=${RUN_ID}"
  printf '%s\n' "evidence_dir=${evidence_dir_value}"
  printf '%s\n' "package_state=${PACKAGE_INCOMPLETE_PACKAGE_STATE}"
  printf '%s\n' "rerun_required=yes"
  printf '%s\n' "reason=${reason}"
  printf '%s\n' "failure_stage=${failure_stage}"
  printf '%s\n' "signal_name=${signal_name}"
  printf '%s\n' "host_timestamp_utc=${host_ts}"
  printf '%s\n' "container_exit_code=${container_exit_code}"
  printf '%s\n' "docker_exit_code=${docker_exit_code}"
  printf '%s\n' "authoritative_outcome_available=${authoritative_outcome_available}"
}

_read_incomplete_marker_key() {
  local file="$1" key="$2"
  read_kv_strict "${file}" "${key}"
}

_incomplete_marker_semantically_identical() {
  local existing="$1"
  local reason="$2"
  local signal_name="$3"
  local failure_stage="$4"
  local container_exit_code="$5"
  local docker_exit_code="$6"
  local authoritative_outcome_available="$7"
  local evidence_dir_value="$8"
  local v
  v="$(_read_incomplete_marker_key "${existing}" "record_schema_version")"
  [[ "${v}" == "${PACKAGE_INCOMPLETE_SCHEMA_VERSION}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "record_owner")"
  [[ "${v}" == "host" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "run_id")"
  [[ "${v}" == "${RUN_ID}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "evidence_dir")"
  [[ "${v}" == "${evidence_dir_value}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "package_state")"
  [[ "${v}" == "${PACKAGE_INCOMPLETE_PACKAGE_STATE}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "rerun_required")"
  [[ "${v}" == "yes" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "reason")"
  [[ "${v}" == "${reason}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "failure_stage")"
  [[ "${v}" == "${failure_stage}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "signal_name")"
  [[ "${v}" == "${signal_name}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "container_exit_code")"
  [[ "${v}" == "${container_exit_code}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "docker_exit_code")"
  [[ "${v}" == "${docker_exit_code}" ]] || return 1
  v="$(_read_incomplete_marker_key "${existing}" "authoritative_outcome_available")"
  [[ "${v}" == "${authoritative_outcome_available}" ]] || return 1
  # host_timestamp_utc may differ on same-state rewrite; treat other fixed fields as the identity.
  return 0
}

_incomplete_marker_has_conflict() {
  local existing="$1"
  local reason="$2"
  local evidence_dir_value="$3"
  local v
  v="$(_read_incomplete_marker_key "${existing}" "evidence_dir")"
  if [[ -n "${v}" && "${v}" != "${evidence_dir_value}" ]]; then
    echo "write_host_package_incomplete_marker: conflicting evidence_dir existing=${v} proposed=${evidence_dir_value}" >&2
    return 0
  fi
  v="$(_read_incomplete_marker_key "${existing}" "package_state")"
  if [[ -n "${v}" && "${v}" != "${PACKAGE_INCOMPLETE_PACKAGE_STATE}" ]]; then
    echo "write_host_package_incomplete_marker: conflicting package_state existing=${v}" >&2
    return 0
  fi
  v="$(_read_incomplete_marker_key "${existing}" "reason")"
  if [[ -n "${v}" && "${v}" != "${reason}" ]]; then
    echo "write_host_package_incomplete_marker: conflicting reason existing=${v} proposed=${reason}" >&2
    return 0
  fi
  v="$(_read_incomplete_marker_key "${existing}" "run_id")"
  if [[ -n "${v}" && "${v}" != "${RUN_ID}" ]]; then
    echo "write_host_package_incomplete_marker: conflicting run_id existing=${v} proposed=${RUN_ID}" >&2
    return 0
  fi
  v="$(_read_incomplete_marker_key "${existing}" "record_owner")"
  if [[ -n "${v}" && "${v}" != "host" ]]; then
    echo "write_host_package_incomplete_marker: conflicting record_owner existing=${v}" >&2
    return 0
  fi
  v="$(_read_incomplete_marker_key "${existing}" "rerun_required")"
  if [[ -n "${v}" && "${v}" != "yes" ]]; then
    echo "write_host_package_incomplete_marker: conflicting rerun_required existing=${v}" >&2
    return 0
  fi
  return 1
}

# Write Host-owned PACKAGE_INCOMPLETE.txt atomically. Never mutates EVIDENCE_DIR.
# Args:
#   1: reason (fixed vocabulary)
#   2: signal_name (INT|TERM|HUP|NONE); default HOST_SIGNAL_NAME or NONE
#   3: failure_stage; default FAILURE_STAGE or CURRENT_STAGE or UNKNOWN
write_host_package_incomplete_marker() {
  local reason="${1:-}"
  local signal_name="${2:-${HOST_SIGNAL_NAME:-NONE}}"
  local failure_stage="${3:-}"
  local dest dir
  local evidence_dir_value
  local container_exit_code docker_exit_code
  local authoritative_outcome_available
  local build_exit_path
  local raw_container_exit=""

  if [[ -z "${reason}" ]]; then
    echo "write_host_package_incomplete_marker: reason required" >&2
    return 1
  fi
  if ! _is_allowed_incomplete_reason "${reason}"; then
    echo "write_host_package_incomplete_marker: invalid reason=${reason}" >&2
    return 1
  fi
  if ! _is_allowed_incomplete_signal_name "${signal_name}"; then
    echo "write_host_package_incomplete_marker: invalid signal_name=${signal_name}" >&2
    return 1
  fi
  if [[ -z "${RUN_ID:-}" ]]; then
    echo "write_host_package_incomplete_marker: RUN_ID unset" >&2
    return 1
  fi
  if [[ ! "${RUN_ID}" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "write_host_package_incomplete_marker: RUN_ID not a safe token" >&2
    return 1
  fi
  if [[ -z "${EVIDENCE_DIR:-}" ]]; then
    echo "write_host_package_incomplete_marker: EVIDENCE_DIR unset" >&2
    return 1
  fi
  evidence_dir_value="${EVIDENCE_DIR}"
  reject_field_newlines "evidence_dir" "${evidence_dir_value}" || return 1
  reject_field_newlines "run_id" "${RUN_ID}" || return 1

  if [[ -z "${failure_stage}" ]]; then
    if [[ -n "${FAILURE_STAGE:-}" && "${FAILURE_STAGE}" != "none" ]]; then
      failure_stage="${FAILURE_STAGE}"
    elif [[ -n "${CURRENT_STAGE:-}" ]]; then
      failure_stage="${CURRENT_STAGE}"
    else
      failure_stage="UNKNOWN"
    fi
  fi
  if [[ -z "${failure_stage}" ]]; then
    failure_stage="UNKNOWN"
  fi
  reject_field_newlines "failure_stage" "${failure_stage}" || return 1

  build_exit_path="${EVIDENCE_DIR}/BUILD_EXIT_CODE.txt"
  if [[ -f "${build_exit_path}" ]]; then
    raw_container_exit="$(read_kv_strict "${build_exit_path}" "exit_code")"
    if [[ -z "${raw_container_exit}" ]]; then
      raw_container_exit="$(read_kv_strict "${build_exit_path}" "cargo_exit_code")"
    fi
  fi
  container_exit_code="$(_normalize_incomplete_exit_code_field "${raw_container_exit}")"
  docker_exit_code="$(_normalize_incomplete_exit_code_field "${DOCKER_EXIT:-}")"

  if [[ "${CONTAINER_RESULT_VALID}" == "YES" ]]; then
    authoritative_outcome_available="yes"
  else
    authoritative_outcome_available="no"
  fi

  if ! dest="$(resolve_host_incomplete_marker_path)"; then
    return 1
  fi
  dir="$(dirname -- "${dest}")"
  mkdir -p -- "${dir}" || {
    echo "write_host_package_incomplete_marker: mkdir failed for ${dir}" >&2
    return 1
  }

  if [[ -f "${dest}" ]]; then
    if _incomplete_marker_semantically_identical \
      "${dest}" "${reason}" "${signal_name}" "${failure_stage}" \
      "${container_exit_code}" "${docker_exit_code}" \
      "${authoritative_outcome_available}" "${evidence_dir_value}"; then
      HOST_INCOMPLETE_MARKER_PATH="${dest}"
      return 0
    fi
    if _incomplete_marker_has_conflict "${dest}" "${reason}" "${evidence_dir_value}"; then
      return 1
    fi
    # Any remaining non-identical content is a semantic conflict (fail closed).
    echo "write_host_package_incomplete_marker: existing marker conflicts with proposed incomplete state" >&2
    return 1
  fi

  if ! _package_incomplete_marker_body \
    "${reason}" "${signal_name}" "${failure_stage}" \
    "${container_exit_code}" "${docker_exit_code}" \
    "${authoritative_outcome_available}" "${evidence_dir_value}" \
    | write_host_file_atomic "${dest}"; then
    echo "write_host_package_incomplete_marker: atomic write failed for ${dest}" >&2
    return 1
  fi
  HOST_INCOMPLETE_MARKER_PATH="${dest}"
  return 0
}

# Remove/invalidate stale validator result and capture files before each invocation.
invalidate_host_validator_artifacts() {
  local dir
  if ! dir="$(resolve_host_validator_dir)"; then
    return 1
  fi
  local py
  py="$(resolve_host_python)" || return 1
  VALIDATOR_REQUEST_ID="$("${py}" -E -s -B -c 'import secrets; print(secrets.token_hex(16))')" || return 1
  [[ "${VALIDATOR_REQUEST_ID}" =~ ^[0-9a-f]{32}$ ]] || return 1
  dir="${dir}/${VALIDATOR_REQUEST_ID}"
  # Allocation is outside evidence, rejects reparse ancestors and is exclusive.
  "${py}" -E -s -B "${SCRIPT_DIR}/host_validator_invocation.py" \
    --parent-pid 0 --allocate --workspace "${dir}" --evidence "${EVIDENCE_DIR}" || return 1
  HOST_VALIDATOR_DIR="${dir}"
  HOST_BOUND_OBSERVATION="no"
  VALIDATOR_RESULT_PATH="${dir}/${VALIDATOR_RESULT_FILE_NAME}"
  VALIDATOR_STDOUT_PATH="${dir}/${VALIDATOR_STDOUT_FILE_NAME}"
  VALIDATOR_STDERR_PATH="${dir}/${VALIDATOR_STDERR_FILE_NAME}"
  VALIDATOR_STDOUT_SHA256=""
  VALIDATOR_STDERR_SHA256=""
  VALIDATOR_PROCESS_EXIT_CODE=""
  VALIDATOR_STRUCTURAL_STATUS="ABSENT"
  VALIDATOR_STRUCTURAL_PASS="no"
  VALIDATOR_FAILURE_STAGE="NOT_REACHED"
  VALIDATOR_ERROR_REASON="none"
  VALIDATOR_INVOCATION_STARTED_UTC=""
  VALIDATOR_INVOCATION_FINISHED_UTC=""
  VALIDATOR_MANIFEST_SHA256=""
  VALIDATOR_COMMAND=""
  HOST_VALIDATOR_GATE_OK="no"
  return 0
}

# Exact PASS parse rule (Phase 3F-B):
# - Accept only definitive final structural result lines whose text begins with
#   exactly "STRUCTURAL VALIDATION: PASS" (covers both plain PASS and the
#   committed host-preliminary PASS note suffix).
# - Reject any line beginning with "STRUCTURAL VALIDATION: FAIL".
# - Require exactly one PASS line and zero FAIL lines in the current-run stdout.
# - Do not accept arbitrary text containing the word PASS.
parse_validator_structural_stdout() {
  local stdout_file="$1"
  local line pass_count=0 fail_count=0
  VALIDATOR_STRUCTURAL_STATUS="ABSENT"
  VALIDATOR_STRUCTURAL_PASS="no"
  if [[ ! -f "${stdout_file}" ]]; then
    VALIDATOR_STRUCTURAL_STATUS="ABSENT"
    VALIDATOR_ERROR_REASON="stdout_capture_missing"
    return 1
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    if [[ "${line}" == "${VALIDATOR_STRUCTURAL_FAIL_PREFIX}"* ]]; then
      fail_count=$((fail_count + 1))
    elif [[ "${line}" == "${VALIDATOR_STRUCTURAL_PASS_PREFIX}"* ]]; then
      pass_count=$((pass_count + 1))
    fi
  done < "${stdout_file}"
  if [[ "${fail_count}" -gt 0 && "${pass_count}" -gt 0 ]]; then
    VALIDATOR_STRUCTURAL_STATUS="CONTRADICTORY"
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_ERROR_REASON="contradictory_pass_fail"
    return 1
  fi
  if [[ "${fail_count}" -gt 0 ]]; then
    VALIDATOR_STRUCTURAL_STATUS="FAIL"
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_ERROR_REASON="structural_fail"
    return 1
  fi
  if [[ "${pass_count}" -eq 0 ]]; then
    VALIDATOR_STRUCTURAL_STATUS="ABSENT"
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_ERROR_REASON="structural_pass_missing"
    return 1
  fi
  if [[ "${pass_count}" -ne 1 ]]; then
    VALIDATOR_STRUCTURAL_STATUS="CONTRADICTORY"
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_ERROR_REASON="multiple_structural_pass"
    return 1
  fi
  VALIDATOR_STRUCTURAL_STATUS="PASS"
  VALIDATOR_STRUCTURAL_PASS="yes"
  return 0
}

_host_validator_result_body() {
  printf '%s\n' "schema_version=${VALIDATOR_RESULT_SCHEMA_VERSION}"
  printf '%s\n' "record_owner=host"
  printf '%s\n' "run_id=${RUN_ID:-}"
  printf '%s\n' "validator_command=${VALIDATOR_COMMAND:-}"
  printf '%s\n' "validator_script_path=${VALIDATOR_SCRIPT:-}"
  printf '%s\n' "evidence_dir=${EVIDENCE_DIR:-}"
  printf '%s\n' "preliminary_manifest_path=${EVIDENCE_DIR:-}/EVIDENCE_MANIFEST.sha256"
  printf '%s\n' "preliminary_manifest_sha256=${VALIDATOR_MANIFEST_SHA256:-}"
  printf '%s\n' "validator_process_exit_code=${VALIDATOR_PROCESS_EXIT_CODE:-}"
  printf '%s\n' "structural_status=${VALIDATOR_STRUCTURAL_STATUS:-ABSENT}"
  printf '%s\n' "structural_pass=${VALIDATOR_STRUCTURAL_PASS:-no}"
  printf '%s\n' "explicit_outcome_observed=${OUTCOME:-}"
  printf '%s\n' "machine_verdict_ceiling=${VERDICT_CEILING:-}"
  printf '%s\n' "stdout_capture_path=${VALIDATOR_STDOUT_PATH:-}"
  printf '%s\n' "stdout_capture_sha256=${VALIDATOR_STDOUT_SHA256:-}"
  printf '%s\n' "stderr_capture_path=${VALIDATOR_STDERR_PATH:-}"
  printf '%s\n' "stderr_capture_sha256=${VALIDATOR_STDERR_SHA256:-}"
  printf '%s\n' "invocation_started_utc=${VALIDATOR_INVOCATION_STARTED_UTC:-}"
  printf '%s\n' "invocation_finished_utc=${VALIDATOR_INVOCATION_FINISHED_UTC:-}"
  printf '%s\n' "failure_stage=${VALIDATOR_FAILURE_STAGE:-NOT_REACHED}"
  printf '%s\n' "error_reason=${VALIDATOR_ERROR_REASON:-none}"
}

write_host_validator_result_record() {
  local dest="${VALIDATOR_RESULT_PATH}"
  if [[ -z "${dest}" ]]; then
    if ! dest="$(resolve_host_validator_dir)/${VALIDATOR_RESULT_FILE_NAME}"; then
      return 1
    fi
    VALIDATOR_RESULT_PATH="${dest}"
  fi
  mkdir -p "$(dirname -- "${dest}")" || return 1
  if ! _host_validator_result_body | write_host_file_atomic "${dest}"; then
    echo "write_host_validator_result_record: atomic write failed for ${dest}" >&2
    return 1
  fi
  return 0
}

# Verify fresh VALIDATOR_RESULT matches current run bindings (stale/spoof resistance).
verify_host_validator_result_bindings() {
  local result_path="${VALIDATOR_RESULT_PATH}"
  local v_run v_manifest v_script v_evidence v_cmd v_stdout_hash v_stderr_hash
  if [[ -z "${result_path}" || ! -f "${result_path}" ]]; then
    VALIDATOR_ERROR_REASON="validator_result_missing"
    return 1
  fi
  if [[ ! -f "${VALIDATOR_STDOUT_PATH:-}" || ! -f "${VALIDATOR_STDERR_PATH:-}" ]]; then
    VALIDATOR_ERROR_REASON="capture_missing_after_invocation"
    return 1
  fi
  v_run="$(read_kv_strict "${result_path}" "run_id")"
  v_manifest="$(read_kv_strict "${result_path}" "preliminary_manifest_sha256")"
  v_script="$(read_kv_strict "${result_path}" "validator_script_path")"
  v_evidence="$(read_kv_strict "${result_path}" "evidence_dir")"
  v_cmd="$(read_kv_strict "${result_path}" "validator_command")"
  v_stdout_hash="$(read_kv_strict "${result_path}" "stdout_capture_sha256")"
  v_stderr_hash="$(read_kv_strict "${result_path}" "stderr_capture_sha256")"
  if [[ "${v_run}" != "${RUN_ID}" ]]; then
    VALIDATOR_ERROR_REASON="run_id_mismatch"
    return 1
  fi
  if [[ "${v_manifest}" != "${VALIDATOR_MANIFEST_SHA256}" ]]; then
    VALIDATOR_ERROR_REASON="manifest_hash_mismatch"
    return 1
  fi
  if [[ "${v_script}" != "${VALIDATOR_SCRIPT}" ]]; then
    VALIDATOR_ERROR_REASON="validator_identity_mismatch"
    return 1
  fi
  if [[ "${v_evidence}" != "${EVIDENCE_DIR}" ]]; then
    VALIDATOR_ERROR_REASON="evidence_dir_mismatch"
    return 1
  fi
  if [[ "${v_cmd}" != "${VALIDATOR_COMMAND}" ]]; then
    VALIDATOR_ERROR_REASON="validator_command_mismatch"
    return 1
  fi
  if [[ "${v_stdout_hash}" != "${VALIDATOR_STDOUT_SHA256}" || -z "${v_stdout_hash}" ]]; then
    VALIDATOR_ERROR_REASON="stdout_hash_mismatch"
    return 1
  fi
  if [[ "${v_stderr_hash}" != "${VALIDATOR_STDERR_SHA256}" || -z "${v_stderr_hash}" ]]; then
    VALIDATOR_ERROR_REASON="stderr_hash_mismatch"
    return 1
  fi
  if [[ "$(sha256_of "${VALIDATOR_STDOUT_PATH}")" != "${VALIDATOR_STDOUT_SHA256}" ]]; then
    VALIDATOR_ERROR_REASON="stdout_capture_altered"
    return 1
  fi
  if [[ "$(sha256_of "${VALIDATOR_STDERR_PATH}")" != "${VALIDATOR_STDERR_SHA256}" ]]; then
    VALIDATOR_ERROR_REASON="stderr_capture_altered"
    return 1
  fi
  if ! cmp -s "${result_path}" <(_host_validator_result_body); then
    VALIDATOR_ERROR_REASON="validator_result_fields_mismatch"
    return 1
  fi
  return 0
}

# Invoke repository validator in host-preliminary mode after final binding.
# Always attempts to write VALIDATOR_RESULT (errexit cannot bypass recording).
# Does not modify EVIDENCE_DIR after invocation. Never called from failure finalizers.
invoke_host_preliminary_validator() {
  local py script manifest_path
  HOST_VALIDATOR_GATE_OK="no"
  HOST_BOUND_OBSERVATION="no"
  VALIDATOR_STRUCTURAL_PASS="no"
  VALIDATOR_STRUCTURAL_STATUS="ABSENT"
  VALIDATOR_PROCESS_EXIT_CODE="not_started"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  if [[ "${HOST_MAIN_ACTIVE}" == "YES" && -n "${HOST_PYTHON:-}" ]]; then
    VALIDATOR_ERROR_REASON="untrusted_override"
    return 1
  fi

  if ! invalidate_host_validator_artifacts; then
    VALIDATOR_FAILURE_STAGE="validator_workspace"
    VALIDATOR_ERROR_REASON="validator_workspace_unavailable"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    # Never overwrite a previous invocation's record after allocation failure.
    return 1
  fi

  if ! script="$(resolve_validator_script)"; then
    VALIDATOR_FAILURE_STAGE="validator_script"
    VALIDATOR_ERROR_REASON="validator_script_unresolved"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    write_host_validator_result_record || true
    return 1
  fi
  VALIDATOR_SCRIPT="${script}"

  if [[ ! -f "${VALIDATOR_SCRIPT}" ]]; then
    VALIDATOR_FAILURE_STAGE="validator_script"
    VALIDATOR_ERROR_REASON="validator_script_missing"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    VALIDATOR_COMMAND="missing:${VALIDATOR_SCRIPT} --host-preliminary ${EVIDENCE_DIR}"
    write_host_validator_result_record || true
    return 1
  fi

  if [[ -z "${EVIDENCE_DIR:-}" || ! -d "${EVIDENCE_DIR}" ]]; then
    VALIDATOR_FAILURE_STAGE="evidence_dir"
    VALIDATOR_ERROR_REASON="evidence_dir_missing"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    write_host_validator_result_record || true
    return 1
  fi

  manifest_path="${EVIDENCE_DIR}/EVIDENCE_MANIFEST.sha256"
  if [[ ! -f "${manifest_path}" ]]; then
    VALIDATOR_FAILURE_STAGE="preliminary_manifest"
    VALIDATOR_ERROR_REASON="preliminary_manifest_missing"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    write_host_validator_result_record || true
    return 1
  fi
  VALIDATOR_MANIFEST_SHA256="$(sha256_of "${manifest_path}")"

  if ! py="$(resolve_host_python)"; then
    VALIDATOR_FAILURE_STAGE="python_interpreter"
    VALIDATOR_ERROR_REASON="python_missing"
    VALIDATOR_PROCESS_EXIT_CODE="not_started"
    VALIDATOR_COMMAND="python3 ${VALIDATOR_SCRIPT} --host-preliminary ${EVIDENCE_DIR}"
    write_host_validator_result_record || true
    return 1
  fi

  VALIDATOR_COMMAND=""  # filled from the actual Win32 command line, never frame data
  VALIDATOR_FAILURE_STAGE="validator_invocation"
  VALIDATOR_INVOCATION_STARTED_UTC="$(utc_now)"

  # Conditional wait captures nonzero without changing the caller's errexit.
  local native_pid creation adapter_rc control extra_args=()
  control="${HOST_VALIDATOR_DIR}/CONTROL.txt"
  if [[ "${HOST_MAIN_ACTIVE}" == "YES" ]]; then
    if [[ "${VALIDATOR_SCRIPT}" != "${SCRIPT_DIR}/validate_witness_evidence.py" || -n "${HOST_PYTHON:-}" ]]; then
      VALIDATOR_ERROR_REASON="untrusted_override"
      return 1
    fi
  elif [[ "${HOST_VALIDATOR_TEST_MODE:-NO}" == "YES" ]]; then
    extra_args=(--test-script "${VALIDATOR_SCRIPT}")
  fi
  read -r native_pid < "/proc/$$/winpid" || return 1
  creation="$("${py}" -E -s -B "${SCRIPT_DIR}/host_validator_invocation.py" --parent-pid "${native_pid}" --parent-token)" || return 1
  [[ "${creation}" =~ ^[0-9]+$ ]] || return 1
  HOST_NATIVE_PARENT_PID="${native_pid}"
  HOST_NATIVE_PARENT_CREATION="${creation}"
  "${py}" -E -s -B "${SCRIPT_DIR}/host_validator_invocation.py" \
    --parent-pid "${native_pid}" --parent-creation "${creation}" \
    --evidence "${EVIDENCE_DIR}" --run "${RUN_ID}" --request "${VALIDATOR_REQUEST_ID}" \
    --workspace "${HOST_VALIDATOR_DIR}" "${extra_args[@]}" >"${control}" &
  HOST_ADAPTER_PID=$!
  local adapter_bound=915
  if [[ "${HOST_MAIN_ACTIVE:-NO}" != "YES" && "${HOST_VALIDATOR_TEST_MODE:-NO}" == "YES" \
        && "${HOST_ADAPTER_BOUND_SECONDS:-}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    adapter_bound="${HOST_ADAPTER_BOUND_SECONDS}"
  fi
  adapter_rc=124
  if host_bound_wait "${HOST_ADAPTER_PID}" "${adapter_bound}"; then
    adapter_rc="${HOST_BOUND_WAIT_STATUS}"
  else
    echo 'ERROR: validator adapter exceeded the outer monotonic bound' >&2
    if ! host_bounded_stop; then
      echo 'ERROR: cancellation/reap unconfirmed; no success' >&2
      host_kill_owned_pid "${HOST_ADAPTER_PID}"
    fi
    adapter_rc=124
  fi
  HOST_ADAPTER_PID=""
  VALIDATOR_INVOCATION_FINISHED_UTC="$(utc_now)"
  VALIDATOR_PROCESS_EXIT_CODE=""
  if [[ -f "${control}" ]]; then
    if [[ "$(wc -l < "${control}")" -eq 1 ]]; then
      IFS='|' read -r VALIDATOR_PROCESS_EXIT_CODE VALIDATOR_STRUCTURAL_STATUS VALIDATOR_STDOUT_SHA256 VALIDATOR_STDERR_SHA256 VALIDATOR_ERROR_REASON VALIDATOR_COMMAND < "${control}"
    fi
  fi
  if [[ "${adapter_rc}" -eq 0 && "${VALIDATOR_PROCESS_EXIT_CODE}" == "0" && "${VALIDATOR_STRUCTURAL_STATUS}" == "PASS" && "${VALIDATOR_ERROR_REASON}" == "none" && -n "${VALIDATOR_COMMAND}" ]]; then
    HOST_BOUND_OBSERVATION="yes"
    VALIDATOR_STRUCTURAL_PASS="yes"
  else
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_FAILURE_STAGE="managed_invocation"
    [[ "${VALIDATOR_ERROR_REASON}" != "none" ]] || VALIDATOR_ERROR_REASON="structural_fail"
    write_host_validator_result_record || true
    return 1
  fi
  if [[ ! -f "${VALIDATOR_STDOUT_PATH}" ]]; then
    VALIDATOR_ERROR_REASON="stdout_capture_missing"
    VALIDATOR_STRUCTURAL_STATUS="ABSENT"
    VALIDATOR_STRUCTURAL_PASS="no"
    write_host_validator_result_record || true
    return 1
  fi
  if [[ ! -f "${VALIDATOR_STDERR_PATH}" ]]; then
    VALIDATOR_ERROR_REASON="stderr_capture_missing"
    VALIDATOR_STRUCTURAL_STATUS="ABSENT"
    VALIDATOR_STRUCTURAL_PASS="no"
    write_host_validator_result_record || true
    return 1
  fi

  if [[ ! "${VALIDATOR_STDOUT_SHA256}" =~ ^[0-9a-f]{64}$ || ! "${VALIDATOR_STDERR_SHA256}" =~ ^[0-9a-f]{64}$ || "$(sha256_of "${VALIDATOR_STDOUT_PATH}")" != "${VALIDATOR_STDOUT_SHA256}" || "$(sha256_of "${VALIDATOR_STDERR_PATH}")" != "${VALIDATOR_STDERR_SHA256}" ]]; then
    HOST_BOUND_OBSERVATION="no"
    VALIDATOR_ERROR_REASON="capture_hash_mismatch"
    return 1
  fi

  # No live human-readable parser fallback: adapter used the pure strict consumer.
  [[ "${HOST_BOUND_OBSERVATION}" == "yes" ]] || return 1

  if [[ "${VALIDATOR_PROCESS_EXIT_CODE}" != "0" ]]; then
    VALIDATOR_STRUCTURAL_PASS="no"
    VALIDATOR_ERROR_REASON="validator_process_nonzero"
    VALIDATOR_FAILURE_STAGE="validator_process_exit"
    write_host_validator_result_record || true
    return 1
  fi

  VALIDATOR_ERROR_REASON="none"
  VALIDATOR_FAILURE_STAGE="none"
  if ! write_host_validator_result_record; then
    VALIDATOR_ERROR_REASON="validator_result_write_failed"
    VALIDATOR_FAILURE_STAGE="validator_result_write"
    return 1
  fi

  if ! verify_host_validator_result_bindings; then
    VALIDATOR_FAILURE_STAGE="validator_result_verify"
    write_host_validator_result_record || true
    return 1
  fi

  # Structural PASS recorded; eligibility remains NO. Gate OK decided by evaluate_*.
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  return 0
}

# Pi-adjudicated host exit 0 rule. Sets HOST_VALIDATOR_GATE_OK=yes only when all
# required conditions hold. preliminary_success_eligible remains NO always here.
evaluate_host_automated_structural_gate() {
  [[ "${HOST_BOUND_OBSERVATION:-no}" == "yes" ]] || { HOST_VALIDATOR_GATE_OK="no"; return 1; }
  local host_status container_valid container_outcome post_status post_ok
  HOST_VALIDATOR_GATE_OK="no"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"

  if [[ "${DOCKER_EXIT}" != "0" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-docker_exit_nonzero}"
    return 1
  fi
  if [[ "${CONTAINER_RESULT_VALID}" != "YES" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-container_result_valid_not_yes}"
    return 1
  fi

  host_status="$(read_kv_strict "${EVIDENCE_DIR}/HOST_OUTCOME_INGESTION.txt" "status")"
  container_valid="$(read_kv_strict "${EVIDENCE_DIR}/HOST_OUTCOME_INGESTION.txt" "container_result_valid")"
  container_outcome="$(read_kv_strict "${EVIDENCE_DIR}/HOST_OUTCOME_INGESTION.txt" "container_outcome")"
  if [[ "${host_status}" != "OK" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-host_outcome_status_not_ok}"
    return 1
  fi
  if [[ "${container_valid}" != "YES" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-host_outcome_container_result_valid_not_yes}"
    return 1
  fi
  if [[ "${container_outcome}" != "CARGO_SUCCEEDED_ARTIFACT_PRESENT" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-explicit_outcome_not_success_artifact_present}"
    return 1
  fi
  if [[ "${OUTCOME}" != "CARGO_SUCCEEDED_ARTIFACT_PRESENT" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-shell_outcome_not_success_artifact_present}"
    return 1
  fi
  if [[ "${HOST_INFRASTRUCTURE_STATUS}" != "OK" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-host_infrastructure_status_not_ok}"
    return 1
  fi
  if [[ "${HOST_SOURCE_INTEGRITY_STATUS}" != "OK" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-host_source_integrity_status_not_ok}"
    return 1
  fi
  if [[ "${HOST_POST_BUILD_INTEGRITY_STATUS}" != "OK" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-host_post_build_integrity_status_not_ok}"
    return 1
  fi

  post_status="$(read_kv_strict "${EVIDENCE_DIR}/POST_BUILD_INTEGRITY.txt" "status")"
  post_ok="$(read_kv_strict "${EVIDENCE_DIR}/POST_BUILD_INTEGRITY.txt" "post_build_integrity_ok")"
  if [[ "${post_status}" != "OK" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-post_build_status_not_ok}"
    return 1
  fi
  if [[ "${post_ok}" != "yes" || "${POST_BUILD_INTEGRITY_OK}" != "yes" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-post_build_integrity_ok_not_yes}"
    return 1
  fi

  if [[ "${VALIDATOR_PROCESS_EXIT_CODE}" != "0" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-validator_process_nonzero}"
    return 1
  fi
  if [[ "${VALIDATOR_STRUCTURAL_PASS}" != "yes" || "${VALIDATOR_STRUCTURAL_STATUS}" != "PASS" ]]; then
    VALIDATOR_ERROR_REASON="${VALIDATOR_ERROR_REASON:-structural_pass_not_yes}"
    return 1
  fi
  if ! verify_host_validator_result_bindings; then
    return 1
  fi
  if [[ "$(read_kv_strict "${VALIDATOR_RESULT_PATH}" "structural_pass")" != "yes" ]]; then
    VALIDATOR_ERROR_REASON="validator_result_structural_pass_not_yes"
    return 1
  fi
  if [[ "$(read_kv_strict "${EVIDENCE_DIR}/HOST_OUTCOME_INGESTION.txt" "preliminary_success_eligible")" != "NO" ]]; then
    VALIDATOR_ERROR_REASON="preliminary_success_eligible_not_no"
    return 1
  fi

  HOST_VALIDATOR_GATE_OK="yes"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"
  return 0
}

# Host-owned Docker exit evidence writer (safe to call from sourced tests).
write_host_docker_exit_code() {
  local dest="${EVIDENCE_DIR}/DOCKER_EXIT_CODE.txt"
  reject_field_newlines "outcome" "${OUTCOME:-}" || return 1
  reject_field_newlines "failure_stage" "${FAILURE_STAGE:-none}" || return 1
  {
    echo "evidence_schema_version=1"
    echo "docker_started_utc=${DOCKER_STARTED_UTC:-NOT_STARTED}"
    echo "docker_finished_utc=${DOCKER_FINISHED_UTC:-NOT_STARTED}"
    echo "docker_exit_code=${DOCKER_EXIT:-NOT_STARTED}"
    echo "container_platform=linux/amd64"
    echo "network_mode=bridge"
    echo "product_executed=NO"
    echo "ldd_used=NO"
    echo "outcome=${OUTCOME}"
    echo "failure_stage=${FAILURE_STAGE}"
    echo "outcome_source=container_BUILD_EXIT_CODE.txt_authoritative"
  } | write_evidence_file_atomic "${dest}"
}

# Centralized post-Docker host-side failure finalizer (Phase 3D).
# Preserves all valid container-owned files. Never rewrites BUILD_EXIT_CODE.txt.
# Always writes HOST_OUTCOME_INGESTION.txt. Returns nonzero. No validator.
# Args:
#   1: failure stage
#   2: exit code
#   3: message
#   4: host_infrastructure_status (OK|FAILED)
#   5: host_source_integrity_status (OK|FAILED)
#   6: post_build_integrity_status (OK|FAILED)
#   7: evidence_completeness_status (COMPLETE|INCOMPLETE|FAILED)
#   8: abort_after (YES|NO) — YES calls abort(); NO returns the exit code
finalize_post_docker_host_failure() {
  local stage="$1"
  local exit_code="$2"
  local message="$3"
  local infra_status="${4:-FAILED}"
  local source_status="${5:-OK}"
  local post_status="${6:-FAILED}"
  local completeness="${7:-FAILED}"
  local abort_after="${8:-YES}"
  local ingestion_status="FAILED"
  local build_exit_before=""
  local build_exit_path=""

  if [[ "${HOST_FINALIZING_IN_PROGRESS}" == "YES" ]]; then
    echo "finalize_post_docker_host_failure: recursion prevented" >&2
    return 1
  fi
  HOST_FINALIZING_IN_PROGRESS="YES"
  trap - ERR

  FAILURE_STAGE="${stage}"
  HOST_INFRASTRUCTURE_STATUS="${infra_status}"
  HOST_SOURCE_INTEGRITY_STATUS="${source_status}"
  HOST_POST_BUILD_INTEGRITY_STATUS="${post_status}"
  HOST_EVIDENCE_COMPLETENESS_STATUS="${completeness}"
  POST_BUILD_INTEGRITY_OK="no"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"

  build_exit_path="${EVIDENCE_DIR}/BUILD_EXIT_CODE.txt"
  if [[ -f "${build_exit_path}" ]]; then
    build_exit_before="$(cat -- "${build_exit_path}" 2>/dev/null || true)"
  fi

  # Prefer already-parsed state; re-parse only when not yet attempted.
  if [[ "${CONTAINER_RESULT_ERROR}" == "none" && "${CONTAINER_RESULT_VALID}" != "YES" && "${CONTAINER_RESULT_PRESENCE}" == "MISSING" ]]; then
    parse_container_result_tuple || true
  fi

  if [[ "${CONTAINER_RESULT_VALID}" == "YES" ]]; then
    ingestion_status="OK"
    OUTCOME="${PARSED_CONTAINER_OUTCOME}"
    CARGO_STARTED="${PARSED_CARGO_STARTED}"
  else
    ingestion_status="FAILED"
    # Do not invent a container terminal outcome; keep shell OUTCOME only as host note.
    if [[ -n "${PARSED_CONTAINER_OUTCOME}" ]] && is_allowed_outcome "${PARSED_CONTAINER_OUTCOME}"; then
      OUTCOME="${PARSED_CONTAINER_OUTCOME}"
    fi
  fi

  # Phase 3E: host-owned POST_BUILD must be a complete truthful FAILED record on
  # every post-Docker host finalization path (supersedes Phase 3D byte-preservation
  # of POST_BUILD). Never mutates container-owned BUILD_EXIT_CODE.txt.
  prepare_failed_host_post_build_defaults
  if ! write_host_post_build_integrity_record; then
    echo "ERROR: host-owned POST_BUILD_INTEGRITY.txt could not be written; fail-closed" >&2
    write_host_package_incomplete_marker "finalizer_write_failure" \
      "${HOST_SIGNAL_NAME:-NONE}" "${stage}" || \
      echo "ERROR: PACKAGE_INCOMPLETE marker write also failed" >&2
    HOST_TERMINAL_HANDLED="YES"
    HOST_FINALIZING_IN_PROGRESS="NO"
    if [[ "${abort_after}" == "YES" ]]; then
      abort "${exit_code}" "Host POST_BUILD integrity record write failed during post-Docker finalization (${message})"
    fi
    return "${exit_code}"
  fi

  if ! write_host_outcome_ingestion_record "${ingestion_status}"; then
    echo "ERROR: host-owned HOST_OUTCOME_INGESTION.txt could not be written; fail-closed" >&2
    write_host_package_incomplete_marker "finalizer_write_failure" \
      "${HOST_SIGNAL_NAME:-NONE}" "${stage}" || \
      echo "ERROR: PACKAGE_INCOMPLETE marker write also failed" >&2
    HOST_TERMINAL_HANDLED="YES"
    HOST_FINALIZING_IN_PROGRESS="NO"
    if [[ "${abort_after}" == "YES" ]]; then
      abort "${exit_code}" "Host outcome ingestion record write failed during post-Docker finalization (${message})"
    fi
    return "${exit_code}"
  fi

  write_host_docker_exit_code || true

  # Container-owned BUILD_TIMING.txt is not created or rewritten here.
  # Never create or rewrite BUILD_EXIT_CODE.txt here.
  if [[ -f "${build_exit_path}" ]]; then
    local build_exit_after
    build_exit_after="$(cat -- "${build_exit_path}" 2>/dev/null || true)"
    if [[ "${build_exit_after}" != "${build_exit_before}" ]]; then
      echo "FATAL: finalize_post_docker_host_failure mutated container-owned BUILD_EXIT_CODE.txt" >&2
      write_host_package_incomplete_marker "incomplete_terminal_evidence" \
        "${HOST_SIGNAL_NAME:-NONE}" "${stage}" || true
      HOST_TERMINAL_HANDLED="YES"
      HOST_FINALIZING_IN_PROGRESS="NO"
      if [[ "${abort_after}" == "YES" ]]; then
        abort "${exit_code}" "Host finalizer mutated container BUILD_EXIT_CODE.txt"
      fi
      return "${exit_code}"
    fi
  fi

  if [[ -n "${EVIDENCE_DIR}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "finalize_post_docker_host_failure" \
      "finalized_stage=${stage};host_infrastructure_status=${HOST_INFRASTRUCTURE_STATUS};host_source_integrity_status=${HOST_SOURCE_INTEGRITY_STATUS};preliminary_success_eligible=NO;container_result_valid=${CONTAINER_RESULT_VALID};container_result_error=${CONTAINER_RESULT_ERROR}" \
      || true
  fi

  # RC6-R2: Host-owned incomplete marker (outside EVIDENCE_DIR). Fail-closed on write.
  local incomplete_reason="${INCOMPLETE_MARKER_REASON:-}"
  if [[ -z "${incomplete_reason}" ]]; then
    if [[ "${HOST_SIGNAL_NAME:-NONE}" != "NONE" ]]; then
      incomplete_reason="signal_interrupted"
    else
      incomplete_reason="$(map_incomplete_package_reason_from_container_result_error)"
    fi
  fi
  if ! write_host_package_incomplete_marker "${incomplete_reason}" \
    "${HOST_SIGNAL_NAME:-NONE}" "${stage}"; then
    echo "ERROR: PACKAGE_INCOMPLETE marker write failed; fail-closed" >&2
    HOST_TERMINAL_HANDLED="YES"
    HOST_FINALIZING_IN_PROGRESS="NO"
    if [[ "${abort_after}" == "YES" ]]; then
      abort "${exit_code}" "Host incomplete-package marker write failed (${message})"
    fi
    return "${exit_code}"
  fi

  HOST_TERMINAL_HANDLED="YES"
  HOST_FINALIZING_IN_PROGRESS="NO"
  echo "ERROR: post-Docker host failure at stage=${stage}: ${message}" >&2
  if [[ "${abort_after}" == "YES" ]]; then
    abort "${exit_code}" "${message}"
  fi
  return "${exit_code}"
}

# ---------------------------------------------------------------------------
# Phase 2A host preflight helpers (RC4B-004 / RC4B-005 / RC4B-008).
# Defined before main so unit tests may source this file (BASH_SOURCE != $0)
# without executing the pipeline.
# ---------------------------------------------------------------------------

# Strong random suffix for run IDs (not second-resolution timestamps alone).
random_run_suffix() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 8
    return 0
  fi
  if [[ -r /dev/urandom ]]; then
    # 16 hex chars from urandom; portable when openssl is absent.
    od -An -N8 -tx1 /dev/urandom | tr -d ' \n'
    return 0
  fi
  # Last-resort unique-ish token; still combined with mkdir atomicity below.
  printf '%s%05d' "$(date -u +%H%M%S)" "${RANDOM:-0}"
}

# Atomically create a fresh EVIDENCE_DIR. Parent may use mkdir -p; the final
# selected run directory MUST be created with plain mkdir (no -p) so a
# preexisting directory is never merged, reused, or overwritten (RC4B-008).
allocate_atomic_evidence_dir() {
  local evidence_parent="${WORK_ROOT}/evidence"
  local max_attempts=32
  local attempt=0
  local suffix=""
  local candidate_id=""
  local candidate_dir=""

  mkdir -p "${evidence_parent}"

  while [[ "${attempt}" -lt "${max_attempts}" ]]; do
    attempt=$((attempt + 1))
    UTC_DATE="$(date -u +%Y%m%d)"
    suffix="$(random_run_suffix)"
    candidate_id="${WITNESS_ID}-${UTC_DATE}-${suffix}"
    candidate_dir="${evidence_parent}/${candidate_id}"
    # Plain mkdir: fails if candidate_dir already exists (including as a file).
    if mkdir "${candidate_dir}" 2>/dev/null; then
      RUN_ID="${candidate_id}"
      EVIDENCE_DIR="${candidate_dir}"
      return 0
    fi
  done

  echo "FATAL[stage=${CURRENT_STAGE}]: could not allocate a fresh atomic EVIDENCE_DIR under ${evidence_parent} after ${max_attempts} attempts; refusing to merge or reuse any preexisting evidence directory" >&2
  exit 2
}

# Require raw annotated-tag object type before checkout acceptance and before
# any Docker CLI invocation (RC4B-005). Accepted value is exactly "tag".
# Also captures annotated tag object ID (RC6-R3) when type is tag.
assert_raw_annotated_package_tag_type() {
  local tag_ref="refs/tags/${EFFECTIVE_WEAVER_FORGE_TAG}"
  local observed=""
  observed="$(git -C "${WF_DIR}" cat-file -t "${tag_ref}" 2>/dev/null || true)"
  WF_TAG_RAW_OBJECT_TYPE="${observed}"
  WF_TAG_REF="${tag_ref}"

  if [[ -n "${EVIDENCE_DIR}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "annotated_tag_raw_object_check" \
      "tag_ref=${tag_ref};observed=${WF_TAG_RAW_OBJECT_TYPE:-<empty>};required=tag"
  fi

  if [[ "${observed}" != "tag" ]]; then
    WF_TAG_OBJECT_ID="NOT_REACHED"
    {
      echo "evidence_schema_version=1"
      echo "status=FAILED"
      echo "reason=package_tag_raw_object_type_not_annotated_tag"
      echo "witness_id=${WITNESS_ID}"
      echo "run_id=${RUN_ID}"
      echo "package_version=${PACKAGE_VERSION}"
      echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL}"
      echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
      echo "weaver_forge_tag_ref=${tag_ref}"
      echo "weaver_forge_tag_raw_object_type_required=tag"
      echo "weaver_forge_tag_raw_object_type_observed=${observed:-<empty>}"
      echo "weaver_forge_tag_object_id=${WF_TAG_OBJECT_ID}"
      echo "weaver_forge_tag_peeled_commit=NOT_REACHED"
      echo "weaver_forge_commit_resolved=NOT_REACHED"
      echo "package_clone_head=NOT_REACHED"
      echo "package_clone_detached=no"
      echo "package_clone_clean_status=no"
      echo "tag_head_match=no"
      echo "package_commit_authority=annotated_tag_resolution"
      echo "grok_build_source_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
      echo "canonical_run=no"
      echo "noncanonical_disclosure=raw_tag_object_type_not_annotated_tag"
    } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
    finalize_pre_docker_infrastructure_failure "weaver_forge_tag_raw_object_type" 3 \
      "Weaver Forge tag ${EFFECTIVE_WEAVER_FORGE_TAG} raw object type must be 'tag' (annotated); observed='${observed:-<empty>}'"
  fi

  # RC6-R3: annotated tag object ID (not the peeled commit). Fail closed if
  # missing / UNKNOWN / not full 40-char lowercase hex.
  WF_TAG_OBJECT_ID="$(git -C "${WF_DIR}" rev-parse "${tag_ref}" 2>/dev/null || true)"
  if [[ -z "${WF_TAG_OBJECT_ID}" || "${WF_TAG_OBJECT_ID}" == "UNKNOWN" || ! "${WF_TAG_OBJECT_ID}" =~ ^[0-9a-f]{40}$ ]]; then
    WF_TAG_OBJECT_ID="${WF_TAG_OBJECT_ID:-UNKNOWN}"
    {
      echo "evidence_schema_version=1"
      echo "status=FAILED"
      echo "reason=package_tag_object_id_invalid"
      echo "witness_id=${WITNESS_ID}"
      echo "run_id=${RUN_ID}"
      echo "package_version=${PACKAGE_VERSION}"
      echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL}"
      echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
      echo "weaver_forge_tag_ref=${tag_ref}"
      echo "weaver_forge_tag_raw_object_type_required=tag"
      echo "weaver_forge_tag_raw_object_type_observed=${observed}"
      echo "weaver_forge_tag_object_id=${WF_TAG_OBJECT_ID}"
      echo "weaver_forge_tag_peeled_commit=NOT_REACHED"
      echo "weaver_forge_commit_resolved=NOT_REACHED"
      echo "package_clone_head=NOT_REACHED"
      echo "package_clone_detached=no"
      echo "package_clone_clean_status=no"
      echo "tag_head_match=no"
      echo "package_commit_authority=annotated_tag_resolution"
      echo "grok_build_source_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
      echo "canonical_run=no"
      echo "noncanonical_disclosure=tag_object_id_not_40_char_hex"
    } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
    finalize_pre_docker_infrastructure_failure "weaver_forge_tag_object_id" 3 \
      "Weaver Forge tag ${EFFECTIVE_WEAVER_FORGE_TAG} object ID must be 40-char lowercase hex; observed='${WF_TAG_OBJECT_ID}'"
  fi
}

# Close the identity gate only after the required pre-Docker identity checks.
close_identity_gate() {
  IDENTITY_GATE_CLOSED="yes"
  if [[ -n "${EVIDENCE_DIR}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "identity_gate_closed" \
      "identity_gate_closed=yes;requires_before_any_docker_cli=yes"
  fi
}

# ---------------------------------------------------------------------------
# Phase 2B source-mount isolation (RC4B-010 / RC4B-009 mount-plan subset).
# Structured mount plan + fail-closed validation before docker run.
# ---------------------------------------------------------------------------

# Canonicalize an existing path (resolve symlinks/junctions where supported).
# Prints the canonical path on success; returns nonzero on failure.
# Never falls back to an unresolved textual path when resolution fails.
canonicalize_existing_path() {
  local p="$1"
  if [[ -z "${p}" ]]; then
    return 1
  fi
  if [[ ! -e "${p}" && ! -L "${p}" ]]; then
    return 1
  fi
  # Broken symlink: present as a link but not resolvable — fail closed.
  if [[ -L "${p}" && ! -e "${p}" ]]; then
    return 1
  fi
  if command -v realpath >/dev/null 2>&1; then
    realpath -- "${p}" 2>/dev/null && return 0
    # Resolution failed; do not fall back to unresolved text.
    return 1
  fi
  if [[ -d "${p}" ]]; then
    (cd "${p}" && pwd -P) 2>/dev/null && return 0
    return 1
  fi
  if [[ -e "${p}" ]]; then
    local parent base parent_real
    parent="$(dirname -- "${p}")"
    base="$(basename -- "${p}")"
    parent_real="$(cd "${parent}" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s\n' "${parent_real}" "${base}"
    return 0
  fi
  return 1
}

# Normalize a container absolute path for component-safe comparison.
normalize_container_path() {
  local p="$1"
  # Collapse duplicate slashes; strip trailing slash except for root.
  p="$(printf '%s' "${p}" | sed -e 's://*:/:g')"
  if [[ "${p}" != "/" ]]; then
    p="${p%/}"
  fi
  printf '%s' "${p}"
}

# True iff child is strictly inside parent (component-safe; not textual prefix).
path_is_strictly_inside() {
  local child="$1" parent="$2"
  if [[ "${parent}" == "/" ]]; then
    [[ "${child}" != "/" && "${child}" == /* ]]
    return $?
  fi
  [[ "${child}" == "${parent}/"* ]]
}

# True iff ancestor is a strict ancestor of descendant.
path_is_strict_ancestor_of() {
  local ancestor="$1" descendant="$2"
  if [[ "${ancestor}" == "/" ]]; then
    [[ "${descendant}" != "/" ]]
    return $?
  fi
  [[ "${descendant}" == "${ancestor}/"* ]]
}

# MOUNT_PLAN entries: "ro<US>src<US>dst" or "rw<US>src<US>dst" (US = ASCII unit separator).
readonly _MOUNT_US=$'\x1f'
declare -a MOUNT_PLAN=()
declare -a DOCKER_MOUNT_ARGV=()

clear_mount_plan() {
  MOUNT_PLAN=()
  DOCKER_MOUNT_ARGV=()
}

append_mount_plan() {
  local mode="$1" src="$2" dst="$3"
  if [[ "${mode}" != "ro" && "${mode}" != "rw" ]]; then
    echo "FATAL[mount-plan]: mode must be ro or rw (got '${mode}')" >&2
    return 1
  fi
  if [[ -z "${src}" || -z "${dst}" ]]; then
    echo "FATAL[mount-plan]: src and dst must be non-empty" >&2
    return 1
  fi
  if [[ "${dst}" != /* ]]; then
    echo "FATAL[mount-plan]: container dst must be absolute (got '${dst}')" >&2
    return 1
  fi
  MOUNT_PLAN+=("${mode}${_MOUNT_US}${src}${_MOUNT_US}${dst}")
}

# Construct the production bind-mount plan (no broad WORK_ROOT -> /work).
build_canonical_mount_plan() {
  clear_mount_plan
  # Read-only source exactly once.
  append_mount_plan "ro" "${SRC_DIR}" "/src"
  # Smallest necessary package content: the container runner file only.
  append_mount_plan "ro" "${HOST_CONTAINER_SCRIPT}" "/witness/container_narrow_build.sh"
  # Explicit narrow writable children (none contain either checkout).
  append_mount_plan "rw" "${CARGO_TARGET_DIR}" "/work/cargo-target"
  append_mount_plan "rw" "${BOOTSTRAP_CARGO_TARGET_DIR}" "/work/bootstrap-cargo-target"
  append_mount_plan "rw" "${CARGO_HOME_DIR}" "/work/cargo-home"
  append_mount_plan "rw" "${HOME_DIR}" "/work/home"
  append_mount_plan "rw" "${DOTSLASH_CACHE_DIR}" "/work/dotslash-cache"
  append_mount_plan "rw" "${BOOTSTRAP_DIR}" "/work/bootstrap"
  append_mount_plan "rw" "${TMP_DIR}" "/work/tmp"
  append_mount_plan "rw" "${EVIDENCE_DIR}" "/evidence"
}

# Reject comma/CR/LF in a Docker --mount field before argv construction.
# Spaces are allowed (remain one argv element via Bash arrays). No escaping.
validate_docker_mount_field() {
  local field_name="$1"
  local value="$2"
  if [[ "${value}" == *","* ]]; then
    echo "FATAL[mount-plan]: Docker --mount ${field_name} must not contain comma" >&2
    return 1
  fi
  if [[ "${value}" == *$'\n'* || "${value}" == *$'\r'* ]]; then
    echo "FATAL[mount-plan]: Docker --mount ${field_name} must not contain CR or LF" >&2
    return 1
  fi
  return 0
}

_mount_plan_fail() {
  local stage="$1"
  local message="$2"
  if [[ -n "${EVIDENCE_DIR:-}" && -d "${EVIDENCE_DIR:-}" ]]; then
    finalize_pre_docker_infrastructure_failure "${stage}" 7 "${message}"
  fi
  return 1
}

# Convert MOUNT_PLAN into a Bash argv array of --mount entries (one arg each).
# Call only after validate_mount_plan succeeds. Re-checks field syntax fail-closed.
build_docker_mount_argv() {
  DOCKER_MOUNT_ARGV=()
  local entry mode src dst
  local us="${_MOUNT_US}"
  for entry in "${MOUNT_PLAN[@]}"; do
    mode="${entry%%"${us}"*}"
    src="${entry#*"${us}"}"
    dst="${src#*"${us}"}"
    src="${src%%"${us}"*}"
    validate_docker_mount_field "mode" "${mode}" || return 1
    validate_docker_mount_field "src" "${src}" || return 1
    validate_docker_mount_field "dst" "${dst}" || return 1
    if [[ "${mode}" == "ro" ]]; then
      DOCKER_MOUNT_ARGV+=(--mount "type=bind,src=${src},dst=${dst},readonly")
    else
      DOCKER_MOUNT_ARGV+=(--mount "type=bind,src=${src},dst=${dst}")
    fi
  done
}

# Fail-closed mount-plan validator (RC4B-010). Does not invoke Docker.
# Order (explicit, fail-closed):
#   1. mount record structurally present
#   2. source/destination/mode field syntax (comma/CR/LF rejected; spaces allowed)
#   3. required source exists (distinct from canonicalization failure)
#   4. source canonicalization succeeds (no unresolved textual fallback)
#   5. checkout overlap relationships validated
#   6. destination overlap validated
#   7. duplicate destination and ro/rw conflicts validated
# (8–9: structured Docker argv + docker invoke happen only after this returns 0)
# On failure: writes infrastructure-failure evidence via finalize_pre_docker_infrastructure_failure
# when EVIDENCE_DIR is available; otherwise returns nonzero for harnesses.
# Does not create missing mount source directories.
validate_mount_plan() {
  local gb_canon="" wf_canon="" wr_canon=""
  local entry mode src dst src_canon dst_norm
  local us="${_MOUNT_US}"
  local -A seen_dst=()
  local -A src_modes=()
  local prior_mode=""

  # 1. mount record structurally present
  if [[ "${#MOUNT_PLAN[@]}" -eq 0 ]]; then
    echo "FATAL[mount-plan]: mount plan is empty" >&2
    _mount_plan_fail "mount_plan_empty" "Mount-plan validation failed: empty plan"
    return 1
  fi

  # Reference paths for overlap checks (must canonicalize; no textual fallback).
  if ! gb_canon="$(canonicalize_existing_path "${SRC_DIR}")"; then
    echo "FATAL[mount-plan]: cannot canonicalize GROK_BUILD_DIR/SRC_DIR='${SRC_DIR}'" >&2
    _mount_plan_fail "mount_plan_canonicalize_src" \
      "Mount-plan validation failed: cannot canonicalize SRC_DIR=${SRC_DIR}"
    return 1
  fi
  if ! wf_canon="$(canonicalize_existing_path "${WF_DIR}")"; then
    echo "FATAL[mount-plan]: cannot canonicalize WF_DIR='${WF_DIR}'" >&2
    _mount_plan_fail "mount_plan_canonicalize_wf" \
      "Mount-plan validation failed: cannot canonicalize WF_DIR=${WF_DIR}"
    return 1
  fi
  if ! wr_canon="$(canonicalize_existing_path "${WORK_ROOT}")"; then
    echo "FATAL[mount-plan]: cannot canonicalize WORK_ROOT='${WORK_ROOT}'" >&2
    _mount_plan_fail "mount_plan_canonicalize_work_root" \
      "Mount-plan validation failed: cannot canonicalize WORK_ROOT=${WORK_ROOT}"
    return 1
  fi

  for entry in "${MOUNT_PLAN[@]}"; do
    mode="${entry%%"${us}"*}"
    src="${entry#*"${us}"}"
    dst="${src#*"${us}"}"
    src="${src%%"${us}"*}"

    # 2. field syntax valid (comma / CR / LF rejected; ordinary spaces allowed)
    if ! validate_docker_mount_field "mode" "${mode}"; then
      _mount_plan_fail "mount_plan_field_syntax_mode" \
        "Mount-plan validation failed: invalid mode field syntax"
      return 1
    fi
    if ! validate_docker_mount_field "src" "${src}"; then
      _mount_plan_fail "mount_plan_field_syntax_src" \
        "Mount-plan validation failed: invalid src field syntax"
      return 1
    fi
    if ! validate_docker_mount_field "dst" "${dst}"; then
      _mount_plan_fail "mount_plan_field_syntax_dst" \
        "Mount-plan validation failed: invalid dst field syntax"
      return 1
    fi
    if [[ "${mode}" != "ro" && "${mode}" != "rw" ]]; then
      echo "FATAL[mount-plan]: mode must be ro or rw (got '${mode}')" >&2
      _mount_plan_fail "mount_plan_invalid_mode" \
        "Mount-plan validation failed: mode must be ro or rw"
      return 1
    fi
    if [[ -z "${src}" || -z "${dst}" ]]; then
      echo "FATAL[mount-plan]: src and dst must be non-empty" >&2
      _mount_plan_fail "mount_plan_empty_field" \
        "Mount-plan validation failed: empty src or dst"
      return 1
    fi
    if [[ "${dst}" != /* ]]; then
      echo "FATAL[mount-plan]: container dst must be absolute (got '${dst}')" >&2
      _mount_plan_fail "mount_plan_dst_not_absolute" \
        "Mount-plan validation failed: dst not absolute"
      return 1
    fi
    dst_norm="$(normalize_container_path "${dst}")"

    # 3. required source exists (distinct from later canonicalization failure)
    if [[ ! -e "${src}" && ! -L "${src}" ]]; then
      echo "FATAL[mount-plan]: required mount source does not exist: ${src}" >&2
      _mount_plan_fail "mount_plan_source_missing" \
        "Mount-plan validation failed: source missing ${src}"
      return 1
    fi

    # 4. source canonicalization succeeds (never fall back to unresolved text)
    if ! src_canon="$(canonicalize_existing_path "${src}")"; then
      echo "FATAL[mount-plan]: cannot canonicalize mount source '${src}'" >&2
      _mount_plan_fail "mount_plan_canonicalize_mount_source" \
        "Mount-plan validation failed: cannot canonicalize mount source ${src}"
      return 1
    fi

    # 5–6. checkout overlap + destination overlap (writable sources/targets)
    # Prefer alias/overlap diagnostics over generic duplicate/mode-conflict.
    if [[ "${mode}" == "rw" ]]; then
      if [[ "${src_canon}" == "${wr_canon}" ]]; then
        echo "FATAL[mount-plan]: WORK_ROOT itself must not be mounted writable" >&2
        _mount_plan_fail "mount_plan_work_root_writable" \
          "Mount-plan validation failed: WORK_ROOT mounted writable"
        return 1
      fi
      if [[ "${src_canon}" == "${gb_canon}" ]] \
        || path_is_strictly_inside "${src_canon}" "${gb_canon}" \
        || path_is_strict_ancestor_of "${src_canon}" "${gb_canon}"; then
        echo "FATAL[mount-plan]: writable host source aliases GROK_BUILD_DIR ('${src_canon}' vs '${gb_canon}')" >&2
        _mount_plan_fail "mount_plan_writable_aliases_grok_build" \
          "Mount-plan validation failed: writable source aliases GROK_BUILD_DIR"
        return 1
      fi
      if [[ "${src_canon}" == "${wf_canon}" ]] \
        || path_is_strictly_inside "${src_canon}" "${wf_canon}" \
        || path_is_strict_ancestor_of "${src_canon}" "${wf_canon}"; then
        echo "FATAL[mount-plan]: writable host source aliases WF_DIR ('${src_canon}' vs '${wf_canon}')" >&2
        _mount_plan_fail "mount_plan_writable_aliases_wf" \
          "Mount-plan validation failed: writable source aliases WF_DIR"
        return 1
      fi
      if [[ "${dst_norm}" == "/src" ]] \
        || path_is_strictly_inside "${dst_norm}" "/src" \
        || path_is_strict_ancestor_of "${dst_norm}" "/src"; then
        echo "FATAL[mount-plan]: writable container target overlaps /src ('${dst_norm}')" >&2
        _mount_plan_fail "mount_plan_writable_target_overlaps_src" \
          "Mount-plan validation failed: writable target overlaps /src (${dst_norm})"
        return 1
      fi
    fi

    # 7. duplicate destination and ro/rw conflicts
    if [[ -n "${seen_dst[${dst_norm}]+x}" ]]; then
      echo "FATAL[mount-plan]: duplicate container target '${dst_norm}'" >&2
      _mount_plan_fail "mount_plan_duplicate_target" \
        "Mount-plan validation failed: duplicate container target ${dst_norm}"
      return 1
    fi
    seen_dst["${dst_norm}"]=1

    prior_mode="${src_modes[${src_canon}]:-}"
    if [[ -n "${prior_mode}" && "${prior_mode}" != "${mode}" ]]; then
      echo "FATAL[mount-plan]: host source '${src_canon}' mounted both '${prior_mode}' and '${mode}'" >&2
      _mount_plan_fail "mount_plan_source_mode_conflict" \
        "Mount-plan validation failed: source ${src_canon} mounted both ${prior_mode} and ${mode}"
      return 1
    fi
    src_modes["${src_canon}"]="${mode}"
  done

  if [[ -n "${EVIDENCE_DIR:-}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "mount_plan_validated" \
      "mount_plan_validated=yes;mount_plan_broad_work_root_mount=prohibited;mount_plan_entry_count=${#MOUNT_PLAN[@]}"
  fi
  return 0
}

# Record pre-Docker source identity snapshot used for post-container integrity.
record_pre_docker_source_integrity_snapshot() {
  PRE_DOCKER_SRC_HEAD="${SRC_HEAD}"
  PRE_DOCKER_SRC_CLEAN="yes"
  if [[ -n "${SRC_STATUS:-}" ]]; then
    PRE_DOCKER_SRC_CLEAN="no"
  fi
  if [[ -n "${EVIDENCE_DIR:-}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "pre_docker_source_integrity_snapshot" \
      "pre_docker_source_head=${PRE_DOCKER_SRC_HEAD};pre_docker_source_clean=${PRE_DOCKER_SRC_CLEAN}"
  fi
}

# After docker returns: HEAD/clean mismatch is an integrity failure (not PASS-capable).
# Phase 3D: never create or replace container-owned BUILD_EXIT_CODE.txt.
# Missing, empty, malformed, and valid container results are handled only by the
# centralized finalize_post_docker_host_failure (no host-fabricated container outcome).
enforce_post_docker_source_integrity_boundary() {
  local head_ok="$1" clean_ok="$2"
  if [[ "${head_ok}" == "yes" && "${clean_ok}" == "yes" ]]; then
    return 0
  fi
  FAILURE_STAGE="post_docker_source_integrity"
  POST_BUILD_INTEGRITY_OK="no"
  HOST_SOURCE_INTEGRITY_STATUS="FAILED"
  HOST_POST_BUILD_INTEGRITY_STATUS="FAILED"
  HOST_EVIDENCE_COMPLETENESS_STATUS="FAILED"
  PRELIMINARY_SUCCESS_ELIGIBLE="NO"

  if [[ -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "post_docker_source_integrity_failed" \
      "post_docker_source_head_unchanged=${head_ok};post_docker_source_clean_after=${clean_ok};host_source_integrity_status=FAILED;preliminary_success_eligible=NO"
  fi

  # Delegate missing/empty/malformed/valid result handling to the centralized
  # post-Docker host finalizer. Do not write BUILD_EXIT_CODE.txt here.
  HOST_OUTCOME_INGESTION_WRITTEN="NO"
  HOST_OUTCOME_INGESTION_FINGERPRINT=""
  # Force finalizer re-parse of current container evidence (if any).
  CONTAINER_RESULT_ERROR="none"
  CONTAINER_RESULT_VALID="NO"
  CONTAINER_RESULT_PRESENCE="MISSING"
  finalize_post_docker_host_failure \
    "post_docker_source_integrity" 9 \
    "Post-Docker source HEAD or clean-tree integrity failure" \
    "${HOST_INFRASTRUCTURE_STATUS:-OK}" "FAILED" "FAILED" "FAILED" "NO" || true
  return 0
}

# ---------------------------------------------------------------------------
# Single deterministic verdict-ceiling function (RC3B-024). This is the ONLY
# place VERDICT_CEILING is computed; nothing else in this script independently
# derives it. The canonical-identity field list below MUST equal the
# "canonical identity fields" enumerated in WITNESS_CLASSIFICATION.md's
# NONMATERIAL_DISCLOSED severity row (WEAVER_FORGE_URL included — RC3B-003:
# a Weaver Forge URL mismatch is a material FAIL, never merely PARTIAL).
# This is an advisory host-side ceiling for identity-override deviations
# only; WITNESS_CLASSIFICATION.md remains authoritative for the full
# precedence table (product execution, outcome, etc.) and the Witness must
# apply its stricter ceiling when the two disagree.
# ---------------------------------------------------------------------------
compute_verdict_ceiling() {
  local -a canonical_identity_fields=(
    WEAVER_FORGE_URL
    WEAVER_FORGE_TAG
    GROK_BUILD_URL
    GROK_BUILD_COMMIT
    RUST_IMAGE
    EXPECTED_CARGO_LOCK_SHA256
    BUILD_CMD
    EXPECTED_RUSTC_VERSION
    EXPECTED_DOTSLASH_VERSION
  )

  if [[ "${NONCANONICAL_RUN}" -ne 1 ]]; then
    VERDICT_CEILING="PASS"
    return 0
  fi

  # Noncanonical identity deviation: Witness proposed verdict PASS is PREVENTED
  # for this run. Proposed verdict is capped at ${VERDICT_CEILING} after the
  # material/partial classification below (Phase 4-S2: retained as host policy
  # commentary; not emitted as a Witness-persona DEVIATIONS field).
  VERDICT_CEILING="PARTIAL"
  local name field
  for name in "${CHANGED_IDENTITY_FIELD_NAMES[@]}"; do
    for field in "${canonical_identity_fields[@]}"; do
      if [[ "${name}" == "${field}" ]]; then
        VERDICT_CEILING="FAIL"
      fi
    done
  done
}

# ---------------------------------------------------------------------------
# Evidence finalizers. Pre-Docker failure records host-owned observations,
# an external incomplete marker, and a nonzero exit. It does not create,
# rewrite, or delete container-owned evidence. Post-Docker failure keeps
# existing container bytes and does not invent a container outcome (RC3B-008).
# Both finalizers then terminate the run via abort(); neither returns.
# ---------------------------------------------------------------------------

# Pre-Docker infrastructure failure (RC3B-007): used for every abort path that
# occurs strictly before `docker run` — Weaver Forge / Grok Build identity
# failures, Cargo.lock mismatch, non-empty host target, image pull failure,
# and image identity/digest/platform mismatch. Also reused by the ERR trap
# for any unexpected failure that happens before Docker has started.
finalize_pre_docker_infrastructure_failure() {
  local stage="$1"
  local exit_code="$2"
  local message="$3"

  CARGO_STARTED="NO"
  OUTCOME="INFRASTRUCTURE_FAILURE"
  FAILURE_STAGE="${stage}"

  # Pre-gate-sensitive mandatory files: ALWAYS rewrite on pre-Docker failure,
  # even when an earlier writer published status=OK (Phase 2A truthfulness).
  # Uses only schema-permitted failure/not-reached style fields.
  local pre_gate_sensitive=(
    ENVIRONMENT.txt
    WEAVER_FORGE_PACKAGE_IDENTITY.txt
    SOURCE_IDENTITY.txt
    SOURCE_ACQUISITION.txt
  )
  local f path is_pre_gate
  for f in "${pre_gate_sensitive[@]}"; do
    path="${EVIDENCE_DIR}/${f}"
    if [[ "${f}" == "WEAVER_FORGE_PACKAGE_IDENTITY.txt" ]]; then
      # RC6-R3: refuse mutation after successful base package identity closure.
      if [[ "${BASE_PACKAGE_IDENTITY_CLOSED}" == "yes" ]]; then
        continue
      fi
      {
        echo "evidence_schema_version=1"
        echo "status=FAILED"
        echo "witness_id=${WITNESS_ID:-NOT_REACHED}"
        echo "run_id=${RUN_ID:-NOT_REACHED}"
        echo "package_version=${PACKAGE_VERSION:-NOT_REACHED}"
        echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL:-NOT_REACHED}"
        echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG:-NOT_REACHED}"
        echo "weaver_forge_tag_ref=${WF_TAG_REF:-refs/tags/${EFFECTIVE_WEAVER_FORGE_TAG:-NOT_REACHED}}"
        echo "weaver_forge_tag_raw_object_type_required=tag"
        echo "weaver_forge_tag_raw_object_type_observed=${WF_TAG_RAW_OBJECT_TYPE:-NOT_REACHED}"
        echo "weaver_forge_tag_object_id=${WF_TAG_OBJECT_ID:-NOT_REACHED}"
        echo "weaver_forge_tag_peeled_commit=${WEAVER_FORGE_RESOLVED_COMMIT:-NOT_REACHED}"
        echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT:-NOT_REACHED}"
        echo "package_clone_head=${WF_HEAD:-NOT_REACHED}"
        echo "package_clone_detached=${WF_DETACHED:-no}"
        echo "package_clone_clean_status=${WF_CLEAN:-no}"
        echo "tag_head_match=${TAG_HEAD_MATCH:-no}"
        echo "package_commit_authority=annotated_tag_resolution"
        echo "grok_build_source_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT:-NOT_REACHED}"
        echo "canonical_run=no"
        echo "reason=pre_docker_infrastructure_failure_at_stage_${stage}"
        echo "noncanonical_disclosure=pre_docker_infrastructure_failure"
      } > "${path}"
    elif [[ "${f}" == "SOURCE_IDENTITY.txt" ]]; then
      {
        echo "evidence_schema_version=1"
        echo "run_id=${RUN_ID:-NOT_REACHED}"
        echo "status=FAILED"
        echo "outcome=INFRASTRUCTURE_FAILURE"
        echo "applicable=no"
        echo "inspection_applicable=no"
        echo "artifact_present=no"
        echo "reason=pre_docker_infrastructure_failure_at_stage_${stage}"
        echo "failure_stage=${stage}"
        echo "cargo_started=NO"
        echo "product_executed=NO"
        echo "ldd_used=NO"
      } > "${path}"
    else
      {
        echo "evidence_schema_version=1"
        echo "status=FAILED"
        echo "outcome=INFRASTRUCTURE_FAILURE"
        echo "applicable=no"
        echo "inspection_applicable=no"
        echo "artifact_present=no"
        echo "reason=pre_docker_infrastructure_failure_at_stage_${stage}"
        echo "failure_stage=${stage}"
        echo "cargo_started=NO"
        echo "product_executed=NO"
        echo "ldd_used=NO"
      } > "${path}"
    fi
  done

  # Container-owned files stay absent when missing and stay byte-identical
  # when already present. Host does not mint a container terminal record.
  local is_container_owned=0
  local co
  for f in "${MANDATORY_EVIDENCE_FILES[@]}"; do
    is_pre_gate=0
    for path in "${pre_gate_sensitive[@]}"; do
      [[ "${f}" == "${path}" ]] && is_pre_gate=1 && break
    done
    [[ "${is_pre_gate}" -eq 1 ]] && continue
    is_container_owned=0
    for co in "${CONTAINER_OWNED_EVIDENCE_FILES[@]}"; do
      [[ "${f}" == "${co}" ]] && is_container_owned=1 && break
    done
    [[ "${is_container_owned}" -eq 1 ]] && continue
    path="${EVIDENCE_DIR}/${f}"
    if [[ ! -s "${path}" ]] \
      || grep -q '^status=NOT_REACHED$' "${path}" 2>/dev/null \
      || { [[ "${IDENTITY_GATE_CLOSED}" != "yes" ]] && grep -q '^status=OK$' "${path}" 2>/dev/null; }; then
      {
        echo "evidence_schema_version=1"
        echo "status=FAILED"
        echo "outcome=INFRASTRUCTURE_FAILURE"
        echo "applicable=no"
        echo "inspection_applicable=no"
        echo "artifact_present=no"
        echo "reason=pre_docker_infrastructure_failure_at_stage_${stage}"
        echo "failure_stage=${stage}"
        echo "cargo_started=NO"
        echo "product_executed=NO"
        echo "ldd_used=NO"
      } > "${path}"
    fi
  done

  # Host observation that Docker did not start. This file is owner=host.
  # It does not stand in for a missing container BUILD_EXIT_CODE.txt.
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "outcome=INFRASTRUCTURE_FAILURE"
    echo "docker_started_utc=NOT_STARTED"
    echo "docker_finished_utc=NOT_STARTED"
    echo "docker_exit_code=NOT_STARTED"
    echo "container_platform=linux/amd64"
    echo "network_mode=bridge"
    echo "product_executed=NO"
    echo "ldd_used=NO"
    echo "failure_stage=${stage}"
  } > "${EVIDENCE_DIR}/DOCKER_EXIT_CODE.txt"

  # Phase 3E: complete host-owned FAILED POST_BUILD (never NOT_APPLICABLE final).
  prepare_failed_host_post_build_defaults
  OUTCOME="INFRASTRUCTURE_FAILURE"
  FAILURE_STAGE="${stage}"
  SRC_HEAD="${SRC_HEAD:-NOT_REACHED}"
  SRC_HEAD_AFTER="NOT_REACHED"
  CARGO_LOCK_BEFORE="${CARGO_LOCK_BEFORE:-NOT_REACHED}"
  CARGO_LOCK_AFTER="NOT_REACHED"
  SOURCE_HEAD_UNCHANGED="no"
  SOURCE_CLEAN_BEFORE="no"
  SOURCE_CLEAN_AFTER="no"
  CARGO_LOCK_UNCHANGED="no"
  CARGO_LOCK_POST_MATCHES_EXPECTED="no"
  SOURCE_OR_LOCK_CHANGED="yes"
  ARTIFACT_EXISTS="no"
  DOCKER_EXIT="NOT_STARTED"
  EVIDENCE_INVENTORY_COMPLETE="no"
  FULL_INTEGRITY_GATE_ALL_FOUR_YES="no"
  POST_BUILD_INTEGRITY_OK="no"
  write_host_post_build_integrity_record || {
    echo "ERROR: host-owned POST_BUILD_INTEGRITY.txt write failed during pre-Docker finalization" >&2
    write_host_package_incomplete_marker "finalizer_write_failure" \
      "${HOST_SIGNAL_NAME:-NONE}" "${stage}" || \
      echo "ERROR: PACKAGE_INCOMPLETE marker write also failed" >&2
    HOST_TERMINAL_HANDLED="YES"
    abort "${exit_code}" "Host POST_BUILD integrity record write failed during pre-Docker finalization (${message})"
  }

  if [[ -n "${EVIDENCE_DIR}" && -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "finalize_pre_docker_infrastructure_failure" \
      "finalized_stage=${stage};finalized_outcome=INFRASTRUCTURE_FAILURE;finalized_exit_code=${exit_code}" \
      || true
  fi

  local pre_incomplete_reason="incomplete_terminal_evidence"
  if [[ "${HOST_SIGNAL_NAME:-NONE}" != "NONE" ]]; then
    pre_incomplete_reason="signal_interrupted"
  fi
  write_host_package_incomplete_marker "${pre_incomplete_reason}" \
    "${HOST_SIGNAL_NAME:-NONE}" "${stage}" || {
    echo "ERROR: PACKAGE_INCOMPLETE marker write failed during pre-Docker finalization" >&2
    HOST_TERMINAL_HANDLED="YES"
    abort "${exit_code}" "Host incomplete-package marker write failed (${message})"
  }

  HOST_TERMINAL_HANDLED="YES"
  abort "${exit_code}" "${message}"
}

# Post-Docker unexpected failure: used only by the ERR trap when an
# uncaught error occurs after `docker run` has started (i.e. Docker's own
# wall-clock has begun). Ordinary post-Docker outcomes are handled by
# parse_container_result_tuple() / finalize_post_docker_host_failure().
# Phase 3D: never overwrites container-owned BUILD_EXIT_CODE.txt.
finalize_post_docker_unexpected_failure() {
  local stage="$1"
  local exit_code="$2"
  local message="$3"

  CARGO_STARTED="${CARGO_STARTED:-NO}"
  parse_container_result_tuple || true
  if [[ "${CONTAINER_RESULT_VALID}" == "YES" ]]; then
    OUTCOME="${PARSED_CONTAINER_OUTCOME}"
    CARGO_STARTED="${PARSED_CARGO_STARTED}"
  fi

  # ARTIFACT_IDENTITY.txt and STATIC_ARTIFACT_INSPECTION.txt are container-owned.
  # Existing bytes stay. Absence stays absence. POST_BUILD is host-owned and
  # is finalized by finalize_post_docker_host_failure.
  INCOMPLETE_MARKER_REASON="${INCOMPLETE_MARKER_REASON:-unexpected_host_post_docker_failure}"
  finalize_post_docker_host_failure \
    "${stage}" "${exit_code}" "${message}" \
    "FAILED" "${HOST_SOURCE_INTEGRITY_STATUS:-OK}" "FAILED" "FAILED" "YES"
}

# ---------------------------------------------------------------------------
# ERR / signal / EXIT traps: converge on centralized Host failure finalization.
# Incomplete or non-final evidence can never produce Host exit zero.
# ---------------------------------------------------------------------------
# 0 only when `wait` on this pid cannot block. Empty State, a not-yet-listed
# pid, a live State, and `kill -0` failure are not that proof.
host_status_line_is_zombie() {
  local line="${1-}" state=""
  [[ "${line}" == State:* ]] || return 1
  state="${line#State:}"
  # Status uses a tab: "State:\tZ (zombie)".
  read -r state _ <<< "${state}"
  [[ "${state}" == "Z" ]]
}

# Git Bash drops a normal exit from /proc and does not leave State Z.
# The job table still has the status: Done for 0, Exit N otherwise.
# `jobs` in a command substitution omits exit 0, so this writes the listing
# from the current shell. The same listing is the decision; a later `jobs`
# call omits dead jobs this one already showed. Running and Stopped are not
# finished. `wait` on Done or Exit returns at once and still has the status.
host_job_has_exited() {
  local pid="$1" line="" dir="" tmp="" found=1
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
    dir="${TMP_DIR}"
  elif [[ -n "${TMPDIR:-}" && -d "${TMPDIR}" ]]; then
    dir="${TMPDIR}"
  elif [[ -d /tmp ]]; then
    dir="/tmp"
  else
    return 1
  fi
  tmp="${dir}/wt-host-job-$$.lst"
  if ! jobs -l > "${tmp}" 2>/dev/null; then
    rm -f "${tmp}" || true
    return 1
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    # Status field only. A command line that contains the pid must not match.
    if [[ "${line}" =~ ^\[[0-9]+\][+-]?[[:space:]]+"${pid}"[[:space:]]+(Done|Exit)([^0-9]|$) ]]; then
      found=0
      break
    fi
  done < "${tmp}"
  rm -f "${tmp}" || true
  return "${found}"
}

# Seen-alive is recorded only after kill -0 succeeds. A later "No such process"
# (ESRCH) for that pid is exit. The same text before any success is not exit:
# the pid can be assigned before it is signalable, and treating that gap as
# finished makes `wait` block for the life of the child. "Operation not
# permitted" (EPERM) is not exit: the process may still be alive.
host_pid_was_seen_alive() {
  local pid="$1"
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  case " ${HOST_PIDS_SEEN_ALIVE:-} " in
    *" ${pid} "*) return 0 ;;
    *) return 1 ;;
  esac
}

host_mark_pid_seen_alive() {
  local pid="$1"
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  host_pid_was_seen_alive "${pid}" && return 0
  HOST_PIDS_SEEN_ALIVE="${HOST_PIDS_SEEN_ALIVE:-} ${pid}"
}

host_forget_pid_seen_alive() {
  local pid="$1" kept="" item=""
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 0
  for item in ${HOST_PIDS_SEEN_ALIVE:-}; do
    if [[ "${item}" != "${pid}" ]]; then
      kept="${kept} ${item}"
    fi
  done
  HOST_PIDS_SEEN_ALIVE="${kept}"
}

host_pid_finished() {
  local pid="$1" line="" dir="" errf="" err_line=""
  # No PID is not finished. `wait` with an empty pid would wait for every child.
  [[ -n "${pid}" ]] || return 1
  if host_job_has_exited "${pid}"; then
    host_forget_pid_seen_alive "${pid}"
    return 0
  fi
  if [[ -n "${TMP_DIR:-}" && -d "${TMP_DIR}" ]]; then
    dir="${TMP_DIR}"
  elif [[ -n "${TMPDIR:-}" && -d "${TMPDIR}" ]]; then
    dir="${TMPDIR}"
  elif [[ -d /tmp ]]; then
    dir="/tmp"
  else
    dir=""
  fi
  if [[ -z "${dir}" ]]; then
    # No scratch file, so the error text cannot be read. A bare kill -0
    # failure is not exit.
    kill -0 "${pid}" 2>/dev/null || return 1
    host_mark_pid_seen_alive "${pid}"
  else
    errf="${dir}/wt-host-kill0-$$-${pid}.err"
    if kill -0 "${pid}" 2>"${errf}"; then
      rm -f "${errf}" || true
      host_mark_pid_seen_alive "${pid}"
    else
      err_line=""
      IFS= read -r err_line < "${errf}" || true
      rm -f "${errf}" || true
      # "Operation not permitted" is not exit. Only "No such process" after
      # seen-alive is. A pid that has not been seen alive is not finished.
      if host_pid_was_seen_alive "${pid}" && [[ "${err_line}" == *"No such process"* ]]; then
        host_forget_pid_seen_alive "${pid}"
        return 0
      fi
      return 1
    fi
  fi
  [[ -d "/proc/${pid}" ]] || return 1
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if host_status_line_is_zombie "${line}"; then
      host_forget_pid_seen_alive "${pid}"
      return 0
    fi
    # Any other State, including an empty one, is still running.
    [[ "${line}" == State:* ]] && return 1
  done < "/proc/${pid}/status" || true
  return 1
}

# Stop PID. Collect its status only when it is already finished, so a live
# sleeper cannot hold the caller for the rest of its budget.
host_reap_pid() {
  local pid="$1" winpid=""
  [[ -n "${pid}" ]] || return 0
  if [[ -r "/proc/${pid}/winpid" ]]; then
    read -r winpid < "/proc/${pid}/winpid" || winpid=""
  fi
  if [[ "${winpid}" =~ ^[0-9]+$ ]]; then
    taskkill //F //T //PID "${winpid}" >/dev/null 2>&1 || true
  fi
  kill "${pid}" 2>/dev/null || true
  # Collect only a finished child. `|| true` keeps the caller's errexit unchanged.
  if host_pid_finished "${pid}"; then
    wait "${pid}" || true
  fi
}

# Wait until TARGET exits, or until SECONDS of CPython monotonic time elapse.
# Returns 0 and sets HOST_BOUND_WAIT_STATUS when TARGET exits. Returns 1 when
# the bound elapses and TARGET is still running. Does not kill TARGET.
# GNU timeout is not used: its timer is CLOCK_REALTIME.
# No long-lived timer child is left behind. A sleeper would keep the Git Bash
# launcher alive after this shell is terminated, and wait -n can stay blocked
# on that sleeper after the target has already gone.
host_bound_wait() {
  local target="$1" seconds="$2" py start now
  HOST_BOUND_WAIT_STATUS=""
  # Empty target is not collected. `wait` with an empty pid waits for all jobs.
  [[ -n "${target}" ]] || return 1
  # Observe before any command substitution. A foreground command can notify
  # and drop Done/Exit before a later jobs -l reads it. An already-exited job
  # is still visible here. A still-live job is marked seen-alive here, so a
  # later ESRCH is exit rather than the startup gap.
  if host_pid_finished "${target}"; then
    local rc=0
    wait "${target}" || rc=$?
    HOST_BOUND_WAIT_STATUS="${rc}"
    return 0
  fi
  py="$(resolve_host_python)" || return 2
  start="$("${py}" -E -s -B -c 'import time; print("%.9f" % time.monotonic())')"
  while true; do
    if host_pid_finished "${target}"; then
      # Do not toggle errexit. Callers such as the structural-failure tests
      # disable it so a later `return 1` stays a return and does not exit.
      local rc=0
      wait "${target}" || rc=$?
      HOST_BOUND_WAIT_STATUS="${rc}"
      return 0
    fi
    now="$("${py}" -E -s -B -c 'import time; print("%.9f" % time.monotonic())')"
    # argv is start, now, seconds. Exit 0 while now is still inside the bound.
    if ! "${py}" -E -s -B -c 'import sys; raise SystemExit(0 if float(sys.argv[2]) < float(sys.argv[1]) + float(sys.argv[3]) else 1)' "${start}" "${now}" "${seconds}"; then
      return 1
    fi
    sleep 0.2
  done
}

# taskkill /T applies only to this Windows PID and processes it created.
# It is a recovery attempt. It is not confirmation of an empty job.
host_kill_owned_pid() {
  local pid="$1" winpid=""
  [[ -n "${pid}" ]] || return 0
  if [[ -r "/proc/${pid}/winpid" ]]; then
    read -r winpid < "/proc/${pid}/winpid" || winpid=""
  fi
  if [[ "${winpid}" =~ ^[0-9]+$ ]]; then
    taskkill //F //T //PID "${winpid}" >/dev/null 2>&1 || true
  fi
  kill "${pid}" 2>/dev/null || true
  host_bound_wait "${pid}" 3 || true
}

# Existing Host stop owner. The controller is this shell, not a new authority.
# Confirmed only when the worker prints OWNED_TREE_STOPPED and exits 0.
host_bounded_stop() {
  local py pid
  host_stop_bound_timer
  [[ -n "${HOST_NATIVE_PARENT_PID:-}" && -n "${HOST_NATIVE_PARENT_CREATION:-}" \
     && -n "${HOST_VALIDATOR_DIR:-}" && -n "${VALIDATOR_REQUEST_ID:-}" ]] || return 2
  py="$(resolve_host_python)" || return 2
  "${py}" -E -s -B "${SCRIPT_DIR}/host_validator_invocation.py" \
    --bounded-stop --parent-pid "${HOST_NATIVE_PARENT_PID}" \
    --parent-creation "${HOST_NATIVE_PARENT_CREATION}" \
    --workspace "${HOST_VALIDATOR_DIR}" --request "${VALIDATOR_REQUEST_ID}" &
  pid=$!
  local stop_bound=24
  if [[ "${HOST_MAIN_ACTIVE:-NO}" != "YES" && "${HOST_VALIDATOR_TEST_MODE:-NO}" == "YES" \
        && "${HOST_STOP_BOUND_SECONDS:-}" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    stop_bound="${HOST_STOP_BOUND_SECONDS}"
  fi
  if host_bound_wait "${pid}" "${stop_bound}"; then
    if [[ "${HOST_BOUND_WAIT_STATUS}" -eq 0 ]]; then
      return 0
    fi
    return 1
  fi
  host_kill_owned_pid "${pid}"
  return 1
}

host_stop_bound_timer() {
  if [[ -n "${HOST_BOUND_TIMER_PID:-}" ]]; then
    host_reap_pid "${HOST_BOUND_TIMER_PID}"
    HOST_BOUND_TIMER_PID=""
  fi
}

sealed_host_failure() {
  local ec="${1:-1}" sig="${2:-NONE}"
  HOST_BOUND_OBSERVATION="no"
  HOST_VALIDATOR_GATE_OK="no"
  host_stop_bound_timer
  if [[ -n "${HOST_ADAPTER_PID:-}" ]]; then
    # No STOP file and no unbounded wait. The worker reaps only the named job
    # after identity checks. The shell kills that worker if it does not return.
    if ! host_bounded_stop; then
      echo 'ERROR: cancellation/reap unconfirmed; no success; parent-loss guard remains active' >&2
      host_kill_owned_pid "${HOST_ADAPTER_PID}"
    else
      host_bound_wait "${HOST_ADAPTER_PID}" 3 || host_kill_owned_pid "${HOST_ADAPTER_PID}"
    fi
    HOST_ADAPTER_PID=""
  fi
  # Even failure to write this external record must never permit success.
  write_host_package_incomplete_marker "incomplete_terminal_evidence" "${sig}" "${CURRENT_STAGE}" || true
  HOST_TERMINAL_HANDLED="YES"
  [[ "${ec}" -ne 0 ]] || ec=1
  exit "${ec}"
}

on_err() {
  local ec=$?
  if [[ "${HOST_EVIDENCE_PHASE:-OPEN}" != "OPEN" ]]; then
    trap - ERR INT TERM HUP EXIT
    sealed_host_failure "${ec}" NONE
  fi
  if [[ "${SPECIFIC_FAILURE_RECORDED}" -eq 1 || "${HOST_TERMINAL_HANDLED}" == "YES" ]]; then
    exit "${ec}"
  fi
  if [[ "${HOST_FINALIZING_IN_PROGRESS}" == "YES" ]]; then
    exit "${ec}"
  fi
  local failing_stage="${CURRENT_STAGE}"
  echo "ERROR: host orchestrator failed unexpectedly at stage '${failing_stage}' line ${BASH_LINENO[0]} (exit ${ec})" >&2

  if [[ -z "${EVIDENCE_DIR}" || ! -d "${EVIDENCE_DIR}" ]]; then
    # Failure occurred before an evidence directory even exists.
    exit "${ec}"
  fi

  if [[ -z "${DOCKER_STARTED_UTC}" ]]; then
    finalize_pre_docker_infrastructure_failure \
      "unexpected_${failing_stage}" "${ec}" \
      "Unexpected failure before Docker started, at stage=${failing_stage}"
  else
    finalize_post_docker_unexpected_failure \
      "unexpected_${failing_stage}" "${ec}" \
      "Unexpected failure after Docker started, at stage=${failing_stage}"
  fi
}

on_host_signal() {
  local sig="$1"
  local sig_ec=1
  HOST_SIGNAL_NAME="${sig}"
  case "${sig}" in
    INT) sig_ec=130 ;;
    TERM) sig_ec=143 ;;
    HUP) sig_ec=129 ;;
  esac
  trap - ERR INT TERM HUP EXIT
  if [[ "${HOST_EVIDENCE_PHASE:-OPEN}" != "OPEN" ]]; then
    sealed_host_failure "${sig_ec}" "${sig}"
  fi
  if [[ "${HOST_TERMINAL_HANDLED}" == "YES" || "${HOST_FINALIZING_IN_PROGRESS}" == "YES" ]]; then
    exit "${sig_ec}"
  fi
  echo "ERROR: host orchestrator interrupted by SIG${sig} at stage=${CURRENT_STAGE}" >&2
  INCOMPLETE_MARKER_REASON="signal_interrupted"
  if [[ -n "${EVIDENCE_DIR:-}" && -d "${EVIDENCE_DIR}" ]]; then
    if [[ -z "${DOCKER_STARTED_UTC:-}" ]]; then
      finalize_pre_docker_infrastructure_failure \
        "signal_${sig}" "${sig_ec}" \
        "Host interrupted by SIG${sig} before Docker at stage=${CURRENT_STAGE}" || true
    else
      finalize_post_docker_host_failure \
        "signal_${sig}" "${sig_ec}" \
        "Host interrupted by SIG${sig} after Docker at stage=${CURRENT_STAGE}" \
        "FAILED" "${HOST_SOURCE_INTEGRITY_STATUS:-OK}" "FAILED" "FAILED" "NO" || true
      HOST_TERMINAL_HANDLED="YES"
    fi
  else
    HOST_TERMINAL_HANDLED="YES"
  fi
  exit "${sig_ec}"
}

on_host_int() { on_host_signal INT; }
on_host_term() { on_host_signal TERM; }
on_host_hup() { on_host_signal HUP; }

on_host_exit() {
  local ec=$?
  if [[ "${HOST_EVIDENCE_PHASE:-OPEN}" != "OPEN" && "${HOST_TERMINAL_HANDLED}" != "YES" ]]; then
    trap - ERR INT TERM HUP EXIT
    sealed_host_failure "${ec}" "${HOST_SIGNAL_NAME:-NONE}"
  fi
  if [[ "${HOST_MAIN_ACTIVE}" != "YES" ]]; then
    return 0
  fi
  if [[ "${HOST_TERMINAL_HANDLED}" == "YES" || "${HOST_FINALIZING_IN_PROGRESS}" == "YES" ]]; then
    return 0
  fi
  if [[ "${SPECIFIC_FAILURE_RECORDED}" -eq 1 ]]; then
    return 0
  fi
  # EXIT before required terminal finalization / incomplete package path.
  trap - EXIT
  if [[ -n "${EVIDENCE_DIR:-}" && -d "${EVIDENCE_DIR}" && -n "${RUN_ID:-}" ]]; then
    INCOMPLETE_MARKER_REASON="exit_before_terminal_finalization"
    write_host_package_incomplete_marker "exit_before_terminal_finalization" \
      "${HOST_SIGNAL_NAME:-NONE}" "${CURRENT_STAGE:-UNKNOWN}" || true
    HOST_TERMINAL_HANDLED="YES"
  fi
  if [[ "${ec}" -eq 0 ]]; then
    # Incomplete runs must never report success.
    exit 1
  fi
}

usage() {
  cat <<EOF
Usage: run_witness_narrow_build.sh [options] <witness-id>

Package version: ${PACKAGE_VERSION}

Required:
  witness-id                    ${WITNESS_ID:+(already set) }Identifier matching ^[a-z0-9][a-z0-9._-]{0,63}\$

Options:
  --work-root PATH               Isolated host work root (required via env WORK_ROOT or this flag)
  --allow-nonempty-work-root     Permit a non-empty WORK_ROOT (still requires typed confirmation
                                  or --force-work-root-reset)
  --force-work-root-reset        Non-interactive authorization to reset a non-empty WORK_ROOT
                                  (use instead of the typed confirmation prompt)
  --noncanonical-deviation       Required to accept ANY environment-variable override of a
                                  canonical identity field. Without this flag, an override that
                                  differs from the canonical value is a fatal error.
  -h, --help                     Show this help

Canonical identity (immutable defaults; see script header):
  WEAVER_FORGE_URL             = ${CANONICAL_WEAVER_FORGE_URL}
  WEAVER_FORGE_TAG             = ${CANONICAL_WEAVER_FORGE_TAG}
  GROK_BUILD_URL               = ${CANONICAL_GROK_BUILD_URL}
  GROK_BUILD_COMMIT            = ${CANONICAL_GROK_BUILD_COMMIT}
  RUST_IMAGE                   = ${CANONICAL_RUST_IMAGE}
  EXPECTED_CARGO_LOCK_SHA256   = ${CANONICAL_CARGO_LOCK_SHA256}
  BUILD_CMD                    = ${CANONICAL_BUILD_CMD}
  EXPECTED_RUSTC_VERSION       = ${CANONICAL_EXPECTED_RUSTC_VERSION}
  EXPECTED_DOTSLASH_VERSION    = ${CANONICAL_EXPECTED_DOTSLASH_VERSION}

Package commit identity is ALWAYS derived from:
  refs/tags/<WEAVER_FORGE_TAG>^{commit}
then checked out detached; HEAD must equal that resolved commit and the
package clone must be clean. The tagged package does not embed its own
future commit hash.

Optional additional verification (not required for canonical execution):
  WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT
    When set to a full 40-char commit, must equal the resolved tag commit
    and detached HEAD; mismatch is fatal. Absence does not weaken tag→HEAD checks.

Environment variables of the canonical field names may override the values above,
but ONLY take effect when --noncanonical-deviation is also passed. Any accepted
deviation sets canonical_run=NO, is recorded in DEVIATIONS.txt/HOST_RUN_METADATA.txt,
and caps the proposed Witness verdict at PARTIAL (or FAIL for material identity
changes, including WEAVER_FORGE_URL — see WITNESS_CLASSIFICATION.md).
--noncanonical-deviation does NOT bypass tag→resolved-commit→detached-HEAD integrity
for the effective package tag.

Does not execute the product binary. Does not run ldd.
EOF
}

# ---------------------------------------------------------------------------
# Identity override gate
# ---------------------------------------------------------------------------
check_identity_override() {
  local field_name="$1" canonical_value="$2" effective_value="$3"
  if [[ "${effective_value}" == "${canonical_value}" ]]; then
    return 0
  fi
  if [[ "${NONCANONICAL_DEVIATION_ACCEPTED}" -ne 1 ]]; then
    echo "FATAL: ${field_name} overridden without --noncanonical-deviation" >&2
    echo "  canonical: ${canonical_value}" >&2
    echo "  requested: ${effective_value}" >&2
    echo "Environment overrides alone MUST NOT silently change identity. Pass --noncanonical-deviation to accept this deviation explicitly." >&2
    exit 2
  fi
  NONCANONICAL_RUN=1
  CHANGED_IDENTITY_FIELDS+=("${field_name}: canonical='${canonical_value}' effective='${effective_value}'")
  CHANGED_IDENTITY_FIELD_NAMES+=("${field_name}")
}

apply_identity_gate() {
  # WEAVER_FORGE_URL checked first and explicitly (RC3B-003): any mismatch is a
  # canonical-identity deviation with FAIL consequences, never merely PARTIAL —
  # see compute_verdict_ceiling().
  check_identity_override "WEAVER_FORGE_URL" "${CANONICAL_WEAVER_FORGE_URL}" "${EFFECTIVE_WEAVER_FORGE_URL}"
  check_identity_override "WEAVER_FORGE_TAG" "${CANONICAL_WEAVER_FORGE_TAG}" "${EFFECTIVE_WEAVER_FORGE_TAG}"
  check_identity_override "GROK_BUILD_URL" "${CANONICAL_GROK_BUILD_URL}" "${EFFECTIVE_GROK_BUILD_URL}"
  check_identity_override "GROK_BUILD_COMMIT" "${CANONICAL_GROK_BUILD_COMMIT}" "${EFFECTIVE_GROK_BUILD_COMMIT}"
  check_identity_override "RUST_IMAGE" "${CANONICAL_RUST_IMAGE}" "${EFFECTIVE_RUST_IMAGE}"
  check_identity_override "EXPECTED_CARGO_LOCK_SHA256" "${CANONICAL_CARGO_LOCK_SHA256}" "${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
  check_identity_override "BUILD_CMD" "${CANONICAL_BUILD_CMD}" "${EFFECTIVE_BUILD_CMD}"
  check_identity_override "EXPECTED_RUSTC_VERSION" "${CANONICAL_EXPECTED_RUSTC_VERSION}" "${EFFECTIVE_EXPECTED_RUSTC_VERSION}"
  check_identity_override "EXPECTED_DOTSLASH_VERSION" "${CANONICAL_EXPECTED_DOTSLASH_VERSION}" "${EFFECTIVE_EXPECTED_DOTSLASH_VERSION}"

  compute_verdict_ceiling
}

# ---------------------------------------------------------------------------
# WITNESS_ID safety (unchanged from rc3 — retained verbatim per rc4 scope)
# ---------------------------------------------------------------------------
validate_witness_id() {
  local id="$1"
  local re='^[a-z0-9][a-z0-9._-]{0,63}$'
  if [[ -z "${id}" ]]; then
    die_arg "witness-id must not be empty"
  fi
  if [[ ! "${id}" =~ ${re} ]]; then
    die_arg "witness-id '${id}' does not match required pattern ${re}"
  fi
  if [[ "${id}" == *"/"* || "${id}" == *'\'* ]]; then
    die_arg "witness-id must not contain path separators"
  fi
  if [[ "${id}" == *".."* ]]; then
    die_arg "witness-id must not contain '..'"
  fi
  if [[ "${id}" =~ [[:space:]] ]]; then
    die_arg "witness-id must not contain whitespace"
  fi
  if [[ "${id}" == *[[:cntrl:]]* ]]; then
    die_arg "witness-id must not contain control characters"
  fi
  if [[ "${id}" == -* ]]; then
    die_arg "witness-id must not start with a dash"
  fi
}

# ---------------------------------------------------------------------------
# WORK_ROOT safety (unchanged from rc3 — retained verbatim per rc4 scope;
# evaluated in full before any deletion occurs)
# ---------------------------------------------------------------------------
is_system_prefix() {
  local p="$1" prefix
  for prefix in "${SYSTEM_PREFIXES[@]}"; do
    if [[ "${p}" == "${prefix}" || "${p}" == "${prefix}/"* ]]; then
      return 0
    fi
  done
  return 1
}

is_wsl_drive_root() {
  [[ "$1" =~ ^/mnt/[A-Za-z]$ ]]
}

resolve_path_m() {
  local p="$1"
  if command -v realpath >/dev/null 2>&1; then
    realpath -m -- "${p}" 2>/dev/null && return 0
  fi
  # Portable fallback: resolve nearest existing ancestor, then append the
  # remaining (non-existent) suffix literally.
  local existing="${p}"
  local suffix=""
  while [[ ! -e "${existing}" && "${existing}" != "/" && -n "${existing}" ]]; do
    suffix="/$(basename -- "${existing}")${suffix}"
    existing="$(dirname -- "${existing}")"
  done
  local existing_real
  existing_real="$(cd "${existing}" 2>/dev/null && pwd || echo "${existing}")"
  echo "${existing_real}${suffix}"
}

validate_work_root() {
  local wr="$1"
  if [[ -z "${wr}" ]]; then
    die_arg "WORK_ROOT must not be empty (set WORK_ROOT or pass --work-root)"
  fi
  if [[ "${wr}" != /* ]]; then
    die_arg "WORK_ROOT must be an absolute path: ${wr}"
  fi

  # Resolve canonical existing parent + final path in one step: this
  # resolves symlinks in every existing path component (defeating dangerous
  # symlinked reset targets) and appends any not-yet-existing suffix as-is.
  local resolved
  resolved="$(resolve_path_m "${wr}")"

  if [[ "${resolved}" == "/" ]]; then
    die_arg "WORK_ROOT must not resolve to / (resolved: ${resolved})"
  fi

  local home_resolved=""
  if [[ -n "${HOME:-}" ]]; then
    home_resolved="$(resolve_path_m "${HOME}")"
  fi
  if [[ -n "${home_resolved}" && "${resolved}" == "${home_resolved}" ]]; then
    die_arg "WORK_ROOT must not resolve to the home directory (resolved: ${resolved})"
  fi
  if [[ "${resolved}" =~ ^/home/[^/]+$ ]] || [[ "${resolved}" == "/root" ]]; then
    die_arg "WORK_ROOT must not resolve to a home directory (resolved: ${resolved})"
  fi

  if is_wsl_drive_root "${resolved}"; then
    die_arg "WORK_ROOT must not resolve to a WSL drive-root mount (resolved: ${resolved})"
  fi

  if is_system_prefix "${resolved}"; then
    die_arg "WORK_ROOT must not resolve within a system prefix (resolved: ${resolved})"
  fi

  local repo_resolved
  repo_resolved="$(resolve_path_m "${WEAVER_FORGE_PACKAGE_REPO_ROOT}")"
  if [[ "${resolved}" == "${repo_resolved}" ]]; then
    die_arg "WORK_ROOT must not be the package repository (resolved: ${resolved})"
  fi
  if [[ "${repo_resolved}" == "${resolved}/"* ]]; then
    die_arg "WORK_ROOT must not be an ancestor of the package repository (resolved: ${resolved})"
  fi
  if [[ "${resolved}" == "${repo_resolved}/"* ]]; then
    die_arg "WORK_ROOT must not be located inside the package repository (resolved: ${resolved})"
  fi

  WORK_ROOT_RESOLVED="${resolved}"
}

# Deterministic Witness-managed subdirectories under WORK_ROOT. These are the
# exact deletion targets reset on every run once WORK_ROOT itself has passed
# validate_work_root().
work_root_managed_targets() {
  echo "${WF_DIR}"
  echo "${SRC_DIR}"
  echo "${CARGO_HOME_DIR}"
  echo "${CARGO_TARGET_DIR}"
  echo "${BOOTSTRAP_CARGO_TARGET_DIR}"
  echo "${DOTSLASH_CACHE_DIR}"
  echo "${HOME_DIR}"
  echo "${BOOTSTRAP_DIR}"
  echo "${TMP_DIR}"
}

# Requires explicit typed confirmation OR --force-work-root-reset for a
# non-empty WORK_ROOT. The default remains: an empty WORK_ROOT only.
confirm_work_root_reset_if_needed() {
  local top_level_nonempty="no"
  if [[ -e "${WORK_ROOT}" ]] && [[ -n "$(ls -A "${WORK_ROOT}" 2>/dev/null || true)" ]]; then
    top_level_nonempty="yes"
  fi

  echo "--- WORK_ROOT deletion-target disclosure ---"
  echo "work_root=${WORK_ROOT}"
  echo "work_root_resolved=${WORK_ROOT_RESOLVED}"
  echo "work_root_top_level_nonempty=${top_level_nonempty}"
  echo "exact_managed_deletion_targets:"
  local t
  while IFS= read -r t; do
    echo "  ${t}"
  done < <(work_root_managed_targets)

  if [[ "${top_level_nonempty}" != "yes" ]]; then
    return 0
  fi

  if [[ "${ALLOW_NONEMPTY_WORK_ROOT}" -ne 1 ]]; then
    die_arg "WORK_ROOT is non-empty; pass --allow-nonempty-work-root after reviewing the deletion targets above (default remains empty-WORK_ROOT-only)"
  fi

  echo "--- current WORK_ROOT top-level contents ---"
  ls -A "${WORK_ROOT}" 2>&1 || true

  if [[ "${FORCE_WORK_ROOT_RESET}" -eq 1 ]]; then
    echo "work_root_reset_authorization=--force-work-root-reset"
    return 0
  fi

  if [[ ! -t 0 ]]; then
    die_arg "WORK_ROOT is non-empty and this session is non-interactive; use --force-work-root-reset to authorize the reset listed above"
  fi

  echo ""
  echo "Non-empty WORK_ROOT reset requires typed confirmation."
  echo "Type the exact resolved WORK_ROOT path to confirm you have reviewed the deletion targets above:"
  echo "  ${WORK_ROOT_RESOLVED}"
  local typed=""
  read -r -p "> " typed || true
  if [[ "${typed}" != "${WORK_ROOT_RESOLVED}" ]]; then
    die_arg "Typed confirmation did not match the resolved WORK_ROOT path; refusing to reset a non-empty WORK_ROOT"
  fi
  echo "work_root_reset_authorization=typed_confirmation"
}

# ---------------------------------------------------------------------------
# Host ENVIRONMENT writers (Phase 2A / RC4B-004): non-Docker host facts may be
# collected early into diagnostics only; ENVIRONMENT.txt status=OK is published
# only after IDENTITY_GATE_CLOSED=yes and Docker metadata collection.
# ---------------------------------------------------------------------------
collect_host_environment_facts() {
  HOST_ENV_UTC="$(utc_now)"
  HOST_ENV_OS="$(uname -s 2>/dev/null || echo UNKNOWN)"
  HOST_ENV_KERNEL="$(uname -r 2>/dev/null || echo UNKNOWN)"
  HOST_ENV_ARCH="$(uname -m 2>/dev/null || echo UNKNOWN)"
  if command -v lscpu >/dev/null 2>&1; then
    HOST_ENV_CPU_SUMMARY="$(lscpu 2>/dev/null | head -n 20 || echo UNKNOWN)"
    HOST_ENV_CPU_MODEL="$(lscpu 2>/dev/null | sed -n 's/^Model name:[[:space:]]*//p' | head -n1)"
  else
    HOST_ENV_CPU_SUMMARY="UNKNOWN"
    HOST_ENV_CPU_MODEL=""
  fi
  [[ -z "${HOST_ENV_CPU_MODEL}" ]] && HOST_ENV_CPU_MODEL="UNKNOWN"
  if command -v free >/dev/null 2>&1; then
    HOST_ENV_RAM="$(free -h 2>/dev/null | head -n 5 || echo UNKNOWN)"
    HOST_ENV_RAM_GIB="$(free -g 2>/dev/null | awk '/^Mem:/{print $2; exit}')"
  else
    HOST_ENV_RAM="UNKNOWN"
    HOST_ENV_RAM_GIB=""
  fi
  [[ -z "${HOST_ENV_RAM_GIB}" ]] && HOST_ENV_RAM_GIB="UNKNOWN"
  if command -v df >/dev/null 2>&1; then
    HOST_ENV_DISK="$(df -h "${WORK_ROOT}" 2>/dev/null || echo UNKNOWN)"
    HOST_ENV_DISK_FREE_GB="$(df -BG "${WORK_ROOT}" 2>/dev/null | awk 'NR==2{gsub(/G/,"",$4); print $4; exit}')"
  else
    HOST_ENV_DISK="UNKNOWN"
    HOST_ENV_DISK_FREE_GB=""
  fi
  [[ -z "${HOST_ENV_DISK_FREE_GB}" ]] && HOST_ENV_DISK_FREE_GB="UNKNOWN"
  HOST_ENV_PLATFORM="linux/amd64"
  if grep -qi microsoft /proc/version 2>/dev/null; then
    HOST_ENV_WSL="likely_WSL2"
  else
    HOST_ENV_WSL="UNKNOWN"
  fi
  # Leave ENVIRONMENT.txt as NOT_REACHED until post-gate publication.
  # Record non-schema diagnostics only.
  if [[ -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "host_env_facts_collected" \
      "host_os_observed=${HOST_ENV_OS};host_arch_observed=${HOST_ENV_ARCH};environment_schema_status_pending_identity_gate=yes"
  fi
}

# Docker CLI metadata + ENVIRONMENT publication. Refuses unless gate is yes.
# Failures remain informational UNKNOWN after identity closure (not a hard abort).
record_docker_environment_metadata() {
  if [[ "${IDENTITY_GATE_CLOSED}" != "yes" ]]; then
    echo "FATAL[stage=${CURRENT_STAGE}]: record_docker_environment_metadata refused because IDENTITY_GATE_CLOSED='${IDENTITY_GATE_CLOSED}' (required: yes); no Docker CLI may run before identity closure" >&2
    exit 2
  fi

  local docker_client="UNKNOWN" docker_server="UNKNOWN" docker_ctx="UNKNOWN"
  if command -v docker >/dev/null 2>&1; then
    docker_client="$(docker version --format '{{.Client.Version}}' 2>/dev/null || echo UNKNOWN)"
    docker_server="$(docker version --format '{{.Server.Version}}' 2>/dev/null || echo UNKNOWN)"
    docker_ctx="$(docker context show 2>/dev/null || echo UNKNOWN)"
  fi
  [[ -z "${docker_client}" ]] && docker_client="UNKNOWN"
  [[ -z "${docker_server}" ]] && docker_server="UNKNOWN"
  [[ -z "${docker_ctx}" ]] && docker_ctx="UNKNOWN"

  {
    echo "# record_utc=${HOST_ENV_UTC:-$(utc_now)}"
    echo "BEGIN_SCHEMA_BLOCK ENVIRONMENT"
    echo "evidence_schema_version=1"
    echo "status=OK"
    echo "outcome=BUILD_NOT_STARTED"
    echo "witness_id=${WITNESS_ID}"
    echo "host_os=${HOST_ENV_OS:-UNKNOWN}"
    echo "host_kernel=${HOST_ENV_KERNEL:-UNKNOWN}"
    echo "host_arch=${HOST_ENV_ARCH:-UNKNOWN}"
    echo "host_cpu=${HOST_ENV_CPU_MODEL:-UNKNOWN}"
    echo "host_ram_gib=${HOST_ENV_RAM_GIB:-UNKNOWN}"
    echo "host_free_disk_gb=${HOST_ENV_DISK_FREE_GB:-UNKNOWN}"
    echo "docker_client_version=${docker_client}"
    echo "docker_server_version=${docker_server}"
    echo "docker_context=${docker_ctx}"
    echo "canonical_platform=${HOST_ENV_PLATFORM:-linux/amd64}"
    echo "wsl2_indicator=${HOST_ENV_WSL:-UNKNOWN}"
    echo "ai_assistance_used=see_WITNESS_STATEMENT.md"
    echo "ai_assistance_detail=recorded_in_WITNESS_STATEMENT.md"
    echo "human_review_completed=pending"
    echo "product_executed=NO"
    echo "upstream_product_commands_not_run=yes"
    echo "ldd_used=NO"
    echo "END_SCHEMA_BLOCK"
    echo "# --- non-validated context fields (human review only) ---"
    echo "# host_cpu_summary<<EOF"
    echo "# ${HOST_ENV_CPU_SUMMARY:-UNKNOWN}"
    echo "# EOF"
    echo "# host_ram<<EOF"
    echo "# ${HOST_ENV_RAM:-UNKNOWN}"
    echo "# EOF"
    echo "# host_available_disk<<EOF"
    echo "# ${HOST_ENV_DISK:-UNKNOWN}"
    echo "# EOF"
    echo "# docker_metadata_status=recorded_after_identity_closure"
    echo "# --- container-appended toolchain facts follow below this line ---"
  } > "${EVIDENCE_DIR}/ENVIRONMENT.txt"

  if [[ -f "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt" ]]; then
    append_host_run_metadata_entry "docker_metadata_recorded" \
      "docker_metadata_recorded_after_identity_gate=yes;docker_client_version=${docker_client};docker_server_version=${docker_server};docker_context=${docker_ctx}"
  fi
}

# ---------------------------------------------------------------------------
# Main pipeline (executed only when this file is run as a script)
# ---------------------------------------------------------------------------
run_witness_narrow_build_main() {
# Production initialization: reset load-bearing gate (ignore any inherited env).
IDENTITY_GATE_CLOSED="no"
SPECIFIC_FAILURE_RECORDED=0
CURRENT_STAGE="startup"
OUTCOME="BUILD_NOT_STARTED"
FAILURE_STAGE="none"
CARGO_STARTED="NO"
DOCKER_STARTED_UTC=""
DOCKER_FINISHED_UTC=""
DOCKER_STARTED_EPOCH=""
DOCKER_FINISHED_EPOCH=""
DOCKER_EXIT=""
EVIDENCE_DIR=""
RUN_ID=""
WF_TAG_RAW_OBJECT_TYPE=""
WF_TAG_REF=""
WF_TAG_OBJECT_ID=""
BASE_PACKAGE_IDENTITY_CLOSED="no"
HOST_FINALIZING_IN_PROGRESS="NO"
HOST_OUTCOME_INGESTION_WRITTEN="NO"
HOST_OUTCOME_INGESTION_FINGERPRINT=""
HOST_MAIN_ACTIVE="YES"
HOST_TERMINAL_HANDLED="NO"
HOST_SIGNAL_NAME="NONE"
HOST_INCOMPLETE_MARKER_PATH=""
INCOMPLETE_MARKER_REASON=""
CONTAINER_RESULT_PRESENCE="MISSING"
CONTAINER_RESULT_VALID="NO"
CONTAINER_RESULT_ERROR="none"
PARSED_CONTAINER_OUTCOME=""
PARSED_CARGO_STARTED=""
PARSED_CARGO_EXIT_CODE=""
PARSED_ARTIFACT_PRESENT=""
PARSED_ARTIFACT_IDENTITY_COMPLETE=""
PARSED_STATIC_INSPECTION_COMPLETE=""
PARSED_SCHEMA_VERSION=""
PARSED_FAILURE_STAGE=""
PARSED_RUN_ID=""
HOST_INFRASTRUCTURE_STATUS="OK"
HOST_SOURCE_INTEGRITY_STATUS="OK"
HOST_POST_BUILD_INTEGRITY_STATUS="OK"
HOST_EVIDENCE_COMPLETENESS_STATUS="INCOMPLETE"
PRELIMINARY_SUCCESS_ELIGIBLE="NO"
POST_BUILD_INTEGRITY_OK="no"
POST_BUILD_STATUS="NOT_REACHED"
HOST_VALIDATOR_DIR=""
VALIDATOR_SCRIPT=""
HOST_PYTHON=""
VALIDATOR_PROCESS_EXIT_CODE=""
VALIDATOR_STRUCTURAL_STATUS="ABSENT"
VALIDATOR_STRUCTURAL_PASS="no"
VALIDATOR_FAILURE_STAGE="NOT_REACHED"
VALIDATOR_ERROR_REASON="none"
VALIDATOR_INVOCATION_STARTED_UTC=""
VALIDATOR_INVOCATION_FINISHED_UTC=""
VALIDATOR_STDOUT_PATH=""
VALIDATOR_STDERR_PATH=""
VALIDATOR_STDOUT_SHA256=""
VALIDATOR_STDERR_SHA256=""
VALIDATOR_MANIFEST_SHA256=""
VALIDATOR_COMMAND=""
VALIDATOR_RESULT_PATH=""
HOST_VALIDATOR_GATE_OK="no"
trap on_err ERR
trap on_host_int INT
trap on_host_term TERM
trap on_host_hup HUP
trap on_host_exit EXIT

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --work-root)
      WORK_ROOT="${2:?--work-root requires a value}"
      shift 2
      ;;
    --allow-nonempty-work-root)
      ALLOW_NONEMPTY_WORK_ROOT=1
      shift
      ;;
    --force-work-root-reset)
      FORCE_WORK_ROOT_RESET=1
      shift
      ;;
    --noncanonical-deviation)
      NONCANONICAL_DEVIATION_ACCEPTED=1
      shift
      ;;
    -h|--help)
      usage
      HOST_TERMINAL_HANDLED="YES"
      exit 0
      ;;
    -*)
      die_arg "Unknown option: $1"
      ;;
    *)
      if [[ -z "${WITNESS_ID}" ]]; then
        WITNESS_ID="$1"
      else
        die_arg "Unexpected argument: $1"
      fi
      shift
      ;;
  esac
done

# STEP 1: identity gate (WEAVER_FORGE_URL mismatch handling + machine VERDICT_CEILING)
mark_stage "step1_identity_gate"
apply_identity_gate

# STEP 2: WITNESS_ID validation
mark_stage "step2_witness_id_validation"
validate_witness_id "${WITNESS_ID}"

# STEP 3: WORK_ROOT validation
mark_stage "step3_work_root_validation"
validate_work_root "${WORK_ROOT}"

# ---------------------------------------------------------------------------
# STEP 4: Run identity / directory layout
# ---------------------------------------------------------------------------
mark_stage "step4_run_identity_and_layout"
UTC_DATE="$(date -u +%Y%m%d)"
# RUN_ID / EVIDENCE_DIR are assigned atomically in allocate_atomic_evidence_dir
# (STEP 6). Placeholders until then.
RUN_ID=""
WF_DIR="${WORK_ROOT}/weaver-forge"
SRC_DIR="${WORK_ROOT}/grok-build-src"
CARGO_HOME_DIR="${WORK_ROOT}/cargo-home"
CARGO_TARGET_DIR="${WORK_ROOT}/cargo-target"
BOOTSTRAP_CARGO_TARGET_DIR="${WORK_ROOT}/bootstrap-cargo-target"
DOTSLASH_CACHE_DIR="${WORK_ROOT}/dotslash-cache"
HOME_DIR="${WORK_ROOT}/home"
BOOTSTRAP_DIR="${WORK_ROOT}/bootstrap"
TMP_DIR="${WORK_ROOT}/tmp"
EVIDENCE_DIR=""

# STEP 5: WORK_ROOT reset confirmation
mark_stage "step5_work_root_reset_confirmation"
confirm_work_root_reset_if_needed

# STEP 6: Directory setup — WORK_ROOT may mkdir -p; EVIDENCE_DIR is atomic.
mark_stage "step6_directory_setup"
mkdir -p "${WORK_ROOT}"
allocate_atomic_evidence_dir

# ---------------------------------------------------------------------------
# STEP 7: Evidence initialization — BEFORE any fallible host/container operation.
# ---------------------------------------------------------------------------
mark_stage "step7_evidence_initialization"
init_mandatory_evidence

# Host preliminary DEVIATIONS.txt writer (RC6-R5 sourced helper). Emits the
# distinct Host preliminary schema only: evidence_schema_version, deviation_state,
# deviation_count, automated_summary. Does not fabricate final indexed Witness
# deviation records. Tests may invoke this function in an isolated local shell.
write_preliminary_deviations_file() {
  local out_path="$1"
  {
    echo "evidence_schema_version=1"
    if [[ "${NONCANONICAL_RUN}" -eq 1 ]]; then
      echo "deviation_state=PRESENT"
      echo "deviation_count=${#CHANGED_IDENTITY_FIELDS[@]}"
      echo "automated_summary=noncanonical_identity_fields_changed:${NONCANONICAL_DISCLOSURE_TEXT}"
    else
      echo "deviation_state=NONE"
      echo "deviation_count=0"
      echo "automated_summary=no_automated_identity_deviations"
    fi
  } > "${out_path}"
}

# ---------------------------------------------------------------------------
# STEP 8: HOST_RUN_METADATA.txt (allowed aux) + DEVIATIONS.txt (required)
# ---------------------------------------------------------------------------
mark_stage "step8_host_run_metadata_and_deviations"
: > "${EVIDENCE_DIR}/HOST_RUN_METADATA.txt"
append_host_run_metadata_entry "run_start" \
  "package_version=${PACKAGE_VERSION};canonical_run=$([[ "${NONCANONICAL_RUN}" -eq 1 ]] && echo NO || echo YES);verdict_ceiling=${VERDICT_CEILING};work_root=${WORK_ROOT_RESOLVED};evidence_dir=${EVIDENCE_DIR};evidence_dir_allocation=atomic_mkdir"
append_host_run_metadata_entry "canonical_identity" \
  "CANONICAL_WEAVER_FORGE_URL=${CANONICAL_WEAVER_FORGE_URL};CANONICAL_WEAVER_FORGE_TAG=${CANONICAL_WEAVER_FORGE_TAG};package_commit_authority=annotated_tag_resolution;CANONICAL_GROK_BUILD_COMMIT=${CANONICAL_GROK_BUILD_COMMIT}"
append_host_run_metadata_entry "effective_identity" \
  "EFFECTIVE_WEAVER_FORGE_URL=${EFFECTIVE_WEAVER_FORGE_URL};EFFECTIVE_WEAVER_FORGE_TAG=${EFFECTIVE_WEAVER_FORGE_TAG};EFFECTIVE_GROK_BUILD_COMMIT=${EFFECTIVE_GROK_BUILD_COMMIT}"
append_host_run_metadata_entry "closed_aux_allow_list" \
  "allowed_aux_evidence_files=${ALLOWED_AUX_EVIDENCE_FILES[*]}"
append_host_run_metadata_entry "validator_output_policy" \
  "policy=Validator stdout/stderr MUST be captured OUTSIDE EVIDENCE_DIR"
append_host_run_metadata_entry "manifest_lifecycle" \
  "lifecycle=preliminary_manifest_then_finalization_required"

NONCANONICAL_DISCLOSURE_TEXT="none"
if [[ "${NONCANONICAL_RUN}" -eq 1 ]]; then
  NONCANONICAL_DISCLOSURE_TEXT="$(printf '%s; ' "${CHANGED_IDENTITY_FIELDS[@]}")"
fi

write_preliminary_deviations_file "${EVIDENCE_DIR}/${DEVIATIONS_FILE_NAME}"

append_host_run_metadata_entry "work_root_deletion_targets" \
  "$(work_root_managed_targets | tr '\n' ';' | sed 's/;$//')"

# ---------------------------------------------------------------------------
# STEP 9: host-owned DOCKER_EXIT_CODE.txt is written later by the existing
# top-level write_host_docker_exit_code. No second writer.
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# STEP 10: Host-side ENVIRONMENT fact collection (RC3B-012, RC3B-013, RC4B-004).
# Non-Docker host facts are collected here without publishing status=OK.
# ENVIRONMENT.txt remains NOT_REACHED until close_identity_gate +
# record_docker_environment_metadata (after STEP 13).
# ---------------------------------------------------------------------------
mark_stage "step10_host_environment_recording"
collect_host_environment_facts

# ---------------------------------------------------------------------------
# STEP 11: Weaver Forge package clone + tag resolution + clean/commit enforcement
# ---------------------------------------------------------------------------
mark_stage "step11_weaver_forge_package_clone"
WF_CLONE_START="$(utc_now)"
if [[ -e "${WF_DIR}" || -L "${WF_DIR}" ]]; then
  safe_reset_managed_path "${WF_DIR}"
fi
git clone "${EFFECTIVE_WEAVER_FORGE_URL}" "${WF_DIR}"
git -C "${WF_DIR}" fetch --tags origin
WF_CLONE_END="$(utc_now)"

if ! git -C "${WF_DIR}" rev-parse "refs/tags/${EFFECTIVE_WEAVER_FORGE_TAG}" >/dev/null 2>&1; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=requested_tag_not_present_on_origin"
    echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL}"
    echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
    echo "package_version=${PACKAGE_VERSION}"
    echo "available_witness_tags<<EOF"
    git -C "${WF_DIR}" tag -l 'grok-build-witness-*' 2>/dev/null || true
    echo "EOF"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_tag_resolution" 3 \
    "Weaver Forge tag ${EFFECTIVE_WEAVER_FORGE_TAG} is not present on origin; canonical execution requires successful annotated-tag resolution and stops here"
fi

# RC4B-005: enforce raw annotated-tag object type BEFORE commit peel / checkout
# and BEFORE any Docker CLI invocation.
assert_raw_annotated_package_tag_type

WEAVER_FORGE_RESOLVED_COMMIT="$(git -C "${WF_DIR}" rev-parse "refs/tags/${EFFECTIVE_WEAVER_FORGE_TAG}^{commit}")"
if [[ ! "${WEAVER_FORGE_RESOLVED_COMMIT}" =~ ^[0-9a-f]{40}$ ]]; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=tag_did_not_resolve_to_full_40_char_commit"
    echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
    echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT}"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_tag_resolution_format" 3 \
    "Weaver Forge tag ${EFFECTIVE_WEAVER_FORGE_TAG} did not resolve to a full 40-char lowercase commit (got: ${WEAVER_FORGE_RESOLVED_COMMIT})"
fi
git -C "${WF_DIR}" checkout --detach "${WEAVER_FORGE_RESOLVED_COMMIT}"

WF_HEAD="$(git -C "${WF_DIR}" rev-parse HEAD)"
WF_STATUS="$(git -C "${WF_DIR}" status --porcelain)"
WF_CLEAN="yes"
[[ -n "${WF_STATUS}" ]] && WF_CLEAN="no"

TAG_HEAD_MATCH="yes"
if [[ "${WF_HEAD}" != "${WEAVER_FORGE_RESOLVED_COMMIT}" ]]; then
  TAG_HEAD_MATCH="no"
fi

# Detached-state proof (RC3B-005 methodology, applied here too): `git
# symbolic-ref -q HEAD` must FAIL (nonzero exit == genuinely detached).
WF_DETACHED="yes"
if git -C "${WF_DIR}" symbolic-ref -q HEAD >/dev/null 2>&1; then
  WF_DETACHED="no"
fi

EXTERNAL_EXPECTED_SUPPLIED="no"
EXTERNAL_EXPECTED_MATCH="not_supplied"
if [[ -n "${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT}" ]]; then
  EXTERNAL_EXPECTED_SUPPLIED="yes"
  if [[ ! "${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT}" =~ ^[0-9a-f]{40}$ ]]; then
    {
      echo "evidence_schema_version=1"
      echo "status=FAILED"
      echo "reason=external_expected_commit_not_40_char_hex"
    } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
    finalize_pre_docker_infrastructure_failure "weaver_forge_external_expected_commit_format" 3 \
      "WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT must be a full 40-char lowercase hex commit when supplied"
  fi
  if [[ "${WEAVER_FORGE_RESOLVED_COMMIT}" == "${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT}" && "${WF_HEAD}" == "${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT}" ]]; then
    EXTERNAL_EXPECTED_MATCH="yes"
  else
    EXTERNAL_EXPECTED_MATCH="no"
  fi
fi

# Enforce package identity BEFORE publishing status=OK.
if [[ "${WF_DETACHED}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=weaver_forge_not_detached"
    echo "package_clone_detached=${WF_DETACHED}"
    echo "package_clone_head=${WF_HEAD}"
    echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT}"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_detached_head_check" 3 \
    "Weaver Forge package clone is not in detached HEAD state after tag checkout (git symbolic-ref -q HEAD unexpectedly succeeded)"
fi
if [[ "${TAG_HEAD_MATCH}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=weaver_forge_tag_head_mismatch"
    echo "package_clone_head=${WF_HEAD}"
    echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT}"
    echo "tag_head_match=${TAG_HEAD_MATCH}"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_tag_head_mismatch" 3 \
    "Detached HEAD (${WF_HEAD}) does not equal resolved tag commit (${WEAVER_FORGE_RESOLVED_COMMIT})"
fi
if [[ "${WF_CLEAN}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=weaver_forge_dirty_clone"
    echo "package_clone_clean_status=${WF_CLEAN}"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_dirty_clone" 3 \
    "Weaver Forge package clone tree is not clean after detached checkout"
fi
if [[ "${EXTERNAL_EXPECTED_SUPPLIED}" == "yes" && "${EXTERNAL_EXPECTED_MATCH}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "status=FAILED"
    echo "reason=weaver_forge_external_expected_commit_mismatch"
    echo "external_expected_commit_match=${EXTERNAL_EXPECTED_MATCH}"
  } > "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "weaver_forge_external_expected_commit_mismatch" 3 \
    "WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT mismatch: external=${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT} resolved_tag=${WEAVER_FORGE_RESOLVED_COMMIT} head=${WF_HEAD}"
fi

# RC6-R3: successful base package identity — atomic write, then close against mutation.
if [[ "${BASE_PACKAGE_IDENTITY_CLOSED}" == "yes" ]]; then
  finalize_pre_docker_infrastructure_failure "weaver_forge_package_identity_already_closed" 3 \
    "WEAVER_FORGE_PACKAGE_IDENTITY.txt already closed; refusing mutation"
fi
if [[ -z "${WF_TAG_OBJECT_ID}" || "${WF_TAG_OBJECT_ID}" == "UNKNOWN" || ! "${WF_TAG_OBJECT_ID}" =~ ^[0-9a-f]{40}$ ]]; then
  finalize_pre_docker_infrastructure_failure "weaver_forge_tag_object_id_missing" 3 \
    "Weaver Forge tag object ID missing or invalid at base identity closure"
fi
if ! {
  echo "evidence_schema_version=1"
  echo "status=OK"
  echo "witness_id=${WITNESS_ID}"
  echo "run_id=${RUN_ID}"
  echo "package_version=${PACKAGE_VERSION}"
  echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL}"
  echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
  echo "weaver_forge_tag_ref=${WF_TAG_REF:-refs/tags/${EFFECTIVE_WEAVER_FORGE_TAG}}"
  echo "weaver_forge_tag_raw_object_type_required=tag"
  echo "weaver_forge_tag_raw_object_type_observed=${WF_TAG_RAW_OBJECT_TYPE}"
  echo "weaver_forge_tag_object_id=${WF_TAG_OBJECT_ID}"
  echo "weaver_forge_tag_peeled_commit=${WEAVER_FORGE_RESOLVED_COMMIT}"
  echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT}"
  echo "package_clone_head=${WF_HEAD}"
  echo "package_clone_detached=${WF_DETACHED}"
  echo "package_clone_clean_status=${WF_CLEAN}"
  echo "tag_head_match=${TAG_HEAD_MATCH}"
  echo "package_commit_authority=annotated_tag_resolution"
  echo "external_expected_commit_supplied=${EXTERNAL_EXPECTED_SUPPLIED}"
  echo "external_expected_commit=${WEAVER_FORGE_EXTERNAL_EXPECTED_COMMIT:-<not_supplied>}"
  echo "external_expected_commit_match=${EXTERNAL_EXPECTED_MATCH}"
  echo "grok_build_source_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
  echo "canonical_run=$([[ "${NONCANONICAL_RUN}" -eq 1 ]] && echo no || echo yes)"
  echo "noncanonical_disclosure=${NONCANONICAL_DISCLOSURE_TEXT}"
} | write_evidence_file_atomic "${EVIDENCE_DIR}/WEAVER_FORGE_PACKAGE_IDENTITY.txt"; then
  finalize_pre_docker_infrastructure_failure "weaver_forge_package_identity_write_failed" 3 \
    "WEAVER_FORGE_PACKAGE_IDENTITY.txt atomic write failed"
fi
BASE_PACKAGE_IDENTITY_CLOSED="yes"

{
  echo "evidence_schema_version=1"
  echo "=== weaver_forge_package_acquisition ==="
  echo "utc_weaver_forge_start=${WF_CLONE_START}"
  echo "utc_weaver_forge_end=${WF_CLONE_END}"
  echo "weaver_forge_url=${EFFECTIVE_WEAVER_FORGE_URL}"
  echo "weaver_forge_tag_requested=${EFFECTIVE_WEAVER_FORGE_TAG}"
  echo "weaver_forge_commit_resolved=${WEAVER_FORGE_RESOLVED_COMMIT}"
  echo "package_clone_head=${WF_HEAD}"
  echo "package_clone_clean_status=${WF_CLEAN}"
  echo "weaver_forge_clone_command=git clone ${EFFECTIVE_WEAVER_FORGE_URL} <work-root>/weaver-forge"
  echo "weaver_forge_fetch_command=git -C <work-root>/weaver-forge fetch --tags origin"
  echo "weaver_forge_checkout_command=git -C <work-root>/weaver-forge checkout --detach ${WEAVER_FORGE_RESOLVED_COMMIT}"
  echo "weaver_forge_detached_head=${WF_DETACHED}"
  echo "weaver_forge_clean_tree=${WF_CLEAN}"
  echo "tag_head_match=${TAG_HEAD_MATCH}"
  echo "package_commit_authority=annotated_tag_resolution"
} > "${EVIDENCE_DIR}/SOURCE_ACQUISITION.txt"

HOST_CONTAINER_SCRIPT="${WF_DIR}/external_verifications/grok-build/witness-package/scripts/container_narrow_build.sh"
if [[ ! -f "${HOST_CONTAINER_SCRIPT}" ]]; then
  finalize_pre_docker_infrastructure_failure "container_script_missing" 3 \
    "Resolved Weaver commit missing container script at ${HOST_CONTAINER_SCRIPT}"
fi

# ---------------------------------------------------------------------------
# STEP 12: Grok Build source clone + detached-HEAD/HEAD/clean enforcement
# ---------------------------------------------------------------------------
mark_stage "step12_grok_build_source_clone"
GB_CLONE_START="$(utc_now)"
if [[ -e "${SRC_DIR}" || -L "${SRC_DIR}" ]]; then
  safe_reset_managed_path "${SRC_DIR}"
fi
git clone "${EFFECTIVE_GROK_BUILD_URL}" "${SRC_DIR}"
git -C "${SRC_DIR}" checkout --detach "${EFFECTIVE_GROK_BUILD_COMMIT}"
GB_CLONE_END="$(utc_now)"

SRC_HEAD="$(git -C "${SRC_DIR}" rev-parse HEAD)"
SRC_STATUS="$(git -C "${SRC_DIR}" status --porcelain)"
CARGO_LOCK_BEFORE="$(sha256_of "${SRC_DIR}/Cargo.lock")"

# grok_build_detached_head is DERIVED, never hardcoded (RC3B-005): `git
# symbolic-ref -q HEAD` must FAIL for a genuinely detached checkout.
GB_DETACHED="yes"
if git -C "${SRC_DIR}" symbolic-ref -q HEAD >/dev/null 2>&1; then
  GB_DETACHED="no"
fi

# Enforce source identity + Cargo.lock BEFORE publishing status=OK.
if [[ "${GB_DETACHED}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "status=FAILED"
    echo "reason=grok_build_not_detached"
    echo "grok_build_detached_head=${GB_DETACHED}"
  } > "${EVIDENCE_DIR}/SOURCE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "grok_build_detached_head_check" 4 \
    "Grok Build source clone is not in detached HEAD state after checkout (git symbolic-ref -q HEAD unexpectedly succeeded)"
fi
if [[ "${SRC_HEAD}" != "${EFFECTIVE_GROK_BUILD_COMMIT}" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "status=FAILED"
    echo "reason=grok_build_commit_mismatch"
    echo "grok_build_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
    echo "grok_build_commit_observed=${SRC_HEAD}"
  } > "${EVIDENCE_DIR}/SOURCE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "grok_build_commit_mismatch" 4 \
    "Grok Build source commit mismatch: observed=${SRC_HEAD} expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
fi
if [[ -n "${SRC_STATUS}" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "status=FAILED"
    echo "reason=grok_build_dirty_clone"
  } > "${EVIDENCE_DIR}/SOURCE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "grok_build_dirty_clone" 4 \
    "Grok Build source tree not clean after detached checkout"
fi

# ---------------------------------------------------------------------------
# STEP 13: Cargo.lock direct enforcement — BEFORE Docker
# ---------------------------------------------------------------------------
mark_stage "step13_cargo_lock_pre_docker"
CARGO_LOCK_PRE_MATCH="no"
[[ "${CARGO_LOCK_BEFORE}" == "${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}" ]] && CARGO_LOCK_PRE_MATCH="yes"
{
  echo "evidence_schema_version=1"
  echo "status=CHECKED"
  echo "stage=pre_docker"
  echo "cargo_lock_sha256_expected=${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
  echo "cargo_lock_sha256_observed=${CARGO_LOCK_BEFORE}"
  echo "match=${CARGO_LOCK_PRE_MATCH}"
} > "${EVIDENCE_DIR}/CARGO_LOCK_INTEGRITY.txt"

if [[ "${CARGO_LOCK_PRE_MATCH}" != "yes" ]]; then
  {
    echo "evidence_schema_version=1"
    echo "run_id=${RUN_ID}"
    echo "status=FAILED"
    echo "reason=cargo_lock_pre_docker_mismatch"
    echo "grok_build_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
    echo "grok_build_commit_observed=${SRC_HEAD}"
    echo "cargo_lock_sha256_observed=${CARGO_LOCK_BEFORE}"
    echo "cargo_lock_sha256_expected=${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
  } > "${EVIDENCE_DIR}/SOURCE_IDENTITY.txt"
  finalize_pre_docker_infrastructure_failure "cargo_lock_pre_docker_mismatch" 4 \
    "Cargo.lock SHA-256 mismatch BEFORE Docker (expected ${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}, observed ${CARGO_LOCK_BEFORE})"
fi

{
  echo "evidence_schema_version=1"
  echo "run_id=${RUN_ID}"
  echo "status=OK"
  echo "grok_build_url=${EFFECTIVE_GROK_BUILD_URL}"
  echo "grok_build_commit_expected=${EFFECTIVE_GROK_BUILD_COMMIT}"
  echo "grok_build_commit_observed=${SRC_HEAD}"
  echo "grok_build_detached_head=${GB_DETACHED}"
  echo "grok_build_clean_status_porcelain=${SRC_STATUS}"
  echo "cargo_lock_sha256_observed=${CARGO_LOCK_BEFORE}"
  echo "cargo_lock_sha256_expected=${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
} > "${EVIDENCE_DIR}/SOURCE_IDENTITY.txt"

{
  echo "evidence_schema_version=1"
  echo "status=OK"
  echo "=== grok_build_source_acquisition ==="
  echo "utc_grok_build_start=${GB_CLONE_START}"
  echo "utc_grok_build_end=${GB_CLONE_END}"
  echo "grok_build_url=${EFFECTIVE_GROK_BUILD_URL}"
  echo "grok_build_commit_requested=${EFFECTIVE_GROK_BUILD_COMMIT}"
  echo "grok_build_commit_observed=${SRC_HEAD}"
  echo "grok_build_clone_command=git clone ${EFFECTIVE_GROK_BUILD_URL} <work-root>/grok-build-src"
  echo "grok_build_checkout_command=git -C <work-root>/grok-build-src checkout --detach ${EFFECTIVE_GROK_BUILD_COMMIT}"
  echo "grok_build_detached_head=${GB_DETACHED}"
  echo "grok_build_clean_tree=$([[ -z "${SRC_STATUS}" ]] && echo yes || echo no)"
  echo "fresh_clones=yes"
  echo "owner_caches_used=no"
  echo "status=OK"
} >> "${EVIDENCE_DIR}/SOURCE_ACQUISITION.txt"

# Identity closure complete (RC4B-004): package tag exists + raw type=tag +
# resolves to one commit + package detached/HEAD/clean + Grok Build
# detached/HEAD/clean + pre-Docker Cargo.lock match. Only now may Docker CLI
# run (metadata first; pull/run follow later steps).
mark_stage "step13b_identity_gate_close_and_docker_metadata"
close_identity_gate
record_docker_environment_metadata

# ---------------------------------------------------------------------------
# STEP 14: Isolated writable directories + host/container clean target proof
# ---------------------------------------------------------------------------
mark_stage "step14_isolated_directory_setup"
for _managed_dir in "${CARGO_HOME_DIR}" "${CARGO_TARGET_DIR}" "${BOOTSTRAP_CARGO_TARGET_DIR}" "${DOTSLASH_CACHE_DIR}" "${HOME_DIR}" "${BOOTSTRAP_DIR}" "${TMP_DIR}"; do
  safe_reset_managed_path "${_managed_dir}"
done
mkdir -p "${CARGO_HOME_DIR}" "${CARGO_TARGET_DIR}" "${BOOTSTRAP_CARGO_TARGET_DIR}" "${DOTSLASH_CACHE_DIR}" "${HOME_DIR}" "${BOOTSTRAP_DIR}" "${TMP_DIR}"

mark_stage "step14_clean_target_proof"
TARGET_CREATED_UTC="$(utc_now)"
TARGET_LISTING="$(ls -la "${CARGO_TARGET_DIR}" 2>&1 || true)"
TARGET_FIND="$(find "${CARGO_TARGET_DIR}" -mindepth 1 -print 2>/dev/null || true)"
TARGET_COUNT="$(find "${CARGO_TARGET_DIR}" -mindepth 1 | wc -l | tr -d ' ')"

{
  echo "evidence_schema_version=1"
  echo "status=CHECKED"
  # Host/container-scoped fields (RC3B-014): the container preserves these
  # exact key names via its own read_kv() fallback and appends its own
  # container_prebootstrap / container_precargo sections below.
  echo "target_path_host=${CARGO_TARGET_DIR}"
  echo "proof_utc_host=${TARGET_CREATED_UTC}"
  echo "observed_entry_count_host=${TARGET_COUNT}"
  echo "required_entry_count=0"
  echo "--- ls -la (host) ---"
  echo "${TARGET_LISTING}"
  echo "--- find (host) ---"
  echo "${TARGET_FIND}"
} > "${EVIDENCE_DIR}/CLEAN_TARGET_PROOF.txt"

if [[ "${TARGET_COUNT}" != "0" ]]; then
  finalize_pre_docker_infrastructure_failure "host_pre_build_target_not_empty" 5 \
    "Host pre-build target directory not empty (observed_entry_count_host=${TARGET_COUNT})"
fi

# ---------------------------------------------------------------------------
# STEP 15: Docker image pull — FATAL on nonzero exit; never fall back to a
# cached image. Writes IMAGE_IDENTITY.txt (BEGIN/END_SCHEMA_BLOCK, RC3B-006).
# ---------------------------------------------------------------------------
write_image_identity_block() {
  {
    echo "BEGIN_SCHEMA_BLOCK IMAGE_IDENTITY"
    echo "evidence_schema_version=1"
    echo "status=${II_STATUS}"
    echo "failure_stage=${II_FAILURE_STAGE:-NOT_APPLICABLE}"
    echo "requested_image=${EFFECTIVE_RUST_IMAGE}"
    echo "requested_digest=${REQUESTED_DIGEST:-NONE_PARSED}"
    echo "pull_command=${DOCKER_PULL_CMD}"
    echo "pull_exit_code=${IMAGE_PULL_EXIT}"
    echo "inspect_image_id_command=${II_INSPECT_ID_CMD:-NOT_APPLICABLE}"
    echo "inspect_image_id_exit_code=${II_INSPECT_ID_EC:-NOT_APPLICABLE}"
    echo "image_id=${II_IMAGE_ID:-NOT_APPLICABLE}"
    echo "inspect_repo_digests_command=${II_INSPECT_REPODIGESTS_CMD:-NOT_APPLICABLE}"
    echo "inspect_repo_digests_exit_code=${II_INSPECT_REPODIGESTS_EC:-NOT_APPLICABLE}"
    echo "repo_digests=${II_REPO_DIGESTS:-NOT_APPLICABLE}"
    echo "inspect_os_command=${II_INSPECT_OS_CMD:-NOT_APPLICABLE}"
    echo "inspect_os_exit_code=${II_INSPECT_OS_EC:-NOT_APPLICABLE}"
    echo "observed_os=${II_IMAGE_OS:-NOT_APPLICABLE}"
    echo "inspect_architecture_command=${II_INSPECT_ARCH_CMD:-NOT_APPLICABLE}"
    echo "inspect_architecture_exit_code=${II_INSPECT_ARCH_EC:-NOT_APPLICABLE}"
    echo "observed_architecture=${II_IMAGE_ARCH:-NOT_APPLICABLE}"
    echo "observed_platform=${II_IMAGE_PLATFORM:-NOT_APPLICABLE}"
    echo "image_id_available=${II_IMAGE_ID_AVAILABLE:-no}"
    echo "digest_match_expected=${II_DIGEST_MATCH:-no}"
    echo "platform_match_expected=${II_PLATFORM_MATCH:-no}"
    echo "proceeded_to_inspect_or_run=${II_PROCEEDED:-NO}"
    echo "cached_image_fallback_used=NO"
    echo "END_SCHEMA_BLOCK"
    echo "# --- non-schema auxiliary IMAGE_IDENTITY context (human review only) ---"
    echo "# pull_utc_start=${IMAGE_PULL_UTC_START:-NOT_APPLICABLE}"
    echo "# pull_utc_end=${IMAGE_PULL_UTC_END:-NOT_APPLICABLE}"
    echo "# pull_stdout_file=IMAGE_PULL_STDOUT.txt"
    echo "# pull_stderr_file=IMAGE_PULL_STDERR.txt"
    echo "product_executed=NO"
    echo "ldd_used=NO"
  } > "${EVIDENCE_DIR}/IMAGE_IDENTITY.txt"
}

mark_stage "step15_image_pull"
IMAGE_PULL_UTC_START="$(utc_now)"
DOCKER_PULL_CMD="docker pull --platform linux/amd64 ${EFFECTIVE_RUST_IMAGE}"
REQUESTED_DIGEST=""
if [[ "${EFFECTIVE_RUST_IMAGE}" == *"@sha256:"* ]]; then
  REQUESTED_DIGEST="sha256:${EFFECTIVE_RUST_IMAGE##*@sha256:}"
fi

set +e
docker pull --platform linux/amd64 "${EFFECTIVE_RUST_IMAGE}" > "${EVIDENCE_DIR}/IMAGE_PULL_STDOUT.txt" 2> "${EVIDENCE_DIR}/IMAGE_PULL_STDERR.txt"
IMAGE_PULL_EXIT=$?
set -e
IMAGE_PULL_UTC_END="$(utc_now)"

if [[ "${IMAGE_PULL_EXIT}" -ne 0 ]]; then
  II_STATUS="FAILED"
  II_FAILURE_STAGE="image_pull"
  II_PROCEEDED="NO"
  write_image_identity_block
  finalize_pre_docker_infrastructure_failure "image_pull" "${IMAGE_PULL_EXIT}" \
    "docker pull failed (image pull is FATAL); refusing to proceed with a cached/local image"
fi

# ---------------------------------------------------------------------------
# STEP 16: Image identity enforcement — must pass BEFORE docker run
# ---------------------------------------------------------------------------
mark_stage "step16_image_identity_enforcement"
II_PROCEEDED="YES"
II_INSPECT_ID_CMD="docker inspect --format {{.Id}} ${EFFECTIVE_RUST_IMAGE}"
II_INSPECT_REPODIGESTS_CMD="docker inspect --format {{json .RepoDigests}} ${EFFECTIVE_RUST_IMAGE}"
II_INSPECT_OS_CMD="docker inspect --format {{.Os}} ${EFFECTIVE_RUST_IMAGE}"
II_INSPECT_ARCH_CMD="docker inspect --format {{.Architecture}} ${EFFECTIVE_RUST_IMAGE}"

set +e
II_IMAGE_ID="$(docker inspect --format '{{.Id}}' "${EFFECTIVE_RUST_IMAGE}" 2>/dev/null)"
II_INSPECT_ID_EC=$?
II_REPO_DIGESTS="$(docker inspect --format '{{json .RepoDigests}}' "${EFFECTIVE_RUST_IMAGE}" 2>/dev/null)"
II_INSPECT_REPODIGESTS_EC=$?
II_IMAGE_OS="$(docker inspect --format '{{.Os}}' "${EFFECTIVE_RUST_IMAGE}" 2>/dev/null)"
II_INSPECT_OS_EC=$?
II_IMAGE_ARCH="$(docker inspect --format '{{.Architecture}}' "${EFFECTIVE_RUST_IMAGE}" 2>/dev/null)"
II_INSPECT_ARCH_EC=$?
set -e

[[ -z "${II_IMAGE_ID}" ]] && II_IMAGE_ID="UNKNOWN"
[[ -z "${II_REPO_DIGESTS}" ]] && II_REPO_DIGESTS="UNKNOWN"
[[ -z "${II_IMAGE_OS}" ]] && II_IMAGE_OS="UNKNOWN"
[[ -z "${II_IMAGE_ARCH}" ]] && II_IMAGE_ARCH="UNKNOWN"
II_IMAGE_PLATFORM="${II_IMAGE_OS}/${II_IMAGE_ARCH}"

II_IMAGE_ID_AVAILABLE="no"
[[ "${II_INSPECT_ID_EC}" -eq 0 && "${II_IMAGE_ID}" != "UNKNOWN" && -n "${II_IMAGE_ID}" ]] && II_IMAGE_ID_AVAILABLE="yes"

II_DIGEST_MATCH="no"
if [[ -n "${REQUESTED_DIGEST}" && "${II_INSPECT_REPODIGESTS_EC}" -eq 0 && "${II_REPO_DIGESTS}" == *"${REQUESTED_DIGEST}"* ]]; then
  II_DIGEST_MATCH="yes"
fi

II_PLATFORM_MATCH="no"
if [[ "${II_INSPECT_OS_EC}" -eq 0 && "${II_INSPECT_ARCH_EC}" -eq 0 && "${II_IMAGE_OS}" == "linux" && "${II_IMAGE_ARCH}" == "amd64" ]]; then
  II_PLATFORM_MATCH="yes"
fi

# status=OK is gated on EVERY identity sub-check passing (RC3B-006): a
# partial pass (e.g. platform ok, digest mismatched) must never read OK.
if [[ "${II_IMAGE_ID_AVAILABLE}" == "yes" && "${II_DIGEST_MATCH}" == "yes" && "${II_PLATFORM_MATCH}" == "yes" ]]; then
  II_STATUS="OK"
  II_FAILURE_STAGE="NOT_APPLICABLE"
else
  II_STATUS="FAILED"
  if [[ "${II_IMAGE_ID_AVAILABLE}" != "yes" ]]; then
    II_FAILURE_STAGE="image_inspect_id"
  elif [[ "${II_DIGEST_MATCH}" != "yes" ]]; then
    II_FAILURE_STAGE="image_inspect_digest"
  else
    II_FAILURE_STAGE="image_inspect_platform"
  fi
fi
write_image_identity_block

if [[ "${II_STATUS}" != "OK" ]]; then
  finalize_pre_docker_infrastructure_failure "image_identity_enforcement" 8 \
    "Image identity enforcement failed (image_id_available=${II_IMAGE_ID_AVAILABLE} digest_match_expected=${II_DIGEST_MATCH} platform_match_expected=${II_PLATFORM_MATCH}); refusing to run the container"
fi

# ---------------------------------------------------------------------------
# STEP 17: Docker invocation — structured mount plan (RC4B-010 Phase 2B).
# No broad WORK_ROOT -> /work writable mount. Validate before docker run.
# ---------------------------------------------------------------------------
mark_stage "step17_docker_run"
DOCKER_STDOUT="${EVIDENCE_DIR}/CONTAINER_STDOUT.txt"
DOCKER_STDERR="${EVIDENCE_DIR}/CONTAINER_STDERR.txt"

record_pre_docker_source_integrity_snapshot
build_canonical_mount_plan
validate_mount_plan
build_docker_mount_argv

declare -a DOCKER_RUN_ARGV=(
  run --rm
  --platform linux/amd64
  --network bridge
)
DOCKER_RUN_ARGV+=("${DOCKER_MOUNT_ARGV[@]}")
DOCKER_RUN_ARGV+=(
  -e HOME=/work/home
  -e CARGO_HOME=/work/cargo-home
  -e CARGO_TARGET_DIR=/work/cargo-target
  -e CARGO_INCREMENTAL=0
  -e DOTSLASH_CACHE=/work/dotslash-cache
  -e TMPDIR=/work/tmp
  -e PATH=/work/cargo-home/bin:/usr/local/cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
  -e RUN_ID="${RUN_ID}"
  -e GROK_BUILD_COMMIT="${EFFECTIVE_GROK_BUILD_COMMIT}"
  -e EXPECTED_CARGO_LOCK_SHA256="${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
  -e CANONICAL_BUILD_CMD="${EFFECTIVE_BUILD_CMD}"
  -e EXPECTED_RUSTC_VERSION="${EFFECTIVE_EXPECTED_RUSTC_VERSION}"
  -e EXPECTED_DOTSLASH_VERSION="${EFFECTIVE_EXPECTED_DOTSLASH_VERSION}"
  -e RUST_IMAGE="${EFFECTIVE_RUST_IMAGE}"
  -w /src
  "${EFFECTIVE_RUST_IMAGE}"
  bash /witness/container_narrow_build.sh
)

DOCKER_STARTED_UTC="$(utc_now)"
DOCKER_STARTED_EPOCH="$(date +%s)"
set +e
docker "${DOCKER_RUN_ARGV[@]}" \
  >"${DOCKER_STDOUT}" 2>"${DOCKER_STDERR}"
DOCKER_EXIT=$?
set -e
DOCKER_FINISHED_UTC="$(utc_now)"
DOCKER_FINISHED_EPOCH="$(date +%s)"

# ---------------------------------------------------------------------------
# STEP 18: Container outcome parsing — Phase 3D complete tuple ingestion.
# Exactly one terminal `outcome=` must be present with a consistent tuple.
# Missing/invalid results fail closed via finalize_post_docker_host_failure
# without fabricating or overwriting BUILD_EXIT_CODE.txt.
# ---------------------------------------------------------------------------
# Host-observed docker start and finish are written to host-owned
# DOCKER_EXIT_CODE.txt by write_host_docker_exit_code. Container-owned
# BUILD_TIMING.txt is not rewritten. Statement equality uses this host file's
# docker_started_utc and docker_finished_utc. docker_elapsed_seconds stays
# the container value.
mark_stage "step18_container_outcome_parsing"

# Docker launch failure (exit 125): no trustworthy container result.
if [[ "${DOCKER_EXIT}" -eq 125 ]]; then
  CONTAINER_RESULT_PRESENCE="MISSING"
  CONTAINER_RESULT_VALID="NO"
  CONTAINER_RESULT_ERROR="docker_run_launch_failure_exit_125"
  HOST_INFRASTRUCTURE_STATUS="FAILED"
  finalize_post_docker_host_failure \
    "docker_run_launch_failure" 10 \
    "Docker run launch failure (exit 125); no authoritative container outcome" \
    "FAILED" "OK" "FAILED" "FAILED" "YES"
fi

parse_container_result_tuple || true

if [[ "${CONTAINER_RESULT_VALID}" != "YES" ]]; then
  HOST_INFRASTRUCTURE_STATUS="FAILED"
  # Do not invent OUTCOME=INFRASTRUCTURE_FAILURE into BUILD_EXIT_CODE.txt.
  finalize_post_docker_host_failure \
    "invalid_or_missing_container_outcome" 10 \
    "Container result tuple could not be authoritatively ingested (reason=${CONTAINER_RESULT_ERROR}); refusing to reconstruct or overwrite container outcome" \
    "FAILED" "OK" "FAILED" "FAILED" "YES"
else
  OUTCOME="${PARSED_CONTAINER_OUTCOME}"
  FAILURE_STAGE="${PARSED_FAILURE_STAGE:-NOT_RECORDED}"
  CARGO_STARTED="${PARSED_CARGO_STARTED}"
  write_host_docker_exit_code
  # Host ingestion record for valid tuples; always preliminary_success_eligible=NO.
  HOST_INFRASTRUCTURE_STATUS="OK"
  HOST_SOURCE_INTEGRITY_STATUS="OK"
  HOST_POST_BUILD_INTEGRITY_STATUS="OK"
  HOST_EVIDENCE_COMPLETENESS_STATUS="INCOMPLETE"
  write_host_outcome_ingestion_record "OK" || \
    finalize_post_docker_host_failure \
      "host_outcome_ingestion_write_failed" 10 \
      "Valid container tuple parsed but HOST_OUTCOME_INGESTION.txt could not be written" \
      "FAILED" "OK" "FAILED" "FAILED" "YES"
fi

# ---------------------------------------------------------------------------
# STEP 19: Cargo.lock direct enforcement AFTER Docker + POST_BUILD_INTEGRITY
# ---------------------------------------------------------------------------
mark_stage "step19_post_build_integrity"
SRC_HEAD_AFTER="$(git -C "${SRC_DIR}" rev-parse HEAD)"
SRC_STATUS_AFTER="$(git -C "${SRC_DIR}" status --porcelain)"
CARGO_LOCK_AFTER="$(sha256_of "${SRC_DIR}/Cargo.lock")"

SOURCE_HEAD_UNCHANGED="no"
[[ "${SRC_HEAD_AFTER}" == "${SRC_HEAD}" ]] && SOURCE_HEAD_UNCHANGED="yes"

# Blank porcelain output is explicitly normalized before yes/no classification
# (RC3B-019): an empty string means clean (`yes`), never left ambiguous.
SOURCE_CLEAN_AFTER="yes"
if [[ -n "${SRC_STATUS_AFTER}" ]]; then
  SOURCE_CLEAN_AFTER="no"
fi
SOURCE_CLEAN_BEFORE="yes"
if [[ -n "${SRC_STATUS}" ]]; then
  SOURCE_CLEAN_BEFORE="no"
fi

CARGO_LOCK_UNCHANGED="no"
[[ "${CARGO_LOCK_AFTER}" == "${CARGO_LOCK_BEFORE}" ]] && CARGO_LOCK_UNCHANGED="yes"

CARGO_LOCK_POST_MATCHES_EXPECTED="no"
[[ "${CARGO_LOCK_AFTER}" == "${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}" ]] && CARGO_LOCK_POST_MATCHES_EXPECTED="yes"

{
  echo "evidence_schema_version=1"
  echo "status=CHECKED"
  echo "stage=post_docker"
  echo "cargo_lock_sha256_expected=${EFFECTIVE_EXPECTED_CARGO_LOCK_SHA256}"
  echo "cargo_lock_sha256_before=${CARGO_LOCK_BEFORE}"
  echo "cargo_lock_sha256_after=${CARGO_LOCK_AFTER}"
  echo "cargo_lock_unchanged=${CARGO_LOCK_UNCHANGED}"
  echo "cargo_lock_post_matches_expected=${CARGO_LOCK_POST_MATCHES_EXPECTED}"
  echo "source_head_before=${SRC_HEAD}"
  echo "source_head_after=${SRC_HEAD_AFTER}"
  echo "source_head_unchanged=${SOURCE_HEAD_UNCHANGED}"
  echo "source_clean_after=${SOURCE_CLEAN_AFTER}"
} >> "${EVIDENCE_DIR}/CARGO_LOCK_INTEGRITY.txt"

# evidence_inventory_complete is ALWAYS "no" from this automated host run.
# Phase 4-S3 non-circular sequence: required final structural inputs must be
# present and completeness fields finalized BEFORE the final manifest is
# generated exactly once; the evidence tree is then immutable for validation.
# The four-field gate below is computed and disclosed, but will always read
# "no" at this automated stage — that is expected and is not itself a build defect.
EVIDENCE_INVENTORY_COMPLETE="no"

FULL_INTEGRITY_GATE_ALL_FOUR_YES="no"
if [[ "${SOURCE_HEAD_UNCHANGED}" == "yes" && "${CARGO_LOCK_UNCHANGED}" == "yes" && "${CARGO_LOCK_POST_MATCHES_EXPECTED}" == "yes" && "${EVIDENCE_INVENTORY_COMPLETE}" == "yes" ]]; then
  FULL_INTEGRITY_GATE_ALL_FOUR_YES="yes"
fi

# Technical post-build integrity (three automatable fields only) — this is
# what gates the HOST script's own FINAL_EXIT_CODE below. The full four-field
# gate (including evidence_inventory_complete) is a separate, later Witness
# responsibility per WITNESS_CLASSIFICATION.md's PASS checklist.
POST_BUILD_INTEGRITY_OK="yes"
if [[ "${SOURCE_HEAD_UNCHANGED}" != "yes" || "${CARGO_LOCK_UNCHANGED}" != "yes" || "${CARGO_LOCK_POST_MATCHES_EXPECTED}" != "yes" || "${SOURCE_CLEAN_AFTER}" != "yes" ]]; then
  POST_BUILD_INTEGRITY_OK="no"
fi

# Phase 2B: HEAD or clean-tree drift after Docker is an integrity failure and
# must not leave a PASS-capable / successful package outcome accepted.
# Phase 3D: preserve valid container BUILD_EXIT_CODE.txt; record host source
# integrity separately; route through centralized host finalizer.
enforce_post_docker_source_integrity_boundary "${SOURCE_HEAD_UNCHANGED}" "${SOURCE_CLEAN_AFTER}"
if [[ "${SOURCE_HEAD_UNCHANGED}" != "yes" || "${SOURCE_CLEAN_AFTER}" != "yes" ]]; then
  HOST_SOURCE_INTEGRITY_STATUS="FAILED"
  HOST_POST_BUILD_INTEGRITY_STATUS="FAILED"
  HOST_EVIDENCE_COMPLETENESS_STATUS="FAILED"
  # Allow host-owned ingestion update after any earlier OK write.
  HOST_OUTCOME_INGESTION_WRITTEN="NO"
  HOST_OUTCOME_INGESTION_FINGERPRINT=""
  finalize_post_docker_host_failure \
    "post_docker_source_integrity" 9 \
    "Post-Docker source HEAD or clean-tree integrity failure" \
    "${HOST_INFRASTRUCTURE_STATUS:-OK}" "FAILED" "FAILED" "FAILED" "YES"
fi

ARTIFACT_PATH="${CARGO_TARGET_DIR}/debug/xai-grok-pager"
ARTIFACT_EXISTS="no"
[[ -f "${ARTIFACT_PATH}" ]] && ARTIFACT_EXISTS="yes"

# Phase 3E: centralized host POST_BUILD finalization — status=OK iff
# post_build_integrity_ok=yes; otherwise FAILED. Never unconditional OK.
if [[ "${SOURCE_HEAD_UNCHANGED}" == "yes" && "${CARGO_LOCK_UNCHANGED}" == "yes" ]]; then
  SOURCE_OR_LOCK_CHANGED="no"
else
  SOURCE_OR_LOCK_CHANGED="yes"
fi
write_host_post_build_integrity_record || \
  finalize_post_docker_host_failure \
    "post_build_integrity_write_failed" 10 \
    "Host POST_BUILD_INTEGRITY.txt could not be written after technical gate" \
    "${HOST_INFRASTRUCTURE_STATUS:-OK}" "${HOST_SOURCE_INTEGRITY_STATUS:-OK}" "FAILED" "FAILED" "YES"

# Refresh HOST_OUTCOME_INGESTION so post_build_integrity_status matches final
# POST_BUILD. preliminary_success_eligible remains NO.
INGESTION_SYNC_STATUS="FAILED"
if [[ "${CONTAINER_RESULT_VALID}" == "YES" ]]; then
  INGESTION_SYNC_STATUS="OK"
fi
sync_host_outcome_ingestion_post_build_status "${INGESTION_SYNC_STATUS}" || \
  finalize_post_docker_host_failure \
    "host_outcome_ingestion_post_build_sync_failed" 10 \
    "HOST_OUTCOME_INGESTION.txt could not be refreshed after POST_BUILD finalization" \
    "${HOST_INFRASTRUCTURE_STATUS:-FAILED}" "${HOST_SOURCE_INTEGRITY_STATUS:-OK}" "FAILED" "FAILED" "YES"

# ---------------------------------------------------------------------------
# STEP 20: Closed auxiliary-file inventory check (RC3B-021)
# ---------------------------------------------------------------------------
enforce_closed_aux_inventory() {
  mark_stage "step20_closed_aux_inventory_check"
  local -a allowed=("${MANDATORY_EVIDENCE_FILES[@]}" "${ALLOWED_AUX_EVIDENCE_FILES[@]}" "${DEVIATIONS_FILE_NAME}")
  local f base is_allowed a
  while IFS= read -r f; do
    base="$(basename "${f}")"
    # Nested relative paths are permitted under recursive total manifest closure;
    # the inventory helper lists and hashes them. Top-level closed inventory remains.
    case "${f}" in
      "${EVIDENCE_DIR}"/*/*)
        continue
        ;;
    esac
    is_allowed=0
    for a in "${allowed[@]}"; do
      if [[ "${base}" == "${a}" ]]; then
        is_allowed=1
        break
      fi
    done
    if [[ "${is_allowed}" -ne 1 ]]; then
      abort 11 "Unlisted evidence file violates the closed aux-file allow-list: ${base} (allowed aux files are: ${ALLOWED_AUX_EVIDENCE_FILES[*]})"
    fi
  done < <(find "${EVIDENCE_DIR}" -type f -print)
}
enforce_closed_aux_inventory

# ---------------------------------------------------------------------------
# STEP 21: Manifest lifecycle — preliminary manifest via recursive inventory helper.
# RC6-R3 FM-C order (Pi conformance):
#   1) finalize every manifest-covered evidence file (including HOST_RUN_METADATA)
#   2) generate EVIDENCE_MANIFEST.sha256
#   3) compute final_manifest_sha256 and write WEAVER_FORGE_FINAL_BINDING.txt
#   4) invoke validator only after final binding (writes outside EVIDENCE_DIR)
# No manifest-covered evidence may be mutated after step 2.
# ---------------------------------------------------------------------------
mark_stage "step21_manifest_generation"
# Record seal-ready HOST_RUN_METADATA before manifest bytes are generated.
append_host_run_metadata_entry "preliminary_manifest_generated" \
  "manifest_generation=preliminary;recorded_before_manifest_bytes=yes;final_outcome=${OUTCOME};final_failure_stage=${FAILURE_STAGE};final_verdict_ceiling=${VERDICT_CEILING};final_post_build_integrity_ok=${POST_BUILD_INTEGRITY_OK};final_full_integrity_gate_all_four_yes=${FULL_INTEGRITY_GATE_ALL_FOUR_YES}"
append_host_run_metadata_entry "final_binding_written" \
  "final_binding=${FINAL_BINDING_FILE_NAME};tag_object_id=${WF_TAG_OBJECT_ID};recorded_before_manifest_bytes=yes;write_follows_manifest=yes"
HOST_EVIDENCE_PHASE="SEALING"
{
  # Prefer the committed Python inventory helper for recursive fail-closed
  # enumeration, RC6-R4 empty-directory rejection, typed nested-class
  # authorization, and deterministic SHA-256 manifest generation.
  _inv_py="$(command -v python3 || command -v python || true)"
  _inv_script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/evidence_inventory.py"
  if [[ -n "${_inv_py}" && -f "${_inv_script}" ]]; then
    if ! "${_inv_py}" "${_inv_script}" --write-manifest --enforce-active-nested-classes "${EVIDENCE_DIR}"; then
      abort 11 "preliminary manifest generation via evidence_inventory.py failed (empty directory, unauthorized nested file, or inventory error)"
    fi
  else
    abort 11 "evidence_inventory.py unavailable; RC6-R4 requires the Python inventory helper for empty-directory and typed nested-class enforcement"
  fi
}
# RC6-R3: final binding after successful preliminary manifest (not on R2 incomplete paths).
# FINAL_BINDING is excluded from the manifest; HOST_RUN_METADATA must not be appended after this.
HOST_EVIDENCE_PHASE="MANIFEST_READY"
if ! write_weaver_forge_final_binding; then
  abort 11 "WEAVER_FORGE_FINAL_BINDING.txt write failed after preliminary manifest"
fi

# ---------------------------------------------------------------------------
# STEP 21b (Phase 3F-B): host-preliminary validator after final binding.
# Captures stdout/stderr + VALIDATOR_RESULT outside EVIDENCE_DIR. Does not
# modify evidence after invocation. Not invoked from failure finalizers.
# ---------------------------------------------------------------------------
HOST_EVIDENCE_PHASE="SEALED"
mark_stage "step21b_host_preliminary_validator"
HOST_EVIDENCE_PHASE="VALIDATING"
PRELIMINARY_SUCCESS_ELIGIBLE="NO"
invoke_host_preliminary_validator || true
HOST_EVIDENCE_PHASE="CONSUMED"
# Always reaffirm eligibility remains NO regardless of structural PASS.
PRELIMINARY_SUCCESS_ELIGIBLE="NO"
if ! evaluate_host_automated_structural_gate; then
  HOST_VALIDATOR_GATE_OK="no"
  write_host_package_incomplete_marker "incomplete_terminal_evidence" NONE "${CURRENT_STAGE}" || true
  # Refresh host-owned result with the gate failure reason when a record exists.
  if [[ -n "${VALIDATOR_RESULT_PATH:-}" ]]; then
    write_host_validator_result_record || true
  fi
fi
PRELIMINARY_SUCCESS_ELIGIBLE="NO"

# ---------------------------------------------------------------------------
# STEP 22: Summary + exit code
# ---------------------------------------------------------------------------
mark_stage "step22_summary_and_exit"
# Phase 3F-B: host exit 0 requires the complete Pi-adjudicated automated gate
# (Docker/outcome/HOST_OUTCOME/POST_BUILD + validator exit 0 + exact structural
# PASS + fresh VALIDATOR_RESULT bindings). Exit 0 means only automated host
# package structural validation succeeded — not final success eligibility and
# not Independent Witness PASS. preliminary_success_eligible remains NO.
FINAL_EXIT_CODE="${VALIDATOR_GATE_EXIT_CODE}"
if [[ "${HOST_VALIDATOR_GATE_OK}" == "yes" ]]; then
  FINAL_EXIT_CODE=0
elif [[ "${POST_BUILD_INTEGRITY_OK}" != "yes" ]]; then
  FINAL_EXIT_CODE=9
elif [[ "${DOCKER_EXIT}" != "0" && -n "${DOCKER_EXIT}" ]]; then
  FINAL_EXIT_CODE="${DOCKER_EXIT}"
fi

echo "--- Witness host summary (conservative) ---"
echo "package_version=${PACKAGE_VERSION}"
echo "run_id=${RUN_ID}"
echo "canonical_run=$([[ "${NONCANONICAL_RUN}" -eq 1 ]] && echo NO || echo YES)"
echo "verdict_ceiling=${VERDICT_CEILING}"
echo "weaver_forge_tag=${EFFECTIVE_WEAVER_FORGE_TAG}"
echo "weaver_forge_commit=${WF_HEAD}"
echo "grok_build_commit=${EFFECTIVE_GROK_BUILD_COMMIT}"
echo "docker_exit_code=${DOCKER_EXIT}"
echo "outcome=${OUTCOME}"
echo "failure_stage=${FAILURE_STAGE}"
echo "artifact_exists=${ARTIFACT_EXISTS}"
echo "post_build_integrity_ok=${POST_BUILD_INTEGRITY_OK}"
echo "full_integrity_gate_all_four_yes=${FULL_INTEGRITY_GATE_ALL_FOUR_YES} (evidence_inventory_complete is always 'no' from an automated host run; completeness may become yes only after required final structural inputs and non-circular completeness finalization preceding the final manifest)"
echo "preliminary_success_eligible=${PRELIMINARY_SUCCESS_ELIGIBLE}"
echo "host_validator_gate_ok=${HOST_VALIDATOR_GATE_OK}"
echo "validator_process_exit_code=${VALIDATOR_PROCESS_EXIT_CODE}"
echo "validator_structural_pass=${VALIDATOR_STRUCTURAL_PASS}"
echo "validator_result_path=${VALIDATOR_RESULT_PATH}"
echo "evidence_dir=${EVIDENCE_DIR}"
echo "product_executed=NO (orchestrator)"
echo "ldd_used=NO (orchestrator)"
echo "host_exit_0_meaning=AUTOMATED HOST PACKAGE STRUCTURAL VALIDATION SUCCEEDED (not final success eligibility; not Independent Witness PASS)"
echo "Validator stdout/stderr and VALIDATOR_RESULT.txt are captured OUTSIDE the evidence directory."
echo "Submit evidence per WITNESS_SUBMISSION.md after redaction review and manifest finalization."

HOST_TERMINAL_HANDLED="YES"
exit "${FINAL_EXIT_CODE}"
}

# Standard Bash sourced-file detection: sourcing defines helpers only.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  run_witness_narrow_build_main "$@"
fi
