# Lab runbook

Use the [Azure-only bill of materials](./LAB-BOM.md) and the [design and address plan](./README.md) with isolated lab subscriptions and non-production IP space. On-premises and GCP refer to Azure-hosted emulators throughout this runbook. Expected results below are hypotheses to validate, not measured results.

## 1. Prepare

- [ ] Build both emulators in separate, unpeered Azure VNets. In each, place a test client and DNS server behind a route-based IPsec/BGP router VM. Verify uncached private DNS lookups cannot bypass the tunnels. Real GCP-managed behavior is outside this lab's scope.
- [ ] Confirm Azure regional service/SKU availability, emulator region choices, quota, address allocations, and cost before deployment. Record the BGP ASNs, peer IPs, expected advertised prefixes, AKS network and outbound types, DNS suffixes, and tunnel ownership.
- [ ] Bootstrap the persistent Sweden Central Terraform runner, private state backend, shared DNS, and logging. Run regional Terraform applies from that VM. Follow the [BOM reset order](./LAB-BOM.md#terraform-runner-private-access-and-reset) when rebuilding Israel.
- [ ] Deploy one regional echo workload per cluster. Use stable private frontend addresses and matching DNS and TLS names. Use private Windows test clients in West Europe, Israel Central, Sweden Central, and both emulators. Prepare controlled HTTPS endpoints for egress testing. Enable application, gateway, and Azure Firewall diagnostics before testing; use unique request IDs and synchronized timestamps.
- [ ] Deploy the five [private browser test sites](./LAB-BOM.md#private-browser-test-sites) and record their `http://<private-ip>/` URLs from the Terraform outputs.

## 2. Establish the single-region baseline

Run the deployment roots in dependency order:

| Root | Execution location | Depends on |
|---|---|---|
| [`access`](./infra/access) | Approved Azure administrator workstation, with separate protected local state | Management bootstrap |
| `west-europe`, `sweden-workload` | Sweden Terraform runner | Scoped access and shared private DNS zones |
| `emulators` | Sweden Terraform runner | West Europe gateway addresses |
| [`baseline-links`](./infra/baseline-links) | Sweden Terraform runner | West Europe, Sweden and emulator outputs |
| [`aks1-cutover`](./infra/aks1-cutover) | Sweden Terraform runner | West Europe VPN gateway and AKS 1 spoke |

On the runner, set `ARM_SUBSCRIPTION_ID`, `ARM_CLIENT_ID` and `LAB_STATE_ACCOUNT` from the management bootstrap. Use [`infra/run-layer.sh`](./infra/run-layer.sh) with `<root> plan`, review the saved plan, then use `<root> apply`. Give each root a unique private Blob state key. Keep any Windows passwords and VPN shared keys in protected inputs, not in Git or shell history. Do not give the runner subscription-wide Contributor or Owner rights.

The management bootstrap owns `rg-aks-migration-lab-we-dns` and creates the shared Blob zone there. The access root uses that group and creates the shared Key Vault zone there. The regional roots place Monitor zones in their local DNS resource groups. On an existing lab, first reconcile ownership of the West Europe DNS group and validate an Azure resource move for the shared zones. Reconcile Terraform state, zone-group references, VNet links, and role scopes after the move. Do not apply a plan that deletes the shared Blob zone: the runner's state endpoint relies on it. Verify state-account resolution and authenticated Blob access from the runner before any regional apply.

The [management Terraform root](./infra/management/main.tf) is the first implementation layer. Its initial apply uses admin credentials and local bootstrap state because the private Blob backend does not exist yet. Preserve that state securely; do not commit it or rerun bootstrap with an empty state. Future lab roots should run from the private runner with managed identity and a separate Blob state key per root. Grant the runner provisioning rights only on the relevant lab resource groups when those layers are prepared.

On a clean rebuild after teardown, the original West Europe and Sweden Key Vault names may still be reserved by soft delete. Set `key_vault_name` to a new globally unique name in each affected root's private Terraform inputs rather than restoring the deleted vaults. Keep that input on subsequent plans so Terraform retains the new vault.

On a clean pre-migration deployment, set `enable_israel_access=false` in the access root to omit the Israel resource group and role assignments. Enable it when staging Israel Central. Do not turn it off on a deployment with resources in the Israel group.

The Sweden workload root uses the West Europe firewall for its default route and inspected replies to branch clients. Deploy the West Europe firewall first and peer the Sweden spoke to the West Europe hub. Override `west_firewall_private_ip` only if the lab uses a different firewall.

The West Europe and Israel Central Windows workload subnets route internet-bound traffic through their regional firewalls. The firewall allows Azure Portal and Entra sign-in HTTPS only from the Windows test VM IPs. The isolated Israel AKS 1 spoke has no internet egress before cutover. Bastion and the dedicated DNS Resolver and Monitor service subnets are not general workload subnets; their service-specific routes are unchanged.

The West Europe Windows VM also has an HTTP allow rule for the Microsoft and DigiCert certificate-chain hosts used by the private Log Analytics API. Keep Windows certificate revocation checks enabled and verify HTTPS to `api.loganalytics.io` resolves to and connects to the private endpoint.

For temporary Israel Central lab troubleshooting, `allow_all_lab_firewall_traffic = true` adds an unrestricted network rule, which takes precedence over application rules. Remove the local override and reapply when testing is finished. Do not use this flag for firewall enforcement tests or production.

With browser-probe inspection enabled in both Azure hubs, the probe subnets route traffic to the remote probes through their regional firewalls. The Sweden probe also returns traffic to the Israel probe through the West Europe firewall. Verify HTTP in both directions between the West Europe and Israel probes, plus Israel-to-Sweden HTTP; an established BGP session alone does not verify these paths.

If Terraform times out creating Bastion, check its Azure provisioning state before running another apply. While it is `Updating`, do not attempt to recreate it. If it reaches `Succeeded` and is missing from Terraform state, import its Azure resource ID as `azurerm_bastion_host.management` into the **existing** management state, then review a fresh plan. If Azure reports `Failed`, inspect the Azure operation error before retrying.

Use **Azure Bastion** to connect to the private runner as `labadmin`. SSH through Bastion and execution of Terraform on the VM were verified after the Bastion-only retry. If Bastion is unavailable, an authorized operator can use **Azure VM Run Command** on `vm-aks-migration-lab-mgmt` without exposing SSH publicly. Run Terraform as `labadmin` from a directory that account can access; Run Command starts as root. Use the runner's managed identity for backend access and review the saved plan before applying. The fallback was verified by creating and removing a `terraform_data` test resource in a separate private Blob state key.

#### Windows test VM access

In Azure Portal, open the Windows VM and choose **Connect > Bastion**. Use username `labadmin` and the password for its deployment layer. Retrieve it in your own SSH session on the Terraform runner, not through Azure Run Command or chat.

| Windows VM | Bastion host | Password file under `~/aks-lab/infra/` on the runner |
|---|---|---|
| `vm-aks-migration-lab-onprem-client` | `vnet-aks-migration-lab-onprem-bastion` | `emulators/windows-password.local` (append one `!`) |
| `vm-aks-migration-lab-gcp-client` | `vnet-aks-migration-lab-gcp-bastion` | `emulators/windows-password.local` (append one `!`) |
| `vm-aks-migration-lab-we-win` | `vnet-aks-migration-lab-we-aks2-bastion` (Basic) | `west-europe/windows-password.local` |
| `vm-aks-migration-lab-il-win` | `vnet-aks-migration-lab-il-hub-bastion` (Basic) | `israel-central/windows-password.local` |
| `vm-aks-migration-lab-se-win` | `bas-aks-migration-lab-mgmt` | `sweden-workload/windows-password.local` |

The two regional hosts use a dedicated `AzureBastionSubnet` and a static Standard public IP for Bastion only. The Windows NICs remain private. For a manually created host, first wait for provisioning to finish. On the runner, set the region's `TF_VAR_bastion_public_ip_name` to its existing public IP resource name, then import the subnet, IP, and host into that region's existing state at `azurerm_subnet.bastion`, `azurerm_public_ip.bastion`, and `azurerm_bastion_host.windows`. Review the plan before applying. Azure does not support an in-place SKU downgrade; for an existing Standard or Premium host, schedule an approved host-only replacement to Basic and confirm the plan preserves the subnet, public IP, and VMs.

The emulator Bastion hosts are managed separately from the baseline Terraform roots. Do not peer the emulator VNets to management for RDP: doing so would add a direct path outside the VPN lab. Do not expose TCP/3389 publicly.

Bring up the on-prem-to-West Europe and West Europe-to-GCP links and the West Europe hub/spoke. From on-prem and GCP, record route selection, private DNS answers, and HTTPS access to the West Europe frontend. From West Europe AKS, record private egress to both sites and public egress. Record which flows appear in the West Europe firewall logs and which do not. If modeling an existing West Europe inspection policy, export both `GatewaySubnet` and AKS subnet routing configuration before changing anything.

### Verified baseline

- After a router VM reboot, FRR should start automatically and reestablish BGP with West Europe and Israel Central. Check `systemctl is-active frr` and `vtysh -c 'show ip bgp summary'` from an authorized router shell. The XFRM setup services must not order FRR after `network-online.target`: FRR starts before `network.target`, so that dependency can make systemd skip FRR at boot. The on-premises router reboot test confirmed both peers returned and the Israel Blob hostname resolved privately.

- Both emulator BGP sessions were connected. West Europe advertised `10.42.128.0/17` and Sweden's `10.44.1.0/24` to both peers.
- Both Windows emulator clients resolved the Sweden Blob endpoint privately and reached the West Europe and Sweden browser probes, plus both internal AKS smoke services. The smoke services use HTTP; TLS is a separate check.
- Both Windows emulator clients reached the other site's private web probe over TCP/80 and ICMP via the West Europe VPN gateway. The router NSGs explicitly allow forwarded traffic from the peer client subnet to the local client subnet. Without that outbound rule, Azure's default NSG rules can drop traffic after the router decrypts it, even when BGP shows the correct routes.
- West Europe's Windows VM resolved `web.onprem.lab.internal` and `web.gcp.lab.internal` through Azure DNS. The emulator routers use source NAT only for DNS from the West Europe resolver's outbound subnet to their local DNS VMs; client traffic keeps its original source address.
- With `inspect_browser_probe=true`, the West Europe firewall logged an Allow for the on-premises HTTP probe. With `deny_onprem_browser_probe=true`, a fresh connection timed out and the firewall logged a Deny. The temporary deny rule was removed, and HTTP access was verified again. Keep `inspect_browser_probe=true` on subsequent plans to preserve those inspection routes.
- The Sweden Foundry account, project, private endpoint, and model deployments were provisioned. Private DNS and TCP/443 from the on-premises emulator passed; a Content Understanding inference request was not tested.

## 3. Add Israel Central and stage the cutover

The [Israel Central Terraform layer](./infra/israel-central) is deployed. The [Israel links layer](./infra/israel-links) manages the two Israel site VPNs and both ends of the direct West Europe–Israel BGP VPN (`israel-links.tfstate`). Both West Europe site VPNs remain in place. After the second rehearsal, the replacement AKS smoke app and spoke are active in Israel Central (`10.42.128.0/17`).

To replan the links, use `infra/run-layer.sh israel-links plan` on the runner with `TF_VAR_israel_bgp_ip` set to the deployed gateway's BGP address. Load `TF_VAR_onprem_israel_psk`, `TF_VAR_gcp_israel_psk`, and `TF_VAR_inter_hub_psk` from the matching runner-only `.local` files under `infra/israel-links/`. Omitting the inter-hub PSK would plan to delete those connections; do not apply such a plan. The emulator routers have no route maps on their Israel peers and can re-advertise West Europe routes to Israel. Their West Europe policies are unchanged. If the baseline router Run Command is rerun, reapply the affected Israel router configuration and verify both sessions.

With both GCP VPNs up, on-premises received `10.70.0.0/24` from each hub with equal AS-path length. FRR selected Israel Central because its next-hop metric was lower. GCP selected West Europe for `10.60.0.0/24` because its AS path was shorter. HTTP passed in both directions despite the different paths. Recheck both directions before testing stateful inspection.

To check pod egress before adding Israel, apply [the curl pod](./infra/west-europe/curl-test-pod.yaml) in the `default` namespace of each West Europe cluster using `kubectl apply` (or AKS Run command with the manifest attached). Once both pods are ready, run `bash infra/west-europe/test-curl.sh` from the repo on a machine with Azure CLI and `jq`. The script reports all four site probes and both private AKS frontends from each pod, and exits nonzero if any check fails. A successful Windows-client probe does not establish pod reachability.

Initial pod results: AKS 1 reached its own private frontend; AKS 2 reached its own frontend and the West Europe web probe. Both pods timed out to Sweden Central, on-premises, GCP, and the other cluster's frontend. AKS 1 also timed out to the West Europe web probe. Do not use these baseline results as evidence of successful cross-site pod egress.

1. Deploy the Israel hub, firewall, regional resolver, AMPLS, and **empty** replacement AKS spoke. Leave `deploy_aks1=false` and the spoke detached while it duplicates the existing `/17`. Bring up the inter-region VPN with BGP and verify exchange of the non-overlapping prefixes; the replacement spoke must not be advertised yet.
2. Bring up the new on-prem and GCP links to Israel using BGP. Keep the existing West Europe paths available for rollback. During coexistence, deliberately control which paths are preferred using route policy where supported, or isolate testing to lab prefixes. Check for asymmetric routing or unexpected equal-cost paths rather than assuming the newest tunnel wins.
3. Link the private DNS zones to both resolver VNets and configure per-region forwarding. Validate the Israel inbound endpoint directly and through each client's normal DNS path before switching conditional forwarders.
4. Run cutover tests with all four external links up. If retirement is planned, simulate withdrawing the West Europe links in the lab without deleting their configuration and verify the remaining paths. Do not retire the actual links before migration is complete and those paths have passed validation.

### Target design: firewall-routed workloads and hybrid DNS

The private HTTP and DNS paths below have been implemented for the lab probes. The active Israel AKS 1 cluster uses user-defined routing for internet egress through Azure Firewall. West Europe AKS outbound mode was not changed. All four site-to-site VPNs remain configured.

| Flow | Intended path and routing controls |
|---|---|
| East-west: AKS to another spoke | Azure CNI Overlay translates pod traffic to the node's private IP. Use destination-prefix UDRs on the initiating and returning workload subnets so both directions traverse Azure Firewall. Do not rely on hub peering alone for spoke transit. |
| North-south: AKS to/from on-premises or GCP | Use branch-prefix UDRs on the AKS node subnet and an active AKS spoke-prefix UDR on the regional `GatewaySubnet`, both pointing at the regional firewall. Keep gateway route propagation enabled on `GatewaySubnet`; verify the firewall has routes onward to the VPN gateway and back to the spoke. Keep the two directions on the same stateful inspection path. |
| North-south: AKS to the internet | Use the firewall as the default next hop and AKS `userDefinedRouting` outbound mode instead of load-balancer-managed egress. Permit and test required AKS dependencies before enforcing the default route. The firewall provides public SNAT on the internet path; retain node source IPs for private lab traffic using network rules and the appropriate private SNAT settings. The private AKS ingress VIP remains separate. |
| Cross-region: AKS to a spoke in another Azure region | Use the direct West Europe–Israel VPN with regional firewall steering and the existing West Europe–Sweden peering. Do not count a route re-advertised through an emulator as inter-region connectivity. |

A default route alone does not override more-specific peering, BGP, or private endpoint routes. Verify effective routes on both ends; where Private Link inspection is required, handle private endpoint network policies and effective routes explicitly. Scope inspection to routed workload traffic, not same-cluster service traffic, platform DNS, or VPN control-plane traffic.

**DNS:** Keep the pod on CoreDNS for Kubernetes service discovery. Configure CoreDNS to send the hybrid and private service zones to the active region's Private Resolver **inbound** IP (`10.42.2.4` in West Europe or `10.42.18.4` in Israel). Allow UDP and TCP 53 to that specific IP. The inbound resolver answers linked Azure private zones; for `onprem.lab.internal` and `gcp.lab.internal`, its forwarding rules use the regional **outbound** endpoint to query the emulator DNS servers. Avoid rules that forward a zone back to the same inbound endpoint.

The emulator router does not need to rewrite the pod's query to the inbound IP. The legacy SNAT applies to a **different packet**: the resolver's forwarded query to the emulator DNS server. Replace that workaround with explicit, DNS-only policy and return routing: permit the resolver outbound ranges (`10.42.2.16/28`, `10.42.18.16/28`) to reach the specific emulator DNS servers on UDP/TCP 53, including forwarded traffic on the router's LAN-facing NSG path and the DNS server's guest policy. Verify that DNS replies use the intended VPN and, where inspected, cross the same firewall. Do not remove the West Europe SNAT until the untranslated path has passed tests; stage and verify Israel independently of the `/17` cutover.

**Acceptance before a retry:** Verify the full DNS and HTTP paths from the active West Europe pod. While the duplicate Israel AKS spoke is isolated, verify Israel's regional resolver and both emulator names from the Israel hub test VM, then repeat from the replacement pod after attachment. Fresh private HTTP tests must show the expected node source IP and matching firewall allow logs; a scoped deny test must show there is no bypass for the tested flow. Check effective routes and packet direction on both sides; a DNS answer or HTTP 200 alone does not prove the firewall was in the path.

## 4. Test matrix

### AKS 1 migration rehearsal: before and after

The November rehearsals below prebuilt Israel AKS. For the next rehearsal, use the new [build-at-cutover sequence](#build-israel-aks-at-cutover).

**Second rehearsal (2026-11-23):** After replacing emulator DNS SNAT with narrow TCP/UDP 53 rules and applying each cluster's regional CoreDNS forwarding, both pods resolved the on-premises and GCP web names and all three private Blob names. All five private lab pages returned HTTP 200 from West Europe before cutover and from Israel afterward. The Israel frontend `10.42.129.6` also returned HTTP 200 from the Israel pod. Firewall logs corroborated the pod's private HTTP paths: Israel Firewall logged all five destinations after cutover, and West Europe Firewall also logged the West Europe and Sweden requests. A Sweden capture confirmed a completed HTTP exchange with node source `10.42.129.5`.

**Public egress follow-up:** Israel AKS 1 changed to `userDefinedRouting` after its node subnet default route and the firewall application rules were in place. The Israel pod returned HTTP 200 from `https://www.microsoft.com/`; Israel Firewall logged `Allow` on `lab-https`. The same pod still passed all five private HTTP probes, the local AKS frontend check, and all five DNS lookups after the change. To reproduce the live configuration, use `aks1_firewall_internet_egress=true` and `inspect_aks1_private_traffic=true` for the Israel root.

**Withdrawal gate:** Removing the source spoke peerings alone did not withdraw `10.42.128.0/17`: a West Europe `GatewaySubnet` UDR still originated the prefix. Remove that source gateway UDR as part of withdrawal, verify the prefix is absent from both gateways, then attach the destination spoke and add its gateway UDR. Reverse that sequence for rollback. With Israel active, use `west_owns_aks1_prefix=false` in West Europe. The private-routing UDRs, NSG rules, and CoreDNS changes were applied directly; reconcile any unmanaged route tables/associations and regional input values with Terraform state before a full regional apply.

**Failover drill (14:21–14:24 UTC):** Administratively shut only the on-premises BGP session to Israel (no IPsec shutdown). The on-premises router selected West Europe (`10.42.0.62`, AS path `65010 65020`); five Windows HTTP samples to the AKS VIP returned 200. The restore timer brought the session back and both branch routers again selected direct Israel (`65020`). This tests BGP path failover, not physical tunnel loss, GCP failover, or DNS resolver failover; the sampled requests do not establish zero packet loss.

#### First rehearsal and rollback

**Status (2026-11-23): Cutover rehearsed and rolled back.** The `/17` was absent from both gateways' advertisements at 13:21:55 UTC. By 13:24:25 UTC both branch routers selected Israel (`10.42.16.62`, AS `65020`) and both Windows clients got HTTP 200 from the unchanged VIP `10.42.129.6`. All four site BGP sessions remained connected. The hybrid DNS regression triggered rollback. Israel's withdrawal was verified at 13:27:36 UTC before reattaching West Europe. West Europe hub transit is restored and its gateway again advertises the `/17` to on-premises with AS path `65010`; the Israel spoke has no peerings.

**Israel pod results (13:24 UTC):** The same pod manifest returned HTTP 200 for its own VIP and the Israel web probe. The on-premises, GCP, West Europe and Sweden HTTP timeouts were already present in the West Europe baseline. All three Blob names continued to resolve privately. The two emulator web names regressed from correct private answers to timeouts.

**DNS root-cause evidence:** Both emulator names still timed out from the replacement pod after it was isolated again, while its local VIP and Israel Blob lookup passed. The Israel hub VM independently reproduced the GCP name timeout. A capture on the GCP router saw the forwarded queries enter the Israel tunnel and leave toward `10.70.0.10:53` with untranslated source addresses in `10.42.18.16/28`. Network Watcher evaluates that forwarded flow as denied on both router NSGs. The DNS-specific SNAT policy in the [router template](./infra/emulators/router-configure.sh.tftpl) matches only West Europe's resolver subnet (`10.42.2.16/28`). Israel's outbound resolver traffic therefore lacks the handling provided for West Europe. Verify both Israel-to-emulator DNS paths independently of AKS before retrying. This explains the hybrid DNS regression, not the pre-existing pod HTTP timeouts.

**Measured baseline, 12:58 UTC:** West Europe AKS 1, `default/lab-curl`, pod UID `05c07b03-ce7f-437d-8e5b-50743bf95b06`, node private IP `10.42.129.5`. The pod used its normal cluster DNS at `10.240.0.10`. HTTP probes bypassed proxies and used a four-second connection timeout.

| HTTP destination | Observed result |
|---|---|
| On-premises `10.60.0.12` | Connection timed out |
| GCP `10.70.0.12` | Connection timed out |
| West Europe `10.43.2.10` | Connection timed out |
| Sweden Central `10.44.1.5` | Connection timed out |
| Israel Central `10.42.17.10` | Connection timed out |
| Source AKS 1 private frontend `10.42.129.6` (control) | HTTP 200 |

| DNS lookup | Final IPv4 answer |
|---|---|
| `web.onprem.lab.internal` | `10.60.0.12` |
| `web.gcp.lab.internal` | `10.70.0.12` |
| West Europe Blob | `10.42.3.5` |
| Sweden Central Blob | `10.44.1.68` |
| Israel Central Blob | `10.42.19.4` |

Both emulator routers selected the direct West Europe next hop `10.42.0.62` for the node in `10.42.128.0/17`. On-premises also saw a longer path via Israel (`65020 65070 65010`), but did not select it. This verifies return-route selection for the node prefix, **not** the actual forward and return path of the failed HTTP flows.

The AKS node itself also timed out to all five pages, so the failure is not specific to the pod. The West Europe probe returned HTTP 200 locally, and Network Watcher confirmed that its inbound NSG allows TCP/80 from the AKS node IP. However, the probe NIC had no specific effective route back to `10.42.128.0/17`. AKS 1 and the West Europe probe live in different spokes; their separate hub peerings do not provide spoke-to-spoke transit by themselves. A capture on the probe observed no matching HTTP packets during the node test. Restore and verify the intended connectivity for each required destination before rerunning the rehearsal; the West Europe finding does not establish the cause of every timeout.

Use the [same test pod manifest](./infra/west-europe/curl-test-pod.yaml) on West Europe AKS 1 before cutover and on the replacement Israel Central AKS 1 afterward. These are separate pod instances on separate clusters; record the cluster, pod UID, node, and UTC timestamp for each run. Keep AKS 2 and all four site-to-site VPNs unchanged during the rehearsal.

1. **Preflight and baseline.** Confirm West Europe AKS and the test dependencies are running and all four branch BGP sessions are established. Verify on-premises and GCP select West Europe for `10.42.128.0/17`. Keep the empty replacement spoke isolated. Run the environment and firewall checks below and the workload checks from the West Europe pod. Do not start cutover if a required baseline check fails.
2. **Withdraw, verify, then attach.** Detach the West Europe AKS 1 spoke using the [cutover Terraform layer](./infra/aks1-cutover). Before attaching the replacement, verify the `/17` is absent from both emulator routers and that Israel no longer learns a West Europe-sourced copy through a branch. Then attach the Israel spoke with gateway transit. Verify both emulator routers select the Israel-originated `/17`. Record the withdrawal and recovery timestamps and check the private application frontend from both sites.
3. **Build and repeat from Israel.** Create the Israel cluster and workload as described below, then rerun the same checks from the replacement pod. If a check fails or the outage exceeds the maintenance window, detach Israel, verify withdrawal of its `/17`, and only then restore West Europe.

### Build Israel AKS at cutover

1. **Before the maintenance window:** Apply [Israel Central](infra/israel-central) with `deploy_aks1=false`, `inspect_aks1_private_traffic=false`, and `aks1_firewall_internet_egress=false`. Verify the West Europe clusters and the regional test environment. The Terraform plan must not create Israel AKS or attach its spoke.
2. **During the window:** Detach West Europe AKS1 with `attached=false` in [the cutover stack](infra/aks1-cutover); keep the West Europe cluster for rollback. Remove the West Europe `GatewaySubnet` route for the `/17` (`west_owns_aks1_prefix=false`), then verify the prefix is withdrawn on both gateways and both branch routers. Do not move on based only on Terraform success.
3. **Attach Israel:** Point the cutover stack at the Israel hub and spoke and apply `attached=true`. Verify the peerings are **Connected**, Israel owns the `/17`, and the runner can reach the Israel spoke. Do not advertise both copies of the prefix.
4. **Create AKS:** Review and apply the Israel stack with `deploy_aks1=true`, `israel_owns_aks1_prefix=true`, `inspect_browser_probe=true`, `inspect_aks1_private_traffic=true`, and `aks1_firewall_internet_egress=true`. The stack requires matching hub/spoke peerings with gateway transit and installs the firewall route before provisioning the private, UDR-based cluster. Confirm the firewall allows required AKS dependencies. Then deploy the app and validate DNS, HTTP, and telemetry before closing the window.
5. **Rollback:** While the Israel spoke is still attached, apply `israel_owns_aks1_prefix=false` to remove its `/17` gateway route. Keep `deploy_aks1=true` if retaining an already-created Israel cluster; turning it off plans cluster deletion. Then detach Israel using the cutover stack, confirm withdrawal, and restore West Europe peerings and route ownership. Do not reapply the Israel root with `deploy_aks1=true` while detached: the peering lookup will fail.

### Before-and-after environment and AKS checks

Use the **same checks** for `pre` (West Europe active) and `post` (Israel Central active). Run all five VM probes in each phase, then run the AKS and correlated firewall checks below. Keep the results for each phase separately; a successful pre-cutover run cannot substitute for a post-cutover run.

After both regional foundations exist, replan and apply [baseline-links](infra/baseline-links) to publish the probe names in `azure.lab.internal`, link both AKS1 VNets, and make both regional private AKS API zones visible through either resolver. The branch DNS servers already forward these namespaces to Azure. From **each** of the five Windows test VMs, run [the migration probe](infra/test-pre-migration.ps1) with its site code (`we`, `il`, `se`, `onprem`, or `gcp`). It checks all five site names through the VM's configured DNS, then makes an HTTP request **by name**, checking the actual peer IP, HTTP 200, and the expected page heading. Keep all 25 results. Do not substitute an IP-only test or treat a failed required pair as a pass.

The branch router NSGs allow only the three Azure test VM IPs to reach each branch web probe on TCP/80. For Sweden probe traffic through the VPN, West Europe's gateway steers packets to Sweden's two test IPs through West Europe's firewall; Sweden steers replies to the branch subnets and both Israel test IPs through that same firewall.

```powershell
.\test-pre-migration.ps1 -Site se -Phase pre
```

For the workload gate, deploy the regional `smoke-app.yaml` and the [same test pod](infra/west-europe/curl-test-pod.yaml) to the active AKS1. It must serve `aks1.azure.lab.internal` on the reused private VIP `10.42.129.6`. From the **on-prem Windows client**, use `kubectl` and its Entra authentication plugin with a context for that phase's private API. Use only `get` on the test pod and `create` on `pods/exec` permissions as needed; don't copy admin credentials. Check the expected API IP from Azure rather than from the DNS reply under test. Ensure the private API zone is visible through the on-prem conditional forwarder. Do not substitute Azure `aks command invoke`: that does not prove a direct branch-to-cluster path.

```powershell
# Before cutover: use West Europe context, private API FQDN and expected API IP.
.\test-pre-migration.ps1 -Site onprem -Phase pre -KubeContext $context `
    -AksApiFqdn $apiFqdn -AksApiPrivateIp $apiIp -WriteAksEvidence .\pre-aks.json
# After cutover: use Israel context, private API FQDN and expected API IP.
.\test-pre-migration.ps1 -Site onprem -Phase post -KubeContext $context `
    -AksApiFqdn $apiFqdn -AksApiPrivateIp $apiIp -WriteAksEvidence .\post-aks.json
```

The script verifies the private API name, runs authenticated `kubectl` from on-prem, checks the application frontend by name, and reaches all five web names **from inside the pod**, without a proxy or DNS override. It saves fresh node and request-window evidence only if those checks pass. Copy the resulting JSON, not the kubeconfig, to the active region's test VM. With a managed identity authorized to query the private workspace, verify the on-prem app request and all five pod flows against **that region's firewall**:

```powershell
# Run in West Europe before cutover, in Israel after cutover.
.\test-pre-migration.ps1 -Site we -Phase pre -WorkspaceId $workspaceId -ReadAksEvidence .\pre-aks.json
.\test-pre-migration.ps1 -Site il -Phase post -WorkspaceId $workspaceId -ReadAksEvidence .\post-aks.json
```

This gate expects `Allow` entries for the on-prem client to the private API on TCP/443 and app VIP on TCP/80, and for the pod's node source to each test site on TCP/80. The node source accounts for Azure CNI Overlay SNAT. Check effective forward and return routes separately when proving symmetric inspection. An HTTP success with missing logs is **not** a pass. Confirm the AKS1 inspection routes and TCP/80 and TCP/443 policy for the active region rather than assuming a BGP-only path was inspected.

For firewall evidence, run the same probe **inside each regional Windows VM** (`we`, `il`) with Azure CLI signed in as an identity that can query that region's private Log Analytics workspace. Pass the workspace's **Workspace ID** (GUID, not ARM resource ID):

```powershell
.\test-pre-migration.ps1 -Site we -WorkspaceId '<west-europe-workspace-guid>'
.\test-pre-migration.ps1 -Site il -WorkspaceId '<israel-central-workspace-guid>'
```

Each invocation sends a fresh cross-region HTTP request and queries the local workspace for an `AZFWNetworkRule` **Allow** matching the regional firewall, source, destination, and TCP/80 since the probe began. It waits for ingestion and fails if the row is absent. If the query itself fails, check the VM's DNS and HTTPS path to the regional AMPLS query endpoint and the signed-in identity's workspace permissions. A successful page alone does not prove inspection; if the intended route does not use that region's firewall or applies SNAT, verify the expected path and tuple before changing the test.

| Check from each pod | Destinations and evidence |
|---|---|
| HTTP by IP | On-Premises `10.60.0.12`, GCP `10.70.0.12`, West Europe `10.43.2.10`, Sweden Central `10.44.1.5`, and Israel Central `10.42.17.10`. Capture HTTP status, site heading, and duration. Log any site with no designed path separately; a timeout alone does not establish its cause. |
| DNS through the pod's normal resolver | Resolve `web.onprem.lab.internal`, `web.gcp.lab.internal`, and the three regional Blob account hostnames under `blob.core.windows.net`. Record the final A answers or the DNS error. Expect the web probe IPs above and the corresponding private Blob endpoint IPs. Compare with direct regional resolver queries where reachable; a correct DNS answer does not prove service reachability. |
| Forward and return path | Use the node NIC's effective route for each destination and both emulator routers' BGP/forwarding tables. Correlate a fresh HTTP request with tunnel counters, a scoped packet capture, or firewall logs as appropriate. Record the observed next hop and hub in each direction. |

For emulator traffic, the expected short path is through **the active AKS region's hub and its direct site VPN**, not a detour through the other hub or the other emulator. A successful `curl`, a pod route to its default gateway, or a shorter BGP AS path alone does not prove that the packets took that path. Verify the cross-region routes separately.

Record one row per check: `UTC time | phase | cluster/pod UID | destination | expected path or DNS answer | observed result | pass/fail/not tested`. Keep raw logs with credentials and sensitive identifiers out of Git.

| ID | Test | Expected evidence |
|---|---|---|
| R1 | On-prem -> West Europe and Israel AKS | Both private frontends answer. Verify selected forward and return paths match the agreed policy while both regional VPNs are up. |
| R2 | GCP -> both Azure regions; on-prem <-> GCP if required | Each side learns the expected prefixes, selects the intended paths while both regional VPNs are up, and passes HTTPS in both required initiation directions. |
| F1 | On-prem -> West Europe AKS, BGP-only comparison | With no steering routes in the test path, HTTPS succeeds and does not traverse either firewall. Confirm chosen next hops and working diagnostics; absence of a log entry alone does not prove bypass. |
| F2 | Verify firewall inspection before and after cutover | Before cutover, confirm AKS 1 traffic traverses West Europe Firewall; after cutover, confirm it traverses Israel Central Firewall. Verify effective routes in both directions, a matching `AZFWNetworkRule` allow log, and a reversible deny rule that blocks a fresh test connection. |
| D1 | Query both inbound VIPs, then query through normal on-prem and GCP DNS | Both Azure endpoints give consistent answers for linked zones. Both site clients resolve regional app records and required AKS API records. Verify UDP and TCP and capture TTLs. |
| D2 | Pods in both regions -> on-prem and GCP DNS | Regional forwarding returns the authoritative private IPs. Check that nonexistent names fail as expected rather than timing out in a forwarding loop. |
| I1 | On-prem/GCP -> private HTTPS endpoint in each region | DNS, TLS hostname, HTTP status, and response region match. An internet-only test client without private network access cannot reach the private frontend. |
| I2 | Windows test VMs -> private HTTP test sites by IP | From each Windows VM, open each expected reachable `http://<private-ip>/` URL in a browser and verify the large site heading matches the destination. Record source, destination, and result. Repeat before and after cutover for the sites deployed in each phase. For inspected paths, correlate with the intended firewall's TCP/80 network-rule logs. |
| E1 | Pod in each region -> on-prem and GCP HTTPS | Destination records the expected source identity/IP for the selected CNI mode; response succeeds and observed routing and inspection match policy. |
| E2 | Pod in each region -> controlled public HTTPS endpoint | Destination records the expected public egress IP and regional egress behavior. If testing forced egress, verify intended allow/deny and AKS dependency connectivity separately. |
| H1 | Withdraw a single tunnel in a redundant site VPN | Measure BGP convergence and application recovery over the surviving tunnel. Compare to the agreed recovery target. |
| H2 | Simulate loss of Israel transit after old links are withdrawn | On-prem loses the route through Israel to West Europe and cannot fail over to its resolver through that same hub. Separately test a resolver-only failure with routing intact. Observe what still works within West Europe. |
| M1 | Cut over the first AKS spoke with an identical `/17` | Old route is withdrawn before the replacement is advertised. On-prem and GCP select Israel; private app VIP/TLS and required firewall policy still work. AKS 2 stays reachable in West Europe. |
| M2 | Check Sweden, Blob Storage, and Key Vault from the moved spoke | DNS returns the intended private endpoints, approved HTTPS requests succeed, and forward/return routes and inspection match policy. Test this before declaring the first wave complete. |
| M3 | Roll back the first spoke | Disconnect and verify withdrawal of the Israel `/17` before reconnecting West Europe. Verify the app VIP, policies, and DNS recover without concurrent route ownership. |

## 5. Capture evidence and decide

Azure-side route checks (read-only):

```sh
az network vnet-gateway list-learned-routes -g "$ISRAEL_RG" -n "$ISRAEL_GW" -o table
az network vnet-gateway list-advertised-routes -g "$ISRAEL_RG" -n "$ISRAEL_GW" \
  --peer "$ONPREM_BGP_PEER_IP" -o table
```

Also check the West Europe gateway's learned routes, effective routes on representative Azure NICs, and on-prem/GCP router route tables. Compare source prefix, next hop, BGP AS path, and the return direction. See [Azure VPN Gateway CLI](https://learn.microsoft.com/en-us/cli/azure/network/vnet-gateway).

Run DNS and HTTPS probes from each appropriate client or pod, setting variables to the lab DNS names, resolver IP, and app frontend IP:

```sh
dig @"$RESOLVER_IP" "$APP_FQDN" A
dig +tcp @"$RESOLVER_IP" "$APP_FQDN" A
dig "$APP_FQDN" A
curl --fail --show-error --max-time 10 "https://$APP_FQDN/healthz"
curl --fail --show-error --max-time 10 \
  --resolve "$APP_FQDN:443:$APP_PRIVATE_IP" "https://$APP_FQDN/healthz"
```

The final probe bypasses the DNS lookup but keeps the hostname and TLS verification. A successful response there with a failed normal probe helps distinguish DNS from reachability. Record the test ID, phase, timestamp, source/destination, DNS answer, selected route, HTTP result, region marker, source IP at destination, and firewall verdict. For failover tests, record both route convergence and user-visible recovery.

**Acceptance:** Required routes work with all four external links up; DNS returns the intended regional addresses; ingress and egress match expectations; and the observed inspection paths meet policy. If post-migration retirement is planned, also validate the required routes without the West Europe links and assess the resulting dependency on Israel.

**Rollback:** If critical routes disappear, return traffic is asymmetric, DNS responses are wrong, or required inspection is bypassed, restore the previous West Europe VPN advertisements and preferences, restore the previous DNS forwarders and any changed inspection settings, and rerun baseline probes. Account for DNS caching. Preserve configuration and evidence before decommissioning legacy links or deleting lab resources.
