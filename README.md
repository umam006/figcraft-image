# figcraft-image

One image that runs FigCraft on a server: `figcraft-server`, the web UI, and headless MCP
wrapped by [SuperGateway](https://github.com/supercorp-ai/supergateway) as Streamable HTTP.
Paperclip on Swarm calls MCP over the internal network. You review the result from a phone
through the web UI.

The image is built from official [storytold/figcraft](https://github.com/storytold/figcraft)
and SuperGateway release artifacts, checked against each release `SHA256SUMS`, and pushed to
GHCR by GitHub Actions.

| | |
|---|---|
| Repo | `github.com/umam006/figcraft-image` (public) |
| Image | `ghcr.io/umam006/figcraft` |
| Ports inside the container | `47900` WebSocket, `8080` web `/app`, `8000` MCP `/mcp` |

## Tags

| Tag | Meaning |
|---|---|
| `0.21.0-3` | FigCraft version plus packaging revision. Use this on the server. |
| `0.21.0` | Latest packaging for that version |
| `0.21` | Latest patch in the 0.21 series |
| `latest` | Version in `figcraft.env` on `main` |

Versions are **pinned**. The build does not pull `latest`. Server, web UI, and `figcraft-cli`
must be the same version. The **check-upstream** workflow checks for a stable FigCraft release
every day and opens a PR. Merging that PR builds, tests, and pushes a new image. SuperGateway
is bumped by hand in `figcraft.env`.

Bump FigCraft by hand with `scripts/bump-version.sh 0.22.0`.

## What the container runs

Four processes, supervised by the entrypoint. If one exits, the container stops and Swarm
schedules it again.

- `figcraft-server` stores files and live sessions on the `/data` volume. It is reachable only
  from inside the container.
- nginx serves the web UI at `/app/` and forwards the live session at `/`.
- Google login guards `/app` and the live session. Only emails on the allowlist get a cookie.
  FigCraft 0.21 has no accounts, so names in the editor stay FigCraft names.
- SuperGateway serves `figcraft-cli mcp --headless` at `/mcp`, in stateful mode, and requires
  an API key.

A headless session edits memory until the file is published or joined on the server. After
that, the server document is the source of truth, and a web UI that has the same file open
sees the edits live.

Open the editor at `/app/`. The site root `/` is the live-session path. If you open the bare
hostname while logged out, login returns you to `/`. Go to `/app/` after signing in.

## GitHub

1. The repo is public. A push to `main` starts the **build** workflow.
2. **Settings > Actions > General > Workflow permissions**: *Read and write*, and enable
   *Allow GitHub Actions to create and approve pull requests*.
3. After the first image push, open the `figcraft` package on GHCR and set visibility to
   **public**, so Swarm nodes can pull without logging in. A new package is often still
   private even when the repo is public.
4. Optional: secret `BOT_TOKEN` so automatic bump PRs also run the build.

Do not put the MCP API key, Google client secret, email allowlist, or production hostname in
the repo.

## Deploy on Swarm + Traefik

Use the Traefik instance that is already running. There is no Caddy.

One hostname, for example `fig.example.com`:

- `https://fig.example.com/app/` editor, after login
- `wss://fig.example.com/` live session, same login cookie
- MCP is **not** published through Traefik. Paperclip uses `http://<service>:8000/mcp` on a
  shared overlay

The service runs one replica: `figcraft-server` locks the data directory. Ports are not
published on the host.

1. Paperclip and FigCraft must share an overlay network. Create an internal overlay if they
   do not already share one, and attach Paperclip to it. If both services are already on the
   Traefik overlay, that shared network is enough for Paperclip to reach port `8000`. Any
   other container on that overlay can also reach the port, so the MCP API key is required.
2. Prepare `.env.deploy` on the server (do not commit it):

   ```sh
   FIGCRAFT_HOST=fig.example.com
   FIGCRAFT_IMAGE=ghcr.io/umam006/figcraft:0.21.0-3
   FIGCRAFT_MCP_API_KEY=replace-with-a-long-key
   FIGCRAFT_GOOGLE_CLIENT_ID=replace-with-client-id
   FIGCRAFT_GOOGLE_CLIENT_SECRET=replace-with-client-secret
   FIGCRAFT_GOOGLE_ALLOWED_EMAILS=you@example.com,teammate@example.com
   FIGCRAFT_PUBLIC_ORIGIN=https://fig.example.com
   TRAEFIK_NETWORK=traefik
   FIGCRAFT_INTERNAL_NETWORK=paperclip-overlay-name
   TRAEFIK_ENTRYPOINT=websecure
   TRAEFIK_CERTRESOLVER=letsencrypt
   ```

   Network names, entrypoint, and certresolver must match the Traefik instance that is already
   running. `FIGCRAFT_PUBLIC_ORIGIN` has no trailing slash. In Google Cloud, create a Web OAuth
   client and register the callback `https://fig.example.com/login/google/callback`.
   For local testing, also add `http://127.0.0.1:18080/login/google/callback`.
   Web login uses a cookie so the live session keeps working in Safari and on a phone.
   FigCraft itself has no accounts: anyone who passes login is treated as the team, and names
   in the editor stay FigCraft names.

3. Deploy:

   ```sh
   set -a; . ./figcraft.env; . ./.env.deploy; set +a
   envsubst < docker-stack.example.yml | docker stack deploy -c - figcraft
   ```

4. Confirm Paperclip and FigCraft share a network, then connect MCP. See
   [Connect Paperclip to MCP](#connect-paperclip-to-mcp).

5. From a phone, open `https://fig.example.com/app/` and sign in with a Google account on the
   allowlist. The page opens Home, Online. Files the agent publishes appear in the team list.

`team_publish` means anyone who can reach the collaboration server can publish and edit.
That is why `figcraft-server` is not exposed directly. Traefik only reaches nginx, and nginx
asks for login before `/app` or the live session. MCP still requires the API key and stays on
the internal overlay.

## Connect Paperclip to MCP

MCP is reachable only from inside Swarm. `https://fig.example.com/mcp` hits the web login
gate. Port `8000` is not open to the internet. MCP does not use the Google login cookie.

The Swarm DNS name follows the stack and service name. For stack `figcraft` and service
`figcraft`, that is usually `figcraft_figcraft`. Check with `docker service ls`.

```sh
docker service inspect figcraft_figcraft --format '{{json .Spec.TaskTemplate.Networks}}'
docker service inspect paperclip_paperclip --format '{{json .Spec.TaskTemplate.Networks}}'
```

Both services must share at least one overlay. Then check from the Paperclip task:

```sh
cid=$(docker ps -q -f name=paperclip_paperclip | head -n 1)
docker exec "$cid" wget -qO- http://figcraft_figcraft:8000/healthz
```

In Paperclip:

1. Open Plugins → Add → MCP server URL.
2. Enter `http://figcraft_figcraft:8000/mcp`, then Continue and Check link.
3. Sign-in: key or token. Paperclip sends the key as `Authorization: Bearer <FIGCRAFT_MCP_API_KEY>`.
   Use the same value that is set on the FigCraft stack.
4. Grant the connection to the agent that will design, and set action permissions. Write
   actions must be allowed if the agent should edit.

## Agent file access

Each MCP session gets its own `figcraft-cli` process. A new headless session starts with one
empty document in memory. It does **not** see the team file list that the web UI shows on
Home, Online. In this confined session, `collab.files {refresh: true}` returns `team: null`.

The agent also cannot open a file by browsing `https://fig.example.com/app/`, and it cannot
`open_file` under `/data`. Disk roots for the agent are `/work/designs`. From inside the
container, the collaboration server is `ws://127.0.0.1:47900/`. The public
`wss://fig.example.com/` URL is behind the web login, so the agent inside the container uses
the internal address.

A later MCP session is a new process. A file that was already published has to be joined
again.

### New file

1. Edit the open document. A new session already has an empty document.
2. Publish to the internal server:

   ```json
   {"command":"collab.publish","params":{"server":"ws://127.0.0.1:47900/","name":"File name"}}
   ```

3. Call `collab.peers` until `status` is `live`.
4. Keep editing. Confirmed changes are stored on the server.

After `live`, open `https://fig.example.com/app/`. The file appears in the team list.

### Existing file

List file IDs on the server:

```sh
cid=$(docker ps -q -f name=figcraft_figcraft | head -n 1)
docker exec "$cid" /usr/local/bin/figcraft-server --config /etc/figcraft-server/server.toml files
```

Example:

```text
ID                NAME                            PEOPLE  SIZE       CREATED     IDLE  EXPIRES     REPORTS  BY
47c6a809703f13c5  SIMRS - Design System                0  56.2 MiB   2026-12-20    0d  never             0
```

`PEOPLE 0` means nobody is in the live session right now. The file is still stored.

Join with that ID, wait until the session is live, then inspect the document:

```json
{"command":"collab.join","params":{"link":"figcraft://join?server=ws://127.0.0.1:47900/&file=47c6a809703f13c5&team=1"}}
```

```json
{"command":"collab.peers","params":{}}
```

Repeat `collab.peers` until `status` is `live`. If it is `failed`, stop and read `reason`.
Then call `inspect_document` with `outline: true` and confirm the document name before editing.

### Prompt for the agent

```text
FigCraft MCP in this container cannot see the team file list.
Do not open https://fig.example.com or paths under /data.
Use this server: ws://127.0.0.1:47900/

If the file does not exist yet:
- edit the open document
- collab.publish {server: "ws://127.0.0.1:47900/", name: "..."}
- repeat collab.peers until status is live

If the file already exists, use the ID I give you:
- collab.join {link: "figcraft://join?server=ws://127.0.0.1:47900/&file=FILE_ID&team=1"}
- repeat collab.peers until status is live
- then inspect_document and edit
```

Replace `FILE_ID` with an ID from the `files` command.

## Env

| Env | Purpose |
|---|---|
| `FIGCRAFT_MCP_API_KEY` | Required. Paperclip sends it as a Bearer token. |
| `FIGCRAFT_GOOGLE_CLIENT_ID` | Required. OAuth client ID from Google Cloud. |
| `FIGCRAFT_GOOGLE_CLIENT_SECRET` | Required. OAuth client secret. Do not commit it. |
| `FIGCRAFT_GOOGLE_ALLOWED_EMAILS` | Required. Emails allowed to sign in, comma-separated. |
| `FIGCRAFT_PUBLIC_ORIGIN` | Required. Public origin with no trailing slash, for example `https://fig.example.com`. The Google callback is derived from this value. |
| `FIGCRAFT_SERVER_URL` | Written into the web meta tag, without a key. Example: `wss://fig.example.com/`. |
| `FIGCRAFT_WORKSPACE` | `on` (default) opens the server workspace. |
| `FIGCRAFT_PUBLIC_WS_URL` | Public `wss://` URL. The agent inside the container still publishes through `ws://127.0.0.1:47900/`. |
| `FIGCRAFT_SERVER_*` | Overrides `server.toml`, for example `FIGCRAFT_SERVER_PUBLIC_URL`. |

The `/data` volume must persist: files, links, and `server.key`. The `/work/designs` volume
stores the agent's working files.

## Backup

`/data` holds every file and the server key. Back up that volume regularly, and keep a copy
off the machine. Server contents are not encrypted at rest. TLS only protects data in transit.

## Local test

The smoke test does not call Google:

```sh
docker build -t figcraft:dev .
scripts/smoke-test.sh figcraft:dev
```

The smoke test uses host ports `18080` and `18000`. `/app` and the live session reject
requests without login. The test mints a session cookie from the secret inside the container.

For a real Google login, fill in `.env` in the repo folder. That file is not committed.
`FIGCRAFT_MCP_API_KEY` can be filled with `openssl rand -hex 32`.
The values that must come from Google Cloud are the client ID, client secret, and the emails
allowed to sign in.
Local callback: `http://127.0.0.1:18080/login/google/callback`.

```sh
scripts/run-local.sh
```

Open `http://127.0.0.1:18080/app/`. Stop `figcraft-local` first if the smoke test will use
the same ports.

Local MCP, if you need it from this machine, is `http://127.0.0.1:18000/mcp` with the same
Bearer key. That host port exists only for local runs.

## License

FigCraft: MIT OR Apache-2.0. SuperGateway: MIT. The FigCraft license text is included in the
image.
