-- Migrasi 8: kolom catatan (servis, Stok Masuk) dan garansi jasa servis. Aman dijalankan ulang.
-- Garansi per sparepart disimpan di kolom parts (JSON), tidak perlu kolom baru.
-- (Pengeluaran sudah punya kolom description yang dipakai sebagai catatan.)

alter table public.services  add column if not exists note text;
alter table public.purchases add column if not exists note text;
alter table public.services  add column if not exists warranty_jasa text;

-- Cek hasil: harus muncul 3 baris.
select table_name, column_name from information_schema.columns
where table_schema = 'public' and table_name in ('services','purchases') and column_name in ('note','warranty_jasa');
