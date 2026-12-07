# blog

Source for [shifman.dev](https://shifman.dev). Built with [Hugo](https://gohugo.io) and the [Blowfish](https://blowfish.page) theme.

## Prerequisites

Install tools via [mise](https://mise.jdx.dev):

```
mise install
```

This installs Go and Hugo at the versions specified in `mise.toml`.

## Development

```
task serve
```

Starts a local server at `http://localhost:1313` with drafts enabled.

### New post

```
NAME=my-post-slug task new-post
```

Creates `content/posts/my-post-slug.md`.

## Deployment

Tagging a commit triggers the release pipeline, which:

1. Builds the site with `hugo --minify`
2. Packages the output into a minimal nginx Docker image (scratch-based, statically linked)
3. Pushes the image to GHCR as `ghcr.io/<owner>/blog:<version>`
4. Packages and pushes the Helm chart to `oci://ghcr.io/<owner>/charts`

PRs against `main` run a build-only validation check.

### Helm

The chart lives in `chart/` and deploys the site as a standard Kubernetes Deployment + Service with a Traefik `IngressRoute`.
