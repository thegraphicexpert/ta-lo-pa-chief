# Setup & deployment

## 1. Create Supabase project

1. Create a project at https://supabase.com.
2. In **Authentication → Sign In / Providers**, enable **Anonymous Sign-Ins**.
3. Open **SQL Editor → New query**.
4. Paste and run the complete `supabase/schema.sql` file.
5. In **Project Settings → API**, copy the Project URL and the `anon` / publishable public key.

The app intentionally uses anonymous auth so every player can join from a phone without creating an account. Supabase anonymous auth must be enabled.

## 2. Run locally

Install Node.js 20 or newer, then:

```bash
npm install
cp .env.example .env.local
```

Fill `.env.local`:

```env
NEXT_PUBLIC_SUPABASE_URL=https://YOUR_PROJECT.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=YOUR_PUBLIC_ANON_KEY
```

Then run:

```bash
npm run dev
```

Open http://localhost:3000. Use separate browsers/devices to test multiple players. The room needs at least 10 authenticated players to launch.

## 3. Deploy to Vercel

1. Push this folder to a GitHub repository.
2. In https://vercel.com, choose **Add New → Project** and import the repository.
3. Add the two environment variables above under **Project Settings → Environment Variables** for Production, Preview and Development.
4. Deploy.
5. Open the deployed URL on each player's phone. The host creates a room and shares the six-character room code.

## 4. How to play

- Host creates a room; players enter nicknames and the room code.
- 10–14 players receive 2 impostors; 15–20 receive 3. One remaining player is the detective.
- Crew members complete tasks. Impostors can eliminate one crew member at a time and this triggers a meeting.
- Players discuss outside the app, submit private votes, and the host closes voting once every living player has voted.
- Crew wins by completing the shared task goal or eliminating all impostors. Impostors win when their living count equals or exceeds the other living players.

## 5. Notes / next upgrades

- The app includes a lightweight polling fallback as well as Supabase Realtime subscriptions.
- The detective gets one private scan per round.
- A tie or skip does not eject anyone.
- This MVP has no in-app voice or text chat, 3D map movement, animated 3D character models, or anti-cheat protections. It is suitable as a starting build for a private friend-group playtest, not yet a hardened public game.
- For production, consider adding host transfer, reconnect grace periods, rate limits, profanity filters, room cleanup, server-enforced timers, and automated test coverage.
