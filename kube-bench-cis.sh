#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# kube-bench-cis.sh installs a pinned CIS benchmark for kube-bench.
#
# It downloads every file that benchmarks/<benchmark>.pins lists, checks each file's SHA-256,
# and writes a kube-bench config directory, or prints it as a ConfigMap. If a download fails
# or a sum does not match, it stops and writes nothing.
#
# Needs bash 3.2 or later, curl, awk, and sha256sum or shasum. configmap also needs kubectl.

set -euo pipefail

NAMESPACE=kube-bench-cis
KNOWN_TARGETS=" master node controlplane etcd policies managedservices "
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=

cleanup() {
  if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
}
trap cleanup EXIT

die() {
  printf 'kube-bench-cis: %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage:
  kube-bench-cis.sh list                        list the benchmarks this repository pins
  kube-bench-cis.sh install <benchmark> <dir>   write a kube-bench config directory
  kube-bench-cis.sh configmap <benchmark>       print it as a ConfigMap, for manifests/

install writes <dir>/config.yaml (kube-bench's own config, with the benchmark added to its
target_mapping) and <dir>/<benchmark>/. Then, on the node:
  kube-bench run --config-dir <dir> --benchmark <benchmark> --targets <targets>

configmap prints a ConfigMap in the namespace kube-bench-cis. Apply manifests/rbac.yaml,
then the ConfigMap, then a Job from manifests/<benchmark>/.

Always pass --benchmark to kube-bench: without it, kube-bench picks a benchmark from the
Kubernetes version, and for a version it does not know it quietly falls back to an older one.
EOF
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{ print $1 }'
  else
    die "needs sha256sum or shasum"
  fi
}

# pins_of <benchmark>: print the path of the benchmark's pins file.
pins_of() {
  case $1 in
    '' | .* | *[!a-z0-9.-]*) die "not a benchmark name: '$1'" ;;
  esac
  [ -f "$HERE/benchmarks/$1.pins" ] || die "unknown benchmark '$1'; see: $0 list"
  printf '%s\n' "$HERE/benchmarks/$1.pins"
}

# targets_of <pins>: print the kube-bench targets the benchmark is mapped to.
targets_of() {
  awk '$1 == "targets" { $1 = ""; sub(/^ +/, ""); print; exit }' "$1"
}

# fetch <pins> <dir>: download every pinned file into <dir>, and check its SHA-256.
fetch() {
  local pins=$1 dir=$2 name sum url got count=0
  while read -r name sum url; do
    case $name in '' | '#'* | targets) continue ;; esac
    case $name in */* | .*) die "bad file name '$name' in $pins" ;; esac
    [ -n "$url" ] || die "no URL for '$name' in $pins"
    curl -fsSL --proto '=https' --tlsv1.2 --retry 2 -o "$dir/$name" "$url" ||
      die "download failed: $url"
    got=$(sha256_of "$dir/$name")
    [ "$got" = "$sum" ] ||
      die "SHA-256 mismatch for $name from $url: pinned $sum, got $got"
    count=$((count + 1))
  done <"$pins"
  [ "$count" -gt 0 ] || die "no files pinned in $pins"
}

# build <pins> <benchmark> <from> <to>: write the config directory <to> from the files in
# <from>: kube-bench's config.yaml with the benchmark added to its target_mapping, and the
# benchmark's own files in <to>/<benchmark>/.
build() {
  local pins=$1 bench=$2 from=$3 to=$4 targets target name sum url
  targets=$(targets_of "$pins")
  [ -n "$targets" ] || die "no targets line in $pins"
  for target in $targets; do
    case $KNOWN_TARGETS in
      *" $target "*) ;;
      *) die "unknown kube-bench target '$target' in $pins" ;;
    esac
  done
  [ -f "$from/base" ] || die "no base line in $pins"
  if awk -v key="  \"$bench\":" '$0 == key { found = 1 } END { exit !found }' "$from/base"; then
    die "kube-bench's config.yaml already maps $bench"
  fi
  mkdir -p "$to/$bench"
  awk -v bench="$bench" -v targets="$targets" '
    { print }
    /^target_mapping:[[:space:]]*$/ {
      printf "  \"%s\":\n", bench
      n = split(targets, t, " ")
      for (i = 1; i <= n; i++) printf "    - \"%s\"\n", t[i]
      added++
    }
    END { if (added != 1) exit 1 }
  ' "$from/base" >"$to/config.yaml" ||
    die "could not add $bench to the target_mapping of kube-bench's config.yaml"
  while read -r name sum url; do
    case $name in '' | '#'* | targets | base) continue ;; esac
    cp "$from/$name" "$to/$bench/$name"
  done <"$pins"
}

# prepare <benchmark>: fetch and build the benchmark in a new $WORK/cfg.
prepare() {
  local bench=$1 pins
  pins=$(pins_of "$bench")
  WORK=$(mktemp -d "${TMPDIR:-/tmp}/kube-bench-cis.XXXXXX")
  mkdir "$WORK/files"
  fetch "$pins" "$WORK/files"
  build "$pins" "$bench" "$WORK/files" "$WORK/cfg"
}

cmd_list() {
  local pins
  [ $# -eq 0 ] || { usage >&2; exit 2; }
  for pins in "$HERE"/benchmarks/*.pins; do
    [ -f "$pins" ] || continue
    printf '%s\t%s\n' "$(basename "$pins" .pins)" "$(targets_of "$pins")"
  done
}

cmd_install() {
  local bench dir targets example
  [ $# -eq 2 ] || { usage >&2; exit 2; }
  bench=$1 dir=$2
  pins_of "$bench" >/dev/null
  if [ -e "$dir" ] && [ ! -d "$dir" ]; then die "$dir is not a directory"; fi
  if [ -d "$dir" ] && [ -n "$(ls -A "$dir")" ]; then die "$dir is not empty"; fi
  prepare "$bench"
  mkdir -p "$dir"
  cp -R "$WORK/cfg/." "$dir/"
  targets=$(targets_of "$(pins_of "$bench")")
  case " $targets " in
    *" node "*" policies "* | *" policies "*" node "*) example=node,policies ;;
    *) example=$(printf '%s' "$targets" | tr ' ' ',') ;;
  esac
  printf 'Installed %s in %s, for the targets: %s.\n' "$bench" "$dir" "$targets" >&2
  printf 'On each node, pass the targets that apply to it. On a worker node, for example:\n' >&2
  printf '  kube-bench run --config-dir %s --benchmark %s --targets %s\n' \
    "$dir" "$bench" "$example" >&2
}

cmd_configmap() {
  local bench name file
  [ $# -eq 1 ] || { usage >&2; exit 2; }
  bench=$1
  pins_of "$bench" >/dev/null
  command -v kubectl >/dev/null 2>&1 || die "configmap needs kubectl"
  prepare "$bench"
  name=kube-bench-$(printf '%s' "$bench" | tr '.' '-')
  set -- --from-file="config.yaml=$WORK/cfg/config.yaml"
  for file in "$WORK/cfg/$bench"/*; do
    set -- "$@" --from-file="$bench.$(basename "$file")=$file"
  done
  kubectl create configmap "$name" --namespace "$NAMESPACE" --dry-run=client -o yaml "$@"
}

case ${1:-} in
  list | install | configmap)
    cmd=$1
    shift
    # ${1+"$@"}: bash 3.2 with set -u treats an empty "$@" as unbound.
    "cmd_$cmd" ${1+"$@"}
    ;;
  -h | --help | help) usage ;;
  *)
    usage >&2
    exit 2
    ;;
esac
