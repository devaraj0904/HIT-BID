-- HIT BID : Supabase -> SQL Editor -> paste this whole file -> Run
-- THEN set your admin password (8+ characters), run separately and do NOT save it in GitHub:
--   select set_admin_password('your-secret-password');
create extension if not exists pgcrypto;

create table if not exists admin_secret(id int primary key default 1 check(id=1), hash text, fails int default 0, locked_until timestamptz);
create table if not exists app_config(id int primary key default 1 check(id=1), off text[] default '{bike,pbike}', pct int default 100);
insert into app_config(id) values(1) on conflict do nothing;
create table if not exists drivers(id uuid primary key default gen_random_uuid(), phone text unique not null, name text not null, pin_hash text not null,
  vtype text not null check(vtype in('auto','car','bike','w3','ace','bolero','t407','f14','f17','f20','f22','f32','pbike')), body text not null default 'open' check(body in('open','container')), vno text not null, approved boolean default false,
  fails int default 0, locked_until timestamptz, token uuid, lat float8, lng float8, seen timestamptz);
create table if not exists places(id bigint generated always as identity primary key, name text not null, lat float8 not null, lng float8 not null);
create table if not exists rides(id uuid primary key default gen_random_uuid(), secret uuid not null default gen_random_uuid(),
  vtype text not null check(vtype in('auto','car','bike','w3','ace','bolero','t407','f14','f17','f20','f22','f32','pbike')), body text not null check(body in('open','container')), from_name text not null, from_lat float8 not null, from_lng float8 not null,
  to_name text not null, to_lat float8 not null, to_lng float8 not null, km numeric not null, price int not null check(price>0),
  cname text not null, cphone text not null, item text, rname text, rphone text, helpers int default 0, sched text,
  status text not null default 'open', driver_id uuid references drivers(id), amount int, otp1 text, otp2 text, fails int default 0,
  created timestamptz default now(), done_at timestamptz);
create table if not exists bids(id bigint generated always as identity primary key, ride_id uuid references rides(id) on delete cascade,
  driver_id uuid references drivers(id) on delete cascade, amount int not null check(amount>0), unique(ride_id,driver_id));

-- No direct table access: everything goes through the functions below.
alter table admin_secret enable row level security;
alter table app_config enable row level security;
alter table drivers enable row level security;
alter table places enable row level security;
alter table rides enable row level security;
alter table bids enable row level security;

create or replace function set_admin_password(p text) returns text language plpgsql set search_path=public,extensions as $$
begin
  if length(p)<8 then raise exception 'Use at least 8 characters'; end if;
  insert into admin_secret(id,hash) values(1,crypt(p,gen_salt('bf'))) on conflict(id) do update set hash=excluded.hash, fails=0, locked_until=null;
  return 'Admin password saved';
end $$;

create or replace function get_config() returns json language sql security definer set search_path=public as
$$ select json_build_object('off',off,'pct',pct) from app_config where id=1 $$;

create or replace function places_search(q text) returns json language sql security definer set search_path=public as
$$ select coalesce(json_agg(t),'[]') from (select name,lat,lng from places where length(q)>=2 and position(lower(q) in lower(name))>0 limit 6) t $$;

create or replace function ride_create(p jsonb) returns json language plpgsql security definer set search_path=public as $$
declare r rides;
begin
  if coalesce(p->>'cphone','') !~ '^[6-9][0-9]{9}$' or trim(coalesce(p->>'cname',''))='' then raise exception 'பெயர், 10 இலக்க எண் தேவை'; end if;
  if (select count(*) from rides where cphone=p->>'cphone' and status='open' and created>now()-interval '30 minutes')>=3 then raise exception 'ஏற்கெனவே 3 புக்கிங் காத்திருக்கு'; end if;
  insert into rides(vtype,body,from_name,from_lat,from_lng,to_name,to_lat,to_lng,km,price,cname,cphone,item,rname,rphone,helpers,sched,otp1,otp2)
  values(p->>'vtype',coalesce(p->>'body','open'),left(p->>'from_name',150),(p->>'from_lat')::float8,(p->>'from_lng')::float8,
    left(p->>'to_name',150),(p->>'to_lat')::float8,(p->>'to_lng')::float8,(p->>'km')::numeric,(p->>'price')::int,
    left(p->>'cname',60),p->>'cphone',left(p->>'item',100),left(p->>'rname',60),left(p->>'rphone',10),coalesce((p->>'helpers')::int,0),left(p->>'sched',30),
    (1000+floor(random()*9000))::int::text,(1000+floor(random()*9000))::int::text)
  returning * into r;
  return json_build_object('id',r.id,'secret',r.secret);
end $$;

create or replace function ride_view(p_id uuid, p_secret uuid) returns json language plpgsql security definer set search_path=public as $$
declare r rides;
begin
  select * into r from rides where id=p_id and secret=p_secret;
  if not found then return null; end if;
  return json_build_object('ride',to_jsonb(r)-'secret'-'driver_id'-'fails',
    'bids',(select coalesce(json_agg(json_build_object('id',b.id,'amount',b.amount,'name',d.name,'vno',d.vno) order by b.amount),'[]') from bids b join drivers d on d.id=b.driver_id where b.ride_id=r.id),
    'driver',(select json_build_object('name',name,'vno',vno,'phone',phone,'lat',lat,'lng',lng,'seen',seen) from drivers where id=r.driver_id));
end $$;

create or replace function ride_pick(p_id uuid, p_secret uuid, p_bid bigint) returns boolean language plpgsql security definer set search_path=public as $$
declare b bids;
begin
  perform 1 from rides where id=p_id and secret=p_secret and status='open' for update;
  if not found then return false; end if;
  select * into b from bids where id=p_bid and ride_id=p_id;
  if not found then return false; end if;
  -- one job at a time per driver
  perform 1 from drivers where id=b.driver_id for update;
  if exists(select 1 from rides where driver_id=b.driver_id and status in('assigned','going')) then return false; end if;
  update rides set status='assigned', driver_id=b.driver_id, amount=b.amount where id=p_id;
  return true;
end $$;

create or replace function ride_cancel(p_id uuid, p_secret uuid) returns void language sql security definer set search_path=public as
$$ update rides set status='cancelled' where id=p_id and secret=p_secret and status in('open','assigned') $$;

create or replace function driver_register(p_name text,p_phone text,p_pin text,p_vtype text,p_body text,p_vno text) returns text language plpgsql security definer set search_path=public,extensions as $$
begin
  if p_phone !~ '^[6-9][0-9]{9}$' or p_pin !~ '^[0-9]{4,6}$' or trim(p_name)='' or trim(p_vno)='' then raise exception 'பெயர், 10 இலக்க எண், 4-6 இலக்க PIN, வண்டி எண் தேவை'; end if;
  if exists(select 1 from drivers where phone=p_phone) then raise exception 'இந்த எண் ஏற்கெனவே பதிவாகியிருக்கு'; end if;
  insert into drivers(name,phone,pin_hash,vtype,body,vno) values(left(p_name,60),p_phone,crypt(p_pin,gen_salt('bf')),p_vtype,p_body,left(p_vno,20));
  return 'ok';
end $$;

create or replace function driver_login(p_phone text,p_pin text) returns json language plpgsql security definer set search_path=public,extensions as $$
declare d drivers; t uuid;
begin
  select * into d from drivers where phone=p_phone for update;
  if not found then return json_build_object('error','எண் அல்லது PIN தவறு'); end if;
  if d.locked_until>now() then return json_build_object('error','பல தவறான முயற்சி. 15 நிமிடம் கழித்து முயற்சி செய்யுங்க'); end if;
  if d.pin_hash<>crypt(p_pin,d.pin_hash) then
    update drivers set fails=case when fails>=4 then 0 else fails+1 end, locked_until=case when fails>=4 then now()+interval '15 minutes' end where id=d.id;
    return json_build_object('error','எண் அல்லது PIN தவறு');
  end if;
  t:=gen_random_uuid(); update drivers set token=t,fails=0,locked_until=null where id=d.id;
  return json_build_object('token',t);
end $$;

create or replace function driver_poll(p_token uuid,p_lat float8,p_lng float8) returns json language plpgsql security definer set search_path=public as $$
declare d drivers;
begin
  select * into d from drivers where token=p_token;
  if not found then return null; end if;
  update drivers set lat=coalesce(p_lat,lat),lng=coalesce(p_lng,lng),seen=now() where id=d.id;
  return json_build_object(
    'me',json_build_object('name',d.name,'vtype',d.vtype,'body',d.body,'vno',d.vno,'approved',d.approved),
    'active',(select to_jsonb(r)-'secret'-'otp1'-'otp2'-'fails'-'driver_id' from rides r where driver_id=d.id and (status in('assigned','going') or (status='done' and done_at>now()-interval '30 minutes')) order by (status='done'), created desc limit 1),
    'open',(select coalesce(json_agg(t),'[]') from (
        select r.id,r.from_name,r.to_name,r.from_lat,r.from_lng,r.km,r.price,r.item,r.helpers,r.sched,
          (select amount from bids where ride_id=r.id and driver_id=d.id) mine
        from rides r where d.approved and r.status='open' and r.vtype=d.vtype and r.body=d.body and r.created>now()-interval '30 minutes' order by r.created desc limit 10) t),
    'stats',(select json_build_object('trips',count(*),'total',coalesce(sum(amount),0)) from rides where driver_id=d.id and status='done'));
end $$;

create or replace function driver_bid(p_token uuid,p_ride uuid,p_amount int) returns void language plpgsql security definer set search_path=public as $$
declare d drivers;
begin
  select * into d from drivers where token=p_token and approved;
  if not found then raise exception 'ஒப்புதல் இல்லை'; end if;
  perform 1 from rides where id=p_ride and status='open' and vtype=d.vtype and body=d.body;
  if not found then raise exception 'இந்த ஆர்டர் இனி இல்லை'; end if;
  insert into bids(ride_id,driver_id,amount) values(p_ride,d.id,p_amount) on conflict(ride_id,driver_id) do update set amount=excluded.amount;
end $$;

create or replace function driver_otp(p_token uuid,p_ride uuid,p_otp text) returns text language plpgsql security definer set search_path=public as $$
declare r rides;
begin
  select r2.* into r from rides r2 join drivers d on d.id=r2.driver_id where d.token=p_token and d.approved and r2.id=p_ride for update of r2;
  if not found or r.status not in('assigned','going') then return 'இந்த ஆர்டர் இனி இல்லை'; end if;
  if r.fails>=8 then return 'பல தவறான முயற்சி. Admin-ஐ தொடர்பு கொள்ளுங்க'; end if;
  if p_otp is distinct from (case when r.status='assigned' then r.otp1 else r.otp2 end) then
    update rides set fails=fails+1 where id=r.id; return 'OTP தவறு';
  end if;
  if r.status='assigned' then update rides set status='going',fails=0 where id=r.id;
  else update rides set status='done',done_at=now() where id=r.id; end if;
  return 'ok';
end $$;

-- Admin: every action needs the password
create or replace function admin_do(p_pass text,p_action text,p jsonb default '{}') returns json language plpgsql security definer set search_path=public,extensions as $$
declare a admin_secret;
begin
  select * into a from admin_secret where id=1 for update;
  if not found then return json_build_object('error','Admin password இன்னும் அமைக்கவில்லை'); end if;
  if a.locked_until>now() then return json_build_object('error','பல தவறான முயற்சி. 15 நிமிடம் கழித்து வாங்க'); end if;
  if a.hash<>crypt(p_pass,a.hash) then
    update admin_secret set fails=case when fails>=4 then 0 else fails+1 end, locked_until=case when fails>=4 then now()+interval '15 minutes' end where id=1;
    return json_build_object('error','Password தவறு');
  end if;
  update admin_secret set fails=0,locked_until=null where id=1;
  if p_action='approve' then
    update drivers set approved=(p->>'ok')::boolean, token=case when (p->>'ok')::boolean then token end where id=(p->>'id')::uuid;
  elsif p_action='config' then
    update app_config set off=array(select jsonb_array_elements_text(p->'off')), pct=(p->>'pct')::int where id=1;
  elsif p_action='place' then
    insert into places(name,lat,lng) values(left(p->>'name',100),(p->>'lat')::float8,(p->>'lng')::float8);
  end if;
  return json_build_object(
    'drivers',(select coalesce(json_agg(json_build_object('id',id,'name',name,'phone',phone,'vtype',vtype,'body',body,'vno',vno,'approved',approved) order by approved,name),'[]') from drivers),
    'rides',(select coalesce(json_agg(t),'[]') from (select from_name,to_name,status,amount,price,cname,cphone from rides order by created desc limit 20) t),
    'places',(select count(*) from places));
end $$;

revoke execute on function set_admin_password(text) from public, anon, authenticated;
