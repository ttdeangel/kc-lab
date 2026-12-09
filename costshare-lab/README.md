# Kubecost test lab (kind + Colima on macOS)

A standalone kind + Kubecost lab with three team-labelled workloads (red / blue / yellow), used for cost-sharing demos and Kubecost API tests. It is separate from the `kcctl` lab in [`lab/`](../lab/README.md).

| File | What |
|---|---|
| `kc-lab.sh` | Builds and runs the lab (run `./kc-lab.sh` for the list of steps) |
| `kc-costshare.sh` | Shares platform namespaces and idle cost across the teams; prints the API calls |
| [`COST-SHARING.md`](COST-SHARING.md) | How the cost sharing works, the API calls, checks |
| [`DEMO.md`](DEMO.md) | Step-by-step demo script: sharing Kubecost costs by team |

## Two modes
| Mode | Command | Installs |
|---|---|---|
| **Cost allocation only** (cost sharing, API) | `ACTIONS=0 ./kc-lab.sh up` | Kubecost (no Actions), UI on :9090, team-labelled workloads. No object store, no signing keys. |
| **Actions** | `KUBECOST_FREE=1 ./kc-lab.sh up` | Everything above + SeaweedFS object store, federated-store secret, RSA signing keys, Actions enabled |

## Working setup (verified 2026-11-09 on Intel Mac mini, 6 cores / 32 GB)
- Colima 0.10.3: 4 CPU, 16 GiB, 60 GiB disk, docker runtime
- kind v0.33.0, node image kindest/node:v1.37.0
- Kubecost Helm chart 3.3.1 (stable, no `--devel`), **free tier**, Actions enabled with RSA signing keys
- Object store: SeaweedFS S3 (`chrislusf/seaweedfs`) in namespace `objectstore`, bucket `kubecost-actions`
- **Federated store verified:** read/write/delete test passed, and Kubecost has written `controller/`, `federated/` and `finops-agent/` prefixes to the bucket. AWS S3 is not needed for Actions testing.
- UI always on at http://localhost:9090 (NodePort 30090 via kind port mapping)

## Sample workloads (team labels)
| Team (`team=`) | Namespace | Workload | Shape |
|---|---|---|---|
| red | `kc-turndown-test` | `resource-hog` ×2 | Busy: 200m request, 250m limit each (`HOG_CPU_REQUEST`/`HOG_CPU_LIMIT`) |
| blue | `kc-rightsizing-test` | `oversized-idle` (+ quota) | Idle, over-requested (500m / 512Mi) |
| yellow | `kc-yellow-test` | `steady-web` ×2 | Light steady load, ~right-sized |

Labels are on the namespace, the deployment and the pod template. Cost by team: `aggregate=label:team`. `./kc-lab.sh teams` re-applies them.

## Quick start
```bash
cd costshare-lab
ACTIONS=0 ./kc-lab.sh up       # or KUBECOST_FREE=1 ./kc-lab.sh up for Actions
./kc-lab.sh status
./kc-costshare.sh report       # team cost with shared namespaces + idle (after ~30 min of data)
./kc-lab.sh share              # optional: public HTTPS URL with basic auth
```
After a reboot: `./kc-lab.sh runtime`.

## Deploy on another laptop
Needs macOS (Intel or Apple Silicon) with Homebrew, or Linux with Docker; about 4 CPU / 16 GB free for the VM and 60 GB of disk.

1. `brew install jq`, then clone this repo (or copy `costshare-lab/`) and `cd costshare-lab`.
2. `ACTIONS=0 ./kc-lab.sh up`. The `tools` step installs kind, Colima, kubectl, helm and the Docker CLI if missing. 15–30 min. On 8 GB of RAM to spare, add `COLIMA_MEM=8`.
3. `./kc-lab.sh status` and `./kc-costshare.sh check`.
4. Open http://localhost:9090. Wait ~30 min for cost data, a full day for stable numbers.

Do not copy `kc-lab/basic-auth.env` or `kc-lab/signing/` from another machine; each lab generates its own.

**`Bind for 127.0.0.1:9090 failed: port is already allocated`:** another kind cluster on the machine already holds 9090. Find it with `docker ps -a --format '{{.Names}}  {{.Ports}}' | grep 9090`, then either stop it (`docker stop <name>-control-plane`) or run this lab next to it (next section).

## Running a second cluster
`CLUSTER` defaults to `tdlabstest1`. Building another lab with the default name **reuses or replaces** the existing one. Give it its own name, port and work folder:
```bash
CLUSTER=kclab2 UI_PORT=9091 WORKDIR=./kc-lab-kclab2 ACTIONS=0 ./kc-lab.sh up
```
Pass the same three settings to every later command, including `kc-costshare.sh`.

## Stopping overnight
```bash
docker stop tdlabstest1-control-plane && colima stop    # evening
./kc-lab.sh runtime && ./kc-lab.sh status               # morning
```
Kubecost and its data survive; nothing is recorded while stopped. The night before a demo, leave it running so "Yesterday" covers a full day.

## Image pulls hanging (Docker Hub)
Symptom: pod stuck in `ContainerCreating` with only `Pulling image ...` events.
- `./kc-lab.sh load-images` pulls the lab images on the host (for its CPU type) and imports them into the kind node.
- `kind load docker-image` fails on Docker 29 (`ctr: content digest ... not found`) because it imports all platforms. Import one platform instead:
```bash
docker save --platform linux/amd64 <image> | docker exec -i <cluster>-control-plane ctr -n k8s.io images import -
```
- Lab manifests use `imagePullPolicy: IfNotPresent`, so `:latest` images are not re-pulled.

## Remote access from another laptop (SSH tunnel)
The kind port mapping listens on `127.0.0.1` only, so other machines cannot reach port 9090 directly. Use an SSH tunnel.

1. **Lab Mac: turn on Remote Login.** System Settings → General → Sharing → Remote Login → On (allow your user).
   - `sudo launchctl bootstrap ... ssh.plist` returning `Bootstrap failed: 5` usually means it is already loaded. Check with `ssh localhost exit && echo OK`.
2. **Lab Mac: get the IP.** `ipconfig getifaddr en0 || ipconfig getifaddr en1`
   - Use the IP. The `<name>.local` hostname may not resolve (the shell hostname is not always the mDNS name; see `scutil --get LocalHostName`).
3. **Laptop: open the tunnel.**
   ```bash
   ssh -N -L 9090:127.0.0.1:9090 <user>@<lab Mac IP>
   ```
   - Use `127.0.0.1`, not `localhost`, as the target: `localhost` can resolve to IPv6 `::1`, where kind is not listening.
   - `-N` prints nothing after login and holds the terminal. That is normal; leave it open. Ctrl+C to stop.
   - Background: `ssh -fN -L 9090:127.0.0.1:9090 <user>@<IP>`; stop with `pkill -f "9090:127.0.0.1:9090"`.
   - Port 9090 busy on the laptop: use `-L 19090:127.0.0.1:9090` and open http://localhost:19090.
4. **Laptop: open http://localhost:9090.** The UI and API work as on the lab Mac (`KC_URL=http://localhost:9090` for the scripts).

Optional `~/.ssh/config` on the laptop, then just `ssh -N kclab`:
```
Host kclab
  HostName <lab Mac IP>
  User <user>
  LocalForward 9090 127.0.0.1:9090
```

Off the home network: install Tailscale on both machines and use the Tailscale name/IP in the same command.

| Symptom | Cause |
|---|---|
| `Could not resolve hostname` | Name lookup failed; use the IP |
| `Connection refused` | Remote Login is off |
| Timeout | Different network, or firewall "Block all incoming connections" |
| `channel N: open failed` in the tunnel window | Kubecost not answering on the lab Mac (`curl -sI http://127.0.0.1:9090` there) |

## Public URL (`share`)
- `./kc-lab.sh share` deploys an nginx basic-auth proxy + Cloudflare Tunnel inside the cluster.
- Anonymous calls must return 401 or the tunnel is stopped automatically.
- Credentials: `kc-lab/basic-auth.env` (generated, chmod 600, do not commit).
- Current URL: `./kc-lab.sh status`. It changes whenever the tunnel pod restarts. `SHARE_HOSTNAME=kubecost.<domain>` gives a fixed URL (needs a Cloudflare domain).
- Stop: `./kc-lab.sh unshare`.

## Free tier: Actions signing
- Chart 3.3.1 refuses to install Actions on the free tier without an RSA key pair: `Actions is enabled on free-tier. Either provide an RSA signing key pair ... or configure an enterprise v2 license.`
- The `signing` step (run automatically in free-tier mode) generates `kc-lab/signing/priv.pem` + `pub.pem` (do not commit) and creates:
  - `kubecost-actions-signing-private` (data key `priv.pem`) → `kubecostProductConfigs.actions.signing.rsa.privateKeySecret`
  - `kubecost-actions-signing-public` (public key under `priv.pem`, `pub.pem`, `public.pem`) → `clusterController.signing.rsa.publicKeySecret`
- Both `signing.rsa.enabled: true`.

## Federated store check
```bash
kubectl -n objectstore run s3ls --rm -i --restart=Never --image=amazon/aws-cli \
  --env AWS_ACCESS_KEY_ID=kcadmin --env AWS_SECRET_ACCESS_KEY=kcadmin-secret-123 \
  --env AWS_DEFAULT_REGION=us-east-1 -- --endpoint-url http://s3:9000 s3 ls s3://kubecost-actions/
```
Expect `controller/`, `federated/`, `finops-agent/` once Kubecost has run for a few minutes.

## License key (Kubecost 3.x Enterprise)
- Use the `productkey.json` file from the licensing team (`{ "key": "..." }`). Do not paste the key in the terminal. Never commit it.
- The key is base64 of a PEM certificate bundle. Kubecost's decoder is strict: a missing trailing `=` gives `illegal base64 data at input byte <length>`. The `secrets` step restores padding.
- Pasting into zsh can add bracketed-paste markers (`ESC[200~ ... ESC[201~`), which gives `illegal base64 data at input byte 0`.
- Don't strip dots or other characters from the key; that gave `Invalid license format with 1 parts`.
- The aggregator mounts secret `product-key` and needs the data key to be exactly `productkey.json`; otherwise the pod hangs in `ContainerCreating` (`references non-existent secret key: productkey.json`).
- Check expiry: the aggregator log prints `License expired on <date>` if the certificate is out of date.

## Issues found and fixed
| Problem | Cause | Fix (in script) |
|---|---|---|
| kind: `could not find a log line ... Multi-User System` | Colima VM inotify limits too low ("Too many open files") | `runtime` step writes `/etc/sysctl.d/99-kind.conf` in the VM (max_user_watches=524288, max_user_instances=512) |
| MinIO `ImagePullBackOff`, 401 from quay.io | MinIO removed public images (Docker Hub Sept 11 2026, quay.io anonymous pulls blocked Sept 24 2026) | Replaced with SeaweedFS S3; bucket created with `amazon/aws-cli` |
| License: base64 errors | Paste markers in key; missing `=` padding | `secrets` step strips paste markers and whitespace, restores padding, validates characters |
| License expired | Certificate out of date | Free-tier mode (`KUBECOST_FREE=1`) |
| Free tier: Helm `UPGRADE FAILED ... RSA signing key pair` | Free-tier Actions need user-provided signing keys | `signing` step generates keys and sets both Helm values |
| Lab wiped by a second build | Second cluster used the default name `tdlabstest1` | Set `CLUSTER`, `UI_PORT`, `WORKDIR` for every extra lab |
| `port is already allocated` on 9090 | Another kind cluster holds the port | Stop it, or use `UI_PORT=9091` |
| Image pull stuck / `kind load` digest error | Docker Hub slow; `kind load` imports all platforms | `load-images` step; `IfNotPresent` pull policy |
| Host CPU high | `resource-hog` burned 1 core per pod | Capped at 250m per pod |
| `polinux/stress` is amd64-only | Breaks on Apple Silicon | Sample load uses `python:3.12-alpine` |
| Runbook used `--devel` | Installs pre-release chart | Stable by default; `KUBECOST_DEVEL=1` to opt in |
| `docker` CLI missing | Colima does not install it | `brew install docker` (CLI only, free) |
| zsh: `lsof: status error on #` | Interactive zsh does not treat `#` as a comment | Drop the comment, or `setopt interactivecomments` |
| macOS `cat -A` not supported | BSD cat | Use `cat -vet` |
