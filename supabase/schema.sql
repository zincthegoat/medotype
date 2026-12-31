-- =====================================================================
-- MeDoType database setup
-- Run this once on a fresh Supabase project (SQL Editor -> paste -> Run).
-- It creates every table, security rule and server function the site uses,
-- then restores the original avatar catalog and shop rotation.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- PROFILES
-- ---------------------------------------------------------------------
create table if not exists public.profiles (
    id                     uuid primary key references auth.users(id) on delete cascade,
    username               text not null,
    elo                    integer not null default 0,
    coins                  integer not null default 0,
    xp                     integer not null default 0,
    level                  integer not null default 1,
    avatar_id              text not null default 'default',
    unlocked_avatars       text[] not null default array['default'],
    is_admin               boolean not null default false,
    last_chest_claim       timestamptz,
    daily_chest_available  boolean not null default true,
    last_username_change   timestamptz,
    last_coin_reward_at    timestamptz,
    last_xp_reward_at      timestamptz,
    created_at             timestamptz not null default now(),
    updated_at             timestamptz not null default now(),
    constraint username_format check (username ~ '^[A-Za-z0-9_]{3,12}$'),
    constraint coins_non_negative check (coins >= 0),
    constraint elo_non_negative check (elo >= 0)
);
create unique index if not exists profiles_username_lower_idx on public.profiles (lower(username));
create index if not exists profiles_elo_idx   on public.profiles (elo desc);
create index if not exists profiles_level_idx on public.profiles (level desc, xp desc);

-- Is the signed-in user an admin? (security definer so RLS can call it without recursion)
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
    select coalesce((select is_admin from public.profiles where id = auth.uid()), false);
$$;

-- Build a valid, unique username from whatever the sign-up gave us
create or replace function public.make_unique_username(raw text)
returns text language plpgsql security definer set search_path = public as $$
declare
    base text;
    candidate text;
    n int := 0;
begin
    base := regexp_replace(coalesce(raw, ''), '[^A-Za-z0-9_]', '', 'g');
    if length(base) < 3 then base := 'typist' || base; end if;
    base := left(base, 12);
    candidate := base;
    while exists (select 1 from public.profiles where lower(username) = lower(candidate)) loop
        n := n + 1;
        candidate := left(base, 12 - length(n::text)) || n::text;
    end loop;
    return candidate;
end;
$$;

-- Create a profile automatically for every new account (email or Discord)
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
    insert into public.profiles (id, username)
    values (
        new.id,
        public.make_unique_username(coalesce(
            new.raw_user_meta_data->>'username',
            new.raw_user_meta_data->'custom_claims'->>'global_name',
            new.raw_user_meta_data->>'full_name',
            new.raw_user_meta_data->>'name',
            split_part(new.email, '@', 1)
        ))
    )
    on conflict (id) do nothing;
    return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
    after insert on auth.users
    for each row execute function public.handle_new_user();

-- Players can only change safe fields on their own profile.
-- Coins, XP, inventory and admin status can only change through the server
-- functions below (or by an admin).
-- (Runs as the caller on purpose, so current_user tells us who is making the change.)
create or replace function public.guard_profile_update()
returns trigger language plpgsql set search_path = public as $$
begin
    new.updated_at := now();

    -- Server functions run as the table owner, not as a client role: allow them.
    if current_user not in ('authenticated', 'anon') then
        return new;
    end if;

    if public.is_admin() then
        return new;
    end if;

    if new.id is distinct from old.id
       or new.coins is distinct from old.coins
       or new.xp is distinct from old.xp
       or new.level is distinct from old.level
       or new.is_admin is distinct from old.is_admin
       or new.unlocked_avatars is distinct from old.unlocked_avatars
       or new.last_chest_claim is distinct from old.last_chest_claim
       or new.daily_chest_available is distinct from old.daily_chest_available
       or new.last_coin_reward_at is distinct from old.last_coin_reward_at
       or new.last_xp_reward_at is distinct from old.last_xp_reward_at
       or new.created_at is distinct from old.created_at then
        raise exception 'You cannot change that field directly.';
    end if;

    if new.avatar_id is distinct from old.avatar_id
       and not (new.avatar_id = any(old.unlocked_avatars)) then
        raise exception 'You do not own that avatar.';
    end if;

    -- Ranked results are reported by the game client; cap how far one update can move Elo.
    if abs(new.elo - old.elo) > 50 then
        raise exception 'Elo change too large.';
    end if;

    if new.username is distinct from old.username then
        if old.last_username_change is not null
           and old.last_username_change > now() - interval '7 days' then
            raise exception 'You can only change your username once every 7 days.';
        end if;
        new.last_username_change := now();
    end if;

    return new;
end;
$$;

drop trigger if exists guard_profile_update on public.profiles;
create trigger guard_profile_update
    before update on public.profiles
    for each row execute function public.guard_profile_update();

alter table public.profiles enable row level security;
drop policy if exists "profiles are public" on public.profiles;
create policy "profiles are public" on public.profiles
    for select to anon, authenticated using (true);
drop policy if exists "update own profile or admin" on public.profiles;
create policy "update own profile or admin" on public.profiles
    for update to authenticated
    using ((select auth.uid()) = id or (select public.is_admin()))
    with check ((select auth.uid()) = id or (select public.is_admin()));

-- ---------------------------------------------------------------------
-- SHOP: ITEMS + IN-STOCK ROTATION
-- ---------------------------------------------------------------------
create table if not exists public.items (
    id          text primary key,
    name        text not null,
    src         text not null,
    price       integer not null default 0 check (price >= 0),
    category    text not null default 'Avatar',
    created_at  timestamptz not null default now()
);

create table if not exists public.instock (
    item_id     text primary key references public.items(id) on delete cascade,
    created_at  timestamptz not null default now()
);

alter table public.items   enable row level security;
alter table public.instock enable row level security;

drop policy if exists "items readable" on public.items;
create policy "items readable" on public.items for select to anon, authenticated using (true);
drop policy if exists "admins insert items" on public.items;
create policy "admins insert items" on public.items for insert to authenticated with check ((select public.is_admin()));
drop policy if exists "admins update items" on public.items;
create policy "admins update items" on public.items for update to authenticated using ((select public.is_admin()));
drop policy if exists "admins delete items" on public.items;
create policy "admins delete items" on public.items for delete to authenticated using ((select public.is_admin()));

drop policy if exists "stock readable" on public.instock;
create policy "stock readable" on public.instock for select to anon, authenticated using (true);
drop policy if exists "admins insert stock" on public.instock;
create policy "admins insert stock" on public.instock for insert to authenticated with check ((select public.is_admin()));
drop policy if exists "admins delete stock" on public.instock;
create policy "admins delete stock" on public.instock for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- SCORES
-- ---------------------------------------------------------------------
create table if not exists public.scores (
    id          bigint generated always as identity primary key,
    user_id     uuid not null references public.profiles(id) on delete cascade,
    wpm         integer not null check (wpm between 0 and 400),
    accuracy    integer not null check (accuracy between 0 and 100),
    mode        text not null,
    time_ms     integer check (time_ms is null or time_ms > 0),
    created_at  timestamptz not null default now()
);
create index if not exists scores_mode_wpm_idx  on public.scores (mode, wpm desc, accuracy desc);
create index if not exists scores_user_mode_idx on public.scores (user_id, mode, created_at desc);

alter table public.scores enable row level security;
drop policy if exists "scores readable" on public.scores;
create policy "scores readable" on public.scores for select to anon, authenticated using (true);
drop policy if exists "insert own scores" on public.scores;
create policy "insert own scores" on public.scores for insert to authenticated
    with check ((select auth.uid()) = user_id);
drop policy if exists "admins delete scores" on public.scores;
create policy "admins delete scores" on public.scores for delete to authenticated using ((select public.is_admin()));

-- ---------------------------------------------------------------------
-- FRIENDS
-- ---------------------------------------------------------------------
create table if not exists public.friends (
    id            bigint generated always as identity primary key,
    requester_id  uuid not null references public.profiles(id) on delete cascade,
    receiver_id   uuid not null references public.profiles(id) on delete cascade,
    status        text not null default 'pending' check (status in ('pending', 'accepted')),
    created_at    timestamptz not null default now(),
    check (requester_id <> receiver_id)
);
create unique index if not exists friends_pair_idx on public.friends
    (least(requester_id, receiver_id), greatest(requester_id, receiver_id));
create index if not exists friends_receiver_idx on public.friends (receiver_id);

alter table public.friends enable row level security;
drop policy if exists "see own friendships" on public.friends;
create policy "see own friendships" on public.friends for select to authenticated
    using ((select auth.uid()) in (requester_id, receiver_id));
drop policy if exists "send friend request" on public.friends;
create policy "send friend request" on public.friends for insert to authenticated
    with check ((select auth.uid()) = requester_id and status = 'pending');
drop policy if exists "accept friend request" on public.friends;
create policy "accept friend request" on public.friends for update to authenticated
    using ((select auth.uid()) = receiver_id)
    with check ((select auth.uid()) = receiver_id);
drop policy if exists "remove friendship" on public.friends;
create policy "remove friendship" on public.friends for delete to authenticated
    using ((select auth.uid()) in (requester_id, receiver_id));

-- ---------------------------------------------------------------------
-- MATCHMAKING: RANKED QUEUE + DIRECT 1v1 CHALLENGES
-- ---------------------------------------------------------------------
create table if not exists public.ranked_queue (
    id          uuid primary key default gen_random_uuid(),
    user_id     text not null,              -- auth uid, or a guest id for guests
    username    text not null,
    elo         integer not null default 0,
    status      text not null default 'searching' check (status in ('searching', 'matched')),
    match_id    text,
    created_at  timestamptz not null default now()
);
create index if not exists ranked_queue_status_idx on public.ranked_queue (status, created_at);

alter table public.ranked_queue enable row level security;
-- Matchmaking is peer-to-peer: any player in the pool can see and claim another searcher.
drop policy if exists "queue readable" on public.ranked_queue;
create policy "queue readable" on public.ranked_queue for select to anon, authenticated using (true);
drop policy if exists "queue join" on public.ranked_queue;
create policy "queue join" on public.ranked_queue for insert to anon, authenticated
    with check (status = 'searching' and length(username) <= 32);
drop policy if exists "queue match" on public.ranked_queue;
create policy "queue match" on public.ranked_queue for update to anon, authenticated
    using (true) with check (status = 'matched');
drop policy if exists "queue leave" on public.ranked_queue;
create policy "queue leave" on public.ranked_queue for delete to anon, authenticated using (true);

create table if not exists public."1v1_queue" (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null references public.profiles(id) on delete cascade,
    username         text not null,
    target_username  text not null,
    status           text not null default 'pending' check (status in ('pending', 'accepted', 'declined')),
    match_id         text,
    created_at       timestamptz not null default now()
);
create index if not exists one_v_one_target_idx on public."1v1_queue" (lower(target_username), status);

alter table public."1v1_queue" enable row level security;
drop policy if exists "see own challenges" on public."1v1_queue";
create policy "see own challenges" on public."1v1_queue" for select to authenticated
    using (
        (select auth.uid()) = user_id
        or lower(target_username) = lower((select username from public.profiles where id = (select auth.uid())))
    );
drop policy if exists "send challenge" on public."1v1_queue";
create policy "send challenge" on public."1v1_queue" for insert to authenticated
    with check ((select auth.uid()) = user_id and status = 'pending');
drop policy if exists "answer challenge" on public."1v1_queue";
create policy "answer challenge" on public."1v1_queue" for update to authenticated
    using (
        (select auth.uid()) = user_id
        or lower(target_username) = lower((select username from public.profiles where id = (select auth.uid())))
    );
drop policy if exists "cancel challenge" on public."1v1_queue";
create policy "cancel challenge" on public."1v1_queue" for delete to authenticated
    using ((select auth.uid()) = user_id);

-- Live updates for matchmaking, challenges and friend requests
do $$
begin
    begin alter publication supabase_realtime add table public.ranked_queue; exception when duplicate_object then null; end;
    begin alter publication supabase_realtime add table public."1v1_queue"; exception when duplicate_object then null; end;
    begin alter publication supabase_realtime add table public.friends;     exception when duplicate_object then null; end;
end $$;

-- ---------------------------------------------------------------------
-- SERVER FUNCTIONS (the only way coins / XP / inventory change)
-- ---------------------------------------------------------------------

-- Buy an avatar that is currently in the shop rotation. Returns your new coin balance.
create or replace function public.buy_avatar(avatar_id_to_buy text)
returns integer language plpgsql security definer set search_path = public as $$
declare
    uid uuid := auth.uid();
    item_price int;
    me public.profiles;
begin
    if uid is null then raise exception 'Log in to buy items.'; end if;

    select price into item_price
    from public.items i join public.instock s on s.item_id = i.id
    where i.id = avatar_id_to_buy;
    if item_price is null then raise exception 'That item is not in the shop right now.'; end if;

    select * into me from public.profiles where id = uid for update;
    if avatar_id_to_buy = any(me.unlocked_avatars) then raise exception 'You already own this item.'; end if;
    if me.coins < item_price then raise exception 'Not enough coins.'; end if;

    update public.profiles
       set coins = coins - item_price,
           unlocked_avatars = array_append(unlocked_avatars, avatar_id_to_buy)
     where id = uid;

    return me.coins - item_price;
end;
$$;

-- Daily chest: once every 24 hours, 50-150 coins. Returns the coins won.
create or replace function public.claim_daily_chest()
returns integer language plpgsql security definer set search_path = public as $$
declare
    uid uuid := auth.uid();
    last_claim timestamptz;
    reward int;
begin
    if uid is null then raise exception 'Log in to claim your daily chest.'; end if;

    select last_chest_claim into last_claim from public.profiles where id = uid for update;
    if last_claim is not null and last_claim > now() - interval '24 hours' then
        raise exception 'Your chest is not ready yet.';
    end if;

    reward := 50 + floor(random() * 101)::int;
    update public.profiles
       set coins = coins + reward,
           last_chest_claim = now(),
           daily_chest_available = false
     where id = uid;
    return reward;
end;
$$;

-- Coins for finishing a game. Returns coins earned (0 if the result doesn't qualify).
create or replace function public.reward_coins_for_game(wpm_score integer, acc_score integer, game_mode text)
returns integer language plpgsql security definer set search_path = public as $$
declare
    uid uuid := auth.uid();
    last_at timestamptz;
    earned int;
    cap int := 60;
begin
    if uid is null then return 0; end if;
    if wpm_score is null or acc_score is null then return 0; end if;
    if wpm_score < 10 or wpm_score > 400 or acc_score < 50 or acc_score > 100 then return 0; end if;

    select last_coin_reward_at into last_at from public.profiles where id = uid for update;
    if last_at is not null and last_at > now() - interval '3 seconds' then return 0; end if;

    earned := greatest(1, round(wpm_score * (acc_score / 100.0) / 4.0)::int);
    if game_mode = 'ranked' then earned := earned * 2; cap := 120; end if;
    if game_mode = 'spelling_bee' then cap := 15; end if;
    earned := least(earned, cap);

    update public.profiles
       set coins = coins + earned, last_coin_reward_at = now()
     where id = uid;
    return earned;
end;
$$;

-- XP for finishing a game. Level N needs N*500 XP. Returns {xp_gained, leveled_up, level, xp}.
create or replace function public.reward_xp_for_game(wpm_score integer, acc_score integer, game_mode text)
returns json language plpgsql security definer set search_path = public as $$
declare
    uid uuid := auth.uid();
    me public.profiles;
    gained int;
    cap int := 150;
    new_xp int;
    new_level int;
begin
    if uid is null then return json_build_object('xp_gained', 0, 'leveled_up', false); end if;
    if wpm_score is null or acc_score is null
       or wpm_score < 10 or wpm_score > 400 or acc_score < 50 or acc_score > 100 then
        return json_build_object('xp_gained', 0, 'leveled_up', false);
    end if;

    select * into me from public.profiles where id = uid for update;
    if me.last_xp_reward_at is not null and me.last_xp_reward_at > now() - interval '3 seconds' then
        return json_build_object('xp_gained', 0, 'leveled_up', false, 'level', me.level, 'xp', me.xp);
    end if;

    gained := greatest(5, round(wpm_score * (acc_score / 100.0) / 2.0)::int);
    if game_mode = 'ranked' then gained := round(gained * 1.5)::int; cap := 250; end if;
    if game_mode = 'spelling_bee' then cap := 30; end if;
    gained := least(gained, cap);

    new_xp := me.xp + gained;
    new_level := me.level;
    while new_xp >= new_level * 500 loop
        new_xp := new_xp - new_level * 500;
        new_level := new_level + 1;
    end loop;

    update public.profiles
       set xp = new_xp, level = new_level, last_xp_reward_at = now()
     where id = uid;

    return json_build_object('xp_gained', gained, 'leveled_up', new_level > me.level,
                             'level', new_level, 'xp', new_xp);
end;
$$;

-- Lock helper functions down: only the ones the site calls are exposed.
revoke execute on function public.make_unique_username(text) from public, anon, authenticated;
revoke execute on function public.handle_new_user()           from public, anon, authenticated;
revoke execute on function public.guard_profile_update()      from public, anon, authenticated;
revoke execute on function public.buy_avatar(text)                              from public, anon;
revoke execute on function public.claim_daily_chest()                           from public, anon;
revoke execute on function public.reward_coins_for_game(integer, integer, text) from public, anon;
revoke execute on function public.reward_xp_for_game(integer, integer, text)    from public, anon;
grant  execute on function public.buy_avatar(text)                              to authenticated;
grant  execute on function public.claim_daily_chest()                           to authenticated;
grant  execute on function public.reward_coins_for_game(integer, integer, text) to authenticated;
grant  execute on function public.reward_xp_for_game(integer, integer, text)    to authenticated;
grant  execute on function public.is_admin()                                    to anon, authenticated;

-- ---------------------------------------------------------------------
-- RESTORE THE ORIGINAL AVATAR CATALOG (exact names, images and prices)
-- ---------------------------------------------------------------------
insert into public.items (id, name, src, price, category) values
    ('default',       'Default',                     '/data/images/default.png',       0,        'Avatar'),
    ('melt',          'Melt',                        '/data/images/melt.png',          50,       'Avatar'),
    ('sos',           'SOS',                         '/data/images/sos.png',           125,      'Avatar'),
    ('innocent',      'Innocent',                    '/data/images/innocent.png',      175,      'Avatar'),
    ('viking',        'Viking',                      '/data/images/viking.png',        200,      'Avatar'),
    ('lock',          'Locker',                      '/data/images/locker.png',        215,      'Avatar'),
    ('chad',          'Chad',                        '/data/images/chad.png',          225,      'Avatar'),
    ('tightywhities', 'Whitey Tighties',             '/data/images/tightywhities.png', 240,      'Avatar'),
    ('hacker',        'Hacker',                      '/data/images/hacker.png',        300,      'Avatar'),
    ('cheese',        'Cheese',                      '/data/images/cheese.png',        340,      'Avatar'),
    ('glitch',        'Glitch',                      '/data/images/glitch.png',        404,      'Avatar'),
    ('split',         'Split',                       '/data/images/split.png',         450,      'Avatar'),
    ('depressed',     'Depressed',                   '/data/images/emo.png',           500,      'Avatar'),
    ('prison',        'Prison',                      '/data/images/prison.png',        550,      'Avatar'),
    ('hitman',        'Hitman',                      '/data/images/hitman.png',        666,      'Avatar'),
    ('closeup',       'Close Up',                    '/data/images/closeup.png',       720,      'Avatar'),
    ('rich',          'Rich',                        '/data/images/rich.png',          780,      'Avatar'),
    ('demon',         'Demon',                       '/data/images/demon.png',         800,      'Avatar'),
    ('zeus',          'Zeus',                        '/data/images/zeus.png',          1000,     'Avatar'),
    ('mafi',          'Mafia',                       '/data/images/mafia.png',         1000,     'Avatar'),
    ('angel',         'Angel',                       '/data/images/angel.png',         1200,     'Avatar'),
    ('spring',        'Easter 2026',                 '/data/images/easter2026.png',    400,      'Seasonal'),
    ('summer2026',    'Summer 2026',                 '/data/images/summer2026.png',    400,      'Seasonal'),
    ('christmas2026', 'Christmas 2026',              '/data/images/christmas2026.png', 500,      'Seasonal'),
    ('jackotype',     'TypoLantern',                 '/data/images/ween2026.png',      666,      'Seasonal'),
    ('mj',            'Micheal Jackson',             '/data/images/mj.png',            600,      'Limited'),
    ('grug',          'GRUG',                        '/data/images/grug.png',          0,        'Admin'),
    ('itsagame',      'A game called Hello Neighbor','/data/images/Itsagame.png',      0,        'Admin'),
    ('emobart',       'Emo Bart Simpson',            '/data/images/emobart.png',       0,        'Admin'),
    ('gangbob',       'GangBob',                     '/data/images/gangbob.png',       0,        'Admin'),
    ('skibidi',       'Skibidi Devin Jacob Cody',    '/data/images/skibidi.png',       0,        'Admin'),
    ('tungtung',      'TungTungTungSahur',           '/data/images/tungtung.png',      0,        'Admin'),
    ('cityboy',       'City Boy',                    '/data/images/cityboy.png',       0,        'Admin'),
    ('freerobux',     'Free Robux',                  '/data/images/freerobux.png',     80003,    'Admin'),
    ('lolol',         'slime',                       'https://static.wikia.nocookie.net/slimerancher/images/6/6c/Pink_Slime_SP.png/revision/latest?cb=20170401125704', 67676767, 'admin'),
    ('slime',         'slime',                       'https://static.wikia.nocookie.net/slimerancher/images/6/6c/Pink_Slime_SP.png/revision/latest?cb=20170401125704', 5117773,  'slime')
on conflict (id) do update
    set name = excluded.name, src = excluded.src, price = excluded.price, category = excluded.category;

-- The shop rotation exactly as it was on the old server
insert into public.instock (item_id) values
    ('default'), ('melt'), ('sos'), ('innocent'), ('lock'), ('chad'), ('tightywhities'),
    ('hacker'), ('cheese'), ('summer2026'), ('glitch'), ('split'), ('depressed'), ('prison'),
    ('closeup'), ('rich'), ('demon'), ('zeus'), ('mafi'), ('angel')
on conflict (item_id) do nothing;

-- ---------------------------------------------------------------------
-- After you sign up on the site, make yourself an admin with:
--   update public.profiles set is_admin = true where lower(username) = lower('YOUR_NAME');
-- ---------------------------------------------------------------------
