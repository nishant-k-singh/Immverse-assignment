# Note: Local Canary Trigger vs. Production GitOps Sync

## Why Local Evidence Used `kubectl argo rollouts set image`

During the first local canary test (`evidence/01-deploy-under-load-attempt1.txt`), running `helm upgrade app ...` failed under **Helm v4 Server-Side Apply** with field-ownership conflicts:

- `rollouts-controller` owns `Service.spec.selector` on `app-api` and `app-api-canary` (it dynamically injects `rollouts-pod-template-hash` to steer traffic between stable and canary pods).
- `kube-controller-manager` (via HPA) owns `Rollout.spec.replicas` (scaling pods dynamically between `minReplicas` and `maxReplicas`).

Using `kubectl argo rollouts set image app-api api=stub-app:v2 -n app-local` updates **only** the container image field — avoiding those ownership conflicts and matching the single-field mutation a real GitOps promotion performs.

## How the Production Pipeline Will Do It (GitOps Pull Model)

In production, humans and CI do **not** run `kubectl argo rollouts set image` directly against clusters:

1. CI builds the container once, scans (Trivy), generates an SBOM (Syft), signs (Cosign), pushes to ECR, and captures the immutable `sha256:...` digest.
2. CI opens/commits a digest-only update to `applications/platform-app/envs/<stage>/values.yaml` (`image.digest: "sha256:..."`).
3. **Argo CD** watches Git and syncs the Helm chart into the target namespace/cluster.
4. The Argo CD `Application` manifest declares `ignoreDifferences` so Argo CD never fights live controllers over dynamic fields:

```yaml
spec:
  ignoreDifferences:
    - group: argoproj.io
      kind: Rollout
      jsonPointers:
        - /spec/replicas
    - group: ""
      kind: Service
      jsonPointers:
        - /spec/selector
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - RespectIgnoreDifferences=true
```

This keeps Git as the single source of truth for the deployed **image digest**, while letting **HPA** own replica count and **Argo Rollouts** own canary Service selectors cleanly.
