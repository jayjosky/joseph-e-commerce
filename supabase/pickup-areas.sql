-- MM Happy Shop: one pickup station per area.
-- Kalobeyei has three stations (Village 1, 2, 3) and Kakuma has four (Kakuma 1-4).
-- Each one has its own on/off switch. Home delivery is available while any Kalobeyei station is on.
-- Run after home-delivery.sql. Existing orders are moved to the matching new station.

-- 1. Each row is now one station (one area).
alter table public.pickup_stations add column if not exists group_name text;
alter table public.pickup_stations add column if not exists fee numeric(10,2) not null default 0;
-- The old "areas" column is removed at the end; until then it must allow the new rows.
alter table public.pickup_stations alter column areas drop not null;

-- 2. The new stations.
insert into public.pickup_stations (id, name, group_name, fee, ready_hours, home_delivery_fee, active) values
  ('kalobeyei-1', 'Kalobeyei Village 1', 'Kalobeyei', 0,   5,  20,   true),
  ('kalobeyei-2', 'Kalobeyei Village 2', 'Kalobeyei', 0,   5,  20,   true),
  ('kalobeyei-3', 'Kalobeyei Village 3', 'Kalobeyei', 0,   5,  20,   true),
  ('kakuma-1',    'Kakuma 1',            'Kakuma',    150, 12, null, true),
  ('kakuma-2',    'Kakuma 2',            'Kakuma',    100, 12, null, true),
  ('kakuma-3',    'Kakuma 3',            'Kakuma',    100, 12, null, true),
  ('kakuma-4',    'Kakuma 4',            'Kakuma',    100, 12, null, true)
on conflict (id) do nothing;

-- 3. Move existing orders from the old group rows to the matching station.
update public.orders set station_id = 'kalobeyei-' || substring(area from '(\d)$')
  where station_id = 'kalobeyei' and area ~ 'Village \d$';
update public.orders set station_id = 'kalobeyei-1'
  where station_id = 'kalobeyei' and area is null;
update public.orders set station_id = 'kakuma-' || substring(area from '(\d)$')
  where station_id = 'kakuma' and area ~ '\d$';
update public.orders set station_id = 'kakuma-1'
  where station_id = 'kakuma' and area is null;

-- 4. Remove the old group rows.
delete from public.pickup_stations where id in ('kalobeyei', 'kakuma');
alter table public.pickup_stations drop column if exists areas;

-- 5. Place an order. Pickup orders take the station's fee; home delivery takes the
-- Kalobeyei station's home delivery fee. Ready time is in Kenya time, 08:00-16:00 working hours.
create or replace function public.place_order(order_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  item        jsonb;
  prod        public.products%rowtype;
  qty         integer;
  lines       jsonb := '[]'::jsonb;
  subtotal    numeric(10,2) := 0;
  fee         numeric(10,2) := 0;
  delivery    text := order_data->>'delivery';
  payment     text := order_data->>'payment';
  order_id    text := order_data->>'id';
  customer    jsonb := order_data->'customer';
  station     public.pickup_stations%rowtype;
  local_ready timestamp;
  ready       timestamptz := null;
begin
  if jsonb_array_length(coalesce(order_data->'items', '[]'::jsonb)) = 0 then
    raise exception 'Your cart is empty.';
  end if;
  if payment not in ('mpesa', 'transfer', 'collect') then
    raise exception 'Please choose a payment method.';
  end if;
  if payment = 'collect' and delivery <> 'station' then
    raise exception 'Pay on collection is only available with a pickup station.';
  end if;
  if delivery not in ('station', 'delivery', 'pickup') then
    raise exception 'Please choose how you want to receive your order.';
  end if;

  for item in select * from jsonb_array_elements(order_data->'items') loop
    qty := (item->>'qty')::integer;
    if qty is null or qty < 1 then
      raise exception 'Invalid quantity in your cart.';
    end if;

    -- Lock the product row so two shoppers can't buy the last piece at the same time.
    select * into prod from public.products where id = (item->>'id')::uuid for update;
    if not found or not prod.active then
      raise exception 'Sorry, % is no longer available.', coalesce(item->>'name', 'an item');
    end if;
    if prod.stock < qty then
      raise exception 'Sorry, only % left of %.', prod.stock, prod.name;
    end if;

    update public.products set stock = stock - qty where id = prod.id;

    subtotal := subtotal + prod.price * qty;
    lines := lines || jsonb_build_array(jsonb_build_object(
      'id', prod.id, 'name', prod.name, 'size', item->>'size', 'qty', qty,
      'unitPrice', prod.price, 'lineTotal', prod.price * qty));
  end loop;

  if delivery = 'station' then
    select * into station from public.pickup_stations
      where id = order_data->>'station_id' and active;
    if not found then
      raise exception 'Sorry, that pickup station is not serving right now. Please choose another.';
    end if;
    fee := station.fee;
  elsif delivery = 'delivery' then
    -- Home delivery stays on even when the Kalobeyei stations are switched off.
    select * into station from public.pickup_stations
      where id = order_data->>'station_id' and home_delivery_fee is not null;
    if not found then
      raise exception 'Sorry, home delivery is not available right now.';
    end if;
    fee := station.home_delivery_fee;
  end if;

  if delivery in ('station', 'delivery') then
    local_ready := (now() at time zone 'Africa/Nairobi') + make_interval(hours => station.ready_hours);
    if local_ready::time > time '16:00' then
      local_ready := (local_ready::date + 1) + time '08:00';
    elsif local_ready::time < time '08:00' then
      local_ready := local_ready::date + time '08:00';
    end if;
    ready := local_ready at time zone 'Africa/Nairobi';

    if delivery = 'station' then
      insert into public.sms_outbox (phone, message) values (
        customer->>'phone',
        format('MM Happy Shop: order %s received. Ready for collection at %s from %s. Bring your order ID and name.',
          order_id, station.name, to_char(local_ready, 'DD Mon HH24:MI')));
    end if;
  end if;

  insert into public.orders (id, customer, delivery, payment, items, subtotal, delivery_fee, total, status,
                             station_id, area, ready_by)
  values (
    order_id, customer, delivery, payment, lines, subtotal, fee, subtotal + fee, 'pending',
    case when delivery in ('station', 'delivery') then station.id end,
    case when delivery = 'station' then station.name end,
    ready
  );

  return jsonb_build_object('id', order_id, 'ready_by', ready);
end;
$$;

grant execute on function public.place_order(jsonb) to anon, authenticated;
