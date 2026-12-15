-- =====================================================================
-- MIGRASI 9: modal dan profit dikunci di server
--
-- Sebelum ini modal ikut terkirim ke perangkat kasir dan hanya disembunyikan
-- di layar. Setelah migrasi ini modal pindah ke tabel public.modal yang hanya
-- bisa dibaca owner, dan manajer yang dicentang Lihat Harga Modal atau Lihat
-- Profit. Kasir tidak pernah. Di tabel stock, services, dan purchases kolom
-- modalnya NULL, artinya "tidak diberitahukan".
--
--   - kasir tetap bisa mengisi modal; mark up dihitung di server
--   - modal sparepart di transaksi servis diisi server
--   - pembelian yang BELUM lunas tetap memperlihatkan harga beli, karena
--     dipakai halaman Utang Piutang; begitu lunas ikut terkunci
--
-- SEBELUM MENJALANKAN
--   1. Semua perangkat (laptop dan HP) sudah memakai desktop 2.9.8 /
--      Android 6.4.14 / iOS 2.8 atau lebih baru. Versi lama membaca modal 0,
--      jadi profit di akun owner terlihat terlalu besar.
--   2. Cadangkan database.
--   3. Tutup aplikasi di semua perangkat (ribuan baris berubah sekaligus).
--
-- CARA: Supabase > SQL Editor > New query > tempel seluruh isi file > Run.
-- Aman dijalankan ulang. Kalau gagal di tengah, tidak ada yang berubah.
-- Blok KEMBALIKAN ada di bagian paling bawah.
-- =====================================================================
begin;

lock table public.stock, public.services, public.purchases, public.kasir_perms in share row exclusive mode;

create table if not exists public.modal (
  tabel     text not null,   -- 'stock', 'services', 'purchases', atau 'setelan'
  id        text not null,
  branch_id text,
  data      jsonb not null default '{}',
  primary key (tabel, id)
);

-- Owner, atau manajer yang dicentang. Kunci `manajer` belum ada = manajer masih ikut izin lama.
create or replace function public.boleh_modal()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.app_users u
    where u.auth_id = auth.uid()
      and (u.role = 'owner' or (u.role = 'manajer' and exists (
        select 1 from public.kasir_perms k,
          lateral (select coalesce(to_jsonb(k.perms)->'manajer', to_jsonb(k.perms)) as p) x
        where k.id = 1 and (x.p->>'lihat_modal' = 'true' or x.p->>'lihat_profit' = 'true')
      )))
  );
$$;
revoke all on function public.boleh_modal() from anon, public;
grant execute on function public.boleh_modal() to authenticated;

-- Hanya dibaca. Yang menulis hanya fungsi pemicu di bawah.
alter table public.modal enable row level security;
revoke all on public.modal from anon, authenticated, public;
grant select on public.modal to authenticated;
drop policy if exists "yang berizin baca" on public.modal;
create policy "yang berizin baca" on public.modal for select to authenticated
  using ((select public.boleh_modal()) and (branch_id is null or public.boleh_cabang(branch_id)));

drop trigger if exists kunci_modal on public.stock;
drop trigger if exists kunci_modal on public.services;
drop trigger if exists kunci_modal on public.purchases;
drop trigger if exists kunci_modal on public.kasir_perms;
drop trigger if exists hapus_modal on public.stock;
drop trigger if exists hapus_modal on public.services;
drop trigger if exists hapus_modal on public.purchases;

alter table public.stock     alter column cost drop not null;
alter table public.services  alter column part_cost drop not null, alter column cogs drop not null;
alter table public.purchases alter column cost drop not null, alter column total drop not null, alter column paid_amount drop not null;

-- ---------------------------------------------------------------------
-- 1. Pindahkan data yang sudah ada
-- ---------------------------------------------------------------------
create or replace function public.modal_parts(p jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(coalesce(e->'partCost', '0'::jsonb) order by i), '[]'::jsonb)
  from jsonb_array_elements(case when jsonb_typeof(p) = 'array' then p else '[]'::jsonb end) with ordinality t(e, i);
$$;
create or replace function public.parts_tanpa_modal(p jsonb) returns jsonb language sql immutable as $$
  select case when jsonb_typeof(p) = 'array' then
    (select coalesce(jsonb_agg(case when jsonb_typeof(e) = 'object' then e - 'partCost' else e end order by i), '[]'::jsonb)
     from jsonb_array_elements(p) with ordinality t(e, i))
  else p end;
$$;

insert into public.modal (tabel, id, branch_id, data)
  select 'stock', id, branch_id, jsonb_build_object('cost', coalesce(cost, 0)) from public.stock
on conflict do nothing;
insert into public.modal (tabel, id, branch_id, data)
  select 'services', id, branch_id, jsonb_build_object('cogs', coalesce(cogs, 0), 'part_cost', coalesce(part_cost, 0), 'parts', public.modal_parts(to_jsonb(parts)))
  from public.services
on conflict do nothing;
insert into public.modal (tabel, id, branch_id, data)
  select 'purchases', id, branch_id, jsonb_build_object('cost', coalesce(cost, 0), 'total', coalesce(total, 0), 'paid_amount', coalesce(paid_amount, total, 0))
  from public.purchases
on conflict do nothing;
insert into public.modal (tabel, id, data)
  select 'setelan', 'markup', jsonb_build_object('persen', to_jsonb(perms)->'markup')
  from public.kasir_perms where id = 1 and jsonb_typeof(to_jsonb(perms)->'markup') = 'number'
on conflict do nothing;

update public.stock set cost = null where cost is not null;
update public.services set cogs = null, part_cost = null, parts = public.parts_tanpa_modal(to_jsonb(parts))
  where cogs is not null or part_cost is not null;
update public.purchases set cost = null, total = null, paid_amount = null
  where cost is not null and (paid_amount is null or paid_amount >= total);
update public.kasir_perms set perms = to_jsonb(perms) - 'markup' where to_jsonb(perms) ? 'markup';

-- ---------------------------------------------------------------------
-- 2. Pemicu: setiap modal yang ditulis dipindahkan ke tabel modal.
--    auth.uid() kosong = dijalankan dari SQL Editor, dianggap berizin.
-- ---------------------------------------------------------------------
create or replace function public.simpan_modal(p_tabel text, p_id text, p_branch text, p_data jsonb)
returns void language sql security definer set search_path = public as $$
  insert into public.modal as m (tabel, id, branch_id, data) values (p_tabel, p_id, p_branch, p_data)
  on conflict (tabel, id) do update set branch_id = excluded.branch_id, data = excluded.data
  where m.branch_id is distinct from excluded.branch_id or m.data is distinct from excluded.data;
$$;
create or replace function public.modal_angka(p_tabel text, p_id text, p_kunci text)
returns numeric language sql stable security definer set search_path = public as $$
  select (data->>p_kunci)::numeric from public.modal where tabel = p_tabel and id = p_id;
$$;
-- Fungsi di atas membaca dan menulis modal tanpa memeriksa izin: hanya untuk pemicu.
revoke all on function public.simpan_modal(text, text, text, jsonb) from anon, authenticated, public;
revoke all on function public.modal_angka(text, text, text) from anon, authenticated, public;

create or replace function public.kunci_modal_stock()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_izin boolean := auth.uid() is null or public.boleh_modal(); v_lama numeric; v numeric;
begin
  if tg_op = 'INSERT' then
    -- ID yang sudah ada (upsert yang dilewati) tidak boleh menimpa modal barang itu.
    if exists (select 1 from public.stock where id = new.id) then new.cost := null; return new; end if;
    if new.cost is null then
      -- Transfer stok oleh orang yang tidak tahu modalnya: salin dari barang yang sama.
      select (m.data->>'cost')::numeric into v from public.stock s
        join public.modal m on m.tabel = 'stock' and m.id = s.id
        where ((coalesce(new.sku, '') <> '' and s.sku = new.sku) or lower(trim(s.name)) = lower(trim(new.name)))
          and (auth.uid() is null or public.boleh_cabang(s.branch_id))  -- jangan menyalin dari cabang yang bukan haknya
        order by (coalesce(new.sku, '') <> '' and s.sku = new.sku) desc nulls last limit 1;
    end if;
  else
    v_lama := public.modal_angka('stock', old.id, 'cost');
    -- 0 dari versi lama berarti "tidak tahu", bukan mengosongkan modal.
    if coalesce(new.cost, 0) = 0 then v := v_lama; end if;
  end if;
  if v is null then
    v := greatest(coalesce(new.cost, 0), 0);
    if not v_izin then v := round(v * (100 + coalesce(public.modal_angka('setelan', 'markup', 'persen'), 0)) / 100); end if;
  end if;
  perform public.simpan_modal('stock', new.id, new.branch_id, jsonb_build_object('cost', v));
  new.cost := null;
  return new;
end $$;

create or replace function public.kunci_modal_services()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_izin boolean := auth.uid() is null or public.boleh_modal();
  v_lama jsonb := '{}'; v_parts jsonb := to_jsonb(new.parts); v_asal jsonb; v_biaya jsonb := '[]';
  e jsonb; i int := 0; v numeric; v_isi numeric; v_dulu numeric; v_total numeric := 0;
begin
  if tg_op = 'INSERT' then
    if exists (select 1 from public.services where id = new.id) then
      new.cogs := null; new.part_cost := null; new.parts := public.parts_tanpa_modal(v_parts); return new;
    end if;
  else
    select data into v_lama from public.modal where tabel = 'services' and id = old.id;
    v_lama := coalesce(v_lama, '{}');
    v_asal := to_jsonb(old.parts);
    if new.cogs is null and new.part_cost is null and v_parts is not distinct from v_asal then
      if new.branch_id is distinct from old.branch_id then perform public.simpan_modal('services', new.id, new.branch_id, v_lama); end if;
      return new;
    end if;
  end if;
  if jsonb_typeof(v_parts) = 'array' and jsonb_array_length(v_parts) > 0 then
    for e in select value from jsonb_array_elements(v_parts) loop
      v_isi := case when jsonb_typeof(e->'partCost') = 'number' then nullif((e->>'partCost')::numeric, 0) end;
      v_dulu := case when jsonb_typeof(v_asal) = 'array' and v_asal->i->>'partId' is not distinct from e->>'partId' and v_asal->i->>'partName' is not distinct from e->>'partName'
                     then (v_lama->'parts'->>i)::numeric end;
      select (data->>'cost')::numeric into v from public.modal where tabel = 'stock' and id = e->>'partId' and branch_id = new.branch_id;
      v := case when v_izin then coalesce(v_isi, v_dulu, v, 0) else coalesce(v_dulu, v, v_isi, 0) end;
      v_biaya := v_biaya || to_jsonb(v);
      v_total := v_total + v * case when jsonb_typeof(e->'qty') = 'number' then greatest(round((e->>'qty')::numeric), 1) else 1 end;
      i := i + 1;
    end loop;
  else
    v_dulu := (v_lama->>'cogs')::numeric;
    v_total := case when v_izin then coalesce(new.cogs, v_dulu, 0) else coalesce(v_dulu, new.cogs, 0) end;
  end if;
  perform public.simpan_modal('services', new.id, new.branch_id, jsonb_build_object('cogs', v_total, 'part_cost', v_total, 'parts', v_biaya));
  new.cogs := null; new.part_cost := null; new.parts := public.parts_tanpa_modal(v_parts);
  return new;
end $$;

create or replace function public.kunci_modal_purchases()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_izin boolean := auth.uid() is null or public.boleh_modal(); v_lama jsonb; v_cost numeric; v_total numeric; v_bayar numeric;
begin
  if tg_op = 'INSERT' then
    if exists (select 1 from public.purchases where id = new.id) then
      new.cost := null; new.total := null; new.paid_amount := null; return new;
    end if;
    v_cost := case when v_izin then new.cost else nullif(new.cost, 0) end;
    if v_cost is null then
      -- Modal dikosongkan: harga beli terakhir barang itu. Selalu dianggap lunas, supaya
      -- angkanya tidak bisa dipancing keluar lewat Utang Piutang.
      select (m.data->>'cost')::numeric into v_cost from public.purchases p
        join public.modal m on m.tabel = 'purchases' and m.id = p.id
        where p.item_id = new.item_id and p.branch_id = new.branch_id
        order by p.purchase_date desc, p.created_at desc limit 1;
      v_cost := coalesce(v_cost, (select (data->>'cost')::numeric from public.modal where tabel = 'stock' and id = new.item_id and branch_id = new.branch_id), 0);
      v_total := v_cost * coalesce(new.qty, 0); v_bayar := v_total;
    else
      v_total := case when v_izin then coalesce(new.total, v_cost * coalesce(new.qty, 0)) else v_cost * coalesce(new.qty, 0) end;
      v_bayar := least(coalesce(new.paid_amount, v_total), v_total);
    end if;
  else
    select data into v_lama from public.modal where tabel = 'purchases' and id = old.id;
    v_cost := (v_lama->>'cost')::numeric; v_total := (v_lama->>'total')::numeric; v_bayar := (v_lama->>'paid_amount')::numeric;
    if v_izin then
      v_cost := coalesce(new.cost, v_cost, 0); v_total := coalesce(new.total, v_total, 0); v_bayar := coalesce(new.paid_amount, v_bayar, v_total);
    elsif old.total is not null then
      v_bayar := least(greatest(coalesce(new.paid_amount, v_bayar), 0), v_total);
    end if;  -- tanpa izin, pembelian yang sudah lunas tidak bisa dibuka lagi jadi utang
  end if;
  perform public.simpan_modal('purchases', new.id, new.branch_id, jsonb_build_object('cost', v_cost, 'total', v_total, 'paid_amount', v_bayar));
  if v_bayar >= v_total then new.cost := null; new.total := null; new.paid_amount := null;
  else new.cost := v_cost; new.total := v_total; new.paid_amount := v_bayar; end if;
  return new;
end $$;

-- Persen mark up juga rahasia: dipindahkan keluar dari kasir_perms yang dibaca semua orang.
create or replace function public.kunci_markup()
returns trigger language plpgsql security definer set search_path = public as $$
declare v jsonb := to_jsonb(new.perms);
begin
  if v ? 'markup' then
    if (auth.uid() is null or public.saya_owner()) and jsonb_typeof(v->'markup') = 'number' then
      perform public.simpan_modal('setelan', 'markup', null, jsonb_build_object('persen', least(greatest((v->>'markup')::numeric, 0), 500)));
    end if;
    new.perms := v - 'markup';
  end if;
  return new;
end $$;

create or replace function public.hapus_modal()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.modal where tabel = tg_table_name and id = old.id;
  return null;
end $$;

create trigger kunci_modal before insert or update of cost, branch_id on public.stock for each row execute function public.kunci_modal_stock();
create trigger kunci_modal before insert or update on public.services    for each row execute function public.kunci_modal_services();
create trigger kunci_modal before insert or update on public.purchases   for each row execute function public.kunci_modal_purchases();
create trigger kunci_modal before insert or update on public.kasir_perms for each row execute function public.kunci_markup();
create trigger hapus_modal after delete on public.stock     for each row execute function public.hapus_modal();
create trigger hapus_modal after delete on public.services  for each row execute function public.hapus_modal();
create trigger hapus_modal after delete on public.purchases for each row execute function public.hapus_modal();

-- Perubahan modal ikut terkirim langsung, hanya ke yang berizin (Realtime memeriksa RLS).
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime' and not puballtables)
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'modal') then
    alter publication supabase_realtime add table public.modal;
  end if;
end $$;

commit;
notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------
-- 3. Periksa hasilnya: kolom "masih_terbuka" harus 0 di ketiga baris.
--    total_modal = nilai stok, total HPP, dan total pembelian (semua cabang).
-- ---------------------------------------------------------------------
select 'stock' as tabel, count(*) as baris, count(s.cost) as masih_terbuka, sum(s.qty * (m.data->>'cost')::numeric) as total_modal
  from public.stock s left join public.modal m on m.tabel = 'stock' and m.id = s.id
union all
select 'services', count(*), count(*) filter (where s.cogs is not null or s.part_cost is not null or to_jsonb(s.parts)::text like '%partCost%'), sum((m.data->>'cogs')::numeric)
  from public.services s left join public.modal m on m.tabel = 'services' and m.id = s.id
union all
select 'purchases', count(*), count(*) filter (where p.total is not null and p.paid_amount >= p.total), sum((m.data->>'total')::numeric)
  from public.purchases p left join public.modal m on m.tabel = 'purchases' and m.id = p.id;

-- ---------------------------------------------------------------------
-- KEMBALIKAN (hanya kalau ada masalah): modal dikembalikan ke tabel semula
-- dan terlihat lagi oleh perangkat kasir. Hapus tanda "-- " lalu jalankan.
--
-- begin;
-- drop trigger if exists kunci_modal on public.stock;
-- drop trigger if exists kunci_modal on public.services;
-- drop trigger if exists kunci_modal on public.purchases;
-- drop trigger if exists kunci_modal on public.kasir_perms;
-- drop trigger if exists hapus_modal on public.stock;
-- drop trigger if exists hapus_modal on public.services;
-- drop trigger if exists hapus_modal on public.purchases;
-- update public.stock s set cost = (m.data->>'cost')::numeric from public.modal m where m.tabel = 'stock' and m.id = s.id;
-- update public.purchases p set cost = (m.data->>'cost')::numeric, total = (m.data->>'total')::numeric, paid_amount = (m.data->>'paid_amount')::numeric from public.modal m where m.tabel = 'purchases' and m.id = p.id;
-- update public.services s set cogs = (m.data->>'cogs')::numeric, part_cost = (m.data->>'part_cost')::numeric,
--   parts = case when jsonb_typeof(to_jsonb(s.parts)) = 'array' then (select coalesce(jsonb_agg(e || jsonb_build_object('partCost', coalesce(m.data->'parts'->(i::int - 1), '0'::jsonb)) order by i), '[]'::jsonb) from jsonb_array_elements(to_jsonb(s.parts)) with ordinality t(e, i)) else to_jsonb(s.parts) end
--   from public.modal m where m.tabel = 'services' and m.id = s.id;
-- update public.kasir_perms k set perms = to_jsonb(k.perms) || jsonb_build_object('markup', m.data->'persen') from public.modal m where k.id = 1 and m.tabel = 'setelan' and m.id = 'markup';
-- drop table public.modal;
-- commit;
-- notify pgrst, 'reload schema';
-- ---------------------------------------------------------------------
