-- =====================================================================
-- SmileCare AI Receptionist: database
-- One Postgres database is the single source of truth for every channel:
--   * contacts      -> the CRM (pipeline stage per lead)
--   * appointments  -> bookings
--   * interactions  -> the SHARED MEMORY timeline (form, voice, whatsapp, system)
-- The booking rules live in SQL functions, so the voice agent and the
-- WhatsApp agent call exactly the same logic.
-- Every customer is keyed by phone number, digits only, with country code
-- (e.g. 923001234567).
-- =====================================================================

CREATE TABLE IF NOT EXISTS contacts (
  phone       text PRIMARY KEY,
  name        text,
  email       text,
  service     text,
  stage       text NOT NULL DEFAULT 'New Lead',
  source      text NOT NULL DEFAULT 'website',
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS appointments (
  id          serial PRIMARY KEY,
  phone       text NOT NULL REFERENCES contacts(phone) ON DELETE CASCADE,
  starts_at   timestamp NOT NULL,             -- clinic local time
  service     text NOT NULL DEFAULT 'Check-up',
  status      text NOT NULL DEFAULT 'booked', -- booked | cancelled
  booked_via  text,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS one_booking_per_slot
  ON appointments (starts_at) WHERE status = 'booked';

CREATE TABLE IF NOT EXISTS interactions (
  id          serial PRIMARY KEY,
  phone       text NOT NULL,
  channel     text NOT NULL CHECK (channel IN ('form','voice','whatsapp','system')),
  summary     text NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS interactions_phone_time ON interactions (phone, created_at DESC);

-- ---------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------

-- Digits only, no leading 00.  "+92 300-1234567" -> "923001234567"
CREATE OR REPLACE FUNCTION normalize_phone(p text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT nullif(regexp_replace(regexp_replace(coalesce(p,''), '@.*$', ''), '^\+?0{2}|\D', '', 'g'), '')
$$;

-- "Thursday 11 December at 3:00 PM"
CREATE OR REPLACE FUNCTION fmt_ts(ts timestamp) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT to_char(ts, 'FMDay DD FMMonth "at" FMHH12:MI AM')
$$;

-- Accepts 2026-12-11, 11/12/2026 (day first), "today", "tomorrow"
CREATE OR REPLACE FUNCTION parse_date(p text) RETURNS date
LANGUAGE plpgsql STABLE AS $$
DECLARE s text := lower(trim(coalesce(p,'')));
BEGIN
  IF s = '' THEN RETURN NULL; END IF;
  IF s = 'today' THEN RETURN current_date; END IF;
  IF s = 'tomorrow' THEN RETURN current_date + 1; END IF;
  IF s ~ '^\d{1,2}/\d{1,2}/\d{4}$' THEN RETURN to_date(s, 'DD/MM/YYYY'); END IF;
  RETURN s::date;
EXCEPTION WHEN others THEN
  RETURN NULL;
END $$;

-- Accepts 15:00, 15.00, 3pm, 3:30 PM, 3 p.m.
CREATE OR REPLACE FUNCTION parse_time(p text) RETURNS time
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
  s text := lower(regexp_replace(coalesce(p,''), '[\s\.]', '', 'g'));
  m text[];
  h int; mi int;
BEGIN
  m := regexp_match(s, '^(\d{1,2})(?::?(\d{2}))?(am|pm|a|p)?m?$');
  IF m IS NULL THEN RETURN NULL; END IF;
  h := m[1]::int;
  mi := coalesce(m[2], '0')::int;
  IF m[3] IN ('pm','p') AND h < 12 THEN h := h + 12; END IF;
  IF m[3] IN ('am','a') AND h = 12 THEN h := 0; END IF;
  IF h > 23 OR mi > 59 THEN RETURN NULL; END IF;
  RETURN make_time(h, mi, 0);
END $$;

-- Clinic hours: Monday to Saturday, 09:00-17:00, 30-minute slots (last slot 16:30).
-- Returns NULL if the slot is bookable, otherwise a reason a person can read.
CREATE OR REPLACE FUNCTION slot_problem(ts timestamp, ignore_appt int DEFAULT NULL) RETURNS text
LANGUAGE sql STABLE AS $$
  SELECT CASE
    WHEN ts < localtimestamp + interval '30 minutes' THEN 'That time has already passed or is too soon.'
    WHEN extract(isodow FROM ts) = 7 THEN 'The clinic is closed on Sundays.'
    WHEN ts::date > current_date + 60 THEN 'We only book up to 60 days ahead.'
    WHEN ts::time < time '09:00' OR ts::time > time '16:30' THEN 'Our hours are 9:00 AM to 5:00 PM (last appointment 4:30 PM).'
    WHEN extract(minute FROM ts) NOT IN (0, 30) THEN 'Appointments start on the hour or half hour.'
    WHEN EXISTS (SELECT 1 FROM appointments a
                 WHERE a.starts_at = ts AND a.status = 'booked'
                   AND a.id IS DISTINCT FROM ignore_appt)
         THEN 'Sorry, ' || fmt_ts(ts) || ' is already taken.'
  END
$$;

CREATE OR REPLACE FUNCTION upcoming_appointment(p_phone text)
RETURNS appointments LANGUAGE sql STABLE AS $$
  SELECT * FROM appointments
  WHERE phone = normalize_phone(p_phone) AND status = 'booked' AND starts_at >= localtimestamp
  ORDER BY starts_at LIMIT 1
$$;

CREATE OR REPLACE FUNCTION log_interaction(p_phone text, p_channel text, p_summary text)
RETURNS void LANGUAGE sql AS $$
  INSERT INTO interactions (phone, channel, summary)
  SELECT normalize_phone(p_phone), p_channel, left(p_summary, 2000)
  WHERE normalize_phone(p_phone) IS NOT NULL AND coalesce(trim(p_summary), '') <> '';
$$;

CREATE OR REPLACE FUNCTION ensure_contact(p_phone text, p_name text DEFAULT NULL, p_source text DEFAULT 'website')
RETURNS void LANGUAGE sql AS $$
  INSERT INTO contacts (phone, name, source)
  VALUES (normalize_phone(p_phone), nullif(trim(p_name), ''), p_source)
  ON CONFLICT (phone) DO UPDATE
    SET name = coalesce(contacts.name, excluded.name);
$$;

-- ---------------------------------------------------------------------
-- Tools (used by BOTH the voice agent and the WhatsApp agent)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION check_availability(p_date text) RETURNS text
LANGUAGE plpgsql STABLE AS $$
DECLARE d date := parse_date(p_date); free text;
BEGIN
  IF d IS NULL THEN RETURN 'I could not understand that date. Please use YYYY-MM-DD.'; END IF;
  IF d < current_date THEN RETURN 'That date is in the past. Today is ' || to_char(current_date, 'FMDay DD FMMonth YYYY') || '.'; END IF;
  IF extract(isodow FROM d) = 7 THEN RETURN 'The clinic is closed on Sundays. We are open Monday to Saturday, 9 AM to 5 PM.'; END IF;
  IF d > current_date + 60 THEN RETURN 'We only book up to 60 days ahead.'; END IF;

  SELECT string_agg(to_char(t, 'FMHH12:MI AM'), ', ' ORDER BY t) INTO free
  FROM generate_series(d + time '09:00', d + time '16:30', interval '30 minutes') AS t
  WHERE slot_problem(t) IS NULL;

  IF free IS NULL THEN
    RETURN 'No free slots left on ' || to_char(d, 'FMDay DD FMMonth') || '. Please suggest another day.';
  END IF;
  RETURN 'Free slots on ' || to_char(d, 'FMDay DD FMMonth') || ': ' || free || '.';
END $$;

CREATE OR REPLACE FUNCTION book_appointment(p_phone text, p_date text, p_time text, p_service text, p_channel text DEFAULT 'system')
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  ph text := normalize_phone(p_phone);
  d date := parse_date(p_date);
  t time := parse_time(p_time);
  ts timestamp; prob text; existing appointments; svc text; new_id int;
BEGIN
  IF ph IS NULL THEN RETURN 'I need the customer''s phone number before booking.'; END IF;
  IF d IS NULL OR t IS NULL THEN RETURN 'Please give the date as YYYY-MM-DD and the time as HH:MM.'; END IF;
  ts := d + t;
  svc := coalesce(nullif(trim(p_service), ''), 'Check-up');

  PERFORM ensure_contact(ph, NULL, p_channel);
  existing := upcoming_appointment(ph);
  IF existing.id IS NOT NULL THEN
    RETURN 'This customer already has a ' || existing.service || ' on ' || fmt_ts(existing.starts_at)
        || '. Use reschedule_appointment to move it, or cancel_appointment first.';
  END IF;

  prob := slot_problem(ts);
  IF prob IS NOT NULL THEN
    RETURN prob || ' ' || check_availability(d::text);
  END IF;

  INSERT INTO appointments (phone, starts_at, service, booked_via)
  VALUES (ph, ts, svc, p_channel) RETURNING id INTO new_id;
  UPDATE contacts SET stage = 'Booked', service = svc, updated_at = now() WHERE phone = ph;
  PERFORM log_interaction(ph, 'system', 'Booked ' || svc || ' for ' || fmt_ts(ts) || ' (via ' || p_channel || ').');

  RETURN 'Booked! ' || svc || ' on ' || fmt_ts(ts) || '. Appointment #' || new_id || '.';
EXCEPTION WHEN unique_violation THEN
  RETURN 'Sorry, that slot was just taken. ' || check_availability(d::text);
END $$;

CREATE OR REPLACE FUNCTION reschedule_appointment(p_phone text, p_date text, p_time text, p_channel text DEFAULT 'system')
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  ph text := normalize_phone(p_phone);
  d date := parse_date(p_date);
  t time := parse_time(p_time);
  ts timestamp; prob text; appt appointments;
BEGIN
  appt := upcoming_appointment(ph);
  IF appt.id IS NULL THEN RETURN 'There is no upcoming appointment to reschedule. Offer to book a new one.'; END IF;
  IF d IS NULL OR t IS NULL THEN RETURN 'Please give the new date as YYYY-MM-DD and the time as HH:MM.'; END IF;
  ts := d + t;
  IF ts = appt.starts_at THEN RETURN 'The appointment is already at ' || fmt_ts(ts) || '.'; END IF;

  prob := slot_problem(ts, appt.id);
  IF prob IS NOT NULL THEN RETURN prob || ' ' || check_availability(d::text); END IF;

  UPDATE appointments SET starts_at = ts, updated_at = now() WHERE id = appt.id;
  UPDATE contacts SET stage = 'Rescheduled', updated_at = now() WHERE phone = ph;
  PERFORM log_interaction(ph, 'system', 'Rescheduled ' || appt.service || ' from ' || fmt_ts(appt.starts_at)
                                      || ' to ' || fmt_ts(ts) || ' (via ' || p_channel || ').');
  RETURN 'Done. The ' || appt.service || ' moved from ' || fmt_ts(appt.starts_at) || ' to ' || fmt_ts(ts) || '.';
EXCEPTION WHEN unique_violation THEN
  RETURN 'Sorry, that slot was just taken. ' || check_availability(d::text);
END $$;

CREATE OR REPLACE FUNCTION cancel_appointment(p_phone text, p_channel text DEFAULT 'system')
RETURNS text LANGUAGE plpgsql AS $$
DECLARE ph text := normalize_phone(p_phone); appt appointments;
BEGIN
  appt := upcoming_appointment(ph);
  IF appt.id IS NULL THEN RETURN 'There is no upcoming appointment to cancel.'; END IF;
  UPDATE appointments SET status = 'cancelled', updated_at = now() WHERE id = appt.id;
  UPDATE contacts SET stage = 'Cancelled', updated_at = now() WHERE phone = ph;
  PERFORM log_interaction(ph, 'system', 'Cancelled ' || appt.service || ' on ' || fmt_ts(appt.starts_at) || ' (via ' || p_channel || ').');
  RETURN 'Cancelled the ' || appt.service || ' on ' || fmt_ts(appt.starts_at) || '.';
END $$;

-- The shared-memory "briefing" that both agents read before they answer.
CREATE OR REPLACE FUNCTION get_customer_context(p_phone text) RETURNS text
LANGUAGE plpgsql STABLE AS $$
DECLARE ph text := normalize_phone(p_phone); c contacts; appt appointments; hist text;
BEGIN
  SELECT * INTO c FROM contacts WHERE phone = ph;
  IF c.phone IS NULL THEN RETURN 'New customer. No history yet.'; END IF;
  appt := upcoming_appointment(ph);

  SELECT string_agg('- [' || channel || ', ' || to_char(created_at, 'DD Mon HH24:MI') || '] ' || summary, E'\n' ORDER BY created_at)
    INTO hist
  FROM (SELECT * FROM interactions WHERE phone = ph ORDER BY created_at DESC LIMIT 8) recent;

  RETURN 'Customer: ' || coalesce(c.name, 'unknown name') || ' | phone ' || c.phone
      || ' | CRM stage: ' || c.stage
      || coalesce(' | interested in: ' || c.service, '') || E'\n'
      || 'Upcoming appointment: ' || coalesce(appt.service || ' on ' || fmt_ts(appt.starts_at), 'none') || E'\n'
      || 'Recent history across all channels (oldest first):' || E'\n' || coalesce(hist, '- none');
END $$;

-- One entry point used by the voice agent (Vapi): tool name + JSON arguments
CREATE OR REPLACE FUNCTION run_tool(p_name text, p_phone text, p_args jsonb, p_channel text)
RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  p_args := coalesce(p_args, '{}'::jsonb);
  RETURN CASE p_name
    WHEN 'check_availability'     THEN check_availability(p_args->>'date')
    WHEN 'book_appointment'       THEN book_appointment(p_phone, p_args->>'date', p_args->>'time', p_args->>'service', p_channel)
    WHEN 'reschedule_appointment' THEN reschedule_appointment(p_phone, p_args->>'date', p_args->>'time', p_channel)
    WHEN 'cancel_appointment'     THEN cancel_appointment(p_phone, p_channel)
    WHEN 'get_customer_context'   THEN get_customer_context(p_phone)
    ELSE 'Unknown tool: ' || coalesce(p_name, '(none)')
  END;
END $$;

-- ---------------------------------------------------------------------
-- Channel entry points used by the n8n workflows
-- ---------------------------------------------------------------------

-- Website form
CREATE OR REPLACE FUNCTION upsert_lead(p_phone text, p_name text, p_email text, p_service text)
RETURNS TABLE (phone text, name text, is_new boolean, chat_id text)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE ph text := normalize_phone(p_phone); was_new boolean;
BEGIN
  IF ph IS NULL OR length(ph) < 8 THEN RAISE EXCEPTION 'A valid phone number with country code is required'; END IF;
  was_new := NOT EXISTS (SELECT 1 FROM contacts c WHERE c.phone = ph);
  INSERT INTO contacts AS c (phone, name, email, service, source)
  VALUES (ph, nullif(trim(p_name), ''), nullif(trim(p_email), ''), nullif(trim(p_service), ''), 'website')
  ON CONFLICT (phone) DO UPDATE SET
    name = coalesce(excluded.name, c.name),
    email = coalesce(excluded.email, c.email),
    service = coalesce(excluded.service, c.service),
    updated_at = now();
  PERFORM log_interaction(ph, 'form', 'Submitted the website form' || coalesce(' (interested in ' || nullif(trim(p_service), '') || ')', '') || '.');
  RETURN QUERY SELECT c.phone, c.name, was_new, c.phone || '@c.us' FROM contacts c WHERE c.phone = ph;
END $$;

-- Incoming WhatsApp message: make sure the contact exists, read the briefing, log the message
CREATE OR REPLACE FUNCTION whatsapp_inbound(p_phone text, p_push_name text, p_text text)
RETURNS TABLE (phone text, name text, context text)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE ph text := normalize_phone(p_phone); ctx text;
BEGIN
  PERFORM ensure_contact(ph, p_push_name, 'whatsapp');
  ctx := get_customer_context(ph);   -- read BEFORE logging, so it is history only
  PERFORM log_interaction(ph, 'whatsapp', 'Customer: ' || left(p_text, 300));
  RETURN QUERY SELECT c.phone, c.name, ctx FROM contacts c WHERE c.phone = ph;
END $$;

-- End of a voice call: save the AI summary and move the pipeline forward
CREATE OR REPLACE FUNCTION log_call_summary(p_phone text, p_summary text)
RETURNS TABLE (phone text, name text, upcoming text)
LANGUAGE plpgsql AS $$
#variable_conflict use_column
DECLARE ph text := normalize_phone(p_phone); appt appointments;
BEGIN
  PERFORM ensure_contact(ph, NULL, 'voice');
  PERFORM log_interaction(ph, 'voice', 'Voice call summary: ' || coalesce(nullif(trim(p_summary), ''), 'Call ended.'));
  UPDATE contacts c SET stage = 'Contacted', updated_at = now() WHERE c.phone = ph AND c.stage = 'New Lead';
  appt := upcoming_appointment(ph);
  RETURN QUERY SELECT c.phone, c.name,
    CASE WHEN appt.id IS NULL THEN NULL ELSE appt.service || ' on ' || fmt_ts(appt.starts_at) END
  FROM contacts c WHERE c.phone = ph;
END $$;

-- The CRM board (used by the live web board and the Google Sheet mirror)
CREATE OR REPLACE VIEW crm_board AS
SELECT
  c.phone, c.name, c.email, c.service, c.stage, c.source,
  CASE WHEN a.id IS NULL THEN '' ELSE a.service || ' - ' || fmt_ts(a.starts_at) END AS next_appointment,
  coalesce(i.channel, '') AS last_channel,
  coalesce(i.summary, '') AS last_activity,
  to_char(greatest(c.updated_at, coalesce(i.created_at, c.updated_at)), 'YYYY-MM-DD HH24:MI:SS') AS updated_at
FROM contacts c
LEFT JOIN LATERAL (SELECT * FROM appointments x WHERE x.phone = c.phone AND x.status = 'booked' AND x.starts_at >= localtimestamp
                   ORDER BY x.starts_at LIMIT 1) a ON true
LEFT JOIN LATERAL (SELECT * FROM interactions y WHERE y.phone = c.phone ORDER BY y.created_at DESC LIMIT 1) i ON true;
