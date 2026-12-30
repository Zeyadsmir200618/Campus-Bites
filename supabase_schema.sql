-- FILE OVERVIEW: supabase_schema.sql
-- This script builds the whole online database of Campus Bites. It is run once in the Supabase SQL
-- Editor and can be run again later to update the database.
--
-- WHAT IT CREATES:
-- 1. Nine tables: profiles, vendors, menu_items, orders, order_items, reviews, notifications,
--    rental_spaces and space_assignments.
-- 2. Helper functions that find out who is calling and what they may do.
-- 3. Functions the app calls with rpc(), such as place_order and set_order_status.
-- 4. Triggers: code that the database runs by itself when a row changes.
-- 5. Row Level Security: rules that decide which rows each user can read or change.
-- 6. A storage bucket for photos, sample data and the two staff accounts.
--
-- HOW THE TABLES ARE RELATED:
-- - One profile (user) has many orders, reviews, notifications and space assignments.
-- - One vendor (restaurant) has one owner and many menu items, orders and reviews.
-- - One order has many order items.
-- - One rental space has many space assignments, and each assignment connects one user to one
--   space.
--
-- WORDS USED BELOW:
-- - primary key: the column that identifies each row. No two rows can have the same value.
-- - foreign key (references): a column that points to a row in another table.
-- - constraint: a rule that the data must follow, otherwise saving fails.
-- - uuid: a long random ID. timestamptz: a date and time with time zone.
-- - security definer: the function runs with the rights of its creator, so it can do more than the
--   caller. It therefore checks the permissions itself.
--
-- HOW IT CONNECTS TO THE APP:
-- services/supabase_service.dart and services/auth_service.dart send all requests to these tables
-- and functions. The files in lib/models have one class for most tables.

-- ============================================================
-- CAMPUS BITES - SUPABASE POSTGRESQL SCHEMA
-- Paste this whole file into Supabase -> SQL Editor -> Run.
-- Safe to run more than once: it also updates an older Campus Bites
-- database and keeps its data.
-- BEFORE running: Authentication -> Third-Party Auth -> Add Firebase,
-- with the Firebase project ID foodsystem-20ad3 (see README, step 3).
-- All prices are in Egyptian Pounds (EGP).
-- ============================================================

-- Adds the function uuid_generate_v4(), which creates the random IDs below.
create extension if not exists "uuid-ossp";

-- 1. PROFILES (id = Firebase Auth UID)
-- One row for each user. "if not exists" skips this step when the table is already there. App
-- model: AppUser.
create table if not exists public.profiles (
  -- Primary key. It is the Firebase user ID, which links the login to the profile.
  id text primary key,
  -- "not null" means the value is required.
  email text not null,
  -- Name shown in the app.
  full_name text not null,
  -- What the user may do. New rows become 'student' (a customer) by default.
  role text not null default 'student'
    -- "check" allows only these three values.
    check (role in ('student', 'restaurant', 'admin')),
  -- Student ID number, optional.
  campus_id text,
  -- Web address of the profile photo in the storage.
  avatar_url text default '',
  -- Set automatically when the row is created.
  created_at timestamptz default now()
);

-- Upgrade path for databases created with an older version of this script
-- "add column if not exists" adds the column only to older databases that do not have it.
alter table public.profiles add column if not exists avatar_url text default '';
-- Remove the old rule and add the current one, so an older database gets the same three roles.
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role in ('student', 'restaurant', 'admin'));

-- A blocked user can sign in but cannot use the app.
-- Switched on and off by set_user_blocked further down.
alter table public.profiles add column if not exists is_blocked boolean not null default false;

-- 2. VENDORS (Cafeteria, Restaurant, Coffee Shop, Food Truck)
-- One row for each restaurant. App model: Vendor.
create table if not exists public.vendors (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign key to the user who runs the restaurant. If that profile is deleted, the column becomes
  -- empty and the restaurant stays.
  owner_id text references public.profiles(id) on delete set null,
  -- Name shown to customers.
  name text not null,
  -- Type of place. The same four names are in AppConfig.vendorCategories.
  category text not null
    check (category in ('Cafeteria', 'Restaurant', 'Coffee Shop', 'Food Truck')),
  -- Short text about the place.
  description text default '',
  -- Where to find it on campus.
  location text not null,
  -- Web address of the cover photo.
  image_url text default '',
  -- Average number of stars. numeric(2,1) means two digits with one after the point, such as 4.5.
  rating numeric(2,1) default 0,
  -- Number of reviews. A trigger further down updates both columns.
  review_count integer default 0,
  -- Average preparation time in minutes.
  prep_time_mins integer default 15,
  -- False while the restaurant accepts no orders.
  is_open boolean default true,
  created_at timestamptz default now()
);
-- For older databases that do not have the column yet.
alter table public.vendors add column if not exists review_count integer default 0;
-- owner_id = the Restaurant Admin. Without one, customers do not see the restaurant.
-- A removed place is hidden, so its old orders and reviews are kept.
alter table public.vendors add column if not exists is_removed boolean not null default false;

-- 3. MENU ITEMS (price in EGP)
-- One row for each dish. App model: MenuItem.
create table if not exists public.menu_items (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign key to the restaurant. "on delete cascade" deletes the dishes together with their
  -- restaurant.
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  -- Name and optional description of the dish.
  name text not null,
  description text default '',
  -- Price with two decimals. It cannot be negative.
  price numeric(10,2) not null check (price >= 0),
  -- Section of the menu, for example Drinks.
  category text default 'Main',
  -- Web address of the photo.
  image_url text default '',
  -- False = customers see the dish as sold out.
  is_available boolean default true,
  created_at timestamptz default now()
);
-- A hidden dish is off the menu for now. (Not available = shown as sold out.)
alter table public.menu_items add column if not exists is_hidden boolean not null default false;

-- 4. ORDERS (amounts in EGP)
-- One row for each order. App model: OrderModel.
create table if not exists public.orders (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign key to the customer who ordered.
  student_id text not null references public.profiles(id) on delete cascade,
  -- Copy of the customer name, so staff can see it without reading the profile.
  student_name text default '',
  -- Foreign key to the restaurant that prepares the order.
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  -- Copy of the restaurant name.
  vendor_name text not null,
  -- Price of the dishes, the service fee and the sum of both.
  subtotal numeric(10,2) not null default 0,
  service_fee numeric(10,2) not null default 0,
  total_amount numeric(10,2) not null,
  -- Note for the kitchen.
  notes text default '',
  -- Current step of the order. The allowed values are set below.
  status text not null default 'Pending',
  -- Payment method and payment state. Payments are only simulated.
  payment_method text not null default 'Cash on Pickup',
  payment_status text not null default 'Paid (Simulated)',
  -- The code the customer shows at the counter.
  pickup_code text not null,
  created_at timestamptz default now()
);
-- The next lines add columns that older databases do not have.
alter table public.orders add column if not exists student_name text default '';
alter table public.orders add column if not exists subtotal numeric(10,2) not null default 0;
alter table public.orders add column if not exists service_fee numeric(10,2) not null default 0;
alter table public.orders add column if not exists notes text default '';
-- Replace the old rule with the current list of allowed statuses. The app uses exactly the same
-- names.
alter table public.orders drop constraint if exists orders_status_check;
alter table public.orders add constraint orders_status_check check (
  status in ('Pending', 'Preparing', 'Ready for Pickup', 'Out for Delivery', 'Completed', 'Cancelled'));

-- 5. ORDER ITEMS
-- One row for each dish inside an order. App model: OrderItemModel.
create table if not exists public.order_items (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign key to the order. The items are deleted together with their order.
  order_id uuid not null references public.orders(id) on delete cascade,
  -- Foreign key to the dish. If the dish is deleted later, the column becomes empty but the order
  -- line stays.
  menu_item_id uuid references public.menu_items(id) on delete set null,
  -- Name and price are copies from the moment of ordering, so old orders never change.
  item_name text not null,
  -- At least one portion.
  quantity integer not null check (quantity > 0),
  -- Price of one portion.
  unit_price numeric(10,2) not null
);
-- True when the restaurant cancelled only this dish.
alter table public.order_items add column if not exists is_cancelled boolean not null default false;

-- 6. REVIEWS (one review per student per vendor; resubmitting updates it)
-- Stars and comments of customers. App model: ReviewModel.
create table if not exists public.reviews (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign keys: which restaurant was rated, and by whom.
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  student_id text not null references public.profiles(id) on delete cascade,
  -- Name shown with the review. A trigger fills it with the real name.
  student_name text not null,
  -- From 1 to 5 stars.
  rating integer not null check (rating between 1 and 5),
  -- Optional text.
  comment text default '',
  created_at timestamptz default now(),
  -- A customer can have only one review for each restaurant. submitReview in the app uses this rule
  -- to replace the old one.
  unique (vendor_id, student_id)
);

-- 7. NOTIFICATIONS
-- Messages for the Alerts tab. App model: NotificationModel.
create table if not exists public.notifications (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign key to the user who receives the message.
  user_id text not null references public.profiles(id) on delete cascade,
  -- Headline and text of the message.
  title text not null,
  body text not null,
  -- Becomes true when the user taps it.
  is_read boolean default false,
  created_at timestamptz default now()
);

-- 8. RENTAL SPACES (places inside the university that can be rented)
-- Places that can be rented. App model: RentalSpace.
create table if not exists public.rental_spaces (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Name, place on campus and optional description.
  name text not null,
  location text not null,
  description text not null default '',
  -- How many people can rent here at the same time.
  total_units integer not null default 1 check (total_units between 0 and 1000),
  -- Rent for one month in EGP. 0 means it was not set.
  monthly_rent numeric(10,2) not null default 0 check (monthly_rent >= 0),
  -- False while the space is not offered for rent.
  is_active boolean not null default true,
  created_at timestamptz default now()
);

-- 9. WHO RENTS WHICH SPACE (each person uses one unit)
-- Connects users and spaces. One user can rent several spaces, and one space can have several
-- users.
create table if not exists public.space_assignments (
  -- Primary key, a random ID created by the database.
  id uuid primary key default uuid_generate_v4(),
  -- Foreign keys: which space, and who uses it. The row disappears when either of them is deleted.
  space_id uuid not null references public.rental_spaces(id) on delete cascade,
  user_id text not null references public.profiles(id) on delete cascade,
  created_at timestamptz default now(),
  -- The same person cannot be assigned twice to the same space.
  unique (space_id, user_id)
);

-- An index works like the index of a book: the database finds matching rows without reading the
-- whole table. These columns are searched often, for example "all orders of this customer".
create index if not exists idx_order_items_order on public.order_items(order_id);
create index if not exists idx_vendors_owner on public.vendors(owner_id);
create index if not exists idx_menu_items_vendor on public.menu_items(vendor_id);
create index if not exists idx_orders_student on public.orders(student_id);
create index if not exists idx_orders_vendor on public.orders(vendor_id);
create index if not exists idx_notifications_user on public.notifications(user_id);

-- ============================================================
-- AUTO-UPDATE VENDOR RATING WHEN REVIEWS CHANGE
-- ============================================================
-- A trigger function. The trigger below runs it after a review was added, changed or deleted.
create or replace function public.refresh_vendor_rating()
-- "returns trigger" marks it as a trigger function. plpgsql is PostgreSQL's own programming
-- language. The empty search_path means every table name must be written in full, which prevents
-- tricks with fake tables.
returns trigger language plpgsql security definer set search_path = '' as $$
-- Variables of the function.
declare
  -- "new" is the row after the change and "old" the row before it. A deleted review has no new row,
  -- so the old one is used.
  v_id uuid := coalesce(new.vendor_id, old.vendor_id);
begin
  -- Calculate the average and the number of reviews again and store them in the restaurant.
  update public.vendors v set
    -- avg() is the average, round(..., 1) keeps one decimal, and coalesce gives 0 when there are no
    -- reviews.
    rating = coalesce((select round(avg(rating)::numeric, 1) from public.reviews where vendor_id = v_id), 0),
    review_count = (select count(*) from public.reviews where vendor_id = v_id)
  where v.id = v_id;
  -- The result of an "after" trigger is ignored, so nothing is returned.
  return null;
end;
$$;

-- Remove an old version first, so the script can be run again.
drop trigger if exists trg_refresh_vendor_rating on public.reviews;
create trigger trg_refresh_vendor_rating
-- Runs once for each changed review, after the change was saved.
after insert or update or delete on public.reviews
for each row execute function public.refresh_vendor_rating();

-- ============================================================
-- WHO IS CALLING?
-- Login is handled by Firebase. The app sends the Firebase token with every
-- request and Supabase verifies it (Authentication -> Third-Party Auth).
-- These helpers read the verified token. They live in a private schema, so
-- the API cannot reach them directly.
-- ============================================================
-- A schema is like a folder for tables and functions.
create schema if not exists app_private;

-- The Firebase user ID of the main Super Admin (log in with admin@123). An ID
-- cannot be chosen or copied by anybody else, unlike a name or an email.
-- Removes a function that an older version of this script created.
drop function if exists app_private.main_admin_email();
-- Returns the fixed ID of the main admin.
create or replace function app_private.main_admin_id()
returns text language sql immutable set search_path = '' as
$$ select 'campus-super-admin' $$;

-- Must be the same Firebase project as lib/firebase_options.dart.
-- Returns the ID of the user who sent the request, or null when there is no valid login.
create or replace function app_private.uid()
returns text language sql stable set search_path = '' as $$
  -- auth.jwt() is the verified login token. 'iss' says which Firebase project created it and 'sub'
  -- contains the user ID.
  select case when auth.jwt() ->> 'iss' = 'https://securetoken.google.com/foodsystem-20ad3'
              then auth.jwt() ->> 'sub' end
$$;

-- True when the user has opened the link in the verification email.
create or replace function app_private.email_verified()
returns boolean language sql stable set search_path = '' as
$$ select coalesce(auth.jwt() ->> 'email_verified', 'false') = 'true' $$;

-- Signed in, email verified and not blocked.
-- Nearly every rule below starts with this check.
create or replace function app_private.is_active()
returns boolean language sql stable security definer set search_path = '' as $$
  select app_private.email_verified() and exists (
    select 1 from public.profiles where id = app_private.uid() and not is_blocked)
$$;

-- True when the caller is active AND has the role 'admin'.
create or replace function app_private.is_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select app_private.is_active() and exists (
    select 1 from public.profiles where id = app_private.uid() and role = 'admin')
$$;

-- The Super Admin manages every restaurant, a Restaurant Admin only their own.
-- True when the caller may manage this restaurant. The prefix p_ marks a parameter.
create or replace function app_private.manages(p_vendor_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select app_private.is_super_admin() or (app_private.is_active() and exists (
    select 1 from public.vendors
    where id = p_vendor_id and owner_id = app_private.uid() and not is_removed))
$$;

-- True when the caller manages at least one restaurant. Used by the photo upload rule.
create or replace function app_private.manages_any()
returns boolean language sql stable security definer set search_path = '' as $$
  select app_private.is_super_admin() or (app_private.is_active() and exists (
    select 1 from public.vendors where owner_id = app_private.uid() and not is_removed))
$$;

-- True when customers may see this restaurant: it has an owner and was not removed.
create or replace function app_private.is_listed(p_vendor_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.vendors
    where id = p_vendor_id and owner_id is not null and not is_removed)
$$;

-- Used at the start of the Super Admin functions. It stops them with an error for everybody else.
create or replace function app_private.require_super_admin()
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not app_private.is_super_admin() then
    -- "raise exception" cancels everything the function has done. Code 42501 becomes "You don't
    -- have permission" in the app.
    raise exception 'Only the Super Admin can do this.' using errcode = '42501';
  end if;
end $$;

-- Adds a message for one user. The app shows it in the Alerts tab.
create or replace function app_private.notify_user(p_user_id text, p_title text, p_body text)
returns void language sql security definer set search_path = '' as $$
  insert into public.notifications (user_id, title, body) values (p_user_id, p_title, p_body)
$$;

-- Someone without a restaurant goes back to being a customer.
-- Sets the role after a restaurant was assigned or taken away.
create or replace function app_private.refresh_role(p_user_id text)
returns void language sql security definer set search_path = '' as $$
  update public.profiles p set role = case
    -- Runs at least one restaurant: 'restaurant', otherwise 'student'.
    when exists (select 1 from public.vendors v where v.owner_id = p.id and not v.is_removed)
    then 'restaurant' else 'student' end
  -- The Super Admin role is never changed here.
  where p.id = p_user_id and p.role <> 'admin'
$$;

-- What the app is asked to pay back when an order is cancelled.
-- Returns the payment state for a cancelled order: refunded if it was paid, otherwise not charged.
create or replace function app_private.cancelled_payment(p_status text)
returns text language sql immutable set search_path = '' as $$
  -- "like 'Paid%'" means the text starts with Paid.
  select case when p_status like 'Paid%' then 'Refunded (Simulated)'
              when p_status like 'Refunded%' then p_status else 'Not charged' end
$$;

-- ============================================================
-- ACCOUNTS AND ROLES
-- ============================================================
-- Loads the caller's profile and creates it the first time. New accounts are
-- always customers: the app has no way to send a role.
-- The app calls this after every login (fetchUserProfile in auth_service.dart).
create or replace function public.sync_profile(p_full_name text default null, p_campus_id text default null)
returns public.profiles language plpgsql security definer set search_path = '' as $$
declare
  -- Variables. The prefix v_ marks a variable.
  v_uid text := app_private.uid();
  -- admin@123 is stored in Firebase as admin@123.example (see login_email.dart).
  v_email text := regexp_replace(coalesce(auth.jwt() ->> 'email', ''), '\.example$', '');
  -- trim removes outer spaces, and nullif turns an empty text into null, so it counts as "not
  -- given".
  v_name text := nullif(trim(coalesce(p_full_name, '')), '');
  v_campus text := nullif(trim(coalesce(p_campus_id, '')), '');
  -- This variable can hold one whole row of the profiles table.
  v_profile public.profiles;
begin
  -- No valid login: stop.
  if v_uid is null then
    raise exception 'Please sign in first.' using errcode = '42501';
  end if;
  -- Create the profile. The role is always 'student', whatever the app sends.
  insert into public.profiles (id, email, full_name, campus_id, role)
  values (v_uid, v_email, coalesce(v_name, 'Campus User'), v_campus, 'student')
  -- The profile already exists: change only the values that were given.
  on conflict (id) do update set
    full_name = coalesce(v_name, public.profiles.full_name),
    campus_id = coalesce(v_campus, public.profiles.campus_id);
  -- Only the fixed main account always gets the admin role.
  if v_uid = app_private.main_admin_id() then
    update public.profiles set role = 'admin' where id = v_uid and role <> 'admin';
  end if;
  -- Read the finished row and send it to the app.
  select * into v_profile from public.profiles where id = v_uid;
  return v_profile;
end $$;

-- Gives a user the Super Admin role or takes it away (Users tab).
create or replace function public.set_super_admin(p_user_id text, p_is_admin boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- "perform" runs a function whose result is not needed. It fails if the caller is not a Super
  -- Admin.
  perform app_private.require_super_admin();
  -- Two protections, so that the app never ends up without an admin.
  if p_user_id = app_private.uid() then
    raise exception 'You cannot change your own role.';
  end if;
  if p_user_id = app_private.main_admin_id() then
    raise exception 'The main admin cannot be changed.';
  end if;
  -- Give the role, but not to a blocked user.
  if p_is_admin then
    update public.profiles set role = 'admin' where id = p_user_id and not is_blocked;
    -- "found" is false when the update changed no row.
    if not found then raise exception 'Unblock this user first.'; end if;
  else
    -- Take the role away. If the person runs a restaurant, refresh_role makes them a Restaurant
    -- Admin again.
    update public.profiles set role = 'student' where id = p_user_id;
    perform app_private.refresh_role(p_user_id);
  end if;
end $$;

-- Blocks or unblocks a user (Users tab).
create or replace function public.set_user_blocked(p_user_id text, p_blocked boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform app_private.require_super_admin();
  -- The caller and the main admin cannot be blocked.
  if p_user_id = app_private.uid() then
    raise exception 'You cannot block yourself.';
  end if;
  if p_user_id = app_private.main_admin_id() then
    raise exception 'The main admin cannot be blocked.';
  end if;
  -- From now on is_active() is false for this user, so nearly every request is refused.
  update public.profiles set is_blocked = p_blocked where id = p_user_id;
end $$;

-- Gives a restaurant to a user, or removes its admin when p_user_id is null.
-- Used by the Admins and Users tabs.
create or replace function public.assign_restaurant(p_vendor_id uuid, p_user_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  -- Holds the row of the restaurant.
  v_vendor public.vendors;
begin
  perform app_private.require_super_admin();
  -- "for update" locks the row until the function ends, so two admins cannot change it at the same
  -- moment.
  select * into v_vendor from public.vendors where id = p_vendor_id and not is_removed for update;
  if v_vendor.id is null then raise exception 'This restaurant no longer exists.'; end if;
  -- Nothing changes, so stop here. "is not distinct from" also compares empty values correctly.
  if v_vendor.owner_id is not distinct from p_user_id then return; end if;
  -- The new admin must exist and must not be blocked.
  if p_user_id is not null and not exists (
      select 1 from public.profiles where id = p_user_id and not is_blocked) then
    raise exception 'This user does not exist or is blocked.';
  end if;

  -- Save the new owner.
  update public.vendors set owner_id = p_user_id where id = p_vendor_id;
  -- Update the role of the previous admin and inform them.
  if v_vendor.owner_id is not null then
    perform app_private.refresh_role(v_vendor.owner_id);
    perform app_private.notify_user(v_vendor.owner_id,
      'You no longer manage ' || v_vendor.name, 'The Super Admin changed who runs this restaurant.');
  end if;
  -- Update the role of the new admin and inform them.
  if p_user_id is not null then
    perform app_private.refresh_role(p_user_id);
    perform app_private.notify_user(p_user_id,
      'You now manage ' || v_vendor.name, 'Open the Dashboard tab to manage its menu and orders.');
  end if;
end $$;

-- Saves the profile of a Restaurant Admin account the Super Admin just created
-- in Firebase, and gives it the restaurant. The new person sets their own
-- password from an email; nobody else ever sees it.
-- Called by the app right after it created the Firebase account of a new Restaurant Admin.
create or replace function public.add_restaurant_admin(
  p_user_id text, p_email text, p_full_name text, p_vendor_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform app_private.require_super_admin();
  -- Create the profile with the normal role. It is not changed if it already exists.
  insert into public.profiles (id, email, full_name, role)
  values (p_user_id, trim(p_email), trim(p_full_name), 'student')
  on conflict (id) do nothing;
  -- Give the restaurant to the new person. This also sets the role.
  perform public.assign_restaurant(p_vendor_id, p_user_id);
end $$;

-- Hides a restaurant but keeps its old orders and reviews.
-- Used by "Delete restaurant" in the Restaurants tab.
create or replace function public.remove_restaurant(p_vendor_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_owner text;
begin
  perform app_private.require_super_admin();
  -- Remember the owner and lock the row.
  select owner_id into v_owner from public.vendors where id = p_vendor_id for update;
  -- A restaurant with open orders cannot be removed.
  if exists (select 1 from public.orders
             where vendor_id = p_vendor_id and status not in ('Completed', 'Cancelled')) then
    raise exception 'This restaurant still has active orders. Finish or cancel them first.';
  end if;
  -- Only mark it as removed. The row stays in the table.
  update public.vendors set is_removed = true, is_open = false, owner_id = null where id = p_vendor_id;
  -- The former owner may lose the Restaurant Admin role.
  if v_owner is not null then perform app_private.refresh_role(v_owner); end if;
end $$;

-- A Restaurant Admin may edit their restaurant, but not who owns it, what it
-- is, where it is, or its rating.
-- Trigger function that checks changes of a restaurant which come directly from the app.
create or replace function app_private.guard_vendor()
returns trigger language plpgsql set search_path = '' as $$
begin
  -- Changes made by the functions in this file run under another database user and are allowed.
  if current_user not in ('anon', 'authenticated') then return new; end if;
  -- New restaurants always start without an owner, rating or reviews, whatever was sent.
  if tg_op = 'INSERT' then
    new.owner_id := null; new.is_removed := false; new.rating := 0; new.review_count := 0;
    return new;
  end if;
  -- These columns can never be changed directly.
  if new.owner_id is distinct from old.owner_id or new.is_removed is distinct from old.is_removed
     or new.rating is distinct from old.rating or new.review_count is distinct from old.review_count
     -- Only the Super Admin may change the type and the location.
     or (not app_private.is_super_admin()
         and (new.category is distinct from old.category or new.location is distinct from old.location)) then
    raise exception 'You are not allowed to change this.' using errcode = '42501';
  end if;
  return new;
end $$;
-- Runs before each insert or update, so a forbidden change is never saved.
drop trigger if exists trg_guard_vendor on public.vendors;
create trigger trg_guard_vendor before insert or update on public.vendors
for each row execute function app_private.guard_vendor();

-- Reviews always carry the real name of the person who wrote them.
-- Trigger function that writes the real name into each review.
create or replace function app_private.guard_review()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Ignores the name from the app and reads it from the profile.
  new.student_name := coalesce((select full_name from public.profiles where id = new.student_id), 'Customer');
  return new;
end $$;
drop trigger if exists trg_guard_review on public.reviews;
create trigger trg_guard_review before insert or update on public.reviews
for each row execute function app_private.guard_review();

-- ============================================================
-- ORDERS
-- Orders are only written by these functions, so nobody can change a price, a
-- total or someone else's order by calling the API directly.
-- ============================================================
-- p_items: [{"menu_item_id": "...", "quantity": 2}, ...]
-- Creates an order. The app calls it on the payment page.
create or replace function public.place_order(
  -- The cart as JSON (IDs and quantities), the payment method, the total the customer saw, and the
  -- note.
  p_vendor_id uuid, p_items jsonb, p_payment_method text, p_expected_total numeric, p_notes text default '')
returns public.orders language plpgsql security definer set search_path = '' as $$
-- Variables used below.
declare
  -- The service fee in EGP. It must be the same as AppConfig.serviceFeeEgp in the app.
  c_service_fee constant numeric := 5;
  -- The customer who is ordering.
  v_uid text := app_private.uid();
  -- Rows for the restaurant, the new order and the current dish.
  v_vendor public.vendors;
  v_order public.orders;
  v_dish public.menu_items;
  -- One line of the cart.
  v_line record;
  -- Sum of the dishes, starting at 0.
  v_subtotal numeric := 0;
begin
  -- STEP 1: may this user order?
  if not app_private.is_active() then
    raise exception 'Your account cannot place orders.' using errcode = '42501';
  end if;
  -- STEP 2: does the restaurant exist and is it open?
  select * into v_vendor from public.vendors where id = p_vendor_id;
  if v_vendor.id is null or v_vendor.is_removed or v_vendor.owner_id is null or not v_vendor.is_open then
    raise exception 'This restaurant is closed right now.';
  end if;
  -- STEP 3: is the payment method known? The texts must match PayMethod.label in the app.
  if p_payment_method not in ('Cash on Pickup', 'Credit / Debit Card',
      'Mobile Wallet (Vodafone Cash / InstaPay)', 'Campus Meal Card') then
    raise exception 'Unknown payment method.';
  end if;
  -- STEP 4: is the cart a list with 1 to 50 entries?
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Your cart is empty.';
  end if;

  -- STEP 5: create the order with total 0. The real total is calculated below.
  insert into public.orders (student_id, student_name, vendor_id, vendor_name, total_amount, notes,
                             payment_method, payment_status, pickup_code)
  values (v_uid, (select full_name from public.profiles where id = v_uid), v_vendor.id, v_vendor.name, 0,
          -- The note is cut after 500 characters.
          left(trim(coalesce(p_notes, '')), 500), p_payment_method,
          -- Cash is paid later at the counter. All other methods count as paid, but only as a
          -- simulation.
          case when p_payment_method = 'Cash on Pickup' then 'Pay at counter' else 'Paid (Simulated)' end,
          -- Pickup code: a random number from 1000 to 9999, stored as text.
          (1000 + floor(random() * 9000))::int::text)
  -- Keep the new row in v_order.
  returning * into v_order;

  -- STEP 6: go through the dishes of the cart.
  for v_line in
    -- "->>" reads a value from the JSON as text. The same dish listed twice is added together.
    select (i ->> 'menu_item_id')::uuid as dish_id, sum((i ->> 'quantity')::int) as quantity
    from jsonb_array_elements(p_items) i group by 1
  loop
    -- Read the dish from our own menu, so its price cannot be faked. It must belong to this
    -- restaurant and be on sale.
    select * into v_dish from public.menu_items
    where id = v_line.dish_id and vendor_id = p_vendor_id and is_available and not is_hidden;
    if v_dish.id is null then
      raise exception 'A dish in your cart is no longer available. Open your cart to update it.';
    end if;
    -- Limit the quantity.
    if v_line.quantity is null or v_line.quantity not between 1 and 50 then
      raise exception 'Choose between 1 and 50 of each dish.';
    end if;
    -- Save the line with a copy of the name and price.
    insert into public.order_items (order_id, menu_item_id, item_name, quantity, unit_price)
    values (v_order.id, v_dish.id, v_dish.name, v_line.quantity, v_dish.price);
    -- Add this line to the subtotal.
    v_subtotal := v_subtotal + v_dish.price * v_line.quantity;
  end loop;

  -- STEP 7: compare our total with the one the customer saw. An error here removes the whole order
  -- again.
  if abs(v_subtotal + c_service_fee - coalesce(p_expected_total, -1)) > 0.01 then
    raise exception 'The menu prices changed. Open your cart to see the new total.';
  end if;
  -- STEP 8: save the final amounts.
  update public.orders set subtotal = v_subtotal, service_fee = c_service_fee,
    total_amount = v_subtotal + c_service_fee where id = v_order.id returning * into v_order;

  -- STEP 9: inform the customer and the restaurant. "||" joins texts.
  perform app_private.notify_user(v_uid, 'Order placed at ' || v_vendor.name,
    'Pickup code #' || v_order.pickup_code || ' • Total EGP ' || v_order.total_amount);
  -- No second message when owners order from their own restaurant.
  if v_vendor.owner_id <> v_uid then
    perform app_private.notify_user(v_vendor.owner_id, 'New order #' || v_order.pickup_code,
      v_order.student_name || ' ordered from ' || v_vendor.name || ' • EGP ' || v_order.total_amount);
  end if;
  -- Send the finished order to the app.
  return v_order;
end $$;

-- Moves an order to its next step. Used by the buttons on the staff order card.
create or replace function public.set_order_status(p_order_id uuid, p_status text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders;
begin
  -- Read and lock the order.
  select * into v_order from public.orders where id = p_order_id for update;
  -- Only the restaurant's admin or the Super Admin may do this.
  if v_order.id is null or not app_private.manages(v_order.vendor_id) then
    raise exception 'You do not manage this order.' using errcode = '42501';
  end if;
  -- Which steps are allowed depends on the current status. The app shows the same steps as buttons.
  if not (case v_order.status
      when 'Pending' then p_status in ('Preparing', 'Cancelled')
      when 'Preparing' then p_status in ('Ready for Pickup', 'Cancelled')
      when 'Ready for Pickup' then p_status in ('Out for Delivery', 'Completed', 'Cancelled')
      when 'Out for Delivery' then p_status in ('Completed', 'Cancelled')
      else false end) then
    -- The % is replaced by the value after the comma.
    raise exception 'This order is already "%".', v_order.status;
  end if;
  -- Save the status and adjust the payment state.
  update public.orders set status = p_status, payment_status = case
      -- Cancelled: refund the simulated payment.
      when p_status = 'Cancelled' then app_private.cancelled_payment(payment_status)
      -- Completed and not paid yet: the customer paid at the counter.
      when p_status = 'Completed' and payment_status = 'Pay at counter' then 'Paid in cash'
      else payment_status end
  where id = p_order_id;
  -- Inform the customer. The text depends on the new status.
  perform app_private.notify_user(v_order.student_id, v_order.vendor_name || ': ' || p_status, case p_status
    -- Accepted by the kitchen.
    when 'Preparing' then 'Your order was accepted and is being prepared.'
    -- The code is part of the message, so the customer has it at hand.
    when 'Ready for Pickup' then 'Your order is ready! Show code #' || v_order.pickup_code || ' at the counter.'
    when 'Out for Delivery' then 'Your order is on its way. Your code is #' || v_order.pickup_code || '.'
    when 'Completed' then 'Enjoy your meal! Don''t forget to leave a review.'
    else 'Your order was cancelled.' end);
end $$;

-- Customers can cancel only their own order, and only before it is accepted.
-- Used by the "Cancel" button in the Orders tab.
create or replace function public.cancel_my_order(p_order_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not app_private.is_active() then
    raise exception 'Your account cannot do this.' using errcode = '42501';
  end if;
  -- All conditions are in the "where" part: own order and still Pending.
  update public.orders set status = 'Cancelled', payment_status = app_private.cancelled_payment(payment_status)
  where id = p_order_id and student_id = app_private.uid() and status = 'Pending';
  -- No row was changed, so it was too late.
  if not found then raise exception 'Too late: the kitchen already started your order.'; end if;
end $$;

-- Cancels one dish and lowers the total. Cancelling the last one cancels the order.
-- Used by the small red button next to a dish on the staff order card.
create or replace function public.cancel_order_item(p_item_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
-- Variables: the dish line, its order and the new subtotal.
declare
  v_item public.order_items;
  v_order public.orders;
  v_subtotal numeric;
begin
  -- Find the dish line and lock its order.
  select * into v_item from public.order_items where id = p_item_id;
  select * into v_order from public.orders where id = v_item.order_id for update;
  if v_order.id is null or not app_private.manages(v_order.vendor_id) then
    raise exception 'You do not manage this order.' using errcode = '42501';
  end if;
  -- Ready orders cannot be changed any more.
  if v_order.status not in ('Pending', 'Preparing') then
    raise exception 'Dishes can only be cancelled before the order is ready.';
  end if;
  -- Mark the dish as cancelled. If it already was, stop here.
  update public.order_items set is_cancelled = true where id = p_item_id and not is_cancelled;
  if not found then return; end if;

  -- Add up the dishes that are left.
  select sum(unit_price * quantity) into v_subtotal
  from public.order_items where order_id = v_order.id and not is_cancelled;
  -- Nothing is left, so cancel the whole order.
  if v_subtotal is null then
    perform public.set_order_status(v_order.id, 'Cancelled');
    return;
  end if;
  -- Save the lower total. The service fee stays the same.
  update public.orders set subtotal = v_subtotal, total_amount = v_subtotal + service_fee where id = v_order.id;
  -- Tell the customer about the new total.
  perform app_private.notify_user(v_order.student_id, v_order.vendor_name || ': dish cancelled',
    v_item.item_name || ' is not available. Your new total is EGP ' || (v_subtotal + v_order.service_fee)
    || case when v_order.payment_status like 'Paid%' then ' and the difference was refunded (simulated).' else '.' end);
end $$;

-- ============================================================
-- UNIVERSITY RENTAL SPACES
-- ============================================================
-- Trigger function that runs before a person is assigned to a space.
create or replace function app_private.check_space_assignment()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_space public.rental_spaces;
begin
  -- Lock the space, so two people cannot take the last unit at the same moment.
  select * into v_space from public.rental_spaces where id = new.space_id for update;
  -- The space must be offered for rent.
  if not v_space.is_active then
    raise exception 'This space is not available for rent.';
  end if;
  -- Count the people in this space and compare with the number of units.
  if (select count(*) from public.space_assignments where space_id = new.space_id) >= v_space.total_units then
    raise exception 'No units left in this space. Increase the number of units first.';
  end if;
  -- Tell the person about the new space.
  perform app_private.notify_user(new.user_id, 'You were assigned ' || v_space.name, 'Location: ' || v_space.location);
  -- Returning the row allows the insert to continue.
  return new;
end $$;
drop trigger if exists trg_check_space_assignment on public.space_assignments;
create trigger trg_check_space_assignment before insert on public.space_assignments
for each row execute function app_private.check_space_assignment();

-- Trigger function that runs before a space is changed.
create or replace function app_private.check_space_units()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- There can never be fewer units than people who use them.
  if new.total_units < (select count(*) from public.space_assignments where space_id = new.id) then
    raise exception 'More people are assigned to this space than that. Remove someone first.';
  end if;
  return new;
end $$;
-- Connect the function to the table.
drop trigger if exists trg_check_space_units on public.rental_spaces;
create trigger trg_check_space_units before update on public.rental_spaces
for each row execute function app_private.check_space_units();

-- ============================================================
-- ROW LEVEL SECURITY: what each role can read and write
-- The database checks these rules on every request, so changing the app or
-- calling the API directly does not get around them. A Firebase login has the
-- Postgres role "anon" here; the rules look at who the token belongs to.
-- ============================================================
-- "do" runs a block of code once without saving it as a function.
do $$
-- r holds the current row of the loops below.
declare r record;
begin
  -- Start clean, including the open policies of older versions of this script.
  -- Delete all existing rules of our tables.
  for r in select policyname, tablename from pg_policies where schemaname = 'public'
    and tablename in ('profiles','vendors','menu_items','orders','order_items','reviews','notifications',
                      'rental_spaces','space_assignments') loop
    -- "execute format" builds an SQL command as text and runs it. %I inserts a name safely.
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
  -- Repeat the next two commands for each table.
  for r in select unnest(array['profiles','vendors','menu_items','orders','order_items','reviews',
                               'notifications','rental_spaces','space_assignments']) as t loop
    -- With Row Level Security on, nothing is visible or changeable unless a policy allows it.
    execute format('alter table public.%I enable row level security', r.t);
    -- Take away all rights. The needed ones are given back below.
    execute format('revoke all on public.%I from anon, authenticated', r.t);
  end loop;
end $$;

-- Two layers protect the data: "grant" allows a kind of action on a table, and the policies below
-- decide which rows it works on.
grant usage on schema public, app_private to anon, authenticated;
-- Reading is allowed on all tables, limited by the policies.
grant select on public.profiles, public.vendors, public.menu_items, public.orders, public.order_items,
  public.reviews, public.notifications, public.rental_spaces, public.space_assignments to anon, authenticated;
-- Only these three profile columns can be changed directly. Role and blocked are not among them.
grant update (full_name, campus_id, avatar_url) on public.profiles to anon, authenticated;
-- Nobody can delete restaurants or reviews directly.
grant insert, update on public.vendors, public.reviews to anon, authenticated;
grant insert, update, delete on public.menu_items, public.rental_spaces to anon, authenticated;
grant insert, delete on public.space_assignments to anon, authenticated;
-- Of a notification only "read" can be changed. Orders have no write rights at all, because only
-- the functions above change them.
grant update (is_read) on public.notifications to anon, authenticated;

-- The app can call these functions; each one checks who is calling. The other
-- private helpers cannot be called from outside.
-- First close all private functions, then open the few that are needed.
revoke execute on all functions in schema app_private from public, anon, authenticated;
-- The functions the app may call with rpc().
grant execute on function public.sync_profile, public.set_super_admin, public.set_user_blocked,
  public.assign_restaurant, public.add_restaurant_admin, public.remove_restaurant, public.place_order,
  public.set_order_status, public.cancel_my_order, public.cancel_order_item to anon, authenticated;
-- These helpers are used inside the policies, so users need the right to run them.
grant execute on function app_private.uid, app_private.is_active, app_private.is_super_admin,
  app_private.manages, app_private.manages_any, app_private.is_listed to anon, authenticated;

-- PROFILES: "using" is the test for each existing row. You see your own profile, and the Super
-- Admin sees all.
create policy "own profile or super admin" on public.profiles for select to anon, authenticated
  using (id = (select app_private.uid()) or (select app_private.is_super_admin()));
-- You can change only your own profile, and only while your account is active.
create policy "edit own profile" on public.profiles for update to anon, authenticated
  using (id = (select app_private.uid()) and (select app_private.is_active()));

-- RESTAURANTS: customers see places that have an owner and were not removed. The Super Admin sees
-- all.
create policy "see restaurants" on public.vendors for select to anon, authenticated
  using ((select app_private.is_super_admin()) or
         ((select app_private.is_active()) and owner_id is not null and not is_removed));
-- "with check" tests the new row. Only the Super Admin can add restaurants.
create policy "super admin adds restaurants" on public.vendors for insert to anon, authenticated
  with check ((select app_private.is_super_admin()));
-- The restaurant's admin and the Super Admin can edit it. The trigger above checks the columns.
create policy "managers edit restaurants" on public.vendors for update to anon, authenticated
  using (app_private.manages(id));

-- DISHES: customers see dishes that are not hidden, from visible restaurants. Managers see all of
-- their own.
create policy "see menus" on public.menu_items for select to anon, authenticated
  using (((select app_private.is_active()) and not is_hidden and app_private.is_listed(vendor_id))
         or app_private.manages(vendor_id));
-- Adding, editing and deleting dishes is only possible for the restaurant's managers.
create policy "managers add dishes" on public.menu_items for insert to anon, authenticated
  with check (app_private.manages(vendor_id));
create policy "managers edit dishes" on public.menu_items for update to anon, authenticated
  using (app_private.manages(vendor_id)) with check (app_private.manages(vendor_id));
create policy "managers delete dishes" on public.menu_items for delete to anon, authenticated
  using (app_private.manages(vendor_id));

-- ORDERS: customers see their own, staff see those of their restaurants.
create policy "own orders or managed restaurant" on public.orders for select to anon, authenticated
  using ((student_id = (select app_private.uid()) and (select app_private.is_active()))
         or app_private.manages(vendor_id));
-- Dishes of an order are visible when the order itself is visible.
create policy "dishes of visible orders" on public.order_items for select to anon, authenticated
  using (exists (select 1 from public.orders o where o.id = order_id));

-- REVIEWS: every active user can read them.
create policy "read reviews" on public.reviews for select to anon, authenticated
  using ((select app_private.is_active()));
-- You can write and change reviews only in your own name.
create policy "write own review" on public.reviews for insert to anon, authenticated
  with check (student_id = (select app_private.uid()) and (select app_private.is_active()));
create policy "edit own review" on public.reviews for update to anon, authenticated
  using (student_id = (select app_private.uid()) and (select app_private.is_active()));

-- NOTIFICATIONS: everybody sees and changes only their own.
create policy "read own notifications" on public.notifications for select to anon, authenticated
  using (user_id = (select app_private.uid()));
create policy "mark own notifications" on public.notifications for update to anon, authenticated
  using (user_id = (select app_private.uid()));

-- RENTAL SPACES and their assignments: only the Super Admin can read or change them. "for all"
-- covers every action.
create policy "super admin spaces" on public.rental_spaces for all to anon, authenticated
  using ((select app_private.is_super_admin())) with check ((select app_private.is_super_admin()));
create policy "super admin assignments" on public.space_assignments for all to anon, authenticated
  using ((select app_private.is_super_admin())) with check ((select app_private.is_super_admin()));

-- ============================================================
-- STORAGE (photos for vendors, dishes and profile pictures)
-- Uses Supabase Storage, included in the free plan (1 GB).
-- Public bucket: anyone can view photos by URL (they're shown on menus).
-- Uploads: images only, max 5 MB, and only inside this bucket.
-- ============================================================
-- Creates the bucket for photos. 5242880 bytes are 5 MB, and only three image types are allowed.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('campus-bites', 'campus-bites', true, 5242880,
        array['image/jpeg', 'image/png', 'image/webp'])
-- When the bucket exists, update its settings. "excluded" means the values from the insert above.
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

-- People upload into their own folder: <kind>/<their id>/<file>.
-- Only restaurant managers can upload restaurant and dish photos.
-- Replace the upload rule with the current version.
drop policy if exists "campus_bites_upload" on storage.objects;
create policy "campus_bites_upload" on storage.objects
  for insert to anon, authenticated
  with check (
    bucket_id = 'campus-bites'
    -- The second folder in the path must be the user's own ID. storage_service.dart builds the path
    -- in this way.
    and (storage.foldername(name))[2] = app_private.uid()
    and (
      -- Everybody may upload a profile photo.
      ((storage.foldername(name))[1] = 'avatars' and app_private.is_active())
      -- Photos of restaurants and dishes need a restaurant manager.
      or ((storage.foldername(name))[1] in ('vendors', 'menu_items') and app_private.manages_any())
    )
  );

-- ============================================================
-- SEED DATA - sample restaurants & menus (prices in EGP)
-- Only added to an empty database, so dishes you deleted stay deleted.
-- ============================================================
-- A block that runs once and fills an empty database with examples.
do $seed$
begin
-- Leave the block when there is already a restaurant.
if exists (select 1 from public.vendors) then return; end if;
-- Six sample restaurants. The simple fixed IDs let the dishes below refer to them.
insert into public.vendors (id, name, category, description, location, image_url, prep_time_mins, is_open)
values
  -- Order of the values: ID, name, type, description, location, photo, minutes, open or closed.
  ('11111111-1111-1111-1111-111111111111', 'Central Campus Cafeteria', 'Cafeteria',
   'Affordable daily hot meals, Egyptian classics, salads and grab-and-go snacks.',
   'Student Union Building, Ground Floor',
   'https://images.unsplash.com/photo-1555396273-367ea4eb4db5?w=800', 10, true),
  ('22222222-2222-2222-2222-222222222222', 'The Dean''s Grill', 'Restaurant',
   'Burgers, shawarma plates, grilled chicken bowls and loaded fries.',
   'Engineering Quad, Building B',
   'https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?w=800', 18, true),
  -- A row without a photo, such as Shawarma Corner below, gets a placeholder in the app.
  ('33333333-3333-3333-3333-333333333333', 'Library Brew Coffee', 'Coffee Shop',
   'Specialty espresso, iced lattes, matcha and fresh pastries.',
   'Main Library Entrance',
   'https://images.unsplash.com/photo-1509042239860-f550ce710b93?w=800', 7, true),
  ('44444444-4444-4444-4444-444444444444', 'Taco Campus Truck', 'Food Truck',
   'Street tacos, burritos and quesadillas served fresh.',
   'North Courtyard Lawn',
   'https://images.unsplash.com/photo-1565123409695-7b5ef63a2efb?w=800', 12, true),
  ('55555555-5555-5555-5555-555555555555', 'Shawarma Corner', 'Food Truck',
   'Chicken & beef shawarma, fresh fries and tahini.',
   'Parking Lot C, next to the Sports Hall',
   '', 8, true),
  -- Pizza Lab is closed (false), so the closed state can be seen in the app.
  ('66666666-6666-6666-6666-666666666666', 'Pizza Lab', 'Restaurant',
   'Stone-baked pizzas and pasta. Perfect between lectures.',
   'Science Faculty Food Court',
   '', 20, false)
-- Skip a row when its ID already exists.
on conflict (id) do nothing;

-- Sample dishes. The second ID in each row says which restaurant the dish belongs to.
insert into public.menu_items (id, vendor_id, name, description, price, category, image_url, is_available)
values
  -- Central Campus Cafeteria
  ('a1000000-0000-0000-0000-000000000001', '11111111-1111-1111-1111-111111111111', 'Koshari (Large)', 'Rice, lentils, pasta, crispy onions, tomato sauce and da''a.', 45.00, 'Egyptian Classics', '', true),
  ('a1000000-0000-0000-0000-000000000002', '11111111-1111-1111-1111-111111111111', 'Foul & Ta''ameya Combo', 'Two foul sandwiches + two ta''ameya sandwiches with pickles.', 35.00, 'Egyptian Classics', '', true),
  ('a1000000-0000-0000-0000-000000000003', '11111111-1111-1111-1111-111111111111', 'Grilled Chicken Rice Bowl', 'Herb chicken, rice, roasted veggies and garlic sauce.', 120.00, 'Hot Meals', 'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?w=600', true),
  ('a1000000-0000-0000-0000-000000000004', '11111111-1111-1111-1111-111111111111', 'Molokhia with Chicken', 'Molokhia, vermicelli rice and a quarter grilled chicken.', 110.00, 'Hot Meals', '', true),
  ('a1000000-0000-0000-0000-000000000005', '11111111-1111-1111-1111-111111111111', 'Classic Caesar Salad', 'Romaine, parmesan, croutons and Caesar dressing.', 85.00, 'Salads', 'https://images.unsplash.com/photo-1550304943-4f24f54ddde9?w=600', true),
  ('a1000000-0000-0000-0000-000000000006', '11111111-1111-1111-1111-111111111111', 'Tea with Mint', 'Hot black tea with fresh mint.', 15.00, 'Drinks', '', true),
  -- The Dean's Grill
  ('a2000000-0000-0000-0000-000000000001', '22222222-2222-2222-2222-222222222222', 'Campus Smash Burger', 'Double beef patty, cheddar, house sauce, brioche bun.', 165.00, 'Burgers', 'https://images.unsplash.com/photo-1568901346375-23c9450c58cd?w=600', true),
  ('a2000000-0000-0000-0000-000000000002', '22222222-2222-2222-2222-222222222222', 'Chicken Shawarma Plate', 'Chicken shawarma, rice, fries, garlic toum and pickles.', 140.00, 'Plates', '', true),
  ('a2000000-0000-0000-0000-000000000003', '22222222-2222-2222-2222-222222222222', 'Loaded Cheese Fries', 'Crispy fries topped with melted cheddar and jalapenos.', 70.00, 'Sides', 'https://images.unsplash.com/photo-1573080496219-bb080dd4f877?w=600', true),
  ('a2000000-0000-0000-0000-000000000004', '22222222-2222-2222-2222-222222222222', 'Fresh Lemon Mint Juice', 'Freshly squeezed lemon with mint.', 40.00, 'Drinks', '', true),
  -- Library Brew Coffee
  ('a3000000-0000-0000-0000-000000000001', '33333333-3333-3333-3333-333333333333', 'Espresso', 'Double shot of our house blend.', 45.00, 'Coffee', '', true),
  ('a3000000-0000-0000-0000-000000000002', '33333333-3333-3333-3333-333333333333', 'Iced Caramel Latte', 'Double espresso, cold milk, house caramel syrup.', 85.00, 'Coffee', 'https://images.unsplash.com/photo-1461023058943-07fcbe16d735?w=600', true),
  ('a3000000-0000-0000-0000-000000000003', '33333333-3333-3333-3333-333333333333', 'Spanish Latte', 'Espresso with sweetened condensed milk.', 90.00, 'Coffee', '', true),
  ('a3000000-0000-0000-0000-000000000004', '33333333-3333-3333-3333-333333333333', 'Butter Croissant', 'Flaky warm butter croissant.', 50.00, 'Pastries', 'https://images.unsplash.com/photo-1555507036-ab1f4038808a?w=600', true),
  ('a3000000-0000-0000-0000-000000000005', '33333333-3333-3333-3333-333333333333', 'Chocolate Chip Cookie', 'Baked fresh every morning.', 35.00, 'Pastries', '', true),
  -- Taco Campus Truck
  ('a4000000-0000-0000-0000-000000000001', '44444444-4444-4444-4444-444444444444', 'Street Tacos (3 pcs)', 'Grilled chicken or beef with salsa verde.', 120.00, 'Tacos', 'https://images.unsplash.com/photo-1565299585323-38d6b0865b47?w=600', true),
  ('a4000000-0000-0000-0000-000000000002', '44444444-4444-4444-4444-444444444444', 'Loaded Beef Burrito', 'Rice, beans, seasoned beef, cheese and guacamole.', 140.00, 'Burritos', 'https://images.unsplash.com/photo-1626700051175-6818013e1d4f?w=600', true),
  ('a4000000-0000-0000-0000-000000000003', '44444444-4444-4444-4444-444444444444', 'Chicken Quesadilla', 'Grilled tortilla, chicken, cheese, sour cream.', 110.00, 'Quesadillas', '', true),
  -- Shawarma Corner
  ('a5000000-0000-0000-0000-000000000001', '55555555-5555-5555-5555-555555555555', 'Chicken Shawarma Sandwich', 'Saj bread, chicken shawarma, toum and pickles.', 65.00, 'Sandwiches', '', true),
  ('a5000000-0000-0000-0000-000000000002', '55555555-5555-5555-5555-555555555555', 'Beef Shawarma Sandwich', 'Saj bread, beef shawarma, tahini and onions.', 80.00, 'Sandwiches', '', true),
  ('a5000000-0000-0000-0000-000000000003', '55555555-5555-5555-5555-555555555555', 'French Fries', 'Crispy salted fries.', 30.00, 'Sides', '', true),
  -- Pizza Lab
  ('a6000000-0000-0000-0000-000000000001', '66666666-6666-6666-6666-666666666666', 'Margherita Pizza', 'Tomato sauce, mozzarella and basil.', 150.00, 'Pizza', '', true),
  ('a6000000-0000-0000-0000-000000000002', '66666666-6666-6666-6666-666666666666', 'Pepperoni Pizza', 'Beef pepperoni and mozzarella.', 190.00, 'Pizza', '', true),
  ('a6000000-0000-0000-0000-000000000003', '66666666-6666-6666-6666-666666666666', 'Pasta Alfredo', 'Penne, chicken and creamy alfredo sauce.', 135.00, 'Pasta', '', false)
on conflict (id) do nothing;

end $seed$;

-- ============================================================
-- THE TWO STAFF ACCOUNTS
-- Their passwords are in Firebase only (scrambled), never in this database.
-- ============================================================
-- Prepares the two staff profiles. The logins themselves must exist in Firebase with the same IDs.
do $staff$
declare
  -- ID of the sample cafeteria from above.
  v_cafeteria constant uuid := '11111111-1111-1111-1111-111111111111';
  v_old_owner text;
begin
  -- The main admin always gets the admin role and is never blocked.
  insert into public.profiles (id, email, full_name, role)
  values (app_private.main_admin_id(), 'admin@123', 'Main Admin', 'admin')
  on conflict (id) do update set role = 'admin', is_blocked = false;

  -- The sample Restaurant Admin. The role is set by refresh_role below.
  insert into public.profiles (id, email, full_name, role)
  values ('campus-restaurant-admin', 'resturant@123', 'Restaurant Admin', 'student')
  on conflict (id) do nothing;
  -- Only the first time, so later choices of the Super Admin are kept.
  -- "found" is true only when the row was really added.
  if found then
    -- Give the cafeteria to this account and update the roles of both people.
    select owner_id into v_old_owner from public.vendors where id = v_cafeteria;
    update public.vendors set owner_id = 'campus-restaurant-admin' where id = v_cafeteria and not is_removed;
    if v_old_owner is not null then perform app_private.refresh_role(v_old_owner); end if;
    perform app_private.refresh_role('campus-restaurant-admin');
  end if;
end $staff$;

-- Tells the Supabase API to read the new tables and functions at once.
notify pgrst, 'reload schema';

-- ============================================================
-- CHECK: tables_protected must be 9.
-- super_admins must be at least 1.
-- ============================================================
-- A result table for a quick check after running the script. Each line counts something.
select
  (select count(*) from public.vendors where not is_removed) as restaurants,
  (select count(*) from public.menu_items) as dishes,
  (select count(*) from public.profiles where role = 'admin') as super_admins,
  -- Counts how many of our tables have Row Level Security switched on.
  (select count(*) from pg_class where relnamespace = 'public'::regnamespace and relrowsecurity
     and relname in ('profiles','vendors','menu_items','orders','order_items','reviews','notifications',
                     'rental_spaces','space_assignments')) as tables_protected;
