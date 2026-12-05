-- Migrasi 4: teknisi, garansi part, dan split payment di transaksi servis;
-- beberapa nama teknisi per akun kasir di absen wajah.
-- Aman dijalankan ulang. Jalankan sekali di Supabase > SQL Editor sebelum memakai versi 2.7.18.

alter table public.services
  add column if not exists received_by text,   -- teknisi yang menerima device
  add column if not exists worked_by   text,   -- teknisi yang mengerjakan
  add column if not exists warranty    text,   -- lama garansi part, mis. '3 bulan'
  add column if not exists payments    jsonb;  -- split payment: [{"method":"Cash","amount":100000}, ...]

-- Satu akun kasir bisa mendaftarkan beberapa wajah, masing-masing dengan nama teknisi.
alter table public.face_enrollments
  add column if not exists name text;

-- Lepas batasan "satu wajah per akun" kalau ada (unik di user_id saja).
do $$
declare c record;
begin
  for c in
    select con.conname
    from pg_constraint con
    join pg_class t on t.oid = con.conrelid
    join pg_namespace n on n.oid = t.relnamespace
    where n.nspname = 'public' and t.relname = 'face_enrollments'
      and con.contype = 'u'
      and array_length(con.conkey, 1) = 1
      and con.conkey[1] = (select attnum from pg_attribute where attrelid = t.oid and attname = 'user_id')
  loop
    execute format('alter table public.face_enrollments drop constraint %I', c.conname);
  end loop;
end $$;

-- Cek hasil: harus muncul 5 baris.
select table_name, column_name from information_schema.columns
where table_schema = 'public'
  and ((table_name = 'services' and column_name in ('received_by','worked_by','warranty','payments'))
    or (table_name = 'face_enrollments' and column_name = 'name'))
order by 1, 2;
