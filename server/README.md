# NextPay backend

Express 5 + Prisma (PostgreSQL) API for online and offline wallet payments.

## Setup

```bash
cp .env.example .env     # fill in values, see comments inside
npm install              # also runs `prisma generate`
npx prisma migrate deploy
npm run dev              # NODE_ENV=development, auto-reload
npm start                # production-style start
npm test                 # unit/HTTP tests (no database required)
```

## Required configuration

| Variable | Required | Purpose |
| --- | --- | --- |
| `DATABASE_URL` | always | PostgreSQL connection string |
| `JWT_SECRET` | always | Signs login tokens (use 32+ random chars) |
| `OFFLINE_TX_SECRET` | production | Signing secret for offline transactions; must match the mobile client |
| `NODE_ENV` | recommended | `production` in deployment; only `development` may echo OTPs |
| `TWILIO_ACCOUNT_SID` / `TWILIO_AUTH_TOKEN` / `TWILIO_PHONE_NUMBER` | production | OTP SMS delivery |
| `BACKEND_API_KEY` | if using SMS gateway | `x-api-key` for gateway endpoints |
| `CORS_ORIGINS` | recommended | Comma-separated allowed browser origins (unset = allow all) |
| `TRUST_PROXY` | behind a proxy | Proxy hop count (defaults to 1 in production) |

The server refuses to start in production if a required variable is missing.

## Health checks

- `GET /health` — process is up
- `GET /health/ready` — database reachable (503 otherwise)

See `SECURITY_AUDIT_REPORT.md` for the security review and known remaining risks.
