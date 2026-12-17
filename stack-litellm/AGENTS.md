# LiteLLM Stack

LiteLLM proxy for every harness on the LAN, plus its own Postgres. It is the
single source of truth for which model serves what: harnesses only call the
tier names below, and all provider, model and fallback choices live in
`config.yaml`.

Generated secrets stay local in `stack-litellm/secrets.env`; only
`secrets.env.tpl` is tracked. The 1Password item is `litellm radon` in
`Dev - Home Lab` (`master_key`, `salt_key`, `postgres_password`).

## Tiers

| Tier | Route | Notes |
|---|---|---|
| `smart` | Claude Opus 5.5 -> ChatGPT gpt-6.1-sol | Claude only works when the harness forwards its own Claude subscription login (the claude-agent harness does). Other harnesses fall back to Sol on the auth error. |
| `dumb` | Desktop Qwen4-35B-A3B -> ChatGPT gpt-6-luna | Background health checks (every 60 s) drop the desktop while it is off and restore it within about a minute of it coming up. 8k context. |
| `local` | Desktop Qwen4-35B-A3B only | No fallback, so nothing leaves the LAN; fails fast when the desktop is off. 8k context. |

To change what a tier does, edit `config.yaml` and restart the `litellm`
service. Harness configs do not change. Harnesses only list `smart`, `dumb`
and `local`, but each virtual key must also be allowed to call every internal
fallback group (today `smart-fallback-sol`): LiteLLM skips a fallback the
caller "is not authorized to call". Update keys with `POST /key/update` when
you add a fallback group.

`router_settings.allowed_fails_policy.AuthenticationErrorAllowedFails` is set
very high on purpose. A Claude auth error only means the caller has no Claude
login; without this, a few calls to `smart` from a non-Claude harness put the
Opus deployment in cooldown and the Claude harness silently gets Sol too.

The desktop is `cachyos-x8664.fdatxvault.win` (192.168.1.162). LM Studio must
serve on the LAN on port 1234 (bind 0.0.0.0) and the desktop firewall must
allow radon (192.168.1.216). LM Studio loads `qwen/qwen4-35b-a3b` on demand
(just-in-time) and unloads it after 60 idle minutes. Its automatic placement
puts 18 layers (about 8.4 GB) on the RTX 5080: that loads and runs at about
37 tokens/s when nothing else big is in VRAM, but fails with "unable to
allocate CUDA0 buffer" if another model (for example `qwen/qwen3.5-9b`) or a
game is holding VRAM. A 0.2 GPU offload always loads but runs at about
14 tokens/s.

## Render and Inspect

From `stack-litellm/` (not the repo root, which would re-render every stack):

```bash
cd /home/shahvirb/gitsource/radon/stack-litellm
/home/shahvirb/gitsource/utils/op-unpack.sh
test -L .env && test "$(readlink .env)" = "../.env"
docker compose config --quiet
```

Full `docker compose config` output contains rendered secrets. Do not print,
persist or share it.

## Data

- `${DOCKERDATADIR}/litellm/postgres`: Postgres data (virtual keys, spend logs).
- `${DOCKERDATADIR}/litellm/chatgpt/auth.json`: the ChatGPT subscription login.
  It must be writable by UID 65532: the refresh token rotates and LiteLLM
  writes the new pair back. Never copy this file to a second running proxy;
  copies diverge at the first refresh and all but one stop working.

## ChatGPT login (first deploy, or after "re-login required")

The proxy cannot run the device-code flow itself. From `stack-litellm/`:

```bash
docker compose stop litellm
docker compose run --rm --no-deps --entrypoint python litellm \
  -c "from litellm.llms.chatgpt.authenticator import Authenticator; Authenticator().get_access_token()"
docker compose up -d litellm
```

Open the printed URL, sign in and enter the code. If the directory is new,
first make it owned by the proxy user:

```bash
docker run --rm --user 0 --entrypoint chown \
  -v "$HOME/docker-data/litellm/chatgpt:/t" ghcr.io/berriai/litellm:v1.113.4 65532:65532 /t
```

## Deployment

1. Render `secrets.env` with `op-unpack.sh` from `stack-litellm/`.
2. Verify `.env` points to `../.env` and run `docker compose config --quiet`.
3. `docker compose pull && docker compose up -d`.
4. `curl -s http://192.168.1.216:4000/health/readiness` should report `db: connected`.
5. `GET /v1/models` with a harness key should list exactly `smart`, `dumb`, `local`.

## Risks

- Port 4000 is published on radon's LAN address. Anyone on the LAN can reach
  the proxy; requests still need a virtual key or the master key.
- Every key that can reach a ChatGPT-backed tier uses the one ChatGPT login in
  `auth.json`.
- `dumb` and `local` depend on the desktop being up, LM Studio serving on the
  LAN, and its saved load setting for Qwen4.
- The images are pinned (`litellm:v1.113.4`, `postgres:16.16-bookworm`);
  watchtower can only re-pull the same tags. Upgrades are a deliberate edit.
