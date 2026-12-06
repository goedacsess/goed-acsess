-- Migrasi 5: halaman Manajemen Goed (pembagian gaji per bulan).
-- Aman dijalankan ulang. Jalankan sekali di Supabase > SQL Editor sebelum memakai versi 2.9.0.

create table if not exists public.payroll (
  month      text primary key,              -- 'YYYY-MM'
  data       jsonb not null default '{}',   -- {profit, beban:[{nama,jumlah}], orang:[{nama,tipe,nilai}]}
  updated_at timestamptz not null default now()
);

alter table public.payroll enable row level security;

-- Data gaji hanya untuk owner: baca dan tulis.
drop policy if exists "owner baca"  on public.payroll;
drop policy if exists "owner tulis" on public.payroll;
drop policy if exists "owner ubah"  on public.payroll;
drop policy if exists "owner hapus" on public.payroll;
create policy "owner baca"  on public.payroll for select to authenticated using (public.saya_owner());
create policy "owner tulis" on public.payroll for insert to authenticated with check (public.saya_owner());
create policy "owner ubah"  on public.payroll for update to authenticated using (public.saya_owner()) with check (public.saya_owner());
create policy "owner hapus" on public.payroll for delete to authenticated using (public.saya_owner());

-- Cek hasil: harus muncul 1 baris dengan rowsecurity = true.
select tablename, rowsecurity from pg_tables where schemaname = 'public' and tablename = 'payroll';
