-- Aimforge: öffentliche Rangliste
-- In Supabase unter "SQL Editor" komplett einfügen und auf "Run" klicken.

create table if not exists public.ranked (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  name     text not null check (name ~ '^[A-Za-z0-9ÄÖÜäöüß_.-]{3,16}$'),
  elo      int  not null default 0,
  runs     int  not null default 0,
  best     int  not null default 0,
  last_run timestamptz
);
create unique index if not exists ranked_name_unique on public.ranked (lower(name));

-- Jeder darf die Rangliste lesen, aber nur Name, Elo und Runden.
alter table public.ranked enable row level security;
drop policy if exists "Rangliste lesen" on public.ranked;
create policy "Rangliste lesen" on public.ranked for select using (true);
revoke all on public.ranked from anon, authenticated;
grant select (name, elo, runs, best) on public.ranked to anon, authenticated;

-- Schreiben geht nur über diese Funktion. Sie rechnet die Elo selbst aus,
-- begrenzt die Werte und lässt höchstens eine Runde pro 50 Sekunden zu.
create or replace function public.submit_run(p_name text, p_perf int)
returns table (name text, elo int, runs int, best int)
language plpgsql security definer set search_path = public
as $$
declare
  uid  uuid := auth.uid();
  r    public.ranked;
  perf int := least(greatest(coalesce(p_perf, 0), 0), 3000);
begin
  if uid is null then raise exception 'not_signed_in'; end if;
  if p_name !~ '^[A-Za-z0-9ÄÖÜäöüß_.-]{3,16}$' then raise exception 'bad_name'; end if;

  select * into r from public.ranked where user_id = uid for update;
  if not found then
    insert into public.ranked (user_id, name, elo, runs, best, last_run)
    values (uid, p_name, perf, 1, perf, now()) returning * into r;
  else
    if r.last_run > now() - interval '50 seconds' then raise exception 'too_fast'; end if;
    r.runs := r.runs + 1;
    if r.runs <= 3 then
      r.elo := round((r.elo * (r.runs - 1) + perf)::numeric / r.runs);
    else
      r.elo := round(r.elo + 80 * (1 / (1 + power(10, (r.elo - perf) / 400.0)) - 0.5));
    end if;
    r.elo := least(greatest(r.elo, 0), 3000);
    update public.ranked
       set name = p_name, elo = r.elo, runs = r.runs, best = greatest(public.ranked.best, perf), last_run = now()
     where user_id = uid returning * into r;
  end if;
  return query select r.name, r.elo, r.runs, r.best;
end $$;

revoke all on function public.submit_run(text, int) from public, anon;
grant execute on function public.submit_run(text, int) to authenticated;
