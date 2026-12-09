// Template: scripts/create-vapi-assistant.mjs copies this to web/config.js and fills in the ids.
// (web/config.js is git-ignored so your keys never get committed.)
window.SMILECARE_CONFIG = {
  clinicName: "SmileCare Dental",
  vapiPublicKey: "",      // Vapi dashboard > API Keys > Public key
  vapiAssistantId: "",    // id of the "SmileCare Receptionist" assistant
  apiBase: "/api",        // nginx proxies this to n8n webhooks
};
