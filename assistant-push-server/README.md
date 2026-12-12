# Relay assistant Live Activity push service

Run one service per OpenAI project and deployment credential. Relay submits background Responses requests directly to OpenAI. This service receives response IDs and ActivityKit push tokens from Relay and uses signed OpenAI webhooks to push lock-screen status. It receives no OpenAI API keys, conversation content, or model output.

Run `node server.js` from this directory with Node.js 24 and the following environment variables. Keep the SQLite database on a persistent volume and run a single instance. Serve the service over HTTPS through your reverse proxy.

| Variable | Value |
| --- | --- |
| `ASSISTANT_PUSH_DB_PATH` | Path to a SQLite file on the persistent volume. Its parent directory must already exist. |
| `ASSISTANT_PUSH_REGISTRATION_TOKEN` | Private bearer credential for Relay installations owned by this deployment. Generate it with `openssl rand -hex 32`. |
| `OPENAI_WEBHOOK_SECRET` | Signing secret from the OpenAI webhook configuration. |
| `APNS_ENVIRONMENT` | `sandbox` for an app with the development APNs entitlement, `production` for an app with the production APNs entitlement. |
| `APNS_KEY_PATH` | Path to the Apple Push Notification service `.p8` private key. |
| `APNS_KEY_ID` | Apple Developer key ID. |
| `APNS_TEAM_ID` | Apple Developer team ID. |
| `APNS_BUNDLE_ID` | Relay app bundle ID, usually `net.sodion.relay-app`. |
| `HOST` | Listen address, `127.0.0.1` by default. |
| `PORT` | Listen port, `8788` by default. |

Add an OpenAI project webhook for `https://<service>/v1/openai-webhook` and subscribe to `response.completed`, `response.failed`, `response.incomplete`, and `response.cancelled`. In Relay's AI assistant settings, select OpenAI Responses with that project's key, enable background generation, and select 普通实况窗. Enter the push service URL and bearer credential. Check service readiness with `GET /healthz`.

While Relay is running, the device updates the same Live Activity with the current step, local tool label, and reply character count. These updates use no alerts and send no conversation text or tool arguments to this service. When iOS suspends the app, local progress updates pause. The webhook can still report a terminal model status, and Relay retrieves the reply from OpenAI when it can run again. A model response can still require a local tool or user approval before the turn finishes.

The service keeps status and token bindings for up to 12 hours and retries temporary APNs errors. The optional 系统持续处理 mode uses the iOS task card and 不显示实况窗 hides the activity. Neither mode registers a push token with this service.

Run `node --test` in this directory to test the service with simulated APNs delivery.
