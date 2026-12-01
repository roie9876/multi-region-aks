# Multi-region AKS networking lab

Test what changes when a hybrid environment with one Azure region and one GCP region adds a second Azure region. The lab separates four questions: **Can traffic reach the destination? Does Azure Firewall actually inspect it? Does DNS return the right address? Where does AKS ingress and egress traffic flow?**

Start with the **[AKS migration lab report](./LAB-REPORT.md)** for the deployed before-and-after topology, BGP and DNS paths, measured test results, and failover evidence. AKS 1 finished the rehearsal active in Israel Central; AKS 2 stayed in West Europe. See the [bill of materials](./LAB-BOM.md) for the original scope and the [runbook](./LAB-RUNBOOK.md) for operational procedures.

The deployment lab uses two West Europe AKS spokes, Azure Firewall in both hubs, and a persistent Terraform runner in Sweden Central. The topology diagrams below describe the broader migration design; F5 and the third spoke are not required for this lab.

## Starting and target topologies

### Original deployed baseline (before Israel Central)

![Deployed Azure AKS migration lab topology with actual VNet ranges, including the on-premises emulator at 10.60.0.0/16](./architecture/05-current-lab.png)

The snapshot shows deployed network ranges and private addresses already documented in this repository. Unpublished endpoint addresses are omitted.

### Current state: West Europe transit

![West Europe connects to on-premises and GCP by site-to-site VPN and to Sweden Central by global VNet peering](./architecture/01-current-west-europe.png)

[Editable Draw.io diagram](./architecture/01-current-west-europe.drawio)

### Israel Central: first AKS spoke cutover

![On-premises and GCP each connect by site-to-site VPN to both Israel Central and West Europe during migration](./architecture/02-israel-central-first-spoke-cutover.png)

[Editable Draw.io diagram](./architecture/02-israel-central-first-spoke-cutover.drawio)

### Animated BGP cutover

![Four BGP sites: GCP, West Europe, Israel Central, and on-premises. Sweden peers with West Europe without BGP. AKS 1's /17 moves from West Europe to Israel Central after withdrawal; AKS 2 stays in West Europe.](./architecture/03-prefix-cutover-animation.svg)

[Open the animation on its own](./architecture/03-prefix-cutover-animation.svg). The on-premises FRR router (AS `65060`) and the GCP emulator (AS `65070`) each have separate VPNs to West Europe (AS `65010`) and Israel Central (AS `65020`). These are **eBGP** sessions because the peers are in different autonomous systems. All five VPNs, including the inter-hub link, stay up. The moving labels focus on BGP updates toward on-premises, and the green arrow shows its selected traffic path toward AKS. The highlighted AKS 1 spoke changes regions; the lab activates a separate replacement cluster rather than moving the existing cluster.

| Phase | From West Europe | From Israel Central | On-premises forwarding |
|---|---|---|---|
| Before migration | `65010` — origin; example LOCAL_PREF **200** | `65020 65070 65010` — relayed route seen in the baseline; example **100** | Direct to West Europe |
| Withdrawal gate | No `/17` | No `/17` | No exact `10.42.128.0/17` BGP route |
| After migration | `65010 65020` — backup via the inter-hub VPN, verified in the failover drill; example **100** | `65020` — new origin; example **200** | Direct to Israel Central |

**Two paths do not mean two origins.** Both on-premises VPNs and their eBGP sessions stay up during the migration, but the lab withdraws the West Europe origin and verifies that the `/17` is gone before attaching the Israel replacement. The AS paths are documented in the [runbook](./LAB-RUNBOOK.md#first-rehearsal-and-rollback) and [lab report](./LAB-REPORT.md#2-bgp-and-packet-routing).

**The Azure hubs have their own VNet-to-VNet VPN with eBGP.** After cutover, West Europe can learn Israel Central's `/17` over this link and advertise it back to on-premises as a backup. This is separate from the [Global VNet Peering](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-network-peering-overview) between West Europe and Sweden Central. Peering adds routes to the directly peered VNet's address space; it does not, by itself, exchange BGP routes or provide transit to other spokes.

**LOCAL_PREF is an optional on-premises policy, not what drove the lab cutover.** The lab selected the shorter direct AS path. To make that preference explicit, set a higher LOCAL_PREF on routes learned from the preferred neighbor, matching only `10.42.128.0/17`. Prefer West Europe before migration, then Israel Central once its direct route and application reachability are verified. This controls traffic **leaving on-premises**; it neither moves the prefix nor controls the return path. Check return routing separately, especially with stateful firewalls.

**Starting state:** West Europe connects to on-prem and a single GCP region using site-to-site (S2S) VPN with BGP. The hub VNet contains Azure VPN Gateway, Azure Firewall, and F5 ingress. All public application DNS records resolve to the West Europe F5 ingress frontend. A separate DNS spoke contains Azure DNS Private Resolver and is linked to Private DNS zones; three AKS spoke VNets peer with the hub. West Europe also has global VNet peering to Sweden Central for Azure Foundry Content Understanding. The AKS API and backends stay private, and Foundry, Blob Storage, and Key Vault use private endpoints.

**During migration:**

```text
On-prem and GCP each --- S2S VPN / BGP --- Israel Central
On-prem and GCP each --- S2S VPN / BGP --- West Europe
Israel Central --- proposed VNet-to-VNet VPN / BGP --- West Europe
West Europe --- Global VNet peering --- Sweden Central
```

Israel Central mirrors the West Europe design: VPN Gateway, Firewall, and a new F5 ingress in the hub, a separate DNS spoke with Private Resolver, and three AKS spokes by the end of the migration. On-prem and GCP each connect directly to **both Azure hubs** throughout the migration. Consider retiring the direct West Europe links only after the migration is complete and the remaining paths have been validated. One logical site connection can still have multiple tunnels for redundancy.

### Inter-region link and Sweden decision

- **VNet-to-VNet VPN with BGP** is the proposed Israel–West Europe link because both hubs keep their own gateways and customer wants route exchange between those gateways.
- **Global VNet peering** is an alternative, not a BGP session. Peerings aren't transitive, and a VNet with its own gateway can't use a peered VNet's remote gateway. A peering-only design must explicitly account for spoke and external transit rather than swapping only the hub link.
- **Sweden is not a BGP peer in either diagram.** If the West Europe–Sweden peering uses gateway transit and Sweden can use the remote gateway, verify whether West Europe advertises the Sweden VNet prefix and whether Sweden has return routes, including to the moved spoke. If Sweden must exchange routes over its own BGP session, explicitly design a Sweden gateway and VPN. Test Foundry resolution and HTTPS from the Israel AKS workload in either case. See [Azure VNet peering](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-network-peering-overview) and [cross-region gateway use](https://learn.microsoft.com/en-us/azure/vpn-gateway/vpn-gateway-different-region).

### One AKS spoke at a time: move the `/17`, not the original cluster

1. **Stage the replacement in isolation.** Recreate the first spoke's `/17` and subnets in Israel and build a replacement AKS cluster and app. Keep the identical prefixes disconnected from any common routed network during staging. Provide an isolated management path and a way to satisfy DNS, image, and egress dependencies; prove that path in the lab before relying on an isolated build.
2. **Transfer reachability.** Disconnect the old spoke from all shared routes and check that West Europe stops originating the `/17` (also check static routes, summaries, and more-specific routes). Keep the old VNet and AKS resource for rollback. Connect the new spoke with the required gateway transit, then verify the exact `/17` is originated by Israel only. Check on-prem, GCP, West Europe, and Sweden as applicable. Expect a cutover window; keeping the old resource does not preserve connectivity. For rollback, withdraw and isolate Israel before restoring West Europe.
3. **Prove the address and policy assumptions.** For a client-facing AKS internal load balancer, request the old private VIP in the new subnet if it is available and supported by the frontend. A recreated cluster's private API endpoint, node/pod IPs, and other private endpoint IPs are separate and do not automatically retain their old values. Keeping CIDRs and the app VIP helps preserve IP-based rules, but verify rule objects, source addresses/SNAT, DNS, and the actual inspection path in both directions. Recheck the two live West Europe spokes before repeating. See [AKS internal load balancer](https://learn.microsoft.com/en-us/azure/aks/internal-lb).

## Routing and inspection

### End-to-end BGP paths

Use route-based VPNs with BGP on all four external links and the proposed Israel–West Europe VNet-to-VNet VPN. Use distinct ASNs on the two Azure hubs and check for ASN reuse in transit. For AKS and DNS spokes that need gateway routes, enable **Allow gateway transit** on the hub side and **Use remote gateways** on the spoke side. Keep BGP route propagation enabled for the BGP-only baseline. Use Cloud Router for GCP.

| Flow | Intended path during migration |
|---|---|
| On-premises or GCP to AKS 2 or 3 | Prefer the direct West Europe tunnel: site -> West Europe VPN Gateway -> local AKS spoke. Return to the site through the same hub. |
| On-premises or GCP to AKS 1 (`10.42.128.0/17`) | Before cutover, use the direct West Europe tunnel. Withdraw only AKS 1's route and verify its removal at both sites before Israel Central originates the same `/17`. Then prefer the direct Israel tunnel and verify the return path separately. All four VPN links stay up. |
| Israel Central AKS to West Europe AKS or DNS, and back | Source spoke -> local VPN Gateway -> inter-region VPN -> remote VPN Gateway -> destination spoke. Verify each hub learns the other hub's required spoke prefixes. Hub peering alone does not provide spoke-to-spoke transit. |
| Israel Central AKS to the Sweden Foundry private endpoint, and back | Intended path: Israel hub -> inter-region VPN -> West Europe hub -> Sweden via existing Global VNet Peering. Verify that West Europe advertises the Sweden prefix, Israel learns it, and Sweden has a return route to Israel through supported gateway transit. Sweden has no BGP session. If those routes aren't present, design an explicit supported path before cutover. |

After cutover, West Europe may still re-advertise an Israel-learned **transit path** to `10.42.128.0/17`; that is not the same as West Europe originating the old spoke route. Verify route selection at on-premises and GCP rather than assuming the direct path wins. Check for covering summaries, more-specific routes, unintended equal-cost paths, and asymmetry. Compare each gateway's advertised and learned routes with the effective next hops on the workload subnets.

### Where to put UDRs

![Israel Central hub, AKS spoke and DNS spoke: the AKS node subnet has the firewall default route; GatewaySubnet and DNS inbound use specific routes, and the firewall subnet needs no UDR for the illustrated flows.](./architecture/07-hub-spoke-udr.svg)

**No UDR is needed for BGP exchange or basic reachability** when the expected routes propagate correctly. BGP does not insert Azure Firewall. For an inspected flow, configure the forward and return paths through the same stateful firewall. See [Azure Firewall hybrid routing](https://learn.microsoft.com/en-us/azure/firewall/tutorial-hybrid-portal-policy) and [Azure route selection](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-udr-overview).

**From a remote site to an Azure spoke:** On-premises or GCP traffic arrives over a site-to-site VPN. After the Azure VPN Gateway decapsulates it, the route table associated with `GatewaySubnet` determines the next hop for the packet's **destination IP**. For an inspected spoke, add a UDR for that destination prefix with next-hop type `Virtual appliance` and the local Azure Firewall's private IP. The gateway then sends matching traffic to the firewall before it reaches the spoke. For example, while West Europe hosts AKS 1, the gateway route is `10.42.128.0/17 -> 10.42.0.68` (West Europe Azure Firewall).

**From the spoke back out:** On the AKS node subnet, use specific routes for the remote-site prefixes so replies traverse the same firewall. For AKS-initiated internet traffic, put `0.0.0.0/0 -> Azure Firewall` on the **AKS node subnet**, not on `GatewaySubnet`, and use the AKS `userDefinedRouting` outbound type.

| Where | UDR when inspection is required |
|---|---|
| Destination hub's `GatewaySubnet` | For VPN-to-local-spoke inspection, route each **local destination** spoke prefix to the local Azure Firewall private IP (`Virtual appliance`). Keep gateway route propagation enabled; do not put a `0.0.0.0/0` UDR here. Remove or adjust any stale West Europe local-spoke UDR for `10.42.128.0/17` and add the Israel equivalent if inspection is required. |
| AKS or DNS spoke subnet carrying the return flow | Route the relevant on-premises, GCP, or remote-region destination prefixes to the **local** firewall. With BGP propagation enabled, use specific routes that match the effective BGP prefixes: a `0.0.0.0/0` UDR does not beat a more-specific BGP route. Apply the route table to the subnet that actually carries the traffic, which depends on the AKS networking mode. |
| Azure Firewall subnet | No blanket UDR for the hybrid transit baseline. Verify that the firewall can reach local spokes and that it learns the required remote prefixes via the gateway. Treat internet forced tunneling separately. |
| F5 and private endpoints | VPN UDRs do not automatically inspect these flows. Verify the F5 backend and return next hops, accounting for proxying or SNAT. For private endpoint traffic, check effective routes and route-table network policies before adding overrides. |

Example: `on-premises -> Israel VPN Gateway -> Israel Azure Firewall -> AKS 1`; the response must return `AKS 1 -> same firewall -> Israel VPN Gateway -> on-premises`. For cross-region inspection, decide which firewall inspects the flow and validate both directions before extending the UDR pattern. If mandatory private inspection without workload UDRs is required, evaluate Standard Azure Virtual WAN with Azure Firewall and Private Traffic Routing Intent separately.

## Address plan: a `/17` AKS spoke

**An AKS spoke VNet can use a `/17`; AKS does not require a `/16`.** For the migration test, use `10.42.128.0/17` as the example spoke VNet address space and `10.42.129.0/24` as an example node subnet within it. Stage the same `/17` in Israel Central in isolation. Keep all four site-to-site VPN links up, verify that on-premises and GCP no longer learn the `/17` from West Europe, and then originate it from Israel Central.

The shared `10.42.0.0/16` is an IPAM planning block, not a VNet spanning both regions. It contains only two non-overlapping `/17`s, so it cannot fit three `/17` spokes. Confirm the actual allocations for all spokes, hubs, DNS VNets, and Sweden.

### Smaller examples for basic transit tests

The `/24` spoke examples below are for basic transit tests only; they do not represent the `/17` cutover.

| Allocation | Planning block | Example networks |
|---|---|---|
| West Europe | `10.42.0.0/20` | Hub `10.42.0.0/24`; AKS spoke `10.42.1.0/24` |
| Israel Central | `10.42.16.0/20` | Hub `10.42.16.0/24`; AKS spoke `10.42.17.0/24` |
| Emulated on-prem | Outside the Azure parent | `10.60.0.0/24` |
| GCP VPC subnet | Outside the Azure parent | `10.70.0.0/24` |

If a connected West Europe VNet already **has** the full `/16` configured, resolve the overlap before connecting the new `/17` spoke; unused addresses are still part of that VNet. A `/16` **BGP summary** is a separate issue: check whether it would still attract traffic to West Europe after the `/17` is withdrawn.

Check for overlap with on-premises and GCP ranges. Size the node, pod, and service ranges for expected scale and upgrade surge. With Azure CNI Overlay, pods use a separate CIDR; with Azure CNI Pod Subnet, pods consume VNet addresses. See [Azure VNet address-space rules](https://learn.microsoft.com/en-us/azure/virtual-network/virtual-networks-faq) and [AKS IP address planning](https://learn.microsoft.com/en-us/azure/aks/concepts-network-ip-address-planning).

## DNS across West Europe, Israel Central, and Sweden Central

### Why two private resolvers?

**Two resolvers are required, even without a failover requirement, if workloads in both regions must use Azure-provided DNS with forwarding rulesets linked directly to their VNets.** Azure only supports ruleset links within the same region, so that design needs a resolver and ruleset in both West Europe and Israel Central. If workloads can send queries to a reachable resolver's inbound endpoint instead, one resolver can serve all three regions.

The lab uses two resolvers to give each AKS region a local inbound endpoint and to support DNS failover. Both resolver VNets link to the **same Azure Private DNS zones**, so either resolver can return the private IP of a service in West Europe, Israel Central, or Sweden Central without forwarding the lookup to the service's region.

With only West Europe, clients that rely on its resolver lose that DNS path if the region or the path to its inbound endpoint becomes unavailable. On-premises DNS can use the Israel inbound endpoint as a second target for the same conditional forwarders. Azure workloads normally use their local resolver; cross-region fallback for those workloads must be configured and tested separately. The [DNS failover tutorial](https://docs.azure.cn/en-us/dns/tutorial-dns-private-resolver-failover) illustrates the two-inbound-endpoint pattern. The lab verified DNS resolution from both AKS regions, but the BGP failover drill did **not** verify automatic DNS failover.

### Inbound and outbound DNS

| What the client asks for | How the query is answered |
|---|---|
| **On-premises → Azure private name**, such as a Blob endpoint | The client asks its on-premises DNS server. A conditional forwarder sends the query to a reachable Azure resolver **inbound endpoint**. Azure DNS resolves the name using the linked private zone. This lookup does not need an outbound endpoint. |
| **Azure → Azure private name**, such as the Sweden Foundry endpoint | In the lab, AKS CoreDNS forwards selected names to the local resolver's **inbound endpoint**. The resolver answers from the same linked private zones. CoreDNS still resolves Kubernetes service names locally. |
| **Azure → on-premises or GCP name**, such as `web.onprem.lab.internal` | CoreDNS sends the query to the local resolver's **inbound endpoint**. The forwarding ruleset linked to the resolver VNet matches `onprem.lab.internal` (or `gcp.lab.internal`). The resolver's **outbound endpoint** sends a **new DNS query** to the DNS server configured for that suffix over the private network. The resolver returns the answer to CoreDNS. The outbound subnet needs a working route to that DNS server, with UDP/TCP 53 permitted and a return path. |

**A forwarding ruleset changes who Azure DNS asks next, not who the workload asks first.** A VM using Azure-provided DNS still sends its query to `168.63.129.16`. Azure DNS checks linked Private DNS zones first. If no linked zone matches the name, an applicable rule in the VM's VNet ruleset tells Azure DNS which server to query through the resolver's outbound endpoint. For example, a rule for `onprem.lab.internal` sends `web.onprem.lab.internal` to the on-premises DNS server. If no rule matches either, Azure DNS continues without conditional forwarding.

**Ruleset links are regional; queries to an inbound endpoint can cross regions.** If an Israel Central VM must keep using Azure-provided DNS and have a ruleset linked directly to its VNet, it needs an Israel Central resolver and ruleset for that design, even if failover isn't required. Azure doesn't let you link the West Europe ruleset to an Israel Central VNet. Alternatively, the VM or its DNS forwarder can send queries to West Europe's inbound IP (`10.42.2.4`) if reachable. The West Europe resolver then applies the ruleset linked to its own VNet. See [Microsoft Learn: ruleset links](https://learn.microsoft.com/en-us/azure/dns/private-resolver-endpoints-rulesets#ruleset-links).

For Private Link, follow the [service-specific conditional forwarding guidance](https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-dns-integration). For example, forward `blob.core.windows.net` so Azure DNS can follow the public CNAME to the linked `privatelink.blob.core.windows.net` zone.

![Animated DNS walkthrough: West Europe answers both Blob lookups. When its VPN goes down, on-premises DNS times out and retries through Israel Central, which returns the same private IP.](./architecture/04-onprem-blob-dns-animation.svg)

[Static diagram](./architecture/04-onprem-blob-dns.png) · [Interactive walkthrough](./architecture/04-onprem-blob-dns.html) — download the HTML file and open it in a browser to replay all three queries through either resolver.

### Migrate the existing on-premises forwarder

For Blob Storage, configure one `blob.core.windows.net` conditional forwarder on the single on-premises DNS server. The addresses below are illustrative:

| Role during migration | Azure Private Resolver inbound endpoint |
|---|---|
| Preferred | West Europe (`10.42.2.4`) |
| Fallback | Israel Central (`10.42.18.4`) |

Both targets use the same `privatelink.blob.core.windows.net` zone and can resolve Blob accounts in West Europe, Sweden Central, and Israel Central. The fallback is for an unresponsive resolver or VPN path, not for an account hosted in a different region. The animation lets you select the fallback manually; verify automatic retry on your actual DNS server. The single on-premises DNS server remains a single point of failure.

1. **Today:** Clients query the on-premises forwarder, which sends matching Azure queries to the West Europe inbound resolver IP. Leave that path in place.
2. **Before cutover:** Deploy the Israel inbound endpoint and link the zones to both resolver VNets. Query each endpoint directly over its regional tunnel for names in all three regions. Verify the returned IP and test the actual service separately. Don't add Israel as a target until it answers correctly; an `NXDOMAIN` reply does not reliably trigger failover.
3. **During migration:** Add Israel Central as a second target for the same conditional forwarders. Prefer West Europe initially if the forwarder supports it; otherwise test how it selects and retries targets. Test UDP and TCP 53 over both paths and simulate losing each endpoint in turn. Either healthy resolver should answer for all three regions.
4. **Per application:** If the private VIP stays the same, BGP changes the path without requiring an app DNS change. If the VIP or AKS private API endpoint changes, update the applicable private record and allow for TTL and negative caching. Moving public app records to the Israel F5 is separate.
5. **After migration:** Keep both targets if regional DNS failover is required. If the West Europe VPN is retired later, first prove its inbound endpoint is reachable through an independent alternate path, or replace or remove that target.

### How VMs and pods resolve remote resources

| Query direction | Design |
|---|---|
| Israel Central VMs and AKS pods -> West Europe or Sweden private names | Configure the workload VNets to use the Israel inbound endpoint as custom DNS. Pods use CoreDNS; external names follow the cluster's upstream DNS to that endpoint. The linked zones return the West Europe or Sweden private IP. |
| West Europe VMs and AKS pods -> Israel or Sweden private names | Use the West Europe inbound endpoint in the same way. Shared zones return Israel and Sweden records locally. |
| Sweden workloads -> West Europe or Israel private names | Use Azure-provided DNS and link the required private zones to the Sweden workload VNet. Alternatively, configure Sweden to use the West Europe inbound endpoint over verified peering reachability. Sweden does not need its own resolver for shared Azure private zones. |
| Azure workloads -> on-prem or GCP names | In this centralized design, send matching queries to a reachable resolver's inbound endpoint. The ruleset linked to that resolver's DNS spoke VNet forwards them to the configured on-premises or GCP DNS server. Linking Private DNS zones alone doesn't enable forwarding for those suffixes. |
| On-prem or GCP -> Azure private names | Configure conditional forwarding for the applicable Azure suffixes to reachable Azure inbound endpoints. For default GCP Cloud DNS private forwarding, verify the `35.199.192.0/19` return route and UDP/TCP 53 policy. |

Avoid duplicate private zones for the same namespace and don't forward queries back to the same inbound endpoint. Use shared application FQDNs across clusters rather than another cluster's `*.svc.cluster.local` names. Test from an on-premises client and from a pod in each AKS region: first DNS resolution and the returned IP, then HTTPS/TLS and the return path. A correct answer does not prove that BGP, UDRs, or firewalls allow the connection.

## Azure Monitor Private Link (AMPLS) coexistence and AKS migration

The [West Europe](infra/west-europe/ampls.tf) and [Israel Central](infra/israel-central/ampls.tf) roots provision this drill with `enable_ampls_lab = true` (off by default). Both roots configure their own scope, endpoint, DNS zones, and Azure Monitor Agent collection for **AKS1 only**. Start with the shared West Europe test workspace, then [switch Israel to its own private workspace](#move-israel-aks1-to-its-own-workspace). Existing firewall diagnostics, AKS2, and the shared Blob DNS zone are unchanged. Do not attach the customer workspace or change production DNS for this test.

On the existing private Terraform runner, after restoring the [management and regional prerequisites](LAB-RUNBOOK.md), keep the opt-in flag set on all subsequent plans while the drill is active. Review each saved plan before applying it, including any AKS add-on update. Apply West Europe first and capture the baseline before planning Israel, which looks up the test workspace in the West Europe resource group.

```bash
export TF_VAR_enable_ampls_lab=true
bash infra/run-layer.sh west-europe plan
# Review and apply the West Europe plan, then run the baseline.
bash infra/run-layer.sh west-europe apply
bash infra/run-layer.sh israel-central plan
# Review before applying.
bash infra/run-layer.sh israel-central apply
```

Each root exposes `terraform output -json ampls_lab` after apply. Use the private endpoint ID to inspect its DNS records and obtain the expected IP for each hostname, not a single IP for the whole endpoint.

### Two scopes, two DNS views

The diagram shows the shared-workspace phase, before the Israel workspace cutover.

The lab follows the [separate-DNS topology in Microsoft Learn](https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/private-link-design#plan-by-network-topology). The two regions use **identical Monitor zone names but separate Azure DNS zone resources**. Each zone set is linked to that region's hub, DNS spoke, and AKS1 VNets only.

```mermaid
flowchart LR
    subgraph WE["West Europe"]
        WEAKS["AKS1 pod / Azure Monitor Agent"]
        WEDNS["West Europe DNS view<br/>Regional Monitor zones"]
        WEPE["Hub private endpoint<br/>10.42.3.0/24 subnet"]
        WEAKS -. "DNS lookup" .-> WEDNS
        WEDNS -. "A records map here" .-> WEPE
        WEAKS -->|"HTTPS 443"| WEPE
    end

    subgraph IL["Israel Central"]
        ILAKS["AKS1 pod / Azure Monitor Agent"]
        ILDNS["Israel Central DNS view<br/>Regional Monitor zones"]
        ILPE["Hub private endpoint<br/>10.42.19.0/24 subnet"]
        ILAKS -. "DNS lookup" .-> ILDNS
        ILDNS -. "A records map here" .-> ILPE
        ILAKS -->|"HTTPS 443"| ILPE
    end

    WEPE --> WESCOPE["ampls-aks-migration-lab-we<br/>Global scope"]
    ILPE --> ILSCOPE["ampls-aks-migration-lab-il<br/>Global scope"]
    WESCOPE -->|"Scoped resource"| LAW["One private Log Analytics workspace<br/>West Europe"]
    ILSCOPE -->|"Same scoped resource"| LAW
```

The DNS path is separate from the HTTPS path. With Azure-provided DNS, AKS1 can use the zones linked to its own VNet. If a client uses conditional forwarding instead, send Monitor queries to its regional resolver inbound endpoint: `10.42.2.4` in West Europe or `10.42.18.4` in Israel Central. Those are **DNS server IPs**, not the private endpoint IPs returned in answers.

| Private DNS zone name | Record example or purpose | West Europe view | Israel Central view |
|---|---|---|---|
| `privatelink.monitor.azure.com` | `api` for shared Azure Monitor queries; also regional agent configuration DCE records | `api` maps to a West Europe endpoint IP | Same `api` record name maps to an Israel Central endpoint IP |
| `privatelink.oms.opinsights.azure.com` | Workspace-specific agent endpoint | Shared workspace ID maps to a West Europe endpoint IP | Same workspace ID maps to an Israel Central endpoint IP |
| `privatelink.ods.opinsights.azure.com` | Workspace-specific Log Analytics ingestion | Shared workspace ID maps to a West Europe endpoint IP | Same workspace ID maps to an Israel Central endpoint IP |
| `privatelink.agentsvc.azure-automation.net` | Workspace-specific agent service endpoint | Regional zone group manages the West Europe records | Regional zone group manages the Israel Central records |
| `privatelink.blob.core.windows.net` | Existing workload Blob records | Shared zone, unchanged by AMPLS Terraform | Same shared zone, unchanged by AMPLS Terraform |

For example, the `api.privatelink.monitor.azure.com` A record could return `10.42.3.35` in West Europe and `10.42.19.35` in Israel Central. These IPs are illustrative; get the actual address for each hostname from the corresponding private endpoint's DNS configuration. Clients continue to use the normal Azure Monitor service hostname.

AMPLS is global; the **private endpoint** lives in the same region as its VNet. Add the test workspace as a scoped resource in **both** scopes. The scope controls private access, not where data is stored. Both AKS clusters can send to the same workspace while telemetry stays in West Europe. To move data residency, change the destination in a separate drill.

Do not register both private endpoints in the same Monitor zones or put both resolver IPs in one on-premises Monitor forwarder as interchangeable targets. Unlike the shared Blob view, either Monitor resolver can return a different private IP for the same name. If the customer keeps one DNS view, use one scope and one reachable endpoint instead.

**Treat Blob DNS separately.** AMPLS can also populate an agent solution-pack record in `privatelink.blob.core.windows.net`, which this lab already shares for workload storage. Do not register either test endpoint into that shared zone. Start with an isolated Monitor-only probe. If the agent under test needs the solution-pack record, use separate, test-only regional Blob views that include both the regional solution-pack record and any workload Blob records the test clients need. Swap the zone link only on those isolated test VNets; don't try to link two same-named zones to one VNet. Recheck workload Blob DNS and HTTPS from both views.

### Run the shared-workspace drill

1. **Baseline.** Create the West Europe AMPLS and endpoint. From a West Europe probe pod, capture the DNS answer and HTTPS destination for a shared Monitor query hostname (for example `api.loganalytics.io`, if used by the client) and the workspace-specific ingestion hostname. Get each expected IP from the private endpoint's DNS configuration, not from the DNS reply under test. Send a uniquely tagged test log and confirm it is queryable.
2. **Coexist.** Create the Israel AMPLS and endpoint without changing West Europe's zone records. Verify the same exact hostnames from both clusters; they must reach their respective regional private endpoint IPs. For the AKS probe, use a pod with `dig` and `curl` and the normal cluster DNS policy. Either link the zones to the AKS VNet for Azure-provided DNS or configure CoreDNS to send the required public Monitor suffixes to the regional inbound resolver (West Europe `10.42.2.4`, Israel `10.42.18.4`). Check the collection agent's own DNS path too; a probe pod does not prove that the agent uses CoreDNS. Add the required configuration and ingestion DCEs to the applicable scopes when testing Azure Monitor Agent over Private Link.
3. **Cut over one canary.** Start the same test workload on the Israel cluster and send a different marker to the same workspace. Query for both markers with their timestamps and cluster identities. Then stop only the West Europe canary, send a third marker from Israel, and confirm it arrives while an independent West Europe control probe still passes. If rehearsing the lab's reused `/17`, run the Israel pod probe only after attaching the replacement spoke; don't advertise the duplicate prefix from both regions.
4. **Negative check and rollback.** In an isolated Israel test pod, rerun the probe with the West Europe endpoint IP as the expected answer; it must fail. Confirm West Europe continues to work independently. If the Israel canary fails, restore the canary to West Europe without modifying the West Europe scope or zones. Keep test IDs, both DNS answers, TLS peer IPs, ingestion/query results, and rollback outcome.

Run the [path probe](infra/test-ampls-path.sh) from the repository root, once per hostname per cluster. Use the actual public service hostname, not its `privatelink` alias. Supply a context that can already reach the private AKS API:

```bash
bash infra/test-ampls-path.sh "$WE_CONTEXT" "$PROBE_NAMESPACE" "$PROBE_POD" "$MONITOR_HOST" "$WE_ENDPOINT_IP" /
bash infra/test-ampls-path.sh "$IL_CONTEXT" "$PROBE_NAMESPACE" "$PROBE_POD" "$MONITOR_HOST" "$IL_ENDPOINT_IP" /
```

The probe checks the A answer and the IP reached by a TLS-verified HTTPS request. An HTTP response such as `401` or `403` proves only that the endpoint answered, not that ingestion or querying works. A live pass requires querying the emitted test logs and checking the correct cluster identities. Sentinel connectors, Defender exports, and Application Insights telemetry require their own functional checks. For Azure Managed Prometheus, validate DCE ingestion through AMPLS and PromQL queries through the separate Azure Monitor workspace private endpoint; a Log Analytics pass does not cover either.

For the log canary, enable Container Insights on both test clusters with the same destination workspace and `ContainerLogV2` collection for the canary namespace. Run the following in a namespace already included in collection, using an approved image with `sh` available. Set `RUN_ID` to a unique alphanumeric run identifier and `PHASE` to `we-baseline`, `il-coexist`, or `il-cutover`. For the cutover phase, remove only the West Europe canary pod first.

```bash
kubectl --context="$CONTEXT" -n "$PROBE_NAMESPACE" run "ampls-canary-$PHASE" \
  --restart=Never --image="$CANARY_IMAGE" --command -- \
  sh -c 'while :; do printf "%s\n" "$1"; sleep 15; done' \
  canary "ampls-canary-$RUN_ID-$PHASE"
```

From a client in each DNS view, run this query against the same test workspace. Replace `<run-id>` and compare the latest sample with the expected cluster resource ID. Allow for normal ingestion delay, and clean up the canary pods after the drill.

```kusto
ContainerLogV2
| where TimeGenerated > ago(1h)
| extend Marker = tostring(LogMessage)
| where Marker startswith "ampls-canary-<run-id>-"
| summarize Samples = count(), LastSeen = max(TimeGenerated) by Marker, _ResourceId
```

### Move Israel AKS1 to its own workspace

After the shared-workspace drill passes, enable the second workspace on the Israel Central stack only:

```bash
export TF_VAR_enable_ampls_lab=true
export TF_VAR_enable_regional_ampls_workspace=true
bash infra/run-layer.sh israel-central plan
# Review workspace creation, the AMPLS scoped resource change, and the AKS1 collection changes.
bash infra/run-layer.sh israel-central apply
```

In this phase, **West Europe AKS1 → West Europe AMPLS → West Europe workspace** and **Israel Central AKS1 → Israel Central AMPLS → Israel Central workspace**. The Israel scope links to the new workspace instead of the West Europe workspace. Keep both flags set on subsequent Israel plans; disabling `enable_regional_ampls_workspace` would plan deletion of the Israel workspace, not just redirect ingestion.

The shared query hostname should still resolve to the local private endpoint in each region. Repeat the path probe with the **new Israel workspace's ingestion hostname**, then emit fresh, distinct markers from both clusters. Query each workspace from its own DNS view and confirm that each new marker lands only in its intended workspace. Allow for agent reconfiguration and ingestion delay. Historical logs stay in West Europe; verify access to them through the West Europe DNS view. This changes only AKS1 Container Insights, not Sentinel, Defender, or Prometheus destinations.

**Validation boundary:** Terraform validation, mocked plans, and the local probe rehearsal do not exercise Azure Private Link. Live ingestion, private queries, and both migration phases remain to be verified against a deployed lab.

Sources: [AMPLS topology](https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/private-link-design#plan-by-network-topology), [endpoint DNS records and validation](https://learn.microsoft.com/en-us/azure/azure-monitor/fundamentals/private-link-configure#review-and-validate-ampls-configuration), and [Container Insights and Managed Prometheus private ingestion](https://learn.microsoft.com/en-us/azure/azure-monitor/containers/kubernetes-monitoring-private-link).

## Application ingress and egress

- **Public ingress:** Keep public application records on the West Europe F5 until each app is ready to cut over. Validate the Israel Central F5 frontend for the app hostname, TLS, and reachability to the private AKS backend before changing its public DNS record. Leave apps that have not migrated on the West Europe F5. The `/17` BGP cutover does not update public DNS.
- **Private ingress:** Start with a simple HTTPS echo service in each cluster behind an Azure internal load balancer. Add a private Gateway/Ingress frontend later if host-based routing is part of the test; use its actual private frontend IP for the DNS record. Return a region identifier from each backend to prove which region served the request. Test the application endpoint separately from the private AKS API.
- **Private egress:** Test pods in both regions reaching controlled on-prem and GCP endpoints. Record the observed source IP; for example, Azure CNI Overlay SNATs traffic leaving the cluster to the node IP. Check routes, return paths, and firewall logs separately for each direction.
- **Internet egress:** Pick and document the AKS outbound type. If the lab must match the no-public-workload-IP constraint, do not use a `loadBalancer` outbound baseline that creates a public IP; use the approved egress path or a supported network-isolated configuration. If preserving firewall-controlled egress via AKS `userDefinedRouting`, document the required route separately from BGP transit. Confirm AKS dependencies remain reachable and measure the observed source IP for any approved egress.

## References

- [Azure VPN Gateway BGP transit](https://learn.microsoft.com/en-us/azure/vpn-gateway/configure-bgp), [BGP route behavior](https://learn.microsoft.com/en-us/azure/vpn-gateway/vpn-gateway-bgp-overview), and [peering gateway transit](https://learn.microsoft.com/en-us/azure/vpn-gateway/vpn-gateway-peering-gateway-transit)
- [Azure Firewall hybrid routing](https://learn.microsoft.com/en-us/azure/firewall/tutorial-hybrid-portal) and [Virtual WAN Routing Intent](https://learn.microsoft.com/en-us/azure/virtual-wan/how-to-routing-policies)
- [Azure DNS Private Resolver architecture](https://learn.microsoft.com/en-us/azure/dns/private-resolver-architecture), [endpoints and regional rulesets](https://learn.microsoft.com/en-us/azure/dns/private-resolver-endpoints-rulesets), and [cross-region DNS failover](https://learn.microsoft.com/en-us/azure/dns/tutorial-dns-private-resolver-failover)
- [Google Cloud HA VPN to Azure](https://docs.cloud.google.com/network-connectivity/docs/vpn/tutorials/create-ha-vpn-connections-google-cloud-azure) and [Cloud DNS forwarding zones](https://docs.cloud.google.com/dns/docs/zones/zones-overview)
- [Private AKS API](https://learn.microsoft.com/en-us/azure/aks/private-clusters), [AKS internal load balancer](https://learn.microsoft.com/en-us/azure/aks/internal-lb), [Azure CNI Overlay](https://learn.microsoft.com/en-us/azure/aks/azure-cni-overlay), and [AKS outbound types](https://learn.microsoft.com/en-us/azure/aks/egress-outboundtype)
