# SmileCare AI Receptionist

**An omnichannel AI receptionist for a dental clinic.** It uses a website lead form, a browser voice agent and a WhatsApp chatbot. All three share **one memory and one CRM**, and the whole thing is orchestrated by **n8n** running locally.

| Piece | Tool | Cost |
|---|---|---|
| Automation / orchestration | n8n (Docker, local) | free |
| CRM + shared memory + booking logic | Postgres 16 (SQL functions) | free |
| Voice agent in the browser | Vapi Web SDK (web call, no phone number) | free signup credit |
| WhatsApp bot | WAHA, open-source WhatsApp HTTP API | free (Core) |
| LLM for WhatsApp agent + call summaries | Google Gemini 3.5 Flash Lite | free tier |
| Public URL for Vapi → local n8n | ngrok free static domain | free |
| CRM views | Live board (`crm.html`) + optional Google Sheet mirror | free |

## How it works

```
 Website (localhost:8080)                                   WhatsApp on your phone
 ┌──────────────────────┐                                    ▲            │
 │ 1. Lead form ────────┼──► n8n 01 Lead Intake ──► Postgres │ welcome    │ messages
 │                      │         └────────────── WAHA ──────┘            ▼
 │ 2. "Talk to Aria" ───┼──► n8n 02 Context (shared memory)          WAHA (Docker)
 │    Vapi web call     │                                                 │ webhook
 └──────────┬───────────┘                                                 ▼
            │ voice                                               n8n 04 WhatsApp Agent
            ▼                                                     Gemini + Postgres chat memory
   Vapi cloud ──tool calls / end-of-call (ngrok)──► n8n 03 Vapi Server     │
                                                    │                     │
                                                    ▼                     ▼
                                 Postgres: contacts · appointments · interactions (SHARED MEMORY)
                                 SQL functions: check_availability · book · reschedule · cancel
                                                    │
                                n8n 05 Sheet mirror ┘   n8n 06 Board API ──► crm.html (live)
```

**Shared memory:** every channel writes to the `interactions` table, keyed by phone number.
* Before a voice call, the page loads the customer's history (`/context`) and passes it to the Vapi assistant.
* After the call, Gemini summarises the transcript, the summary is saved, and it is sent to the customer on WhatsApp.
* On WhatsApp, the agent reads the same history on every message. So "what did I book on the call?" just works.
* Both agents use the **same booking tools** (Postgres functions), so the rules can never drift between channels.

## Workflows (`n8n/workflows`)

| # | Workflow | Trigger | What it does |
|---|---|---|---|
| 01 | Lead Intake | `POST /webhook/lead` | validate → upsert contact → reply to page → WhatsApp welcome → Sheet |
| 02 | Customer Context API | `GET /webhook/context` | returns the shared-memory briefing for a phone |
| 03 | Vapi Voice Agent Server | `POST /webhook/vapi` | runs voice tool calls; end of call: summary → memory → CRM → WhatsApp |
| 04 | WhatsApp AI Agent | `POST /webhook/waha` | WAHA message → memory → Gemini agent with tools → reply |
| 05 | CRM Mirror to Google Sheet | `POST /webhook/crm-sync` | upserts the contact row in the `CRM` tab (optional) |
| 06 | CRM Board API | `GET /webhook/crm-list` | data for the live board `crm.html` |

## Everyday use (after setup)
* **Start:** open Docker Desktop, then double-click **`START-SmileCare.bat`**. It starts everything plus ngrok, and opens n8n at http://localhost:5678.
* **Stop:** double-click **`STOP-SmileCare.bat`**. All data and the WhatsApp login are kept.
* Your own `npm` n8n also uses port 5678. Stop SmileCare before you type `n8n` in a terminal.

## Setup (about 30 minutes)

### 0. What you need
* **Docker Desktop**, **Node.js 18+**, **ngrok** (all already on this PC).
* **Two WhatsApp numbers:** a **spare number** for the clinic bot, linked to WAHA (it's unofficial, so don't use your main number), and your **personal number** to act as the customer. The bot ignores messages it sends to itself.
* Free accounts and keys:
  * **Gemini API key**: https://aistudio.google.com/apikey
  * **Vapi**: https://dashboard.vapi.ai. Under *API Keys*, copy the **Private** and **Public** keys.
  * **ngrok**: https://dashboard.ngrok.com. Copy your authtoken, then under *Domains* claim the **free static domain**.

> If you already run n8n with `npx n8n`, stop it first (port 5678), or export your old workflows. This project runs its own n8n in Docker so that n8n, WAHA and Postgres share one network.

### 1. Configure
```powershell
Copy-Item .env.example .env
notepad .env
```
Fill in `GEMINI_API_KEY`, `PUBLIC_URL` (your ngrok domain, e.g. `https://cool-name.ngrok-free.app/`), `VAPI_PRIVATE_KEY` and `VAPI_PUBLIC_KEY`. Check `TIMEZONE`.

### 2. Start everything
```powershell
docker compose up -d
```
```powershell
powershell -ExecutionPolicy Bypass -File scripts\setup-n8n.ps1
```
The script imports the Postgres and Gemini credentials and all 6 workflows, then activates them. Open http://localhost:5678 and create the n8n owner account (it stays local).

* If `GEMINI_API_KEY` was empty, the script creates a placeholder. Open *Credentials → Google Gemini (SmileCare)* in n8n and paste your key. Until then, the WhatsApp bot replies with a "hiccup" message, and call summaries fall back to the raw transcript.
* The *Google Sheets (SmileCare)* credential is an empty placeholder that exists so the workflows can activate. See "Optional: Google Sheet mirror" below.
* Tested with n8n **3.4.5** (pinned in `docker-compose.yml`).

### 3. Connect WhatsApp (WAHA)
1. Open http://localhost:3000/dashboard. Log in with username `admin` and the `WAHA_DASHBOARD_PASSWORD` from `.env` (WAHA rejects weak passwords such as `admin`). When it asks for the API key, use `WAHA_API_KEY`.
2. Start the session **`default`**. On the spare phone, go to *WhatsApp → Linked devices → Link a device* and scan the QR code.
3. When the status is **WORKING**, send that number a message from your personal WhatsApp. Aria should answer.

### 4. Expose n8n for Vapi and create the voice assistant
```powershell
ngrok http --url=cool-name.ngrok-free.app 5678
```
(keep this window open), then in a second terminal:
```powershell
node scripts\create-vapi-assistant.mjs
```
This creates the 4 booking tools plus an end-call tool and the **SmileCare Receptionist** assistant in Vapi, all pointing to `PUBLIC_URL/webhook/vapi`, and writes the ids into `web/config.js`. Run it again whenever you change `vapi/*.json`.

### 5. Try it
* Patient site: http://localhost:8080
* Live CRM board: http://localhost:8080/crm.html
* n8n executions: http://localhost:5678 (open a workflow, then the *Executions* tab)

### Optional: Google Sheet mirror
1. Create a Google Sheet with a tab named **`CRM`** and this header row:
   `phone | name | email | service | stage | source | next_appointment | last_channel | last_activity | updated_at`
2. Put the sheet id (the long part of its URL) in `.env` as `GOOGLE_SHEET_ID`, then run `docker compose up -d` again.
3. In n8n, open *Credentials → Google Sheets (SmileCare)*, paste an OAuth Client ID and Secret, and click **Connect**. To create the OAuth client in Google Cloud, see the n8n docs page "Google OAuth2 single service"; the redirect URL is shown in the credential dialog.

## Business rules (in `db/init.sql`)
* Monday to Saturday, 09:00–17:00, 30-minute slots (last slot 16:30). Closed on Sunday. Bookings up to 60 days ahead.
* One active appointment per patient (the agents are told to reschedule instead). One patient per slot (enforced by a unique index).
* Pipeline stages: `New Lead → Contacted → Booked → Rescheduled / Cancelled`.

Useful SQL (`docker compose exec postgres psql -U smilecare`):
```sql
SELECT * FROM crm_board;
SELECT get_customer_context('923001234567');
SELECT check_availability('2026-12-10');
```
Reset demo data: `TRUNCATE interactions, appointments, contacts, n8n_chat_histories;`

## Troubleshooting
| Symptom | Fix |
|---|---|
| Form says "Could not save your details" | Workflow 01 inactive, or n8n still starting. Run `docker compose logs n8n`. |
| No WhatsApp message | WAHA session not `WORKING`: re-scan the QR. Check the HTTP node output in the n8n execution. |
| Voice call starts, but Aria can't check times | ngrok isn't running, or `PUBLIC_URL` differs from the URL in Vapi. Re-run the Vapi script. |
| WhatsApp bot silent | No Gemini credential. Open workflow 04 → Gemini node → select *Google Gemini (SmileCare)*. |
| Gemini "429 / quota" | Free-tier rate limit. Wait a minute, or switch the model node to Groq (also free). |
| Contact shows an odd long number | The WhatsApp account uses a hidden `@lid` id and WAHA couldn't resolve it. The bot still works; the memory is keyed by that id. |
