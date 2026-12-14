#!/usr/bin/env bash
# ============================================================
# CloudShield v2 · L7 — Admission control proofs (run by the pipeline)
# ============================================================
# Sends four Pods to the API server with `--dry-run=server`: the request goes
# through the full admission chain (Kyverno webhooks included) but nothing is
# persisted. This is exactly what a manual `kubectl apply` would hit.
#
#   T1  unsigned image (upstream Juice Shop, same bytes, pinned by digest) -> DENIED
#   T2  signed image but running as root                                  -> DENIED
#   T3  tag :latest and no resource limits                                -> DENIED
#   T4  signed image + hardened spec (what the pipeline deploys)          -> ADMITTED
#
# Any unexpected result exits 1 (fail-closed): if Kyverno stops enforcing,
# the pipeline turns red. Output is written to admission-tests.log (artifact).
#
# Usage: SIGNED_REF=ghcr.io/...@sha256:... UNSIGNED_REF=docker.io/...@sha256:... \
#        scripts/admission-tests.sh
# ------------------------------------------------------------
set -uo pipefail

: "${SIGNED_REF:?SIGNED_REF (signed GHCR digest) is required}"
: "${UNSIGNED_REF:?UNSIGNED_REF (upstream digest, not signed by us) is required}"
NS="${NS:-juice-shop}"
LOG="${LOG:-admission-tests.log}"
FAILED=0

: > "$LOG"
log() { echo "$*" | tee -a "$LOG"; }

# pod <name> <image> <runAsUser> <runAsNonRoot> <with_limits>
pod() {
  local limits=""
  if [ "$5" = "yes" ]; then
    limits='
      resources:
        limits: {cpu: "100m", memory: "128Mi"}'
  fi
  cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $1
  namespace: $NS
  labels: {app: admission-test}
spec:
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: $4
    runAsUser: $3
    seccompProfile: {type: RuntimeDefault}
  containers:
    - name: app
      image: $2$limits
      securityContext:
        allowPrivilegeEscalation: false
        capabilities: {drop: ["ALL"]}
EOF
}

# expect <DENIED|ADMITTED> <test id> <description> <pod yaml>
expect() {
  local want="$1" id="$2" desc="$3" yaml="$4" out rc
  out=$(echo "$yaml" | kubectl apply --dry-run=server -f - 2>&1); rc=$?
  local got="ADMITTED"; [ $rc -ne 0 ] && got="DENIED"
  log ""
  log "[$id] $desc"
  log "     expected: $want | got: $got"
  log "     api-server: $(echo "$out" | tr '\n' ' ' | cut -c1-600)"
  if [ "$got" = "$want" ]; then
    log "     RESULT: PASS"
  else
    log "     RESULT: FAIL"
    FAILED=1
  fi
}

log "CloudShield admission control proofs - $(date -u +%FT%TZ)"
log "signed   : $SIGNED_REF"
log "unsigned : $UNSIGNED_REF"
kubectl get imagevalidatingpolicies.policies.kyverno.io,validatingpolicies.policies.kyverno.io -o wide 2>&1 | tee -a "$LOG"

expect DENIED   T1 "Unsigned image (upstream, not signed by CloudShield)" \
  "$(pod t1-unsigned "$UNSIGNED_REF" 65532 true yes)"
expect DENIED   T2 "Signed image, but runs as root (runAsUser 0)" \
  "$(pod t2-root "$SIGNED_REF" 0 false yes)"
expect DENIED   T3 "Image by tag :latest, no resource limits" \
  "$(pod t3-latest docker.io/bkimminich/juice-shop:latest 65532 true no)"
expect ADMITTED T4 "Signed digest + hardened spec (pipeline path)" \
  "$(pod t4-signed "$SIGNED_REF" 65532 true yes)"

log ""
if [ $FAILED -eq 0 ]; then
  log "ALL ADMISSION PROOFS PASSED"
else
  log "ADMISSION CONTROL NOT BEHAVING AS EXPECTED - failing the pipeline"
fi
exit $FAILED
