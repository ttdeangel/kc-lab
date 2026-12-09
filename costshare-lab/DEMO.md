# Demo: Sharing Kubecost costs by team

## The story
In about 10 minutes, team costs go from covering only part of the cluster bill to fully loaded totals that add up to the whole bill. Each step adds one kind of shared cost: platform namespaces, then idle capacity.

The lab runs three teams, each labelled with `team=` on its namespace, deployment and pods:

| Team | Namespace | Workload | Shape |
| --- | --- | --- | --- |
| red | `kc-turndown-test` | `resource-hog` ×2 | Busy: 200m CPU request, 250m limit each |
| blue | `kc-rightsizing-test` | `oversized-idle` | Idle but over-requested: 500m CPU, 512Mi |
| yellow | `kc-yellow-test` | `steady-web` ×2 | Light steady load, about right-sized |

Shared pool: `kube-system`, `kubecost` and `local-path-storage` (kind's storage provisioner). None of these carry a team label.

## Before the demo
Build the lab the day before: Kubecost needs about 30 minutes of data to show anything, and a full day for stable numbers.

- [ ] Build the lab: `ACTIONS=0 ./kc-lab.sh up`
- [ ] Check pods and the team labels: `./kc-lab.sh status`
- [ ] Check every namespace lands in a team or the shared pool: `./kc-costshare.sh check`. Any line saying `__unallocated__ <- add to SHARE_NS` needs fixing first.
- [ ] Run `./kc-costshare.sh report` and keep the output as a backup in case the UI is slow during the demo.
- [ ] Open http://localhost:9090 in a browser on the lab machine.
- [ ] Have a terminal open in the `costshare-lab` folder, with the text size turned up.

### Optional: open the demo from another laptop
The demo runs locally at http://localhost:9090. To show it from another laptop, publish a password-protected public URL from the lab machine:

1. On the lab machine, run `./kc-lab.sh share`. It prints the public `https://…trycloudflare.com` URL when it's ready, and stops itself if the URL would open without a password.
2. Get the username and password: `cat kc-lab/basic-auth.env`.
3. On the laptop, open the URL and sign in when the browser asks. The UI works as it does locally.
4. For the API call in Step 5, replace `http://localhost:9090` with the public URL and add `-u <user>:<password>` to the `curl` command.
5. After the demo, stop public access: `./kc-lab.sh unshare`.

The URL changes whenever the tunnel restarts, including after an overnight stop. Get the current one with `./kc-lab.sh status`.

## Step 1: Cost by team, no sharing
The point: the three teams together cover only part of the bill.

1. In the UI, open **Allocations** and set the window to **Yesterday** (or the last 24 hours).
2. Aggregate by **label: team**.
3. In the cost configuration control, set **Idle** to **Separate** and leave **Shared resources** empty.
4. Point at the five rows: `red`, `blue`, `yellow`, `__unallocated__` and `__idle__`.

**Say:** "`__unallocated__` is the platform: kube-system, Kubecost itself and the storage provisioner. Every team uses it, but no team owns it. `__idle__` is capacity we pay for that nobody requested. Charged like this, the teams don't see the full cost of running on this cluster."

**Point out:** blue does almost nothing but still shows a real cost. Kubecost charges the larger of what a pod requests and what it uses, so blue pays for the 500m CPU it reserved.

In the terminal, this view is the **DIRECT** column of `./kc-costshare.sh report`.

## Step 2: Share the platform namespaces
The point: the platform's cost moves into the teams, and `__unallocated__` disappears.

1. In the cost configuration control, under **Shared resources**, add the namespaces `kube-system`, `kubecost` and `local-path-storage`.
2. Leave the split on **Weighted**.
3. Point at the table: `__unallocated__` is gone, and each team's total went up.

**Say:** "Weighted means each team pays for the platform in proportion to its own cost. Red, the busiest team, picks up the biggest share."

In the terminal, this is the **SHARED NS** column. The `__unallocated__` row shows the same amount as a negative: that is the platform cost moving out to the teams.

## Step 3: Share idle cost
The point: unused capacity is a real cost, and now the teams carry it too.

1. In the cost configuration control, set **Idle** to **Share**.
2. Point at the table: `__idle__` is gone, leaving one row per team.

**Say:** "Idle is shared per resource. Idle CPU goes out in proportion to each team's CPU cost, and idle memory in proportion to memory cost. These totals are now the fully loaded cost of each team."

In the terminal, this is the **IDLE** column, and **TOTAL** is the fully loaded cost.

## Step 4: Weighted or even split
The point: how shared cost is split is a policy choice, and it changes who pays.

1. Switch the split to **Even** in the UI, or run `SHARE_SPLIT=even ./kc-costshare.sh report`.
2. Compare the **SHARE** column with the weighted run.

**Say:** "With an even split, each team pays a third of the platform and idle cost, whatever its size. Light teams like yellow pay more, and busy teams like red pay less. Weighted is the usual default because cost follows size. Even suits teams that each need the platform about equally."

Switch back to **Weighted** before the next step.

## Step 5: Prove it adds up
The point: sharing moves cost between rows. It never adds or loses any.

1. Run `./kc-costshare.sh report`.
2. Point at the last lines: **SUM** of the team totals, **CLUSTER** total, and **Difference: 0.00%**.
3. Show that the same numbers come straight from the API:

```bash
curl -s 'http://localhost:9090/model/allocation?window=yesterday&aggregate=label:team&accumulate=true&idle=true&shareIdle=true&shareNamespaces=kube-system,kubecost,local-path-storage&shareSplit=weighted' | jq '.data[0] | map_values(.totalCost)'
```

**Say:** "The sharing settings are part of the query, not stored in Kubecost. Any report or script that sends the same settings gets the same numbers."

To finish, save the UI view as a report so the team view stays one click away.

## Likely questions
| Question | Answer |
| --- | --- |
| Does Kubecost read the namespace label or the pod label? | The pod label for `aggregate=label:team`. The lab puts `team=` on both, so either works. |
| What if a pod has no team label? | Its cost lands in `__unallocated__`. Label it, or add its namespace to the shared list. |
| Can we share a cost that isn't in the cluster, like a platform team? | Yes. `shareCost` spreads a fixed monthly dollar amount across the teams. |
| Can we share by label instead of namespace? | Yes, with `shareLabels`, for example `env:staging`. |
| Does sharing change the raw data? | No. It is applied to each query, so the unshared view is always available. |
| Why does blue cost money when it is idle? | Kubecost charges the larger of requests and usage. Blue reserves 500m CPU, which nobody else can use. |

## If something goes wrong
| Symptom | Fix |
| --- | --- |
| Table is empty or shows $0 | Too little data yet. Switch the window to the last 24 hours, or show the saved `report` output. |
| UI doesn't load at localhost:9090 | Run `./kc-lab.sh runtime` (needed after a reboot or an overnight stop), then `./kc-lab.sh status`. If it still doesn't load, `./kc-lab.sh ui` forwards the UI to the same address. |
| `__unallocated__` remains after Step 2 | A namespace without a team label is not in the shared list. `./kc-costshare.sh check` names it. |
| Rows show `team=red` instead of `red` | Same data, different label format in this version. Carry on. |
| Difference is not 0% in Step 5 | `SHARE_COST` is set, which adds overhead on top of the bill. Run without it. |

With public access, the public URL stopping working usually means the tunnel restarted and the URL changed. Run `./kc-lab.sh status` for the new one, or `./kc-lab.sh share` if it says the tunnel isn't running.
