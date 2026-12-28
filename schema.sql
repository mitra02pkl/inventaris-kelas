-- INVENTARIS KELAS - SMK Mitra Industri 02
-- Jalankan sekali di Supabase > SQL Editor. Aman dijalankan ulang (data tidak dihapus).
-- Semua tabel dikunci RLS tanpa policy: data cuma bisa disentuh lewat fungsi inv_* yang ngecek sesi login.

create extension if not exists pgcrypto with schema extensions;

create table if not exists inv_users (
  id bigint generated always as identity primary key,
  username text not null unique,
  nama text not null,
  sandi text not null,
  peran text not null default 'petugas' check (peran in ('admin','petugas')),
  aktif boolean not null default true,
  gagal int not null default 0,
  kunci_sampai timestamptz
);
create table if not exists inv_sesi (
  token_hash text primary key,
  user_id bigint not null references inv_users(id) on delete cascade,
  habis timestamptz not null
);
create table if not exists inv_lantai (
  id bigint generated always as identity primary key,
  gedung text not null,
  nomor int not null check (nomor between 0 and 50),
  dihapus boolean not null default false
);
create unique index if not exists inv_lantai_unik on inv_lantai (gedung, nomor) where not dihapus;
create table if not exists inv_ruangan (
  id bigint generated always as identity primary key,
  lantai_id bigint not null references inv_lantai(id),
  nama text not null,
  urutan int not null default 0,
  dicek_pada timestamptz,
  dicek_oleh text,
  dihapus boolean not null default false
);
create unique index if not exists inv_ruangan_unik on inv_ruangan (lantai_id, lower(nama)) where not dihapus;
create table if not exists inv_barang (
  id bigint generated always as identity primary key,
  kode text not null unique,
  nama text not null,
  standar boolean not null default false,
  urutan int not null default 0
);
create unique index if not exists inv_barang_unik on inv_barang (lower(nama));
create table if not exists inv_isi (
  ruangan_id bigint not null references inv_ruangan(id),
  barang_id bigint not null references inv_barang(id),
  baik int not null default 0 check (baik between 0 and 99999),
  ringan int not null default 0 check (ringan between 0 and 99999),
  berat int not null default 0 check (berat between 0 and 99999),
  catatan text not null default '',
  diubah_pada timestamptz not null default now(),
  diubah_oleh text,
  primary key (ruangan_id, barang_id)
);
create table if not exists inv_log (
  id bigint generated always as identity primary key,
  waktu timestamptz not null default now(),
  oleh text not null,
  ruangan_id bigint,
  barang_id bigint,
  teks text not null
);
create index if not exists inv_log_waktu on inv_log (id desc);

do $$ declare t text; begin
  foreach t in array array['inv_users','inv_sesi','inv_lantai','inv_ruangan','inv_barang','inv_isi','inv_log'] loop
    execute format('alter table %I enable row level security', t);
    execute format('revoke all on %I from anon, authenticated', t);
  end loop;
end $$;

-- ========== fungsi internal ==========
create or replace function inv__hash(t text) returns text language sql immutable
set search_path = public, extensions as $$ select encode(digest(t,'sha256'),'hex') $$;

create or replace function inv__siapa(p_token text) returns inv_users
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users;
begin
  select x.* into u from inv_sesi s join inv_users x on x.id = s.user_id
   where s.token_hash = inv__hash(coalesce(p_token,'')) and s.habis > now() and x.aktif;
  if u.id is null then raise exception 'SESI_HABIS'; end if;
  return u;
end $$;

create or replace function inv__admin(p_token text) returns inv_users
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users;
begin
  u := inv__siapa(p_token);
  if u.peran <> 'admin' then raise exception 'Cuma admin yang bisa melakukan ini.'; end if;
  return u;
end $$;

create or replace function inv__sesi_baru(p_user bigint) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare t text := encode(gen_random_bytes(32),'hex');
begin
  delete from inv_sesi where habis < now();
  insert into inv_sesi values (inv__hash(t), p_user, now() + interval '90 days');
  return t;
end $$;

create or replace function inv__cek_sandi(p text) returns void language plpgsql as $$
begin
  if length(coalesce(p,'')) < 6 then raise exception 'Sandi minimal 6 karakter.'; end if;
  if octet_length(p) > 72 then raise exception 'Sandi kepanjangan, maksimal 72 karakter.'; end if;
end $$;

create or replace function inv__cek_nama(p text, p_maks int) returns text language plpgsql as $$
declare n text := regexp_replace(trim(coalesce(p,'')), '\s+', ' ', 'g');
begin
  if n = '' then raise exception 'Nama masih kosong.'; end if;
  if length(n) > p_maks then raise exception 'Nama kepanjangan, maksimal % karakter.', p_maks; end if;
  return n;
end $$;

-- ========== login ==========
create or replace function inv_status() returns json
language sql security definer set search_path = public as $$
  select json_build_object('siap', exists(select 1 from inv_users)) $$;

create or replace function inv_setup(p_username text, p_nama text, p_sandi text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare v bigint;
begin
  perform pg_advisory_xact_lock(720201);
  if exists(select 1 from inv_users) then raise exception 'Admin sudah dibuat. Silakan login.'; end if;
  perform inv__cek_sandi(p_sandi);
  insert into inv_users(username,nama,sandi,peran)
  values (lower(inv__cek_nama(p_username,40)), inv__cek_nama(p_nama,60), crypt(p_sandi, gen_salt('bf',10)), 'admin') returning id into v;
  return json_build_object('token', inv__sesi_baru(v));
end $$;

-- gagal login dibalikin sebagai data (bukan exception) supaya hitungan gagalnya tetap tersimpan
create or replace function inv_login(p_username text, p_sandi text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users;
begin
  select * into u from inv_users where username = lower(trim(p_username)) and aktif for update;
  if u.id is null then
    perform crypt(coalesce(p_sandi,''), gen_salt('bf',10));
    return json_build_object('error','Username atau sandi salah.');
  end if;
  if u.kunci_sampai > now() then
    return json_build_object('error','Kebanyakan salah sandi. Coba lagi 5 menit lagi.');
  end if;
  if u.sandi = crypt(coalesce(p_sandi,''), u.sandi) then
    update inv_users set gagal = 0, kunci_sampai = null where id = u.id;
    return json_build_object('token', inv__sesi_baru(u.id));
  end if;
  update inv_users set gagal = case when u.gagal >= 4 then 0 else u.gagal + 1 end,
    kunci_sampai = case when u.gagal >= 4 then now() + interval '5 minutes' end where id = u.id;
  return json_build_object('error','Username atau sandi salah.');
end $$;

create or replace function inv_keluar(p_token text) returns void
language sql security definer set search_path = public, extensions as $$
  delete from inv_sesi where token_hash = inv__hash(p_token) $$;

create or replace function inv_ganti_sandi(p_token text, p_lama text, p_baru text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token);
begin
  if u.sandi <> crypt(coalesce(p_lama,''), u.sandi) then raise exception 'Sandi lama salah.'; end if;
  perform inv__cek_sandi(p_baru);
  update inv_users set sandi = crypt(p_baru, gen_salt('bf',10)) where id = u.id;
  delete from inv_sesi where user_id = u.id and token_hash <> inv__hash(p_token);
end $$;

-- ========== baca ==========
create or replace function inv_data(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token);
begin
  return json_build_object(
    'saya', json_build_object('id',u.id,'username',u.username,'nama',u.nama,'peran',u.peran),
    'lantai', (select coalesce(json_agg(json_build_object('id',id,'gedung',gedung,'nomor',nomor) order by gedung,nomor),'[]') from inv_lantai where not dihapus),
    'ruangan', (select coalesce(json_agg(json_build_object('id',r.id,'lantai',r.lantai_id,'nama',r.nama,'dicek_pada',r.dicek_pada,'dicek_oleh',r.dicek_oleh) order by r.urutan,r.id),'[]')
                from inv_ruangan r join inv_lantai l on l.id=r.lantai_id where not r.dihapus and not l.dihapus),
    'barang', (select coalesce(json_agg(json_build_object('id',id,'kode',kode,'nama',nama,'standar',standar) order by urutan,id),'[]') from inv_barang),
    'isi', (select coalesce(json_agg(json_build_object('r',i.ruangan_id,'b',i.barang_id,'baik',i.baik,'ringan',i.ringan,'berat',i.berat,'catatan',i.catatan)),'[]')
            from inv_isi i join inv_ruangan r on r.id=i.ruangan_id join inv_lantai l on l.id=r.lantai_id where not r.dihapus and not l.dihapus));
end $$;

create or replace function inv_riwayat(p_token text, p_ruangan bigint default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform inv__siapa(p_token);
  return (select coalesce(json_agg(x),'[]') from (
    select g.waktu, g.oleh, g.teks, r.nama as ruangan from inv_log g left join inv_ruangan r on r.id=g.ruangan_id
    where p_ruangan is null or g.ruangan_id = p_ruangan order by g.id desc limit 100) x);
end $$;

-- ========== isi ruangan ==========
create or replace function inv_simpan(p_token text, p_ruangan bigint, p_barang bigint, p_baik int, p_ringan int, p_berat int, p_catatan text default '') returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token); l inv_isi; n text; k text; g inv_log;
begin
  if not exists(select 1 from inv_ruangan r join inv_lantai t on t.id=r.lantai_id where r.id=p_ruangan and not r.dihapus and not t.dihapus) then
    raise exception 'Ruangan ini sudah dihapus.'; end if;
  select nama into n from inv_barang where id=p_barang;
  if n is null then raise exception 'Barang ini sudah dihapus.'; end if;
  if least(p_baik,p_ringan,p_berat) < 0 or greatest(p_baik,p_ringan,p_berat) > 99999 then raise exception 'Jumlah tidak valid.'; end if;
  select * into l from inv_isi where ruangan_id=p_ruangan and barang_id=p_barang for update;
  if l.barang_id is not null and (l.baik,l.ringan,l.berat,l.catatan) = (p_baik,p_ringan,p_berat,left(coalesce(p_catatan,''),300)) then return; end if;
  insert into inv_isi values (p_ruangan,p_barang,p_baik,p_ringan,p_berat,left(coalesce(p_catatan,''),300),now(),u.nama)
  on conflict (ruangan_id,barang_id) do update set baik=excluded.baik, ringan=excluded.ringan, berat=excluded.berat,
    catatan=excluded.catatan, diubah_pada=now(), diubah_oleh=excluded.diubah_oleh;
  k := n || ': ' || (p_baik+p_ringan+p_berat) ||
    case when p_ringan>0 then ', rusak ringan '||p_ringan else '' end ||
    case when p_berat>0 then ', rusak berat '||p_berat else '' end;
  -- ketukan +/- beruntun digabung jadi satu baris riwayat
  select * into g from inv_log where ruangan_id=p_ruangan order by id desc limit 1;
  if g.barang_id = p_barang and g.oleh = u.nama and g.waktu > now() - interval '5 minutes' and g.teks like n || ':%' then
    update inv_log set teks = k, waktu = now() where id = g.id;
  else
    insert into inv_log(oleh,ruangan_id,barang_id,teks) values (u.nama,p_ruangan,p_barang,k);
  end if;
end $$;

create or replace function inv_buang(p_token text, p_ruangan bigint, p_barang bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token);
begin
  delete from inv_isi where ruangan_id=p_ruangan and barang_id=p_barang;
  if found then
    insert into inv_log(oleh,ruangan_id,barang_id,teks) select u.nama,p_ruangan,p_barang,nama||' dikeluarkan dari daftar' from inv_barang where id=p_barang;
  end if;
end $$;

-- p_dari null = daftar standar kelas (jumlah 0). Barang yang sudah ada tidak ditimpa.
create or replace function inv_isi_cepat(p_token text, p_ruangan bigint, p_dari bigint default null) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token); n int; s text;
begin
  if not exists(select 1 from inv_ruangan where id=p_ruangan and not dihapus) then raise exception 'Ruangan ini sudah dihapus.'; end if;
  if p_dari is null then
    insert into inv_isi(ruangan_id,barang_id,diubah_oleh) select p_ruangan,id,u.nama from inv_barang where standar on conflict do nothing;
    get diagnostics n = row_count; s := 'daftar standar kelas';
  else
    insert into inv_isi(ruangan_id,barang_id,baik,diubah_oleh)
      select p_ruangan,barang_id,baik+ringan+berat,u.nama from inv_isi where ruangan_id=p_dari on conflict do nothing;
    get diagnostics n = row_count; select nama into s from inv_ruangan where id=p_dari;
  end if;
  insert into inv_log(oleh,ruangan_id,teks) values (u.nama,p_ruangan,n||' barang diisi dari '||s);
  return n;
end $$;

create or replace function inv_cek(p_token text, p_ruangan bigint, p_sudah boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token);
begin
  update inv_ruangan set dicek_pada = case when p_sudah then now() end, dicek_oleh = case when p_sudah then u.nama end where id=p_ruangan;
  insert into inv_log(oleh,ruangan_id,teks) values (u.nama,p_ruangan,case when p_sudah then 'Ruangan selesai dicek' else 'Tanda selesai dicek dibatalkan' end);
end $$;

-- ========== barang ==========
create or replace function inv_barang_simpan(p_token text, p_id bigint, p_nama text, p_kode text, p_standar boolean) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__siapa(p_token); n text := inv__cek_nama(p_nama,80); k text := upper(trim(coalesce(p_kode,''))); v bigint;
begin
  if p_id is not null and u.peran <> 'admin' then raise exception 'Cuma admin yang bisa mengubah data barang.'; end if;
  if exists(select 1 from inv_barang where lower(nama)=lower(n) and id is distinct from p_id) then raise exception 'Barang "%" sudah ada di daftar.', n; end if;
  perform pg_advisory_xact_lock(720202);
  if k = '' then
    select 'BRG-'||lpad((coalesce(max(substring(kode from '^BRG-(\d{1,8})$')::int),0)+1)::text,3,'0') into k from inv_barang;
  end if;
  if length(k) > 30 then raise exception 'Kode kepanjangan, maksimal 30 karakter.'; end if;
  if exists(select 1 from inv_barang where kode=k and id is distinct from p_id) then raise exception 'Kode % sudah dipakai barang lain.', k; end if;
  if p_id is null then
    insert into inv_barang(kode,nama,standar,urutan) values (k,n,coalesce(p_standar,false),(select coalesce(max(urutan),0)+1 from inv_barang)) returning id into v;
    insert into inv_log(oleh,barang_id,teks) values (u.nama,v,'Barang baru: '||n);
  else
    update inv_barang set kode=k,nama=n,standar=coalesce(p_standar,false) where id=p_id returning id into v;
  end if;
  return v;
end $$;

create or replace function inv_barang_hapus(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token); j int; n text;
begin
  select count(*) into j from inv_isi i join inv_ruangan r on r.id=i.ruangan_id join inv_lantai l on l.id=r.lantai_id
   where i.barang_id=p_id and not r.dihapus and not l.dihapus;
  if j > 0 then raise exception 'Masih dipakai di % ruangan. Keluarkan dulu dari ruangannya.', j; end if;
  delete from inv_isi where barang_id=p_id;
  delete from inv_barang where id=p_id returning nama into n;
  insert into inv_log(oleh,teks) values (u.nama,'Barang dihapus: '||n);
end $$;

-- ========== lantai & ruangan (admin) ==========
create or replace function inv_lantai_tambah(p_token text, p_gedung text, p_nomor int, p_ruangan text[]) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token); g text := upper(inv__cek_nama(p_gedung,20)); v bigint; r text; i int := 0;
begin
  if p_nomor is null then raise exception 'Nomor lantai masih kosong.'; end if;
  if exists(select 1 from inv_lantai where gedung=g and nomor=p_nomor and not dihapus) then raise exception 'Gedung % lantai % sudah ada.', g, p_nomor; end if;
  insert into inv_lantai(gedung,nomor) values (g,p_nomor) returning id into v;
  foreach r in array coalesce(p_ruangan,'{}') loop
    i := i+1; insert into inv_ruangan(lantai_id,nama,urutan) values (v,inv__cek_nama(r,40),i);
  end loop;
  insert into inv_log(oleh,teks) values (u.nama,'Lantai baru: Gedung '||g||' lantai '||p_nomor);
  return v;
end $$;

create or replace function inv_lantai_hapus(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token);
begin
  update inv_lantai set dihapus=true where id=p_id and not dihapus;
  if found then insert into inv_log(oleh,teks) select u.nama,'Lantai dihapus: Gedung '||gedung||' lantai '||nomor from inv_lantai where id=p_id; end if;
end $$;

create or replace function inv_ruangan_simpan(p_token text, p_id bigint, p_lantai bigint, p_nama text) returns bigint
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token); n text := inv__cek_nama(p_nama,40); v bigint; f bigint := p_lantai;
begin
  if p_id is not null then select lantai_id into f from inv_ruangan where id=p_id; end if;
  if not exists(select 1 from inv_lantai where id=f and not dihapus) then raise exception 'Lantai ini sudah dihapus.'; end if;
  if exists(select 1 from inv_ruangan where lantai_id=f and lower(nama)=lower(n) and not dihapus and id is distinct from p_id) then
    raise exception 'Ruangan "%" sudah ada di lantai ini.', n; end if;
  if p_id is null then
    insert into inv_ruangan(lantai_id,nama,urutan) values (f,n,(select coalesce(max(urutan),0)+1 from inv_ruangan where lantai_id=f)) returning id into v;
    insert into inv_log(oleh,ruangan_id,teks) values (u.nama,v,'Ruangan baru: '||n);
  else
    update inv_ruangan set nama=n where id=p_id returning id into v;
    insert into inv_log(oleh,ruangan_id,teks) values (u.nama,v,'Nama ruangan diganti jadi '||n);
  end if;
  return v;
end $$;

create or replace function inv_ruangan_hapus(p_token text, p_id bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token);
begin
  update inv_ruangan set dihapus=true where id=p_id and not dihapus;
  if found then insert into inv_log(oleh,ruangan_id,teks) select u.nama,id,'Ruangan dihapus: '||nama from inv_ruangan where id=p_id; end if;
end $$;

-- ========== akun (admin) ==========
create or replace function inv_akun(p_token text) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  perform inv__admin(p_token);
  return (select json_agg(json_build_object('id',id,'username',username,'nama',nama,'peran',peran,'aktif',aktif) order by id) from inv_users);
end $$;

create or replace function inv_akun_simpan(p_token text, p_id bigint, p_username text, p_nama text, p_sandi text, p_peran text, p_aktif boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare u inv_users := inv__admin(p_token); n text := inv__cek_nama(p_nama,60); us text := lower(inv__cek_nama(p_username,40));
begin
  if p_peran not in ('admin','petugas') then raise exception 'Peran tidak dikenal.'; end if;
  if exists(select 1 from inv_users where username=us and id is distinct from p_id) then raise exception 'Username "%" sudah dipakai.', us; end if;
  if p_id is null then
    perform inv__cek_sandi(p_sandi);
    insert into inv_users(username,nama,sandi,peran) values (us,n,crypt(p_sandi,gen_salt('bf',10)),p_peran);
  else
    if p_id = u.id and (p_peran <> 'admin' or not p_aktif) then raise exception 'Akun sendiri tidak bisa diturunkan atau dimatikan.'; end if;
    update inv_users set username=us,nama=n,peran=p_peran,aktif=p_aktif where id=p_id;
    if coalesce(p_sandi,'') <> '' then
      perform inv__cek_sandi(p_sandi);
      update inv_users set sandi=crypt(p_sandi,gen_salt('bf',10)),gagal=0,kunci_sampai=null where id=p_id;
      if p_id <> u.id then delete from inv_sesi where user_id=p_id; end if;
    end if;
    if not p_aktif then delete from inv_sesi where user_id=p_id; end if;
  end if;
end $$;

-- ========== hak akses fungsi ==========
do $$ declare f record; begin
  for f in select oid::regprocedure as sig, proname from pg_proc where pronamespace='public'::regnamespace and proname like 'inv\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'inv\_\_%' then execute format('grant execute on function %s to anon', f.sig); end if;
  end loop;
end $$;

-- ========== data awal ==========
insert into inv_barang(kode,nama,standar,urutan)
select 'BRG-'||lpad(o::text,3,'0'), n, true, o from unnest(array[
 'Meja Guru','Kursi Guru','Meja Siswa','Kursi Siswa','Garuda','Foto Presiden','Foto Wakil Presiden','Papan Tulis Besar','Papan Tulis Kecil',
 'Akrilik','CCTV','AC','Remote AC','Televisi','Remote Televisi','Jam Dinding','Lampu','Sapu','Pel Lantai','Pengki','Wiper','Kanebo',
 'Semprotan Pembersih Kaca','Ember','Roll Kabel']) with ordinality x(n,o)
where not exists(select 1 from inv_barang);

do $$ declare f record; v bigint; begin
  if exists(select 1 from inv_lantai) then return; end if;
  for f in select * from (values ('A',1),('A',2),('A',3),('B',2),('B',3)) x(g,n) loop
    insert into inv_lantai(gedung,nomor) values (f.g,f.n) returning id into v;
    insert into inv_ruangan(lantai_id,nama,urutan)
      select v, f.g||f.n||'.'||r, o from unnest(array['T1','B1','T2','B2','T3','B3']) with ordinality y(r,o);
  end loop;
end $$;

notify pgrst, 'reload schema';
