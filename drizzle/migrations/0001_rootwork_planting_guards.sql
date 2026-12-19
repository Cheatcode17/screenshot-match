create index membership_subscriptions_plan_id_idx on public.membership_subscriptions (plan_id);

create policy "Members can read their own planting evidence" on storage.objects
for select to authenticated using (
  bucket_id = 'planting-evidence'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

create policy "Members can upload planting evidence into their own folder" on storage.objects
for insert to authenticated with check (
  bucket_id = 'planting-evidence'
  and (storage.foldername(name))[1] = (select auth.uid())::text
);

create or replace function public.enforce_rootwork_planting_submission()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id uuid;
  v_plan_id text;
  v_monthly_cap integer;
  v_submitted_this_month bigint;
  v_photo_metadata jsonb;
begin
  v_user_id := (select auth.uid());

  if v_user_id is null or new.user_id <> v_user_id then
    raise exception using errcode = '42501', message = 'Plantings can only be submitted by their owner';
  end if;

  if split_part(new.photo_path, '/', 1) <> v_user_id::text then
    raise exception using errcode = '42501', message = 'Planting evidence must belong to the submitting member';
  end if;

  select metadata into v_photo_metadata
  from storage.objects
  where bucket_id = 'planting-evidence' and name = new.photo_path;

  if v_photo_metadata is null then
    raise exception using errcode = 'P0001', message = 'Upload the planting photo before submitting';
  end if;

  if coalesce(v_photo_metadata ->> 'mimetype', '') not like 'image/%' then
    raise exception using errcode = 'P0001', message = 'Planting evidence must be an image';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user_id::text, 0));

  select coalesce(
    (
      select subscription.plan_id
      from public.membership_subscriptions as subscription
      where subscription.user_id = v_user_id
        and subscription.status = 'active'
        and (subscription.current_period_end is null or subscription.current_period_end > now())
      order by subscription.current_period_start desc nulls last, subscription.created_at desc
      limit 1
    ),
    'free'
  ) into v_plan_id;

  select monthly_planting_cap into v_monthly_cap
  from public.plans
  where id = v_plan_id and active = true;

  if v_monthly_cap is null then
    raise exception using errcode = 'P0001', message = 'The current membership plan is unavailable';
  end if;

  select count(*) into v_submitted_this_month
  from public.plantings
  where user_id = v_user_id
    and created_at >= date_trunc('month', now())
    and created_at < date_trunc('month', now()) + interval '1 month';

  if v_submitted_this_month >= v_monthly_cap then
    raise exception using errcode = 'P0001', message = 'Monthly planting cap reached';
  end if;

  return new;
end;
$$;

create trigger plantings_enforce_member_cap
before insert on public.plantings
for each row execute function public.enforce_rootwork_planting_submission();

revoke all on function public.enforce_rootwork_planting_submission() from public, anon, authenticated;
