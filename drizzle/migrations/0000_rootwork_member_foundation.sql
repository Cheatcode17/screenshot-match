create table public.plans (
  id text primary key,
  name text not null unique,
  monthly_price numeric(10,2) not null default 0,
  currency text not null default 'USD',
  reward_multiplier numeric(5,2) not null default 1,
  monthly_planting_cap integer not null,
  review_hours integer not null,
  sort_order smallint not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint plans_nonnegative_price check (monthly_price >= 0),
  constraint plans_positive_multiplier check (reward_multiplier > 0),
  constraint plans_nonnegative_cap check (monthly_planting_cap >= 0),
  constraint plans_positive_review_hours check (review_hours > 0)
);

insert into public.plans (id, name, monthly_price, currency, reward_multiplier, monthly_planting_cap, review_hours, sort_order) values
  ('free', 'Free', 0, 'USD', 1, 5, 48, 0),
  ('sprout', 'Sprout', 6, 'USD', 1.5, 20, 24, 1),
  ('grower', 'Grower', 12, 'USD', 2, 50, 12, 2),
  ('forest', 'Forest', 39, 'USD', 3, 200, 2, 3);

create table public.settings (
  setting_key text primary key,
  setting_value jsonb not null,
  updated_at timestamptz not null default now()
);

insert into public.settings (setting_key, setting_value) values
  ('base_credits.tree', '20'::jsonb),
  ('base_credits.fruit_or_vegetable', '8'::jsonb),
  ('base_credits.herb_or_flower', '4'::jsonb),
  ('credit_value', '0.10'::jsonb),
  ('platform_currency', '"NGN"'::jsonb),
  ('day_30_bonus_percent', '20'::jsonb),
  ('max_member_payout_percent', '75'::jsonb);

create table public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '',
  avatar_path text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create trigger profiles_set_updated_at
before update on public.profiles
for each row execute function public.set_updated_at();

create or replace function public.handle_new_user_profile()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.profiles (user_id, display_name)
  values (
    new.id,
    coalesce(
      nullif(new.raw_user_meta_data ->> 'display_name', ''),
      nullif(new.raw_user_meta_data ->> 'full_name', ''),
      nullif(new.raw_user_meta_data ->> 'name', ''),
      split_part(coalesce(new.email, 'member'), '@', 1)
    )
  )
  on conflict (user_id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created_rootwork_profile
after insert on auth.users
for each row execute function public.handle_new_user_profile();

create table public.sponsor_pools (
  id uuid primary key default gen_random_uuid(),
  sponsor_name text not null,
  initiative_name text not null,
  plant_type text check (plant_type is null or plant_type in ('tree', 'produce', 'herb_flower')),
  price_per_plant numeric(12,2) not null,
  reward_budget numeric(14,2) not null,
  remaining_budget numeric(14,2) not null,
  active boolean not null default false,
  active_from timestamptz,
  active_until timestamptz,
  created_at timestamptz not null default now(),
  constraint sponsor_pools_positive_price check (price_per_plant > 0),
  constraint sponsor_pools_nonnegative_budget check (remaining_budget >= 0 and reward_budget >= 0),
  constraint sponsor_pools_budget_ceiling check (remaining_budget <= reward_budget),
  constraint sponsor_pools_valid_window check (active_until is null or active_from is null or active_until > active_from)
);

create table public.plantings (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  plant_type text not null check (plant_type in ('tree', 'produce', 'herb_flower')),
  species text not null default '',
  photo_path text not null,
  latitude numeric(9,6) not null,
  longitude numeric(9,6) not null,
  planted_at date not null default current_date,
  sponsor_pool_id uuid references public.sponsor_pools(id) on delete set null,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  verified_at timestamptz,
  reviewer_note text,
  created_at timestamptz not null default now(),
  constraint plantings_latitude_valid check (latitude between -90 and 90),
  constraint plantings_longitude_valid check (longitude between -180 and 180),
  constraint plantings_pending_on_submission check (status <> 'pending' or (verified_at is null and reviewer_note is null))
);

create index plantings_user_created_idx on public.plantings (user_id, created_at desc);
create index plantings_sponsor_pool_idx on public.plantings (sponsor_pool_id);

create table public.credit_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  pool_id uuid not null references public.sponsor_pools(id),
  planting_id uuid references public.plantings(id),
  transaction_type text not null check (transaction_type in ('planting_reward', 'day_30_bonus', 'adjustment', 'reversal')),
  amount integer not null check (amount <> 0),
  description text not null default '',
  created_at timestamptz not null default now()
);

create index credit_transactions_user_created_idx on public.credit_transactions (user_id, created_at desc);
create index credit_transactions_pool_idx on public.credit_transactions (pool_id);
create unique index credit_transactions_planting_type_unique on public.credit_transactions (planting_id, transaction_type) where planting_id is not null and transaction_type in ('planting_reward', 'day_30_bonus');

create table public.membership_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  plan_id text not null references public.plans(id),
  status text not null check (status in ('active', 'past_due', 'canceled', 'incomplete')),
  provider text,
  provider_subscription_id text unique,
  current_period_start timestamptz,
  current_period_end timestamptz,
  created_at timestamptz not null default now(),
  constraint membership_subscriptions_paid_plan check (plan_id <> 'free')
);

create index membership_subscriptions_user_idx on public.membership_subscriptions (user_id, created_at desc);

alter table public.plans enable row level security;
alter table public.settings enable row level security;
alter table public.profiles enable row level security;
alter table public.sponsor_pools enable row level security;
alter table public.plantings enable row level security;
alter table public.credit_transactions enable row level security;
alter table public.membership_subscriptions enable row level security;

revoke all on public.plans, public.settings, public.profiles, public.sponsor_pools, public.plantings, public.credit_transactions, public.membership_subscriptions from anon, authenticated;

grant select on public.plans, public.settings, public.sponsor_pools to anon, authenticated;
grant select, update (display_name, avatar_path) on public.profiles to authenticated;
grant select, insert (user_id, plant_type, species, photo_path, latitude, longitude, planted_at, sponsor_pool_id) on public.plantings to authenticated;
grant select on public.credit_transactions, public.membership_subscriptions to authenticated;

create policy "Anyone can read active plans" on public.plans
for select to anon, authenticated using (active = true);

create policy "Anyone can read platform settings" on public.settings
for select to anon, authenticated using (true);

create policy "Members can read their own profile" on public.profiles
for select to authenticated using (user_id = (select auth.uid()));

create policy "Members can update their own profile" on public.profiles
for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

create policy "Anyone can read active sponsor pools" on public.sponsor_pools
for select to anon, authenticated using (
  active = true
  and (active_from is null or active_from <= now())
  and (active_until is null or active_until > now())
);

create policy "Members can read their own plantings" on public.plantings
for select to authenticated using (user_id = (select auth.uid()));

create policy "Members can submit pending plantings for themselves" on public.plantings
for insert to authenticated with check (
  user_id = (select auth.uid())
  and status = 'pending'
  and verified_at is null
  and reviewer_note is null
);

create policy "Members can read their own credit transactions" on public.credit_transactions
for select to authenticated using (user_id = (select auth.uid()));

create policy "Members can read their own membership subscriptions" on public.membership_subscriptions
for select to authenticated using (user_id = (select auth.uid()));

revoke all on function public.set_updated_at() from public, anon, authenticated;
revoke all on function public.handle_new_user_profile() from public, anon, authenticated;
