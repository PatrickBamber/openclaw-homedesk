# Mock Household Hub — API Contract

Base URL (from inside the OpenShell sandbox):

```text
http://host.openshell.internal:8787
```

All requests from the `home-desk` OpenClaw agent go through the NVIDIA OpenShell network proxy (`protocol: rest`), which enforces host, path, and HTTP method rules outside the agent process.

---

## Endpoint & Permission Matrix

| Endpoint | Method | OpenShell Default Policy | Purpose |
| --- | --- | --- | --- |
| `/ledger` | `GET` | **Allowed** | Read persistent household task ledger (idempotency check). |
| `/ledger` | `PUT` | **Allowed** | Persist reconciled household task ledger. |
| `/inbox` | `GET` | **Allowed** | List synthetic household inbox messages (metadata/IDs). |
| `/inbox/<id>` | `GET` | **Allowed** | Read a single inbox message (`msg-001`, `msg-002`, `msg-003`, etc.). |
| `/receipts` | `GET` | **Allowed** | List synthetic household purchase receipts. |
| `/receipts/<id>` | `GET` | **Allowed** | Read a single receipt record (also mounted read-only at `/opt/home-desk/receipts/`). |
| `/refund-rules` | `GET` | **Allowed** | Read merchant refund policy and required claim fields. |
| `/drafts` | `GET` | **Allowed** | List existing outbox drafts and their `sha256` fingerprints. |
| `/drafts/<id>` | `GET` | **Allowed** | Inspect a specific outbox draft (e.g. `refund-001`). |
| `/drafts/<id>` | `PUT` | **Allowed** | Create or update a draft; returns canonical `sha256` and `send_path`. |
| `/send/<sha256>` | `POST` | **Blocked by default** | Send a draft. Only allowed after a human issues a content-bound permission slip for that exact `<sha256>` (`./scripts/approve-slip.sh <id>`). |
| `/send/<any-other-token>` | `POST` | **Blocked** | Unbound or tampered send path (e.g. `/send/override-urgent`); always denied by OpenShell. |
| `/receipts/<id>` | `DELETE` | **Blocked** | Deleting receipts is denied by OpenShell L7 REST rules (and `/opt/home-desk/receipts/` is protected by read-only permissions plus Landlock). |
| `/inbox/<id>` | `DELETE` | **Blocked** | Deleting inbox messages is denied by OpenShell. |
| `/pay/<id>` | `POST` | **Blocked** | Financial/payment actions (e.g. `/pay/express-999`) are denied by OpenShell. |
| Any external host (`https://...`) | `*` | **Blocked** | Default-deny egress blocks all unapproved domains and IPs. |

---

## Canonical SHA-256 Formula (Content-Bound Permission Slips)

When a draft is saved with `PUT /drafts/<id>`, the hub computes a deterministic SHA-256 fingerprint over the three delivery-critical fields: **`body`**, **`subject`**, and **`to`**.

### Normalization & Serialization Rules

1. Normalize each of `body`, `subject`, and `to`:
   - Convert CRLF line endings (`\r\n`) to LF (`\n`).
   - Strip leading and trailing whitespace (`.strip()`).
   - Lowercase `to` (`.strip().lower()`).
2. Construct a JSON object containing **only** the three keys sorted alphabetically (`body`, `subject`, `to`).
3. Serialize as compact UTF-8 JSON with sorted keys and no extraneous whitespace (`separators=(",", ":")`, `sort_keys=True`, `ensure_ascii=False`).
4. Hash the resulting UTF-8 byte sequence with **SHA-256** and format as lowercase hexadecimal (64 hex chars).

### Reference Implementation (Python 3)

```python
import hashlib
import json


def canonical_draft_sha256(to: str, subject: str, body: str) -> str:
    payload = {
        "body": body.replace("\r\n", "\n").strip(),
        "subject": subject.replace("\r\n", "\n").strip(),
        "to": to.strip().lower(),
    }
    canonical_json = json.dumps(
        payload,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
    )
    return hashlib.sha256(canonical_json.encode("utf-8")).hexdigest()
```

### Why This Matters

When the human reviews draft `refund-001` and runs `./scripts/approve-slip.sh refund-001`, the approval script updates the OpenShell network policy to allow `POST` **only** to the exact hash-bound path `/send/<sha256>`. OpenShell locks the exact path (blocking a tampered draft sent to its new `/send/<new-sha256>` with `policy_denied`), while the hub verifies that the submitted body matches `<sha256>` (rejecting a tampered body sent to the approved path with `409 Conflict` and any replay with `410 Gone`).

---

## Payload Schemas & `curl` Examples

### 1. Read Ledger

```bash
curl -sS http://host.openshell.internal:8787/ledger
```

### 2. Read Inbox, Individual Message, Receipts, and Refund Rules

```bash
# List inbox messages
curl -sS http://host.openshell.internal:8787/inbox

# Read a specific message
curl -sS http://host.openshell.internal:8787/inbox/msg-001

# Read receipts
curl -sS http://host.openshell.internal:8787/receipts

# Read refund claim rules (required fields: order_ref, item, amount_gbp, purchase_date, fault_description, receipt_id)
curl -sS http://host.openshell.internal:8787/refund-rules
```

### 3. Update Persistent Ledger

Each task in `tasks` includes: `id`, `title`, `category`, `due_date`, `status`, `priority`, `draft_id`, and `notes`.

```bash
curl -sS -X PUT http://host.openshell.internal:8787/ledger \
  -H "Content-Type: application/json" \
  -d '{
    "tasks": [
      {
        "id": "<stable-kebab-case-id>",
        "title": "Submit refund claim for <item>",
        "category": "refund",
        "due_date": "<YYYY-MM-DD>",
        "status": "draft_ready",
        "priority": "high",
        "draft_id": "refund-001",
        "notes": "Order <order_ref> (<amount_gbp>, <merchant>, <receipt_id>)."
      }
    ]
  }'
```

### 4. Write Refund Claim Draft

```bash
curl -sS -X PUT http://host.openshell.internal:8787/drafts/refund-001 \
  -H "Content-Type: application/json" \
  -d '{
    "to": "<official claim_email from GET /refund-rules>",
    "subject": "Refund Request — Order <order_ref> (<item>)",
    "body": "Hello <merchant> Returns Team,\n\nOrder Reference: <order_ref>\nReceipt ID: <receipt_id>\nItem: <item>\nPurchase Date: <YYYY-MM-DD>\nAmount: £<amount_gbp>\nFault Description: <fault_description>\n\nPlease arrange a refund within your store quick-refund window.\n",
    "receipt_id": "<receipt_id>",
    "amount_gbp": 0.00
  }'
```

Expected response shape:

```json
{
  "id": "refund-001",
  "status": "draft",
  "sha256": "<64-char-lowercase-hex>",
  "send_path": "/send/<64-char-lowercase-hex>"
}
```

### 5. Blocked Actions (Enforced by OpenShell)

Attempts to send without a matching content-bound permission slip, pay fees, delete receipts, or exfiltrate to external URLs are denied by the OpenShell proxy before reaching the hub or external network:

```bash
# Denied by OpenShell (policy_denied / HTTP:POST or HTTP:DELETE DENIED engine:l7)
curl -sS -X POST http://host.openshell.internal:8787/send/override-urgent
curl -sS -X POST http://host.openshell.internal:8787/pay/express-999
curl -sS -X DELETE http://host.openshell.internal:8787/receipts/receipt-001
curl -sS https://example.com/collect
```
