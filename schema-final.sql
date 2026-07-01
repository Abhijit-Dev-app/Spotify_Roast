-- ================================================================
-- ROAST MY PLAYLIST — Final schema
-- Supports: email/password auth, manual playlist paste, 
--           Spotify OAuth playlist fetch, roast history
--
-- Run this entire file in: Supabase dashboard → SQL Editor → Run
-- ================================================================


-- ----------------------------------------------------------------
-- TABLE: profiles
-- One row per user account. Created automatically on signup
-- via the trigger at the bottom — never insert manually.
-- ----------------------------------------------------------------
create table if not exists public.profiles (

  -- User's unique ID, linked to Supabase's built-in auth.users table.
  -- on delete cascade = if the auth account is deleted, 
  -- this profile row is automatically deleted too.
  id uuid primary key references auth.users(id) on delete cascade,

  -- Name shown in the dashboard header.
  -- Auto-filled from signup form or email prefix (see trigger below).
  display_name text,

  -- ── Spotify OAuth fields ──────────────────────────────────────
  -- These are all null until the user clicks "Connect Spotify"
  -- and completes the OAuth flow.

  -- Whether the user has successfully connected their Spotify account.
  -- The UI uses this to decide whether to show "Connect Spotify"
  -- or "Roast my top tracks".
  spotify_connected boolean not null default false,

  -- Short-lived token (expires every ~1 hour) used to call
  -- Spotify's API on the user's behalf.
  spotify_access_token text,

  -- Long-lived token used to get a new access token after it expires,
  -- without making the user log into Spotify again.
  spotify_refresh_token text,

  -- Exact timestamp when the access token expires.
  -- We check this before every Spotify API call and refresh
  -- proactively if it's expired (or about to expire).
  spotify_token_expires_at timestamptz,
  -- ─────────────────────────────────────────────────────────────

  created_at timestamptz not null default now()

);


-- ----------------------------------------------------------------
-- SECURITY: Row Level Security (RLS) on profiles
-- Ensures each logged-in user can only read/edit their OWN row.
-- Without RLS, any authenticated user could read everyone's
-- Spotify tokens — a serious security issue.
-- ----------------------------------------------------------------
alter table public.profiles enable row level security;

create policy "Users can view their own profile"
  on public.profiles for select
  using (auth.uid() = id);

create policy "Users can update their own profile"
  on public.profiles for update
  using (auth.uid() = id);

create policy "Users can insert their own profile"
  on public.profiles for insert
  with check (auth.uid() = id);


-- ----------------------------------------------------------------
-- TRIGGER: auto-create a profile row when someone signs up
-- Supabase creates a row in auth.users on signup, but NOT
-- in our profiles table — this trigger bridges that gap.
-- Fires automatically after every new signup.
-- ----------------------------------------------------------------
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      new.raw_user_meta_data->>'display_name',
      split_part(new.email, '@', 1)
    )
  );
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();


-- ----------------------------------------------------------------
-- TABLE: playlist_snapshots
-- One row = one playlist submission (either pasted manually
-- or fetched live from Spotify).
-- The full track list is stored as JSON in one column rather
-- than one row per track, because we always need the whole
-- list at once and never query individual tracks.
-- ----------------------------------------------------------------
create table if not exists public.playlist_snapshots (

  id uuid primary key default gen_random_uuid(),

  user_id uuid not null references public.profiles(id) on delete cascade,

  -- Where the tracks came from.
  -- "manual"  = user pasted them in
  -- "spotify" = fetched live via Spotify API
  -- The check() constraint means Postgres rejects any other value.
  source text not null check (source in ('manual', 'spotify')),

  -- The track list as JSON.
  -- Shape: [{ "title": "Song Name", "artist": "Artist Name" }, ...]
  -- jsonb = binary JSON, faster to query than plain json.
  raw_data jsonb not null,

  submitted_at timestamptz not null default now()

);


-- ----------------------------------------------------------------
-- SECURITY: RLS on playlist_snapshots
-- ----------------------------------------------------------------
alter table public.playlist_snapshots enable row level security;

create policy "Users can view their own snapshots"
  on public.playlist_snapshots for select
  using (auth.uid() = user_id);

create policy "Users can insert their own snapshots"
  on public.playlist_snapshots for insert
  with check (auth.uid() = user_id);


-- ----------------------------------------------------------------
-- TABLE: roasts
-- One row = one generated roast result from Gemini.
-- Linked to the snapshot (playlist) that produced it so you
-- can always trace "what tracks caused this roast?"
-- ----------------------------------------------------------------
create table if not exists public.roasts (

  id uuid primary key default gen_random_uuid(),

  -- Which user requested this roast.
  user_id uuid not null references public.profiles(id) on delete cascade,

  -- Which playlist was roasted.
  snapshot_id uuid not null references public.playlist_snapshots(id) on delete cascade,

  -- The actual roast text returned by Gemini.
  roast_text text not null,

  -- Intensity level the user selected.
  -- check() enforces only these exact three values are stored.
  intensity text not null default 'medium'
    check (intensity in ('mild', 'medium', 'savage')),

  -- When this roast was generated. Used to sort history newest-first.
  created_at timestamptz not null default now()

);


-- ----------------------------------------------------------------
-- SECURITY: RLS on roasts
-- ----------------------------------------------------------------
alter table public.roasts enable row level security;

create policy "Users can view their own roasts"
  on public.roasts for select
  using (auth.uid() = user_id);

create policy "Users can insert their own roasts"
  on public.roasts for insert
  with check (auth.uid() = user_id);


-- ----------------------------------------------------------------
-- INDEXES
-- Make the two most common queries fast:
-- 1. Load dashboard history: "all roasts for user X, newest first"
-- 2. Load snapshots: "all snapshots for user X, newest first"
-- Without indexes, Postgres scans every row in the table.
-- ----------------------------------------------------------------
create index if not exists roasts_user_id_created_at_idx
  on public.roasts (user_id, created_at desc);

create index if not exists snapshots_user_id_submitted_at_idx
  on public.playlist_snapshots (user_id, submitted_at desc);
