# Bluff Club

A bluffing party game for up to 10 friends, each on their own phone.
Each round, everyone writes a fake answer to a question, then everyone tries
to spot the real answer among the fakes.

- Play: `https://emirhanveziroglu.github.io/bluff/`
- Host menu: `https://emirhanveziroglu.github.io/bluff/#/admin` (admin password)

## How a game works

1. The host logs in, picks decks, rounds and timers, and taps **Create game**.
   The host joins automatically and gets a 4-letter code.
2. Friends open the page, tap **Join game** and enter the code and their name,
   or open the invite link.
3. Each round has three phases: **write** a fake answer, **vote** for the one
   you think is real, then see the **results**. Every phase ends early once
   everyone has answered or voted.
4. Scoring (can be changed): 2 points for finding the real answer, 1 point for
   every friend who falls for your fake. Questions with no real answer are
   opinion questions: you get 1 point per vote.

Identical fakes are merged, and both writers score. If a fake is the same as
the real answer, it is turned down with a prompt to write something else.

## How it's built

- **Frontend**: static files in this folder (`index.html`, `app.js`,
  `style.css`), served by GitHub Pages. `vendor/supabase.js` is the Supabase
  client library, copied in so the page doesn't depend on a CDN.
- **Backend**: a Supabase project (see `config.js`). All game rules, timers,
  scoring and the admin password check run inside Postgres functions in
  `sql/01_schema.sql`. The browser can only call those functions; the tables
  themselves are locked.
- **Live updates**: Supabase Realtime pings every phone whenever a game
  changes. Each phone also checks in every few seconds, so a dropped
  connection recovers by itself.
- **Timers** use the server clock, so every phone counts down to the same
  moment.
- **Reconnecting**: a phone remembers its seat, so a refresh or a locked
  screen drops you straight back in. On a new device, join with the same name
  once the old one has been quiet for 30 seconds, and your score comes with you.
  A player who has been away for 25 seconds no longer holds up the round.

## Setting up the database (one time)

1. In Supabase, open the project, then **SQL Editor**, then **New query**.
2. Paste the whole of `sql/setup.sql` and click **Run**.
3. Run the admin-password snippet you were given separately. It stores only a
   bcrypt hash of the password.

`setup.sql` is safe to run again: your decks, games and password are kept.
If you edit `01_schema.sql` or `02_seed.sql`, rebuild it with:

```bash
cd bluff/sql && { cat 01_schema.sql; echo; cat 02_seed.sql; } > setup.sql
```

## Forgot the admin password?

Run this in the Supabase SQL Editor, using a new password in place of
`NEW-PASSWORD`:

```sql
insert into public.bluff_settings(key, value)
values ('admin', jsonb_build_object('hash', extensions.crypt('NEW-PASSWORD', extensions.gen_salt('bf'))))
on conflict (key) do update set value = excluded.value;
```

## Housekeeping

Games that have had no activity for 3 days are deleted automatically
whenever a new game is created.
