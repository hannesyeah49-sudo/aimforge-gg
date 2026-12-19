-- Aimforge: Ranglisten pro Spiel und Modus (Version 2)
-- In Supabase unter "SQL Editor" komplett einfügen und auf "Run" klicken.
-- Wer schon die erste Version eingerichtet hat: einfach auch ausführen, alte Einträge werden übernommen.

create table if not exists public.players (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name    text not null check (name ~ '^[A-Za-z0-9ÄÖÜäöüß_.-]{3,16}$')
);
create unique index if not exists players_name_unique on public.players (lower(name));

create table if not exists public.boards (
  user_id  uuid not null references auth.users(id) on delete cascade,
  board    text not null check (board ~ '^(allg|val|cs|fn)-[a-z]{2,12}$'),
  name     text not null,
  elo      int  not null default 0,
  runs     int  not null default 0,
  best     int  not null default 0,
  last_run timestamptz,
  primary key (user_id, board)
);
create index if not exists boards_board_elo on public.boards (board, elo desc);

alter table public.players enable row level security;
alter table public.boards  enable row level security;
drop policy if exists "Ranglisten lesen" on public.boards;
create policy "Ranglisten lesen" on public.boards for select using (true);
revoke all on public.boards  from anon, authenticated;
revoke all on public.players from anon, authenticated;
grant select (board, name, elo, runs, best) on public.boards to anon, authenticated;

-- Einträge aus der ersten Version übernehmen (Modus "Allgemein")
do $$ begin
  if to_regclass('public.ranked') is not null then
    insert into public.players (user_id, name) select user_id, name from public.ranked on conflict do nothing;
    insert into public.boards (user_id, board, name, elo, runs, best, last_run)
      select user_id, 'allg-ranked', name, elo, runs, best, last_run from public.ranked on conflict do nothing;
  end if;
end $$;

-- Schreiben geht nur über diese Funktion. Sie rechnet die Elo selbst aus,
-- begrenzt die Werte und lässt pro Modus höchstens eine Runde pro 50 Sekunden zu.
create or replace function public.submit_run(p_board text, p_name text, p_perf int)
returns table (board text, name text, elo int, runs int, best int)
language plpgsql security definer set search_path = public
as $$
declare
  uid  uuid := auth.uid();
  r    public.boards;
  perf int := least(greatest(coalesce(p_perf, 0), 0), 3000);
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  if p_name !~ '^[A-Za-z0-9ÄÖÜäöüß_.-]{3,16}$' then raise exception 'bad_name'; end if;
  if p_board !~ '^(allg|val|cs|fn)-[a-z]{2,12}$' then raise exception 'bad_board'; end if;

  insert into public.players as pl (user_id, name) values (uid, p_name)
    on conflict (user_id) do update set name = excluded.name where pl.name is distinct from excluded.name;
  update public.boards b set name = p_name where b.user_id = uid and b.name <> p_name;

  select * into r from public.boards b where b.user_id = uid and b.board = p_board for update;
  if not found then
    insert into public.boards (user_id, board, name, elo, runs, best, last_run)
    values (uid, p_board, p_name, perf, 1, perf, now()) returning * into r;
  else
    if r.last_run > now() - interval '50 seconds' then raise exception 'too_fast'; end if;
    r.runs := r.runs + 1;
    if r.runs <= 3 then
      r.elo := round((r.elo * (r.runs - 1) + perf)::numeric / r.runs);
    else
      r.elo := round(r.elo + 80 * (1 / (1 + power(10, (r.elo - perf) / 400.0)) - 0.5));
    end if;
    r.elo := least(greatest(r.elo, 0), 3000);
    update public.boards b
       set elo = r.elo, runs = r.runs, best = greatest(b.best, perf), last_run = now()
     where b.user_id = uid and b.board = p_board
     returning * into r;
  end if;
  return query select r.board, r.name, r.elo, r.runs, r.best;
end $$;

revoke all on function public.submit_run(text, text, int) from public, anon;
grant execute on function public.submit_run(text, text, int) to authenticated;
