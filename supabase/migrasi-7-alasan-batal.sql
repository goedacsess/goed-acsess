-- Migrasi 7: alasan pembatalan transaksi servis (status Batal). Aman dijalankan ulang.

alter table public.services
  add column if not exists cancel_reason text;

-- Cek hasil: harus muncul 1 baris cancel_reason.
select column_name from information_schema.columns
where table_schema = 'public' and table_name = 'services' and column_name = 'cancel_reason';
