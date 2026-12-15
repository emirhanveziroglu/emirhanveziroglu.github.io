-- Bluff Club: one-shot setup. Paste this whole file into Supabase > SQL Editor > Run.
-- Generated from 01_schema.sql + 02_seed.sql. Safe to run again (keeps your decks, games and password).

-- =====================================================================
-- Bluff Club: database schema + all game logic (Supabase / Postgres)
--
-- Every game rule (timers, phases, scoring, admin password) runs here,
-- inside SECURITY DEFINER functions. The browser can only call these
-- functions; it cannot read or write the tables directly (RLS is on with
-- no policies), so nobody can peek at answers or cheat from devtools.
--
-- Safe to re-run: tables use IF NOT EXISTS, functions use CREATE OR REPLACE.
-- =====================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tables

create table if not exists public.bluff_settings (
  key   text primary key,
  value jsonb not null
);

create table if not exists public.bluff_decks (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  description text not null default '',
  emoji       text not null default '🃏',
  builtin     boolean not null default false,
  created_at  timestamptz not null default now()
);

create table if not exists public.bluff_questions (
  id         uuid primary key default gen_random_uuid(),
  deck_id    uuid not null references public.bluff_decks(id) on delete cascade,
  prompt     text not null,
  answer     text,            -- null/empty = "opinion" question (vote for favourite)
  created_at timestamptz not null default clock_timestamp()
);
create index if not exists bluff_questions_deck_idx on public.bluff_questions(deck_id);

create table if not exists public.bluff_games (
  id             uuid primary key default gen_random_uuid(),
  code           text not null unique,
  status         text not null default 'lobby'
                 check (status in ('lobby','writing','voting','reveal','finished')),
  round          int  not null default 0,
  total_rounds   int  not null default 8,
  write_secs     int  not null default 60,
  vote_secs      int  not null default 30,
  reveal_secs    int  not null default 15,
  pts_truth      int  not null default 2,
  pts_fool       int  not null default 1,
  deck_ids       uuid[] not null default '{}',
  used_questions uuid[] not null default '{}',
  question_id    uuid,
  prompt         text,
  truth          text,
  deadline       timestamptz,
  version        bigint not null default 1,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table if not exists public.bluff_players (
  id        uuid primary key default gen_random_uuid(),
  game_id   uuid not null references public.bluff_games(id) on delete cascade,
  name      text not null,
  token     uuid not null default gen_random_uuid(),
  is_host   boolean not null default false,
  score     int not null default 0,
  removed   boolean not null default false,
  last_seen timestamptz not null default now(),
  joined_at timestamptz not null default clock_timestamp()
);
create index if not exists bluff_players_game_idx on public.bluff_players(game_id);
create unique index if not exists bluff_players_token_idx on public.bluff_players(token);

create table if not exists public.bluff_answers (
  id         uuid primary key default gen_random_uuid(),
  game_id    uuid not null references public.bluff_games(id) on delete cascade,
  round      int  not null,
  player_id  uuid references public.bluff_players(id) on delete cascade, -- null = the real answer
  body       text not null,
  norm       text not null,
  is_truth   boolean not null default false,
  created_at timestamptz not null default clock_timestamp()
);
create unique index if not exists bluff_answers_one_per_player
  on public.bluff_answers(game_id, round, player_id) where player_id is not null;
create index if not exists bluff_answers_round_idx on public.bluff_answers(game_id, round);

create table if not exists public.bluff_votes (
  game_id    uuid not null references public.bluff_games(id) on delete cascade,
  round      int  not null,
  player_id  uuid not null references public.bluff_players(id) on delete cascade,
  answer_id  uuid not null references public.bluff_answers(id) on delete cascade,
  created_at timestamptz not null default clock_timestamp(),
  primary key (game_id, round, player_id)
);

create table if not exists public.bluff_round_points (
  game_id   uuid not null references public.bluff_games(id) on delete cascade,
  round     int  not null,
  player_id uuid not null references public.bluff_players(id) on delete cascade,
  points    int  not null default 0,
  primary key (game_id, round, player_id)
);

-- Tiny public "something changed" table. Browsers subscribe to it via
-- Supabase Realtime; it holds no secrets, only a version counter per game.
create table if not exists public.bluff_ticks (
  code       text primary key references public.bluff_games(code) on delete cascade,
  version    bigint not null default 1,
  updated_at timestamptz not null default now()
);

-- ------------------------------------------------------------- security

alter table public.bluff_settings     enable row level security;
alter table public.bluff_decks        enable row level security;
alter table public.bluff_questions    enable row level security;
alter table public.bluff_games        enable row level security;
alter table public.bluff_players      enable row level security;
alter table public.bluff_answers      enable row level security;
alter table public.bluff_votes        enable row level security;
alter table public.bluff_round_points enable row level security;
alter table public.bluff_ticks        enable row level security;

revoke all on public.bluff_settings, public.bluff_decks, public.bluff_questions,
              public.bluff_games, public.bluff_players, public.bluff_answers,
              public.bluff_votes, public.bluff_round_points, public.bluff_ticks
  from anon, authenticated;
grant select on public.bluff_ticks to anon, authenticated;

drop policy if exists "bluff ticks are public" on public.bluff_ticks;
create policy "bluff ticks are public" on public.bluff_ticks for select using (true);

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public'
                       and tablename = 'bluff_ticks') then
    alter publication supabase_realtime add table public.bluff_ticks;
  end if;
end $$;

-- ------------------------------------------------------ internal helpers

-- Normalise an answer so "The Moon!" and "moon" count as the same answer.
create or replace function public._bluff_norm(t text) returns text
language sql immutable set search_path = public as $$
  select regexp_replace(
           trim(regexp_replace(regexp_replace(lower(coalesce(t, '')), '[[:punct:]]', '', 'g'),
                               '[[:space:]]+', ' ', 'g')),
           '^(a|an|the) ', '')
$$;

create or replace function public._bluff_active_cutoff() returns timestamptz
language sql stable as $$ select now() - interval '25 seconds' $$;

create or replace function public._bluff_bump(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  update bluff_games set version = version + 1, updated_at = now()
   where id = p_game returning code into c;
  update bluff_ticks set version = version + 1, updated_at = now() where code = c;
end $$;

create or replace function public._bluff_player(p_code text, p_token uuid) returns public.bluff_players
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  select p.* into me
    from bluff_players p join bluff_games g on g.id = p.game_id
   where g.code = upper(trim(p_code)) and p.token = p_token and not p.removed;
  if not found then
    raise exception 'NOT_IN_GAME: You are not in this game any more. Join again with the code.';
  end if;
  return me;
end $$;

create or replace function public._bluff_host(p_code text, p_token uuid) returns public.bluff_players
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  me := _bluff_player(p_code, p_token);
  if not me.is_host then raise exception 'Only the host can do that.'; end if;
  return me;
end $$;

create or replace function public._bluff_check_admin(p_password text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare h text;
begin
  select value->>'hash' into h from bluff_settings where key = 'admin';
  if h is null then
    raise exception 'The admin password has not been set up yet.';
  end if;
  if p_password is null or crypt(p_password, h) <> h then
    perform pg_sleep(1);  -- slows down password guessing
    raise exception 'BAD_PASSWORD: Wrong admin password.';
  end if;
end $$;

-- Picks the next question and opens the writing phase (game row must be locked).
create or replace function public._bluff_start_round(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g bluff_games; q bluff_questions; pname text;
begin
  select * into g from bluff_games where id = p_game;
  if g.round >= g.total_rounds then
    update bluff_games set status = 'finished', deadline = null where id = p_game;
    return;
  end if;

  select * into q from bluff_questions
   where deck_id = any(g.deck_ids) and not (id = any(g.used_questions))
   order by random() limit 1;
  if not found then
    -- every question has been used: allow repeats rather than stopping
    g.used_questions := '{}';
    select * into q from bluff_questions where deck_id = any(g.deck_ids)
     order by random() limit 1;
    if not found then
      update bluff_games set status = 'finished', deadline = null where id = p_game;
      return;
    end if;
  end if;

  select name into pname from bluff_players
   where game_id = p_game and not removed
   order by (last_seen > _bluff_active_cutoff()) desc, random() limit 1;

  update bluff_games
     set status = 'writing',
         round = round + 1,
         question_id = q.id,
         prompt = replace(q.prompt, '{player}', coalesce(pname, 'someone')),
         truth = nullif(trim(coalesce(q.answer, '')), ''),
         used_questions = array_append(g.used_questions, q.id),
         deadline = now() + make_interval(secs => write_secs)
   where id = p_game;
end $$;

-- Scores the round and opens the reveal (game row must be locked).
create or replace function public._bluff_finish_voting(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g bluff_games;
begin
  select * into g from bluff_games where id = p_game;

  insert into bluff_round_points(game_id, round, player_id, points)
  select g.id, g.round, p.id, 0 from bluff_players p where p.game_id = g.id
  on conflict do nothing;

  -- found the real answer
  if g.truth is not null then
    update bluff_round_points rp set points = rp.points + g.pts_truth
      from bluff_votes v join bluff_answers a on a.id = v.answer_id
     where v.game_id = g.id and v.round = g.round and a.is_truth
       and rp.game_id = g.id and rp.round = g.round and rp.player_id = v.player_id;
  end if;

  -- fooled someone (truth decks) / got a vote (opinion decks).
  -- Identical answers are merged, so every author of that answer scores.
  update bluff_round_points rp set points = rp.points + g.pts_fool * s.cnt
    from (select mine.player_id, count(*) as cnt
            from bluff_answers mine
            join bluff_answers opt on opt.game_id = mine.game_id and opt.round = mine.round
                                  and opt.norm = mine.norm and not opt.is_truth
            join bluff_votes v on v.answer_id = opt.id and v.player_id <> mine.player_id
           where mine.game_id = g.id and mine.round = g.round and mine.player_id is not null
           group by mine.player_id) s
   where rp.game_id = g.id and rp.round = g.round and rp.player_id = s.player_id;

  update bluff_players p set score = p.score + rp.points
    from bluff_round_points rp
   where rp.game_id = g.id and rp.round = g.round and rp.player_id = p.id;

  update bluff_games set status = 'reveal',
         deadline = now() + make_interval(secs => reveal_secs)
   where id = p_game;
end $$;

-- Moves the game forward if its timer ran out or everyone is done.
-- Called on every state read and every action, so no background job is needed.
create or replace function public._bluff_maybe_advance(p_game uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g bluff_games; changed boolean; n_need int; n_ans int; i int := 0;
begin
  loop
    i := i + 1;
    exit when i > 6;
    select * into g from bluff_games where id = p_game for update;
    changed := false;

    if g.status = 'writing' then
      select count(*) into n_need from bluff_players p
       where p.game_id = g.id and not p.removed and p.last_seen > _bluff_active_cutoff()
         and not exists (select 1 from bluff_answers a
                          where a.game_id = g.id and a.round = g.round and a.player_id = p.id);
      select count(*) into n_ans from bluff_answers a
       where a.game_id = g.id and a.round = g.round and a.player_id is not null;

      if now() >= g.deadline or (n_need = 0 and n_ans > 0) then
        if g.truth is not null then
          insert into bluff_answers(game_id, round, player_id, body, norm, is_truth)
          values (g.id, g.round, null, g.truth, _bluff_norm(g.truth), true);
        end if;
        if not exists (select 1 from bluff_answers where game_id = g.id and round = g.round) then
          perform _bluff_finish_voting(g.id);   -- nothing to vote on
        else
          update bluff_games set status = 'voting',
                 deadline = now() + make_interval(secs => vote_secs)
           where id = g.id;
        end if;
        changed := true;
      end if;

    elsif g.status = 'voting' then
      -- active players who have not voted yet and have something to vote for
      select count(*) into n_need from bluff_players p
       where p.game_id = g.id and not p.removed and p.last_seen > _bluff_active_cutoff()
         and not exists (select 1 from bluff_votes v
                          where v.game_id = g.id and v.round = g.round and v.player_id = p.id)
         and exists (select 1 from bluff_answers o
                      where o.game_id = g.id and o.round = g.round
                        and o.norm not in (select m.norm from bluff_answers m
                                            where m.game_id = g.id and m.round = g.round
                                              and m.player_id = p.id));
      if now() >= g.deadline or n_need = 0 then
        perform _bluff_finish_voting(g.id);
        changed := true;
      end if;

    elsif g.status = 'reveal' then
      if now() >= g.deadline then
        if g.round >= g.total_rounds then
          update bluff_games set status = 'finished', deadline = null where id = g.id;
        else
          perform _bluff_start_round(g.id);
        end if;
        changed := true;
      end if;
    end if;

    exit when not changed;
    perform _bluff_bump(g.id);
  end loop;
end $$;

-- ----------------------------------------------------------- player API

create or replace function public.bluff_join(p_code text, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  g bluff_games;
  ex bluff_players;
  nm text := left(regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g'), 20);
  n int;
  t uuid;
  pid uuid;
begin
  if length(nm) < 1 then raise exception 'Enter a name to join.'; end if;
  select * into g from bluff_games where code = upper(trim(coalesce(p_code, ''))) for update;
  if not found then
    raise exception 'There is no game with the code "%". Check the code and try again.',
      upper(trim(coalesce(p_code, '')));
  end if;
  if g.status = 'finished' then raise exception 'That game has already finished.'; end if;

  select * into ex from bluff_players
   where game_id = g.id and lower(name) = lower(nm) and not removed;
  if found then
    -- Same name and the old device has gone quiet: treat it as a reconnect
    -- (e.g. switched phones) and keep the score.
    if ex.is_host or ex.last_seen > now() - interval '30 seconds' then
      raise exception 'Someone called "%" is already in this game. Pick another name.', nm;
    end if;
    t := gen_random_uuid();
    update bluff_players set token = t, last_seen = now() where id = ex.id;
    perform _bluff_bump(g.id);
    return jsonb_build_object('token', t, 'code', g.code, 'player_id', ex.id, 'rejoined', true);
  end if;

  select count(*) into n from bluff_players where game_id = g.id and not removed;
  if n >= 10 then raise exception 'This game is full (10 players max).'; end if;

  insert into bluff_players(game_id, name) values (g.id, nm) returning id, token into pid, t;
  perform _bluff_bump(g.id);
  return jsonb_build_object('token', t, 'code', g.code, 'player_id', pid, 'rejoined', false);
end $$;

create or replace function public.bluff_get_state(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players; g bluff_games; res jsonb; my_norm text;
begin
  me := _bluff_player(p_code, p_token);
  update bluff_players set last_seen = now() where id = me.id;
  perform _bluff_maybe_advance(me.game_id);
  select * into g from bluff_games where id = me.game_id;
  select * into me from bluff_players where id = me.id;
  select norm into my_norm from bluff_answers
   where game_id = g.id and round = g.round and player_id = me.id;

  res := jsonb_build_object(
    'server_now', floor(extract(epoch from clock_timestamp()) * 1000),
    'game', jsonb_build_object(
       'code', g.code, 'status', g.status, 'round', g.round, 'total_rounds', g.total_rounds,
       'deadline', floor(extract(epoch from g.deadline) * 1000),
       'prompt', g.prompt,
       'mode', case when g.truth is null then 'opinion' else 'truth' end,
       'write_secs', g.write_secs, 'vote_secs', g.vote_secs, 'reveal_secs', g.reveal_secs,
       'pts_truth', g.pts_truth, 'pts_fool', g.pts_fool, 'version', g.version),
    'me', jsonb_build_object('id', me.id, 'name', me.name, 'is_host', me.is_host, 'score', me.score),
    'players', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'id', p.id, 'name', p.name, 'score', p.score, 'is_host', p.is_host,
               'active', p.last_seen > _bluff_active_cutoff(),
               'answered', exists (select 1 from bluff_answers a
                                    where a.game_id = g.id and a.round = g.round and a.player_id = p.id),
               'voted', exists (select 1 from bluff_votes v
                                 where v.game_id = g.id and v.round = g.round and v.player_id = p.id),
               'round_points', (select rp.points from bluff_round_points rp
                                 where rp.game_id = g.id and rp.round = g.round and rp.player_id = p.id))
             order by p.score desc, p.joined_at), '[]'::jsonb)
        from bluff_players p where p.game_id = g.id and not p.removed)
  );

  if g.status = 'writing' then
    res := res || jsonb_build_object('my_answer',
      (select body from bluff_answers where game_id = g.id and round = g.round and player_id = me.id));

  elsif g.status = 'voting' then
    res := res || jsonb_build_object(
      'options', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', o.id, 'text', o.body, 'mine', coalesce(o.norm = my_norm, false))
               order by md5(o.id::text)), '[]'::jsonb)
          from (select distinct on (norm) id, body, norm from bluff_answers
                 where game_id = g.id and round = g.round
                 order by norm, is_truth desc, created_at) o),
      'my_vote', (select answer_id from bluff_votes
                   where game_id = g.id and round = g.round and player_id = me.id));

  elsif g.status = 'reveal' then
    res := res || jsonb_build_object(
      'truth', g.truth,
      'reveal', (
        select coalesce(jsonb_agg(jsonb_build_object(
                 'id', o.id, 'text', o.body, 'is_truth', o.is_truth,
                 'authors', (select coalesce(jsonb_agg(pl.name order by pl.name), '[]'::jsonb)
                               from bluff_answers a join bluff_players pl on pl.id = a.player_id
                              where a.game_id = g.id and a.round = g.round
                                and a.norm = o.norm and not a.is_truth),
                 'voters', (select coalesce(jsonb_agg(pl.name order by pl.name), '[]'::jsonb)
                              from bluff_votes v
                              join bluff_answers a on a.id = v.answer_id
                              join bluff_players pl on pl.id = v.player_id
                             where v.game_id = g.id and v.round = g.round and a.norm = o.norm))
               order by o.is_truth, o.votes, o.body), '[]'::jsonb)
          from (select d.*, (select count(*) from bluff_votes v join bluff_answers a on a.id = v.answer_id
                              where v.game_id = g.id and v.round = g.round and a.norm = d.norm) as votes
                  from (select distinct on (norm) id, body, norm, is_truth from bluff_answers
                         where game_id = g.id and round = g.round
                         order by norm, is_truth desc, created_at) d) o));
  end if;

  return res;
end $$;

create or replace function public.bluff_submit_answer(p_code text, p_token uuid, p_text text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players; g bluff_games; txt text; nrm text;
begin
  me := _bluff_player(p_code, p_token);
  update bluff_players set last_seen = now() where id = me.id;
  perform _bluff_maybe_advance(me.game_id);
  select * into g from bluff_games where id = me.game_id for update;
  if g.status <> 'writing' then
    raise exception 'Too late: answers are closed for this round.';
  end if;

  txt := left(trim(regexp_replace(coalesce(p_text, ''), '\s+', ' ', 'g')), 80);
  nrm := _bluff_norm(txt);
  if nrm = '' then raise exception 'Write an answer first.'; end if;
  if g.truth is not null and nrm = _bluff_norm(g.truth) then
    raise exception 'TRUTH: That is actually the real answer! Write a convincing fake instead.';
  end if;

  insert into bluff_answers(game_id, round, player_id, body, norm)
  values (g.id, g.round, me.id, txt, nrm)
  on conflict (game_id, round, player_id) where player_id is not null
  do update set body = excluded.body, norm = excluded.norm, created_at = clock_timestamp();

  perform _bluff_bump(g.id);
  perform _bluff_maybe_advance(g.id);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bluff_vote(p_code text, p_token uuid, p_answer_id uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players; g bluff_games; a bluff_answers;
begin
  me := _bluff_player(p_code, p_token);
  update bluff_players set last_seen = now() where id = me.id;
  perform _bluff_maybe_advance(me.game_id);
  select * into g from bluff_games where id = me.game_id for update;
  if g.status <> 'voting' then raise exception 'Too late: voting is closed for this round.'; end if;

  select * into a from bluff_answers where id = p_answer_id and game_id = g.id and round = g.round;
  if not found then raise exception 'That answer is no longer available.'; end if;
  if exists (select 1 from bluff_answers m where m.game_id = g.id and m.round = g.round
                and m.player_id = me.id and m.norm = a.norm) then
    raise exception 'You cannot vote for your own answer.';
  end if;

  insert into bluff_votes(game_id, round, player_id, answer_id) values (g.id, g.round, me.id, a.id)
  on conflict (game_id, round, player_id) do update set answer_id = excluded.answer_id,
                                                       created_at = clock_timestamp();
  perform _bluff_bump(g.id);
  perform _bluff_maybe_advance(g.id);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bluff_leave(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  me := _bluff_player(p_code, p_token);
  if me.is_host then raise exception 'The host cannot leave. End the game instead.'; end if;
  update bluff_players set removed = true where id = me.id;
  perform _bluff_bump(me.game_id);
  return jsonb_build_object('ok', true);
end $$;

-- ------------------------------------------------------------- host API

create or replace function public.bluff_host_start(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players; g bluff_games; n int;
begin
  me := _bluff_host(p_code, p_token);
  select * into g from bluff_games where id = me.game_id for update;
  if g.status <> 'lobby' then raise exception 'The game has already started.'; end if;
  select count(*) into n from bluff_players where game_id = g.id and not removed;
  if n < 2 then raise exception 'You need at least 2 players to start.'; end if;
  perform _bluff_start_round(g.id);
  perform _bluff_bump(g.id);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bluff_host_skip(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players; g bluff_games;
begin
  me := _bluff_host(p_code, p_token);
  select * into g from bluff_games where id = me.game_id for update;
  if g.status in ('writing', 'voting', 'reveal') then
    update bluff_games set deadline = now() where id = g.id;
    perform _bluff_maybe_advance(g.id);
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bluff_host_kick(p_code text, p_token uuid, p_player uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  me := _bluff_host(p_code, p_token);
  update bluff_players set removed = true
   where id = p_player and game_id = me.game_id and not is_host;
  perform _bluff_bump(me.game_id);
  perform _bluff_maybe_advance(me.game_id);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bluff_host_end(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  me := _bluff_host(p_code, p_token);
  update bluff_games set status = 'finished', deadline = null where id = me.game_id;
  perform _bluff_bump(me.game_id);
  return jsonb_build_object('ok', true);
end $$;

-- Same players, scores reset, back to the lobby (questions already used stay used).
create or replace function public.bluff_host_restart(p_code text, p_token uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me bluff_players;
begin
  me := _bluff_host(p_code, p_token);
  perform 1 from bluff_games where id = me.game_id for update;
  delete from bluff_votes where game_id = me.game_id;
  delete from bluff_answers where game_id = me.game_id;
  delete from bluff_round_points where game_id = me.game_id;
  update bluff_players set score = 0 where game_id = me.game_id;
  update bluff_games set status = 'lobby', round = 0, deadline = null, prompt = null,
         truth = null, question_id = null
   where id = me.game_id;
  perform _bluff_bump(me.game_id);
  return jsonb_build_object('ok', true);
end $$;

-- ------------------------------------------------------------ admin API

create or replace function public.bluff_admin_check(p_password text) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _bluff_check_admin(p_password);
  return true;
end $$;

create or replace function public._bluff_defaults() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('rounds', 8, 'write_secs', 60, 'vote_secs', 30, 'reveal_secs', 15,
                            'pts_truth', 2, 'pts_fool', 1)
         || coalesce((select value from bluff_settings where key = 'defaults'), '{}'::jsonb)
$$;

create or replace function public.bluff_admin_overview(p_password text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _bluff_check_admin(p_password);
  return jsonb_build_object(
    'defaults', _bluff_defaults(),
    'decks', (select coalesce(jsonb_agg(jsonb_build_object(
                'id', d.id, 'name', d.name, 'description', d.description, 'emoji', d.emoji,
                'builtin', d.builtin,
                'questions', (select count(*) from bluff_questions q where q.deck_id = d.id),
                'opinion', (select count(*) from bluff_questions q
                             where q.deck_id = d.id and nullif(trim(coalesce(q.answer, '')), '') is null))
              order by d.builtin desc, d.created_at), '[]'::jsonb) from bluff_decks d),
    'games', (select coalesce(jsonb_agg(jsonb_build_object(
                'code', g.code, 'status', g.status, 'round', g.round, 'total_rounds', g.total_rounds,
                'created_at', g.created_at,
                'players', (select count(*) from bluff_players p where p.game_id = g.id and not p.removed))
              order by g.created_at desc), '[]'::jsonb)
                from bluff_games g
               where g.status <> 'finished' and g.updated_at > now() - interval '1 day'));
end $$;

create or replace function public.bluff_admin_deck_questions(p_password text, p_deck uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  perform _bluff_check_admin(p_password);
  return (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'prompt', q.prompt, 'answer', q.answer)
                                    order by q.created_at), '[]'::jsonb)
            from bluff_questions q where q.deck_id = p_deck);
end $$;

create or replace function public.bluff_admin_save_deck(
  p_password text, p_id uuid, p_name text, p_description text, p_emoji text) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  perform _bluff_check_admin(p_password);
  if length(trim(coalesce(p_name, ''))) = 0 then raise exception 'Give the deck a name.'; end if;
  if p_id is null then
    insert into bluff_decks(name, description, emoji)
    values (left(trim(p_name), 40), left(trim(coalesce(p_description, '')), 140),
            coalesce(nullif(left(trim(coalesce(p_emoji, '')), 8), ''), '🃏'))
    returning id into rid;
  else
    update bluff_decks set name = left(trim(p_name), 40),
           description = left(trim(coalesce(p_description, '')), 140),
           emoji = coalesce(nullif(left(trim(coalesce(p_emoji, '')), 8), ''), '🃏')
     where id = p_id returning id into rid;
    if rid is null then raise exception 'That deck no longer exists.'; end if;
  end if;
  return rid;
end $$;

create or replace function public.bluff_admin_delete_deck(p_password text, p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _bluff_check_admin(p_password);
  delete from bluff_decks where id = p_id;
  return true;
end $$;

create or replace function public.bluff_admin_save_question(
  p_password text, p_id uuid, p_deck uuid, p_prompt text, p_answer text) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  perform _bluff_check_admin(p_password);
  if length(trim(coalesce(p_prompt, ''))) = 0 then raise exception 'Write the question first.'; end if;
  if p_id is null then
    insert into bluff_questions(deck_id, prompt, answer)
    values (p_deck, left(trim(p_prompt), 300), nullif(left(trim(coalesce(p_answer, '')), 80), ''))
    returning id into rid;
  else
    update bluff_questions set prompt = left(trim(p_prompt), 300),
           answer = nullif(left(trim(coalesce(p_answer, '')), 80), '')
     where id = p_id returning id into rid;
    if rid is null then raise exception 'That question no longer exists.'; end if;
  end if;
  return rid;
end $$;

create or replace function public.bluff_admin_delete_question(p_password text, p_id uuid) returns boolean
language plpgsql security definer set search_path = public as $$
begin
  perform _bluff_check_admin(p_password);
  delete from bluff_questions where id = p_id;
  return true;
end $$;

-- p_items: [{"prompt": "...", "answer": "..."}, ...]
create or replace function public.bluff_admin_bulk_add(p_password text, p_deck uuid, p_items jsonb) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform _bluff_check_admin(p_password);
  insert into bluff_questions(deck_id, prompt, answer)
  select p_deck, left(trim(i->>'prompt'), 300), nullif(left(trim(coalesce(i->>'answer', '')), 80), '')
    from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) i
   where length(trim(coalesce(i->>'prompt', ''))) > 0;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.bluff_admin_save_defaults(p_password text, p_defaults jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb;
begin
  perform _bluff_check_admin(p_password);
  d := jsonb_build_object(
    'rounds',      least(greatest(coalesce((p_defaults->>'rounds')::int, 8), 1), 30),
    'write_secs',  least(greatest(coalesce((p_defaults->>'write_secs')::int, 60), 15), 300),
    'vote_secs',   least(greatest(coalesce((p_defaults->>'vote_secs')::int, 30), 10), 180),
    'reveal_secs', least(greatest(coalesce((p_defaults->>'reveal_secs')::int, 15), 5), 60),
    'pts_truth',   least(greatest(coalesce((p_defaults->>'pts_truth')::int, 2), 0), 10),
    'pts_fool',    least(greatest(coalesce((p_defaults->>'pts_fool')::int, 1), 0), 10));
  insert into bluff_settings(key, value) values ('defaults', d)
  on conflict (key) do update set value = excluded.value;
  return d;
end $$;

create or replace function public.bluff_admin_change_password(p_password text, p_new text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform _bluff_check_admin(p_password);
  if length(coalesce(p_new, '')) < 6 then
    raise exception 'The new password needs at least 6 characters.';
  end if;
  update bluff_settings set value = jsonb_build_object('hash', crypt(p_new, gen_salt('bf')))
   where key = 'admin';
  return true;
end $$;

-- p_options: {"deck_ids": [...], "rounds": 8, "write_secs": 60, "vote_secs": 30,
--             "reveal_secs": 15, "pts_truth": 2, "pts_fool": 1}
create or replace function public.bluff_admin_create_game(p_password text, p_name text, p_options jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  d jsonb := _bluff_defaults() || coalesce(p_options, '{}'::jsonb);
  decks uuid[];
  c text;
  gid uuid;
  t uuid;
  nm text := left(regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g'), 20);
begin
  perform _bluff_check_admin(p_password);
  if length(nm) < 1 then raise exception 'Enter your player name.'; end if;
  select coalesce(array_agg(x::uuid), '{}') into decks
    from jsonb_array_elements_text(coalesce(d->'deck_ids', '[]'::jsonb)) x;
  if not exists (select 1 from bluff_questions where deck_id = any(decks)) then
    raise exception 'Pick at least one deck that has questions.';
  end if;

  -- tidy up old games so codes get reused and the database stays small
  delete from bluff_games where updated_at < now() - interval '3 days';

  loop
    select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ', 1 + floor(random() * 24)::int, 1), '')
      into c from generate_series(1, 4);
    exit when not exists (select 1 from bluff_games where code = c);
  end loop;

  insert into bluff_games(code, deck_ids, total_rounds, write_secs, vote_secs, reveal_secs, pts_truth, pts_fool)
  values (c, decks,
          least(greatest((d->>'rounds')::int, 1), 30),
          least(greatest((d->>'write_secs')::int, 15), 300),
          least(greatest((d->>'vote_secs')::int, 10), 180),
          least(greatest((d->>'reveal_secs')::int, 5), 60),
          least(greatest((d->>'pts_truth')::int, 0), 10),
          least(greatest((d->>'pts_fool')::int, 0), 10))
  returning id into gid;
  insert into bluff_ticks(code) values (c);
  insert into bluff_players(game_id, name, is_host) values (gid, nm, true) returning token into t;
  return jsonb_build_object('code', c, 'token', t);
end $$;

create or replace function public.bluff_admin_end_game(p_password text, p_code text) returns boolean
language plpgsql security definer set search_path = public as $$
declare gid uuid;
begin
  perform _bluff_check_admin(p_password);
  update bluff_games set status = 'finished', deadline = null
   where code = upper(trim(p_code)) returning id into gid;
  if gid is not null then perform _bluff_bump(gid); end if;
  return true;
end $$;

-- Lets the admin get back into a game as host from any device.
create or replace function public.bluff_admin_host_token(p_password text, p_code text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  perform _bluff_check_admin(p_password);
  select g.code, p.token into r from bluff_players p join bluff_games g on g.id = p.game_id
   where g.code = upper(trim(p_code)) and p.is_host;
  if not found then raise exception 'Game not found.'; end if;
  return jsonb_build_object('code', r.code, 'token', r.token);
end $$;

-- ----------------------------------------------------------- privileges

do $$
declare f record;
begin
  for f in select p.oid::regprocedure as sig, p.proname from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and (p.proname like 'bluff\_%' or p.proname like '\_bluff\_%')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname like 'bluff\_%' then
      execute format('grant execute on function %s to anon, authenticated', f.sig);
    end if;
  end loop;
end $$;

-- =====================================================================
-- Bluff Club: starter decks. Safe to re-run: a deck is only filled if it
-- has no questions yet, so your edits are never overwritten.
--
-- Questions with an answer are "truth" questions: players write fakes and
-- try to find the real answer. Questions without an answer are "opinion"
-- questions: everyone votes for their favourite. {player} is replaced by a
-- random player's name.
-- =====================================================================

insert into public.bluff_decks(id, name, description, emoji, builtin) values
  ('b1a0f000-0000-4000-8000-000000000001', 'Word Nerd',
   'Real but rare words. Invent a definition that sounds legit.', '📖', true),
  ('b1a0f000-0000-4000-8000-000000000002', 'Odd Facts',
   'True facts that sound made up. Fill in the blank.', '🧠', true),
  ('b1a0f000-0000-4000-8000-000000000003', 'Wild Kingdom',
   'Strange but true things about animals.', '🦒', true),
  ('b1a0f000-0000-4000-8000-000000000004', 'Friends Edition',
   'Questions about the people playing. No right answer, vote for the best one.', '🎭', true),
  ('b1a0f000-0000-4000-8000-000000000005', 'Hot Takes',
   'Silly prompts with no right answer. Funniest answer wins.', '🔥', true)
on conflict (id) do nothing;

create or replace function pg_temp.seed(p_deck uuid, p_items text[][]) returns void
language plpgsql as $$
declare i int;
begin
  if exists (select 1 from public.bluff_questions where deck_id = p_deck) then return; end if;
  for i in 1 .. array_length(p_items, 1) loop
    insert into public.bluff_questions(deck_id, prompt, answer, created_at)
    values (p_deck, p_items[i][1], nullif(p_items[i][2], ''), clock_timestamp());
  end loop;
end $$;

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000001', array[
  ['What does the word "snollygoster" mean?', 'A shrewd, unprincipled person'],
  ['What does the word "defenestration" mean?', 'Throwing someone out of a window'],
  ['What does the word "borborygmus" mean?', 'A rumbling noise in your stomach'],
  ['What does the word "petrichor" mean?', 'The smell of earth after rain'],
  ['What does the word "callipygian" mean?', 'Having a nicely shaped bottom'],
  ['What is a "gongoozler"?', 'Someone who idly watches boats on a canal'],
  ['What does the word "lethologica" mean?', 'Being unable to remember the word you want'],
  ['What is an "ultracrepidarian"?', 'Someone who gives opinions on things they know nothing about'],
  ['What does the word "pandiculation" mean?', 'Stretching and yawning at the same time'],
  ['What did people in old Edinburgh mean when they shouted "gardyloo"?', 'Watch out, I''m throwing slop out the window'],
  ['What does it mean to "hornswoggle" someone?', 'To cheat or trick them'],
  ['What is a "quockerwodger"?', 'A wooden puppet on strings'],
  ['What does it mean to "absquatulate"?', 'To leave suddenly'],
  ['What does it mean to "bumfuzzle" someone?', 'To confuse them'],
  ['What does "cattywampus" mean?', 'Crooked or askew'],
  ['What does "widdershins" mean?', 'Anticlockwise'],
  ['What does the word "crapulence" mean?', 'Feeling sick from eating or drinking too much'],
  ['What is a "mumpsimus"?', 'Someone who stubbornly sticks to a mistake'],
  ['What does "sialoquent" mean?', 'Spitting while you talk'],
  ['What is an "octothorpe"?', 'The # symbol'],
  ['In a stadium, what is a "vomitory"?', 'An entrance or exit passage for the crowd'],
  ['What does "jentacular" mean?', 'Having to do with breakfast'],
  ['What does the word "apricity" mean?', 'The warmth of the sun in winter'],
  ['What are "phosphenes"?', 'The colours you see when you rub your eyes'],
  ['What is an "agelast"?', 'A person who never laughs'],
  ['What does "nudiustertian" mean?', 'The day before yesterday'],
  ['What is "griffonage"?', 'Handwriting nobody can read'],
  ['What is "formication"?', 'The feeling of insects crawling on your skin'],
  ['What does it mean to "brabble"?', 'To argue loudly about something trivial'],
  ['What is "zoanthropy"?', 'Believing you have turned into an animal'],
  ['What does "lollygag" mean?', 'To dawdle and waste time'],
  ['What is a "tittle"?', 'The dot over a lowercase i or j'],
  ['What is a "snickersnee"?', 'A large knife']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000002', array[
  ['Honey found in ancient Egyptian tombs was still ___.', 'Edible'],
  ['The shortest war in history, between Britain and Zanzibar in 1896, lasted about ___.', '38 minutes'],
  ['The Eiffel Tower gets about 15 cm taller in summer because ___.', 'The metal expands in the heat'],
  ['Bananas are slightly ___.', 'Radioactive'],
  ['In Switzerland it is illegal to own just one ___, because they get lonely.', 'Guinea pig'],
  ['Scotland''s national animal is the ___.', 'Unicorn'],
  ['On Venus, a single day is longer than a ___.', 'Year'],
  ['Some of the ashes of the man who designed the Pringles can were buried in ___.', 'A Pringles can'],
  ['Cleopatra lived closer in time to the ___ than to the building of the Great Pyramid.', 'Moon landing'],
  ['Nintendo was founded in 1889 as a company that made ___.', 'Playing cards'],
  ['The voice actor of Mickey Mouse was married to the voice actor of ___.', 'Minnie Mouse'],
  ['In colonial America, lobster was so cheap it was fed to ___.', 'Prisoners'],
  ['In the 1830s, ketchup was sold as ___.', 'Medicine'],
  ['Oxford University is older than the ___ Empire.', 'Aztec'],
  ['In medieval times, a "moment" was an actual unit of time equal to ___.', '90 seconds'],
  ['Hot water sometimes freezes faster than cold water. This is called the ___ effect.', 'Mpemba'],
  ['Before it was called Google, the search engine was called ___.', 'BackRub'],
  ['In 1932, the Australian army fought a war against ___ and lost.', 'Emus'],
  ['The largest desert in the world is ___.', 'Antarctica'],
  ['Peanuts are not nuts. They are ___.', 'Legumes'],
  ['A pineapple plant takes about ___ to grow one pineapple.', 'Two years'],
  ['Play-Doh was first sold as ___.', 'Wallpaper cleaner'],
  ['Bubble wrap was originally invented to be used as ___.', 'Wallpaper'],
  ['The first product to have a barcode scanned at a checkout was a pack of ___.', 'Chewing gum'],
  ['The inventor of the frisbee was turned into a frisbee after he died. His name was Walter ___.', 'Morrison'],
  ['The fear of long words is called ___.', 'Hippopotomonstrosesquippedaliophobia'],
  ['The plastic tip at the end of a shoelace is called an ___.', 'Aglet'],
  ['There are more possible games of chess than there are ___ in the observable universe.', 'Atoms'],
  ['A bolt of lightning is about five times hotter than ___.', 'The surface of the sun'],
  ['The Hawaiian alphabet has only ___ letters.', '13']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000003', array[
  ['Wombat poop is shaped like ___.', 'Cubes'],
  ['A group of flamingos is called a ___.', 'Flamboyance'],
  ['Octopuses have ___ hearts.', 'Three'],
  ['Sea otters ___ while they sleep so they don''t drift apart.', 'Hold hands'],
  ['Butterflies taste things with their ___.', 'Feet'],
  ['A shrimp''s heart is in its ___.', 'Head'],
  ['A group of crows is called a ___.', 'Murder'],
  ['A group of owls is called a ___.', 'Parliament'],
  ['A group of jellyfish is called a ___.', 'Smack'],
  ['Koalas have fingerprints so similar to ___ that they could confuse a crime scene.', 'Humans'],
  ['Giraffes have ___ bones in their neck, the same as humans.', 'Seven'],
  ['Under their white fur, polar bears have ___ skin.', 'Black'],
  ['Cats cannot taste ___.', 'Sweetness'],
  ['A snail''s mouth contains thousands of tiny ___.', 'Teeth'],
  ['Starfish have no ___.', 'Blood'],
  ['In seahorses, it is the males who ___.', 'Give birth'],
  ['Dolphins sleep with one ___ open.', 'Eye'],
  ['Axolotls can regrow their ___.', 'Lost limbs'],
  ['Owls cannot move their ___.', 'Eyes'],
  ['Crows can remember human ___ for years.', 'Faces'],
  ['Honeybees tell each other where flowers are by ___.', 'Dancing'],
  ['A cockroach can live for about a week without its ___.', 'Head'],
  ['Flamingos are pink because of ___.', 'The food they eat'],
  ['Every dog''s ___ print is unique, like a fingerprint.', 'Nose'],
  ['Rats make a laughing sound when they are ___.', 'Tickled'],
  ['The longest recorded flight of a chicken lasted ___.', '13 seconds'],
  ['A blue whale''s heart is roughly the size of a ___.', 'Small car'],
  ['Kangaroos cannot walk ___.', 'Backwards'],
  ['Hippos produce an oily red fluid, nicknamed "___", that works like sunscreen.', 'Blood sweat'],
  ['Some turtles can breathe through their ___.', 'Bottom'],
  ['Male penguins give their partners ___ as a sign of love.', 'Pebbles']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000004', array[
  ['What is {player}''s secret talent that nobody knows about?', ''],
  ['What would {player} be famous for?', ''],
  ['What is the most {player} thing to say right now?', ''],
  ['What does {player} google at 3 a.m.?', ''],
  ['If {player} came with a warning label, what would it say?', ''],
  ['What is {player}''s autobiography called?', ''],
  ['What would {player} spend a lottery win on first?', ''],
  ['What is {player} secretly afraid of?', ''],
  ['What is the worst job {player} could have?', ''],
  ['What would {player}''s superhero name be?', ''],
  ['What would {player} bring to a desert island?', ''],
  ['What is {player}''s go-to karaoke song?', ''],
  ['What will {player} be doing in 10 years?', ''],
  ['What would {player}''s last words be?', ''],
  ['Which reality show would {player} win?', ''],
  ['What is {player}''s biggest red flag?', ''],
  ['What would {player} name their boat?', ''],
  ['What is {player}''s toxic trait?', ''],
  ['What would {player} get arrested for?', ''],
  ['What is {player}''s spirit animal, and why?', ''],
  ['What is the first thing {player} would do in a zombie apocalypse?', ''],
  ['What is {player}''s villain origin story?', ''],
  ['What would {player}''s dating profile headline be?', ''],
  ['What would a documentary about {player} be called?', ''],
  ['What is {player} weirdly competitive about?', ''],
  ['If {player} opened a restaurant, what would it be called?', ''],
  ['What would {player} do if they were invisible for a day?', ''],
  ['What would {player}''s walk-up song be?', ''],
  ['What is {player} secretly the world''s worst at?', ''],
  ['If {player} started a cult, what would it be about?', ''],
  ['What is {player} thinking about right now?', ''],
  ['What is the most-used word in {player}''s texts?', ''],
  ['What would {player}''s tattoo say?', ''],
  ['What did {player} do last weekend that they''re not telling us?', '']
]);

select pg_temp.seed('b1a0f000-0000-4000-8000-000000000005', array[
  ['The worst thing to hear your pilot say mid-flight', ''],
  ['A terrible name for a perfume', ''],
  ['The worst thing to say on a first date', ''],
  ['A rejected ice cream flavour', ''],
  ['What aliens find most confusing about humans', ''],
  ['The worst possible fortune-cookie message', ''],
  ['A bad slogan for a dentist', ''],
  ['What dogs are really saying when they bark at night', ''],
  ['A terrible theme for a wedding', ''],
  ['The most useless superpower', ''],
  ['What your houseplant thinks of you', ''],
  ['A new Olympic sport that should exist', ''],
  ['The worst thing to find in your pocket', ''],
  ['What the moon does when nobody is looking', ''],
  ['The most useless invention ever', ''],
  ['The worst thing to shout in a library', ''],
  ['A bad name for a hair salon', ''],
  ['What is really in the secret sauce', ''],
  ['The worst gift to give your boss', ''],
  ['A sure sign you''re at a bad party', ''],
  ['The worst advice a grandma could give', ''],
  ['The title of the worst self-help book', ''],
  ['What cats dream about', ''],
  ['A rejected name for a new planet', ''],
  ['The worst thing to say at a job interview', ''],
  ['What your fridge would say if it could talk', '']
]);
