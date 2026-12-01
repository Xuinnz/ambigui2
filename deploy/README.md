# Deployment

The browser build is served from **Google Cloud Run** in `asia-southeast1`:
<https://ambigui2-1018897487210.asia-southeast1.run.app>

```text
Dockerfile, stage 1   emsdk 6.0.1 + Zig 0.15.2 + raylib 6.0 (pinned, checksummed)
                      -> zig build web -Ddesktop=false
Dockerfile, stage 2   non-root nginx serving index.html, game.js, game.wasm, game.data
        |  docker push
Artifact Registry     asia-southeast1-docker.pkg.dev/<project>/ambigui2/web:<git sha>
        |  gcloud run deploy
Cloud Run "ambigui2"  public HTTPS, scales to zero, at most 2 instances
```

There is no backend. The game and the AI run in the player's browser, so the
container only serves about 0.3 MB of static files (gzip). `deploy/nginx.conf`
sets the wasm MIME type, gzip, ETag revalidation (the file names are not
content-hashed, so every visit picks up a new deploy), a Content Security Policy
and other security headers.

## Redeploying

You need `gcloud` logged in to the project and Docker. Run once per project:

```bash
deploy/setup.sh
```

This enables the APIs and creates the Artifact Registry repository, with a
cleanup policy that keeps the 5 newest images. Then, for every release:

```bash
deploy/deploy.sh
```

It builds the current commit, tags the image with the short git SHA, pushes it,
deploys it and prints the URL. To roll back, point the service at an older
image or revision:

```bash
gcloud run services update-traffic ambigui2 --region asia-southeast1 --to-revisions REVISION=100
```

Override the defaults with `PROJECT`, `REGION`, `REPO` and `SERVICE`
environment variables.

## Cost

At portfolio traffic this stays inside the free tiers: Cloud Run's monthly
free requests and CPU time, and Artifact Registry's free storage, since the
cleanup policy keeps only 5 small images. `--max-instances 2` caps the cost of
a traffic spike.

## Why not Cloud Build?

In this organization, Cloud Build runs as the default Compute Engine service
account, which has no permissions by default. Building with local Docker
avoids granting it any roles. For automatic deploys from GitHub, the next step
would be a dedicated deploy service account with Workload Identity Federation.
