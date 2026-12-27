---
title: "Way Off The Mark"
date: 2026-12-19T17:57:30-05:00
draft: false
description: "Running two competing VPNs is a bad idea"
tags:
  - kubernetes
  - tailscale
---

## Why Use One Tunnel When Many Do Trick?

For context, I run a hybrid cluster, a mix of on-prem and cloud nodes. As such I run Tailscale on all nodes (not the Tailscale operator) to enable remote worker nodes to reach the local control plane. I also run Cilium as the CNI with Geneve tunnels. So traffic between nodes looks a little something like

```d2 {theme=200}
g: "" {
  grid-rows: 2
  grid-columns: 6
  grid-gap: 50
  style.opacity: 0

  a: pod A
  c: "Cilium\ngeneve"
  p: "outer pkt\n100.64.0.0/10\n→ 100.64.0.0/10"
  s1: " " {style.opacity: 0}
  s2: " " {style.opacity: 0}
  s3: " " {style.opacity: 0}
  s4: " " {style.opacity: 0}
  s5: " " {style.opacity: 0}
  k: "kernel\nrouting"
  t: tailscale0
  w: WireGuard
  n: other node

  a -> c -> p -> k -> t -> w -> n
}
```

Cilium wraps the pod's packet in a Geneve packet addressed to the other nodes Tailscale IP, and the kernel does some magic to route that to tailscale0 and Tailscale routes the packet to the other node.

![meme](meme.jpg)

So it should come as no surprise that I've been having some *ahem* [networking issues]({{< relref "posts/cilium-identity/index.md" >}}).

In brief, a workload seemingly randomly, becomes unreachable from other nodes (but pod-to-pod networking on the same node is fine). Everything around it looks healthy, but nothing really seems to restore networking. Restarting doesn't help, moving the pod to another node doesn't help, hell... restarting Cilium doesn't help. I eventually narrowed it down to the cilium security identity.

This is Cilium's map of pod labels to an identity (a number) and this number is used for its routing rules and policies. It turns out if I force a new identity, networking is magically restored. I previously chalked this up to "eBPF be weird; something's borked", and went on my merry way. I have better things to do like opine about the death of cryptographic validity and civilization as a whole.

It happened again recently, and it happened on a random Saturday where I have nothing better to do than look at network packets.

## Linux Kernel Networking

Assuming most people are better than I at touching grass, kernel networking may not be a familiar concept (he says as if he didn't have to spend hours reading about this to figure this out in the first place).

### The Packet Mark

Every packet in the Linux kernel is a `sk_buff` ([socket buffer](https://docs.kernel.org/networking/skbuff.html)), and every `sk_buff` has a 32-bit field called `mark` (often written `fwmark` or firewall mark). This is just metadata, and its passed along to anything touching the socket (iptables/nftables, eBPF programs, routing rules, ...). Since it's just metadata it's "owned" (for lack a better word) by the system that produced the packet. As the Python ecosystem would put it, it's for consenting adults. Anyone can put anything in that mark, and hopefully they play nicely.

The mark is often combined with a mask (same idea as the subnet mask). So it might look like something a bit like

```c
match if (mark & mask) == value
```

The mask selects the relevant bits. For example, `fwmark 0x080000/0xff0000` means "bits 16–23 must be exactly `0x08`"


```d2 {theme=200}
classes: {
  lbl: {style: {fill: transparent; stroke: transparent; font-size: 16}}
  hex: {style: {fill: transparent; stroke: transparent; font-size: 16; font: mono}}
  byte: {width: 130; style: {font: mono; font-size: 18}}
  hl: {width: 130; style: {font: mono; font-size: 18}}
}

g: "" {
  grid-rows: 3
  grid-columns: 6
  horizontal-gap: 0
  vertical-gap: 16
  style.opacity: 0

  h0: " " {class: lbl}
  h1: "31 … 24" {class: lbl}
  h2: "23 … 16" {class: lbl}
  h3: "15 … 8" {class: lbl}
  h4: "7 … 0" {class: lbl}
  h5: " " {class: lbl}

  m0: "mask" {class: lbl}
  m1: "00000000" {class: byte}
  m2: "11111111" {class: hl}
  m3: "00000000" {class: byte}
  m4: "00000000" {class: byte}
  m5: "0x00ff0000" {class: hex}

  v0: "value" {class: lbl}
  v1: "00000000" {class: byte}
  v2: "00001000\n0x08" {class: hl}
  v3: "00000000" {class: byte}
  v4: "00000000" {class: byte}
  v5: "0x00080000" {class: hex}
}
```

### Policy Based Routing

Normally Linux has one routing table, `main`. Policy routing adds a list of rules, evaluated in order (lowest number first), that decide which routing table gets used for a given packet. A rule can match on just about anything, including the `fwmark`.

This is a sample list of rules on my cluster nodes (this is a machine level concept, not Kubernetes)

```console
$ ip rule list
0:      from all lookup local
5210:   from all fwmark 0x80000/0xff0000 lookup main
5230:   from all fwmark 0x80000/0xff0000 lookup default
5250:   from all fwmark 0x80000/0xff0000 unreachable
5270:   from all lookup 52
32766:  from all lookup main
32767:  from all lookup default
```

The rule's number is its priority. If a rule's table has no matching route, the kernel falls through to the next rule.

## The Tail of Table 52

In the above example, the `5210–5270` rules are created by Tailscale. Table 52 holds the routes to tailnet addresses (`100.x.y.z dev tailscale0`). Rule `5270` sends all traffic to table 52 first, so anything addressed to a tailnet IP goes into the tunnel.

That creates a problem: Tailscale's own WireGuard packets can't go back into the tunnel. That would be a routing loop. So `tailscaled` marks its own packets with `0x80000`, and rules 5210–5250 say "if bits 16–23 are `0x08`, skip table 52 and use the normal routes.".

## Surprise: Cilium Marks

Don't let anyone tell you otherwise, Kubernetes is a VPN, pod-to-pod networking is done on an overlay network provided by the CNI driver. Cilium is one such CNI driver. Cilium does the overlay via eBPF programs and thus needs to pass metadata between the packet filter layer and the kernel networking stack.

Surprise, surprise, it does this via the `mark`. Best I can figure, the layout is something like this.

- Bits 8–11 (mask `0x0F00`) hold a value identifying the mark type (same idea as an enum)
- The upper 16 bits carry the Cilium identity

## Investigation

Knowing this little detail about the `fwmark`, I started looking at two nodes, `good` and `bad` (how original). I don't have many options for investigating networking in Talos so I stood up a privileged pod with the host namespace (netshoot) and ran `tshark` for the Geneve port on both hosts. And I caught this doozy

```console
bad$ tshark -i any -f 'udp port 6081' -T fields -E header=y \
      -e ip.src -e ip.dst -e tcp.srcport -e tcp.dstport -e tcp.flags.str
ip.src	ip.dst	tcp.srcport	tcp.dstport	tcp.flags.str
192.168.2.16,10.244.189.166	100.87.226.39,10.244.182.198	15008	56324	·······A··S·

good$ tshark -i any -f 'udp port 6081' -T fields -E header=y \
      -e ip.src -e ip.dst -e tcp.srcport -e tcp.dstport -e tcp.flags.str
ip.src	ip.dst	tcp.srcport	tcp.dstport	tcp.flags.str
```

From the bad node we see a wrapped Geneve packet: the outer header is node-to-node, and the inner `10.244.0.0/16` addresses are pods. This is a SYN-ACK response. So we're seeing traffic from one pod being emitted from the LAN IP for a destination pod on the other end of the tunnel wrapped by a Tailscale IP. So the SYN-ACK was sent out the wrong interface... interesting? Sounds like some before seen missing packets?

`ip rule list` showed the Tailscale `fwmark` rules, I had a touch of an inkling here but there's a problem

- The rules are expressed in hex
- The cilium identities are expressed in decimal
- And maybe the bigger problem, I eat crayons

So I fire up ye olde gibbity, and the conversations goes a bit like this

> Me: Why are these identities hitting the wrong rule?

> Clanker: It's obvious; if you bit shift each of those numbers 16 bits up, the lower bits are all `0x08`

> Me: Cool, cool, I'm going to be homeless soon


## :notes: 8 Is a Magic Number :notes:

([necissary musical reference](https://www.youtube.com/watch?v=J8lRKCw2_Pk&t=30s))

So putting this all together, If we put Cilium and Tailscale's `fwmarks` side-by-side.

```d2 {theme=200}
classes: {
  lbl: {style: {fill: transparent; stroke: transparent; font-size: 16}}
  hex: {style: {fill: transparent; stroke: transparent; font-size: 16; font: mono}}
  byte: {width: 130; style: {font: mono; font-size: 18}}
  nib: {width: 70; style: {font: mono; font-size: 18}}
  hl: {width: 130; style: {font: mono; font-size: 18}}
}

g: "" {
  grid-rows: 3
  grid-columns: 7
  horizontal-gap: 0
  vertical-gap: 16
  style.opacity: 0

  h0: " " {class: lbl}
  h1: "31 … 24" {class: lbl}
  h2: "23 … 16" {class: lbl}
  h3: "15…12" {class: lbl}
  h4: "11…8" {class: lbl}
  h5: "7 … 0" {class: lbl}
  h6: " " {class: lbl}

  c0: "Cilium\ngeneve mark" {class: lbl}
  c1: "id hi" {class: byte}
  c2: "id lo" {class: hl}
  c3: "...." {class: nib}
  c4: "0100" {class: nib}
  c5: "........" {class: byte}
  c6: " " {class: lbl}

  t0: "Tailscale's\nmark" {class: lbl}
  t1: " " {class: lbl}
  t2: "0x08" {class: hl}
  t3: " " {class: lbl}
  t4: " " {class: lbl}
  t5: " " {class: lbl}
  t6: "0x80000/0xff0000" {class: hex}
}
```

From the Tailscale's perspective we're checking "is bits 16–23 equal to `0x08`?"

Form the Cilium Geneve perspective we're checking "is the low byte of the source identity `0x08`?" And the remainder of the Cilium `fwmark` (enum type fields) are irrelevant.

Put another way, every cilium identity mod 256, will match the Tailscale rule (1/256 are borked)

Armed with this (frankly bananas) revelation I went back through my zsh history and found some of the previous issues

| Identity | Hex | Low byte |
|---|---|---|
| 8456 | `0x2108` | **`0x08`** |
| 53256 | `0xD008` | **`0x08`** |
| 8200 | `0x2008` | **`0x08`** |
| 2824 | `0x0B08` | **`0x08`** |


When the low byte is `0x08` the encapsulated packet from that pod hits rule 5210 and gets looked up in `main` instead of table 52. `main` has no route to Tailscale (`100.64.0.0/10`), so it falls through to the default route.

**WHICH ROUTES IT OUT THE DAMN LAN INTERFACE TO THE ROUTER WITH THE LAN SOURCE ADDRESS**

If we take a mark from a "healthy identity" `0xcec90400` (identity 52937 that has low bytes `c9`)
```console
$ ip route get 100.87.226.39 mark 0xcec90400
100.87.226.39 dev tailscale0 table 52 src 100.117.203.100
```

It goes to tailscale0 as you would expect. However, if we take a mark from a collided identity `0x20080400`(identity 8200 that has low byte `0x08`)
```console
$ ip route get 100.87.226.39 mark 0x20080400
100.87.226.39 via 192.168.2.1 dev enp1s0 src 192.168.2.16
```

It goes out the proverbial wazoo. And it explains every symptom previously seen

- Incoming SYNs work
  - They come from other pods with healthy identities
- Replies are lost
  - They get sent out the wrong interface
- Same-node connectivity is fine
  - Same-node connections skip Geneve and Tailscale
- Cilium shows no drops
  - Cilium didn't drop anything the kernel misrouted it
- Issues are related to the cilium identity
  - Routing is based on the cilium identity

So that's it, every `1/256` pods will send its packets to a black hole never to be seen again.


## 12 Days of Christmas, 13 Lines of YAML

Since the cluster runs on Talos this looks a bit different that a standard rule set. But it's basically the same idea

```yaml
apiVersion: v1alpha1
kind: RoutingRuleConfig
name: "5203"
fwMark: 524288     # 0x00080000
fwMask: 16715520   # 0x00FF0F00
table: main
action: unicast
---
apiVersion: v1alpha1
kind: RoutingRuleConfig
name: "5204"
dst: 100.64.0.0/10
table: "52"
action: unicast
```

Rule `5203`, is this _only_ marked by Tailscale, send it to the main table

Rule `5204`, is this destined for a Tailscale IP CIDR, send it to table 52


So from the kernel's view:

```console
5203: from all fwmark 0x80000/0xff0f00 lookup main proto static
5204: from all to 100.64.0.0/10 lookup 52 proto static
5210: from all fwmark 0x80000/0xff0000 lookup main          # tailscale
5230: from all fwmark 0x80000/0xff0000 lookup default       # tailscale
5250: from all fwmark 0x80000/0xff0000 unreachable          # tailscale
5270: from all lookup 52                                    # tailscale
```
On its own, rule `5203` doesn't do anything it's a narrower version of `5210`, however it exists to run before `5204`, which has no mark condition. `5204` is the actual fix.

Now, packets destined for WireGuard (has the `0x08` mark and no bits set for cilium's other marks), get picked up by `5203`. Packets destined for the Geneve interface that happen to match the `0x08` mark have other marks so they miss `5023` and get picked up by `5204`

I deployed this change a little while ago, and I haven't had any other networking issues (related to this...)
