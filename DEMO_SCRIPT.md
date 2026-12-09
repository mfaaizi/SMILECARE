# Recording script (about 6 minutes)

## Before you hit record
- [ ] `docker compose up -d`. All 4 containers are running (`docker compose ps`).
- [ ] ngrok is running with your static domain (`ngrok http --url=<domain> 5678`).
- [ ] The WAHA session `default` shows **WORKING** (http://localhost:3000/dashboard).
- [ ] Gemini key is set: send one test WhatsApp message and get a real answer.
- [ ] One test voice call worked end to end.
- [ ] Reset the demo data so the CRM starts empty:
  ```powershell
  docker compose exec postgres psql -U smilecare -c "TRUNCATE interactions, appointments, contacts RESTART IDENTITY; TRUNCATE n8n_chat_histories;"
  ```
  Also clear the browser's saved lead: open DevTools console → `localStorage.clear()`.
- [ ] Mirror your phone on screen (Windows *Phone Link*, or `scrcpy` for Android), or hold it up to the webcam.
- [ ] Arrange windows: browser with **site** + **CRM board** tabs, n8n editor, phone mirror.
- [ ] Headset mic, so the voice agent doesn't hear itself.

## Scene 1: the pitch and architecture (45 s)
"This is an AI receptionist for a dental clinic, built with n8n. A lead can come in from the website and talk to a voice agent in the browser, and the same AI follows up on WhatsApp. All channels share one memory and one CRM."
Show the README diagram, then quickly open each n8n workflow (01–06) and point at the sticky notes.
Key line: **"Booking rules live once, in Postgres functions. The voice agent and the WhatsApp agent call the same tools, so they can't drift apart."**

## Scene 2: lead capture (45 s)
1. Fill in the form on http://localhost:8080 with your **personal** WhatsApp number (the customer), not the bot's spare number, and choose "Teeth cleaning".
2. **The WhatsApp welcome arrives on the phone.**
3. Switch to the CRM board: the new contact appears as **New Lead**, and the timeline shows a `form` entry.
4. In n8n, open *01 Lead Intake → Executions* and show the green run.

## Scene 3: voice call (2 min)
1. Click **Talk to Aria**, allow the microphone.
2. Aria greets you by name. Say: *"Hi, I'd like a teeth cleaning this Thursday afternoon."*
3. She checks the diary (the page shows "⚙️ Checking the diary (n8n)") and offers times. Pick **3 PM**.
4. She books it. Say *"That's all, thanks"* and she ends the call.
5. Within about 10 seconds: **a WhatsApp message with the call summary and appointment arrives**, and the CRM shows **Booked** plus the appointment.
6. Show *03 Vapi Voice Agent Server → Executions*: one tool-call run, and one end-of-call run (Gemini summary → memory → WhatsApp).

## Scene 4: shared memory on WhatsApp (1.5 min)
On the phone, type:
1. *"Hey, what time did I book on the call?"* Aria answers Thursday 3 PM, **knowing what was said on the call**.
2. *"Can you move it to 4pm the same day?"* She checks, then reschedules. The CRM flips to **Rescheduled** and the board row flashes.
3. Optional: *"Actually, can I come Sunday?"* She explains the clinic is closed on Sundays and offers Monday instead.
Show *04 WhatsApp AI Agent → Executions*: the agent node, its tool calls, and the Postgres chat memory.

## Scene 5: wrap-up (30 s)
Show the CRM timeline: `form → system (booked via voice) → voice summary → whatsapp → system (rescheduled via whatsapp)`.
"One customer, three channels, one memory. Everything runs locally on open-source tools plus free tiers. The same pattern maps directly onto GoHighLevel: the contact, pipeline stages, conversations and workflows correspond to GHL's contacts, opportunities, conversations and workflows."

## If something fails on camera
- Voice tools time out: ngrok probably restarted. Re-run `node scripts\create-vapi-assistant.mjs`.
- No WhatsApp: check the WAHA session status, then re-scan the QR code.
- Gemini quota error: wait 60 s (free-tier rate limit) and retry.
