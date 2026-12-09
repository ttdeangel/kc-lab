# Shared costs by team (red / blue / yellow)

Lab: `ACTIONS=0 ./kc-lab.sh up` (cost allocation only). Teams come from the pod label `team=` (`aggregate=label:team`). Script: `kc-costshare.sh`.

Status: tested against a mock API (team totals reconcile to the cluster total). See "To verify on the live lab" below.

## What gets shared
| Cost | Where it shows without sharing | With sharing |
|---|---|---|
| `kube-system`, `kubecost`, `local-path-storage` (kind's storage provisioner) | `__unallocated__` (pods have no `team` label) | Spread over red/blue/yellow (`shareNamespaces`) |
| Idle capacity (node cost nobody requested) | `__idle__` | Spread over the teams per resource (`shareIdle=true`) |
| Cluster management + attached volumes | Shared by cluster | `shareTenancyCosts=true` (≈0 on kind) |
| Extra overhead not in the cluster (e.g. platform team) | — | `shareCost=<$ per month>` |

`shareSplit=weighted` (default): each team gets shared cost in proportion to its own cost. `shareSplit=even`: equal thirds.

Sharing is applied **per API request**, not stored in Kubecost. Every caller gets exactly what its URL asks for, and the UI's own setting doesn't change the API result.

## Steps
```bash
ACTIONS=0 ./kc-lab.sh up          # wait ~30 min for data (a full day for stable numbers)
./kc-costshare.sh check           # API up? which namespaces are team / shared / unallocated
./kc-costshare.sh report          # per team: direct, shared namespaces, idle, total + reconciliation
./kc-costshare.sh urls            # the API calls (public URL filled in if ./kc-lab.sh share is running)
./kc-costshare.sh csv             # tests format=csv
SHARE_SPLIT=even ./kc-costshare.sh report    # compare split methods
```

`report` runs four queries and takes the differences:
- A, direct: `idle=false`
- B, A plus shared namespaces: `idle=false&shareNamespaces=…`
- C, fully loaded: B plus `idle=true&shareIdle=true`
- T, cluster total: `aggregate=cluster&idle=true`

The shared-namespace part is B−A and the idle part is C−B. **Check:** the sum of C should equal T when `SHARE_COST=0`. In the output, `__unallocated__` shows a negative "SHARED NS" amount: that is the platform namespaces' cost moving out to the teams. Output files go to `kc-lab/costshare/`.

Settings: `SHARE_NS`, `SHARE_SPLIT`, `SHARE_IDLE`, `SHARE_COST`, `WINDOW` (report, default `1d`), `API_WINDOW` (printed calls, default `yesterday`), `KC_URL`, plus `CLUSTER`, `UI_PORT`, `WORKDIR`, `TEAM_LABEL` as in `kc-lab.sh`.

## API calls (GET)
`window=yesterday` gives one complete UTC day per call.

| # | Purpose | Path |
|---|---|---|
| 1 | Team cost, fully loaded | `/model/allocation?window=yesterday&aggregate=label:team&accumulate=true&idle=true&shareIdle=true&shareNamespaces=kube-system,kubecost,local-path-storage&shareSplit=weighted&shareCost=0&shareTenancyCosts=true` |
| 2 | Same as CSV | #1 + `&format=csv` |
| 3 | Team × namespace detail | #1 with `aggregate=label:team,namespace` |
| 4 | Unshared view (idle and `__unallocated__` as their own rows) | `/model/allocation?window=yesterday&aggregate=label:team&accumulate=true&idle=true` |
| 5 | Cluster total for reconciliation | `/model/allocation?window=yesterday&aggregate=cluster&accumulate=true&idle=true` |

Backfill: `window=lastmonth&step=1d&accumulate=false` (one set per day in `data[]`).

Response fields per team: `totalCost` (includes the shared part), `sharedCost` (shared namespaces + overhead), plus `cpuCost`, `ramCost`, `pvCost` and so on.

## UI (to match the API)
Kubecost 3.3: Allocations → cost configuration control → Idle: **Share**, Shared resources: namespaces `kube-system, kubecost, local-path-storage`, split weighted → aggregate by label `team` → save as a report.

## To verify on the live lab
- [ ] Label aggregate keys come back as `red` (not `team=red`)
- [ ] Sum of call #1 = cluster total
- [ ] `format=csv` works on 3.3.1 (`./kc-costshare.sh csv` says if it doesn't)
- [ ] `__unallocated__` is gone in call #1 (`check` lists any unlabelled namespace not in `SHARE_NS`)
