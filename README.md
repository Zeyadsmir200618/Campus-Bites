# Campus-Bites

<div align="center">

# 🍔 Campus Bites

### University Food Ordering App

🥘 Cafeteria • 🍕 Restaurants • ☕ Coffee Shops •

[✨ Features](#-features) • [🚀 Setup](#-setup-about-20-minutes) • [📁 Structure](#-project-structure) • [👥 Team](#-team)

</div>

---

A Flutter app for ordering food on a university campus from the **cafeteria, restaurants, coffee shops and food trucks**. All prices are in **Egyptian Pounds (EGP)**.

## 🛠️ Tech Stack

| Part | Technology |
|---|---|
| App | Flutter + Dart, Material 3, Provider |
| Login, register, email verification, password reset | **Firebase Authentication** (free) |
| Database, live updates and **permissions per role** | **Supabase** (PostgreSQL + Row Level Security) |
| Photos (restaurants, dishes, profile pictures) | **Supabase Storage** (free plan, 1 GB) |
| Local storage on the device (saved cart) | **Hive** (`hive_ce`) |
| Phone notifications | flutter_local_notifications |

## ✨ Features

| Feature | Where |
|---|---|
| 🔑 Login / Register / Forgot password | `screens/auth/` |
| 📧 **Verification email on sign-up** (open it on your phone and tap the link; the app moves on by itself) | `verify_email_screen.dart` |
| 🏪 Restaurant list + categories (Cafeteria / Restaurant / Coffee Shop / Food Truck) | `screens/home/` |
| 🔍 Search restaurants **and** dishes | `screens/search/` |
| 📜 Menu grouped by section, prices in EGP, sold-out / closed states | `screens/vendor/` |
| 🛒 Cart (one vendor per order), kitchen notes, EGP 5 service fee | `screens/cart/` |
| 💾 **Saved cart**: dishes, quantities and the kitchen note are still there after closing the app | `services/cart_storage.dart` |
| 💳 Payment simulation: Cash, Card, Vodafone Cash / InstaPay, Campus Card | `screens/checkout/` |
| 📍 Live order tracking (Pending → Preparing → Ready → Out for delivery → Completed), cancel while Pending | `screens/orders/` |
| 🔔 In-app + phone notifications, unread badge | `screens/notifications/` |
| ⭐ Reviews & star ratings (average is updated automatically) | vendor page + completed orders |
| 👤 Profile with photo upload (Supabase Storage) | `screens/profile/` |
| 👑 **Super Admin dashboard**: Overview, Restaurants, Users, Orders, Admins, Spaces | `screens/admin/` |
| 👨‍🍳 **Restaurant Admin dashboard**: Overview, Menu, Incoming, Orders | `screens/admin/` |

## 🎭 Roles
| | Student (customer) | Restaurant Admin | Super Admin |
|---|---|---|---|
| Browse, order, pay, track own orders, review | ✅ | – | – |
| Add / edit / hide / delete dishes, mark as unavailable | – | own restaurant | all |
| See orders, accept / reject, change status, cancel one dish | – | own restaurant | all |
| Open / close a restaurant, edit its name, photo and description | – | own restaurant | all |
| Add / delete restaurants, change their type and location | – | – | ✅ |
| Assign, change or remove a Restaurant Admin, or create an account for one | – | – | ✅ |
| See users, their emails and full order history; block users | – | – | ✅ |
| Rental spaces: add / edit / delete, number of units, assign people | – | – | ✅ |

- Everyone registers as a **Student**. Nobody can choose or change their own role.
- Each role opens its own dashboard. Staff accounts are managed by the Super Admin.

## 🔐 How the permissions work
Hiding buttons is not security, so the **database** checks every request:
1. The app sends the user's Firebase login with every request. Supabase verifies it (Third-Party Auth).
2. **Row Level Security** on all 9 tables decides which rows this user can read or change.
3. Orders, roles and assignments can't be edited directly. The app calls database functions such as `place_order`, `set_order_status` and `assign_restaurant`, and each one checks the role first. Prices and totals are calculated by the database.

Passwords are handled by Firebase and never reach the database or an admin. Card details typed in the payment simulation are not sent or saved anywhere.

---

## 🚀 Setup (about 20 minutes)

The project is already configured for the team's Firebase and Supabase projects, so to just run it, do steps 0, 1 and 4. Steps 2 and 3 are for connecting your own.

### 📋 0. What you need
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart 3.8 or newer)
- **Android Studio** with an Android emulator, or a real Android phone with USB debugging turned on
- Node.js (only used to install the Firebase CLI)

### 📦 1. Get the packages
```bash
# from the project folder (the one with pubspec.yaml)
flutter pub get
```

### 🔥 2. Firebase (Authentication only, free)
1. Open <https://console.firebase.google.com> and click **Create project**.
2. **Build → Authentication → Get started → Sign-in method → Email/Password → Enable**.
   You don't need Firebase Storage; photos go to Supabase Storage, which is free.
3. Link the app to Firebase from the project folder:
   ```bash
   npm install -g firebase-tools
   firebase login
   dart pub global activate flutterfire_cli
   flutterfire configure
   ```
   Pick your project and tick **android** and **web** (web lets you run it in Chrome). This replaces `lib/firebase_options.dart` with your real keys and adds `android/app/google-services.json`.

**About the verification email:** Firebase sends it automatically to whatever email the user types when registering. It arrives in the phone's mail app (Gmail, Outlook, ...) from `noreply@<your-project>.firebaseapp.com`. **Check Spam/Junk** the first time. To change the email text, go to Authentication → Templates.

### 🗄️ 3. Supabase (database + photo storage)
1. Open <https://supabase.com>, create a free project and wait for it to finish setting up.
2. Go to **Authentication → Third-Party Auth → Add provider → Firebase** and enter your Firebase project ID (this project: `foodsystem-20ad3`). Without this step the database refuses every login.
   Using another Firebase project? Change the ID in `supabase_schema.sql` too.
3. Go to **SQL Editor → New query**, paste in all of `supabase_schema.sql`, and click **Run**.
   This creates the 9 tables, their permissions, the functions, and the **`campus-bites` storage bucket** for photos, plus 6 sample restaurants with 24 dishes priced in EGP. The result at the bottom should say `tables_protected = 9`.
   You can check the bucket under **Storage** in the left menu. You don't need to set it up by hand.
4. Go to **Project Settings → API Keys** and copy the **Project URL** and the **Publishable key**. The older "anon public" key also works.
5. Paste both into `lib/config/app_config.dart`:
   ```dart
   static const String supabaseUrl = 'https://abcdxyz.supabase.co';
   static const String supabaseKey = 'sb_publishable_...';
   ```
6. Log in as the Super Admin, then open Dashboard → Admins and assign someone to each restaurant.

**Database made with an older version?** Do step 2, then run the whole `supabase_schema.sql` again. It updates the tables and keeps your data.

### ▶️ 4. Run

**Quickest: in Chrome (no Android setup needed)**
```bash
flutter run -d chrome --web-port 5000
```
Keep the same port every time. The browser saves the cart per address, so on a different port the cart looks empty.

**On Android:** first install [Android Studio](https://developer.android.com/studio). Open it once so it installs the Android SDK, then **Device Manager → Create device** to make an emulator (or plug in a phone with USB debugging on). Then run:
```bash
flutter doctor --android-licenses
flutter run
```
If Flutter says *"No supported devices connected"*, Android isn't set up yet. Use `-d chrome`.

> In Chrome, phone pop-up notifications are turned off, but the **Alerts** tab and its badge still update live. Photo upload and everything else work the same.
If a key is missing, the app shows a **"setup needed"** screen that names the missing key instead of crashing.

---

## 📁 Project structure

| Folder (in `lib/`) | What is in it |
|---|---|
| `config/` | App settings: Supabase keys, service fee, categories |
| `models/` | Shape of the data: user, dish, order, restaurant... |
| `providers/` | Shared live state: login, cart, notifications |
| `screens/` | The pages, grouped by feature |
| `services/` | Accounts, database, photo uploads, notifications, saved cart |
| `theme/` | Colors, fonts, light/dark mode |
| `utils/` | Small helpers: prices, email checks, error messages, order filters |
| `widgets/` | Reusable UI pieces |

`supabase_schema.sql` creates the database, and the tests are in `test/`.

## 🧪 Running the tests

```bash
flutter test
```

## 🩺 Troubleshooting
| Problem | Fix |
|---|---|
| No verification email | Check Spam. Make sure Email/Password is enabled in Firebase. Use the **Resend** button after the 30-second countdown. |
| "The database does not accept this login" | Setup step 3.2 (Third-Party Auth → Firebase) is missing or has the wrong project ID. |
| "The database needs an update" | Run the whole `supabase_schema.sql` again. |
| No restaurants show up | Restaurants without an admin are hidden. Assign one in Dashboard → Admins. |
| Photo upload fails | Run `supabase_schema.sql` again; it creates the `campus-bites` bucket and its upload rule. Only admins can upload restaurant and dish photos. Photos must be JPG/PNG/WebP and under 5 MB. |
| `minSdk` / desugaring Gradle error | Already handled in `android/app/build.gradle.kts` (minSdk 23 + desugaring). Run `flutter clean` and try again. |

## ⚠️ Known limitations
- **Live updates** are checked every 4 seconds instead of pushed. Supabase Realtime only accepts logins with a `role` claim, and Firebase adds that only with a server.
- **Photos** are public to anyone who has the link.
- **Delivery** has a status but no address field; the customer writes the place in the kitchen note.
- **Notifications** appear while the app is open or in the background. Notifications while the app is fully closed would need Firebase Cloud Messaging and a server.
- **Payments** are simulated. No real money moves.

## 👥 Team

Misr International University, supervised by **Dr. Ahmed Gamal Habashy**.

| Member | Main areas |
|---|---|
| Zeyad Mohamed Samir (Team Leader) 
| Ahmed Tamer
| Mariam Mostafa 
| Mariam Mohamed 

