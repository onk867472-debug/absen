-- ASN DIGITAL PRO - Multi-OPD (Kabupaten Lombok Tengah) - v2
-- Aman dijalankan ulang di Supabase > SQL Editor

create table if not exists opd(
  id bigserial primary key,
  nama text not null unique,
  kecamatan text,
  jenis text default 'OPD',
  aktif boolean default true
);

create table if not exists profiles(
  id uuid primary key references auth.users on delete cascade,
  nip text, nama text, jabatan text,
  opd_id bigint references opd(id),
  role text not null default 'pegawai' check (role in ('pegawai','admin_opd','super_admin'))
);

create table if not exists lokasi_kantor(
  id bigserial primary key,
  opd_id bigint not null references opd(id) on delete cascade,
  nama text not null, lat double precision not null, lng double precision not null,
  radius_m int not null default 100
);

create table if not exists jam_kerja(
  opd_id bigint primary key references opd(id) on delete cascade,
  masuk time not null default '07:30',
  pulang time not null default '15:30',
  toleransi_menit int not null default 15,
  hari_kerja int[] not null default '{1,2,3,4,5}'   -- 1=Senin ... 7=Minggu
);

create table if not exists absensi(
  id bigserial primary key,
  user_id uuid not null references profiles(id) on delete cascade,
  opd_id bigint references opd(id),
  tanggal date not null default ((now() at time zone 'Asia/Makassar')::date),
  jam_datang timestamptz, jam_pulang timestamptz,
  lat_datang double precision, lng_datang double precision,
  lat_pulang double precision, lng_pulang double precision,
  status text default 'Hadir',
  unique(user_id, tanggal)
);
alter table absensi alter column tanggal set default ((now() at time zone 'Asia/Makassar')::date);

-- profil otomatis saat daftar
create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into profiles(id,nip,nama) values(new.id,new.raw_user_meta_data->>'nip',new.raw_user_meta_data->>'nama')
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- isi profil untuk akun yang sudah terlanjur dibuat sebelum trigger ada
insert into profiles(id,nip,nama)
select id, raw_user_meta_data->>'nip', raw_user_meta_data->>'nama' from auth.users
on conflict (id) do nothing;

create or replace function my_role() returns text language sql stable security definer set search_path=public as $$ select role from profiles where id=auth.uid() $$;
create or replace function my_opd() returns bigint language sql stable security definer set search_path=public as $$ select opd_id from profiles where id=auth.uid() $$;

alter table opd enable row level security;
alter table profiles enable row level security;
alter table lokasi_kantor enable row level security;
alter table jam_kerja enable row level security;
alter table absensi enable row level security;

drop policy if exists opd_r on opd;  drop policy if exists opd_w on opd;
create policy opd_r on opd for select to authenticated using (true);
create policy opd_w on opd for all to authenticated using (my_role()='super_admin') with check (my_role()='super_admin');

drop policy if exists prof_r on profiles; drop policy if exists prof_w on profiles;
create policy prof_r on profiles for select to authenticated using (
  id=auth.uid() or my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()));
create policy prof_w on profiles for update to authenticated using (my_role()='super_admin') with check (my_role()='super_admin');

drop policy if exists lok_r on lokasi_kantor; drop policy if exists lok_w on lokasi_kantor;
create policy lok_r on lokasi_kantor for select to authenticated using (my_role()='super_admin' or opd_id=my_opd());
create policy lok_w on lokasi_kantor for all to authenticated
  using (my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()))
  with check (my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()));

drop policy if exists jam_r on jam_kerja; drop policy if exists jam_w on jam_kerja;
create policy jam_r on jam_kerja for select to authenticated using (my_role()='super_admin' or opd_id=my_opd());
create policy jam_w on jam_kerja for all to authenticated
  using (my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()))
  with check (my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()));

-- Absensi: hanya BACA langsung. Menulis wajib lewat fungsi absen() agar jam, tanggal, dan lokasi dicek server.
drop policy if exists abs_r on absensi; drop policy if exists abs_i on absensi; drop policy if exists abs_u on absensi;
create policy abs_r on absensi for select to authenticated using (
  user_id=auth.uid() or my_role()='super_admin' or (my_role()='admin_opd' and opd_id=my_opd()));

create or replace function absen(jenis text, p_lat double precision, p_lng double precision)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
  uid uuid := auth.uid();
  oid bigint;
  jk jam_kerja;
  near record;
  a absensi;
  wita timestamp;
  tgl date;
  batas time;
  st text;
begin
  if uid is null then raise exception 'Sesi habis. Silakan masuk lagi.'; end if;
  if jenis not in ('datang','pulang') then raise exception 'Jenis absen tidak dikenal.'; end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Koordinat lokasi tidak valid.'; end if;

  select opd_id into oid from profiles where id=uid;
  if oid is null then raise exception 'Akun belum ditempatkan di OPD. Hubungi admin.'; end if;

  wita := now() at time zone 'Asia/Makassar';
  tgl := wita::date;

  select * into jk from jam_kerja where opd_id=oid;
  if not found then
    jk.masuk := '07:30'; jk.pulang := '15:30'; jk.toleransi_menit := 15; jk.hari_kerja := '{1,2,3,4,5}';
  end if;
  if not (extract(isodow from tgl)::int = any(jk.hari_kerja)) then
    raise exception 'Hari ini bukan hari kerja OPD Anda.'; end if;

  select k.nama, k.radius_m,
         2*6371000*asin(least(1, sqrt(power(sin(radians(p_lat-k.lat)/2),2)
           + cos(radians(k.lat))*cos(radians(p_lat))*power(sin(radians(p_lng-k.lng)/2),2)))) as d
    into near
    from lokasi_kantor k where k.opd_id=oid order by d limit 1;
  if not found then raise exception 'Lokasi kantor OPD belum diatur oleh admin.'; end if;
  if near.d > near.radius_m then
    raise exception 'Di luar area kantor. Jarak ke % : % m (batas % m).', near.nama, round(near.d), near.radius_m;
  end if;

  select * into a from absensi where user_id=uid and tanggal=tgl;

  if jenis='datang' then
    if found then raise exception 'Anda sudah absen datang hari ini.'; end if;
    batas := jk.masuk + make_interval(mins => jk.toleransi_menit);
    st := case when wita::time > batas then 'Terlambat' else 'Hadir' end;
    insert into absensi(user_id,opd_id,tanggal,jam_datang,lat_datang,lng_datang,status)
    values(uid,oid,tgl,now(),p_lat,p_lng,st);
  else
    if not found or a.jam_datang is null then raise exception 'Anda belum absen datang hari ini.'; end if;
    if a.jam_pulang is not null then raise exception 'Anda sudah absen pulang hari ini.'; end if;
    update absensi set jam_pulang=now(), lat_pulang=p_lat, lng_pulang=p_lng where id=a.id;
    st := a.status;
  end if;
  return jsonb_build_object('status',st);
end $$;

revoke all on function absen(text,double precision,double precision) from public, anon;
grant execute on function absen(text,double precision,double precision) to authenticated;

insert into opd(nama,jenis) values ('Dinas Pendidikan dan Kebudayaan','OPD'),('Dinas Kesehatan','OPD'),('BKPSDM','OPD') on conflict do nothing;

-- JADIKAN AKUN PERTAMA SEBAGAI SUPER ADMIN (setelah daftar di aplikasi):
-- update profiles set role='super_admin' where id=(select id from auth.users where email='EMAIL_ANDA');
