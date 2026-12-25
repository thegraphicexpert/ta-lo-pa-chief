# Ta lo pa Chief? — Who Is The Impostor?

A mobile-first, private-room social deduction game starter for 10–20 friends. Built with Next.js + Supabase Realtime and designed for deployment on Vercel.

## Included

- Anonymous player sessions (one browser/device per player)
- Private six-character room codes
- 10–20 players per room
- Host-controlled game launch
- Secret role assignment: 2 impostors for 10–14 players, 3 for 15–20, plus 1 detective
- Private role retrieval (roles are stored in a separate table and never included in the public roster)
- Crew task progress, impostor elimination, emergency meetings, voting and detective scan
- Mobile responsive UI

## Important prototype scope

This is a deployable MVP, not a full commercial game. Players discuss by voice/chat outside the app; the web app synchronizes game state, roles, tasks, meetings and votes. Movement around a 3D map, animated characters, audio chat, cooldowns, body reporting and advanced anti-cheat are not included in this first build. The art direction uses emoji-style character stand-ins and CSS UI; replace these with licensed 3D assets for a richer version.

## Setup

See [SETUP.md](./SETUP.md) for Supabase configuration, SQL installation and Vercel deployment.

## Security note

Use the SQL in `supabase/schema.sql` as supplied. Do not expose the Supabase service-role key in the browser. The client uses only the public anon key and all game mutations go through database functions. For production, add rate limiting, moderation/reporting, room expiry and stronger anti-abuse controls.
