-- Online bookings are now one fixed-length session (3 hours, $90), starting on any hour.
-- New web bookings must be exactly settings.session_hours long. Studio (admin) bookings keep
-- any length, and existing bookings can still be moved at their own length (the rule is INSERT-only).
alter table public.settings
  add column if not exists session_hours int not null default 3 check (session_hours between 1 and 12);

create or replace function public.validate_booking()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  s   public.settings;
  ls  timestamp := new.starts_at at time zone 'Australia/Brisbane';
  le  timestamp := new.ends_at   at time zone 'Australia/Brisbane';
  hrs numeric   := extract(epoch from (new.ends_at - new.starts_at)) / 3600;
begin
  if tg_op = 'UPDATE' and new.starts_at = old.starts_at and new.ends_at = old.ends_at then
    return new;
  end if;
  select * into s from public.settings where id = 1;
  if new.starts_at <= now() then raise exception 'That time has already passed. Pick a later slot.'; end if;
  if new.source = 'web' and new.starts_at > now() + make_interval(days => s.days_ahead + 1) then
    raise exception 'Bookings open % days ahead.', s.days_ahead;
  end if;
  if date_trunc('hour', ls) <> ls then raise exception 'Sessions start on the hour.'; end if;
  if hrs < 1 or hrs <> floor(hrs) or (new.source = 'web' and hrs > s.max_hours) then
    raise exception 'Sessions run 1 to % whole hours.', s.max_hours;
  end if;
  if tg_op = 'INSERT' and new.source = 'web' and hrs <> s.session_hours then
    raise exception 'Sessions are % hours.', s.session_hours;
  end if;
  if extract(hour from ls) < s.open_hour or le > date_trunc('day', ls) + make_interval(hours => s.close_hour) then
    raise exception 'Studio hours are %:00 to %:00.', lpad(s.open_hour::text, 2, '0'), lpad(s.close_hour::text, 2, '0');
  end if;
  if exists (select 1 from public.blackouts x
             where (x.room_id is null or x.room_id = new.room_id)
               and tstzrange(x.starts_at, x.ends_at, '[)') && tstzrange(new.starts_at, new.ends_at, '[)')) then
    raise exception 'The studio is closed for part of that time. Pick another slot.' using errcode = '23P01';
  end if;
  if tg_op = 'INSERT' then
    new.confirmation_sent_at := null;
    new.reminder_sent_at := null;
    if new.contact_email is null then
      select u.email into new.contact_email from auth.users u where u.id = new.user_id;
    end if;
  else
    new.reminder_sent_at := null;
    new.sms_sent_at := null;
    new.followup_sent_at := null;
  end if;
  return new;
end $function$;
