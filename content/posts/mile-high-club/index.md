---
title: "Joining the Mile High (Code) Club"
date: 2026-10-05T22:56:16Z
draft: false
description: "A full dev environment at 35000 feet"
tags:
  - kubernetes
  - tailscale
---

I'm on my honeymoon, we're going to Australia. As a corollary I'm trapped in a small metal tube going two thirds the speed of sound for almost 24 hours, with only a small layover to tide me over.

I'm no stranger to flying and can generally entertain myself for a few hours, but 24... I can't entertain myself for 24 hours at home. I'm not bringing my laptop to prevent the temptation of working. This also means no code pet-projects to work on while on the plane. But I had this (possibly) dumb idea; what if I could spin up a dev environment in my Kubernetes cluster and connect remotely from the plane? All I need is ssh, right?

# The Dev Environment
This idea piggybacks on top of something I had already been thinking about for some number of years. Everything I work on is ultimately just code, some command line utilities, and services in Docker for testing. Why do I even need a computer? I just need a keyboard. The computer can be elsewhere.

Is there a mechanism by which my computer can just be a dumb shell and connect to an ephemeral environment in the `cloud` (picture some jazz hands right about now)? Turns out I'm not the only person to have thought of this before, and in fact someone's already made it [Coder](https://coder.com) is basically that. Yeah it's made for "AgEnTs" but at its core it's exactly what I want. Internally Coder lets me define a dev environment in Terraform HCL, and it just applies it. This means that I can use it to spin up a pod in Kubernetes that is controlled by Coder. Then, when I don't want the environment any more I can shoot it in the face and it cleans up after itself.

## Secrets + Config
One thing that this needs is secrets, at a minimum I need to connect to GitHub to pull my repos. Coder does this neat thing where it generates SSH keys for each user. Coder then wires the git utility to request the SSH key from Coder. For other secrets, I can add them to Coder directly and it'll auto mount them as env vars in the environment.

# The Connection
I've got my iPad which means I'm limited to a web code-editor (:vomiting_face:) or ssh. Tailscale has this lovely native feature called Tailscale SSH. Basically it uses my Tailscale identity on the tailnet to authorize a connection to an SSH server built into the Tailscale process. So the plan is in the base image that I use for the environment, I'll bake Tailscale into it, configure the Tailscale auth key in Coder (it gets injected by Coder), and in an init script run `tailscale up --ssh`.

## Womp Womp Intensifies
Womp, womp. Turns out that this was really dumb. Naively (and obviously dumb) I presume I SSH into the machine and my secrets are set. Environment variables are set by the Coder process, but I'm connecting via the Tailscale process. Of course there's no secrets available. The blessed path with Coder is `coder config-ssh` and `ssh some-workspace`. Now this is not what it seems, if we inspect the ssh config:

```bash
Host coder.*
        ProxyCommand /usr/local/bin/coder --global-config /tmp/coderv2 ssh --stdio --ssh-host-prefix coder. %h

Match host *.coder !exec "/usr/local/bin/coder connect exists %h"
        ProxyCommand /usr/local/bin/coder --global-config /tmp/coderv2 ssh --stdio --hostname-suffix coder %h
```

Coder is doing some shenanigans. The `ProxyCommand` means that the SSH client pipes the whole SSH conversation through the Coder CLI. Best I can tell, the Coder CLI opens a VPN connection over WireGuard (using Tailscale behind the scenes). Within the Coder tunnel it starts its own SSH server for you to connect to.

So the solution is a tail as old as time (tale, tail, Tailscale? It's funny, trust me). I can't run the Coder utility on the iPad to configure the ssh magic, but I can ssh into something that can. Enter the jump-host. I've deployed a small jump host with a simple image that contains the Coder and Tailscale binaries, as well as the corresponding API keys. On start the jump host connects to both Tailscale and Coder. I can ssh into the jump host over Tailscale on the iPad. I can use Coder on the jump host to connect to the environment. And since I connect over Coder, my identity, secrets, and even dotfiles come preconfigured.

This is why I suspect Coder is doing some shenanigans, I have network policies allowing the workspace to talk to Coder, and for the jump host to talk to Coder. But no network policy allows communication from the jump host to the ephemeral environment. My guess is the Coder control plane runs a DERP proxy to relay the connection.

# Does It Work?
I'm currently somewhere over the Pacific Ocean with nothing to do but write this, the actual Markdown file is sitting on a PVC in Kubernetes a third of the way across the world.

But I suppose the larger question is... does it work, well? In no uncertain terms, abso-fucking-lutely not. In fact I'd go as far as to say this is one of the worst developer experiences I've ever encountered (and once upon a time I'd copy files over to an Apache 2 server and hit the big restart button). Airplane Wi-Fi is (technical term incoming) dog shit. I'm on a DERP-relayed connection with a 1500 millisecond ping time. Every character has a noticeable lag to type. It is the sort of environment where vim motions are _required_ because `dap` is three characters and highlighting an entire paragraph to delete is way more.

Could this be practical in a coffee shop, or a town a few hours away? Totally plausible. Is this practical in a plane? Good god no.

# Addendum

This doesn't really fit the main story, but it's too cool not to share. I realized too late that my jump host was restarting... I don't know why but I suspect it was a memory limit. I logged into GitHub, edited the deployment for the jump host to bump its resource limits (some dummy gave it a memory limit of 128Mi), opened a PR. My CI picked it up, rendered the diff just to make sure nothing's malformed. I merged it, GitHub sent a webhook to my Argo instance which rolled out a new pod with the updated limits and the restarts are solved.

Modern infrastructure is a marvel, and we should all appreciate it more.
