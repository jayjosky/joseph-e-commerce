-- MM Happy Shop: online payment with Paystack.
-- Run in the Supabase SQL Editor after the earlier SQL files.
--
-- How it works:
--   1. The customer places an order with "Pay online". Stock is reserved and the order waits as "unpaid".
--   2. The customer pays in the Paystack window (card or M-Pesa).
--   3. The paystack-verify function checks the payment with Paystack, then calls mark_order_paid().
--   4. Orders not paid within 30 minutes are cancelled and their stock is returned by cancel_stale_orders().

-- 1. Payment status on each order.
alter table public.orders add column if not exists payment_status text not null default 'unpaid';
alter table public.orders add column if not exists paid_at timestamptz;

-- 2. Place an order. Paystack orders wait for payment; their SMS is sent once they are paid.
drop function if exists public.place_order(jsonb);
create function public.place_order(order_data jsonb)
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
  if payment not in ('mpesa', 'transfer', 'collect', 'paystack') then
    raise exception 'Please choose a payment method.';
  end if;
  if payment = 'collect' and delivery <> 'station' then
    raise exception 'Pay on collection is only available with a pickup station.';
  end if;
  if payment = 'paystack' and coalesce(customer->>'email', '') = '' then
    raise exception 'Please enter your email address to pay online.';
  end if;
  if delivery not in ('station', 'delivery', 'pickup') then
    raise exception 'Please choose how you want to receive your order.';
  end if;

  for item in select * from jsonb_array_elements(order_data->'items') loop
    qty := (item->>'qty')::integer;
    if qty is null or qty < 1 then
      raise exception 'Invalid quantity in your cart.';
    end if;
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

    -- Pay-now orders: the SMS is queued when the payment is confirmed (see mark_order_paid).
    if delivery = 'station' and payment <> 'paystack' then
      insert into public.sms_outbox (phone, message) values (
        customer->>'phone',
        format('MM Happy Shop: order %s received. Ready for collection at %s from %s. Bring your order ID and name.',
          order_id, station.name, to_char(local_ready, 'DD Mon HH24:MI')));
    end if;
  end if;

  insert into public.orders (id, customer, delivery, payment, items, subtotal, delivery_fee, total, status,
                             payment_status, station_id, area, ready_by)
  values (
    order_id, customer, delivery, payment, lines, subtotal, fee, subtotal + fee,
    case when payment = 'paystack' then 'awaiting_payment' else 'pending' end,
    'unpaid',
    case when delivery in ('station', 'delivery') then station.id end,
    case when delivery = 'station' then station.name end,
    ready
  );

  return jsonb_build_object('id', order_id, 'ready_by', ready);
end;
$$;

grant execute on function public.place_order(jsonb) to anon, authenticated;

-- 3. Called by paystack-verify after Paystack confirms the payment. Only the service role can run it.
create or replace function public.mark_order_paid(p_order text, p_amount numeric)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  o       public.orders%rowtype;
  station public.pickup_stations%rowtype;
begin
  select * into o from public.orders where id = p_order for update;
  if not found then
    raise exception 'Order not found.';
  end if;
  if o.payment_status = 'paid' then
    return 'already paid';
  end if;
  if o.payment <> 'paystack' then
    raise exception 'This order is not an online payment.';
  end if;
  if round(o.total, 2) <> round(p_amount, 2) then
    raise exception 'Amount paid (%) does not match the order total (%).', p_amount, o.total;
  end if;

  update public.orders
    set payment_status = 'paid', paid_at = now(), status = 'pending'
    where id = p_order;

  if o.delivery = 'station' then
    select * into station from public.pickup_stations where id = o.station_id;
    insert into public.sms_outbox (phone, message) values (
      o.customer->>'phone',
      format('MM Happy Shop: order %s received and paid. Ready for collection at %s from %s. Bring your order ID and name.',
        o.id, station.name, to_char(o.ready_by at time zone 'Africa/Nairobi', 'DD Mon HH24:MI')));
  end if;

  return 'paid';
end;
$$;

-- Only the paystack-verify function (service role) may mark orders as paid.
revoke execute on function public.mark_order_paid(text, numeric) from anon, authenticated;

-- 4. Cancel online-payment orders that were not paid within 30 minutes, and return their stock.
create or replace function public.cancel_stale_orders()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  o       public.orders%rowtype;
  item    jsonb;
  count   integer := 0;
begin
  for o in
    select * from public.orders
    where payment = 'paystack' and payment_status = 'unpaid'
      and created_at < now() - interval '30 minutes'
    for update
  loop
    for item in select * from jsonb_array_elements(o.items) loop
      update public.products set stock = stock + (item->>'qty')::integer
        where id = (item->>'id')::uuid;
    end loop;
    update public.orders set status = 'cancelled', payment_status = 'expired' where id = o.id;
    count := count + 1;
  end loop;
  return count;
end;
$$;

-- Runs every 5 minutes.
create extension if not exists pg_cron;
select cron.schedule('cancel-stale-orders', '*/5 * * * *', $$select public.cancel_stale_orders();$$);
