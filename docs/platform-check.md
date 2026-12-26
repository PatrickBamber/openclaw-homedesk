# Home Desk — T3-0 Platform Check Report

- **Timestamp (UTC):** 2026-12-17T12:53:40Z
- **Overall Gate:** **PASS** (PASS: 17, WARN: 0, FAIL: 0, SKIPPED: 0)
- **Mode:** Full check with standalone OpenShell smoke test
- **Pinned Targets:** OpenShell `v0.1.11` (fallback `v0.1.12`, NEVER `v0.1.13`), OpenClaw `2026.12.14`, plugin `npm:@openclaw/openshell-sandbox@2026.12.14`, image `home-desk-sandbox:local`

## Captured Versions

| Component | Captured Value | Target |
| --- | --- | --- |
| Architecture | `arm64` | `arm64` |
| Node.js | `v26.5.0` | Installed |
| OpenClaw | `OpenClaw 2026.12.14 (2b74bd8)
openclaw: SECURITY WARNING: Node.js 26.5.0 is below the recommended security patch level. TLS may trust certificates signed with keys compromised in the October 2026 eMudhra incident. Upgrade to Node 24.22.1+ on the 24.x line or Node 26.12.1+.` | `2026.12.14` |
| OpenShell | `openshell 0.1.11` | `v0.1.11` (NEVER `v0.1.13`) |
| openshell-prover | `openshell-prover 0.1.11` | Optional (Cut 4) |
| Sandbox Image | `sha256:16241984061e8be1e7d606158cd42c2f8b28c3d0b7c7b5eda56d1309a0c339e2` | `home-desk-sandbox:local` |

## Gate Summary

| Step | Check | Status | Notes |
| --- | --- | --- | --- |
| 1.1 | CPU Architecture (uname -m) | **PASS** | arm64 detected |
| 1.2 | macOS Version (sw_vers) | **PASS** | ProductName: macOS ProductVersion: 27.2.1 BuildVersion: 26B131  |
| 1.3 | Node.js (node -v) | **PASS** | v26.5.0 |
| 1.4 | OpenClaw CLI (openclaw --version) | **PASS** | OpenClaw 2026.12.14 (2b74bd8)
openclaw: SECURITY WARNING: Node.js 26.5.0 is below the recommended security patch level. TLS may trust certificates signed with keys compromised in the October 2026 eMudhra incident. Upgrade to Node 24.22.1+ on the 24.x line or Node 26.12.1+. (matches pinned 2026.12.14) |
| 2.1 | Docker CLI & Daemon | **PASS** | Docker Engine 29.5.2 reachable |
| 2.2 | Local Sandbox Image (home-desk-sandbox:local) | **PASS** | sha256:16241984061e8be1e7d606158cd42c2f8b28c3d0b7c7b5eda56d1309a0c339e2 |
| 3.1 | OpenShell Version Pin | **PASS** | openshell 0.1.11 (exact pinned v0.1.11) |
| 3.2 | openshell-prover Binary | **PASS** | /opt/homebrew/bin/openshell-prover (openshell-prover 0.1.11) |
| 3.3 | Homebrew OpenShell Service | **PASS** | openshell started <your-mac-user> ~/Library/LaunchAgents/sh.brew.openshell.plist |
| 3.4 | OpenShell Gateway Status | **PASS** | openshell status succeeded |
| 3.5 | openshell sandbox create --help | **PASS** | Captured sandbox create CLI flags |
| 4.1 | Smoke Test: GET api.github.com/zen | **PASS** | Allowed (HTTP 200) |
| 4.2 | Smoke Test: POST api.github.com/user/repos | **PASS** | Blocked by OpenShell (policy_denied / DENIED log confirmed) |
| 4.3 | Smoke Test: openshell logs (-n 2000) | **PASS** | Captured sandbox logs for 'demo-check' |
| 4.4 | Smoke Test: Cleanup demo-check | **PASS** | Verified absent from openshell sandbox list --names |
| 5.1 | OpenClaw Plugin (openshell) | **PASS** | Plugin inspected cleanly (target npm:@openclaw/openshell-sandbox@2026.12.14) |
| 6.1 | openclaw sandbox explain --agent home-desk | **PASS** | Agent sandbox configuration resolved |


## Remediation Reference (if any gate failed)

```bash
# 1. Install pinned OpenShell v0.1.11 (NEVER v0.1.13)
curl -LsSf https://raw.githubusercontent.com/ai-openshell/openshell/v0.1.11/install.sh | OPENSHELL_VERSION=v0.1.11 sh

# 2. Back up & configure Docker bridge mode (~/.config/openshell/gateway.toml)
mkdir -p ~/.config/openshell
[ -f ~/.config/openshell/gateway.toml ] && cp ~/.config/openshell/gateway.toml ~/.config/openshell/gateway.toml.bak
cat <<'TOML' > ~/.config/openshell/gateway.toml
[openshell]
version = 2

[openshell.gateway]
compute_driver = "docker"

[openshell.drivers.docker]
supervisor_network_mode = "bridge"
TOML

brew services restart openshell
openshell status

# 3. Build local sandbox image FROM REPO ROOT
docker build -f sandbox/Dockerfile -t home-desk-sandbox:local .

# 4. Install pinned OpenClaw OpenShell plugin
openclaw plugins install npm:@openclaw/openshell-sandbox@2026.12.14 --pin
```

## Detailed Command Outputs

### Step 1: Host & macOS

```text
uname -m: arm64
ProductName:		macOS
ProductVersion:		27.2.1
BuildVersion:		26B131
```

### Step 1: Node & OpenClaw Versions

```text
node -v: v26.5.0
openclaw --version: OpenClaw 2026.12.14 (2b74bd8)
openclaw: SECURITY WARNING: Node.js 26.5.0 is below the recommended security patch level. TLS may trust certificates signed with keys compromised in the October 2026 eMudhra incident. Upgrade to Node 24.22.1+ on the 24.x line or Node 26.12.1+.
```

### Step 2: Docker Version & Info

```text
Client: Docker Engine - Community
 Version:           29.10.2
 API version:       1.54 (downgraded from 1.57)
 Go version:        go1.27.5
 Git commit:        57d3ebd50e
 Built:             Thu Dec 10 17:21:09 2026
 OS/Arch:           darwin/arm64
 Context:           colima

Server: Docker Engine - Community
 Engine:
  Version:          29.5.2
  API version:      1.54 (minimum version 1.40)
  Go version:       go1.26.3
  Git commit:       568f755
  Built:            Wed May 20 14:39:25 2026
  OS/Arch:          linux/arm64
  Experimental:     false
 containerd:
  Version:          v2.2.4
  GitCommit:        193637f7ee8ae5f5aa5248f49e7baa3e6164966e
 runc:
  Version:          1.3.5
  GitCommit:        v1.3.5-0-g488fc13e
 docker-init:
  Version:          0.19.0
  GitCommit:        de40ad0

--- docker info (truncated) ---
Client: Docker Engine - Community
 Version:    29.10.2
 Context:    colima
 Debug Mode: false
 Plugins:
  dhi: CLI for managing Docker Hardened Images (Docker Inc.)
    Version:  v0.0.6
    Path:     /Users/<your-mac-user>/.docker/cli-plugins/docker-dhi

Server:
 Containers: 0
  Running: 0
  Paused: 0
  Stopped: 0
 Images: 13
 Server Version: 29.5.2
 Storage Driver: overlayfs
  driver-type: io.containerd.snapshotter.v1
 Logging Driver: json-file
 Cgroup Driver: cgroupfs
 Cgroup Version: 2
 Plugins:
  Volume: local
  Network: bridge host ipvlan macvlan null overlay
  Log: awslogs fluentd gcplogs gelf journald json-file local splunk syslog
 CDI spec directories:
  /etc/cdi
  /var/run/cdi
 Swarm: inactive
 Runtimes: io.containerd.runc.v2 runc
 Default Runtime: runc
 Init Binary: docker-init
 containerd version: 193637f7ee8ae5f5aa5248f49e7baa3e6164966e
 runc version: v1.3.5-0-g488fc13e
 init version: de40ad0
 Security Options:
  apparmor
  seccomp
   Profile: builtin
  cgroupns
```

### Step 3: OpenShell Toolchain & Gateway

```text
openshell --version: openshell 0.1.11
openshell-prover: /opt/homebrew/bin/openshell-prover (openshell-prover 0.1.11)
brew services list | grep openshell:
openshell started         <your-mac-user> ~/Library/LaunchAgents/sh.brew.openshell.plist

--- openshell status ---
Server Status

  Gateway: openshell
  Server: https://localhost:17670
  Status: Connected
  Authentication: Authenticated (mTLS transport)
  Version: 0.1.11

--- openshell sandbox create --help (first 40 lines) ---
Create a sandbox

USAGE
  openshell sandbox create [OPTIONS] [-- <COMMAND>...]

FLAGS:
      --name <NAME>
          Optional sandbox name (auto-generated when omitted)

      --template <TEMPLATE>
          Create the sandbox from a named sandbox template

      --from <FROM>
          Sandbox source: a rootfs tar archive (`.tar`, `.tar.gz`, or `.tgz`) or a container image reference (e.g., `myregistry.com/img:tag`).
          
          To use a local Dockerfile, build and tag it with the container engine used by your local gateway, then pass the resulting image reference here. A rootfs tar is staged for the VM compute driver.

      --no-keep
          Delete the sandbox after the initial command or shell exits

      --editor <EDITOR>
          Launch a remote editor after the sandbox is ready. Keeps the sandbox alive and installs OpenShell-managed SSH config
          
          [possible values: vscode, cursor]

      --gpu [<COUNT>]
          Request GPU resources for the sandbox.
          
          Omit COUNT for the driver's default GPU selection, or pass COUNT to request a specific number of GPUs.

      --cpu <CPU>
          CPU limit for the sandbox (for example: 500m, 1, 2.5)

      --memory <MEMORY>
          Memory limit for the sandbox (for example: 512Mi, 4Gi, 8G)

      --driver-config-json <JSON>
          Driver-keyed JSON object for driver-specific sandbox settings. Disabled unless the gateway administrator enables `allow_driver_config`. External resource attachments still require approval labels.
          
          For Kubernetes, pass a value such as `{"kubernetes":{"pod":{"node_selector":{"pool":"gpu"}}}}`.
```

### Step 4: Standalone OpenShell Smoke Test

```text
--- sandbox create ---

Created sandbox: demo-check

  [0.0s] Requesting compute...
[0.0s] Sandbox allocated
[0.0s] Pulling image home-desk-sandbox:local
[0.0s] Image already present
[0.1s] Starting sandbox Container created

--- GET /zen ---
HTTP/1.1 200 OK
Date: Thu, 17 Dec 2026 12:52:21 GMT
Content-Type: text/plain;charset=utf-8
x-github-api-version-selected: 2022-11-28
Access-Control-Expose-Headers: ETag, Link, Location, Retry-After, X-GitHub-OTP, X-RateLimit-Limit, X-RateLimit-Remaining, X-RateLimit-Used, X-RateLimit-Resource, X-RateLimit-Reset, X-OAuth-Scopes, X-Accepted-OAuth-Scopes, X-Poll-Interval, X-GitHub-Media-Type, X-GitHub-SSO, X-GitHub-Request-Id, Deprecation, Sunset, Warning
Access-Control-Allow-Origin: *
Strict-Transport-Security: max-age=31536000; includeSubdomains; preload
X-Frame-Options: deny
X-Content-Type-Options: nosniff
X-XSS-Protection: 0
Referrer-Policy: origin-when-cross-origin, strict-origin-when-cross-origin
Content-Security-Policy: default-src 'none'
Vary: Accept-Encoding, Accept, X-Requested-With
Server: github.com
Accept-Ranges: bytes
X-RateLimit-Limit: 60
X-RateLimit-Remaining: 50
X-RateLimit-Used: 10
X-RateLimit-Resource: core
X-RateLimit-Reset: 1797512445
Content-Length: 26
X-GitHub-Request-Id: A1F5:273365:FBC9C4:18231D1:6B23DB47
x-github-edge-region: uksouth
x-openshell-request-id: 7b46c985-36b6-4555-9ed4-a2eb66ae9011

Practicality beats purity.

--- POST /user/repos ---
HTTP/1.1 403 Forbidden
Content-Type: application/json
Content-Length: 422
X-OpenShell-Policy: github_zen_smoke
x-openshell-request-id: 3cbd6127-a308-42f2-8ee3-ea51c020b733
Connection: close

{"error":"policy_denied","policy":"github_zen_smoke","rule":"POST /user/repos","detail":"POST /user/repos not permitted by policy","layer":"l7","protocol":"rest","method":"POST","path":"/user/repos","host":"api.github.com","port":443,"binary":"/usr/bin/curl","rule_missing":{"type":"rest_allow","layer":"l7","method":"POST","path":"/user/repos","host":"api.github.com","port":443,"binary":"/usr/bin/curl"},"next_steps":[]}

--- openshell logs ---
Warning: log buffer contains only the last 45 lines; --since results may be incomplete.
[1797512007.555] [sandbox] [INFO ] [openshell_supervisor] Starting sandbox supervision command=["sleep", "infinity"]
[1797512007.555] [sandbox] [INFO ] [openshell_sandbox_backend::runtime_initiated] Runtime-initiated Sandbox Protocol listener ready
[1797512007.778] [sandbox] [INFO ] [openshell_supervisor] Fetching sandbox policy via gRPC endpoint=https://host.docker.internal:17670 sandbox=demo-check sandbox_id=dd410d05-f6a4-419f-a003-e40b48082562
[1797512007.790] [sandbox] [OCSF ] [ocsf] CONFIG:ENRICHED [INFO] Enriched policy with baseline filesystem paths for proxy mode
[1797512007.799] [sandbox] [INFO ] [openshell_supervisor_network::opa] Configured OPA runtime binary identity mode require_binary_identity=true source=proto
[1797512007.799] [sandbox] [OCSF ] [ocsf] CONFIG:CONFIGURED [INFO] OPA runtime binary identity mode configured [source:proto require_binary_identity:true] [source:proto]
[1797512007.806] [sandbox] [OCSF ] [ocsf] CONFIG:DISABLED [INFO] OTLP agent trace relay inactive: not enabled by the gateway
[1797512007.808] [sandbox] [INFO ] [openshell_supervisor] Isolation boundary attached backend=openshell-sandbox
[1797512007.809] [sandbox] [INFO ] [openshell_supervisor] Isolation boundary enforcement confirmed backend=openshell-sandbox
[1797512007.811] [sandbox] [OCSF ] [ocsf] CONFIG:ENABLED [INFO] TLS termination enabled: ephemeral CA generated
[1797512007.817] [sandbox] [OCSF ] [ocsf] CONFIG:NAT64_PREFIXES [INFO] NAT64 prefixes for SSRF classification: 0 configured, 0 discovered
[1797512007.817] [sandbox] [OCSF ] [ocsf] CONFIG:DISABLED [INFO] Policy DNS IPv6 egress disabled (requested auto, route state ipv4_only)
[1797512007.817] [sandbox] [OCSF ] [ocsf] CONFIG:READY [INFO] Policy DNS connected to isolation boundary (IPv6 egress disabled)
[1797512007.817] [sandbox] [OCSF ] [ocsf] NET:LISTEN [INFO] 127.0.0.1:3128
[1797512007.817] [sandbox] [WARN ] [openshell_supervisor_network::proxy] host.openshell.internal maps to a non-link-local IP; trusted-gateway SSRF exemption disabled ip=<colima-bridge-ip>
[1797512007.829] [sandbox] [INFO ] [openshell_supervisor] Isolation boundary agent started backend=openshell-sandbox
[1797512007.830] [sandbox] [OCSF ] [ocsf] SSH:LISTEN [INFO]
[1797512007.831] [sandbox] [INFO ] [openshell_supervisor] Control-mode access plane started backend=openshell-sandbox
[1797512007.837] [sandbox] [OCSF ] [ocsf] NET:OPEN [INFO] host.docker.internal:17670
[1797512007.839] [sandbox] [OCSF ] [ocsf] CONFIG:LOADED [INFO] Acknowledged initial policy revision as loaded [version:2] [hash:2e7dc4f41b269939bf59a76bc5eee63a5c9b5542d6fb5a9fbc706522a540dbe2]
[1797512007.875] [sandbox] [OCSF ] [ocsf] EVENT [INFO] ssh relay open (channel_id=5856f82f-2733-428a-a9d7-473f687f5439, target=unix:/run/openshell/ssh.sock)
[1797512007.875] [sandbox] [OCSF ] [ocsf] SSH:OPEN [INFO] ALLOWED
[1797512007.916] [sandbox] [OCSF ] [ocsf] CONFIG:PUBLISHED [INFO] Policy DNS mapped api.github.com resolved=20.26.156.210 synthetic=198.18.0.2 ports=443 mapping_id=0033bd7e-f39f-477b-a272-f9b4ccb8eb01
[1797512007.930] [sandbox] [OCSF ] [ocsf] NET:OPEN [INFO] ALLOWED /usr/bin/curl(65) -> api.github.com:443 [policy:github_zen_smoke engine:opa]
[1797512007.945] [sandbox] [OCSF ] [ocsf] HTTP:GET [INFO] ALLOWED GET https://api.github.com/zen [policy:github_zen_smoke engine:l7] [http_event_kind:decision request_sequence:1]
[1797512007.961] [sandbox] [OCSF ] [ocsf] EVENT [INFO] ssh relay closed (channel_id=5856f82f-2733-428a-a9d7-473f687f5439, target=unix:/run/openshell/ssh.sock)
[1797512008.005] [sandbox] [OCSF ] [ocsf] EVENT [INFO] ssh relay open (channel_id=cadaa057-5289-4b9d-a8e6-511cf7b3e91a, target=unix:/run/openshell/ssh.sock)
[1797512008.005] [sandbox] [OCSF ] [ocsf] SSH:OPEN [INFO] ALLOWED
[1797512008.026] [sandbox] [OCSF ] [ocsf] CONFIG:PUBLISHED [INFO] Policy DNS mapped api.github.com resolved=20.26.156.210 synthetic=198.18.0.2 ports=443 mapping_id=5b02c1dd-76fb-43e3-9fd6-a3de156af7a2
[1797512008.038] [sandbox] [OCSF ] [ocsf] NET:OPEN [INFO] ALLOWED /usr/bin/curl(73) -> api.github.com:443 [policy:github_zen_smoke engine:opa]
[1797512008.053] [sandbox] [OCSF ] [ocsf] HTTP:POST [MED] DENIED POST https://api.github.com/user/repos [policy:github_zen_smoke engine:l7] [http_event_kind:decision request_sequence:1 reason:L7_REQUEST deny POST api.github.com:443/user/repos reason=POST /user/repos not permitted by policy]
[1797512008.055] [sandbox] [OCSF ] [ocsf] EVENT [INFO] ssh relay closed (channel_id=cadaa057-5289-4b9d-a8e6-511cf7b3e91a, target=unix:/run/openshell/ssh.sock)
```

### Step 5: OpenClaw Plugin & Local Image

```text
local image home-desk-sandbox:local: sha256:16241984061e8be1e7d606158cd42c2f8b28c3d0b7c7b5eda56d1309a0c339e2

--- openclaw plugins inspect openshell --runtime --json ---
openclaw: SECURITY WARNING: Node.js 26.5.0 is below the recommended security patch level. TLS may trust certificates signed with keys compromised in the October 2026 eMudhra incident. Upgrade to Node 24.22.1+ on the 24.x line or Node 26.12.1+.
{
  "workspaceDir": "/Users/<your-mac-user>/.openclaw/workspaces/home-desk",
  "plugin": {
    "id": "openshell",
    "name": "OpenShell Sandbox",
    "description": "OpenShell-backed sandbox runtime for agent exec and file tools.",
    "packageVersion": "2026.12.14",
    "version": "2026.12.14",
    "builtWithOpenClawVersion": "2026.12.14",
    "packageName": "@openclaw/openshell-sandbox",
    "format": "openclaw",
    "source": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox/dist/index.js",
    "rootDir": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox",
    "origin": "global",
    "workspaceDir": "/Users/<your-mac-user>/.openclaw/workspaces/home-desk",
    "trustedOfficialInstall": true,
    "trust": {
      "reason": "trusted-official",
      "registryPath": "/Users/<your-mac-user>/.openclaw-home-desk/state/openclaw.sqlite",
      "origin": "global",
      "installSource": "npm",
      "installSpec": "@openclaw/openshell-sandbox@2026.12.14"
    },
    "enabled": true,
    "compat": [],
    "explicitlyEnabled": true,
    "activated": true,
    "activationSource": "explicit",
    "activationReason": "enabled in config",
    "syntheticAuthRefs": [],
    "status": "loaded",
    "toolNames": [],
    "hookNames": [],
    "channelIds": [],
    "cliBackendIds": [],
    "providerIds": [],
    "embeddingProviderIds": [],
    "speechProviderIds": [],
    "realtimeTranscriptionProviderIds": [],
    "realtimeVoiceProviderIds": [],
    "mediaUnderstandingProviderIds": [],
    "transcriptSourceProviderIds": [],
    "imageGenerationProviderIds": [],
    "videoGenerationProviderIds": [],
    "musicGenerationProviderIds": [],
    "webFetchProviderIds": [],
    "webSearchProviderIds": [],
    "migrationProviderIds": [],
    "contextEngineIds": [],
    "agentHarnessIds": [],
    "cliCommands": [
      "openshell"
    ],
    "services": [],
    "gatewayDiscoveryServiceIds": [],
    "commands": [],
    "httpRoutes": 0,
    "hookCount": 0,
    "configSchema": true,
    "configUiHints": {
      "mode": {
        "label": "Mode",
        "help": "Sandbox mode. Use mirror for the default local-workspace flow or remote for a fully remote workspace."
      },
      "command": {
        "label": "OpenShell Command",
        "help": "Path or command name for the NVIDIA OpenShell CLI."
      },
      "gateway": {
        "label": "Gateway Name",
        "help": "Optional OpenShell gateway name passed as --gateway."
      },
      "gatewayEndpoint": {
        "label": "Gateway Endpoint",
        "help": "Optional OpenShell gateway endpoint passed as --gateway-endpoint."
      },
      "workspace": {
        "label": "OpenShell Workspace",
        "help": "Existing OpenShell control-plane workspace for sandboxes, providers, policies, and inference routes. When unset, preserves the OpenShell CLI's ambient workspace selection."
      },
      "from": {
        "label": "Sandbox Source",
        "help": "OpenShell sandbox source for first-time create. Defaults to openclaw."
      },
      "policy": {
        "label": "Policy File",
        "help": "Optional path to a custom OpenShell sandbox policy YAML."
      },
      "providers": {
        "label": "Providers",
        "help": "Provider names to attach when a sandbox is created."
      },
      "gpu": {
        "label": "GPU",
        "help": "Request GPU resources when creating the sandbox.",
        "advanced": true
      },
      "autoProviders": {
        "label": "Auto-create Providers",
        "help": "When enabled, pass --auto-providers during sandbox create.",
        "advanced": true
      },
      "remoteWorkspaceDir": {
        "label": "Remote Workspace Dir",
        "help": "Primary writable workspace inside the OpenShell sandbox.",
        "advanced": true
      },
      "remoteAgentWorkspaceDir": {
        "label": "Remote Agent Dir",
        "help": "Mirror path for the real agent workspace when workspaceAccess is read-only.",
        "advanced": true
      },
      "timeoutSeconds": {
        "label": "Command Timeout Seconds",
        "help": "Timeout for openshell CLI operations such as create/upload/download.",
        "advanced": true
      },
      "worker": {
        "label": "Brokered worker",
        "help": "Optional standalone worker setup. Uses existing OpenShell providers; no OCE or Kubernetes dependency. Only the openshell worker CLI acts on this configuration.",
        "advanced": true
      }
    },
    "configJsonSchema": {
      "type": "object",
      "properties": {
        "worker": {
          "type": "object",
          "properties": {
            "agentWorkspace": {
              "type": "object",
              "properties": {
                "agentId": {
                  "type": "string",
                  "pattern": "^[a-z0-9][a-z0-9_-]{0,63}$"
                },
                "remoteRoot": {
                  "type": "string",
                  "minLength": 1,
                  "pattern": "^\\/(?:sandbox|agent)(?:\\/|$)"
                }
              },
              "required": [
                "agentId",
                "remoteRoot"
              ],
              "additionalProperties": false
            },
            "nodeCommand": {
              "default": "openclaw",
              "type": "string",
              "minLength": 1
            },
            "nodeExecutable": {
              "default": "node",
              "type": "string",
              "minLength": 1
            },
            "stateDir": {
              "default": "/sandbox/.openclaw-node",
              "type": "string",
              "minLength": 1,
              "pattern": "^\\/(?:sandbox|agent)(?:\\/|$)"
            },
            "model": {
              "type": "object",
              "properties": {
                "provider": {
                  "type": "string",
                  "minLength": 1,
                  "pattern": "^[a-z0-9][a-z0-9_-]*$"
                },
                "id": {
                  "type": "string",
                  "minLength": 1
                },
                "api": {
                  "type": "string",
                  "enum": [
                    "openai-completions",
                    "openai-responses",
                    "anthropic-messages"
                  ]
                },
                "baseUrl": {
                  "type": "string",
                  "format": "uri"
                },
                "credentialEnv": {
                  "type": "string",
                  "pattern": "^(?!NODE_|OPENCLAW_|OPENSHELL_|PATH$|HOME$|TMPDIR$|TMP$|TEMP$|LANG$|TZ$)[A-Z][A-Z0-9_]*$"
                },
                "contextWindow": {
                  "type": "integer",
                  "exclusiveMinimum": 0,
                  "maximum": 9007199254740991
                },
                "maxTokens": {
                  "type": "integer",
                  "exclusiveMinimum": 0,
                  "maximum": 9007199254740991
                },
                "reasoning": {
                  "default": false,
                  "type": "boolean"
                },
                "input": {
                  "default": [
                    "text"
                  ],
                  "minItems": 1,
                  "type": "array",
                  "items": {
                    "type": "string",
                    "enum": [
                      "text",
                      "image"
                    ]
                  }
                }
              },
              "required": [
                "provider",
                "id",
                "api",
                "baseUrl",
                "credentialEnv",
                "contextWindow",
                "maxTokens"
              ],
              "additionalProperties": false
            }
          },
          "required": [
            "model"
          ],
          "additionalProperties": false
        },
        "mode": {
          "type": "string",
          "enum": [
            "mirror",
            "remote"
          ]
        },
        "command": {
          "type": "string",
          "minLength": 1
        },
        "gateway": {
          "type": "string",
          "minLength": 1
        },
        "gatewayEndpoint": {
          "type": "string",
          "minLength": 1
        },
        "workspace": {
          "type": "string",
          "minLength": 1,
          "maxLength": 19,
          "pattern": "^[a-z0-9]+(?:-[a-z0-9]+)*$"
        },
        "from": {
          "type": "string",
          "minLength": 1
        },
        "policy": {
          "type": "string",
          "minLength": 1
        },
        "providers": {
          "type": "array",
          "items": {
            "type": "string",
            "minLength": 1
          }
        },
        "gpu": {
          "type": "boolean"
        },
        "autoProviders": {
          "type": "boolean"
        },
        "remoteWorkspaceDir": {
          "type": "string",
          "minLength": 1,
          "pattern": "^\\/(?:sandbox|agent)(?:\\/|$)"
        },
        "remoteAgentWorkspaceDir": {
          "type": "string",
          "minLength": 1,
          "pattern": "^\\/(?:sandbox|agent)(?:\\/|$)"
        },
        "timeoutSeconds": {
          "type": "number",
          "minimum": 1,
          "maximum": 2147000
        }
      },
      "additionalProperties": false
    },
    "commandAliases": [
      {
        "name": "openshell"
      }
    ],
    "imported": true,
    "dependencyStatus": {
      "hasDependencies": true,
      "installed": true,
      "requiredInstalled": true,
      "optionalInstalled": true,
      "missing": [],
      "missingOptional": [],
      "dependencies": [
        {
          "name": "@openclaw/fs-safe",
          "spec": "0.28.2",
          "installed": true,
          "optional": false,
          "resolvedPath": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox/node_modules/@openclaw/fs-safe"
        },
        {
          "name": "p-limit",
          "spec": "7.3.3",
          "installed": true,
          "optional": false,
          "resolvedPath": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox/node_modules/p-limit"
        },
        {
          "name": "zod",
          "spec": "4.6.7",
          "installed": true,
          "optional": false,
          "resolvedPath": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox/node_modules/zod"
        }
      ],
      "optionalDependencies": []
    }
  },
  "shape": "non-capability",
  "capabilityMode": "none",
  "capabilityCount": 0,
  "capabilities": [],
  "typedHooks": [],
  "customHooks": [],
  "tools": [],
  "commands": [],
  "cliCommands": [
    "openshell"
  ],
  "services": [],
  "decisions": [],
  "gatewayDiscoveryServices": [],
  "gatewayMethods": [],
  "mcpServers": [],
  "lspServers": [],
  "httpRouteCount": 0,
  "bundleCapabilities": [],
  "diagnostics": [],
  "policy": {
    "allowedModels": [],
    "hasAllowedModelsConfig": false
  },
  "compatibility": [
    {
      "code": "deprecated-sdk-api",
      "severity": "info",
      "message": "Uses older OpenClaw APIs. Migration date: Oct 1, 2026. Check for a plugin update.",
      "removalDate": "2026-10-01",
      "migrationGuideUrl": "https://docs.openclaw.ai/plugins/sdk-migration/how-to-migrate",
      "apis": [
        {
          "id": "openclaw/plugin-sdk/security-runtime",
          "displayName": "openclaw/plugin-sdk/security-runtime",
          "replacement": "focused plugin SDK subpaths for each runtime capability; retain until bundled and published plugins no longer import any of the seven broad barrels",
          "removeAfter": "2026-10-01"
        }
      ],
      "pluginId": "openshell"
    }
  ],
  "install": {
    "source": "npm",
    "spec": "@openclaw/openshell-sandbox@2026.12.14",
    "installPath": "/Users/<your-mac-user>/.openclaw-home-desk/npm/projects/openclaw-openshell-sandbox-2a50148637/node_modules/@openclaw/openshell-sandbox",
    "version": "2026.12.14",
    "resolvedName": "@openclaw/openshell-sandbox",
    "resolvedVersion": "2026.12.14",
    "resolvedSpec": "@openclaw/openshell-sandbox@2026.12.14",
    "integrity": "sha512-jbHvSg335fkzJg8BNENC5Bd3p3OUd5Fybs25H/iroVb23u0M2W3ah2c7e0EqrAFjH9vB6flG31PGj5YtOwrraw==",
    "shasum": "8d23361f6719bd20648ef1987f8e3bd4aaf25e83",
    "resolvedAt": "2026-12-17T12:40:14.083Z",
    "installedAt": "2026-12-17T12:40:18.615Z",
    "sourceSnapshotDigests": {
      "openshell": {
        "contentDigest": "6ac974d3266bb5f1faf82a86991a37b28d3ba8c0d3f9b9642c8ceff1fb43bd7c",
        "dependencyClosureDigest": "70eb01472a6bf21ce674ba38e5dc51a51671fb0acf54a647a4da8c2086ffa25c"
      }
    }
  },
  "inspectionScope": "cli",
  "gatewayRuntime": null
}
```

### Step 6: openclaw sandbox explain --agent home-desk

```text
openclaw: SECURITY WARNING: Node.js 26.5.0 is below the recommended security patch level. TLS may trust certificates signed with keys compromised in the October 2026 eMudhra incident. Upgrade to Node 24.22.1+ on the 24.x line or Node 26.12.1+.
Effective sandbox:
  agentId: home-desk
  sessionKey: agent:home-desk:main
  mainSessionKey: agent:home-desk:main
  runtime: sandboxed
  mode: all scope: agent
  workspaceAccess: none workspaceRoot: /Users/<your-mac-user>/.openclaw-home-desk/sandboxes
  effectiveHostWorkspaceRoot: /Users/<your-mac-user>/.openclaw-home-desk/sandboxes/workspace-47332a04001b50146ff1498e565b899e
  backend: openshell runtimeWorkdir: /sandbox workspaceSource: sandbox

Sandbox tool policy:
  allow (global): exec, read, view_image
  deny  (default): browser, canvas, computer, mobile_ui, nodes, automations, gateway, feishu, googlechat, nostr, buzz, msteams, mattermost, nextcloud-talk, matrix, raft, a2a, line, zalo, clickclack, x, zalouser, sms, synology-chat, tlon, discord, imessage, irc, reef, signal, slack, telegram, twitch, whatsapp

Elevated:
  enabled: false
  channel: (unknown)
  allowedByConfig: false
  failing gates: enabled (tools.elevated.enabled)

Fix-it:
  - agents.defaults.sandbox.mode=off
  - agents.entries.*.sandbox.mode=off
  - tools.sandbox.tools.allow
  - tools.sandbox.tools.alsoAllow
  - tools.sandbox.tools.deny
  - agents.entries.*.tools.sandbox.tools.allow
  - agents.entries.*.tools.sandbox.tools.alsoAllow
  - agents.entries.*.tools.sandbox.tools.deny
  - tools.elevated.enabled

Docs: https://docs.openclaw.ai/sandbox
```


