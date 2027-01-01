create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  full_name text not null check (char_length(full_name) between 1 and 120),
  phone text not null unique check (char_length(phone) between 1 and 32),
  default_address text not null check (char_length(default_address) between 1 and 300),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.customers(id),
  delivery_address text not null check (char_length(delivery_address) between 1 and 300),
  notes text not null default '' check (char_length(notes) <= 1000),
  total_egp numeric(12, 2) not null check (total_egp >= 0),
  status text not null default 'new',
  created_at timestamptz not null default now()
);

create table if not exists public.order_items (
  id bigint generated always as identity primary key,
  order_id uuid not null references public.orders(id) on delete cascade,
  product_name text not null check (char_length(product_name) between 1 and 160),
  quantity integer not null check (quantity between 1 and 99),
  unit_price_egp numeric(12, 2) not null check (unit_price_egp >= 0),
  image_url text not null default '' check (char_length(image_url) <= 2048)
);

create index if not exists orders_customer_created_idx
  on public.orders (customer_id, created_at desc);
create index if not exists order_items_order_idx
  on public.order_items (order_id);

alter table public.customers enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;

revoke all on public.customers, public.orders, public.order_items from anon, authenticated;

create or replace function public.submit_customer_order(p_customer jsonb, p_items jsonb)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_customer_id uuid;
  v_order_id uuid;
  v_total numeric(12, 2) := 0;
  v_item jsonb;
  v_name text;
  v_quantity integer;
  v_price numeric(12, 2);
  v_image text;
begin
  if jsonb_typeof(p_customer) <> 'object'
     or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) < 1
     or jsonb_array_length(p_items) > 50 then
    raise exception 'Invalid order data';
  end if;

  if length(trim(coalesce(p_customer->>'name', ''))) not between 1 and 120
     or length(trim(coalesce(p_customer->>'phone', ''))) not between 1 and 32
     or length(regexp_replace(coalesce(p_customer->>'phone', ''), '\D', '', 'g')) < 7
     or length(trim(coalesce(p_customer->>'address', ''))) not between 1 and 300
     or length(coalesce(p_customer->>'notes', '')) > 1000 then
    raise exception 'Invalid customer data';
  end if;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_name := trim(coalesce(v_item->>'name', ''));
    v_quantity := (v_item->>'quantity')::integer;
    v_price := (v_item->>'price')::numeric;
    v_image := coalesce(v_item->>'image', '');
    if length(v_name) not between 1 and 160
       or v_quantity not between 1 and 99
       or v_price < 0 or v_price > 1000000
       or length(v_image) > 2048 then
      raise exception 'Invalid order item';
    end if;
    v_total := v_total + (v_price * v_quantity);
  end loop;

  insert into public.customers (full_name, phone, default_address)
  values (
    trim(p_customer->>'name'),
    trim(p_customer->>'phone'),
    trim(p_customer->>'address')
  )
  on conflict (phone) do update set
    full_name = excluded.full_name,
    default_address = excluded.default_address,
    updated_at = now()
  returning id into v_customer_id;

  insert into public.orders (customer_id, delivery_address, notes, total_egp)
  values (
    v_customer_id,
    trim(p_customer->>'address'),
    coalesce(p_customer->>'notes', ''),
    v_total
  )
  returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    insert into public.order_items (order_id, product_name, quantity, unit_price_egp, image_url)
    values (
      v_order_id,
      trim(v_item->>'name'),
      (v_item->>'quantity')::integer,
      (v_item->>'price')::numeric,
      coalesce(v_item->>'image', '')
    );
  end loop;

  return v_order_id;
end;
$$;

revoke all on function public.submit_customer_order(jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.submit_customer_order(jsonb, jsonb) to service_role;
