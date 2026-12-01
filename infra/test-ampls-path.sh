#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 6 ]]; then
  echo "Usage: bash $0 CONTEXT NAMESPACE POD PUBLIC_HOSTNAME EXPECTED_PE_IPV4 PATH_AND_QUERY" >&2
  exit 2
fi

context=$1 namespace=$2 pod=$3 host=$4 expected=$5 path=$6
if [[ ! $host =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]+$ ||
      ! $expected =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ||
      $path != /* ]]; then
  echo "Expected a DNS hostname without trailing dot, an IPv4 address, and a path beginning with /." >&2
  exit 2
fi

kubectl --context="$context" --namespace="$namespace" --request-timeout=30s \
  exec "$pod" -- sh -eu -c '
    host=$1 expected=$2 path=$3
    answer=$(dig -r +time=3 +tries=1 +short "$host." A)
    addresses=$(printf "%s\n" "$answer" | awk "/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print }" | sort -u)
    if [ "$addresses" != "$expected" ]; then
      printf "FAIL %s: expected only %s; DNS returned:\n%s\n" "$host" "$expected" "$answer" >&2
      exit 1
    fi

    # Use normal DNS, preserve TLS verification, and bypass any HTTP proxy.
    result=$(curl --noproxy "*" -4 -sS --connect-timeout 5 --max-time 12 \
      -o /dev/null -w "%{remote_ip} %{http_code}" "https://$host$path")
    peer=${result% *}
    if [ "$peer" != "$expected" ]; then
      printf "FAIL %s: expected HTTPS peer %s; connected to %s\n" "$host" "$expected" "$peer" >&2
      exit 1
    fi
    printf "PASS %s: DNS=%s TLS peer=%s HTTP=%s (not an ingestion or query test)\n" \
      "$host" "$addresses" "$peer" "${result##* }"
  ' ampls-probe "$host" "$expected" "$path"
