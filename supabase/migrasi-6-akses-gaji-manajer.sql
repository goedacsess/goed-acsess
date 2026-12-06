-- Migrasi 6: Manajemen Goed bisa dibuka owner dan manajer yang dicentang owner.
-- Kasir tidak pernah bisa. Aman dijalankan ulang. Jalankan setelah migrasi 5.

alter table public.app_users
  add column if not exists akses_gaji boolean not null default false;

create or replace function public.saya_boleh_gaji()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.app_users
    where auth_id = auth.uid()
      and (role = 'owner' or (role = 'manajer' and akses_gaji))
  );
$$;

drop policy if exists "owner baca"  on public.payroll;
drop policy if exists "owner tulis" on public.payroll;
drop policy if exists "owner ubah"  on public.payroll;
drop policy if exists "owner hapus" on public.payroll;
drop policy if exists "akses gaji baca"  on public.payroll;
drop policy if exists "akses gaji tulis" on public.payroll;
drop policy if exists "akses gaji ubah"  on public.payroll;
drop policy if exists "akses gaji hapus" on public.payroll;
create policy "akses gaji baca"  on public.payroll for select to authenticated using (public.saya_boleh_gaji());
create policy "akses gaji tulis" on public.payroll for insert to authenticated with check (public.saya_boleh_gaji());
create policy "akses gaji ubah"  on public.payroll for update to authenticated using (public.saya_boleh_gaji()) with check (public.saya_boleh_gaji());
create policy "akses gaji hapus" on public.payroll for delete to authenticated using (public.saya_boleh_gaji());

-- Cek hasil: harus muncul 4 baris kebijakan "akses gaji ...".
select polname from pg_policy where polrelid = 'public.payroll'::regclass order by 1;
