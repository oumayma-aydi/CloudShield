# 🛡️ CloudShield: Automated DevSecOps & K8s Pipeline

[![DevSecOps Pipeline](https://github.com/oumayma-aydi/CloudShield/actions/workflows/main.yml/badge.svg)](https://github.com/oumayma-aydi/CloudShield/actions/workflows/main.yml)

CloudShield is a modern, cloud-native CI/CD pipeline demonstrating Shift-Left Security, Infrastructure as Code (Terraform), Container Security (Trivy), and Dynamic Application Security Testing (OWASP ZAP) on a local Kubernetes cluster.

## CloudShield v2 — Signed images and Kubernetes admission control

v1 scanned the image but nothing proved that the image running in the cluster was the image that was scanned, and anyone with `kubectl` could deploy around the pipeline. v2 closes both gaps.

```
 Checkov ─► Trivy ─► sign-image ─────────────────────────────► app-deploy ───────────────────────────────► Terraform ─► ZAP
 (gate)    (scan)    push digest to GHCR                        helm install Kyverno 1.19.2 (pinned)
                     cosign sign (keyless, GitHub OIDC)         apply policies (Enforce, fail-closed)
                     syft SBOM + cosign attest (CycloneDX)      proofs T1–T4 (server dry-run)
                     cosign verify / verify-attestation         deploy ghcr.io/...@sha256:<signed digest>

 kubectl apply (manual) ──────────────► API server ──► Kyverno webhooks ──► DENIED unless signed + hardened
```

| Policy (`k8s/policies/`) | Kyverno type | Refuses |
|---|---|---|
| `verify-image-signature` | ImageValidatingPolicy | Any image not pinned by digest, not signed by `main.yml` of this repo (main or v2 branch, Fulcio + Rekor), or without a signed CycloneDX SBOM attestation |
| `restrict-pod-security` | ValidatingPolicy (CEL) | Root (`runAsNonRoot` false or `runAsUser: 0`), privilege escalation, privileged, capabilities not dropped, host namespaces, missing CPU/memory limits, image by tag (`:latest`) |

Both policies cover every namespace except the system ones (`kube-system`, `kyverno`, …), apply to Pods and, through autogen, to Deployments, StatefulSets, DaemonSets, Jobs and CronJobs. `failurePolicy: Fail`: if Kyverno is unavailable, nothing is admitted.

### Proofs produced on every run (`scripts/admission-tests.sh`, artifact `kyverno-admission-evidence`)

| Test | Request | Expected |
|---|---|---|
| T1 | Upstream Juice Shop, same bytes, pinned by digest, but not signed by CloudShield | Denied |
| T2 | Signed image, `runAsUser: 0` | Denied |
| T3 | `bkimminich/juice-shop:latest`, no limits | Denied |
| T4 | Signed digest + hardened spec | Admitted |

Any other outcome fails the pipeline, so a silent loss of enforcement turns the run red.

Manual check of the bypass:

```bash
kubectl apply -f k8s/juice-shop.yaml   # :latest from Docker Hub -> denied by Kyverno
kubectl run root-test -n juice-shop --image=busybox -- sleep 1d   # denied
```

### Control mapping

| CloudShield control | ISO/IEC 27001:2022 (Annex A) | DORA (Reg. EU 2022/2554) |
|---|---|---|
| Image signed in CI, verified at admission (Cosign + Kyverno) | A.8.32 Change management · A.8.28 Secure coding · A.5.21 ICT supply chain | Art. 9(2)–(4) integrity and protection of ICT systems · Art. 28 ICT third-party risk |
| Signed SBOM attestation | A.5.21 ICT supply chain · A.5.9 Inventory of assets | Art. 8 identification of ICT assets |
| Pod hardening enforced at admission | A.8.9 Configuration management · A.8.2 Privileged access rights | Art. 9(4)(c) least privilege / access control |
| Manual kubectl bypass blocked | A.8.32 Change management · A.5.15 Access control | Art. 9(4)(e) change management |
| Evidence artifacts per run (Rekor entries, verify output, admission log) | A.8.15 Logging | Art. 17 incident management (traceability) |

### Known limits (next steps)

- A cluster-admin can still delete the policies; protecting them (RBAC, GitOps reconciliation with Argo CD) is out of scope.
- Runtime detection (Falco), network policies (Cilium) and SLSA provenance are planned, not implemented.
