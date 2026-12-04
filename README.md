# OpenCost GitOps

This repository deploys OpenCost to four Kubernetes namespaces using Argo CD and
the upstream OpenCost Helm chart. The `main` branch is the single source of
truth; environment configuration lives in `environments/<env>/values.yaml`.

## Architecture

- `argocd/project.yaml` defines the `finops-project` AppProject, the allowed
  chart and Git repositories, and the `opencost-*` destinations.
- `argocd/applicationset.yaml` generates `opencost-dev`, `opencost-sit`,
  `opencost-e2e`, and `opencost-prod` from one ApplicationSet. Each application
  uses its environment values file and a pinned OpenCost chart version.
- `dev` and `sit` automatically sync, prune, and self-heal. `e2e` and `prod`
  require a manual sync in Argo CD. All applications retain up to 10 revisions.
- Environment values set a distinct cluster ID and use the internal
  `prometheus-server.monitoring.svc:80` service.

## Initial deployment

Prerequisites: `kubectl` is configured for the destination cluster, Argo CD is
installed, and the Argo CD ApplicationSet controller is running.

Apply the project before the ApplicationSet:

```powershell
kubectl apply -f argocd/project.yaml
kubectl apply -f argocd/applicationset.yaml
```

Argo CD creates the four applications and their `opencost-*` namespaces. Check
their status with:

```powershell
kubectl get applications -n argocd
kubectl get pods -n opencost-dev
```

The Argo CD project must have permission to read this Git repository and access
the configured OpenCost chart repository.

## Promotion workflow

Promote changes in order: **DEV → SIT → E2E → PROD**. Do not create environment
branches; all environment changes are committed to `main` through pull requests.

1. Change and validate the DEV configuration in a pull request.
2. After merge, wait for Argo CD to sync DEV and verify it.
3. Use the `Promote OpenCost environment` GitHub Actions workflow
   (`Actions` → `Promote OpenCost environment` → `Run workflow`) or
   `scripts/promote.ps1` to copy the source values and chart version into the
   next environment. The target's `defaultClusterId` is retained to keep
   environment identities isolated.
4. Review and merge the generated promotion pull request. DEV and SIT sync
   automatically; manually sync E2E and PROD after their promotion PRs merge.
5. Verify the target environment before promoting to the next stage.

The promotion automation only accepts adjacent stages and proposes changes in
a pull request; it does not deploy directly. The repository must allow GitHub
Actions to create pull requests using `GITHUB_TOKEN` (the workflow requests
`contents: write` and `pull-requests: write`).

## Rollback

### Git rollback (recommended)

Revert the bad promotion commit from the current `main` in a new pull request.
The local helper checks out a rollback branch from `main`, guides the selection,
and creates the revert commit there:

```powershell
git switch main
git pull --ff-only
.\scripts\rollback.ps1
git push -u origin HEAD
```

Open a pull request for the generated rollback branch and merge it after review.
Argo CD then reconciles the reverted configuration (automatically for DEV/SIT;
manually for E2E/PROD).

Alternatively, create the revert commit manually:

```powershell
git switch -c revert/<promotion-name>
git revert <promotion-commit>
git push -u origin HEAD
```

Open a pull request for that branch; do not force-push or rewrite `main`.

### Argo CD UI rollback

Open the affected application in Argo CD, select **History and Rollback**, pick
the known-good revision, and confirm **Rollback**. This changes the live
application, not Git. To prevent automated reconciliation from immediately
restoring the current `main` state, temporarily disable auto-sync for DEV/SIT
before rolling back; re-enable it after the corrective Git revert is merged.
E2E/PROD already require manual sync. Always follow a UI rollback with a Git
revert so the repository remains the source of truth.

## Validation

Pull requests run `yamllint` over repository YAML and `kubeconform` against the
Kubernetes manifests, including the Argo CD AppProject and ApplicationSet
schemas. Promotion changes are subject to the same validation before merge.
