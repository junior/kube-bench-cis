# kube-bench-cis

CIS Kubernetes Benchmark versions for
[kube-bench](https://github.com/aquasecurity/kube-bench), before kube-bench
ships them. A stopgap for cluster operators: today, CIS Kubernetes Benchmark
v2.1.0, as the custom benchmark `cis-2.1.0-k8s`.

## CIS Kubernetes Benchmark v2.1.0

CIS Kubernetes Benchmark v2.1.0 adds Kubernetes 1.36 and 1.37, but
kube-bench's newest release (v0.17.0, 2026-11-30) does not ship it yet. This
repository adds it to kube-bench as `cis-2.1.0-k8s` until kube-bench ships its
own.

What it is, and what it is not:

- It is the generic CIS Kubernetes Benchmark v2.1.0, with all five sections:
  master, control plane, etcd, node and policies. On a managed cluster, where
  the provider runs the control plane, run only the node and policies checks.
- It is not one of CIS's benchmarks for a managed service. For OKE, see
  `oke-2.1.0` (in progress) in the
  [repository for Chapter 6](https://github.com/building-cloud-native-apps/chapter-6)
  of the book *Oracle Cloud Infrastructure: A Guide to Building Cloud Native
  Applications*.
- Its checks come from a kube-bench pull request that the project's
  maintainers have not reviewed yet
  ([#2168](https://github.com/aquasecurity/kube-bench/pull/2168)), with its
  author's later audit fixes. They are pinned to one commit and verified by
  SHA-256.
- It has been tested on macOS with bash 3.2 and 5.3: the pinned files download
  and match their SHA-256 sums, a wrong sum or a missing file stops it with
  nothing written, and the ConfigMap holds the installed files byte for byte.
  The offline tests pass, 16 of 16. It has not yet run on Linux or on a
  cluster.

## How it works

`kube-bench-cis.sh` reads its pins from `benchmarks/cis-2.1.0-k8s.pins`: the
benchmark's six files at the pinned commit, and kube-bench v0.17.0's main
`config.yaml`, each with its SHA-256. It downloads them, checks every sum, and
either installs them in a kube-bench configuration directory or prints them as
a ConfigMap for the Jobs. It stops if a download fails or a sum does not
match. No CIS text is stored in this repository.

The pinned commit holds the author's audit fixes and lives only on the
author's branch. If that branch goes away, the script stops with an error; it
does not fall back to the pull request's first version, which lacks the fixes.

It needs bash 3.2 or later, curl, awk, and sha256sum or shasum; the ConfigMap
step also needs kubectl.

```sh
git clone https://github.com/junior/kube-bench-cis
cd kube-bench-cis
# Any cluster: the node and policies checks, on one node
kubectl apply -f manifests/rbac.yaml
./kube-bench-cis.sh configmap cis-2.1.0-k8s | kubectl apply --server-side -f -
kubectl apply -f manifests/cis-2.1.0-k8s/job-node.yaml
kubectl -n kube-bench-cis wait --for=condition=complete job/kube-bench-node --timeout=5m
kubectl -n kube-bench-cis logs job/kube-bench-node
# A cluster that runs its own control plane: also master, control plane and etcd
kubectl apply -f manifests/cis-2.1.0-k8s/job-master.yaml
kubectl -n kube-bench-cis wait --for=condition=complete job/kube-bench-master --timeout=5m
kubectl -n kube-bench-cis logs job/kube-bench-master
# Or directly on a node that has kube-bench
./kube-bench-cis.sh install cis-2.1.0-k8s ./cfg
kube-bench run --config-dir ./cfg --benchmark cis-2.1.0-k8s --targets node,policies
# Clean up
kubectl delete namespace kube-bench-cis
kubectl delete clusterrolebinding,clusterrole kube-bench-cis
```

The Jobs run `docker.io/aquasec/kube-bench:v0.17.0` in the namespace
`kube-bench-cis`. Through the Kubernetes API, their service account can only
read pods, service accounts and RBAC objects: no Secret objects and no writes.
Checks 5.1.2 and 5.1.4 (not scored) need permission to impersonate, which
`manifests/rbac.yaml` does not grant, so those two show WARN whatever the
cluster's state; that WARN is not a finding.

The Jobs need to see the node: they share its process list (hostPID) and
mount its configuration and data paths read-only, among them
/var/lib/kubelet and /var/lib/etcd, so treat them as able to read what is on
the node. For that, `manifests/rbac.yaml` sets the `kube-bench-cis` namespace
to the privileged Pod Security level. That covers only this namespace, and the
clean-up step deletes it.

Two checks always mark the kube-bench pod itself as not compliant: 5.2.3,
because the Jobs need hostPID, and 5.1.6, because the pod needs its service
account token. Those entries are not findings. The Jobs set
`allowPrivilegeEscalation: false`, so check 5.2.6 does not mark them.

Always pass `--benchmark cis-2.1.0-k8s`: without it, kube-bench picks a
benchmark from the Kubernetes version, and for a version it does not know it
quietly falls back to an older one.

Compared with v2.0, the benchmark counts 134 checks instead of 131: node 26
instead of 25, and policies 36 instead of 34. The new ones are 4.1.11, 5.1.14
and 5.2.13. Read CIS's benchmark for what each check covers.

When kube-bench ships CIS v2.1.0 in a release, use that instead; this
repository will say so.

## Credits and licenses

- kube-bench is by Aqua Security, under the Apache License 2.0. The two Jobs
  are based on its `job-node.yaml` and `job-master.yaml` (v0.17.0); see
  [NOTICE](NOTICE).
- The v2.1.0 checks are by GitHub user tahsinrahman, in kube-bench pull
  request #2168 and the branch `fix/cis-2.1-audit-bugs`.
- The CIS Benchmarks are by the Center for Internet Security, which has not
  reviewed or endorsed this work. CIS offers them to non-members under the
  Creative Commons Attribution-NonCommercial-ShareAlike 4.0 license; read
  [CIS's terms](https://www.cisecurity.org/terms-of-use-for-non-member-cis-products)
  before you copy or share benchmark text.
- This repository's own files are under the Apache License 2.0.
