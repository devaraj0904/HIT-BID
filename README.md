# HIT BID (வாங்க போலாம்)

Ride and goods booking where drivers bid and the customer chooses. Pilot version.

## Setup
1. Supabase: create a project (Mumbai region). SQL Editor -> paste `schema.sql` -> Run.
2. In SQL Editor run, with your own password: `select set_admin_password('your-secret-password');`
3. Project Settings -> API: put the Project URL and **anon / publishable** key in `config.js`. Never the service_role / secret key.
4. GitHub: Settings -> Pages -> Deploy from a branch -> `main` / root.
5. Open the Pages link. Admin: tap the app name 5 times.

## Limits of this pilot
- Driver login is phone + PIN (no SMS). WhatsApp messages are sent by tapping a button.
- Tracking updates only while the driver keeps the page open.
- Distance is an estimate (straight line x 1.3). Place search uses OpenStreetMap / Photon.
- Supabase free projects pause after a week without use.
