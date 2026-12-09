#!/usr/bin/env bash
# kc-costshare.sh - Kubecost cost sharing by team (UC5) for kc-lab
#
# Shares the cost of platform namespaces (kube-system, kubecost, ...) and idle
# capacity across the teams red / blue / yellow, using the Allocation API's
# share* parameters. Nothing is changed in the cluster: sharing is applied per
# query, so every caller gets exactly what its URL asks for.
#
# Usage:  ./kc-costshare.sh <cmd>
#   check    Kubecost reachable? team labels present? which namespaces are unlabelled?
#   report   per team: direct, shared namespaces, idle, total; reconciles to the cluster total
#   urls     the cost-sharing API calls (local + public tunnel URL if 'share' is running)
#   csv      save the fully loaded team cost as CSV (format=csv)
#   all      check report urls csv
#
# Settings (env):
#   SHARE_NS     namespaces to share   (default kube-system,kubecost,local-path-storage)
#   SHARE_SPLIT  weighted | even       (default weighted = in proportion to each team's cost)
#   SHARE_IDLE   true | false          (default true)
#   SHARE_COST   extra monthly overhead in $ to spread, e.g. a platform team (default 0)
#   WINDOW       report window         (default 1d)
#   API_WINDOW   window in the printed API calls (default yesterday = one complete UTC day)
#   KC_URL       default http://127.0.0.1:9090 ; any other host uses kc-lab/basic-auth.env
#   CLUSTER, UI_PORT, WORKDIR, TEAM_LABEL as in kc-lab.sh
set -euo pipefail

CLUSTER="${CLUSTER:-tdlabstest1}"
CTX="kind-${CLUSTER}"
UI_PORT="${UI_PORT:-9090}"
KC_URL="${KC_URL:-http://127.0.0.1:${UI_PORT}}"
WORKDIR="${WORKDIR:-./kc-lab}"
TEAM_LABEL="${TEAM_LABEL:-team}"
TEAMS="${TEAMS:-red blue yellow}"
WINDOW="${WINDOW:-1d}"
API_WINDOW="${API_WINDOW:-yesterday}"
SHARE_NS="${SHARE_NS:-kube-system,kubecost,local-path-storage}"
SHARE_SPLIT="${SHARE_SPLIT:-weighted}"
SHARE_IDLE="${SHARE_IDLE:-true}"
SHARE_COST="${SHARE_COST:-0}"
SHARE_HOSTNAME="${SHARE_HOSTNAME:-}"
AUTH_FILE="$WORKDIR/basic-auth.env"
OUT="$WORKDIR/costshare"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN: %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }
k()    { kubectl --context "$CTX" "$@"; }

command -v jq   >/dev/null || die "jq missing: brew install jq"
command -v curl >/dev/null || die "curl missing"
[[ "$SHARE_SPLIT" == weighted || "$SHARE_SPLIT" == even ]] || die "SHARE_SPLIT must be weighted or even"
mkdir -p "$OUT"

auth=()
case "$KC_URL" in
  http://127.0.0.1*|http://localhost*) ;;
  *) if [[ -f "$AUTH_FILE" ]]; then
       # shellcheck disable=SC1090
       source "$AUTH_FILE"; auth=(-u "$BASIC_USER:$BASIC_PASS")
     fi ;;
esac

# Query-string pieces, shared by the report and the printed API calls.
AGG="label:$TEAM_LABEL"
SHARE_QS="shareNamespaces=$SHARE_NS&shareSplit=$SHARE_SPLIT&shareCost=$SHARE_COST&shareTenancyCosts=true"
FULL_QS="aggregate=$AGG&accumulate=true&idle=true&shareIdle=$SHARE_IDLE&$SHARE_QS"

# GET /model/allocation?window=$1&<rest>  -> stdout (fails on HTTP errors)
alloc() {
  local window="$1" qs="$2"
  curl -fsS ${auth[@]+"${auth[@]}"} --max-time 120 "$KC_URL/model/allocation?window=$window&$qs"
}

# name<TAB>totalCost for an accumulated allocation response
tsv() { jq -r '(.data[0] // {}) | to_entries[] | "\(.key)\t\(.value.totalCost // 0)"' "$1"; }

cmd_check() {
  log "Kubecost API at $KC_URL"
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' ${auth[@]+"${auth[@]}"} "$KC_URL/model/allocation?window=1h&aggregate=namespace" || true)"
  [[ "$code" == 200 ]] || die "HTTP $code from $KC_URL (lab up? ./kc-lab.sh status)"
  echo "HTTP 200"

  if ! command -v kubectl >/dev/null || ! k get ns >/dev/null 2>&1; then
    warn "kubectl context $CTX not reachable; skipping label checks"; return 0
  fi
  log "Namespaces with running pods"
  local ns team shared verdict leftovers=0
  printf '%-24s %-8s %s\n' NAMESPACE TEAM "COST GOES TO"
  for ns in $(k get pods -A --field-selector=status.phase=Running -o jsonpath='{range .items[*]}{.metadata.namespace}{"\n"}{end}' | sort -u); do
    team="$(k get ns "$ns" -o jsonpath="{.metadata.labels.$TEAM_LABEL}" 2>/dev/null || true)"
    shared=no; [[ ",$SHARE_NS," == *",$ns,"* ]] && shared=yes
    if [[ "$shared" == yes ]]; then verdict="shared across teams ($SHARE_SPLIT)"
    elif [[ -n "$team" ]]; then  verdict="team $team (direct)"
    else verdict="__unallocated__  <- add to SHARE_NS or label it"; leftovers=$((leftovers+1)); fi
    printf '%-24s %-8s %s\n' "$ns" "${team:--}" "$verdict"
  done
  # Kubecost reads pod labels, not namespace labels, for aggregate=label:team
  log "Pods carrying $TEAM_LABEL="
  k get pods -A -l "$TEAM_LABEL" -L "$TEAM_LABEL" --no-headers | awk '{print $1, $NF}' | sort | uniq -c
  ((leftovers == 0)) || warn "$leftovers namespace(s) will show as __unallocated__ in the team view"
}

cmd_report() {
  log "Team cost, window=$WINDOW (split=$SHARE_SPLIT, shareIdle=$SHARE_IDLE, shareCost=\$$SHARE_COST/mo)"
  echo "Shared namespaces: $SHARE_NS"
  # A: direct only   B: + shared namespaces   C: + shared idle (fully loaded)   T: whole cluster
  alloc "$WINDOW" "aggregate=$AGG&accumulate=true&idle=false"            > "$OUT/a-direct.json"
  alloc "$WINDOW" "aggregate=$AGG&accumulate=true&idle=false&$SHARE_QS"  > "$OUT/b-shared-ns.json"
  alloc "$WINDOW" "$FULL_QS"                                             > "$OUT/c-fully-loaded.json"
  alloc "$WINDOW" "aggregate=cluster&accumulate=true&idle=true"          > "$OUT/t-cluster.json"
  alloc "$WINDOW" "aggregate=namespace&accumulate=true&idle=true"        > "$OUT/n-namespaces.json"

  local cluster_total
  cluster_total="$(jq '[(.data[0] // {})[] | .totalCost // 0] | add // 0' "$OUT/t-cluster.json")"

  {
    tsv "$OUT/a-direct.json"         | sed 's/^/A\t/'
    tsv "$OUT/b-shared-ns.json"      | sed 's/^/B\t/'
    tsv "$OUT/c-fully-loaded.json"   | sed 's/^/C\t/'
  } | awk -F'\t' -v cluster="$cluster_total" -v sharecost="$SHARE_COST" -v out="$OUT/team-costs.tsv" '
    { v[$1,$2]=$3; names[$2]=1 }
    END {
      n=0; for (k in names) { keys[++n]=k }
      # sort by fully loaded cost, high to low
      for (i=1;i<=n;i++) for (j=i+1;j<=n;j++) if (v["C",keys[j]]>v["C",keys[i]]) { t=keys[i]; keys[i]=keys[j]; keys[j]=t }
      printf "%-18s %12s %12s %12s %12s %7s\n", "TEAM", "DIRECT", "SHARED NS", "IDLE", "TOTAL", "SHARE"
      print "team\tdirect\tshared_namespaces\tidle\ttotal\tpct" > out
      for (i=1;i<=n;i++) { c=v["C",keys[i]]; tc+=c }
      for (i=1;i<=n;i++) {
        k=keys[i]; a=v["A",k]; b=v["B",k]; c=v["C",k]
        s=b-a; id=c-b; pct=(tc>0)?100*c/tc:0
        ta+=a; ts+=s; ti+=id
        printf "%-18s %12.4f %12.4f %12.4f %12.4f %6.1f%%\n", k, a, s, id, c, pct
        printf "%s\t%.6f\t%.6f\t%.6f\t%.6f\t%.2f\n", k, a, s, id, c, pct >> out
      }
      printf "%-18s %12.4f %12.4f %12.4f %12.4f\n", "SUM", ta, ts, ti, tc
      printf "%-18s %51.4f\n", "CLUSTER (idle=true)", cluster
      d=tc-cluster; pd=(cluster>0)?100*d/cluster:0
      printf "Difference: %.4f (%.2f%%)%s\n", d, pd, (sharecost>0)?"  expected > 0: SHARE_COST adds overhead on top of the cluster bill":""
    }'

  # What the shared pool is made of
  log "Shared pool (cost of each shared namespace before sharing)"
  jq -r --arg ns "$SHARE_NS" '
    ($ns | split(",")) as $s | (.data[0] // {}) | to_entries[]
    | select(.key as $k | $s | index($k)) | "\(.key)\t\(.value.totalCost // 0)"' "$OUT/n-namespaces.json" \
    | awk -F'\t' '{printf "  %-22s %10.4f\n", $1, $2; t+=$2} END {printf "  %-22s %10.4f\n", "total", t}'
  jq -r '(.data[0] // {}) | to_entries[] | select(.key=="__idle__") | "  __idle__ (shared when shareIdle=true)  \(.value.totalCost)"' "$OUT/n-namespaces.json" || true

  # Sanity checks on the fully loaded view
  local left idle_left
  left="$(jq '(.data[0] // {})["__unallocated__"].totalCost // 0' "$OUT/c-fully-loaded.json")"
  idle_left="$(jq '(.data[0] // {})["__idle__"].totalCost // 0' "$OUT/c-fully-loaded.json")"
  awk -v x="$left" 'BEGIN{exit !(x>0.001)}' && warn "__unallocated__ still has \$$left: pods without $TEAM_LABEL outside SHARE_NS (run: ./kc-costshare.sh check)"
  [[ "$SHARE_IDLE" == true ]] && awk -v x="$idle_left" 'BEGIN{exit !(x>0.001)}' && warn "__idle__ still listed (\$$idle_left) although shareIdle=true"
  echo
  echo "Saved: $OUT/team-costs.tsv and the raw responses ($OUT/*.json)"
  echo "Costs are for window=$WINDOW. Kubecost needs ~30 min of data; a full day for stable numbers."
}

tunnel_url() {
  if [[ -n "$SHARE_HOSTNAME" ]]; then echo "https://$SHARE_HOSTNAME"; return; fi
  k -n kubecost logs deploy/cloudflared 2>/dev/null | grep -o 'https://[a-z0-9-]*\.trycloudflare\.com' | tail -1 || true
}

cmd_urls() {
  local base pub f="$OUT/api-calls.txt"
  base="/model/allocation?window=$API_WINDOW"
  pub="$(tunnel_url 2>/dev/null || true)"
  {
    echo "# Kubecost cost-sharing API calls (GET; Basic auth for the public URL: see $AUTH_FILE)"
    echo "# Base URL: ${pub:-<run ./kc-lab.sh share to get the public URL>}"
    echo "# window=$API_WINDOW: one complete UTC day per call. For a backfill use e.g. window=lastmonth&step=1d&accumulate=false"
    echo
    echo "## 1. Team cost, fully loaded (direct + shared namespaces + idle)"
    echo "$base&$FULL_QS"
    echo
    echo "## 2. Same as CSV (one row per team)"
    echo "$base&$FULL_QS&format=csv"
    echo
    echo "## 3. Team x namespace detail, fully loaded (to see where each team's cost sits)"
    echo "$base&aggregate=$AGG,namespace&accumulate=true&idle=true&shareIdle=$SHARE_IDLE&$SHARE_QS"
    echo
    echo "## 4. Unshared view for reconciliation (__idle__ and __unallocated__ as their own rows)"
    echo "$base&aggregate=$AGG&accumulate=true&idle=true"
    echo
    echo "## 5. Cluster total (the sum of call 1 should match this when SHARE_COST=0)"
    echo "$base&aggregate=cluster&accumulate=true&idle=true"
  } > "$f"
  log "API calls ($f)"
  cat "$f"
  echo
  echo "Test locally:  curl -s '$KC_URL$base&$FULL_QS' | jq '.data[0] | map_values(.totalCost)'"
  if [[ -n "$pub" && -f "$AUTH_FILE" ]]; then
    echo "Test public:   source $AUTH_FILE; curl -s -u \"\$BASIC_USER:\$BASIC_PASS\" '$pub$base&$FULL_QS' | jq '.data[0] | map_values(.totalCost)'"
  fi
}

cmd_csv() {
  log "CSV export (format=csv), window=$WINDOW"
  local f="$OUT/team-costs-kubecost.csv"
  if alloc "$WINDOW" "$FULL_QS&format=csv" > "$f" 2>/dev/null && head -1 "$f" | grep -q ','; then
    head -5 "$f"; echo "Saved: $f"
  else
    warn "format=csv did not return CSV in this Kubecost version; use the JSON call (#1)."
    head -c 300 "$f" 2>/dev/null; echo
    echo "Fallback CSV built from the JSON: $OUT/team-costs.tsv (run: ./kc-costshare.sh report)"
  fi
}

[[ $# -gt 0 ]] || { sed -n '2,28p' "$0"; exit 1; }
for c in "$@"; do
  case "$c" in
    check|report|urls|csv) "cmd_$c" ;;
    all) cmd_check; cmd_report; cmd_urls; cmd_csv ;;
    *) die "Unknown command: $c" ;;
  esac
done
