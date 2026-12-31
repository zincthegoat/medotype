<p align="center">
  <img src="https://raw.githubusercontent.com/medotype/medotype/refs/heads/main/data/images/marketing/logo.png" alt="Centered Image Title" width="500">
</p>

<p align="center">
  <strong>A sleek, minimalist, and feature-rich typing platform built for speed, competition, and progression.</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Frontend-HTML5%20%2F%20CSS3%20%2F%20JS-yellow" alt="Frontend Tech">
  <img src="https://img.shields.io/badge/Backend-Supabase-green" alt="Backend Tech">
  <img src="https://img.shields.io/badge/Style-Minimalist-blue" alt="Style">
</p>

---

## 🚀 Overview

**MeDoType** strips away the clutter of traditional typing tests to deliver a laser-focused, high-performance typing experience. While the interface remains beautifully simplistic and distraction-free, underneath lies a robust web app powered by a real-time database ecosystem. Whether you are looking to casually practice your words-per-minute (WPM) or compete for the top spot on the global leaderboard, MeDoType has a mode built for you.

---

## ✨ Features

### Gameplay & Competition
* **Multiple Playstyles:** Jump into **Singleplayer** to test your limits or use **Practice Mode** to warm up your fingers risk-free.
* **Ranked Matchmaking:** Put your speed to the test in high-stakes competitive matches to build your ELO rating.
* **Dynamic Game Modes:** Fully customizable JSON-driven typing configurations, including:
    * *Timed Challenges* (15s, 60s)
    * *Word Count Sprints* (15 words, 30 words)
    * *Blitz & Sudden Death* modes for extreme accuracy challenges.
* **Live Leaderboards:** An automated, paginated global leaderboard tracking top speeds and competitive rankings instantly.

### Profile & Customization
* **Secure Authentication:** Complete account registration, login, and session persistence powered securely by **Supabase**.
* **In-Game Economy:** Earn custom platform currency just by typing and performing well.
* **The Cosmetics Shop:** Spend your hard-earned currency to unlock unique custom **Avatars** and premium interface **Themes** to personalize your dashboard.
* **User Discovery:** Comprehensive user searching tool to inspect profiles, history, and stats of friends or rivals.

### Under the Hood
* **Secure Admin Panel:** A gated backend dashboard built for administrators to easily moderate users, manage data, and maintain platform health.
* **Anti-Cheat Protection:** Integrated verification mechanics to validate typing telemetry, filtering out automated scripts and keeping the competitive ladder fair.

---

## 🛠️ Tech Stack

MeDoType is engineered utilizing a modern, lightweight tech stack focused on raw rendering speed and secure serverless architecture:

* **Frontend:** Semantic HTML5, Vanilla JavaScript (ES6+ Async/Await API architecture).
* **Styling:** Modern CSS3 utilizing strict CSS Variables (`:root`) for instant, seamless theme-switching.
* **Database & Auth:** [Supabase](https://supabase.com/) (PostgreSQL backend tracking user authentication, user currency, profile analytics, and leaderboard states).
* **Icons:** FontAwesome v6.4 library.

---

## 🎮 Spelling Bee

One word, one shot. Press **Space**, watch the **3… 2… 1…**, then spell the word as fast as you can.
The clock stops the moment it's spelled right (mistakes have to be fixed with Backspace).
Your time is saved, shown on the leaderboard, and compared against your personal best. **Tab** gives you a new word.

---

## 🛠️ Server Setup (Supabase)

The site talks to the Supabase project `vytsbblyrkdcakovhzyx`. The URL and publishable key are at the top of each page's script.

To rebuild the database from scratch on a new project, open **SQL Editor** in Supabase, paste in
[`supabase/schema.sql`](supabase/schema.sql), and run it. It creates every table, security rule and server function,
and restores the full avatar catalog at its original prices plus the original shop rotation.

Then, in the Supabase dashboard:
1. **Authentication → URL Configuration**: set *Site URL* to your live site and add it to *Redirect URLs*.
2. **Authentication → Sign In / Providers → Discord**: paste your Discord app's Client ID + Secret (only needed for Discord login).
3. After signing up on the site, make yourself an admin in the SQL Editor:
   ```sql
   update public.profiles set is_admin = true where lower(username) = lower('YOUR_NAME');
   ```

Coins, XP, levels and inventory can only change through the server functions (`buy_avatar`, `claim_daily_chest`,
`reward_coins_for_game`, `reward_xp_for_game`) or by an admin, so they can't be edited from the browser console.
